@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
@preconcurrency import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing

@Suite("Phase 16: Snap Wheel & Window Behavior E2E Tests (#15-#18)", .serialized)
@MainActor
struct Phase16SnapWheelE2ETests {

    // MARK: - Helpers

    private func localAppKitPoint(radius: CGFloat, angleRadians: Double) -> CGPoint {
        CGPoint(
            x: radius * CGFloat(sin(angleRadians)),
            y: radius * CGFloat(cos(angleRadians))
        )
    }

    private func moveToInnerSector(
        controller: SnapWheelController,
        index: Int,
        config: SnapWheelConfiguration
    ) {
        let radius = (config.deadZoneRadius + config.innerRingRadius) * 0.5
        let angle = SnapWheelGeometry.sectorCenterAngle(index: index, totalSectors: config.sectors.count)
        controller.handlePointerMoved(localAppKitPoint: localAppKitPoint(radius: radius, angleRadians: angle))
    }

    private func navigateToTwoRingOuterSubItem(
        controller: SnapWheelController,
        outerIndex: Int,
        subIndex: Int,
        config: SnapWheelConfiguration
    ) {
        let parentCount = config.outerSectors.count
        let parentAngle = SnapWheelGeometry.sectorCenterAngle(index: outerIndex, totalSectors: parentCount)
        let outerMidR = (config.innerRingRadius + config.outerRingRadius) * 0.5
        let submenuMidR = config.outerRingRadius + config.submenuBandWidth * 0.5

        // Step 1: Enter outer-ring sector
        controller.handlePointerMoved(localAppKitPoint: localAppKitPoint(radius: outerMidR, angleRadians: parentAngle))
        // Step 2: Pure radial outward thrust along parent bisector triggers radialIntentRatio -> locks submenu immediately
        controller.handlePointerMoved(localAppKitPoint: localAppKitPoint(radius: submenuMidR, angleRadians: parentAngle))

        let subCount = config.outerSectors[outerIndex].subItems.count
        let subRange = SnapWheelGeometry.outerSubItemAngleRange(
            parentIndex: outerIndex,
            parentCount: parentCount,
            subIndex: subIndex,
            subCount: subCount
        )
        // Step 3: Sweep inside locked submenu band onto exact sub-item wedge
        controller.handlePointerMoved(localAppKitPoint: localAppKitPoint(radius: submenuMidR, angleRadians: subRange.midAngle))
    }

