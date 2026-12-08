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

private final class HideImmuneVisibilityDriverSpy: AppVisibilityControlling, @unchecked Sendable {
    private struct State: Sendable {
        var statusByPID: [pid_t: AppVisibilityStatus] = [:]
        var hideCountByPID: [pid_t: Int] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setStatus(_ status: AppVisibilityStatus, for pid: pid_t) {
        lock.withLock { $0.statusByPID[pid] = status }
    }

    func hideCount(for pid: pid_t) -> Int {
        lock.withLock { $0.hideCountByPID[pid, default: 0] }
    }

    @MainActor
    func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus {
        lock.withLock { $0.statusByPID[pid] ?? .visible }
    }

    @MainActor
    func hideApplication(pid: pid_t) -> Bool {
        lock.withLock { state in
            state.hideCountByPID[pid, default: 0] += 1
            state.statusByPID[pid] = .hidden
            return true
        }
    }

    @MainActor
    func unhideApplication(pid: pid_t) -> Bool {
        lock.withLock { state in
            state.statusByPID[pid] = .visible
            return true
        }
    }
}

private final class HideImmuneAXClientSpy: AXClientProviding, @unchecked Sendable {
    private struct State: Sendable {
        var windowsByPID: [pid_t: [AXWindowSnapshot]] = [:]
        var clampBounds: CGRect?
        var setMinimizedHistory: [(windowID: WindowID, minimized: Bool)] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setWindows(_ windows: [AXWindowSnapshot], for pid: pid_t) {
        lock.withLock { $0.windowsByPID[pid] = windows }
    }

    func setClampBounds(_ bounds: CGRect?) {
        lock.withLock { $0.clampBounds = bounds }
    }

    var setMinimizedHistory: [(windowID: WindowID, minimized: Bool)] {
        lock.withLock { $0.setMinimizedHistory }
    }

    func isWindowMinimized(_ windowID: WindowID) -> Bool {
        lock.withLock { state in
            for wins in state.windowsByPID.values {
                if let w = wins.first(where: { $0.windowID == windowID }) {
                    return w.isMinimized
                }
            }
            return false
        }
    }

    func isProcessTrusted() -> Bool { true }

    func enumerateWindows(pid: pid_t) throws -> [AXWindowSnapshot] {
        lock.withLock { $0.windowsByPID[pid] ?? [] }
    }

    func readWindowSnapshot(pid: pid_t, windowID: WindowID) throws -> AXWindowSnapshot? {
        lock.withLock { $0.windowsByPID[pid]?.first(where: { $0.windowID == windowID }) }
    }

    func readFocusedWindowID(pid: pid_t) throws -> WindowID? {
        lock.withLock { $0.windowsByPID[pid]?.first(where: \.isFocused)?.windowID }
    }

    func setWindowFrame(_ frame: CGRect, pid: pid_t, windowID: WindowID) throws -> CGRect {
        lock.withLock { state in
            var applied = frame
            if let clampBounds = state.clampBounds, frame.origin.x >= clampBounds.maxX - 10 {
                applied = CGRect(
                    x: max(clampBounds.minX, clampBounds.maxX - frame.width),
                    y: max(clampBounds.minY, clampBounds.maxY - frame.height),
                    width: frame.width,
                    height: frame.height
                )
            }
            if var wins = state.windowsByPID[pid],
               let idx = wins.firstIndex(where: { $0.windowID == windowID }) {
                let old = wins[idx]
                wins[idx] = AXWindowSnapshot(
                    windowID: old.windowID,
                    pid: old.pid,
                    title: old.title,
                    role: old.role,
                    subrole: old.subrole,
                    identifier: old.identifier,
                    frame: applied,
                    isMinimized: old.isMinimized,
                    isMain: old.isMain,
                    isFocused: old.isFocused,
                    isFullscreen: old.isFullscreen,
                    isResizable: old.isResizable,
                    isMovable: old.isMovable
                )
                state.windowsByPID[pid] = wins
            }
            return applied
        }
    }

    func setMinimized(_ minimized: Bool, pid: pid_t, windowID: WindowID) throws {
        lock.withLock { state in
            state.setMinimizedHistory.append((windowID: windowID, minimized: minimized))
            if var wins = state.windowsByPID[pid],
               let idx = wins.firstIndex(where: { $0.windowID == windowID }) {
                let old = wins[idx]
                wins[idx] = AXWindowSnapshot(
                    windowID: old.windowID,
                    pid: old.pid,
                    title: old.title,
                    role: old.role,
                    subrole: old.subrole,
                    identifier: old.identifier,
                    frame: old.frame,
                    isMinimized: minimized,
                    isMain: old.isMain,
                    isFocused: old.isFocused,
                    isFullscreen: old.isFullscreen,
                    isResizable: old.isResizable,
                    isMovable: old.isMovable
                )
                state.windowsByPID[pid] = wins
            }
        }
    }

    func raiseWindow(pid: pid_t, windowID: WindowID) throws {}
    func focusWindow(pid: pid_t, windowID: WindowID) throws {}
    func closeWindow(pid: pid_t, windowID: WindowID) throws {}
    func setApplicationHidden(_ hidden: Bool, pid: pid_t) throws {}
    func isEnhancedUserInterfaceEnabled(pid: pid_t) throws -> Bool { false }
    func setEnhancedUserInterfaceEnabled(_ enabled: Bool, pid: pid_t) throws {}
    func attachObserver(pid: pid_t, onEvent: @escaping @Sendable (AXObserverNotificationEvent) -> Void) throws {}
    func detachObserver(pid: pid_t) throws {}
    func resolveWindowIDFromRemoteToken(_ token: Data) -> WindowID? { nil }
}

@Suite("Round 13: User Feedback Regressions (#1-#11)", .serialized)
struct Round13UserFeedbackRegressionsTests {
    private func makeTempDir(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageR13-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @MainActor
    private func waitUntil(
        timeoutMs: Int = 500,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
        while !condition(), ContinuousClock.now < deadline {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("#1: TabStack container live drag auto-unmaximizes and pans cleanly, and double-click toggles maximize")
    @MainActor
    func tabStackContainerLiveDragAndDoubleClick() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let pid: pid_t = 9301
        let w1 = WindowID(93011)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pid,
                bundleIdentifier: "com.example.browser",
                localizedName: "Browser",
                isRegularActivationPolicy: true,
                isActive: true
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: w1,
                pid: pid,
                title: "Initial Tab",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 60, y: 60, width: 1000, height: 700),
                isMain: true,
                isFocused: true
            )
        ], for: pid)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let overlayPaneID = try #require(container.presetPaneTabOverlayController.activeModels.keys.first)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)

