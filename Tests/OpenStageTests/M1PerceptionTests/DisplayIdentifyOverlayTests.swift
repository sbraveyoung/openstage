import AppKit
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import Testing

@Suite("M1 DisplayIdentifyOverlay")
@MainActor
struct DisplayIdentifyOverlayTests {
    private func makeMonitor(
        displayID: CGDirectDisplayID,
        index: Int,
        name: String,
        nickname: String?,
        appKitVisibleFrame: CGRect,
        isMain: Bool,
        isMirrored: Bool = false
    ) -> MonitorSnapshot {
        MonitorSnapshot(
            displayID: displayID,
            fingerprint: DisplayFingerprint(displayUUID: "UUID-\(displayID)"),
            index: index,
            localizedName: name,
            nickname: nickname,
            frame: appKitVisibleFrame,
            visibleFrame: appKitVisibleFrame,
            safeAreaFrame: appKitVisibleFrame,
            appKitFrame: appKitVisibleFrame,
            appKitVisibleFrame: appKitVisibleFrame,
            appKitSafeAreaFrame: appKitVisibleFrame,
            spacingRule: .zero,
            backingScaleFactor: 2.0,
            isMain: isMain,
            isBuiltIn: false,
            mirroredMasterDisplayID: isMirrored ? 1 : nil
        )
    }

