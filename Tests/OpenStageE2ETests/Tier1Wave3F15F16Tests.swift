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

@Suite("Tier 1 Wave 3 Tests (F15 M5 & F16 M6)")
struct Tier1Wave3F15F16Tests {

    // MARK: - F15: SnapWheel Radial Overlay & Switcher (ScreenCaptureKit) (6 Tests)

    @Test("T1-F15-01: SnapWheelController opens at (500,500), hits every inner ring sector angle, and dispatches mapped ShortcutAction")
    @MainActor
    func snapWheelInnerSectorHitsAndActionDispatch() async throws {
        let harness = E2EM5Harness(prefix: "t1f1501", initialWindows: [])
        defer { harness.teardown() }

        let monitor = try #require(harness.topologyProvider.connectedMonitors().first)
        let config = harness.snapWheelConfigStore.configuration
        let sectors = config.sectors
        #expect(sectors.count == 8)

        let innerMidRadius = (config.deadZoneRadius + config.innerRingRadius) / 2.0
        let originPoint = CGPoint(x: 500, y: 500)

        for (index, sector) in sectors.enumerated() {
            harness.actionDispatcher.clear()

            let shown = harness.snapWheelController.show(
                atAppKitPoint: originPoint,
                monitor: monitor,
                targetWindowID: nil
            )
            #expect(shown == true)
            #expect(harness.snapWheelController.isShowing == true)
            #expect(harness.snapWheelController.activePanel != nil)
            #expect(harness.snapWheelController.wheelCenterAppKitPoint == originPoint)

            let angle = SnapWheelGeometry.sectorCenterAngle(index: index, totalSectors: sectors.count)
            let dx = innerMidRadius * CGFloat(sin(angle))
            let dy = innerMidRadius * CGFloat(cos(angle))
            let targetGlobalPoint = CGPoint(x: originPoint.x + dx, y: originPoint.y + dy)

            harness.snapWheelController.handlePointerMoved(globalAppKitPoint: targetGlobalPoint)
            #expect(harness.snapWheelController.selectionState.activeInnerIndex == index)
            if case let .innerSector(hitIndex, _, _) = harness.snapWheelController.selectionState {
                #expect(hitIndex == index)
            } else {
                Issue.record("Expected .innerSector(\(index)), got \(harness.snapWheelController.selectionState)")
            }

            let outcome = await harness.snapWheelController.commitSelection()
            #expect(outcome == .execute(sector.action, sectorLabel: sector.label))
            #expect(harness.snapWheelController.isShowing == false)

            let expectedShortcut: ShortcutAction?
            switch sector.action {
            case let .snapZone(zone):
                expectedShortcut = zone.shortcutAction
            case let .shortcut(action):
                expectedShortcut = action
            case .bentoPreset:
                expectedShortcut = .setModeBentoBox
            case .moveToStage, .switchStage, .userAction, .moveToPane, .togglePaneZoom, .toggleNativeFullscreen, .moveToDisplay, .openWindowBehaviorPopover, .openWindowStagesPicker, .submenuOnly:
                expectedShortcut = nil
            }
            #expect(harness.actionDispatcher.dispatchedActions == (expectedShortcut.map { [$0] } ?? []))
        }

        // Also verify committing a snap sector with a concrete targetWindowID snaps that window directly.
        let targetWin = E2ELayoutFixtures.makeTrackedWindow(
            id: 1501,
            pid: 510,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Draft",
            displayStableKey: monitor.stableKey,
            isFocused: true
        )
        harness.windowTracker.setWindows([targetWin], focusedWindowID: targetWin.windowID, emitSnapshot: false)

        let shownForWindow = harness.snapWheelController.show(
            atAppKitPoint: originPoint,
            monitor: monitor,
            targetWindowID: targetWin.windowID
        )
        #expect(shownForWindow == true)

        let rightAngle = SnapWheelGeometry.sectorCenterAngle(index: 2, totalSectors: sectors.count)
        harness.snapWheelController.handlePointerMoved(
            localAppKitPoint: CGPoint(
                x: innerMidRadius * CGFloat(sin(rightAngle)),
                y: innerMidRadius * CGFloat(cos(rightAngle))
            )
        )
        let windowOutcome = await harness.snapWheelController.commitSelection()
        #expect(windowOutcome == .execute(.snapZone(.rightHalf), sectorLabel: sectors[2].label))
        let expectedFrame = harness.snapEngine.targetFrame(for: .rightHalf, in: monitor)
        #expect(harness.applier.latestFramesByWindow[targetWin.windowID] == expectedFrame)
    }