        // Sub-threshold drag (< 16pt) does not unmaximize full-screen container prematurely
        container.handlePresetContainerDragChanged(paneID: overlayPaneID, translation: CGSize(width: 8, height: 4))
        #expect(container.canvasBoundsOverrideByStageDisplay[sdKey] == nil)

        // Dragging >= 16pt auto-unmaximizes and pans the container live
        container.handlePresetContainerDragChanged(paneID: overlayPaneID, translation: CGSize(width: 60, height: 90))
        let draggedBounds = try #require(container.canvasBoundsOverrideByStageDisplay[sdKey])
        #expect(draggedBounds.width < 0.90)
        #expect(draggedBounds.height < 0.90)
        #expect(draggedBounds.y > 0.0)

        await container.handlePresetContainerDragEnded(paneID: overlayPaneID, translation: CGSize(width: 60, height: 90))
        let settledBounds = try #require(container.canvasBoundsOverrideByStageDisplay[sdKey])
        #expect(settledBounds.width < 0.90)
        #expect(settledBounds.y > 0.0)

        // Double-click toggles back to maximized (0, 0, 1, 1), then back to floating
        await container.handlePresetContainerDoubleClick(paneID: overlayPaneID)
        let maximizedBounds = try #require(container.canvasBoundsOverrideByStageDisplay[sdKey])
        #expect(abs(maximizedBounds.width - 1.0) < 0.001)
        #expect(abs(maximizedBounds.height - 1.0) < 0.001)

        await container.handlePresetContainerDoubleClick(paneID: overlayPaneID)
        let restoredFloating = try #require(container.canvasBoundsOverrideByStageDisplay[sdKey])
        #expect(restoredFloating.width < 0.90)
    }