    @Test("DisplayIdentifyOverlayController creates centered LiquidGlassPanels per non-mirrored monitor and auto-dismisses deterministically")
    func showRefreshAndDeterministicAutoDismiss() async {
        let m1 = makeMonitor(
            displayID: 1,
            index: 1,
            name: "Studio Display",
            nickname: "Center",
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 2560, height: 1370),
            isMain: true
        )
        let m2 = makeMonitor(
            displayID: 2,
            index: 2,
            name: "Side Display",
            nickname: nil,
            appKitVisibleFrame: CGRect(x: 2560, y: 0, width: 1920, height: 1055),
            isMain: false
        )
        let m3Mirrored = makeMonitor(
            displayID: 3,
            index: 3,
            name: "Mirrored",
            nickname: nil,
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 2560, height: 1370),
            isMain: false,
            isMirrored: true
        )

        let topology = FakeDisplayTopologyProvider(monitors: [m1, m2, m3Mirrored])
        let sleepController = DeterministicSleepController()
        let controller = DisplayIdentifyOverlayController(
            topologyProvider: topology,
            badgeSize: CGSize(width: 300, height: 136),
            defaultDuration: .seconds(2),
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            sleep: { try await sleepController.sleep($0) }
        )

        controller.show()
        #expect(controller.isShowing)
        #expect(controller.activePanels.count == 2)
        #expect(controller.activeModels[1]?.title == "Center")
        #expect(controller.activeModels[1]?.isMain == true)
        #expect(controller.activeModels[2]?.title == "Side Display")

        let panel1 = controller.activePanels[1]!
        #expect(panel1.ignoresMouseEvents == true)
        #expect(panel1.level == .statusBar)
        #expect(panel1.styleMask.contains(.nonactivatingPanel))
        #expect(panel1.glassView.activeBackend == .visualEffect)
        #expect(panel1.frame == CGRect(x: 1130, y: 657, width: 300, height: 136))

        let computedFrame2 = DisplayIdentifyOverlayController.panelFrame(
            for: m2.appKitVisibleFrame,
            badgeSize: CGSize(width: 300, height: 136)
        )
        #expect(computedFrame2 == CGRect(x: 3370, y: 459.5, width: 300, height: 136))
        let panel2 = controller.activePanels[2]!
        #expect(abs(panel2.frame.origin.x - computedFrame2.origin.x) <= 1.0)
        #expect(abs(panel2.frame.origin.y - computedFrame2.origin.y) <= 1.0)
        #expect(abs(panel2.frame.width - computedFrame2.width) <= 1.0)
        #expect(abs(panel2.frame.height - computedFrame2.height) <= 1.0)

        // Live topology update while visible updates active badges.
        let m1Renamed = makeMonitor(
            displayID: 1,
            index: 1,
            name: "Studio Display",
            nickname: "Primary Hub",
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 2560, height: 1370),
            isMain: true
        )
        topology.setMonitors([m1Renamed, m2])
        await controller.waitForPendingTopologyRefresh()
        #expect(controller.activeModels[1]?.title == "Primary Hub")

        // Auto-dismiss waits for deterministic sleep controller, then clears panels.
        await sleepController.waitUntilSleepCount(1)
        #expect(sleepController.recordedDurations == [.seconds(2)])
        #expect(controller.isShowing)

        sleepController.resumeNext()
        await controller.waitForPendingAutoDismiss()
        #expect(!controller.isShowing)
        #expect(controller.activePanels.isEmpty)
        #expect(controller.activeModels.isEmpty)
    }

    @Test("DisplayIdentifyOverlayController clamps badge frame inside small visible frames and cancels sleep on manual dismiss")
    func frameClampingAndManualDismiss() async {
        let tiny = makeMonitor(
            displayID: 5,
            index: 1,
            name: "Tiny",
            nickname: nil,
            appKitVisibleFrame: CGRect(x: 100, y: 50, width: 200, height: 100),
            isMain: true
        )
        let topology = FakeDisplayTopologyProvider(monitors: [tiny])
        let sleepController = DeterministicSleepController()
        let controller = DisplayIdentifyOverlayController(
            topologyProvider: topology,
            badgeSize: CGSize(width: 400, height: 200),
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            sleep: { try await sleepController.sleep($0) }
        )

        controller.show(duration: .seconds(5))
        await sleepController.waitUntilSleepCount(1)
        let frame = controller.activePanels[5]?.frame
        #expect(frame == CGRect(x: 100, y: 50, width: 200, height: 100))

        controller.dismiss()
        #expect(!controller.isShowing)
        #expect(controller.activePanels.isEmpty)
    }

    @Test("DisplayIdentifyOverlayController deinit closes active panels and cancels auto-dismiss cleanly")
    func deinitClosesPanelsWhileShowing() async {
        let m1 = makeMonitor(
            displayID: 1,
            index: 1,
            name: "Studio Display",
            nickname: nil,
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 2560, height: 1370),
            isMain: true
        )
        let topology = FakeDisplayTopologyProvider(monitors: [m1])
        let sleepController = DeterministicSleepController()
        weak var weakController: DisplayIdentifyOverlayController?
        weak var weakPanel: LiquidGlassPanel?
        var cancelledDismissTask: Task<Void, Never>?

        do {
            let controller = DisplayIdentifyOverlayController(
                topologyProvider: topology,
                forceVisualEffectFallback: true,
                orderPanelsOnScreen: false,
                sleep: { try await sleepController.sleep($0) }
            )
            weakController = controller
            controller.show(duration: .seconds(5))
            await sleepController.waitUntilSleepCount(1)
            cancelledDismissTask = controller.activeDismissTask
            weakPanel = controller.activePanels[1]
            #expect(weakPanel != nil)
        }

        await cancelledDismissTask?.value
        #expect(cancelledDismissTask?.isCancelled == true)
        #expect(weakController == nil)
        #expect(weakPanel?.isVisible != true)
    }

    @Test("DisplayIdentifyOverlayController handles off-main-thread Task.detached topology burst without SIGTRAP")
    func offMainThreadDetachedTopologyBurstUpdatesOverlay() async {
        let m1 = makeMonitor(
            displayID: 1,
            index: 1,
            name: "Studio Display",
            nickname: "Initial",
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 2560, height: 1370),
            isMain: true
        )
        let m2 = makeMonitor(
            displayID: 2,
            index: 2,
            name: "Side Display",
            nickname: "Side",
            appKitVisibleFrame: CGRect(x: 2560, y: 0, width: 1920, height: 1055),
            isMain: false
        )

        let topology = FakeDisplayTopologyProvider(monitors: [m1])
        let sleepController = DeterministicSleepController()
        let controller = DisplayIdentifyOverlayController(
            topologyProvider: topology,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            sleep: { try await sleepController.sleep($0) }
        )

        controller.show()
        await sleepController.waitUntilSleepCount(1)
        #expect(controller.activeModels[1]?.title == "Initial")
        #expect(controller.activePanels.count == 1)

        await Task.detached(priority: .userInitiated) {
            for round in 1...20 {
                let updatedMain = MonitorSnapshot(
                    displayID: 1,
                    fingerprint: DisplayFingerprint(displayUUID: "UUID-1"),
                    index: 1,
                    localizedName: "Studio Display",
                    nickname: "Burst-\(round)",
                    frame: CGRect(x: 0, y: 40, width: 2560, height: 1370),
                    visibleFrame: CGRect(x: 0, y: 40, width: 2560, height: 1370),
                    safeAreaFrame: CGRect(x: 0, y: 40, width: 2560, height: 1370),
                    appKitFrame: CGRect(x: 0, y: 40, width: 2560, height: 1370),
                    appKitVisibleFrame: CGRect(x: 0, y: 40, width: 2560, height: 1370),
                    appKitSafeAreaFrame: CGRect(x: 0, y: 40, width: 2560, height: 1370),
                    spacingRule: .zero,
                    backingScaleFactor: 2.0,
                    isMain: true,
                    isBuiltIn: false,
                    mirroredMasterDisplayID: nil
                )
                topology.setMonitors([updatedMain, m2])
            }
        }.value

        await controller.waitForPendingTopologyRefresh()
        #expect(controller.isShowing)
        #expect(controller.activePanels.count == 2)
        #expect(controller.activeModels[1]?.title == "Burst-20")
        #expect(controller.activeModels[2]?.title == "Side")

        controller.dismiss()
        #expect(!controller.isShowing)
    }

    @Test("DisplayIdentifyOverlayController handles off-main-thread real MonitorManager.refresh() without SIGTRAP")
    func offMainThreadRealMonitorManagerRefreshUpdatesOverlay() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageM1OverlayMgr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let mainRaw = RawDisplayInfo(
            displayID: 1,
            localizedName: "Main Display",
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 2560, height: 1370),
            primaryDisplayHeight: 1440,
            isMain: true
        )
        let extRaw = RawDisplayInfo(
            displayID: 2,
            localizedName: "External Display",
            appKitFrame: CGRect(x: 2560, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 2560, y: 0, width: 1920, height: 1055),
            primaryDisplayHeight: 1440,
            isMain: false
        )
        let fp1 = DisplayFingerprint(displayUUID: "UUID-1", hardwareSerial: "SER-1", vendorID: 0x05AC, modelID: 0x01)
        let fp2 = DisplayFingerprint(displayUUID: "UUID-2", hardwareSerial: "SER-2", vendorID: 0x10AC, modelID: 0x02)

        let screenReader = FakeDisplayScreenReader(displays: [mainRaw])
        let serialReader = FakeDisplayHardwareSerialReader(fingerprints: [1: fp1, 2: fp2])
        let nicknames = MonitorNicknameStore(paths: paths)
        try nicknames.setNickname("Desk Main", for: fp1)
        try nicknames.setNickname("Desk Side", for: fp2)

        let monitorManager = MonitorManager(
            screenReader: screenReader,
            serialReader: serialReader,
            nicknameStore: nicknames,
            spacingConfig: DisplaySpacingConfiguration(paths: paths),
            observeSystemEvents: false
        )
        _ = await monitorManager.refresh()

        let sleepController = DeterministicSleepController()
        let controller = DisplayIdentifyOverlayController(
            topologyProvider: monitorManager,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            sleep: { try await sleepController.sleep($0) }
        )

        controller.show()
        await sleepController.waitUntilSleepCount(1)
        #expect(controller.activePanels.count == 1)
        #expect(controller.activeModels[1]?.title == "Desk Main")

        screenReader.setDisplays([mainRaw, extRaw])
        _ = await Task.detached(priority: .userInitiated) {
            await monitorManager.refresh()
        }.value

        await controller.waitForPendingTopologyRefresh()
        #expect(controller.isShowing)
        #expect(controller.activePanels.count == 2)
        #expect(controller.activeModels[1]?.title == "Desk Main")
        #expect(controller.activeModels[2]?.title == "Desk Side")

        controller.dismiss()
        #expect(!controller.isShowing)
    }
}