    @Test("T1-F15-02: SnapWheel outer-ring submenu opens cleanly along sector corridor and triggers SnapWheelHapticTicker once per boundary crossing")
    @MainActor
    func snapWheelOuterSubmenuAndHapticTicker() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1502,
            pid: 511,
            title: "Notes",
            displayStableKey: monitor.stableKey,
            isFocused: true
        )
        let harness = E2EM5Harness(
            prefix: "t1f1502",
            monitors: [monitor],
            initialWindows: [w1],
            focusedWindowID: w1.windowID,
            hapticsEnabled: true,
            hapticDebounceInterval: 0.025,
            initialWheelUptime: 100.0
        )
        defer { harness.teardown() }

        let config = harness.snapWheelConfigStore.configuration
        let sectorCount = config.sectors.count
        let rightIndex = 2 // "Right" sector has 3 subItems: [.rightHalf, .rightThird, .rightTwoThirds]
        let rightSector = config.sectors[rightIndex]
        #expect(rightSector.subItems.count == 3)

        let center = CGPoint(x: 500, y: 500)
        #expect(harness.snapWheelController.show(atAppKitPoint: center, monitor: monitor, targetWindowID: w1.windowID) == true)
        #expect(harness.hapticPerformer.patterns.isEmpty)

        // 1. Move into inner ring sector 2 along its bisector (3 o'clock = pi/2).
        let innerR: CGFloat = (config.deadZoneRadius + config.innerRingRadius) / 2.0
        let corridorAngle = SnapWheelGeometry.sectorCenterAngle(index: rightIndex, totalSectors: sectorCount)
        harness.snapWheelController.handlePointerMoved(
            localAppKitPoint: CGPoint(
                x: innerR * CGFloat(sin(corridorAngle)),
                y: innerR * CGFloat(cos(corridorAngle))
            )
        )
        #expect(harness.snapWheelController.selectionState.activeInnerIndex == rightIndex)
        #expect(harness.hapticPerformer.patterns == [.alignment])

        // 2. Advance past dwell (90ms) and haptic debounce (25ms), then move radially into outer ring along same corridor.
        harness.advanceWheelUptime(by: 0.12)
        let outerR: CGFloat = (config.innerRingRadius + config.outerRingRadius) / 2.0
        harness.snapWheelController.handlePointerMoved(
            localAppKitPoint: CGPoint(
                x: outerR * CGFloat(sin(corridorAngle)),
                y: outerR * CGFloat(cos(corridorAngle))
            )
        )
        guard case let .outerSubmenu(parentIdx, subIdx, _) = harness.snapWheelController.selectionState else {
            Issue.record("Expected .outerSubmenu for sector \(rightIndex), got \(harness.snapWheelController.selectionState)")
            return
        }
        #expect(parentIdx == rightIndex)
        #expect(subIdx == 1) // middle sub-item (.rightThird)
        #expect(harness.hapticPerformer.patterns == [.alignment, .levelChange])

        // 3. Cross cleanly within outer submenu to subItem 2 (.rightTwoThirds).
        harness.advanceWheelUptime(by: 0.05)
        let sub2Angle = SnapWheelGeometry.outerSubItemAngleRange(
            parentIndex: rightIndex,
            parentCount: sectorCount,
            subIndex: 2,
            subCount: rightSector.subItems.count
        ).midAngle
        harness.snapWheelController.handlePointerMoved(
            localAppKitPoint: CGPoint(
                x: outerR * CGFloat(sin(sub2Angle)),
                y: outerR * CGFloat(cos(sub2Angle))
            )
        )
        #expect(harness.snapWheelController.selectionState.activeInnerIndex == rightIndex)
        #expect(harness.snapWheelController.selectionState.activeSubIndex == 2)
        #expect(harness.hapticPerformer.patterns == [.alignment, .levelChange, .alignment])

        // 4. Micro-jitter inside the SAME subItem 2 should NOT fire duplicate boundary haptics.
        harness.advanceWheelUptime(by: 0.05)
        harness.snapWheelController.handlePointerMoved(
            localAppKitPoint: CGPoint(
                x: (outerR + 5) * CGFloat(sin(sub2Angle)),
                y: (outerR + 5) * CGFloat(cos(sub2Angle))
            )
        )
        #expect(harness.hapticPerformer.patterns == [.alignment, .levelChange, .alignment])

        // 5. Commit outer submenu selection (.rightTwoThirds) and verify .generic commit haptic + applied frame.
        let outcome = await harness.snapWheelController.commitSelection()
        #expect(outcome == .execute(rightSector.subItems[2].action, sectorLabel: rightSector.subItems[2].label))
        #expect(harness.hapticPerformer.patterns == [.alignment, .levelChange, .alignment, .generic])
        let expectedFrame = harness.snapEngine.targetFrame(for: .rightTwoThirds, in: monitor)
        #expect(harness.applier.latestFramesByWindow[w1.windowID] == expectedFrame)
    }

    @Test("T1-F15-03: SnapWheelLayoutEditor customizes inner/outer ring actions, persists via DurableFile with schemaVersion, and reloads identically")
    @MainActor
    func snapWheelLayoutEditorPersistenceRoundTrip() throws {
        let harness = E2EM5Harness(prefix: "t1f1503")
        defer { harness.teardown() }

        let editor = harness.snapWheelEditorViewModel
        #expect(editor.isDirty == false)
        #expect(editor.isValid == true)

        // Customize existing sector 0 & add a sub-item, add a new inner sector, and update parameters.
        let firstSectorID = try #require(editor.draft.sectors.first?.id)
        editor.updateSector(
            id: firstSectorID,
            label: "Maximize Top",
            action: .snapZone(.maximize)
        )
        let addedSub = try #require(
            editor.addSubItem(
                toSectorID: firstSectorID,
                label: "Center Third",
                action: .snapZone(.centerThird)
            )
        )
        let addedSector = editor.addSector(
            label: "Send Next Stage",
            action: .shortcut(.moveFocusedWindowToNextStage),
            subItems: [
                SnapWheelSector(label: "Retile", action: .shortcut(.retileStage))
            ]
        )
        editor.setRadii(inner: 84, outer: 176)
        editor.setAntiMisfireDwell(115)
        editor.setEnableHaptics(false)
        editor.setTriggerShortcut("⌃⌥Space")

        #expect(editor.isDirty == true)
        #expect(editor.validate() == true)
        #expect(editor.validationErrors.isEmpty)

        try editor.save()
        #expect(editor.isDirty == false)

        let diskURL = harness.workspace.paths.snapWheelConfigURL
        #expect(FileManager.default.fileExists(atPath: diskURL.path) == true)

        // Verify schemaVersion and JSON content on disk via DurableFile.
        let diskOutcome = try harness.workspace.durableFile.readMigratableOrQuarantineWithOutcome(
            SnapWheelConfigRecord.self,
            from: diskURL
        )
        guard case let .loaded(diskRecord) = diskOutcome else {
            Issue.record("Expected .loaded SnapWheelConfigRecord on disk, got \(diskOutcome)")
            return
        }
        #expect(diskRecord.schemaVersion == SnapWheelConfigRecord.currentSchemaVersion)
        #expect(diskRecord.innerRingRadius == 84)
        #expect(diskRecord.outerRingRadius == 176)
        #expect(diskRecord.antiMisfireDwellMilliseconds == 115)
        #expect(diskRecord.enableHaptics == false)
        #expect(diskRecord.triggerShortcut == "⌃⌥Space")

        // Reload via a fresh SnapWheelConfigStore instance.
        let reloadedStore = SnapWheelConfigStore(
            paths: harness.workspace.paths,
            durableFile: harness.workspace.durableFile
        )
        let loadOutcome = try reloadedStore.load()
        guard case .loaded = loadOutcome else {
            Issue.record("Expected .loaded on fresh SnapWheelConfigStore, got \(loadOutcome)")
            return
        }

        let reloaded = reloadedStore.configuration
        #expect(reloaded == editor.draft)
        #expect(reloaded.sectors.count == 9)
        let reloadedFirst = try #require(reloaded.sectors.first)
        #expect(reloadedFirst.label == "Maximize Top")
        #expect(reloadedFirst.action == .snapZone(.maximize))
        #expect(reloadedFirst.subItems.contains(where: { $0.id == addedSub.id && $0.action == .snapZone(.centerThird) }))
        let reloadedAdded = try #require(reloaded.sectors.first(where: { $0.id == addedSector.id }))
        #expect(reloadedAdded.action == .shortcut(.moveFocusedWindowToNextStage))
        #expect(reloadedAdded.subItems.map(\.action) == [.shortcut(.retileStage)])
    }

    @Test("T1-F15-04: SwitcherController opens in Cmd+Tab and Cmd+Backtick modes across 2 stages and captures CGImage thumbnails")
    @MainActor
    func switcherControllerModesAndThumbnails() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 15041,
            pid: 601,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Apple Docs",
            displayStableKey: monitor.stableKey,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 15042,
            pid: 601,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Swift Forums",
            displayStableKey: monitor.stableKey
        )
        let w3 = E2ELayoutFixtures.makeTrackedWindow(
            id: 15043,
            pid: 602,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Build Log",
            displayStableKey: monitor.stableKey
        )
        let w4 = E2ELayoutFixtures.makeTrackedWindow(
            id: 15044,
            pid: 603,
            bundleIdentifier: "com.apple.dt.Xcode",
            appName: "Xcode",
            title: "OpenStage",
            displayStableKey: monitor.stableKey
        )

        let fakeThumbnails = E2EFakeWindowThumbnailProvider()
        fakeThumbnails.setThumbnail(E2ETestImages.makeSolidCGImage(width: 16, height: 10, red: 200), for: w1.windowID)
        fakeThumbnails.setThumbnail(E2ETestImages.makeSolidCGImage(width: 16, height: 10, green: 200), for: w2.windowID)
        fakeThumbnails.setThumbnail(E2ETestImages.makeSolidCGImage(width: 16, height: 10, blue: 200), for: w3.windowID)
        fakeThumbnails.setThumbnail(E2ETestImages.makeSolidCGImage(width: 16, height: 10, red: 120, green: 120), for: w4.windowID)

        let harness = E2EM5Harness(
            prefix: "t1f1504",
            monitors: [monitor],
            initialWindows: [w1, w2, w3, w4],
            focusedWindowID: w1.windowID,
            thumbnailProviderOverride: fakeThumbnails
        )
        defer { harness.teardown() }

        harness.fakeBridge.configure { state in
            state.windowSpaces = [w1.windowID: [1], w2.windowID: [1], w3.windowID: [1], w4.windowID: [1]]
        }

        try await harness.stageManager.bootstrap()
        let stage1 = try #require(harness.stageManager.stages.first)
        let stage2 = try await harness.stageManager.createStage(
            name: "Research",
            mode: .native,
            primaryDisplayKey: monitor.stableKey,
            switchToNewStage: false
        )
        try await harness.stageManager.assignWindow(w1.windowID, toStageID: stage1.id)
        try await harness.stageManager.assignWindow(w3.windowID, toStageID: stage1.id)
        try await harness.stageManager.assignWindow(w2.windowID, toStageID: stage2.id)
        try await harness.stageManager.assignWindow(w4.windowID, toStageID: stage2.id)

        // 1. Cmd+Tab mode (.showSwitcher): lists all 4 windows across 2 stages and captures CGImage thumbnails.
        #expect(harness.switcherController.handleShortcutAction(.showSwitcher) == true)
        #expect(harness.switcherController.isShowing == true)
        #expect(harness.switcherController.scope == .allWindows)
        #expect(harness.switcherController.flattenedItems.count == 4)
        #expect(harness.switcherController.groups.count == 2)
        #expect(harness.switcherInputMonitor.isRunning == true)

        await harness.switcherController.waitForPendingThumbnails()
        #expect(harness.switcherController.thumbnails.count == 4)
        for wid in [w1.windowID, w2.windowID, w3.windowID, w4.windowID] {
            let thumb = try #require(harness.switcherController.thumbnails[wid])
            #expect(thumb.width == 16)
            #expect(thumb.height == 10)
        }
        #expect(fakeThumbnails.requestedCaptures.count == 4)

        // 2. Cmd+` mode (.showAppWindowsSwitcher): filters strictly to active app (Safari) windows [w1, w2].
        #expect(harness.switcherController.handleShortcutAction(.showAppWindowsSwitcher) == true)
        #expect(harness.switcherController.scope == .appWindows(bundleIdentifier: "com.apple.Safari", pid: 601))
        #expect(Set(harness.switcherController.flattenedItems.map(\.windowID)) == Set([w1.windowID, w2.windowID]))
        #expect(harness.switcherController.flattenedItems.allSatisfy { $0.bundleIdentifier == "com.apple.Safari" })

        await harness.switcherController.waitForPendingThumbnails()
        #expect(harness.switcherController.thumbnails[w1.windowID] != nil)
        #expect(harness.switcherController.thumbnails[w2.windowID] != nil)

        harness.switcherController.dismiss()
        #expect(harness.switcherController.isShowing == false)
        #expect(harness.switcherInputMonitor.isRunning == false)
    }

    @Test("T1-F15-05: SwitcherController fuzzy search ranks Safari top match and preserves Stage grouping across grid and list layouts")
    @MainActor
    func switcherFuzzySearchAndStageGrouping() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let wSafariWork = E2ELayoutFixtures.makeTrackedWindow(
            id: 15051,
            pid: 610,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Swift Language Guide",
            displayStableKey: monitor.stableKey,
            isFocused: true
        )
        let wTerminalWork = E2ELayoutFixtures.makeTrackedWindow(
            id: 15052,
            pid: 611,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "zsh - build",
            displayStableKey: monitor.stableKey
        )
        let wNotesReview = E2ELayoutFixtures.makeTrackedWindow(
            id: 15053,
            pid: 612,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Release Checklist",
            displayStableKey: monitor.stableKey
        )
        let wSafariReview = E2ELayoutFixtures.makeTrackedWindow(
            id: 15054,
            pid: 610,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "PR Review",
            displayStableKey: monitor.stableKey
        )

        let harness = E2EM5Harness(
            prefix: "t1f1505",
            monitors: [monitor],
            initialWindows: [wSafariWork, wTerminalWork, wNotesReview, wSafariReview],
            focusedWindowID: wSafariWork.windowID
        )
        defer { harness.teardown() }

        harness.fakeBridge.configure { state in
            state.windowSpaces = [
                wSafariWork.windowID: [1],
                wTerminalWork.windowID: [1],
                wNotesReview.windowID: [1],
                wSafariReview.windowID: [1]
            ]
        }

        try await harness.stageManager.bootstrap()
        let workStage = try #require(harness.stageManager.stages.first)
        try harness.stageManager.renameStage(id: workStage.id, name: "Work")
        let reviewStage = try await harness.stageManager.createStage(
            name: "Review",
            mode: .native,
            primaryDisplayKey: monitor.stableKey,
            switchToNewStage: false
        )
        try await harness.stageManager.assignWindow(wSafariWork.windowID, toStageID: workStage.id)
        try await harness.stageManager.assignWindow(wTerminalWork.windowID, toStageID: workStage.id)
        try await harness.stageManager.assignWindow(wNotesReview.windowID, toStageID: reviewStage.id)
        try await harness.stageManager.assignWindow(wSafariReview.windowID, toStageID: reviewStage.id)

        #expect(harness.switcherController.show(scope: .allWindows, interactive: true) == true)
        #expect(harness.switcherController.groupingMode == .byStage)
        #expect(harness.switcherController.layoutMode == .grid)
        #expect(harness.switcherController.groups.map(\.stageName) == ["Work", "Review"])

        // Type fuzzy query "sfri" via SwitcherInputMonitoring.
        for ch in ["s", "f", "r", "i"] {
            #expect(harness.switcherInputMonitor.emitKeyDown(.character(ch)) == true)
        }
        #expect(harness.switcherController.searchQuery == "sfri")
        #expect(harness.switcherController.flattenedItems.count == 2)
        #expect(harness.switcherController.flattenedItems.first?.appName == "Safari")
        #expect(harness.switcherController.flattenedItems.allSatisfy { $0.appName == "Safari" && $0.score > 0 })
        #expect(harness.switcherController.groups.count == 2)
        #expect(harness.switcherController.groups[0].stageName == "Work")
        #expect(harness.switcherController.groups[0].items.map(\.windowID) == [wSafariWork.windowID])
        #expect(harness.switcherController.groups[1].stageName == "Review")
        #expect(harness.switcherController.groups[1].items.map(\.windowID) == [wSafariReview.windowID])

        // Toggle .list layout mode and verify Stage grouping & matches stay intact.
        harness.switcherController.setLayoutMode(.list)
        #expect(harness.switcherController.layoutMode == .list)
        #expect(harness.switcherController.viewModel.layoutMode == .list)
        #expect(harness.switcherController.groups.map(\.stageName) == ["Work", "Review"])
        #expect(harness.switcherController.flattenedItems.map(\.windowID) == [wSafariWork.windowID, wSafariReview.windowID])

        // Toggle back to .grid and search "term".
        harness.switcherController.setLayoutMode(.grid)
        harness.switcherController.setSearchQuery("term")
        #expect(harness.switcherController.layoutMode == .grid)
        #expect(harness.switcherController.flattenedItems.count == 1)
        #expect(harness.switcherController.flattenedItems[0].windowID == wTerminalWork.windowID)
        #expect(harness.switcherController.flattenedItems[0].appName == "Terminal")
        #expect(harness.switcherController.groups.count == 1)
        #expect(harness.switcherController.groups[0].stageName == "Work")
    }

    @Test("T1-F15-06: SwitcherController quick-close removes w3 and commits selection to switch Stage and focus target window")
    @MainActor
    func switcherSelectionAndQuickClose() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 15061,
            pid: 621,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Main Browser",
            displayStableKey: monitor.stableKey,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 15062,
            pid: 622,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Logs",
            displayStableKey: monitor.stableKey
        )
        let w3 = E2ELayoutFixtures.makeTrackedWindow(
            id: 15063,
            pid: 623,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Scratchpad",
            displayStableKey: monitor.stableKey
        )

        let harness = E2EM5Harness(
            prefix: "t1f1506",
            monitors: [monitor],
            initialWindows: [w1, w2, w3],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        harness.fakeBridge.configure { state in
            state.windowSpaces = [w1.windowID: [1], w2.windowID: [1], w3.windowID: [1]]
        }

        try await harness.stageManager.bootstrap()
        let stageA = try #require(harness.stageManager.stages.first)
        let stageB = try await harness.stageManager.createStage(
            name: "Ops",
            mode: .native,
            primaryDisplayKey: monitor.stableKey,
            switchToNewStage: false
        )
        try await harness.stageManager.assignWindow(w1.windowID, toStageID: stageA.id)
        try await harness.stageManager.assignWindow(w3.windowID, toStageID: stageA.id)
        try await harness.stageManager.assignWindow(w2.windowID, toStageID: stageB.id)

        #expect(harness.switcherController.show(scope: .allWindows, interactive: true) == true)
        #expect(harness.switcherController.flattenedItems.count == 3)

        // Select w3 and invoke quick close cleanly via closeSelectedWindow / closeWindow(_:).
        harness.switcherController.selectWindow(w3.windowID, interactive: true)
        #expect(harness.switcherController.selectedWindowID == w3.windowID)
        await harness.switcherController.closeSelectedWindow()

        #expect(harness.applier.closedWindowIDs == [w3.windowID])
        #expect(harness.switcherController.flattenedItems.contains(where: { $0.windowID == w3.windowID }) == false)
        #expect(harness.switcherController.flattenedItems.count == 2)

        // Select w2 (in Stage B) and commit selection.
        harness.switcherController.selectWindow(w2.windowID, interactive: true)
        let committedID = await harness.switcherController.commitSelection()
        #expect(committedID == w2.windowID)
        #expect(harness.switcherController.isShowing == false)
        #expect(harness.stageManager.activeStageID == stageB.id)
        #expect(harness.applier.raisedWindows.contains(w2.windowID))
        #expect(harness.applier.focusedWindows.last == w2.windowID)
    }

    // MARK: - F16: Multi-Display Continuity, Sleep/Wake, SavedSetups & 7-Browser Tabs (7 Tests)

    @Test("T1-F16-01: PreSleepTransitionGate pauses topology churn on willSleep and writes exact placements to workspace-checkpoint.json")
    @MainActor
    func preSleepTransitionGateWritesAtomicCheckpoint() async throws {
        let pair = E2ELayoutFixtures.makeDualMonitorPair()
        let w1Frame = CGRect(x: 60, y: 80, width: 800, height: 600)
        let w2Frame = CGRect(x: 1980, y: 260, width: 700, height: 550)

        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 16011,
            pid: 701,
            bundleIdentifier: "com.apple.dt.Xcode",
            appName: "Xcode",
            title: "Workspace",
            frame: w1Frame,
            displayStableKey: pair.primary.stableKey,
            displayID: pair.primary.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 16012,
            pid: 702,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Documentation",
            frame: w2Frame,
            displayStableKey: pair.secondary.stableKey,
            displayID: pair.secondary.displayID
        )

        let harness = E2EM6Harness(
            prefix: "t1f1601",
            monitors: [pair.primary, pair.secondary],
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        harness.fakeBridge.configure { state in
            state.windowSpaces = [w1.windowID: [1], w2.windowID: [11]]
        }

        try await harness.stageManager.bootstrap()
        let stage1 = try #require(harness.stageManager.stages.first)
        let stage2 = try await harness.stageManager.createStage(
            name: "Reference",
            mode: .bentoBox,
            primaryDisplayKey: pair.secondary.stableKey,
            switchToNewStage: false
        )
        try await harness.stageManager.assignWindow(w1.windowID, toStageID: stage1.id)
        try await harness.stageManager.assignWindow(w2.windowID, toStageID: stage2.id)

        harness.continuityCoordinator.start()
        harness.sleepWakeGate.start()

        harness.notificationObserver.emit(.willSleep)
        #expect(harness.sleepWakeGate.currentPhase == .sleeping)
        #expect(harness.sleepWakeGate.isRelayoutGated == true)

        await harness.continuityCoordinator.waitForGateTransitions(1)

        let checkpointURL = harness.workspace.paths.workspaceCheckpointURL
        #expect(FileManager.default.fileExists(atPath: checkpointURL.path) == true)
        #expect(harness.continuityCoordinator.lastCheckpoint?.reason == .preSleep)

        let diskOutcome = try harness.workspace.durableFile.readMigratableOrQuarantineWithOutcome(
            WorkspaceCheckpointRecord.self,
            from: checkpointURL
        )
        guard case let .loaded(diskCheckpoint) = diskOutcome else {
            Issue.record("Expected .loaded WorkspaceCheckpointRecord, got \(diskOutcome)")
            return
        }
        #expect(diskCheckpoint.schemaVersion == WorkspaceCheckpointRecord.currentSchemaVersion)
        #expect(diskCheckpoint.reason == .preSleep)
        #expect(diskCheckpoint.connectedDisplays.count == 2)
        #expect(diskCheckpoint.activeStageID == stage1.id)
        #expect(diskCheckpoint.stages.count == 2)

        let persistedStage1 = try #require(diskCheckpoint.stages.first(where: { $0.id == stage1.id }))
        let persistedStage2 = try #require(diskCheckpoint.stages.first(where: { $0.id == stage2.id }))
        #expect(persistedStage1.windows.first(where: { $0.windowID == w1.windowID })?.lastKnownFrame?.cgRect == w1Frame)
        #expect(persistedStage1.windows.first(where: { $0.windowID == w1.windowID })?.displayKey == pair.primary.stableKey)
        #expect(persistedStage2.windows.first(where: { $0.windowID == w2.windowID })?.lastKnownFrame?.cgRect == w2Frame)
        #expect(persistedStage2.windows.first(where: { $0.windowID == w2.windowID })?.displayKey == pair.secondary.stableKey)
    }

    @Test("T1-F16-02: Disconnecting D2 moves its stages/windows into DisplayHoldingStage and reconnecting D2 restores them back")
    @MainActor
    func continuityTopologyDisconnectHoldsAndReconnectRestores() async throws {
        let pair = E2ELayoutFixtures.makeDualMonitorPair()
        let w1Frame = CGRect(x: 80, y: 80, width: 700, height: 500)
        let w2OriginalFrame = CGRect(x: 2040, y: 260, width: 720, height: 540)

        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 16021,
            pid: 711,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Main Shell",
            frame: w1Frame,
            displayStableKey: pair.primary.stableKey,
            displayID: pair.primary.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 16022,
            pid: 712,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Secondary Docs",
            frame: w2OriginalFrame,
            displayStableKey: pair.secondary.stableKey,
            displayID: pair.secondary.displayID
        )

        let harness = E2EM6Harness(
            prefix: "t1f1602",
            monitors: [pair.primary, pair.secondary],
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        harness.fakeBridge.configure { state in
            state.windowSpaces = [w1.windowID: [1], w2.windowID: [11]]
        }

        try await harness.stageManager.bootstrap()
        let stage1 = try #require(harness.stageManager.stages.first)
        let stage2 = try await harness.stageManager.createStage(
            name: "External Display Stage",
            mode: .native,
            primaryDisplayKey: pair.secondary.stableKey,
            switchToNewStage: false
        )
        try await harness.stageManager.assignWindow(w1.windowID, toStageID: stage1.id)
        try await harness.stageManager.assignWindow(w2.windowID, toStageID: stage2.id)

        harness.continuityCoordinator.start()
        harness.sleepWakeGate.start()
        _ = try harness.continuityCoordinator.captureCheckpoint(reason: .manual)

        // 1. Disconnect secondary display D2.
        harness.topologyProvider.setMonitors([pair.primary], events: [.disconnected(pair.secondary)])
        await harness.continuityCoordinator.waitForPendingTasks()

        #expect(harness.holdingStage.isEmpty == false)
        let heldEntry = try #require(harness.holdingStage.entry(forDisplayKey: pair.secondary.stableKey))
        #expect(heldEntry.displayFingerprint == pair.secondary.fingerprint)
        #expect(heldEntry.stages.map(\.id) == [stage2.id])
        #expect(heldEntry.heldWindows[w2.windowID] != nil)
        #expect(heldEntry.heldWindows[w2.windowID]?.record.lastKnownFrame?.cgRect == w2OriginalFrame)

        // Reflect temporary fallback placement of w2 on primary in WindowTracker before reconnect.
        let relocatedW2Frame = try #require(harness.applier.latestFramesByWindow[w2.windowID])
        #expect(pair.primary.safeAreaFrame.contains(relocatedW2Frame))
        let movedW2 = E2ELayoutFixtures.makeTrackedWindow(
            id: w2.windowID.rawValue,
            pid: w2.pid,
            bundleIdentifier: w2.bundleIdentifier,
            appName: w2.appName,
            title: w2.title,
            frame: relocatedW2Frame,
            displayStableKey: pair.primary.stableKey,
            displayID: pair.primary.displayID
        )
        harness.windowTracker.setWindows([w1, movedW2], focusedWindowID: w1.windowID, emitSnapshot: false)

        // 2. Reconnect D2 matching DisplayFingerprint -> reclaimed & restored back onto D2.
        harness.topologyProvider.setMonitors([pair.primary, pair.secondary], events: [.connected(pair.secondary)])
        await harness.continuityCoordinator.waitForPendingTasks()

        #expect(harness.holdingStage.isEmpty == true)
        #expect(harness.continuityCoordinator.lastRestoreSummary?.status == .restored)
        #expect(harness.continuityCoordinator.lastRestoreSummary?.reclaimedDisplayKeys == [pair.secondary.stableKey])
        #expect(harness.applier.latestFramesByWindow[w2.windowID] == w2OriginalFrame)
        #expect(harness.stageManager.stageContaining(windowID: w2.windowID)?.id == stage2.id)
    }

    @Test("T1-F16-03: WakeRestoreUndoTransaction reverts windows and active Stage cleanly back to immediate post-wake positions")
    @MainActor
    func wakeRestoreUndoTransactionRevertsToPostWakeState() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let preSleepFrame = CGRect(x: 100, y: 100, width: 700, height: 500)
        let postWakeDisplacedFrame = CGRect(x: 520, y: 320, width: 420, height: 320)

        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 16031,
            pid: 721,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Journal",
            frame: preSleepFrame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 16032,
            pid: 722,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Monitor",
            frame: CGRect(x: 150, y: 150, width: 650, height: 480),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )

        let harness = E2EM6Harness(
            prefix: "t1f1603",
            monitors: [monitor],
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID,
            wakeSettleDuration: 0.75
        )
        defer { harness.teardown() }

        harness.fakeBridge.configure { state in
            state.windowSpaces = [w1.windowID: [1], w2.windowID: [1]]
        }

        try await harness.stageManager.bootstrap()
        let stage1 = try #require(harness.stageManager.stages.first)
        let stage2 = try await harness.stageManager.createStage(
            name: "PostWakeStage",
            mode: .native,
            primaryDisplayKey: monitor.stableKey,
            switchToNewStage: false
        )
        try await harness.stageManager.assignWindow(w1.windowID, toStageID: stage1.id)
        try await harness.stageManager.assignWindow(w2.windowID, toStageID: stage2.id)

        harness.continuityCoordinator.start()
        harness.sleepWakeGate.start()

        // 1. Pre-sleep checkpoint.
        harness.notificationObserver.emit(.willSleep)
        await harness.continuityCoordinator.waitForGateTransitions(1)

        // 2. Simulate OS displacing w1 and switching active stage before wake settle completes.
        let displacedW1 = E2ELayoutFixtures.makeTrackedWindow(
            id: w1.windowID.rawValue,
            pid: w1.pid,
            bundleIdentifier: w1.bundleIdentifier,
            appName: w1.appName,
            title: w1.title,
            frame: postWakeDisplacedFrame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        harness.windowTracker.setWindows([displacedW1, w2], focusedWindowID: w2.windowID, emitSnapshot: false)
        _ = try await harness.stageManager.switchToStage(stage2.id, reason: .userAction)
        #expect(harness.stageManager.activeStageID == stage2.id)

        // 3. Wake + settle completes -> coordinator restores pre-sleep frame and stage1.
        harness.notificationObserver.emit(.didWake)
        await harness.continuityCoordinator.waitForGateTransitions(2)
        await harness.sleepController.waitUntilSleepCount(1)
        #expect(harness.sleepController.resumeNext() == true)
        await harness.sleepWakeGate.waitForSettleTask()
        await harness.continuityCoordinator.waitForGateTransitions(3)

        #expect(harness.continuityCoordinator.lastRestoreSummary?.status == .restored)
        #expect(harness.applier.latestFramesByWindow[w1.windowID] == preSleepFrame)
        #expect(harness.stageManager.activeStageID == stage1.id)
        #expect(harness.continuityCoordinator.lastUndoTransaction != nil)

        // 4. Invoke wake-restore undo -> reverts w1 back to post-wake displaced frame and stage2.
        let rollback = try #require(try await harness.continuityCoordinator.undoLastRestore())
        #expect(rollback.deferredForRedLine4 == false)
        #expect(rollback.wasAlreadyRolledBack == false)
        #expect(rollback.restoredFrameCount >= 1)
        #expect(rollback.restoredActiveStageID == stage2.id)
        #expect(harness.applier.latestFramesByWindow[w1.windowID] == postWakeDisplacedFrame)
        #expect(harness.stageManager.activeStageID == stage2.id)
    }

    @Test("T1-F16-04: SavedSetupLibrary performs save, list, rename, delete CRUD under saved-setups/ with schemaVersion")
    @MainActor
    func savedSetupLibraryCRUDAndReload() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 16041,
            pid: 731,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Build",
            frame: CGRect(x: 40, y: 40, width: 900, height: 700),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let harness = E2EM6Harness(
            prefix: "t1f1604",
            monitors: [monitor],
            initialWindows: [w1],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        try await harness.stageManager.bootstrap()
        let stage1 = try #require(harness.stageManager.stages.first)
        try harness.stageManager.renameStage(id: stage1.id, name: "Coding")
        try harness.stageManager.setStageMode(id: stage1.id, mode: .bentoBox)
        try await harness.stageManager.assignWindow(w1.windowID, toStageID: stage1.id)

        // Create / Save
        let saved = try await harness.savedSetupLibrary.captureCurrentSetup(
            name: "Dev Setup",
            stageCoordinator: harness.stageManager,
            topologyProvider: harness.topologyProvider,
            windowTracker: harness.windowTracker,
            browserScripting: nil,
            missingDisplayPolicy: .moveToPrimary,
            includeBrowserTabs: false
        )
        #expect(saved.name == "Dev Setup")
        #expect(saved.schemaVersion == SavedSetupRecord.currentSchemaVersion)
        #expect(saved.stages.count == 1)
        #expect(saved.stages[0].windows.count == 1)

        let fileURL = harness.workspace.paths.savedSetupURL(id: saved.id)
        #expect(FileManager.default.fileExists(atPath: fileURL.path) == true)
        #expect(harness.savedSetupLibrary.allSetups().map(\.id) == [saved.id])

        // Reload via fresh SavedSetupLibrary
        let reloadedLibrary = SavedSetupLibrary(
            paths: harness.workspace.paths,
            durableFile: harness.workspace.durableFile
        )
        let initialLoad = try reloadedLibrary.loadAll()
        #expect(initialLoad.quarantined.isEmpty)
        #expect(initialLoad.unreadable.isEmpty)
        #expect(initialLoad.setups == [saved])

        // Rename
        harness.clock.advance(by: 5)
        let renamed = try harness.savedSetupLibrary.rename(id: saved.id, to: "Dev Setup Pro")
        #expect(renamed.name == "Dev Setup Pro")
        #expect(harness.savedSetupLibrary.setup(named: "Dev Setup Pro")?.id == saved.id)

        let afterRenameLoad = try reloadedLibrary.loadAll()
        #expect(afterRenameLoad.setups.first?.name == "Dev Setup Pro")

        // Delete
        try harness.savedSetupLibrary.delete(id: saved.id)
        #expect(harness.savedSetupLibrary.allSetups().isEmpty)
        #expect(FileManager.default.fileExists(atPath: fileURL.path) == false)

        let afterDeleteLoad = try reloadedLibrary.loadAll()
        #expect(afterDeleteLoad.setups.isEmpty)
    }

    @Test("T1-F16-05: WorkspaceRestoreEngine launches unlaunched app, restores stage & frames, and SavedSetupUndoTransaction reverts cleanly")
    @MainActor
    func workspaceRestoreEngineAndUndoTransaction() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let initialTerminalFrame = CGRect(x: 50, y: 50, width: 420, height: 380)
        let restoredTerminalFrame = CGRect(x: 0, y: 25, width: 960, height: 1015)
        let restoredTextEditFrame = CGRect(x: 960, y: 25, width: 960, height: 1015)

        let wTerminal = E2ELayoutFixtures.makeTrackedWindow(
            id: 16051,
            pid: 741,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Server",
            frame: initialTerminalFrame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )

        let harness = E2EM6Harness(
            prefix: "t1f1605",
            monitors: [monitor],
            initialWindows: [wTerminal],
            focusedWindowID: wTerminal.windowID,
            initiallyRunningBundleIDs: ["com.apple.Terminal"]
        )
        defer { harness.teardown() }

        let wTextEdit = E2ELayoutFixtures.makeTrackedWindow(
            id: 16052,
            pid: 742,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "README.md",
            frame: CGRect(x: 120, y: 120, width: 500, height: 500),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )

        // When WorkspaceRestoreEngine launches com.apple.TextEdit, populate its window in WindowTracker.
        harness.appLauncher.setOnLaunch { [weak harness] request in
            guard let harness, request.bundleIdentifier == "com.apple.TextEdit" else { return }
            await MainActor.run {
                harness.windowTracker.setWindows([wTerminal, wTextEdit], focusedWindowID: wTerminal.windowID)
            }
        }

        try await harness.stageManager.bootstrap()
        let initialStage = try #require(harness.stageManager.stages.first)
        try await harness.stageManager.assignWindow(wTerminal.windowID, toStageID: initialStage.id)

        let setupStageID = StageID()
        let setup = SavedSetupRecord(
            name: "Dev Setup",
            displayTopology: ContinuityTopologyResolver.makeTopologyRecords(from: [monitor]),
            stages: [
                SavedSetupStageRecord(
                    stageID: setupStageID,
                    name: "Work",
                    mode: .bentoBox,
                    displayKey: monitor.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.apple.Terminal",
                            appName: "Terminal",
                            titlePattern: "Server",
                            frame: PersistedRect(restoredTerminalFrame)
                        ),
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.apple.TextEdit",
                            appName: "TextEdit",
                            titlePattern: "README.md",
                            frame: PersistedRect(restoredTextEditFrame)
                        )
                    ]
                )
            ]
        )

        let result = try await harness.restoreEngine.restore(setup)
        #expect(result.launchedBundleIDs == ["com.apple.TextEdit"])
        #expect(result.failedLaunchBundleIDs.isEmpty)
        #expect(result.timedOutLaunchBundleIDs.isEmpty)
        #expect(result.matchedWindowCount == 2)
        #expect(result.appliedFrameCount == 2)
        #expect(result.createdStageIDs.count == 1)
        #expect(result.wasFrameApplyPaused == false)

        let createdStageID = result.createdStageIDs[0]
        #expect(harness.applier.latestFramesByWindow[wTerminal.windowID] == restoredTerminalFrame)
        #expect(harness.applier.latestFramesByWindow[wTextEdit.windowID] == restoredTextEditFrame)
        #expect(harness.stageManager.stage(for: createdStageID)?.windows.count == 2)
        #expect(harness.stageManager.activeStageID == createdStageID)

        // Trigger SavedSetupUndoTransaction rollback.
        let undoResult = try #require(try await harness.restoreEngine.undoLastRestore())
        #expect(undoResult.deferredForRedLine4 == false)
        #expect(undoResult.restoredFrameCount >= 1)
        #expect(undoResult.removedCreatedStageCount == 1)
        #expect(undoResult.restoredActiveStageID == initialStage.id)
        #expect(harness.applier.latestFramesByWindow[wTerminal.windowID] == initialTerminalFrame)
        #expect(harness.stageManager.activeStageID == initialStage.id)
        #expect(harness.stageManager.stage(for: createdStageID) == nil)
    }

    @Test("T1-F16-06: WorkspaceRestoreEngine applies MissingDisplayPolicy (.moveToPrimary, .holdInDisplayHoldingStage, .skip) accurately when D2 is absent")
    @MainActor
    func workspaceRestoreMissingDisplayPolicies() async throws {
        let pair = E2ELayoutFixtures.makeDualMonitorPair()
        let twoMonitorTopologies = ContinuityTopologyResolver.makeTopologyRecords(from: [pair.primary, pair.secondary])

        let stagePrimaryID = StageID()
        let stageSecondaryID = StageID()
        let setup = SavedSetupRecord(
            name: "Dual Setup",
            displayTopology: twoMonitorTopologies,
            stages: [
                SavedSetupStageRecord(
                    stageID: stagePrimaryID,
                    name: "Primary Stage",
                    mode: .native,
                    displayKey: pair.primary.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.apple.Terminal",
                            appName: "Terminal",
                            titlePattern: "Primary Shell",
                            frame: PersistedRect(x: 40, y: 40, width: 800, height: 600)
                        )
                    ]
                ),
                SavedSetupStageRecord(
                    stageID: stageSecondaryID,
                    name: "Secondary Stage",
                    mode: .native,
                    displayKey: pair.secondary.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.apple.TextEdit",
                            appName: "TextEdit",
                            titlePattern: "Secondary Notes",
                            frame: PersistedRect(x: 1960, y: 240, width: 700, height: 500)
                        )
                    ]
                )
            ],
            missingDisplayPolicy: .moveToPrimary
        )

        func makeWindows() -> (TrackedWindow, TrackedWindow) {
            let w1 = E2ELayoutFixtures.makeTrackedWindow(
                id: 16061,
                pid: 751,
                bundleIdentifier: "com.apple.Terminal",
                appName: "Terminal",
                title: "Primary Shell",
                frame: CGRect(x: 100, y: 100, width: 600, height: 500),
                displayStableKey: pair.primary.stableKey,
                displayID: pair.primary.displayID,
                isFocused: true
            )
            let w2 = E2ELayoutFixtures.makeTrackedWindow(
                id: 16062,
                pid: 752,
                bundleIdentifier: "com.apple.TextEdit",
                appName: "TextEdit",
                title: "Secondary Notes",
                frame: CGRect(x: 200, y: 150, width: 600, height: 500),
                displayStableKey: pair.primary.stableKey,
                displayID: pair.primary.displayID
            )
            return (w1, w2)
        }

        // 1. .moveToPrimary consolidates D2 stage & window onto Primary safe area.
        do {
            let (w1, w2) = makeWindows()
            let harness = E2EM6Harness(
                prefix: "t1f1606a",
                monitors: [pair.primary], // D2 absent
                initialWindows: [w1, w2],
                focusedWindowID: w1.windowID,
                initiallyRunningBundleIDs: ["com.apple.Terminal", "com.apple.TextEdit"]
            )
            defer { harness.teardown() }

            try await harness.stageManager.bootstrap()
            let result = try await harness.restoreEngine.restore(setup, missingDisplayPolicyOverride: .moveToPrimary)
            #expect(result.restoredStageIDs.count == 2)
            #expect(result.heldStageIDs.isEmpty)
            #expect(result.skippedStageIDs.isEmpty)
            #expect(result.appliedFrameCount == 2)

            let movedFrame = try #require(harness.applier.latestFramesByWindow[w2.windowID])
            #expect(pair.primary.safeAreaFrame.contains(movedFrame))
            let secondaryRestoredStage = try #require(
                harness.stageManager.stages.first(where: { $0.name == "Secondary Stage" })
            )
            #expect(secondaryRestoredStage.primaryDisplayKey == pair.primary.stableKey)
        }

        // 2. .holdInDisplayHoldingStage preserves D2 stage inside DisplayHoldingStage.
        do {
            let (w1, w2) = makeWindows()
            let harness = E2EM6Harness(
                prefix: "t1f1606b",
                monitors: [pair.primary],
                initialWindows: [w1, w2],
                focusedWindowID: w1.windowID,
                initiallyRunningBundleIDs: ["com.apple.Terminal", "com.apple.TextEdit"]
            )
            defer { harness.teardown() }

            try await harness.stageManager.bootstrap()
            let result = try await harness.restoreEngine.restore(
                setup,
                missingDisplayPolicyOverride: .holdInDisplayHoldingStage
            )
            #expect(result.restoredStageIDs.count == 1)
            #expect(result.heldStageIDs == [stageSecondaryID])
            #expect(result.skippedStageIDs.isEmpty)
            #expect(result.appliedFrameCount == 1)

            let heldEntry = try #require(harness.holdingStage.entry(forDisplayKey: pair.secondary.stableKey))
            #expect(heldEntry.stages.map(\.id) == [stageSecondaryID])
        }

        // 3. .skip skips D2 stage placement without holding or moving to primary.
        do {
            let (w1, w2) = makeWindows()
            let harness = E2EM6Harness(
                prefix: "t1f1606c",
                monitors: [pair.primary],
                initialWindows: [w1, w2],
                focusedWindowID: w1.windowID,
                initiallyRunningBundleIDs: ["com.apple.Terminal", "com.apple.TextEdit"]
            )
            defer { harness.teardown() }

            try await harness.stageManager.bootstrap()
            let result = try await harness.restoreEngine.restore(setup, missingDisplayPolicyOverride: .skip)
            #expect(result.restoredStageIDs.count == 1)
            #expect(result.heldStageIDs.isEmpty)
            #expect(result.skippedStageIDs == [stageSecondaryID])
            #expect(result.appliedFrameCount == 1)
            #expect(harness.holdingStage.isEmpty == true)
        }
    }

    @Test("T1-F16-07: BrowserTabScripting generates dialect-specific AppleScript and parses/restores tabs for all 7 SupportedBrowser cases")
    func browserTabScriptingAll7Browsers() async throws {
        #expect(SupportedBrowser.allCases.count == 7)
        let expectedCases: Set<SupportedBrowser> = [
            .safari, .chrome, .arc, .brave, .edge, .vivaldi, .zenFirefox
        ]
        #expect(Set(SupportedBrowser.allCases) == expectedCases)

        let executor = E2EFakeAppleScriptExecutor()
        let scripting = BrowserTabScripting(executor: executor, defaultTimeout: .seconds(5))

        for browser in SupportedBrowser.allCases {
            executor.clearCalls()
            let bundleID = browser.primaryBundleID
            let primaryURL = "https://example.com/\(browser.rawValue)/one"
            let secondaryURL = "https://swift.org/\(browser.rawValue)/two"

            // 1. Capture / Save tabs
            if browser.dialect == .gecko {
                // Zen/Firefox exposes window names (BS_WIN) with limited dictionary (no tab/URL scripting dictionary).
                executor.enqueueResult(
                    AppleScriptExecutionResult(
                        stdout: "BS_WIN\t1\tZen Workspace",
                        stderr: "",
                        terminationStatus: 0
                    )
                )
            } else {
                let stdout = [
                    "BS_WIN\t1\t\(browser.rawValue) Window",
                    "BS_TAB\t1\t1\t\(primaryURL)\tTab One",
                    "BS_TAB\t1\t0\t\(secondaryURL)\tTab Two"
                ].joined(separator: "\n")
                executor.enqueueResult(AppleScriptExecutionResult(stdout: stdout, stderr: "", terminationStatus: 0))
            }

            let captureOutcomes = await scripting.captureTabsSafely(forBundleIDs: [bundleID])
            #expect(captureOutcomes.count == 1)
            guard case let .captured(capturedBundleID, capturedGroups, hasLimitedDictionary) = captureOutcomes[0] else {
                Issue.record("Expected .captured for \(browser.rawValue), got \(captureOutcomes[0])")
                continue
            }
            #expect(capturedBundleID == bundleID)
            #expect(hasLimitedDictionary == (browser == .zenFirefox))

            let saveCall = try #require(executor.recordedCalls.last)
            #expect(saveCall.script.contains("tell application id \"\(bundleID)\""))
            switch browser.dialect {
            case .safari:
                #expect(saveCall.script.contains("index of current tab of w"))
            case .chromium:
                #expect(saveCall.script.contains("active tab index of w"))
            case .arc:
                #expect(saveCall.script.contains("active tab of w"))
            case .gecko:
                #expect(saveCall.script.contains("name of w"))
                #expect(!saveCall.script.contains("URL of t"))
            }

            if browser == .zenFirefox {
                #expect(capturedGroups.count == 1)
                #expect(capturedGroups[0].windowTitle == "Zen Workspace")
                #expect(capturedGroups[0].tabs.isEmpty)
            } else {
                #expect(capturedGroups.count == 1)
                #expect(capturedGroups[0].tabs.count == 2)
                #expect(capturedGroups[0].tabs[0] == SavedBrowserTabRecord(
                    urlString: primaryURL,
                    title: "Tab One",
                    isPinned: false,
                    isActive: true
                ))
                #expect(capturedGroups[0].tabs[1] == SavedBrowserTabRecord(
                    urlString: secondaryURL,
                    title: "Tab Two",
                    isPinned: false,
                    isActive: false
                ))
            }

            // 2. Restore tabs (all 7/7 browsers, including open location fallback for Zen/Firefox)
            executor.clearCalls()
            executor.enqueueResult(AppleScriptExecutionResult(stdout: "", stderr: "", terminationStatus: 0))

            let restoreGroup = SavedBrowserTabGroupRecord(
                browserBundleID: bundleID,
                windowTitle: "Restored \(browser.rawValue)",
                tabs: [
                    SavedBrowserTabRecord(urlString: primaryURL, title: "Tab One", isActive: false),
                    SavedBrowserTabRecord(urlString: secondaryURL, title: "Tab Two", isActive: true)
                ]
            )
            let restoreOutcomes = await scripting.restoreTabs([restoreGroup], activate: false)
            #expect(restoreOutcomes == [
                .restored(bundleID: bundleID, windowTitle: "Restored \(browser.rawValue)", tabCount: 2)
            ])

            let restoreCall = try #require(executor.recordedCalls.last)
            #expect(restoreCall.script.contains("tell application id \"\(bundleID)\""))
            #expect(restoreCall.script.contains(primaryURL))
            #expect(restoreCall.script.contains(secondaryURL))
            switch browser.dialect {
            case .safari:
                #expect(restoreCall.script.contains("make new document with properties {URL:"))
                #expect(restoreCall.script.contains("set current tab to tab 2"))
            case .chromium:
                #expect(restoreCall.script.contains("set URL of active tab of newWin to"))
                #expect(restoreCall.script.contains("set active tab index of newWin to 2"))
            case .arc:
                #expect(restoreCall.script.contains("make new tab with properties {URL:"))
                #expect(restoreCall.script.contains("select tab 2"))
            case .gecko:
                #expect(restoreCall.script.contains("open location \"\(primaryURL)\""))
                #expect(restoreCall.script.contains("open location \"\(secondaryURL)\""))
            }
        }
    }
}