    @Test("#2 & #3: Tab titles refresh immediately on page change and TabStack overlay restores immediately on Stage switch")
    @MainActor
    func instantTabTitleUpdateAndImmediateOverlayOnStageSwitch() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let pid1: pid_t = 9311
        let pid2: pid_t = 9312
        let wGemini = WindowID(93111)
        let wNotes = WindowID(93121)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.google.Chrome.app.gemini", localizedName: "Gemini", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wGemini, pid: pid1, title: "Gemini — Chat 1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 40, width: 1000, height: 700), isMain: true, isFocused: true)
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wNotes, pid: pid2, title: "Stage 2 Notes", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 800, height: 600))
        ], for: pid2)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage1 = try #require(container.stageManager.activeStageID)
        let stage2 = try await container.stageManager.createStage(name: "Stage 2", switchToNewStage: false)
        try await container.stageManager.moveWindow(wNotes, toStageID: stage2.id, atZIndex: nil)

        _ = try container.stageManager.setStageMode(id: stage1, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let paneID1 = try #require(container.presetPaneTabOverlayController.activeModels.keys.first)
        #expect(container.presetPaneTabOverlayController.activeModels[paneID1]?.tabs.first?.title == "Gemini — Chat 1")

        // Simulate internal SPA title change without window count/order change (#2)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wGemini, pid: pid1, title: "Gemini — Architecture Plan", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 40, width: 1000, height: 700), isMain: true, isFocused: true)
        ], for: pid1)
        await container.windowTracker.refreshNow()
        await waitUntil {
            container.presetPaneTabOverlayController.activeModels[paneID1]?.tabs.first?.title == "Gemini — Architecture Plan"
        }

        #expect(container.presetPaneTabOverlayController.activeModels[paneID1]?.tabs.first?.title == "Gemini — Architecture Plan")

        // Switch away to native Stage 2 then back to TabStack Stage 1 (#3)
        _ = try await container.stageManager.switchToStage(stage2.id, reason: .userAction)
        #expect(container.presetPaneTabOverlayController.isShowing == false)

        _ = try await container.stageManager.switchToStage(stage1, reason: .userAction)
        let restoredPane = try #require(container.presetPaneTabOverlayController.activeModels.values.first)
        #expect(container.presetPaneTabOverlayController.isShowing == true)
        #expect(restoredPane.tabs.contains(where: { $0.windowID == wGemini }))
    }

    @Test("#4: Inactive Stage background activation or focused update popup is isolated without stealing active Stage or focus")
    @MainActor
    func inactiveStagePopupIsolatedWithoutSwitchingOrStealingFocus() async throws {
        let suiteName = "OpenStageR13-Migration-\(UUID().uuidString)"
        let customDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        let freshStore = SettingsPreferencesStore(userDefaults: customDefaults)
        #expect(freshStore.followActivatedWindowStage == false)

        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        #expect(container.preferencesStore.followActivatedWindowStage == false)

        let stage2AppPID: pid_t = 9401
        let capcutPID: pid_t = 9405
        let wStage2 = WindowID(94011)
        let wCapcutMain = WindowID(94051)
        let wCapcutUpdateAlert = WindowID(94052)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: stage2AppPID, bundleIdentifier: "com.google.Chrome", localizedName: "Chrome", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: capcutPID, bundleIdentifier: "com.lemon.lvpro", localizedName: "CapCut", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wStage2, pid: stage2AppPID, title: "Gemini", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 60, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: stage2AppPID)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wCapcutMain, pid: capcutPID, title: "CapCut", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 120, width: 1000, height: 720))
        ], for: capcutPID)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage2ID = try #require(container.stageManager.activeStageID)
        let stage5 = try await container.stageManager.createStage(name: "Stage 5", switchToNewStage: false)
        try await container.stageManager.moveWindow(wCapcutMain, toStageID: stage5.id, atZIndex: nil)

        try await Task.sleep(for: .milliseconds(350))
        #expect(container.stageManager.isolateInactiveAppFocusSteals == true)

        // CapCut in inactive Stage 5 pops up a focused update-failure modal dialog and activates itself
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: stage2AppPID, bundleIdentifier: "com.google.Chrome", localizedName: "Chrome", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: capcutPID, bundleIdentifier: "com.lemon.lvpro", localizedName: "CapCut", isRegularActivationPolicy: true, isHidden: false, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wStage2, pid: stage2AppPID, title: "Gemini", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 60, width: 900, height: 700), isMain: true, isFocused: false)
        ], for: stage2AppPID)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wCapcutMain, pid: capcutPID, title: "CapCut", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 120, width: 1000, height: 720), isMain: false, isFocused: false),
            AXWindowSnapshot(windowID: wCapcutUpdateAlert, pid: capcutPID, title: "Update Failed", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 450, y: 300, width: 420, height: 240), isMain: true, isFocused: true)
        ], for: capcutPID)

        await container.windowTracker.refreshNow()
        await container.handleApplicationActivated(pid: capcutPID)

        #expect(container.stageManager.activeStageID == stage2ID)
        #expect(container.stageManager.stage(for: stage2ID)?.windows.contains(wCapcutUpdateAlert) == false)
        #expect(container.stageManager.stage(for: stage5.id)?.windows.contains(wCapcutUpdateAlert) == true)
        #expect(harness.axClient.focusedWindows.last == wStage2)
    }

    @Test("#5: TitleBarDragDetector 64pt height, observed move drag bridge, Option dock, and drag-reveal tab bar")
    @MainActor
    func floatingWindowDragToTabStackImprovements() {
        #expect(TitleBarDragConfiguration().defaultTitleBarHeight == 64)
        let candidate = DraggedWindowCandidate(
            windowID: 505,
            frame: CGRect(x: 100, y: 100, width: 700, height: 500)
        )
        let hitTester = TrackedWindowHitTester()
        hitTester.update(
            windows: [
                TrackedWindow(
                    windowID: WindowID(505),
                    pid: 5050,
                    bundleIdentifier: "com.example.float",
                    appName: "Float",
                    title: "Unified Toolbar Window",
                    frame: candidate.frame,
                    displayStableKey: "main",
                    displayID: 1,
                    isMinimized: false,
                    isFocused: true,
                    isMain: true,
                    isFullscreen: false,
                    isHiddenByApp: false,
                    fingerprint: WindowFingerprint(
                        bundleIdentifier: "com.example.float",
                        processName: "Float",
                        role: "AXWindow",
                        subrole: "AXStandardWindow",
                        axIdentifier: nil,
                        normalizedTitle: "Unified Toolbar Window",
                        approximateSize: CGSize(width: 700, height: 500)
                    ),
                    lastSeenAt: Date(),
                    documentURL: nil
                )
            ],
            activeStageZOrder: [WindowID(505)]
        )
        let detector = TitleBarDragDetector(hitTester: hitTester)
        // y = 152 is 52pt below top edge -> hit-tested with 64pt default toolbar height
        #expect(detector.isPointInDraggableTitleBar(CGPoint(x: 240, y: 152), window: candidate) == true)

        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let coordinator = DragInteractionCoordinator(
            detector: detector,
            desktopExposure: harness.container.desktopExposureMonitor,
            screenBoundsProvider: FakeScreenBoundsProvider(frames: [CGRect(x: 0, y: 0, width: 1440, height: 900)])
        )
        let began = coordinator.processObservedWindowMove(
            window: candidate,
            previousFrame: candidate.frame,
            currentFrame: CGRect(x: 112, y: 106, width: 700, height: 500),
            location: CGPoint(x: 252, y: 158)
        )
        #expect(began?.kind == .began)
        #expect(coordinator.isDragging == true)

        let ended = coordinator.processPointerEvent(
            kind: .leftMouseUp,
            location: CGPoint(x: 252, y: 158),
            modifiers: [.option]
        )
        #expect(ended?.kind == .ended)
        #expect(coordinator.isDragging == false)

        // Holding Option lets a floating popup dock into an occupied pane anywhere inside its frame
        let occupiedPaneID = UUID()
        let occupiedPane = BentoSolvedPane(
            id: occupiedPaneID,
            frame: CGRect(x: 0, y: 25, width: 1440, height: 875),
            tabBarFrame: CGRect(x: 0, y: 25, width: 1440, height: 28),
            contentFrame: CGRect(x: 0, y: 53, width: 1440, height: 847),
            runtime: BentoPaneRuntimeState(id: occupiedPaneID, title: "Main", windowIDs: [WindowID(501)], activeTabIndex: 0),
            activeWindowID: WindowID(501),
            inactiveWindowIDs: []
        )
        let optRes = TabStackDropZoneResolver.resolveFloatingDockZone(
            point: CGPoint(x: occupiedPane.contentFrame.midX, y: occupiedPane.contentFrame.midY),
            in: occupiedPane,
            tabBarDockRect: CGRect(x: 0, y: 25, width: 1440, height: 110),
            isLockedStructure: false,
            splitDropZoneFraction: 0.22,
            optionPressed: true
        )
        #expect(optRes?.target == .joinAsTab(paneID: occupiedPaneID))

        let overlayCtrl = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlayCtrl.teardown() }
        overlayCtrl.hideSingleWindowTabBar = true
        let layout = BentoSolvedLayout(
            presetID: UUID(),
            isLockedStructure: false,
            panes: [occupiedPane],
            splitHandles: [],
            windowMutations: []
        )
        overlayCtrl.show(layout: layout, primaryDisplayHeight: 900)
        #expect(overlayCtrl.activePanels.isEmpty)

        overlayCtrl.forceRevealTabBarsForDrag = true
        overlayCtrl.show(layout: layout, primaryDisplayHeight: 900)
        #expect(overlayCtrl.activePanels[occupiedPaneID] != nil)

        overlayCtrl.clearAllDropHighlights()
        #expect(overlayCtrl.forceRevealTabBarsForDrag == false)
        #expect(overlayCtrl.activePanels.isEmpty)
    }

    @Test("#6: Redesigned SnapDeck outer tiles are orthogonal with zero duplicate actions across submenus and migrate legacy preset configs")
    @MainActor
    func redesignedSnapDeckOrthogonalityAndMigration() throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        harness.container.preferencesStore.languageOverride = .english
        let live = harness.container.injectedLiveStagesConfiguration(from: .twoRingPreset)
        #expect(live.validate().isEmpty)
        #expect(live.outerSectors.map(\.label).prefix(5) == [
            "Maximize", "Proportions…", "Window…", "Send to…", "Switch Stage…"
        ])
        #expect(live.outerSectors[6].label == "Workspaces & AI…")
        #expect(live.outerSectors[7].label == "Open Settings")

        // Collect all leaf actions across every outer tile and submenu (excluding primary tile 0 top action == subItems[0])
        var seenLeafActions: [SnapWheelActionTarget] = []
        for (idx, tile) in live.outerSectors.enumerated() {
            if tile.subItems.isEmpty {
                seenLeafActions.append(tile.action)
            } else {
                for sub in tile.subItems {
                    seenLeafActions.append(sub.action)
                }
                if idx != 0, tile.action != .submenuOnly {
                    seenLeafActions.append(tile.action)
                }
            }
        }
        #expect(Set(seenLeafActions).count == seenLeafActions.count)

        // Legacy outer-deck preset upgrades cleanly on load while preserving user's inner customization
        let dir = try makeTempDir("snap-upgrade")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = AppSupportPaths(rootURL: dir)
        var oldConfig = SnapWheelConfiguration.twoRingPreset
        oldConfig.sectors[0].label = "My Top Custom"
        oldConfig.outerSectors = [
            "Maximize", "More Actions…", "Retile", "Move to Stage…",
            "Switch Stage…", "Open Settings", "Workspaces & AI…", "Window Modes…"
        ].enumerated().map { idx, label in
            SnapWheelSector(orderIndex: idx, label: label, action: .snapZone(.maximize))
        }
        let writer = SnapWheelConfigStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        try writer.update(oldConfig, persist: true)

        let upgrader = SnapWheelConfigStore(
            paths: paths,
            durableFile: DurableFile(useFullFsync: false),
            fallbackConfiguration: .twoRingPreset,
            legacyUpgradeTarget: .twoRingPreset
        )
        try upgrader.load()
        #expect(upgrader.configuration.sectors[0].label == "My Top Custom")
        #expect(upgrader.configuration.outerSectors.map(\.label) == SnapWheelConfiguration.twoRingPreset.outerSectors.map(\.label))
    }

    @Test("#7: Auto-updating app relaunch attaches delayed regular PID and returns to its original inactive Stage instead of leaking into active Stage")
    @MainActor
    func relaunchedAppAttachesAndReturnsToOriginStage() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let pidStage1: pid_t = 9370
        let wStage1 = WindowID(93701)
        let pidOldDoubao: pid_t = 9380
        let wOldDoubao = WindowID(93801)
        let pidNewDoubao: pid_t = 9381
        let wNewDoubao = WindowID(93811)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pidStage1,
                bundleIdentifier: "com.tencent.xinWeChat",
                localizedName: "WeChat",
                isRegularActivationPolicy: true,
                isActive: true
            ),
            RunningApplicationDescriptor(
                pid: pidOldDoubao,
                bundleIdentifier: "com.bot.pc.doubao",
                localizedName: "Doubao",
                isRegularActivationPolicy: true,
                isActive: false
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wStage1,
                pid: pidStage1,
                title: "WeChat",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 40, y: 40, width: 800, height: 600),
                isMain: true,
                isFocused: true
            )
        ], for: pidStage1)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wOldDoubao,
                pid: pidOldDoubao,
                title: "Doubao",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 100, y: 60, width: 900, height: 680),
                isMain: true,
                isFocused: false
            )
        ], for: pidOldDoubao)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage1ID = try #require(container.stageManager.activeStageID)
        let stage2 = try await container.stageManager.createStage(name: "Stage 2")
        try await container.stageManager.moveWindow(wOldDoubao, toStageID: stage2.id)

        #expect(container.stageManager.activeStageID == stage1ID)
        #expect(container.stageManager.stage(for: stage2.id)?.windows.contains(wOldDoubao) == true)

        // Simulate Doubao self-updating: old PID closes its window and exits, new PID starts
        // briefly as accessory/background before promoting to `.regular` with a new windowID.
        harness.axClient.setWindows([], for: pidOldDoubao)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pidStage1,
                bundleIdentifier: "com.tencent.xinWeChat",
                localizedName: "WeChat",
                isRegularActivationPolicy: true,
                isActive: true
            ),
            RunningApplicationDescriptor(
                pid: pidNewDoubao,
                bundleIdentifier: "com.bot.pc.doubao",
                localizedName: "Doubao",
                isRegularActivationPolicy: false,
                isActive: false
            )
        ])
        await container.windowTracker.refreshAll()
        await waitUntil {
            container.stageManager.stage(for: stage2.id)?.windows.contains(wOldDoubao) == false
        }
        #expect(container.stageManager.stage(for: stage2.id)?.windows.contains(wOldDoubao) == false)
        #expect(container.stageManager.recentClosedOriginStageID(forBundleIdentifier: "com.bot.pc.doubao") == stage2.id)

        // Now new Doubao promotes to `.regular` and creates its updated window
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pidStage1,
                bundleIdentifier: "com.tencent.xinWeChat",
                localizedName: "WeChat",
                isRegularActivationPolicy: true,
                isActive: true
            ),
            RunningApplicationDescriptor(
                pid: pidNewDoubao,
                bundleIdentifier: "com.bot.pc.doubao",
                localizedName: "Doubao",
                isRegularActivationPolicy: true,
                isActive: false
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wNewDoubao,
                pid: pidNewDoubao,
                title: "Doubao",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 120, y: 80, width: 920, height: 700),
                isMain: true,
                isFocused: false
            )
        ], for: pidNewDoubao)

        // Unattached regular PID reconciler must discover & track the updated process without a manual full refresh
        await container.windowTracker.reconcileUnattachedRegularApplications()
        await waitUntil {
            container.stageManager.stage(for: stage2.id)?.windows.contains(wNewDoubao) == true
        }

        #expect(container.windowTracker.windows.contains(where: { $0.windowID == wNewDoubao }) == true)
        #expect(container.stageManager.activeStageID == stage1ID)
        #expect(container.stageManager.stage(for: stage1ID)?.windows.contains(wNewDoubao) == false)
        #expect(container.stageManager.stage(for: stage2.id)?.windows.contains(wNewDoubao) == true)
    }

    @Test("#8: Chrome-style tab drag stays unobstructed by frosted drop overlay and reorders narrow icon tabs by chip midpoints")
    @MainActor
    func chromeStyleTabDragUnobstructedAndIconReorder() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let pid: pid_t = 9390
        let w1 = WindowID(93901)
        let w2 = WindowID(93902)
        let w3 = WindowID(93903)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pid,
                bundleIdentifier: "com.apple.Safari",
                localizedName: "Safari",
                isRegularActivationPolicy: true,
                isActive: true
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "Tab 1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 25, width: 900, height: 700), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid, title: "Tab 2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 25, width: 900, height: 700), isMain: false, isFocused: false),
            AXWindowSnapshot(windowID: w3, pid: pid, title: "Tab 3", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 25, width: 900, height: 700), isMain: false, isFocused: false)
        ], for: pid)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let overlay = container.presetPaneTabOverlayController
        let dropOverlay = container.tabStackDropOverlayController
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let primaryHeight = mon.frame.height
        let paneID = try #require(overlay.activeModels.keys.first)
        let model = try #require(overlay.activeModels[paneID])

        // Dragging inside the source tab strip must NOT show the frosted drop overlay
        let stripCG = CGPoint(x: model.cgTabBarFrame.midX, y: model.cgTabBarFrame.midY)
        let stripAppKit = CGPoint(x: stripCG.x, y: primaryHeight - stripCG.y)
        overlay.handleTabDragChanged(
            sourcePaneID: paneID,
            windowID: w1,
            globalAppKitPoint: stripAppKit,
            optionPressed: false
        )
        #expect(dropOverlay.activeModel == nil)
        #expect(overlay.dropHighlights.isEmpty)

        // When dragging onto pane contentArea, frosted drop preview stays strictly inside contentFrame (disjoint from tabBarFrame)
        let contentMidY = model.cgTabBarFrame.maxY + 260
        let samplePane = BentoSolvedPane(
            id: paneID,
            frame: CGRect(x: 0, y: model.cgTabBarFrame.minY, width: mon.frame.width, height: 760),
            tabBarFrame: model.cgTabBarFrame,
            contentFrame: CGRect(x: 0, y: model.cgTabBarFrame.maxY, width: mon.frame.width, height: 760 - model.cgTabBarFrame.height),
            runtime: BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: [w1, w2, w3], activeTabIndex: 0),
            activeWindowID: w1,
            inactiveWindowIDs: [w2, w3]
        )
        let edgeSplitRes = TabStackDropResolution(
            target: .split(targetPaneID: paneID, axis: .horizontal, slot: .first, ratio: 0.5, zonePercent: 25),
            highlight: .split,
            sourcePaneWillClose: false,
            previewCGFrame: samplePane.frame,
            showSwapZone: true,
            splitZonePercent: 25
        )
        dropOverlay.showDropPreview(for: edgeSplitRes, pane: samplePane, primaryDisplayHeight: primaryHeight, language: .english)
        let activeDrop = try #require(dropOverlay.activeModel)
        #expect(activeDrop.paneCGFrame.intersects(samplePane.tabBarFrame) == false)
        #expect(activeDrop.paneCGFrame == samplePane.contentFrame)
        #expect(contentMidY > model.cgTabBarFrame.maxY)

        // Returning cursor back inside the tab strip immediately dismisses frosted drop overlay
        overlay.handleTabDragChanged(
            sourcePaneID: paneID,
            windowID: w1,
            globalAppKitPoint: stripAppKit,
            optionPressed: false
        )
        #expect(dropOverlay.activeModel == nil)

        // Narrow 28pt icon-only tabs reorder accurately even on small 34pt movement using measured chip midpoints
        let narrowTabs = [
            PresetPaneTabItemModel(windowID: w1, title: "1", isActive: true),
            PresetPaneTabItemModel(windowID: w2, title: "2", isActive: false),
            PresetPaneTabItemModel(windowID: w3, title: "3", isActive: false)
        ]
        let narrowFrames: [WindowID: CGRect] = [
            w1: CGRect(x: 0, y: 0, width: 28, height: 28),
            w2: CGRect(x: 32, y: 0, width: 28, height: 28),
            w3: CGRect(x: 64, y: 0, width: 28, height: 28)
        ]
        #expect(PresetPaneTabOverlayController.computeReorderTargetIndex(
            sourceIndex: 0, tabs: narrowTabs, chipFrames: narrowFrames, delta: 34, isVertical: false
        ) == 1)
        #expect(PresetPaneTabOverlayController.computeReorderTargetIndex(
            sourceIndex: 0, tabs: narrowTabs, chipFrames: narrowFrames, delta: 68, isVertical: false
        ) == 2)
        #expect(PresetPaneTabOverlayController.computeReorderTargetIndex(
            sourceIndex: 2, tabs: narrowTabs, chipFrames: narrowFrames, delta: -68, isVertical: false
        ) == 0)

        // Vertical rail symmetrical midpoint check
        let verticalFrames: [WindowID: CGRect] = [
            w1: CGRect(x: 0, y: 0, width: 28, height: 28),
            w2: CGRect(x: 0, y: 32, width: 28, height: 28),
            w3: CGRect(x: 0, y: 64, width: 28, height: 28)
        ]
        #expect(PresetPaneTabOverlayController.computeReorderTargetIndex(
            sourceIndex: 0, tabs: narrowTabs, chipFrames: verticalFrames, delta: 35, isVertical: true
        ) == 1)

        // Wide horizontal tabs (~100pt): require crossing neighbor midpoint (>50% edge overlap)
        let wideTabs = Array(narrowTabs.prefix(2))
        let wideFrames: [WindowID: CGRect] = [
            w1: CGRect(x: 0, y: 0, width: 100, height: 28),
            w2: CGRect(x: 104, y: 0, width: 100, height: 28)
        ]
        #expect(PresetPaneTabOverlayController.computeReorderTargetIndex(
            sourceIndex: 0, tabs: wideTabs, chipFrames: wideFrames, delta: 20, isVertical: false
        ) == 0)
        #expect(PresetPaneTabOverlayController.computeReorderTargetIndex(
            sourceIndex: 0, tabs: wideTabs, chipFrames: wideFrames, delta: 90, isVertical: false
        ) == 1)
    }

    @Test("#9: Accessibility permission loss dismisses detached TabBars without pruning pane state, and live container drag moves only visible active tab")
    @MainActor
    func accessibilityLossHidesDetachedTabBarsAndLiveContainerDragMovesOnlyActiveTab() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let pid1: pid_t = 9391
        let pid2: pid_t = 9392
        let w1 = WindowID(93911)
        let w2 = WindowID(93921)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pid1,
                bundleIdentifier: "com.example.alpha",
                localizedName: "Alpha",
                isRegularActivationPolicy: true,
                isActive: true
            ),
            RunningApplicationDescriptor(
                pid: pid2,
                bundleIdentifier: "com.example.beta",
                localizedName: "Beta",
                isRegularActivationPolicy: true,
                isActive: false
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: w1,
                pid: pid1,
                title: "Alpha Main",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 80, y: 80, width: 1000, height: 700),
                isMain: true,
                isFocused: true
            )
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: w2,
                pid: pid2,
                title: "Beta Tab",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 80, y: 80, width: 1000, height: 700),
                isMain: true,
                isFocused: false
            )
        ], for: pid2)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let overlayPaneID = try #require(container.presetPaneTabOverlayController.activeModels.keys.first)
        let initialPaneState = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?[overlayPaneID])
        #expect(Set(initialPaneState.windowIDs) == Set([w1, w2]))
        let activeTabID = try #require(initialPaneState.activeWindowID)
        let inactiveTabID = activeTabID == w1 ? w2 : w1

        // Live container drag only dispatches AX frames to the visible active tab window, leaving inactive tabs parked.
        let preDragHistoryCount = harness.axClient.setFrameHistory.count
        container.handlePresetContainerDragChanged(paneID: overlayPaneID, translation: CGSize(width: 60, height: 80))
        await waitUntil(timeoutMs: 1000) {
            harness.axClient.setFrameHistory.count > preDragHistoryCount
        }
        try? await Task.sleep(for: .milliseconds(30))
        let dragMovedIDs = Set(harness.axClient.setFrameHistory.dropFirst(preDragHistoryCount).map(\.windowID))
        #expect(dragMovedIDs.contains(activeTabID))
        #expect(!dragMovedIDs.contains(inactiveTabID))
        await container.handlePresetContainerDragEnded(paneID: overlayPaneID, translation: CGSize(width: 60, height: 80))

        // Losing Accessibility pauses tracking, dismisses detached TabBars, and preserves stored pane state even if retile runs.
        harness.tccChecker.setAccessibilityTrusted(false)
        _ = harness.permissionsManager.refreshSyncAccessibilityAndScreenRecording()
        await waitUntil(timeoutMs: 1000) {
            container.windowTracker.isPausedForPermissionLoss
        }
        #expect(container.presetPaneTabOverlayController.activeModels.isEmpty)

        await container.retileActiveStage()
        container.refreshActiveOverlaysFromStoredState()
        #expect(container.presetPaneTabOverlayController.activeModels.isEmpty)
        let preservedPaneState = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?[overlayPaneID])
        #expect(Set(preservedPaneState.windowIDs) == Set([w1, w2]))

        // Recovering Accessibility restores tracking and re-presents the aligned TabBar overlay.
        harness.tccChecker.setAccessibilityTrusted(true)
        _ = harness.permissionsManager.refreshSyncAccessibilityAndScreenRecording()
        await waitUntil(timeoutMs: 2000) {
            !container.windowTracker.isPausedForPermissionLoss &&
            !container.presetPaneTabOverlayController.activeModels.isEmpty
        }
        #expect(!container.windowTracker.isPausedForPermissionLoss)
        #expect(!container.presetPaneTabOverlayController.activeModels.isEmpty)
    }

    @Test("#10: Clicking an inactive-Stage app in macOS system menu bar or Dock jumps back to its Stage while background activations stay isolated")
    @MainActor
    func menuBarOrDockClickJumpsBackToInactiveStageWhileBackgroundStealsStayIsolated() async throws {
        // Part 1: Deterministic geometry and WindowServer chrome hit-testing (including Thaw shadow exclusion).
        let tracker = SystemChromeClickTracker()
        let monitors = [
            SystemChromeClickTracker.CachedMonitor(
                frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                safeArea: CGRect(x: 0, y: 30, width: 2560, height: 1410)
            )
        ]
        tracker.updateCachedMonitors(monitors)
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let baseUptime = ProcessInfo.processInfo.systemUptime

        // Top macOS menu bar click records synchronously.
        #expect(tracker.recordFastGeometryClick(atCGPoint: CGPoint(x: 2100, y: 14), uptime: baseUptime) == true)
        #expect(tracker.hasRecentSystemChromeClick(within: 2.0, now: baseUptime + 0.2) == true)

        // Clicking TabBar at y=32 under Thaw's full-width 5px top shadow (layer 24, (0,0,2560,35)) must NOT trigger system chrome and must clear prior click on mouseDown.
        let thawShadow = [
            SystemChromeClickTracker.WindowServerEntry(
                ownerPID: 3942,
                layer: 24,
                bounds: CGRect(x: 0, y: 0, width: 2560, height: 35),
                alpha: 1.0
            )
        ]
        #expect(
            SystemChromeClickTracker.isWindowServerSystemChromeHit(
                CGPoint(x: 900, y: 32),
                windows: thawShadow,
                selfPID: selfPID,
                monitors: monitors
            ) == false
        )
        #expect(
            tracker.recordResolvedClick(
                atCGPoint: CGPoint(x: 900, y: 32),
                isDown: true,
                isWindowServerSystemChrome: false,
                uptime: baseUptime + 0.3
            ) == false
        )
        #expect(tracker.hasRecentSystemChromeClick(within: 2.0, now: baseUptime + 0.31) == false)

        // Secondary Thaw/Ice expanded bar (layer 25), tray NSMenu dropdown (layer 101), and auto-hidden Dock (layer 20) DO count as system chrome; OpenStage's own layer-101 HUD does not.
        #expect(
            SystemChromeClickTracker.isWindowServerSystemChromeHit(
                CGPoint(x: 1750, y: 46),
                windows: [
                    SystemChromeClickTracker.WindowServerEntry(
                        ownerPID: 3942,
                        layer: 25,
                        bounds: CGRect(x: 1600, y: 35, width: 400, height: 28),
                        alpha: 1.0
                    )
                ],
                selfPID: selfPID,
                monitors: monitors
            ) == true
        )
        #expect(
            SystemChromeClickTracker.isWindowServerSystemChromeHit(
                CGPoint(x: 1850, y: 120),
                windows: [
                    SystemChromeClickTracker.WindowServerEntry(
                        ownerPID: 15737,
                        layer: 101,
                        bounds: CGRect(x: 1800, y: 35, width: 220, height: 260),
                        alpha: 1.0
                    )
                ],
                selfPID: selfPID,
                monitors: monitors
            ) == true
        )
        #expect(
            SystemChromeClickTracker.isWindowServerSystemChromeHit(
                CGPoint(x: 900, y: 1410),
                windows: [
                    SystemChromeClickTracker.WindowServerEntry(
                        ownerPID: 600,
                        layer: 20,
                        bounds: CGRect(x: 500, y: 1380, width: 800, height: 60),
                        alpha: 1.0
                    )
                ],
                selfPID: selfPID,
                monitors: monitors
            ) == true
        )
        #expect(
            SystemChromeClickTracker.isWindowServerSystemChromeHit(
                CGPoint(x: 500, y: 500),
                windows: [
                    SystemChromeClickTracker.WindowServerEntry(
                        ownerPID: selfPID,
                        layer: 101,
                        bounds: CGRect(x: 200, y: 200, width: 600, height: 600),
                        alpha: 1.0
                    )
                ],
                selfPID: selfPID,
                monitors: monitors
            ) == false
        )

        // Part 2: AppContainer + StageManager integration (followActivatedWindowStage == false by default).
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        #expect(container.preferencesStore.followActivatedWindowStage == false)

        let wechatPID: pid_t = 9501
        let kittyPID: pid_t = 9502
        let capcutPID: pid_t = 9505
        let wWeChat = WindowID(95011)
        let wKitty = WindowID(95021)
        let wCapCut = WindowID(95051)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: wechatPID, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: kittyPID, bundleIdentifier: "net.kovidgoyal.kitty", localizedName: "kitty", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: capcutPID, bundleIdentifier: "com.lemon.lvpro", localizedName: "CapCut", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWeChat, pid: wechatPID, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 100, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: wechatPID)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wKitty, pid: kittyPID, title: "tmux", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 120, width: 1000, height: 720), isMain: false, isFocused: false)
        ], for: kittyPID)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wCapCut, pid: capcutPID, title: "CapCut", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 140, y: 140, width: 1000, height: 720), isMain: false, isFocused: false)
        ], for: capcutPID)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage1ID = try #require(container.stageManager.activeStageID)
        let stage2 = try await container.stageManager.createStage(name: "Stage 2", switchToNewStage: false)
        let stage5 = try await container.stageManager.createStage(name: "Stage 5", switchToNewStage: false)
        try await container.stageManager.moveWindow(wKitty, toStageID: stage2.id, atZIndex: nil)
        try await container.stageManager.moveWindow(wCapCut, toStageID: stage5.id, atZIndex: nil)
        _ = try await container.stageManager.switchToStage(stage2.id, scope: .global, reason: .userAction)
        try await Task.sleep(for: .milliseconds(350))

        // Background WeChat activation WITHOUT system chrome click stays on Stage 2.
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: wechatPID, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isHidden: false, isActive: true),
            RunningApplicationDescriptor(pid: kittyPID, bundleIdentifier: "net.kovidgoyal.kitty", localizedName: "kitty", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: capcutPID, bundleIdentifier: "com.lemon.lvpro", localizedName: "CapCut", isRegularActivationPolicy: true, isActive: false)
        ])
        await container.handleApplicationActivated(pid: wechatPID)
        #expect(container.stageManager.activeStageID == stage2.id)

        // Clicking WeChat icon in macOS top menu bar (Display 101 top chrome: y=14) jumps from Stage 2 back to Stage 1.
        #expect(container.systemChromeClickTracker.recordFastGeometryClick(atCGPoint: CGPoint(x: 1700, y: 14)) == true)
        await container.handleApplicationActivated(pid: wechatPID)
        #expect(container.stageManager.activeStageID == stage1ID)
        #expect(harness.axClient.focusedWindows.last == wWeChat)

        // Switching back to Stage 2 and clicking inside a Stage 2 window immediately clears the recent system-chrome click,
        // so subsequent background activations from Stage 5 remain isolated.
        _ = try await container.stageManager.switchToStage(stage2.id, scope: .global, reason: .userAction)
        try await Task.sleep(for: .milliseconds(350))
        #expect(
            container.recordObservedPointerClickForSystemChrome(
                atCGPoint: CGPoint(x: 400, y: 400),
                isDown: true,
                windowServerWindows: [
                    SystemChromeClickTracker.WindowServerEntry(
                        ownerPID: kittyPID,
                        layer: 0,
                        bounds: CGRect(x: 0, y: 25, width: 1920, height: 1055),
                        alpha: 1.0
                    )
                ]
            ) == false
        )
        #expect(container.hasRecentSystemChromeActivationClick() == false)
        await container.handleApplicationActivated(pid: capcutPID)
        #expect(container.stageManager.activeStageID == stage2.id)

        // Dual-display edge case: Stage 1 active on Display 202 while Display 101 shows Stage 2 and owns hidden wWeChat;
        // clicking menu bar + activating WeChat still switches Display 101 back to Stage 1 even if AX returned no windows while hidden.
        let connectedMonitors = container.activeNonMirroredMonitors()
        let mon101 = try #require(connectedMonitors.first(where: { $0.displayID == 101 }))
        let mon202 = try #require(connectedMonitors.first(where: { $0.displayID == 202 }))
        _ = try await container.stageManager.switchToStage(stage1ID, scope: .display(mon202.stableKey), reason: .userAction)
        _ = try await container.stageManager.switchToStage(stage2.id, scope: .display(mon101.stableKey), reason: .userAction)
        #expect(container.stageManager.activeStageID(forDisplayKey: mon101.stableKey) == stage2.id)
        #expect(container.stageManager.activeStageID(forDisplayKey: mon202.stableKey) == stage1ID)

        harness.axClient.setWindows([], for: wechatPID)
        await container.windowTracker.refreshAll()
        #expect(container.systemChromeClickTracker.recordFastGeometryClick(atCGPoint: CGPoint(x: 1700, y: 14)) == true)
        await container.handleApplicationActivated(pid: wechatPID)
        #expect(container.stageManager.activeStageID(forDisplayKey: mon101.stableKey) == stage1ID)
    }

    @Test("#11: Window ignoring NSRunningApplication.hide() (canHide == false, e.g. CC Switch) falls back to per-window park/AXMinimize and restores cleanly without affecting normal Zero-Dock apps")
    @MainActor
    func hideImmuneWindowEscalatesToPerWindowParkOrMinimizeAndRestoresCleanly() async throws {
        let displayBounds = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let normalPID: pid_t = 9601
        let stubbornPID: pid_t = 9602
        let wNormal = WindowID(96011)
        let wStubborn = WindowID(96021)

        let driverSpy = HideImmuneVisibilityDriverSpy()
        driverSpy.setStatus(.visible, for: normalPID)
        driverSpy.setStatus(.visible, for: stubbornPID)

        let axSpy = HideImmuneAXClientSpy()
        axSpy.setClampBounds(displayBounds)
        axSpy.setWindows([
            AXWindowSnapshot(windowID: wNormal, pid: normalPID, title: "Normal", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 100, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: normalPID)
        axSpy.setWindows([
            AXWindowSnapshot(windowID: wStubborn, pid: stubbornPID, title: "CC Switch", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 675), isMain: true, isFocused: false)
        ], for: stubbornPID)

        let parker = LiveWindowFrameParker(
            axClient: axSpy,
            pidLookup: { wid in
                if wid == wNormal { return normalPID }
                if wid == wStubborn { return stubbornPID }
                return nil
            },
            desktopBoundsProvider: { displayBounds }
        )

        let controller = LiveWindowVisibilityController(
            axClient: axSpy,
            appVisibilityDriver: driverSpy,
            frameParker: parker,
            onScreenWindowChecker: { wid in
                wid == wStubborn && !axSpy.isWindowMinimized(wid)
            }
        )
        controller.setRetryDelaysForTesting(declinedHideMs: [10], unhideRestoreMs: [10], postHideVerifyMs: 20)
        controller.registerWindows([wNormal: normalPID, wStubborn: stubbornPID])

        // Normal app hides cleanly with NSRunningApplication.hide() and Zero-Dock (no AXMinimize).
        #expect(controller.miniaturize(windowID: wNormal, fallbackOriginalFrame: PersistedRect(x: 100, y: 100, width: 900, height: 700)) == true)
        try await Task.sleep(for: .milliseconds(60))
        #expect(driverSpy.visibilityStatus(for: normalPID) == .hidden)
        #expect(axSpy.setMinimizedHistory.isEmpty)

        // Hide-immune app (canHide == false, still onscreen despite app.isHidden == true) escalates to park -> clamped -> AXMinimize.
        controller.prepareTransition(incomingWindowIDs: [wNormal], windowPIDs: [wNormal: normalPID, wStubborn: stubbornPID])
        #expect(controller.miniaturize(windowID: wStubborn, fallbackOriginalFrame: PersistedRect(x: 0, y: 60, width: 900, height: 675)) == true)
        await waitUntil(timeoutMs: 1000) {
            axSpy.setMinimizedHistory.contains(where: { $0.windowID == wStubborn && $0.minimized })
        }
        #expect(axSpy.isWindowMinimized(wStubborn) == true)
        #expect(driverSpy.hideCount(for: stubbornPID) == 1)

        // Switching back unminimizes wStubborn cleanly and marks it as recently unminimized so TabStack retains its tab.
        controller.prepareTransition(incomingWindowIDs: [wStubborn], windowPIDs: [wNormal: normalPID, wStubborn: stubbornPID])
        #expect(controller.unminiaturize(windowID: wStubborn, fallbackOriginalFrame: PersistedRect(x: 0, y: 60, width: 900, height: 675)) == true)
        #expect(axSpy.isWindowMinimized(wStubborn) == false)
        #expect(axSpy.setMinimizedHistory.last?.windowID == wStubborn)
        #expect(axSpy.setMinimizedHistory.last?.minimized == false)
        #expect(controller.wasWindowRecentlyUnminimized(wStubborn, within: 1.5) == true)

        // Subsequent hide of the known hide-immune window skips app.hide() and minimizes immediately.
        controller.prepareTransition(incomingWindowIDs: [wNormal], windowPIDs: [wNormal: normalPID, wStubborn: stubbornPID])
        #expect(controller.miniaturize(windowID: wStubborn, fallbackOriginalFrame: PersistedRect(x: 0, y: 60, width: 900, height: 675)) == true)
        #expect(driverSpy.hideCount(for: stubbornPID) == 1)
        #expect(axSpy.isWindowMinimized(wStubborn) == true)
    }
}