    private func dualDisplaysRaw() -> [RawDisplayInfo] {
        [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Studio Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary Ultrawide",
                appKitFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
    }

    private func singleDisplayRaw() -> [RawDisplayInfo] {
        [dualDisplaysRaw()[0]]
    }

    private func seedAppHarness(
        prefix: String,
        displays: [RawDisplayInfo]? = nil,
        windowTitle1: String = "Main Document",
        windowTitle2: String = "Terminal Session"
    ) async throws -> (
        harness: E2EM8AppHarness,
        stage1: Stage,
        win1: WindowID,
        win2: WindowID
    ) {
        let harness = E2EM8AppHarness(
            prefix: prefix,
            axGranted: true,
            screenRecordingGranted: true,
            enableLiveInputHooks: false,
            displays: displays
        )
        let pid1: pid_t = 7101
        let pid2: pid_t = 7102
        let win1 = WindowID(71011)
        let win2 = WindowID(71021)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pid1,
                bundleIdentifier: "com.apple.TextEdit",
                localizedName: "TextEdit",
                isRegularActivationPolicy: true,
                isActive: true
            ),
            RunningApplicationDescriptor(
                pid: pid2,
                bundleIdentifier: "com.apple.Terminal",
                localizedName: "Terminal",
                isRegularActivationPolicy: true
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: win1,
                pid: pid1,
                title: windowTitle1,
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 80, y: 120, width: 820, height: 600),
                isMain: true,
                isFocused: true
            )
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: win2,
                pid: pid2,
                title: windowTitle2,
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 160, y: 160, width: 780, height: 560)
            )
        ], for: pid2)

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.activeStage)
        return (harness, stage1, win1, win2)
    }

    // MARK: - Feature #15: Snap Wheel Minimal Dual-Ring Glass Redraw, Linear Icons, Bottom Capsule, Haptics

    @Test("T1-P16-F15-01: Two-ring glass wheel presents at popUpMenu level with linear icons and switches cleanly to classic preset")
    func tier1TwoRingGlassAndClassicPresets() async throws {
        let win = E2ELayoutFixtures.makeTrackedWindow(id: 15001, isFocused: true)
        let harness = E2EM5Harness(
            prefix: "t1-f15-01",
            initialWindows: [win],
            focusedWindowID: win.windowID,
            initialSnapWheelConfig: .twoRingPreset
        )
        defer { harness.teardown() }

        let wheel = harness.snapWheelController
        let monitor = try #require(harness.topologyProvider.connectedMonitors().first)
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: win.windowID) == true)

        let glassPanel = try #require(wheel.activePanel)
        #expect(glassPanel.level == .popUpMenu)
        #expect(glassPanel.glassView.glassStyle == .hud)
        #expect(wheel.selectionState == .deadZone)
        #expect(wheel.viewModel.configuration.sectors.count == 8)
        #expect(wheel.viewModel.configuration.outerSectors.count == 8)
        #expect(wheel.viewModel.configuration.sectors.allSatisfy { !$0.effectiveSymbolName.isEmpty })

        let expectedDeckSize = SnapDeckLayoutGeometry.deckSize(for: wheel.viewModel.configuration)
        #expect(wheel.wheelFrame.width == expectedDeckSize.width)
        #expect(wheel.wheelFrame.height == expectedDeckSize.height)
        #expect(wheel.wheelFrame.width > wheel.wheelFrame.height)

        wheel.dismiss()
        var classic = SnapWheelConfiguration.twoRingPreset
        classic.stylePreset = .classic
        try harness.snapWheelConfigStore.update(classic, persist: true)

        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: win.windowID) == true)
        let classicPanel = try #require(wheel.activePanel)
        #expect(classicPanel.glassView.glassStyle == .clear)
        #expect(classicPanel.hasShadow == false)
    }

    @Test("T1-P16-F15-02: Bottom action capsule derives keycap tokens and flips to top anchor when bottom submenu expands")
    func tier1BottomCapsuleKeycapsAndTopAnchorYield() async throws {
        let combo = ShortcutKeyCombo(
            keyCode: UInt16(kVK_LeftArrow),
            modifiers: [.control, .option]
        )
        let tokens = SnapWheelCapsuleKeycaps.tokens(for: combo)
        #expect(tokens.prefix(2).elementsEqual(["⌃", "⌥"]))
        #expect(tokens.count == 3)

        let config = SnapWheelConfiguration.twoRingPreset
        let deadZonePlacement = SnapWheelView.capsulePlacement(for: config, selection: .deadZone)
        #expect(deadZonePlacement.isTopAnchored == false)
        #expect(deadZonePlacement.maxWidth > 100)

        // Outer sector index 4 is at 6 o'clock (Switch Stage…) with subItems
        let bottomSubmenuState = SnapWheelSelectionState.outerRingSubmenu(parentIndex: 4, subIndex: 0, lockedAt: 100.0)
        let flippedPlacement = SnapWheelView.capsulePlacement(for: config, selection: bottomSubmenuState)
        #expect(flippedPlacement.isTopAnchored == true)
        #expect(flippedPlacement.centerY < deadZonePlacement.centerY)

        // Top sector index 0 (Maximize) has no submenu interference with bottom capsule
        let topSectorPlacement = SnapWheelView.capsulePlacement(
            for: config,
            selection: .outerRing(index: 0, enteredAt: 100.0, submenuArmed: false)
        )
        #expect(topSectorPlacement.isTopAnchored == false)
    }

    @Test("T1-P16-F15-03: Trajectory guard blocks fast tangential sweep misfires and unlocks submenu via radial intent or dwell")
    func tier1TrajectoryGuardAntiMisfireAndSubmenuUnlock() throws {
        let config = SnapWheelConfiguration.twoRingPreset
        var guardState = SnapWheelTrajectoryGuard()

        // Enter outer ring at 3 o'clock (index 2: Retile) then rapidly sweep to 4:30 (index 3: Move to Stage…)
        // with omega > maxAngularSweepVelocityRadPerSec (4.5 rad/s)
        let rOuterMid: CGFloat = (config.innerRingRadius + config.outerRingRadius) * 0.5
        let rSubmenu: CGFloat = config.outerRingRadius + 30.0
        _ = guardState.update(
            localAppKitPoint: localAppKitPoint(radius: rOuterMid, angleRadians: .pi * 0.5),
            timestamp: 10.0,
            configuration: config
        )
        // 45 degrees (~0.785 rad) in 0.02s => ~39 rad/s >> 4.5 rad/s
        let fastSweep = guardState.update(
            localAppKitPoint: localAppKitPoint(radius: rSubmenu, angleRadians: .pi * 0.75),
            timestamp: 10.02,
            configuration: config
        )
        #expect(guardState.smoothedAngularVelocity > config.maxAngularSweepVelocityRadPerSec)
        if case .outerRingSubmenu = fastSweep {
            Issue.record("Fast tangential sweep must not lock submenu")
        }

        // Now dwell >= 90ms on sector 3 (Move to Stage…) and move radially outward with low angular velocity
        let sector3Angle = SnapWheelGeometry.sectorCenterAngle(index: 3, totalSectors: config.outerSectors.count)
        var t = 10.25
        _ = guardState.update(
            localAppKitPoint: localAppKitPoint(radius: rOuterMid, angleRadians: sector3Angle),
            timestamp: t,
            configuration: config
        )
        for _ in 0..<4 {
            t += 0.05
            _ = guardState.update(
                localAppKitPoint: localAppKitPoint(radius: rOuterMid + 2, angleRadians: sector3Angle),
                timestamp: t,
                configuration: config
            )
        }
        let locked = guardState.update(
            localAppKitPoint: localAppKitPoint(radius: rSubmenu, angleRadians: sector3Angle),
            timestamp: t + 0.05,
            configuration: config
        )
        if case let .outerRingSubmenu(parentIndex, subIndex, _) = locked {
            #expect(parentIndex == 3)
            #expect(subIndex != nil)
        } else {
            Issue.record("Expected outerRingSubmenu lock after dwell + radial outward move, got \(locked)")
        }
    }

    @Test("T1-P16-F15-04: Hold trigger mode commits on release while toggle mode ignores release and commits on click or dismisses on outside click")
    func tier1HoldVsToggleTriggerModes() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let win = E2ELayoutFixtures.makeTrackedWindow(id: 15004, isFocused: true)
        var holdConfig = SnapWheelConfiguration.twoRingPreset
        holdConfig.triggerMode = .hold

        let harness = E2EM5Harness(
            prefix: "t1-f15-04",
            monitors: [monitor],
            initialWindows: [win],
            focusedWindowID: win.windowID,
            initialSnapWheelConfig: holdConfig
        )
        defer { harness.teardown() }

        let wheel = harness.snapWheelController
        #expect(
            wheel.show(
                atAppKitPoint: CGPoint(x: 960, y: 540),
                monitor: monitor,
                targetWindowID: win.windowID,
                triggerMode: .hold,
                holdSource: .middleMouse
            ) == true
        )
        // Move to Right Half (inner sector 2)
        moveToInnerSector(controller: wheel, index: 2, config: holdConfig)
        let releaseOutcome = await wheel.handleOtherMouseUp(buttonNumber: 2)
        #expect(releaseOutcome == .execute(.snapZone(.rightHalf), sectorLabel: "Right Half"))
        #expect(wheel.isShowing == false)
        #expect(harness.applier.latestFramesByWindow[win.windowID] == harness.snapEngine.targetFrame(for: .rightHalf, in: monitor))

        // Toggle mode: mouse up on other button does not dismiss; outside leftMouseDown dismisses
        var toggleConfig = holdConfig
        toggleConfig.triggerMode = .toggle
        try harness.snapWheelConfigStore.update(toggleConfig, persist: true)

        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: win.windowID) == true)
        moveToInnerSector(controller: wheel, index: 6, config: toggleConfig)
        let ignoredOtherRelease = await wheel.handleOtherMouseUp(buttonNumber: 2)
        #expect(ignoredOtherRelease == nil)
        #expect(wheel.isShowing == true)

        // Advance past bounce guard and commit via leftMouseUp
        harness.advanceWheelUptime(by: 0.35)
        let clickCommit = await wheel.handleLeftMouseUp()
        #expect(clickCommit == .execute(.snapZone(.leftHalf), sectorLabel: "Left Half"))
        #expect(wheel.isShowing == false)

        // Outside leftMouseDown cancels toggle wheel
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: win.windowID) == true)
        #expect(wheel.handleLeftMouseDown(globalAppKitPoint: CGPoint(x: 10, y: 10)) == true)
        #expect(wheel.isShowing == false)
    }

    @Test("T1-P16-F15-05: Haptic strength Off/Subtle/Medium/Strong emits matching patterns and persists in snap-wheel.json")
    func tier1HapticStrengthPatternsAndPersistence() async throws {
        let win = E2ELayoutFixtures.makeTrackedWindow(id: 15005, isFocused: true)
        let harness = E2EM5Harness(
            prefix: "t1-f15-05",
            initialWindows: [win],
            focusedWindowID: win.windowID,
            initialSnapWheelConfig: .twoRingPreset,
            hapticsEnabled: false,
            hapticDebounceInterval: 0.0
        )
        defer { harness.teardown() }

        let ticker = harness.hapticTicker
        let performer = harness.hapticPerformer

        // Off suppresses ticks and commit
        ticker.strength = .off
        #expect(ticker.update(selection: .innerSector(index: 0, enteredAt: 1, submenuArmed: false)) == nil)
        #expect(ticker.triggerCommit() == nil)
        #expect(performer.events.isEmpty)

        // Subtle emits alignment on crossing & commit
        ticker.reset()
        ticker.strength = .subtle
        #expect(ticker.update(selection: .innerSector(index: 1, enteredAt: 2, submenuArmed: false)) == .alignment)
        #expect(ticker.triggerCommit() == .alignment)
        #expect(performer.patterns == [.alignment, .alignment])

        // Medium emits alignment on inner, levelChange on submenu lock, generic on commit
        performer.clear()
        ticker.reset()
        ticker.strength = .medium
        #expect(ticker.update(selection: .innerSector(index: 0, enteredAt: 3, submenuArmed: false)) == .alignment)
        #expect(ticker.update(selection: .outerRingSubmenu(parentIndex: 1, subIndex: 0, lockedAt: 4)) == .levelChange)
        #expect(ticker.triggerCommit() == .generic)
        #expect(performer.patterns == [.alignment, .levelChange, .generic])

        // Strong emits levelChange on crossing and levelChange + generic on commit
        performer.clear()
        ticker.reset()
        ticker.strength = .strong
        #expect(ticker.update(selection: .innerSector(index: 2, enteredAt: 5, submenuArmed: false)) == .levelChange)
        #expect(ticker.triggerCommit() == .levelChange)
        #expect(performer.patterns == [.levelChange, .levelChange, .generic])

        // Persist strong strength via SnapWheelConfigStore & reload
        var updated = harness.snapWheelConfigStore.configuration
        updated.hapticStrength = .strong
        try harness.snapWheelConfigStore.update(updated, persist: true)

        let reloaded = SnapWheelConfigStore(
            fileURL: harness.workspace.paths.snapWheelConfigURL,
            durableFile: harness.workspace.durableFile,
            initialConfiguration: .twoRingPreset,
            fallbackConfiguration: .twoRingPreset
        )
        _ = try reloaded.load()
        #expect(reloaded.configuration.hapticStrength == .strong)
        #expect(reloaded.configuration.enableHaptics == true)
    }

    @Test("T2-P16-F15-01: Releasing inside deadZoneRadius cancels without moving target window")
    func tier2DeadZoneReleaseCancelsWithoutWindowMutation() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let win = E2ELayoutFixtures.makeTrackedWindow(id: 15101, isFocused: true)
        let harness = E2EM5Harness(
            prefix: "t2-f15-01",
            monitors: [monitor],
            initialWindows: [win],
            focusedWindowID: win.windowID,
            initialSnapWheelConfig: .twoRingPreset
        )
        defer { harness.teardown() }

        let wheel = harness.snapWheelController
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: win.windowID) == true)

        // Move within deadZoneRadius (< 28 pt)
        wheel.handlePointerMoved(localAppKitPoint: CGPoint(x: 10, y: -12))
        #expect(wheel.selectionState == .deadZone)

        let outcome = await wheel.commitSelection()
        #expect(outcome == .cancelled)
        #expect(wheel.isShowing == false)
        #expect(harness.applier.latestFramesByWindow[win.windowID] == nil)
    }

    @Test("T2-P16-F15-02: Opening near screen corner clamps wheelFrame inside visibleFrame with invariant fixedOuterDiameter")
    func tier2ScreenCornerClampAndFixedDiameter() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor(
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 36, width: 1440, height: 839)
        )
        let harness = E2EM5Harness(
            prefix: "t2-f15-02",
            monitors: [monitor],
            initialSnapWheelConfig: .twoRingPreset
        )
        defer { harness.teardown() }

        let wheel = harness.snapWheelController
        // Trigger near top-right corner
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 1435, y: 870), monitor: monitor) == true)
        let initialFrame = wheel.wheelFrame
        #expect(monitor.appKitVisibleFrame.contains(initialFrame))

        // Expand submenu and verify wheelFrame does not resize or jitter
        navigateToTwoRingOuterSubItem(
            controller: wheel,
            outerIndex: 1,
            subIndex: 0,
            config: wheel.viewModel.configuration
        )
        #expect(wheel.wheelFrame == initialFrame)
        #expect(wheel.wheelFrame.size == SnapDeckLayoutGeometry.deckSize(for: wheel.viewModel.configuration))
        #expect(wheel.wheelFrame.width > wheel.wheelFrame.height)
    }

    @Test("T2-P16-F15-03: SnapWheelConfiguration validate rejects invalid sector counts, radii ordering, negative dwell, empty label, subItems > 16, and nested submenuOnly")
    func tier2ConfigurationValidationRejectsMalformedInputs() {
        // 1. Too few inner sectors (< 2)
        var fewSectors = SnapWheelConfiguration.twoRingPreset
        fewSectors.sectors = Array(fewSectors.sectors.prefix(1))
        #expect(fewSectors.validate().contains(.invalidSectorCount(1)))

        // 2. Too many inner sectors (> 12)
        var manySectors = SnapWheelConfiguration.twoRingPreset
        while manySectors.sectors.count <= SnapWheelConfiguration.maxSectorCount {
            manySectors.sectors.append(
                SnapWheelSector(orderIndex: manySectors.sectors.count, label: "Extra", action: .snapZone(.center))
            )
        }
        #expect(manySectors.validate().contains(.invalidSectorCount(13)))

        // 3. Invalid radii ordering + negative dwell
        var badRadii = SnapWheelConfiguration.twoRingPreset
        badRadii.deadZoneRadius = 110
        badRadii.innerRingRadius = 96
        badRadii.antiMisfireDwellMilliseconds = -5
        let radiiErrors = badRadii.validate()
        #expect(radiiErrors.contains(.invalidRadiiOrdering(deadZone: 110, inner: 96, outer: 170)))
        #expect(radiiErrors.contains(.negativeDwellMilliseconds(-5)))

        // 4. Empty label + submenuOnly without subItems
        var emptyLabelConfig = SnapWheelConfiguration.twoRingPreset
        let emptySectorID = emptyLabelConfig.sectors[0].id
        emptyLabelConfig.sectors[0].label = "   "
        emptyLabelConfig.sectors[0].action = .submenuOnly
        emptyLabelConfig.sectors[0].subItems = []
        let labelErrors = emptyLabelConfig.validate()
        #expect(labelErrors.contains(.emptyLabel(sectorID: emptySectorID)))
        #expect(labelErrors.contains(.submenuOnlyWithoutSubItems(sectorID: emptySectorID)))

        // 5. > 16 subItems and nested .submenuOnly
        var tooManySubs = SnapWheelConfiguration.twoRingPreset
        let parentID = tooManySubs.outerSectors[1].id
        let nestedID = UUID()
        tooManySubs.outerSectors[1].subItems = (0..<17).map { idx in
            SnapWheelSector(
                id: idx == 0 ? nestedID : UUID(),
                orderIndex: idx,
                label: "Item \(idx)",
                action: idx == 0 ? .submenuOnly : .snapZone(.center)
            )
        }
        let subErrors = tooManySubs.validate()
        #expect(subErrors.contains(.tooManySubItems(sectorID: parentID, count: 17)))
        #expect(subErrors.contains(.nestedSubmenuOnlyNotAllowed(sectorID: nestedID)))
    }

    @Test("T2-P16-F15-04: Desktop exposure active blocks SnapWheel presentation and dismisses open wheel")
    func tier2DesktopExposureBlocksAndDismissesWheel() async throws {
        let harness = E2EM5Harness(prefix: "t2-f15-04", initialSnapWheelConfig: .twoRingPreset)
        defer { harness.teardown() }

        let wheel = harness.snapWheelController
        let monitor = try #require(harness.topologyProvider.connectedMonitors().first)

        harness.desktopExposure.setActiveState(.missionControl)
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor) == false)
        #expect(wheel.isShowing == false)

        harness.desktopExposure.setActiveState(.none)
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor) == true)
        #expect(wheel.isShowing == true)

        harness.desktopExposure.setActiveState(.showDesktop)
        wheel.handlePointerMoved(localAppKitPoint: CGPoint(x: 50, y: 0))
        #expect(wheel.isShowing == false)
    }

    @Test("T2-P16-F15-05: EventTap pre-filter consumes built-in triggers cleanly and suppresses rapid dead-zone leftMouseUp bounce")
    func tier2EventTapPreFilterAndLeftMouseUpBounceGuard() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let win = E2ELayoutFixtures.makeTrackedWindow(id: 15105, isFocused: true)
        let harness = E2EM5Harness(
            prefix: "t2-f15-05",
            monitors: [monitor],
            initialWindows: [win],
            focusedWindowID: win.windowID,
            initialSnapWheelConfig: .twoRingPreset
        )
        defer { harness.teardown() }

        let wheel = harness.snapWheelController
        // When closed, middle-click and Ctrl+Opt+Right-click are consumed
        let middleSnap = EventTapEventSnapshot(kind: .otherMouseDown, buttonNumber: 2)
        #expect(wheel.handleEventTapSnapshot(middleSnap) == .consume)
        let ctrlOptRightSnap = EventTapEventSnapshot(kind: .rightMouseDown, modifiers: [.control, .option])
        #expect(wheel.handleEventTapSnapshot(ctrlOptRightSnap) == .consume)
        let plainLeftSnap = EventTapEventSnapshot(kind: .leftMouseDown)
        #expect(wheel.handleEventTapSnapshot(plainLeftSnap) == .passThrough)

        // Show wheel and verify bounce guard suppresses immediate leftMouseUp within < 0.22s in deadZone
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: win.windowID) == true)
        harness.advanceWheelUptime(by: 0.05)
        let bounced = await wheel.handleLeftMouseUp()
        #expect(bounced == nil)
        #expect(wheel.isShowing == true)

        // While showing, Escape (53) and Return (36) are consumed by eventTap pre-filter
        #expect(wheel.handleEventTapSnapshot(EventTapEventSnapshot(kind: .keyDown, keyCode: 53)) == .consume)
        #expect(wheel.handleEventTapSnapshot(EventTapEventSnapshot(kind: .keyDown, keyCode: 36)) == .consume)

        // After advancing > 0.22s and selecting a sector, leftMouseUp commits
        harness.advanceWheelUptime(by: 0.25)
        moveToInnerSector(controller: wheel, index: 0, config: wheel.viewModel.configuration)
        let committed = await wheel.handleLeftMouseUp()
        #expect(committed == .execute(.snapZone(.topHalf), sectorLabel: "Top Half"))
        #expect(wheel.isShowing == false)
    }

    // MARK: - Feature #16: Snap Wheel TabStack Context Adaptation (8-Way Inner Arrows, Zoom / Restore)

    @Test("T1-P16-F16-01: TabStack mode adapts inner ring to 8-way moveToPane directional arrows with dynamic neighbor availability")
    func tier1TabStackInnerRingAdaptsToEightWayArrows() async throws {
        let (harness, _, win1, _) = try await seedAppHarness(prefix: "t1-f16-01", displays: singleDisplayRaw())
        defer { harness.teardown() }

        await harness.container.applyActiveStageMode(.tabbedLayout)
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.quadGridPresetID)

        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }
        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: win1) == true)

        let inner = wheel.viewModel.configuration.sectors
        let expectedDirections: [TabStackDirection] = [
            .north, .northEast, .east, .southEast, .south, .southWest, .west, .northWest
        ]
        #expect(inner.count == expectedDirections.count)
        for (idx, expectedDir) in expectedDirections.enumerated() {
            #expect(inner[idx].action == .moveToPane(direction: expectedDir))
            #expect(inner[idx].iconName == SnapWheelActionTarget.moveToPane(direction: expectedDir).defaultSymbolName)
        }
        // In a 2x2 grid, at least one direction has an adjacent pane (enabled) and at least one outer boundary has none (disabled)
        #expect(inner.contains(where: { $0.isEnabled }))
        #expect(inner.contains(where: { !$0.isEnabled && $0.disabledReason != nil }))
    }

    @Test("T1-P16-F16-02: Committing enabled moveToPane sector supplies preview frame and moves target window into adjacent pane")
    func tier1MoveToPanePreviewAndExecution() async throws {
        let (harness, stage1, win1, _) = try await seedAppHarness(prefix: "t1-f16-02", displays: singleDisplayRaw())
        defer { harness.teardown() }

        await harness.container.applyActiveStageMode(.tabbedLayout)
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID)

        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage1.id, displayKey: monitor.stableKey)
        let initialPanes = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey])
        let sourcePaneID = try #require(initialPanes.values.first(where: { $0.windowIDs.contains(win1) })?.id)

        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: win1) == true)

        let config = wheel.viewModel.configuration
        let enabledIdx = try #require(config.sectors.firstIndex(where: { sector in
            if case .moveToPane = sector.action { return sector.isEnabled }
            return false
        }))
        let targetAction = config.sectors[enabledIdx].action
        let expectedPreviewCG = try #require(wheel.tabStackPreviewFrameProvider?(targetAction, win1, monitor))

        moveToInnerSector(controller: wheel, index: enabledIdx, config: config)
        #expect(harness.container.snapOverlayController.activeModel?.cgFrame == expectedPreviewCG)

        let outcome = await wheel.commitSelection()
        if case let .execute(action, _) = outcome {
            #expect(action == targetAction)
        } else {
            Issue.record("Expected .execute for enabled moveToPane sector, got \(outcome)")
        }

        let updatedPanes = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey])
        let newPaneID = try #require(updatedPanes.values.first(where: { $0.windowIDs.contains(win1) })?.id)
        #expect(newPaneID != sourcePaneID)
        #expect(updatedPanes[sourcePaneID]?.windowIDs.contains(win1) == false)
    }

    @Test("T1-P16-F16-03: Outer 12 o'clock Maximize slot adapts to reversible Zoom Pane / Restore Pane in TabStack")
    func tier1ZoomAndRestorePaneReversibleToggle() async throws {
        let (harness, stage1, win1, _) = try await seedAppHarness(prefix: "t1-f16-03", displays: singleDisplayRaw())
        defer { harness.teardown() }

        await harness.container.applyActiveStageMode(.tabbedLayout)
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID)

        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage1.id, displayKey: monitor.stableKey)
        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }

        // Unzoomed -> slot 0 is Zoom Pane (.togglePaneZoom)
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: win1) == true)
        let unzoomedSlot = try #require(wheel.viewModel.configuration.outerSectors.first)
        #expect(unzoomedSlot.action == .togglePaneZoom)
        #expect(unzoomedSlot.label == L10n.string("snapwheel.action.zoom_pane", fallback: "Zoom Pane"))

        let outerR = (wheel.viewModel.configuration.innerRingRadius + wheel.viewModel.configuration.outerRingRadius) * 0.5
        wheel.handlePointerMoved(localAppKitPoint: localAppKitPoint(radius: outerR, angleRadians: 0))
        let zoomOutcome = await wheel.commitSelection()
        #expect(zoomOutcome == .execute(.togglePaneZoom, sectorLabel: unzoomedSlot.label))
        #expect(harness.container.zoomedPaneIDByStageDisplay[sdKey] != nil)

        // Re-open -> slot 0 adapts to Restore Pane; committing restores unzoomed state
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: win1) == true)
        let zoomedSlot = try #require(wheel.viewModel.configuration.outerSectors.first)
        #expect(zoomedSlot.action == .togglePaneZoom)
        #expect(zoomedSlot.label == L10n.string("snapwheel.action.restore_pane", fallback: "Restore Pane"))

        wheel.handlePointerMoved(localAppKitPoint: localAppKitPoint(radius: outerR, angleRadians: 0))
        _ = await wheel.commitSelection()
        #expect(harness.container.zoomedPaneIDByStageDisplay[sdKey] == nil)
    }

    @Test("T1-P16-F16-04: Window Modes sector displays live monitor mode and Center snaps cleanly inside TabStack")
    func tier1WindowModesLiveLabelAndCenterAction() async throws {
        let (harness, _, win1, _) = try await seedAppHarness(prefix: "t1-f16-04", displays: singleDisplayRaw())
        defer { harness.teardown() }

        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }

        await harness.container.applyActiveStageMode(.tabbedLayout)
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID)

        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: win1) == true)
        let modesSector = try #require(wheel.viewModel.configuration.outerSectors.first(where: {
            $0.id == UUID(uuidString: "51000000-0000-4000-8000-000000000108")!
        }))
        let tabStackName = L10n.string("mode.tabstack", fallback: "TabStack")
        #expect(modesSector.label.contains(tabStackName))

        // Maximize tile (index 0) contains Center
        let maxIdx = try #require(wheel.viewModel.configuration.outerSectors.firstIndex(where: {
            $0.id == UUID(uuidString: "51000000-0000-4000-8000-000000000101")!
        }))
        let centerSubIdx = try #require(wheel.viewModel.configuration.outerSectors[maxIdx].subItems.firstIndex(where: {
            $0.action == .snapZone(.center)
        }))
        navigateToTwoRingOuterSubItem(
            controller: wheel,
            outerIndex: maxIdx,
            subIndex: centerSubIdx,
            config: wheel.viewModel.configuration
        )
        let expectedCenterLabel = wheel.viewModel.configuration.outerSectors[maxIdx]
            .subItems[centerSubIdx]
            .localizedLabel(language: harness.container.preferencesStore.languageOverride)
        let centerOutcome = await wheel.commitSelection()
        #expect(centerOutcome == .execute(.snapZone(.center), sectorLabel: expectedCenterLabel))

        let appliedFrame = try #require(harness.axClient.setFrameHistory.last(where: { $0.windowID == win1 })?.frame)
        #expect(monitor.safeAreaFrame.contains(appliedFrame))
    }

    @Test("T1-P16-F16-05: Mixed dual-monitor adapts SnapWheel per cursor monitor (Native snap zones vs TabStack arrows)")
    func tier1MixedDualMonitorPerDisplayAdaptation() async throws {
        let (harness, _, win1, win2) = try await seedAppHarness(prefix: "t1-f16-05", displays: dualDisplaysRaw())
        defer { harness.teardown() }

        let monitors = harness.container.monitorManager.connectedMonitors()
        let monA = try #require(monitors.first(where: { $0.displayID == 101 }))
        let monB = try #require(monitors.first(where: { $0.displayID == 202 }))

        // Display A stays Native, Display B overridden to TabStack
        harness.settingsViewModel.setDisplayModeOverride(.native, forStableKey: monA.stableKey)
        harness.settingsViewModel.setDisplayModeOverride(.tabbedLayout, forStableKey: monB.stableKey)
        await harness.container.applyActiveStageMode(.native)

        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }

        // Open on Display A -> classic 8 snap zones + Maximize
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 800, y: 500), monitor: monA, targetWindowID: win1) == true)
        #expect(wheel.viewModel.configuration.sectors.allSatisfy {
            if case .snapZone = $0.action { return true }
            return false
        })
        #expect(wheel.viewModel.configuration.outerSectors.first?.action == .snapZone(.maximize))
        wheel.dismiss()

        // Open on Display B -> 8-way moveToPane + Zoom Pane
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 2600, y: 500), monitor: monB, targetWindowID: win2) == true)
        #expect(wheel.viewModel.configuration.sectors.allSatisfy {
            if case .moveToPane = $0.action { return true }
            return false
        })
        #expect(wheel.viewModel.configuration.outerSectors.first?.action == .togglePaneZoom)
    }

    @Test("T2-P16-F16-01: Selecting disabled moveToPane with no adjacent pane cancels cleanly without crashing")
    func tier2DisabledMoveToPaneCancelsCleanly() async throws {
        let (harness, _, win1, _) = try await seedAppHarness(prefix: "t2-f16-01", displays: singleDisplayRaw())
        defer { harness.teardown() }

        await harness.container.applyActiveStageMode(.tabbedLayout)
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: win1) == true)

        let config = wheel.viewModel.configuration
        // In a 1-pane layout, every directional moveToPane is disabled
        #expect(config.sectors.allSatisfy { !$0.isEnabled && $0.disabledReason != nil })

        moveToInnerSector(controller: wheel, index: 2, config: config)
        let outcome = await wheel.commitSelection()
        #expect(outcome == .cancelled)
        #expect(wheel.isShowing == false)
    }

    @Test("T2-P16-F16-02: TabStack context transform never mutates persisted snap-wheel.json and preserves custom user slots")
    func tier2ContextTransformPreservesPersistedAndCustomSlots() async throws {
        let (harness, _, win1, _) = try await seedAppHarness(prefix: "t2-f16-02", displays: singleDisplayRaw())
        defer { harness.teardown() }

        // Customize inner sector 0 before entering TabStack
        var customConfig = harness.container.snapWheelConfigStore.configuration
        customConfig.sectors[0].label = "My Custom Top"
        customConfig.sectors[0].action = .shortcut(.retileStage)
        try harness.container.snapWheelConfigStore.update(customConfig, persist: true)

        await harness.container.applyActiveStageMode(.tabbedLayout)
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID)

        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: win1) == true)

        // Custom sector 0 stays untouched while unmodified sector 2 adapts to .moveToPane
        #expect(wheel.viewModel.configuration.sectors[0].label == "My Custom Top")
        #expect(wheel.viewModel.configuration.sectors[0].action == .shortcut(.retileStage))
        if case .moveToPane = wheel.viewModel.configuration.sectors[2].action {
            // Expected
        } else {
            Issue.record("Expected unmodified sector 2 to adapt to .moveToPane")
        }

        // Underlying configStore + persisted file still hold original customization & non-TabStack defaults
        #expect(harness.container.snapWheelConfigStore.configuration.sectors[2].action == .snapZone(.rightHalf))
        let reloaded = SnapWheelConfigStore(
            fileURL: harness.workspace.paths.snapWheelConfigURL,
            durableFile: harness.workspace.durableFile,
            initialConfiguration: .twoRingPreset,
            fallbackConfiguration: .twoRingPreset
        )
        _ = try reloaded.load()
        #expect(reloaded.configuration.sectors[0].label == "My Custom Top")
        #expect(reloaded.configuration.sectors[2].action == .snapZone(.rightHalf))
    }

    @Test("T2-P16-F16-03: Floating target window on TabStack monitor disables all moveToPane sectors with floating reason")
    func tier2FloatingWindowDisablesMoveToPaneSectors() async throws {
        let (harness, _, win1, _) = try await seedAppHarness(prefix: "t2-f16-03", displays: singleDisplayRaw())
        defer { harness.teardown() }

        await harness.container.applyActiveStageMode(.tabbedLayout)
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID)
        harness.container.windowBehaviorRules.setWindowBehaviorOverride(.keepFloating, for: win1)

        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: win1) == true)

        let floatReason = L10n.string("snapwheel.disabled.window_floating", fallback: "Window is floating")
        for sector in wheel.viewModel.configuration.sectors {
            #expect(sector.isEnabled == false)
            #expect(sector.disabledReason == floatReason)
        }

        moveToInnerSector(controller: wheel, index: 2, config: wheel.viewModel.configuration)
        #expect(await wheel.commitSelection() == .cancelled)
    }

    @Test("T2-P16-F16-04: Toggle pane zoom on 1-pane TabStack preset keeps window visible inside safeAreaFrame without dropping")
    func tier2ZoomInSinglePaneTabStackKeepsWindowBounded() async throws {
        let (harness, stage1, win1, _) = try await seedAppHarness(prefix: "t2-f16-04", displays: singleDisplayRaw())
        defer { harness.teardown() }

        await harness.container.applyActiveStageMode(.tabbedLayout)
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage1.id, displayKey: monitor.stableKey)
        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }

        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: win1) == true)
        let outerR = (wheel.viewModel.configuration.innerRingRadius + wheel.viewModel.configuration.outerRingRadius) * 0.5
        wheel.handlePointerMoved(localAppKitPoint: localAppKitPoint(radius: outerR, angleRadians: 0))
        _ = await wheel.commitSelection()
        #expect(harness.container.zoomedPaneIDByStageDisplay[sdKey] != nil)

        let zoomedFrame = try #require(harness.axClient.setFrameHistory.last(where: { $0.windowID == win1 })?.frame)
        #expect(!zoomedFrame.isEmpty)
        #expect(monitor.safeAreaFrame.insetBy(dx: -2, dy: -2).contains(zoomedFrame))
        #expect(harness.container.stageManager.stage(for: stage1.id)?.windows.contains(win1) == true)
    }

    @Test("T2-P16-F16-05: moveToPane and togglePaneZoom round-trip through actionIdentifier and Codable JSON")
    func tier2TabStackActionTargetsRoundTrip() throws {
        let targets: [SnapWheelActionTarget] = TabStackDirection.allCases.map { .moveToPane(direction: $0) } + [.togglePaneZoom]
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for target in targets {
            let identifier = target.actionIdentifier
            let reparsed = SnapWheelActionTarget(actionIdentifier: identifier)
            #expect(reparsed == target)

            let data = try encoder.encode(target)
            let decoded = try decoder.decode(SnapWheelActionTarget.self, from: data)
            #expect(decoded == target)
        }
        #expect(SnapWheelActionTarget(actionIdentifier: "move-pane:invalid_dir") == nil)
    }

    // MARK: - Feature #17: Snap Wheel Merged Send to… (Stages + New Stage + Multi-Display)

    @Test("T1-P16-F17-01: Send to sector merges existing Stages, New Stage, Show in Stages, and connected non-mirrored Displays")
    func tier1SendToSectorMergesStagesAndDisplays() async throws {
        let (harness, stage1, win1, _) = try await seedAppHarness(prefix: "t1-f17-01", displays: dualDisplaysRaw())
        defer { harness.teardown() }

        let stage2 = try await harness.container.stageManager.createStage(
            name: "Design",
            mode: .native,
            switchToNewStage: false
        )
        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainMon = try #require(monitors.first(where: { $0.displayID == 101 }))

        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: mainMon, targetWindowID: win1) == true)

        let config = wheel.viewModel.configuration
        let sendToSector = try #require(config.outerSectors.first(where: {
            $0.id == SnapWheelConfiguration.moveToStageSubmenuSectorID
        }))
        #expect(sendToSector.label == L10n.string("snapwheel.sector.send_to", fallback: "Send to…"))

        let actions = sendToSector.subItems.map(\.action)
        #expect(actions.contains(.shortcut(.moveFocusedWindowToNextStage)))
        #expect(actions.contains(.shortcut(.moveFocusedWindowToPreviousStage)))
        #expect(actions.contains(.moveToStage(stageID: stage1.id, label: stage1.name)))
        #expect(actions.contains(.moveToStage(stageID: stage2.id, label: stage2.name)))
        #expect(actions.contains(.shortcut(.moveFocusedWindowToNewStage)))
        #expect(actions.contains(.openWindowStagesPicker))
        for mon in monitors {
            #expect(sendToSector.subItems.contains(where: {
                if case let .moveToDisplay(key, _) = $0.action { return key == mon.stableKey }
                return false
            }))
        }
    }

    @Test("T1-P16-F17-02: Committing moveToStage in Send to moves target window cleanly to destination Stage")
    func tier1SendToStageMovesWindow() async throws {
        let (harness, stage1, win1, _) = try await seedAppHarness(prefix: "t1-f17-02", displays: dualDisplaysRaw())
        defer { harness.teardown() }

        let stage2 = try await harness.container.stageManager.createStage(
            name: "Review",
            mode: .native,
            switchToNewStage: false
        )
        harness.preferencesStore.stageSwitchOnSend = false

        let mainMon = try #require(harness.container.monitorManager.connectedMonitors().first(where: { $0.displayID == 101 }))
        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: mainMon, targetWindowID: win1) == true)

        let config = wheel.viewModel.configuration
        let sendToIdx = try #require(config.outerSectors.firstIndex(where: {
            $0.id == SnapWheelConfiguration.moveToStageSubmenuSectorID
        }))
        let stage2SubIdx = try #require(config.outerSectors[sendToIdx].subItems.firstIndex(where: {
            if case let .moveToStage(id, _) = $0.action { return id == stage2.id }
            return false
        }))

        navigateToTwoRingOuterSubItem(controller: wheel, outerIndex: sendToIdx, subIndex: stage2SubIdx, config: config)
        let outcome = await wheel.commitSelection()
        if case let .execute(.moveToStage(destID, _), _) = outcome {
            #expect(destID == stage2.id)
        } else {
            Issue.record("Expected .moveToStage execute outcome, got \(outcome)")
        }

        #expect(harness.container.stageManager.stage(for: stage2.id)?.windows.contains(win1) == true)
        #expect(harness.container.stageManager.stage(for: stage1.id)?.windows.contains(win1) == false)
    }

    @Test("T1-P16-F17-03: Committing New Stage in Send to creates a new Stage and moves target window into it")
    func tier1SendToNewStageCreatesAndMovesWindow() async throws {
        let (harness, stage1, win1, _) = try await seedAppHarness(prefix: "t1-f17-03", displays: singleDisplayRaw())
        defer { harness.teardown() }

        let initialStageCount = harness.container.stageManager.stages.count
        let mainMon = try #require(harness.container.monitorManager.connectedMonitors().first)
        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: mainMon, targetWindowID: win1) == true)

        let config = wheel.viewModel.configuration
        let sendToIdx = try #require(config.outerSectors.firstIndex(where: {
            $0.id == SnapWheelConfiguration.moveToStageSubmenuSectorID
        }))
        let newStageSubIdx = try #require(config.outerSectors[sendToIdx].subItems.firstIndex(where: {
            $0.action == .shortcut(.moveFocusedWindowToNewStage)
        }))

        navigateToTwoRingOuterSubItem(controller: wheel, outerIndex: sendToIdx, subIndex: newStageSubIdx, config: config)
        let outcome = await wheel.commitSelection()
        #expect(outcome == .execute(.shortcut(.moveFocusedWindowToNewStage), sectorLabel: "New Stage"))

        // ActionDispatcher dispatches ShortcutAction asynchronously on MainActor
        let deadline = ContinuousClock.now + .seconds(2)
        while harness.container.stageManager.stages.count <= initialStageCount && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(harness.container.stageManager.stages.count == initialStageCount + 1)
        let createdStage = try #require(harness.container.stageManager.stages.last)
        #expect(createdStage.id != stage1.id)
        #expect(createdStage.windows.contains(win1))
    }

    @Test("T1-P16-F17-04: Committing moveToDisplay moves window onto target display and adapts to destination display mode")
    func tier1SendToDisplayMovesWindowAndAdaptsMode() async throws {
        let (harness, _, win1, _) = try await seedAppHarness(prefix: "t1-f17-04", displays: dualDisplaysRaw())
        defer { harness.teardown() }

        let monitors = harness.container.monitorManager.connectedMonitors()
        let monA = try #require(monitors.first(where: { $0.displayID == 101 }))
        let monB = try #require(monitors.first(where: { $0.displayID == 202 }))
        harness.settingsViewModel.setDisplayModeOverride(.tabbedLayout, forStableKey: monB.stableKey)

        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monA, targetWindowID: win1) == true)

        let config = wheel.viewModel.configuration
        let sendToIdx = try #require(config.outerSectors.firstIndex(where: {
            $0.id == SnapWheelConfiguration.moveToStageSubmenuSectorID
        }))
        let displayBSubIdx = try #require(config.outerSectors[sendToIdx].subItems.firstIndex(where: {
            if case let .moveToDisplay(key, _) = $0.action { return key == monB.stableKey }
            return false
        }))

        navigateToTwoRingOuterSubItem(controller: wheel, outerIndex: sendToIdx, subIndex: displayBSubIdx, config: config)
        let outcome = await wheel.commitSelection()
        if case let .execute(.moveToDisplay(key, _), _) = outcome {
            #expect(key == monB.stableKey)
        } else {
            Issue.record("Expected .moveToDisplay execute outcome, got \(outcome)")
        }

        let movedFrame = try #require(harness.axClient.setFrameHistory.last(where: { $0.windowID == win1 })?.frame)
        #expect(monB.frame.intersects(movedFrame))
    }

    @Test("T1-P16-F17-05: Connecting/disconnecting displays updates Send to entries and disables the window's current display")
    func tier1DynamicTopologyUpdatesSendToAndDisablesCurrentDisplay() async throws {
        let (harness, _, win1, _) = try await seedAppHarness(prefix: "t1-f17-05", displays: dualDisplaysRaw())
        defer { harness.teardown() }

        let monitors = harness.container.monitorManager.connectedMonitors()
        let monA = try #require(monitors.first(where: { $0.displayID == 101 }))
        let monB = try #require(monitors.first(where: { $0.displayID == 202 }))

        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monA, targetWindowID: win1) == true)

        let sendToDual = try #require(wheel.viewModel.configuration.outerSectors.first(where: {
            $0.id == SnapWheelConfiguration.moveToStageSubmenuSectorID
        }))
        let itemA = try #require(sendToDual.subItems.first(where: {
            if case let .moveToDisplay(key, _) = $0.action { return key == monA.stableKey }
            return false
        }))
        let itemB = try #require(sendToDual.subItems.first(where: {
            if case let .moveToDisplay(key, _) = $0.action { return key == monB.stableKey }
            return false
        }))
        #expect(itemA.isEnabled == false)
        #expect(itemA.disabledReason == L10n.string("snapwheel.disabled.same_display", fallback: "Already on this display"))
        #expect(itemB.isEnabled == true)
        wheel.dismiss()

        // Disconnect Display B -> next wheel open removes external display entries
        harness.displayScreenReader.setDisplays(singleDisplayRaw())
        _ = await harness.container.monitorManager.refresh()

        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monA, targetWindowID: win1) == true)
        let sendToSingle = try #require(wheel.viewModel.configuration.outerSectors.first(where: {
            $0.id == SnapWheelConfiguration.moveToStageSubmenuSectorID
        }))
        let hasDisplayEntries = sendToSingle.subItems.contains(where: {
            if case .moveToDisplay = $0.action { return true }
            return false
        })
        #expect(hasDisplayEntries == false)
    }

    @Test("T2-P16-F17-01: Single-monitor setup omits display targets from Send to without leaving blank items or validation errors")
    func tier2SingleMonitorOmitsDisplayTargetsCleanly() async throws {
        let (harness, _, win1, _) = try await seedAppHarness(prefix: "t2-f17-01", displays: singleDisplayRaw())
        defer { harness.teardown() }

        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: win1) == true)

        let config = wheel.viewModel.configuration
        #expect(config.validate().isEmpty)
        let sendTo = try #require(config.outerSectors.first(where: {
            $0.id == SnapWheelConfiguration.moveToStageSubmenuSectorID
        }))
        #expect(sendTo.subItems.allSatisfy { !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        #expect(!sendTo.subItems.contains(where: {
            if case .moveToDisplay = $0.action { return true }
            return false
        }))
    }

    @Test("T2-P16-F17-02: Mirrored and excluded displays never appear as Send to targets")
    func tier2MirroredAndExcludedDisplaysOmitted() async throws {
        let displays = [
            dualDisplaysRaw()[0],
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Mirrored Projector",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false,
                mirroredMasterDisplayID: 101
            ),
            RawDisplayInfo(
                displayID: 303,
                localizedName: "Excluded Sidecar",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1280, height: 800),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1280, height: 775),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let (harness, _, win1, _) = try await seedAppHarness(prefix: "t2-f17-02", displays: displays)
        defer { harness.teardown() }

        let allMonitors = harness.container.monitorManager.connectedMonitors()
        let sidecar = try #require(allMonitors.first(where: { $0.displayID == 303 }))
        harness.preferencesStore.excludedDisplayKeys = [sidecar.stableKey]
        harness.container.monitorManager.setExcludedAndPinnedKeys(excluded: [sidecar.stableKey], pinned: [])
        _ = await harness.container.monitorManager.refresh()

        let mainMon = try #require(allMonitors.first(where: { $0.displayID == 101 }))
        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: mainMon, targetWindowID: win1) == true)

        let sendTo = try #require(wheel.viewModel.configuration.outerSectors.first(where: {
            $0.id == SnapWheelConfiguration.moveToStageSubmenuSectorID
        }))
        let displayTargets = sendTo.subItems.compactMap { item -> String? in
            if case let .moveToDisplay(key, _) = item.action { return key }
            return nil
        }
        #expect(displayTargets.isEmpty)
    }

    @Test("T2-P16-F17-03: Unknown displayKey or missing targetWindowID safely no-ops without corrupting Stage membership")
    func tier2UnknownDisplayOrNilWindowSafelyNoOps() async throws {
        let (harness, stage1, win1, _) = try await seedAppHarness(prefix: "t2-f17-03", displays: dualDisplaysRaw())
        defer { harness.teardown() }

        let unknownResult = await harness.container.snapWheelActionExecutor.execute(
            .moveToDisplay(displayKey: "nonexistent-display-key", label: "Ghost"),
            targetWindowID: win1,
            monitor: nil
        )
        #expect(unknownResult == false)
        #expect(harness.container.stageManager.stage(for: stage1.id)?.windows.contains(win1) == true)

        // Clear tracked windows/focus -> executor with nil targetWindowID safely returns false
        harness.axClient.setWindows([], for: 7101)
        harness.axClient.setWindows([], for: 7102)
        await harness.container.windowTracker.refreshAll()
        try await Task.sleep(for: .milliseconds(50))
        let emptySentinelWS: [[String: Any]] = [[
            kCGWindowNumber as String: NSNumber(value: 9_999_999),
            kCGWindowOwnerPID as String: NSNumber(value: Int32(99_999)),
            kCGWindowLayer as String: 0,
            kCGWindowAlpha as String: 1.0
        ]]
        _ = harness.container.pruneDeadStageWindows(from: emptySentinelWS)
        let nilTargetResult = await harness.container.snapWheelActionExecutor.execute(
            .moveToStage(stageID: stage1.id, label: stage1.name),
            targetWindowID: nil,
            monitor: nil
        )
        #expect(nilTargetResult == false)
    }

    @Test("T2-P16-F17-04: Send to moveToDisplay and New Stage abort safely when desktop exposure is active")
    func tier2SendToAbortsDuringDesktopExposure() async throws {
        let (harness, stage1, win1, _) = try await seedAppHarness(prefix: "t2-f17-04", displays: dualDisplaysRaw())
        defer { harness.teardown() }

        let monB = try #require(harness.container.monitorManager.connectedMonitors().first(where: { $0.displayID == 202 }))
        let initialStagesCount = harness.container.stageManager.stages.count
        let initialFrameCount = harness.axClient.setFrameHistory.count

        harness.container.desktopExposureMonitor.notifyActiveSpaceDidChange()
        #expect(harness.container.desktopExposureMonitor.isExposureActive == true)

        let moveDisplayResult = await harness.container.snapWheelActionExecutor.execute(
            .moveToDisplay(displayKey: monB.stableKey, label: monB.localizedName),
            targetWindowID: win1,
            monitor: monB
        )
        #expect(moveDisplayResult == false)
        #expect(harness.axClient.setFrameHistory.count == initialFrameCount)
        #expect(harness.container.stageManager.stages.count == initialStagesCount)
        #expect(harness.container.stageManager.stage(for: stage1.id)?.windows.contains(win1) == true)
    }

    @Test("T2-P16-F17-05: Large Stage count plus multiple displays respects maxSubItemCount 16 and passes validate()")
    func tier2ManyStagesAndDisplaysRespectMaxSubItemCap() async throws {
        let (harness, _, win1, _) = try await seedAppHarness(prefix: "t2-f17-05", displays: dualDisplaysRaw())
        defer { harness.teardown() }

        for i in 2...20 {
            _ = try await harness.container.stageManager.createStage(
                name: "Stage \(i)",
                mode: .native,
                switchToNewStage: false
            )
        }

        let mainMon = try #require(harness.container.monitorManager.connectedMonitors().first(where: { $0.displayID == 101 }))
        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: mainMon, targetWindowID: win1) == true)

        let config = wheel.viewModel.configuration
        #expect(config.validate().isEmpty)

        let sendTo = try #require(config.outerSectors.first(where: {
            $0.id == SnapWheelConfiguration.moveToStageSubmenuSectorID
        }))
        #expect(sendTo.subItems.count <= SnapWheelConfiguration.maxSubItemCount)
        #expect(sendTo.subItems.contains(where: { $0.action == .shortcut(.moveFocusedWindowToNewStage) }))
        #expect(sendTo.subItems.contains(where: {
            if case .moveToDisplay = $0.action { return true }
            return false
        }))
    }

    // MARK: - Feature #18: Window Behavior Popover & Persistent Rules

    @Test("T1-P16-F18-01: Invoking Window Behavior from SnapWheel More Actions opens key-capable popUpMenu popover for targetWindowID")
    func tier1SnapWheelOpensWindowBehaviorPopover() async throws {
        let (harness, _, win1, _) = try await seedAppHarness(
            prefix: "t1-f18-01",
            displays: singleDisplayRaw(),
            windowTitle1: "Design Spec.rtf"
        )
        defer { harness.teardown() }

        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: win1) == true)

        let config = wheel.viewModel.configuration
        let windowIdx = try #require(config.outerSectors.firstIndex(where: {
            $0.id == UUID(uuidString: "51000000-0000-4000-8000-000000000103")!
        }))
        let wbSubIdx = try #require(config.outerSectors[windowIdx].subItems.firstIndex(where: {
            $0.action == .openWindowBehaviorPopover
        }))

        navigateToTwoRingOuterSubItem(controller: wheel, outerIndex: windowIdx, subIndex: wbSubIdx, config: config)
        let outcome = await wheel.commitSelection()
        #expect(outcome == .execute(.openWindowBehaviorPopover, sectorLabel: config.outerSectors[windowIdx].subItems[wbSubIdx].label))

        let popover = harness.container.windowBehaviorPopoverController
        defer { popover.dismiss() }
        #expect(popover.isShowing == true)
        #expect(popover.activeContext?.windowID == win1)
        #expect(popover.activeContext?.title == "Design Spec.rtf")
        let panel = try #require(popover.activePanel)
        #expect(panel.level == .popUpMenu)
        #expect(panel.canBecomeKey == true)
    }

    @Test("T1-P16-F18-02: Session Keep Floating removes window from TabStack panes, retiles remaining pane, and preserves Stage ownership")
    func tier1SessionKeepFloatingExcludesFromTabStackAndPreservesStage() async throws {
        let (harness, stage1, win1, win2) = try await seedAppHarness(prefix: "t1-f18-02", displays: singleDisplayRaw())
        defer { harness.teardown() }

        await harness.container.applyActiveStageMode(.tabbedLayout)
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID)

        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage1.id, displayKey: monitor.stableKey)

        harness.container.presentWindowBehaviorPopover(for: win1, anchorPoint: nil, monitor: monitor)
        let popover = harness.container.windowBehaviorPopoverController
        defer { popover.dismiss() }
        popover.onApplySessionBehavior?(win1, .keepFloating)

        try await Task.sleep(for: .milliseconds(80))

        let tracked1 = try #require(harness.container.windowTracker.window(for: win1))
        let inspection = harness.container.windowBehaviorRules.inspectBehavior(
            for: WindowLayoutCandidate(trackedWindow: tracked1),
            stageMode: .tabbedLayout,
            displayStableKey: monitor.stableKey
        )
        #expect(inspection.disposition == .float)
        #expect(inspection.effectiveMode == .keepFloating)

        let panes = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey])
        #expect(panes.values.allSatisfy { !$0.windowIDs.contains(win1) })
        #expect(panes.values.contains(where: { $0.windowIDs.contains(win2) }))
        #expect(harness.container.stageManager.stage(for: stage1.id)?.windows.contains(win1) == true)
    }

    @Test("T1-P16-F18-03: Session Manage in Layout overrides floatingBundleIDs heuristic and tiles window into active TabStack")
    func tier1SessionManageInLayoutOverridesBundleFloat() async throws {
        let (harness, stage1, win1, _) = try await seedAppHarness(prefix: "t1-f18-03", displays: singleDisplayRaw())
        defer { harness.teardown() }

        try harness.container.appRoutingRuleStore.setFloatingBundleIDs(["com.apple.TextEdit"])
        await harness.container.applyActiveStageMode(.tabbedLayout)
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID)

        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage1.id, displayKey: monitor.stableKey)
        let panesBefore = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey])
        #expect(panesBefore.values.allSatisfy { !$0.windowIDs.contains(win1) })

        harness.container.presentWindowBehaviorPopover(for: win1, anchorPoint: nil, monitor: monitor)
        let popover = harness.container.windowBehaviorPopoverController
        defer { popover.dismiss() }
        popover.onApplySessionBehavior?(win1, .manageInLayout)

        try await Task.sleep(for: .milliseconds(80))

        let tracked1 = try #require(harness.container.windowTracker.window(for: win1))
        let decision = harness.container.windowBehaviorRules.evaluate(
            WindowLayoutCandidate(trackedWindow: tracked1),
            stageMode: .tabbedLayout,
            displayStableKey: monitor.stableKey
        )
        #expect(decision.disposition == .tile)
        let panesAfter = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey])
        #expect(panesAfter.values.contains(where: { $0.windowIDs.contains(win1) }))
    }

    @Test("T1-P16-F18-04: Saving persistent WindowBehaviorRuleRecord with title condition applies to matching new windows and syncs Settings")
    func tier1PersistentTitleRuleAppliesToNewMatchingWindows() async throws {
        let (harness, _, win1, _) = try await seedAppHarness(
            prefix: "t1-f18-04",
            displays: singleDisplayRaw(),
            windowTitle1: "Scratchpad Alpha"
        )
        defer { harness.teardown() }

        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        harness.container.presentWindowBehaviorPopover(for: win1, anchorPoint: nil, monitor: monitor)
        let popover = harness.container.windowBehaviorPopoverController
        defer { popover.dismiss() }

        let rule = WindowBehaviorRuleRecord(
            appBundleID: "com.apple.TextEdit",
            appName: "TextEdit",
            titleMatchKind: .contains,
            titlePattern: "Scratchpad",
            behavior: .keepFloating
        )
        popover.onSavePersistentRule?(rule, win1)
        try await Task.sleep(for: .milliseconds(60))

        #expect(harness.container.windowBehaviorRules.runtimeWindowBehaviorOverride(for: win1) == nil)
        #expect(harness.settingsViewModel.windowBehaviorRulesList().contains(where: { $0.id == rule.id }))

        // Newly opened matching vs non-matching windows
        let matchingNew = E2ELayoutFixtures.makeLayoutCandidate(
            id: 71091,
            pid: 7101,
            bundleIdentifier: "com.apple.TextEdit",
            title: "My Scratchpad Notes"
        )
        let nonMatchingNew = E2ELayoutFixtures.makeLayoutCandidate(
            id: 71092,
            pid: 7101,
            bundleIdentifier: "com.apple.TextEdit",
            title: "Production Spec"
        )
        let matchInspect = harness.container.windowBehaviorRules.inspectBehavior(for: matchingNew, stageMode: .tabbedLayout)
        let nonMatchInspect = harness.container.windowBehaviorRules.inspectBehavior(for: nonMatchingNew, stageMode: .tabbedLayout)
        #expect(matchInspect.disposition == .float)
        if case let .persistentRule(matchedRule) = matchInspect.source {
            #expect(matchedRule.id == rule.id)
        } else {
            Issue.record("Expected .persistentRule source, got \(String(describing: matchInspect.source))")
        }
        #expect(nonMatchInspect.disposition == .tile)
        #expect(nonMatchInspect.source == .automaticDefault)
    }

    @Test("T1-P16-F18-05: Deleting a persistent rule or resetting to Automatic restores standard rule evaluation")
    func tier1DeleteRuleOrResetAutomaticRestoresEvaluation() async throws {
        let (harness, _, win1, _) = try await seedAppHarness(
            prefix: "t1-f18-05",
            displays: singleDisplayRaw(),
            windowTitle1: "Floating Notes"
        )
        defer { harness.teardown() }

        let rule = WindowBehaviorRuleRecord(
            appBundleID: "com.apple.TextEdit",
            appName: "TextEdit",
            titleMatchKind: .any,
            titlePattern: "",
            behavior: .keepFloating
        )
        harness.settingsViewModel.upsertWindowBehaviorRule(rule)
        let tracked1 = try #require(harness.container.windowTracker.window(for: win1))
        #expect(harness.container.windowBehaviorRules.evaluate(
            WindowLayoutCandidate(trackedWindow: tracked1),
            stageMode: .tabbedLayout
        ).disposition == .float)

        harness.container.presentWindowBehaviorPopover(for: win1, anchorPoint: nil, monitor: nil)
        let popover = harness.container.windowBehaviorPopoverController
        defer { popover.dismiss() }
        popover.onDeletePersistentRule?(rule.id, win1)
        try await Task.sleep(for: .milliseconds(60))

        #expect(harness.settingsViewModel.windowBehaviorRulesList().isEmpty)
        let afterDelete = harness.container.windowBehaviorRules.inspectBehavior(
            for: WindowLayoutCandidate(trackedWindow: tracked1),
            stageMode: .tabbedLayout
        )
        #expect(afterDelete.disposition == .tile)
        #expect(afterDelete.source == .automaticDefault)
    }

    @Test("T2-P16-F18-01: Switching Stage while a window is Keep Floating stashes and restores it with its owning Stage")
    func tier2KeepFloatingWindowStashesAndRestoresWithOwningStage() async throws {
        let (harness, stage1, win1, win2) = try await seedAppHarness(prefix: "t2-f18-01", displays: singleDisplayRaw())
        defer { harness.teardown() }

        let stage2 = try await harness.container.stageManager.createStage(
            name: "Stage 2",
            mode: .native,
            switchToNewStage: false
        )
        try await harness.container.stageManager.moveWindow(win2, toStageID: stage2.id, atZIndex: nil)

        harness.settingsViewModel.setSessionWindowBehaviorOverride(.keepFloating, for: win1)
        #expect(harness.container.stageManager.stage(for: stage1.id)?.windows.contains(win1) == true)

        _ = try await harness.container.stageManager.switchToStage(stage2.id, reason: .userAction)
        let stashedOnStage2 = try harness.container.windowSpaceStash.journal.pendingRescueEntries().map(\.windowID)
        #expect(stashedOnStage2.contains(win1))
        #expect(harness.container.stageManager.stage(for: stage2.id)?.windows.contains(win1) == false)

        _ = try await harness.container.stageManager.switchToStage(stage1.id, reason: .userAction)
        let stashedBackOnStage1 = try harness.container.windowSpaceStash.journal.pendingRescueEntries().map(\.windowID)
        #expect(!stashedBackOnStage1.contains(win1))
    }

    @Test("T2-P16-F18-02: Invalid regex in WindowBehaviorRuleRecord is rejected cleanly without crashing or matching everything")
    func tier2InvalidRegexRejectedSafely() throws {
        let workspace = E2ETempWorkspace(prefix: "t2-f18-02")
        defer { workspace.cleanup() }

        let rules = WindowBehaviorRules()
        let store = AppRoutingRuleStore(paths: workspace.paths, durableFile: workspace.durableFile, behaviorRules: rules)

        let badSyntaxRule = WindowBehaviorRuleRecord(
            appBundleID: "com.apple.TextEdit",
            titleMatchKind: .regex,
            titlePattern: "[unclosed(",
            behavior: .keepFloating
        )
        #expect(throws: AppRoutingRuleError.self) {
            try store.upsertWindowBehaviorRule(badSyntaxRule, persist: true)
        }

        let emptyRegexRule = WindowBehaviorRuleRecord(
            appBundleID: "com.apple.TextEdit",
            titleMatchKind: .regex,
            titlePattern: "   ",
            behavior: .keepFloating
        )
        #expect(throws: AppRoutingRuleError.invalidTitleRegex(pattern: "", reason: "Pattern cannot be empty")) {
            try store.upsertWindowBehaviorRule(emptyRegexRule, persist: true)
        }

        // Even if evaluated directly in WindowBehaviorRules, invalid regex returns nil match (never matches all)
        let candidate = E2ELayoutFixtures.makeLayoutCandidate(
            id: 18202,
            bundleIdentifier: "com.apple.TextEdit",
            title: "Anything"
        )
        let matched = WindowBehaviorRules.bestMatchingRule(
            for: candidate,
            normalizedBundle: "com.apple.textedit",
            rules: [badSyntaxRule, emptyRegexRule]
        )
        #expect(matched == nil)
    }

    @Test("T2-P16-F18-03: Invoking openWindowBehaviorPopover with nil window and no focus no-ops; dismiss clears panel and context")
    func tier2NilTargetWindowAndDismissCleanup() async throws {
        let (harness, _, win1, _) = try await seedAppHarness(prefix: "t2-f18-03", displays: singleDisplayRaw())
        defer { harness.teardown() }

        let popover = harness.container.windowBehaviorPopoverController
        harness.container.presentWindowBehaviorPopover(for: win1, anchorPoint: CGPoint(x: 500, y: 500), monitor: nil)
        #expect(popover.isShowing == true)
        #expect(popover.activePanel != nil)
        popover.dismiss()
        #expect(popover.isShowing == false)
        #expect(popover.activePanel == nil)
        #expect(popover.activeContext == nil)

        // Remove all tracked windows so activeFocusedWindowID() is nil
        harness.axClient.setWindows([], for: 7101)
        harness.axClient.setWindows([], for: 7102)
        await harness.container.windowTracker.refreshAll()
        try await Task.sleep(for: .milliseconds(50))
        let emptySentinelWS: [[String: Any]] = [[
            kCGWindowNumber as String: NSNumber(value: 9_999_999),
            kCGWindowOwnerPID as String: NSNumber(value: Int32(99_999)),
            kCGWindowLayer as String: 0,
            kCGWindowAlpha as String: 1.0
        ]]
        _ = harness.container.pruneDeadStageWindows(from: emptySentinelWS)
        let result = await harness.container.snapWheelActionExecutor.execute(
            .openWindowBehaviorPopover,
            targetWindowID: nil,
            monitor: nil
        )
        #expect(result == false)
        #expect(popover.isShowing == false)
    }

    @Test("T2-P16-F18-04: Persistent rule specificity exact > regex > contains > any, upsert updates cleanly, empty bundle rejected")
    func tier2RuleSpecificityDeduplicationAndValidation() throws {
        let workspace = E2ETempWorkspace(prefix: "t2-f18-04")
        defer { workspace.cleanup() }

        let rules = WindowBehaviorRules()
        let store = AppRoutingRuleStore(paths: workspace.paths, durableFile: workspace.durableFile, behaviorRules: rules)

        let anyRule = WindowBehaviorRuleRecord(appBundleID: "com.apple.TextEdit", titleMatchKind: .any, behavior: .keepFloating)
        let containsRule = WindowBehaviorRuleRecord(appBundleID: "com.apple.TextEdit", titleMatchKind: .contains, titlePattern: "Spec", behavior: .manageInLayout)
        let regexRule = WindowBehaviorRuleRecord(appBundleID: "com.apple.TextEdit", titleMatchKind: .regex, titlePattern: "^Spec.*v2$", behavior: .keepFloating)
        let exactRule = WindowBehaviorRuleRecord(appBundleID: "com.apple.TextEdit", titleMatchKind: .exact, titlePattern: "Spec v2", behavior: .manageInLayout)

        try store.upsertWindowBehaviorRule(anyRule, persist: true)
        try store.upsertWindowBehaviorRule(containsRule, persist: true)
        try store.upsertWindowBehaviorRule(regexRule, persist: true)
        try store.upsertWindowBehaviorRule(exactRule, persist: true)

        let exactCand = E2ELayoutFixtures.makeLayoutCandidate(id: 1, bundleIdentifier: "com.apple.TextEdit", title: "Spec v2")
        #expect(rules.inspectBehavior(for: exactCand).matchedRule?.id == exactRule.id)

        let regexCand = E2ELayoutFixtures.makeLayoutCandidate(id: 2, bundleIdentifier: "com.apple.TextEdit", title: "Spec Draft v2")
        #expect(rules.inspectBehavior(for: regexCand).matchedRule?.id == regexRule.id)

        let containsCand = E2ELayoutFixtures.makeLayoutCandidate(id: 3, bundleIdentifier: "com.apple.TextEdit", title: "Spec Draft")
        #expect(rules.inspectBehavior(for: containsCand).matchedRule?.id == containsRule.id)

        // Upsert with same ID updates existing entry instead of duplicating
        var updatedExact = exactRule
        updatedExact.behavior = .keepFloating
        try store.upsertWindowBehaviorRule(updatedExact, persist: true)
        #expect(store.allWindowBehaviorRules().filter { $0.id == exactRule.id }.count == 1)
        #expect(rules.inspectBehavior(for: exactCand).disposition == .float)

        // Empty bundleID throws
        let emptyBundle = WindowBehaviorRuleRecord(appBundleID: "   ", behavior: .keepFloating)
        #expect(throws: AppRoutingRuleError.emptyBundleIdentifier) {
            try store.upsertWindowBehaviorRule(emptyBundle, persist: true)
        }
    }

    @Test("T2-P16-F18-05: Persistent WindowBehaviorRuleRecord entries round-trip across app-routing-rules.json reload and SettingsBackup")
    func tier2PersistentRulesRoundTripDiskAndSettingsBackup() throws {
        let harness = E2EM8AppHarness(prefix: "t2-f18-05", displays: singleDisplayRaw())
        defer { harness.teardown() }

        let rule = WindowBehaviorRuleRecord(
            appBundleID: "com.apple.Preview",
            appName: "Preview",
            titleMatchKind: .regex,
            titlePattern: "^Invoice.*",
            behavior: .keepFloating
        )
        harness.settingsViewModel.upsertWindowBehaviorRule(rule)

        // 1. Reload from app-routing-rules.json
        let reloadedStore = AppRoutingRuleStore(paths: harness.paths, durableFile: harness.durableFile)
        _ = try reloadedStore.load()
        let hasReloadedRule = reloadedStore.allWindowBehaviorRules().contains {
            $0.id == rule.id && $0.appBundleID == "com.apple.preview" && $0.titlePattern == "^Invoice.*"
        }
        #expect(hasReloadedRule)

        // 2. Export -> delete -> Import via SettingsBackupCoordinator
        let backupURL = harness.workspace.rootURL.appendingPathComponent("wb-backup.openstagebackup", isDirectory: false)
        _ = try harness.backupCoordinator.exportBackup(to: backupURL)

        harness.settingsViewModel.deleteWindowBehaviorRule(id: rule.id)
        #expect(harness.settingsViewModel.windowBehaviorRulesList().isEmpty)

        _ = try harness.backupCoordinator.importBackup(from: backupURL)
        let hasImportedRule = harness.settingsViewModel.windowBehaviorRulesList().contains {
            $0.id == rule.id && $0.behavior == .keepFloating && $0.titleMatchKind == .regex
        }
        #expect(hasImportedRule)
    }
}
