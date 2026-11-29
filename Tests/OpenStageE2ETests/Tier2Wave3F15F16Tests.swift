import AppKit
import OpenStage
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import CoreGraphics
import Foundation
import Testing

@Suite("Tier 2 Boundary & Negative Tests (Wave 3: M5 F15 & M6 F16)")
struct Tier2Wave3F15F16Tests {

    // MARK: - F15: SnapWheel Radial Overlay & Switcher (ScreenCaptureKit) (6 Tests)

    @Test("T2-F15-01: SnapWheel center dead-zone cancels cleanly with 0 dispatched actions and 0 frame writes")
    @MainActor
    func snapWheelDeadZoneCenterCancel() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1501,
            pid: 501,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Docs",
            frame: CGRect(x: 100, y: 100, width: 900, height: 700),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )

        let harness = E2EM5Harness(
            prefix: "t2f1501",
            monitors: [monitor],
            initialWindows: [w1],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        try await harness.stageManager.bootstrap()

        let shown = harness.snapWheelController.show(
            atAppKitPoint: CGPoint(x: 960, y: 540),
            monitor: monitor,
            targetWindowID: w1.windowID
        )
        #expect(shown == true)
        #expect(harness.snapWheelController.isShowing == true)
        #expect(harness.snapWheelController.selectionState == .deadZone)

        // Move inside center dead-zone (r = hypot(10, 12) ≈ 15.62 < deadZoneRadius 28.0).
        harness.snapWheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 10, y: 12))
        #expect(harness.snapWheelController.selectionState.isDeadZone == true)

        let firstOutcome = await harness.snapWheelController.commitSelection()
        #expect(firstOutcome == .cancelled)
        #expect(harness.snapWheelController.isShowing == false)
        #expect(harness.actionDispatcher.dispatchedActions.isEmpty)
        #expect(harness.applier.appliedFrames.isEmpty)

        // Re-open, hover an inner sector briefly, then return back inside dead-zone before release.
        let shownAgain = harness.snapWheelController.show(
            atAppKitPoint: CGPoint(x: 960, y: 540),
            monitor: monitor,
            targetWindowID: w1.windowID
        )
        #expect(shownAgain == true)

        harness.snapWheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 0, y: 50))
        #expect(harness.snapWheelController.selectionState.activeInnerIndex == 0)

        harness.advanceWheelUptime(by: 0.03)
        harness.snapWheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 0, y: 10))
        #expect(harness.snapWheelController.selectionState == .deadZone)

        let secondOutcome = await harness.snapWheelController.commitSelection()
        #expect(secondOutcome == .cancelled)
        #expect(harness.snapWheelController.isShowing == false)
        #expect(harness.actionDispatcher.dispatchedActions.isEmpty)
        #expect(harness.applier.appliedFrames.isEmpty)
    }

    @Test("T2-F15-02: SnapWheel outer-ring submenu anti-misfire rejects diagonal sweep and holds parent lock until dwell")
    @MainActor
    func snapWheelOuterSubmenuAntiMisfireDiagonalCut() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1502,
            pid: 502,
            title: "Editor",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )

        let harness = E2EM5Harness(
            prefix: "t2f1502",
            monitors: [monitor],
            initialWindows: [w1],
            focusedWindowID: w1.windowID,
            initialWheelUptime: 100.0
        )
        defer { harness.teardown() }

        try await harness.stageManager.bootstrap()

        let shown = harness.snapWheelController.show(
            atAppKitPoint: CGPoint(x: 960, y: 540),
            monitor: monitor,
            targetWindowID: w1.windowID
        )
        #expect(shown == true)

        // Enter inner Sector 0 (12 o'clock, r = 50 < innerRingRadius 72).
        harness.snapWheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 0, y: 50))
        #expect(harness.snapWheelController.selectionState.activeInnerIndex == 0)
        #expect(harness.snapWheelController.selectionState.activeSubIndex == nil)

        // Rapidly sweep diagonally across Sector 0 -> Sector 1 (45° = π/4) into outer radius (r ≈ 91.9 >= 72) in 20ms (< 90ms dwell).
        harness.advanceWheelUptime(by: 0.02)
        harness.snapWheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 65, y: 65))
        #expect(harness.snapWheelController.selectionState.activeInnerIndex == 1)
        #expect(harness.snapWheelController.selectionState.activeSubIndex == nil)
        if case .outerSubmenu = harness.snapWheelController.selectionState {
            Issue.record("Rapid diagonal sweep across sectors must not lock outerSubmenu immediately.")
        }

        // Now return to dead-zone, enter Sector 0 cleanly, dwell >= 90ms, and move radially into Sector 0's outer submenu.
        harness.advanceWheelUptime(by: 0.05)
        harness.snapWheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 0, y: 10))
        #expect(harness.snapWheelController.selectionState == .deadZone)

        harness.advanceWheelUptime(by: 0.05)
        harness.snapWheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 0, y: 50))
        #expect(harness.snapWheelController.selectionState.activeInnerIndex == 0)

        harness.advanceWheelUptime(by: 0.06)
        harness.snapWheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 0, y: 51))
        harness.advanceWheelUptime(by: 0.06)
        harness.snapWheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 0, y: 52))

        harness.advanceWheelUptime(by: 0.02)
        harness.snapWheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 0, y: 100))
        #expect(harness.snapWheelController.selectionState.activeInnerIndex == 0)
        #expect(harness.snapWheelController.selectionState.activeSubIndex != nil)

        // Diagonal/tangential cut in outer ring toward Sector 1's angle while r >= retractThreshold (72 - 6 = 66):
        // parent lock keeps Sector 0's outer submenu stable instead of jumping to Sector 1.
        harness.advanceWheelUptime(by: 0.02)
        harness.snapWheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 70, y: 70))
        #expect(harness.snapWheelController.selectionState.activeInnerIndex == 0)
        #expect(harness.snapWheelController.selectionState.activeSubIndex != nil)

        // Retract cleanly into Sector 1 inner ring, wait past dwell threshold, then push radially outward to lock Sector 1 submenu.
        harness.advanceWheelUptime(by: 0.05)
        harness.snapWheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 35, y: 35))
        #expect(harness.snapWheelController.selectionState.activeInnerIndex == 1)
        #expect(harness.snapWheelController.selectionState.activeSubIndex == nil)

        harness.advanceWheelUptime(by: 0.06)
        harness.snapWheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 36, y: 36))
        harness.advanceWheelUptime(by: 0.06)
        harness.snapWheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 37, y: 37))

        harness.advanceWheelUptime(by: 0.02)
        harness.snapWheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 70, y: 70))
        #expect(harness.snapWheelController.selectionState.activeInnerIndex == 1)
        #expect(harness.snapWheelController.selectionState.activeSubIndex != nil)
    }

    @Test("T2-F15-03: Switcher degrades gracefully when ScreenCaptureKit permission is denied or thumbnails are nil")
    @MainActor
    func switcherScreenCaptureDeniedAndNilThumbnailFallback() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1503,
            pid: 503,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Tab One",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1504,
            pid: 504,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "zsh",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )

        // Path A: Real WindowThumbnailProvider with ScreenCaptureProviding returning .permissionDenied & denied TCC check.
        let harness = E2EM5Harness(
            prefix: "t2f1503a",
            monitors: [monitor],
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID,
            initialScreenCapturePermission: false
        )
        defer { harness.teardown() }

        harness.screenCaptureProvider.setGlobalError(.permissionDenied)
        try await harness.stageManager.bootstrap()

        let shown = harness.switcherController.show()
        #expect(shown == true)
        #expect(harness.switcherController.isShowing == true)
        #expect(harness.switcherController.viewModel.hasScreenRecordingPermission == false)
        #expect(harness.switcherController.activePanel != nil)

        await harness.switcherController.waitForPendingThumbnails()
        #expect(harness.switcherController.thumbnails.isEmpty)
        #expect(harness.switcherController.flattenedItems.count == 2)

        // Keyboard navigation & commit still function without thumbnails.
        #expect(harness.switcherController.handleKeyEvent(.right) == true)
        let committedID = await harness.switcherController.commitSelection()
        #expect(committedID != nil)
        #expect(harness.switcherController.isShowing == false)

        // Path B: Direct E2EFakeWindowThumbnailProvider returning nil under simulated permission denial.
        let fakeThumbProvider = E2EFakeWindowThumbnailProvider(defaultImage: nil, simulatePermissionDenied: true)
        let overrideHarness = E2EM5Harness(
            prefix: "t2f1503b",
            monitors: [monitor],
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID,
            initialScreenCapturePermission: false,
            thumbnailProviderOverride: fakeThumbProvider
        )
        defer { overrideHarness.teardown() }

        try await overrideHarness.stageManager.bootstrap()
        #expect(overrideHarness.switcherController.show() == true)
        await overrideHarness.switcherController.waitForPendingThumbnails()

        #expect(overrideHarness.switcherController.isShowing == true)
        #expect(overrideHarness.switcherController.thumbnails.isEmpty)
        #expect(overrideHarness.switcherController.flattenedItems.count == 2)
        #expect(fakeThumbProvider.requestedCaptures.count == 2)
        overrideHarness.switcherController.dismiss()
        #expect(overrideHarness.switcherController.isShowing == false)
    }

    @Test("T2-F15-04: Switcher fuzzy search handles non-matching queries and special regex characters safely and Escape dismisses")
    @MainActor
    func switcherFuzzySearchEmptyMatchAndSpecialRegexChars() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1505,
            pid: 505,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Swift Documentation",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1506,
            pid: 506,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "build-log",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )

        let harness = E2EM5Harness(
            prefix: "t2f1504",
            monitors: [monitor],
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        try await harness.stageManager.bootstrap()
        #expect(harness.switcherController.show(interactive: true) == true)
        await harness.switcherController.waitForPendingThumbnails()
        #expect(harness.switcherController.flattenedItems.count == 2)

        harness.switcherController.setSearchQuery("zzzz_nonexistent")
        #expect(harness.switcherController.flattenedItems.isEmpty)
        #expect(harness.switcherController.groups.isEmpty)
        #expect(harness.switcherController.selectedWindowID == nil)

        harness.switcherController.setSearchQuery("[.*+?()\\^$|")
        #expect(harness.switcherController.flattenedItems.isEmpty)
        #expect(harness.switcherController.groups.isEmpty)
        #expect(harness.switcherController.selectedWindowID == nil)
        #expect(FuzzyMatcher.match(query: "[.*+?()", candidate: "Safari") == nil)

        // Escape dismisses cleanly even when search results are empty.
        let handled = harness.switcherController.handleKeyEvent(.escape)
        #expect(handled == true)
        #expect(harness.switcherController.isShowing == false)
        #expect(harness.switcherController.activePanel == nil)
    }

    @Test("T2-F15-05: Switcher invoked with 0 open windows renders empty state and treats navigation/return keys as safe no-ops")
    @MainActor
    func switcherZeroOpenWindowsEmptyStateNoOps() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let harness = E2EM5Harness(
            prefix: "t2f1505",
            monitors: [monitor],
            initialWindows: [],
            focusedWindowID: nil
        )
        defer { harness.teardown() }

        try await harness.stageManager.bootstrap()
        #expect(harness.windowTracker.windows.isEmpty)

        let shown = harness.switcherController.show()
        #expect(shown == true)
        #expect(harness.switcherController.isShowing == true)
        #expect(harness.switcherController.flattenedItems.isEmpty)
        #expect(harness.switcherController.groups.isEmpty)
        #expect(harness.switcherController.selectedWindowID == nil)
        #expect(harness.switcherController.selectedIndex == nil)

        await harness.switcherController.waitForPendingThumbnails()
        #expect(harness.switcherController.thumbnails.isEmpty)

        // Navigation, close, and backspace keys must be safe no-ops.
        #expect(harness.switcherInputMonitor.emitKeyDown(.up) == true)
        #expect(harness.switcherInputMonitor.emitKeyDown(.down) == true)
        #expect(harness.switcherInputMonitor.emitKeyDown(.left) == true)
        #expect(harness.switcherInputMonitor.emitKeyDown(.right) == true)
        #expect(harness.switcherInputMonitor.emitKeyDown(.tab(shift: false), modifiers: .command) == true)
        #expect(harness.switcherInputMonitor.emitKeyDown(.closeWindow) == true)
        #expect(harness.switcherInputMonitor.emitKeyDown(.backspace) == true)

        #expect(harness.switcherController.flattenedItems.isEmpty)
        #expect(harness.switcherController.selectedWindowID == nil)
        #expect(harness.switcherController.isShowing == true)

        // Return / commit on empty switcher dismisses cleanly with zero AX raise/focus/close operations.
        let committed = await harness.switcherController.commitSelection()
        #expect(committed == nil)
        #expect(harness.switcherController.isShowing == false)
        #expect(harness.applier.raisedWindowIDs.isEmpty)
        #expect(harness.applier.focusedWindowIDs.isEmpty)
        #expect(harness.applier.closedWindowIDs.isEmpty)
    }

    @Test("T2-F15-06: Corrupt or invalid snap-wheel.json quarantines to .corrupt and editor rejects sectors beyond max cap")
    @MainActor
    func snapWheelCorruptConfigQuarantineAndMaxSectorLimit() throws {
        let harness = E2EM5Harness(prefix: "t2f1506")
        defer { harness.teardown() }

        let configURL = harness.workspace.paths.snapWheelConfigURL

        // 1. Corrupt JSON on disk -> quarantined to .corrupt and falls back to defaultPreset.
        try harness.workspace.writeRawData(Data("{ invalid json !!!".utf8), to: configURL)
        let corruptOutcome = try harness.snapWheelConfigStore.load()
        if case let .quarantined(quarantineURL, _) = corruptOutcome {
            #expect(FileManager.default.fileExists(atPath: quarantineURL.path))
            #expect(quarantineURL.lastPathComponent.hasSuffix(".corrupt"))
        } else {
            Issue.record("Expected .quarantined outcome for corrupt snap-wheel.json, got \(corruptOutcome).")
        }
        #expect(!FileManager.default.fileExists(atPath: configURL.path))
        #expect(harness.snapWheelConfigStore.configuration == .defaultPreset)
        #expect(harness.snapWheelConfigStore.configuration.sectors.count == 8)

        // 2. Syntactically valid JSON violating SnapWheelConfiguration.validate() (> maxSectorCount 12) -> also quarantined.
        let excessSectorRecords = (0..<15).map { idx in
            SnapWheelSectorRecord(
                orderIndex: idx,
                label: "Sector \(idx)",
                actionIdentifier: "snap:maximize"
            )
        }
        let invalidRecord = SnapWheelConfigRecord(
            updatedAt: harness.clock.now,
            sectors: excessSectorRecords
        )
        try harness.workspace.durableFile.writeAtomically(invalidRecord, to: configURL)

        let invalidOutcome = try harness.snapWheelConfigStore.load()
        if case let .quarantined(quarantineURL, _) = invalidOutcome {
            #expect(FileManager.default.fileExists(atPath: quarantineURL.path))
        } else {
            Issue.record("Expected .quarantined outcome for validation-failing snap-wheel.json, got \(invalidOutcome).")
        }
        #expect(harness.snapWheelConfigStore.configuration == .defaultPreset)

        let corruptFiles = try harness.workspace.corruptFiles(matchingFileNamePrefix: "snap-wheel.json")
        #expect(corruptFiles.count == 2)

        // 3. SnapWheelEditorViewModel & SnapWheelConfigStore reject adding sectors beyond maxSectorCount (12).
        let editor = harness.snapWheelEditorViewModel
        #expect(editor.draft.sectors.count == 8)
        #expect(editor.isValid == true)

        // Add up to 12 (valid cap)
        for idx in 9...12 {
            editor.addSector(label: "Extra \(idx)", action: .snapZone(.center))
        }
        #expect(editor.draft.sectors.count == SnapWheelConfiguration.maxSectorCount)
        #expect(editor.isValid == true)

        // Adding 13th sector triggers .invalidSectorCount(13) and blocks save().
        editor.addSector(label: "Overflow 13", action: .snapZone(.maximize))
        #expect(editor.draft.sectors.count == 13)
        #expect(editor.isValid == false)
        #expect(editor.validationErrors.contains(.invalidSectorCount(13)))
        #expect(throws: SnapWheelStoreError.self) {
            try editor.save()
        }
        #expect(editor.lastSaveErrorMessage != nil)
        #expect(harness.snapWheelConfigStore.configuration.sectors.count == 8)

        // Direct store update with > 12 sectors also throws validationFailed.
        #expect(throws: SnapWheelStoreError.validationFailed([.invalidSectorCount(13)])) {
            try harness.snapWheelConfigStore.update(editor.draft, persist: true)
        }
    }

    // MARK: - F16: Multi-Display Continuity, Sleep/Wake, SavedSetups & 7-Browser Tabs (6 Tests)

    @Test("T2-F16-01: Rapid sleep/wake bounce and display flap before settle prevents corrupt checkpoint and executes single restore")
    @MainActor
    func rapidSleepWakeBounceBeforeSettle() async throws {
        let pair = E2ELayoutFixtures.makeDualMonitorPair()
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1601,
            pid: 601,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Primary",
            frame: CGRect(x: 40, y: 60, width: 800, height: 600),
            displayStableKey: pair.primary.stableKey,
            displayID: pair.primary.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1602,
            pid: 602,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Secondary",
            frame: CGRect(x: 2000, y: 60, width: 900, height: 700),
            displayStableKey: pair.secondary.stableKey,
            displayID: pair.secondary.displayID
        )

        let harness = E2EM6Harness(
            prefix: "t2f1601",
            monitors: [pair.primary, pair.secondary],
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID,
            wakeSettleDuration: 0.75
        )
        defer { harness.teardown() }

        try await harness.stageManager.bootstrap()
        harness.sleepWakeGate.start()
        harness.continuityCoordinator.start()

        // 1. First willSleep -> captures pre-sleep checkpoint and gates relayout.
        harness.notificationObserver.emit(.willSleep)
        await harness.continuityCoordinator.waitForGateTransitions(1)
        #expect(harness.sleepWakeGate.isRelayoutGated == true)
        #expect(harness.continuityCoordinator.lastCheckpoint?.reason == .preSleep)

        // 2. Rapid didWake within 40ms -> enters .settlingAfterWake (still gated).
        harness.clock.advance(by: 0.04)
        harness.notificationObserver.emit(.didWake)
        await harness.sleepController.waitUntilSleepCount(1)
        await harness.continuityCoordinator.waitForGateTransitions(2)
        #expect(harness.sleepWakeGate.isRelayoutGated == true)
        #expect(harness.applier.appliedBatches.isEmpty)

        // 3. Display flap (disconnect D2 -> reconnect D2) while gated within 40ms -> deferred, not applied mid-settle.
        harness.clock.advance(by: 0.02)
        harness.topologyProvider.setMonitors([pair.primary], events: [.disconnected(pair.secondary)])
        await harness.continuityCoordinator.waitForPendingTasks()

        harness.clock.advance(by: 0.02)
        harness.topologyProvider.setMonitors([pair.primary, pair.secondary], events: [.connected(pair.secondary)])
        await harness.continuityCoordinator.waitForPendingTasks()
        #expect(harness.continuityCoordinator.lastRestoreSummary?.status == .deferred)
        #expect(harness.applier.appliedBatches.isEmpty)

        // 4. Second rapid sleep/wake bounce within 100ms cancels prior settle waiter cleanly without corrupting checkpoint.
        harness.clock.advance(by: 0.02)
        harness.notificationObserver.emit(.willSleep)
        await harness.continuityCoordinator.waitForGateTransitions(3)

        harness.clock.advance(by: 0.02)
        harness.notificationObserver.emit(.didWake)
        await harness.sleepController.waitUntilSleepCount(2)
        await harness.continuityCoordinator.waitForGateTransitions(4)
        #expect(harness.sleepWakeGate.isRelayoutGated == true)
        #expect(harness.applier.appliedBatches.isEmpty)

        // 5. Complete wake settle -> gate opens and executes exactly one restore batch.
        harness.clock.advance(by: 0.80)
        harness.sleepController.resumeAll()
        await harness.continuityCoordinator.waitForGateTransitions(5)

        #expect(harness.sleepWakeGate.isRelayoutGated == false)
        #expect(harness.sleepWakeGate.currentPhase == .awake)
        #expect(harness.continuityCoordinator.lastRestoreSummary?.status == .restored)
        #expect(harness.applier.appliedBatches.count == 1)

        // Checkpoint on disk remains valid with zero .corrupt artifacts.
        let diskCheckpoint = try #require(
            try harness.workspace.durableFile.readMigratableOrQuarantine(
                WorkspaceCheckpointRecord.self,
                from: harness.workspace.paths.workspaceCheckpointURL
            )
        )
        #expect(diskCheckpoint.stages.isEmpty == false)
        let corruptFiles = try harness.workspace.corruptFiles(matchingFileNamePrefix: "workspace-checkpoint.json")
        #expect(corruptFiles.isEmpty)
    }

    @Test("T2-F16-02: Wake with completely different monitor serial keeps D2 holding stage safe and resolves fallback cleanly")
    @MainActor
    func wakeWithUnknownMonitorSerials() async throws {
        let pair = E2ELayoutFixtures.makeDualMonitorPair()
        let unknownD3 = E2ELayoutFixtures.makeMonitor(
            displayID: 3,
            index: 3,
            uuid: "DISPLAY-D3-UNKNOWN-UUID",
            hardwareSerial: "SN-D3-99999",
            vendorID: 0x2222,
            modelID: 0xB003,
            appKitFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1415),
            primaryDisplayHeight: 1080,
            isMain: false
        )

        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1603,
            pid: 603,
            title: "MainWin",
            frame: CGRect(x: 50, y: 50, width: 800, height: 600),
            displayStableKey: pair.primary.stableKey,
            displayID: pair.primary.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1604,
            pid: 604,
            title: "HeldWin",
            frame: CGRect(x: 2000, y: 80, width: 900, height: 700),
            displayStableKey: pair.secondary.stableKey,
            displayID: pair.secondary.displayID
        )

        let harness = E2EM6Harness(
            prefix: "t2f1602",
            monitors: [pair.primary, pair.secondary],
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        try await harness.stageManager.bootstrap()
        let stage2 = try await harness.stageManager.createStage(
            name: "D2 Stage",
            mode: .native,
            primaryDisplayKey: pair.secondary.stableKey,
            switchToNewStage: false
        )
        try await harness.stageManager.moveWindow(w2.windowID, toStageID: stage2.id)

        harness.continuityCoordinator.start()
        let checkpoint = try harness.continuityCoordinator.captureCheckpoint(reason: .preSleep)

        // Disconnect D2 -> D2's stage and window enter DisplayHoldingStage.
        harness.topologyProvider.setMonitors([pair.primary], events: [.disconnected(pair.secondary)])
        await harness.continuityCoordinator.waitForPendingTasks()

        let heldBefore = harness.holdingStage.entry(forDisplayKey: pair.secondary.stableKey)
        #expect(heldBefore != nil)
        #expect(heldBefore?.heldWindows[w2.windowID] != nil)

        // Reconnect completely unknown monitor D3 instead of D2 -> D2 holding stage remains intact (never stolen by D3).
        harness.topologyProvider.setMonitors([pair.primary, unknownD3], events: [.connected(unknownD3)])
        await harness.continuityCoordinator.waitForPendingTasks()

        let heldAfter = harness.holdingStage.entry(forDisplayKey: pair.secondary.stableKey)
        #expect(heldAfter != nil)
        #expect(heldAfter?.heldWindows[w2.windowID] != nil)
        #expect(harness.continuityCoordinator.heldEntries.count == 1)

        // ContinuityTopologyResolver: strict match returns .unmatched; fallback match returns primary D1 safely.
        let strictResolution = harness.topologyResolver.resolveDisplay(
            forKey: pair.secondary.stableKey,
            knownTopologies: checkpoint.connectedDisplays,
            in: [pair.primary, unknownD3],
            allowFallbackToPrimary: false
        )
        #expect(strictResolution.confidence == .unmatched)
        #expect(strictResolution.matchedMonitor == nil)
        #expect(strictResolution.isMissingOriginalDisplay == true)

        let fallbackResolution = harness.topologyResolver.resolveDisplay(
            forKey: pair.secondary.stableKey,
            knownTopologies: checkpoint.connectedDisplays,
            in: [pair.primary, unknownD3],
            allowFallbackToPrimary: true
        )
        #expect(fallbackResolution.confidence == .fallbackPrimary)
        #expect(fallbackResolution.matchedMonitor?.displayID == pair.primary.displayID)

        // Checkpoint restore against [primary, unknownD3] applies primary fallback without crashing.
        let summary = try await harness.continuityCoordinator.restoreFromCheckpoint(checkpoint, reason: .preSleep)
        #expect(summary.status == .restored)
        #expect(harness.applier.latestFramesByWindow[w2.windowID] != nil)
    }

    @Test("T2-F16-03: Corrupt workspace-checkpoint.json and saved-setups JSON are quarantined while valid setups remain intact")
    @MainActor
    func corruptCheckpointAndSavedSetupQuarantine() throws {
        let harness = E2EM6Harness(prefix: "t2f1603")
        defer { harness.teardown() }

        // Save 1 valid setup to saved-setups/.
        let validSetup = SavedSetupRecord(
            name: "Valid Workspace",
            createdAt: harness.clock.now,
            updatedAt: harness.clock.now,
            displayTopology: [],
            stages: [
                SavedSetupStageRecord(
                    name: "Work",
                    mode: .native,
                    displayKey: nil,
                    windows: []
                )
            ],
            missingDisplayPolicy: .moveToPrimary
        )
        _ = try harness.savedSetupLibrary.save(validSetup)

        // Write corrupt bytes to workspace-checkpoint.json and a corrupt saved-setup file.
        try harness.workspace.writeRawData(
            Data("{corrupt workspace checkpoint".utf8),
            to: harness.workspace.paths.workspaceCheckpointURL
        )
        let corruptSetupID = UUID()
        let corruptSetupURL = harness.workspace.paths.savedSetupURL(id: corruptSetupID)
        try harness.workspace.writeRawData(
            Data("not-json-at-all{{{".utf8),
            to: corruptSetupURL
        )

        // Load checkpoint -> quarantined cleanly, lastCheckpoint stays nil.
        let checkpointOutcome = try harness.continuityCoordinator.loadCheckpoint()
        if case let .quarantined(quarantineURL, _) = checkpointOutcome {
            #expect(FileManager.default.fileExists(atPath: quarantineURL.path))
            #expect(quarantineURL.lastPathComponent.hasSuffix(".corrupt"))
        } else {
            Issue.record("Expected .quarantined for corrupt workspace-checkpoint.json, got \(checkpointOutcome).")
        }
        #expect(harness.continuityCoordinator.lastCheckpoint == nil)
        #expect(!FileManager.default.fileExists(atPath: harness.workspace.paths.workspaceCheckpointURL.path))

        // Load saved setups -> corrupt file quarantined, valid setup still loaded.
        let loadResult = try harness.savedSetupLibrary.loadAll()
        #expect(loadResult.quarantined.count == 1)
        let normalizeVarPath: (URL) -> String = { url in
            let p = url.standardizedFileURL.path
            return p.hasPrefix("/private/var/") ? String(p.dropFirst("/private".count)) : p
        }
        #expect(loadResult.quarantined.first.map { normalizeVarPath($0.originalURL) } == normalizeVarPath(corruptSetupURL))
        #expect(loadResult.quarantined.first?.quarantineURL.lastPathComponent.hasSuffix(".corrupt") == true)
        #expect(loadResult.unreadable.isEmpty)
        #expect(loadResult.setups.count == 1)
        #expect(loadResult.setups.first?.id == validSetup.id)
        #expect(!FileManager.default.fileExists(atPath: corruptSetupURL.path))

        let checkpointCorrupts = try harness.workspace.corruptFiles(matchingFileNamePrefix: "workspace-checkpoint.json")
        let setupCorrupts = try harness.workspace.corruptFiles(in: harness.workspace.paths.savedSetupsDirectory)
        #expect(checkpointCorrupts.count == 1)
        #expect(setupCorrupts.count == 1)
    }

    @Test("T2-F16-04: WorkspaceRestoreEngine logs failed app launch, skips it, and restores remaining healthy apps")
    @MainActor
    func workspaceRestoreAppLaunchFailurePartialSuccess() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let harness = E2EM6Harness(
            prefix: "t2f1604",
            monitors: [monitor],
            initialWindows: [],
            initiallyRunningBundleIDs: []
        )
        defer { harness.teardown() }

        try await harness.stageManager.bootstrap()

        let invalidBundleID = "com.invalid.App"
        let terminalBundleID = "com.apple.Terminal"
        let terminalTargetFrame = CGRect(x: 120, y: 120, width: 920, height: 640)
        let wTerminal = E2ELayoutFixtures.makeTrackedWindow(
            id: 1605,
            pid: 605,
            bundleIdentifier: terminalBundleID,
            appName: "Terminal",
            title: "Main Shell",
            frame: CGRect(x: 20, y: 40, width: 500, height: 400),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )

        let windowTracker = harness.windowTracker
        harness.appLauncher.setFailing(true, bundleIdentifier: invalidBundleID)
        harness.appLauncher.setOnLaunch { request in
            if request.bundleIdentifier == terminalBundleID {
                await MainActor.run {
                    windowTracker.setWindows([wTerminal], focusedWindowID: wTerminal.windowID)
                }
            }
        }

        let topologyRecords = ContinuityTopologyResolver.makeTopologyRecords(from: [monitor])
        let setup = SavedSetupRecord(
            name: "Mixed Health Setup",
            createdAt: harness.clock.now,
            updatedAt: harness.clock.now,
            displayTopology: topologyRecords,
            stages: [
                SavedSetupStageRecord(
                    name: "Dev Stage",
                    mode: .native,
                    displayKey: monitor.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: invalidBundleID,
                            appName: "Invalid App",
                            titlePattern: "Broken",
                            frame: PersistedRect(x: 40, y: 40, width: 600, height: 500)
                        ),
                        SavedSetupWindowRecord(
                            bundleIdentifier: terminalBundleID,
                            appName: "Terminal",
                            titlePattern: "Main Shell",
                            frame: PersistedRect(terminalTargetFrame)
                        )
                    ]
                )
            ],
            missingDisplayPolicy: .moveToPrimary
        )

        let result = try await harness.restoreEngine.restore(setup)
        #expect(result.failedLaunchBundleIDs == [invalidBundleID])
        #expect(result.launchedBundleIDs == [terminalBundleID])
        #expect(result.timedOutLaunchBundleIDs.isEmpty)
        #expect(result.matchedWindowCount == 1)
        #expect(result.appliedFrameCount == 1)
        #expect(result.unmatchedWindows.map(\.bundleIdentifier) == [invalidBundleID])
        #expect(harness.applier.latestFramesByWindow[wTerminal.windowID] == terminalTargetFrame)
    }

    @Test("T2-F16-05: osascript Automation denied (-1743), timeout (-9), and non-zero exit degrade gracefully without aborting restore")
    @MainActor
    func browserOsascriptAutomationDeniedTimeoutAndNonZeroExit() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let safariFrame = CGRect(x: 60, y: 80, width: 800, height: 600)
        let chromeFrame = CGRect(x: 900, y: 80, width: 800, height: 600)

        let wSafari = E2ELayoutFixtures.makeTrackedWindow(
            id: 1606,
            pid: 606,
            bundleIdentifier: SupportedBrowser.safari.primaryBundleID,
            appName: "Safari",
            title: "Docs",
            frame: CGRect(x: 10, y: 10, width: 400, height: 400),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let wChrome = E2ELayoutFixtures.makeTrackedWindow(
            id: 1607,
            pid: 607,
            bundleIdentifier: SupportedBrowser.chrome.primaryBundleID,
            appName: "Google Chrome",
            title: "Dashboard",
            frame: CGRect(x: 20, y: 20, width: 400, height: 400),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )

        let harness = E2EM6Harness(
            prefix: "t2f1605",
            monitors: [monitor],
            initialWindows: [wSafari, wChrome],
            focusedWindowID: wSafari.windowID,
            initiallyRunningBundleIDs: [
                SupportedBrowser.safari.primaryBundleID,
                SupportedBrowser.chrome.primaryBundleID
            ]
        )
        defer { harness.teardown() }

        try await harness.stageManager.bootstrap()

        // 1. Capture safety across -1743 (TCC Automation denied), -9 (timeout), non-zero exit (1), and healthy browser.
        harness.scriptExecutor.enqueueResult(
            AppleScriptExecutionResult(
                stdout: "",
                stderr: "execution error: Not authorized to send Apple events to Safari. (-1743)",
                terminationStatus: 1
            )
        )
        harness.scriptExecutor.enqueueResult(
            AppleScriptExecutionResult(stdout: "", stderr: "osascript timed out", terminationStatus: -9)
        )
        harness.scriptExecutor.enqueueResult(
            AppleScriptExecutionResult(stdout: "", stderr: "Can't get window 1.", terminationStatus: 1)
        )
        harness.scriptExecutor.enqueueResult(
            AppleScriptExecutionResult(
                stdout: "BS_WIN\t1\tResearch\nBS_TAB\t1\t1\thttps://swift.org\tSwift.org\n",
                stderr: "",
                terminationStatus: 0
            )
        )

        let captureOutcomes = await harness.browserScripting.captureTabsSafely(
            forBundleIDs: [
                SupportedBrowser.safari.primaryBundleID,
                SupportedBrowser.chrome.primaryBundleID,
                SupportedBrowser.edge.primaryBundleID,
                SupportedBrowser.brave.primaryBundleID
            ]
        )
        #expect(captureOutcomes.count == 4)
        #expect(captureOutcomes[0] == .permissionDenied(bundleID: SupportedBrowser.safari.primaryBundleID))
        if case let .failed(bundleID, reason) = captureOutcomes[1] {
            #expect(bundleID == SupportedBrowser.chrome.primaryBundleID)
            #expect(reason.lowercased().contains("timed out"))
        } else {
            Issue.record("Expected .failed for Chrome timeout, got \(captureOutcomes[1]).")
        }
        if case let .failed(bundleID, reason) = captureOutcomes[2] {
            #expect(bundleID == SupportedBrowser.edge.primaryBundleID)
            #expect(reason.contains("exit code 1"))
        } else {
            Issue.record("Expected .failed for Edge non-zero exit, got \(captureOutcomes[2]).")
        }
        if case let .captured(bundleID, groups, hasLimited) = captureOutcomes[3] {
            #expect(bundleID == SupportedBrowser.brave.primaryBundleID)
            #expect(hasLimited == false)
            #expect(groups.first?.tabs.first?.urlString == "https://swift.org")
        } else {
            Issue.record("Expected .captured for Brave, got \(captureOutcomes[3]).")
        }

        // 2. WorkspaceRestoreEngine continues window/frame restore even when browser tab restore hits -1743 and -9.
        harness.scriptExecutor.enqueueResult(
            AppleScriptExecutionResult(
                stdout: "",
                stderr: "Not authorized to send Apple events (-1743)",
                terminationStatus: 1
            )
        )
        harness.scriptExecutor.enqueueResult(
            AppleScriptExecutionResult(stdout: "", stderr: "Killed: 9", terminationStatus: -9)
        )

        let topologyRecords = ContinuityTopologyResolver.makeTopologyRecords(from: [monitor])
        let setup = SavedSetupRecord(
            name: "TCC Browser Degraded Setup",
            createdAt: harness.clock.now,
            updatedAt: harness.clock.now,
            displayTopology: topologyRecords,
            stages: [
                SavedSetupStageRecord(
                    name: "Browsers",
                    mode: .native,
                    displayKey: monitor.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: SupportedBrowser.safari.primaryBundleID,
                            appName: "Safari",
                            titlePattern: "Docs",
                            frame: PersistedRect(safariFrame),
                            browserTabs: [
                                SavedBrowserTabGroupRecord(
                                    browserBundleID: SupportedBrowser.safari.primaryBundleID,
                                    windowTitle: "Docs",
                                    tabs: [SavedBrowserTabRecord(urlString: "https://developer.apple.com", isActive: true)]
                                )
                            ]
                        ),
                        SavedSetupWindowRecord(
                            bundleIdentifier: SupportedBrowser.chrome.primaryBundleID,
                            appName: "Google Chrome",
                            titlePattern: "Dashboard",
                            frame: PersistedRect(chromeFrame),
                            browserTabs: [
                                SavedBrowserTabGroupRecord(
                                    browserBundleID: SupportedBrowser.chrome.primaryBundleID,
                                    windowTitle: "Dashboard",
                                    tabs: [SavedBrowserTabRecord(urlString: "https://example.com", isActive: true)]
                                )
                            ]
                        )
                    ]
                )
            ],
            missingDisplayPolicy: .moveToPrimary
        )

        let restoreResult = try await harness.restoreEngine.restore(setup)
        #expect(restoreResult.matchedWindowCount == 2)
        #expect(restoreResult.appliedFrameCount == 2)
        #expect(restoreResult.browserRestoreOutcomes.count == 2)
        #expect(restoreResult.browserRestoreOutcomes[0] == .permissionDenied(bundleID: SupportedBrowser.safari.primaryBundleID))
        if case let .failed(bundleID, _) = restoreResult.browserRestoreOutcomes[1] {
            #expect(bundleID == SupportedBrowser.chrome.primaryBundleID)
        } else {
            Issue.record("Expected .failed browser restore outcome for Chrome timeout.")
        }
        #expect(harness.applier.latestFramesByWindow[wSafari.windowID] == safariFrame)
        #expect(harness.applier.latestFramesByWindow[wChrome.windowID] == chromeFrame)
    }

    @Test("T2-F16-06: Empty browser windows (0 windows) yields [] and Zen/Firefox (.gecko) uses limited-dictionary & open-URL fallback")
    @MainActor
    func emptyBrowserWindowsAndZenFirefoxGeckoFallback() async throws {
        let harness = E2EM6Harness(prefix: "t2f1606")
        defer { harness.teardown() }

        // 1. Browser with 0 open windows returns empty [] cleanly on capture and .skippedEmpty on restore.
        harness.scriptExecutor.enqueueResult(
            AppleScriptExecutionResult(stdout: "", stderr: "", terminationStatus: 0)
        )
        let safariEmpty = try await harness.browserScripting.captureTabs(
            bundleIdentifier: SupportedBrowser.safari.primaryBundleID
        )
        #expect(safariEmpty.isEmpty)

        harness.scriptExecutor.enqueueResult(
            AppleScriptExecutionResult(stdout: "", stderr: "", terminationStatus: 0)
        )
        let emptySafeOutcomes = await harness.browserScripting.captureTabsSafely(
            forBundleIDs: [SupportedBrowser.chrome.primaryBundleID]
        )
        #expect(
            emptySafeOutcomes == [
                .captured(
                    bundleID: SupportedBrowser.chrome.primaryBundleID,
                    groups: [],
                    hasLimitedDictionary: false
                )
            ]
        )

        let callsBeforeEmptyRestore = harness.scriptExecutor.recordedCalls.count
        let emptyRestoreOutcomes = await harness.browserScripting.restoreTabs([
            SavedBrowserTabGroupRecord(
                browserBundleID: SupportedBrowser.safari.primaryBundleID,
                windowTitle: nil,
                tabs: []
            )
        ])
        #expect(emptyRestoreOutcomes == [.skippedEmpty(bundleID: SupportedBrowser.safari.primaryBundleID)])
        #expect(harness.scriptExecutor.recordedCalls.count == callsBeforeEmptyRestore)

        // 2. .zenFirefox (.gecko) captures window title with hasLimitedDictionary: true and 0 tabs (no tab dictionary).
        harness.scriptExecutor.clearCalls()
        harness.scriptExecutor.enqueueResult(
            AppleScriptExecutionResult(
                stdout: "BS_WIN\t1\tZen Workspace\n",
                stderr: "",
                terminationStatus: 0
            )
        )

        let zenOutcomes = await harness.browserScripting.captureTabsSafely(
            forBundleIDs: [SupportedBrowser.zenFirefox.primaryBundleID]
        )
        #expect(zenOutcomes.count == 1)
        #expect(
            zenOutcomes[0] == .captured(
                bundleID: SupportedBrowser.zenFirefox.primaryBundleID,
                groups: [
                    SavedBrowserTabGroupRecord(
                        browserBundleID: SupportedBrowser.zenFirefox.primaryBundleID,
                        windowTitle: "Zen Workspace",
                        tabs: []
                    )
                ],
                hasLimitedDictionary: true
            )
        )

        let zenSaveScript = try #require(harness.scriptExecutor.recordedCalls.last?.script)
        #expect(zenSaveScript.contains("BS_WIN"))
        #expect(!zenSaveScript.contains("every tab"))
        #expect(!zenSaveScript.contains("URL of t"))

        // 3. .zenFirefox (.gecko) restore degrades cleanly to `open location "..."` commands without tab-dictionary syntax.
        harness.scriptExecutor.clearCalls()
        harness.scriptExecutor.enqueueResult(
            AppleScriptExecutionResult(stdout: "", stderr: "", terminationStatus: 0)
        )
        let firefoxBundleID = "org.mozilla.firefox"
        let firefoxGroup = SavedBrowserTabGroupRecord(
            browserBundleID: firefoxBundleID,
            windowTitle: "Gecko Fallback",
            tabs: [
                SavedBrowserTabRecord(urlString: "https://developer.apple.com", title: "Apple Dev", isActive: true),
                SavedBrowserTabRecord(urlString: "https://swift.org", title: "Swift")
            ]
        )
        let restoredTabCount = try await harness.browserScripting.restoreTabGroup(firefoxGroup, activate: true)
        #expect(restoredTabCount == 2)

        let geckoRestoreScript = try #require(harness.scriptExecutor.recordedCalls.last?.script)
        #expect(geckoRestoreScript.contains("tell application id \"\(firefoxBundleID)\""))
        #expect(geckoRestoreScript.contains("open location \"https://developer.apple.com\""))
        #expect(geckoRestoreScript.contains("open location \"https://swift.org\""))
        #expect(!geckoRestoreScript.contains("make new tab"))
        #expect(!geckoRestoreScript.contains("make new document"))
        #expect(!geckoRestoreScript.contains("set URL of active tab"))
    }
}
