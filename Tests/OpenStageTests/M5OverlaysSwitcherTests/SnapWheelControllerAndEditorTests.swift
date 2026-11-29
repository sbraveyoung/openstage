@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import CoreGraphics
import Foundation
import os
import Testing

@Suite("M5 SnapWheel Config Store, Controller & Layout Editor")
struct SnapWheelControllerAndEditorTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage_m5_snapwheel_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("SnapWheelActionTarget encodes and decodes all 16 SnapZones, 65 ShortcutActions, Bento presets, and submenuOnly")
    func actionTargetRoundTrip() {
        for zone in SnapZone.allCases {
            let target = SnapWheelActionTarget.snapZone(zone)
            let decoded = SnapWheelActionTarget(actionIdentifier: target.actionIdentifier)
            #expect(decoded == target)
        }

        for action in ShortcutAction.allCases {
            let target = SnapWheelActionTarget.shortcut(action)
            let decoded = SnapWheelActionTarget(actionIdentifier: target.actionIdentifier)
            #expect(decoded == target)
        }

        let bentoTarget = SnapWheelActionTarget.bentoPreset(
            presetID: TabbedLayoutPresetStore.bentoTrioPresetID,
            label: "Bento Trio (1+2)"
        )
        #expect(SnapWheelActionTarget(actionIdentifier: bentoTarget.actionIdentifier) == bentoTarget)
        #expect(SnapWheelActionTarget(actionIdentifier: "submenu") == .submenuOnly)
    }

    @Test("SnapWheelConfigStore persists snap-wheel.json atomically and quarantines corrupt JSON")
    func durableConfigPersistenceAndCorruptQuarantine() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let clock = MutableClock()
        let store = SnapWheelConfigStore(
            paths: paths,
            durableFile: DurableFile(useFullFsync: false),
            now: { clock.now }
        )

        var custom = SnapWheelConfiguration.defaultPreset
        custom.enableHaptics = false
        custom.antiMisfireDwellMilliseconds = 140
        custom.innerRingRadius = 80
        custom.outerRingRadius = 175
        try store.update(custom, persist: true)

        #expect(FileManager.default.fileExists(atPath: paths.snapWheelConfigURL.path))

        let reloaded = SnapWheelConfigStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let outcome = try reloaded.load()
        guard case let .loaded(record) = outcome else {
            Issue.record("Expected loaded SnapWheelConfigRecord, got \(outcome)")
            return
        }
        #expect(record.schemaVersion == SnapWheelConfigRecord.currentSchemaVersion)
        #expect(reloaded.configuration.enableHaptics == false)
        #expect(reloaded.configuration.antiMisfireDwellMilliseconds == 140)
        #expect(reloaded.configuration.sectors.count == custom.sectors.count)

        // Corrupt the JSON and verify quarantine + default fallback
        try Data("{not valid json".utf8).write(to: paths.snapWheelConfigURL, options: .atomic)
        let corruptOutcome = try reloaded.load()
        guard case let .quarantined(quarantineURL, _) = corruptOutcome else {
            Issue.record("Expected corrupt snap-wheel.json to be quarantined")
            return
        }
        #expect(FileManager.default.fileExists(atPath: quarantineURL.path))
        #expect(reloaded.configuration.sectors.count == SnapWheelConfiguration.defaultPreset.sectors.count)
    }

    @Test("SnapWheelController integrates SnapOverlay preview, Red Line 4 exposure gating, edge clamping, and LiveSnapWheelActionExecutor")
    @MainActor
    func controllerExecutionPreviewExposureAndEdgeClamping() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor(
            displayID: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876)
        )
        let topology = FakeDisplayTopologyProvider(monitors: [monitor])
        let exposure = TrackingDesktopExposureProvider(initialState: .missionControl)
        let windowTracker = FakeWindowTracker(
            windows: [M2StageTestFixtures.makeTrackedWindow(id: 50, isFocused: true)],
            focusedWindowID: WindowID(50)
        )
        let ax = FakeWindowFrameApplier()
        let dispatcher = RecordingActionDispatcher()
        let appliedBentoID = OSAllocatedUnfairLock<UUID?>(initialState: nil)
        let executor = LiveSnapWheelActionExecutor(
            snapEngine: SnapEngine(),
            windowAccessibility: ax,
            actionDispatcher: dispatcher,
            onApplyBentoPreset: { presetID, _ in
                appliedBentoID.withLock { $0 = presetID }
                return true
            }
        )
        let overlay = SnapOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        let store = SnapWheelConfigStore(paths: AppSupportPaths(rootURL: dir), durableFile: DurableFile(useFullFsync: false))
        let uptime = OSAllocatedUnfairLock<TimeInterval>(initialState: 1.0)

        let controller = SnapWheelController(
            configStore: store,
            snapOverlayController: overlay,
            topologyProvider: topology,
            desktopExposure: exposure,
            hapticTicker: SnapWheelHapticTicker(performer: FakeHapticFeedbackPerformer(), now: { uptime.withLock { $0 } }),
            actionExecutor: executor,
            windowTracker: windowTracker,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            now: { uptime.withLock { $0 } }
        )
        defer { controller.teardown() }

        // Red Line 4: cannot show while exposure is active
        #expect(controller.show(atAppKitPoint: CGPoint(x: 720, y: 450)) == false)
        #expect(controller.isShowing == false)

        // Clear exposure and show near top-right corner -> frame must clamp inside appKitVisibleFrame
        exposure.setActiveState(.none)
        #expect(controller.show(atAppKitPoint: CGPoint(x: 1435, y: 872)) == true)
        #expect(controller.isShowing == true)
        #expect(monitor.appKitVisibleFrame.contains(controller.wheelFrame))

        // Hover over Right Half (sector 2, 3 o'clock) -> updates SnapOverlayController live preview
        controller.handlePointerMoved(localAppKitPoint: CGPoint(x: 50, y: 0))
        #expect(overlay.isShowing == true)
        #expect(overlay.activeModel?.zone == .rightHalf)

        // Commit Right Half -> applies snapped frame via WindowFrameApplying and dismisses overlay
        let commitOutcome = await controller.commitSelection()
        #expect(commitOutcome == .execute(.snapZone(.rightHalf), sectorLabel: "Right"))
        #expect(controller.isShowing == false)
        #expect(overlay.isShowing == false)
        let expectedRightFrame = SnapEngine().targetFrame(for: .rightHalf, in: monitor)
        #expect(ax.operations.contains(.applyFrame(WindowID(50), expectedRightFrame, true)))

        // Show again and test outer-ring Bento preset commit (sector 3 = Bottom Right -> subItem 1 = Bento Trio)
        uptime.withLock { $0 += 1.0 }
        #expect(controller.show(atAppKitPoint: CGPoint(x: 720, y: 450)) == true)
        let sector3Angle = SnapWheelGeometry.sectorCenterAngle(index: 3, totalSectors: 8)
        let innerPoint = CGPoint(x: 50.0 * sin(sector3Angle), y: 50.0 * cos(sector3Angle))
        controller.handlePointerMoved(localAppKitPoint: innerPoint)
        uptime.withLock { $0 += 0.12 } // dwell > 90ms
        controller.handlePointerMoved(localAppKitPoint: innerPoint)

        let sub1Mid = SnapWheelGeometry.outerSubItemAngleRange(
            parentIndex: 3,
            parentCount: 8,
            subIndex: 1,
            subCount: 3
        ).midAngle
        let outerSubPoint = CGPoint(x: 120.0 * sin(sub1Mid), y: 120.0 * cos(sub1Mid))
        controller.handlePointerMoved(localAppKitPoint: outerSubPoint)
        let bentoOutcome = await controller.commitSelection()
        if case let .execute(target, _) = bentoOutcome {
            if case let .bentoPreset(presetID, _) = target {
                #expect(presetID == TabbedLayoutPresetStore.bentoTrioPresetID)
            } else {
                Issue.record("Expected bentoPreset action, got \(target)")
            }
        } else {
            Issue.record("Expected execute outcome, got \(bentoOutcome)")
        }
        #expect(appliedBentoID.withLock { $0 } == TabbedLayoutPresetStore.bentoTrioPresetID)

        // Test ShortcutAction execution (sector 1 -> subItem 1 = .nextStage)
        uptime.withLock { $0 += 1.0 }
        #expect(controller.show(atAppKitPoint: CGPoint(x: 720, y: 450)) == true)
        let sector1Angle = SnapWheelGeometry.sectorCenterAngle(index: 1, totalSectors: 8)
        let s1Inner = CGPoint(x: 50.0 * sin(sector1Angle), y: 50.0 * cos(sector1Angle))
        controller.handlePointerMoved(localAppKitPoint: s1Inner)
        uptime.withLock { $0 += 0.12 }
        controller.handlePointerMoved(localAppKitPoint: s1Inner)
        let s1Sub1Mid = SnapWheelGeometry.outerSubItemAngleRange(parentIndex: 1, parentCount: 8, subIndex: 1, subCount: 2).midAngle
        controller.handlePointerMoved(localAppKitPoint: CGPoint(x: 120.0 * sin(s1Sub1Mid), y: 120.0 * cos(s1Sub1Mid)))
        _ = await controller.commitSelection()
        #expect(dispatcher.dispatchedActions.contains(.nextStage))

        // Red Line 4 auto-dismiss when desktop exposure activates while open
        #expect(controller.show(atAppKitPoint: CGPoint(x: 720, y: 450)) == true)
        exposure.setActiveState(.showDesktop)
        await Task.yield()
        #expect(controller.isShowing == false)
    }

    @Test("SnapWheelEditorViewModel validates constraints, mutates sectors/sub-items, saves, reverts, and resets")
    @MainActor
    func editorValidationAndPersistenceLifecycle() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SnapWheelConfigStore(paths: AppSupportPaths(rootURL: dir), durableFile: DurableFile(useFullFsync: false))
        let editor = SnapWheelEditorViewModel(configStore: store)

        #expect(editor.isValid)
        #expect(!editor.isDirty)

        // Invalid radii ordering fails validation and throws on save
        editor.setRadii(deadZone: 100, inner: 72, outer: 160)
        #expect(!editor.isValid)
        #expect(throws: SnapWheelStoreError.self) {
            try editor.save()
        }

        // Revert restores valid saved snapshot
        editor.revert()
        #expect(editor.isValid)
        #expect(!editor.isDirty)

        // Empty label and submenuOnly without subItems fail validation
        let added = editor.addSector(label: "   ", action: .submenuOnly, subItems: [])
        #expect(!editor.isValid)
        #expect(editor.validationErrors.contains(.emptyLabel(sectorID: added.id)))
        #expect(editor.validationErrors.contains(.submenuOnlyWithoutSubItems(sectorID: added.id)))

        // Fix label and add subItem -> becomes valid and saves cleanly
        editor.updateSector(id: added.id, label: "Custom Hub")
        _ = editor.addSubItem(toSectorID: added.id, label: "Maximize", action: .snapZone(.maximize))
        #expect(editor.isValid)
        try editor.save()
        #expect(!editor.isDirty)
        #expect(store.configuration.sectors.count == 9)

        // Reset to defaults restores 8 sectors
        try editor.resetToDefaults(persist: true)
        #expect(store.configuration.sectors.count == 8)
    }

    @Test("SnapWheelController deinit cleans up panel and exposure observer without retain cycles")
    @MainActor
    func deinitRetainCycleCleanup() async throws {
        final class WeakRefs {
            weak var controller: SnapWheelController?
            weak var viewModel: SnapWheelViewModel?
            weak var panel: LiquidGlassPanel?
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let exposure = TrackingDesktopExposureProvider()
        let refs = WeakRefs()

        @MainActor
        func createAndDrop() {
            let monitor = M2StageTestFixtures.makeMonitor()
            let topology = FakeDisplayTopologyProvider(monitors: [monitor])
            let store = SnapWheelConfigStore(paths: AppSupportPaths(rootURL: dir), durableFile: DurableFile(useFullFsync: false))
            let controller = SnapWheelController(
                configStore: store,
                topologyProvider: topology,
                desktopExposure: exposure,
                actionExecutor: FakeSnapWheelActionExecutor(),
                forceVisualEffectFallback: true,
                orderPanelsOnScreen: false
            )
            _ = controller.show(atAppKitPoint: CGPoint(x: 500, y: 400))
            refs.controller = controller
            refs.viewModel = controller.viewModel
            refs.panel = controller.activePanel
            #expect(refs.panel != nil)
            #expect(exposure.observerCount == 1)
        }

        createAndDrop()
        for _ in 0..<5 {
            await Task.yield()
        }

        #expect(refs.controller == nil)
        #expect(refs.viewModel == nil)
        #expect(refs.panel == nil)
        #expect(exposure.observerCount == 0)
    }

    @Test("SnapWheelConfigStore.load() quarantines invalid persisted configurations and SnapWheelEditorViewModel rejects non-finite radii")
    @MainActor
    func invalidConfigLoadQuarantinedAndNonFiniteRadiiRejected() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let store = SnapWheelConfigStore(paths: paths, durableFile: DurableFile(useFullFsync: false))

        // Write valid-syntax ISO-8601 JSON with semantic validation violations
        let invalidRecord = SnapWheelConfigRecord(
            schemaVersion: SnapWheelConfigRecord.currentSchemaVersion,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            triggerShortcut: "⌥Space",
            enableHaptics: true,
            innerRingRadius: -10.0,
            outerRingRadius: 5.0,
            antiMisfireDwellMilliseconds: -50,
            sectors: [
                SnapWheelSectorRecord(orderIndex: 0, label: "  ", actionIdentifier: "submenu", subItems: [])
            ]
        )
        try DurableFile(useFullFsync: false).writeAtomically(invalidRecord, to: paths.snapWheelConfigURL)

        let outcome = try store.load()
        guard case let .quarantined(quarantineURL, _) = outcome else {
            Issue.record("Expected invalid snap-wheel.json to be quarantined, got \(outcome)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: quarantineURL.path))
        #expect(store.configuration.validate().isEmpty)
        #expect(store.configuration.sectors.count == SnapWheelConfiguration.defaultPreset.sectors.count)

        let editor = SnapWheelEditorViewModel(configStore: store)
        editor.setRadii(deadZone: 28, inner: 72, outer: .infinity)
        #expect(!editor.isValid)
        #expect(throws: SnapWheelStoreError.self) {
            try editor.save()
        }

        editor.setRadii(deadZone: 28, inner: .nan, outer: 160)
        #expect(!editor.isValid)
    }

    @Test("Off-main-thread DesktopExposureProviding callback safely dismisses SnapWheelController without SIGTRAP")
    @MainActor
    func offMainThreadExposureDismissesWithoutTrap() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sampler = FakeDesktopExposureSampler(initialState: .none)
        let monitor = DesktopExposureMonitor(sampler: sampler)
        let topology = FakeDisplayTopologyProvider(monitors: [M2StageTestFixtures.makeMonitor()])
        let store = SnapWheelConfigStore(paths: AppSupportPaths(rootURL: dir), durableFile: DurableFile(useFullFsync: false))

        let controller = SnapWheelController(
            configStore: store,
            topologyProvider: topology,
            desktopExposure: monitor,
            actionExecutor: FakeSnapWheelActionExecutor(),
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(controller.show(atAppKitPoint: CGPoint(x: 500, y: 400)))
        #expect(controller.isShowing == true)

        sampler.setState(.missionControl)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                _ = monitor.evaluateNow()
                continuation.resume()
            }
        }
        for _ in 0..<6 {
            await Task.yield()
        }
        #expect(controller.isShowing == false)
    }

    @Test("SnapWheelLayoutEditorPresenter present/close and repeated SnapWheelController show/dismiss reuse panels cleanly")
    @MainActor
    func layoutEditorPresenterAndRepeatedPanelReuse() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SnapWheelConfigStore(paths: AppSupportPaths(rootURL: dir), durableFile: DurableFile(useFullFsync: false))
        let editor = SnapWheelEditorViewModel(configStore: store)
        let presenter = SnapWheelLayoutEditorPresenter(forceVisualEffectFallback: true, orderPanelsOnScreen: false)

        let panel1 = presenter.present(viewModel: editor)
        #expect(panel1.isReleasedWhenClosed == false)
        let panel2 = presenter.present(viewModel: editor)
        #expect(panel1 === panel2)
        presenter.close()
        #expect(presenter.activePanel == nil)

        let monitor = M2StageTestFixtures.makeMonitor()
        let controller = SnapWheelController(
            configStore: store,
            topologyProvider: FakeDisplayTopologyProvider(monitors: [monitor]),
            desktopExposure: TrackingDesktopExposureProvider(),
            actionExecutor: FakeSnapWheelActionExecutor(),
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(controller.show(atAppKitPoint: CGPoint(x: 400, y: 400)))
        let initialPanel = controller.activePanel
        #expect(initialPanel?.isReleasedWhenClosed == false)
        let initialContent = initialPanel?.glassView.glassContentContainer
        // Second show() while open reuses existing panel & NSHostingView
        #expect(controller.show(atAppKitPoint: CGPoint(x: 500, y: 450)))
        #expect(controller.activePanel === initialPanel)
        #expect(controller.activePanel?.glassView.glassContentContainer === initialContent)
        controller.dismiss()
        #expect(controller.activePanel == nil)
    }

    @Test("SnapWheelController.show safely rejects NaN/infinity coordinates and non-finite radii without SIGABRT")
    @MainActor
    func nonFiniteAnchorPointAndRadiiDoNotCrash() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor(
            displayID: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876)
        )
        let store = SnapWheelConfigStore(paths: AppSupportPaths(rootURL: dir), durableFile: DurableFile(useFullFsync: false))
        let controller = SnapWheelController(
            configStore: store,
            topologyProvider: FakeDisplayTopologyProvider(monitors: [monitor]),
            desktopExposure: TrackingDesktopExposureProvider(),
            actionExecutor: FakeSnapWheelActionExecutor(),
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            cursorLocationProvider: { CGPoint(x: CGFloat.nan, y: CGFloat.nan) }
        )
        defer { controller.teardown() }

        #expect(controller.show(atAppKitPoint: CGPoint(x: CGFloat.nan, y: CGFloat.nan)) == false)
        #expect(controller.isShowing == false)
        #expect(controller.activePanel == nil)

        #expect(controller.show(atAppKitPoint: CGPoint(x: CGFloat.nan, y: 400)) == false)
        #expect(controller.show(atAppKitPoint: CGPoint(x: CGFloat.infinity, y: 0)) == false)
        #expect(controller.show(atAppKitPoint: CGPoint(x: -CGFloat.infinity, y: CGFloat.infinity)) == false)
        #expect(controller.isShowing == false)

        // When point is nil and cursorLocationProvider yields non-finite coordinates, fall back cleanly to visibleFrame center.
        #expect(controller.show(atAppKitPoint: nil) == true)
        #expect(controller.isShowing == true)
        #expect(controller.wheelFrame.origin.x.isFinite && controller.wheelFrame.origin.y.isFinite)
        #expect(controller.wheelFrame.size.width.isFinite && controller.wheelFrame.size.height.isFinite)
        #expect(monitor.appKitVisibleFrame.contains(controller.wheelFrame))
        controller.dismiss()

        // Non-finite outerRingRadius in configuration is rejected cleanly by store validation without crashing.
        var badConfig = SnapWheelConfiguration.defaultPreset
        badConfig.outerRingRadius = .nan
        #expect(throws: SnapWheelStoreError.self) {
            try store.update(badConfig, persist: false)
        }
        #expect(controller.show(atAppKitPoint: CGPoint(x: 720, y: 450)) == true)
        controller.dismiss()
        #expect(controller.isShowing == false)
    }
}
