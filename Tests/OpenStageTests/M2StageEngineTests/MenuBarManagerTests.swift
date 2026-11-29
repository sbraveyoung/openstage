@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Foundation
import Testing

@Suite("M2Core MenuBarManager")
struct MenuBarManagerTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("M2MenuBarTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("MenuBarManager builds snapshot, status item appearance, and dynamic NSMenu hierarchy")
    @MainActor
    func snapshotStatusItemAndMenuHierarchy() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(
            id: 901,
            appName: "Xcode",
            title: "Project.swift",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()
        let stage1 = harness.manager.stages[0].id
        let stage2 = try await harness.manager.createStage(name: "Browser", mode: .bentoBox, switchToNewStage: false).id

        let statusItem = FakeStatusItem()
        let menuBar = MenuBarManager(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            desktopExposure: harness.desktopExposure,
            symbolLoader: CustomSymbolLoader(searchDirectories: []),
            statusItem: statusItem
        )
        defer { menuBar.teardown() }

        #expect(statusItem.buttonTitle.contains("Stage 1"))
        #expect(statusItem.buttonImage != nil)
        #expect(statusItem.buttonImage?.isTemplate == true)
        #expect(statusItem.toolTip?.contains("Native") == true || statusItem.toolTip?.contains("原生") == true)
        #expect(menuBar.snapshot.stages.count == 2)

        let stageMenuItems = menuBar.menu.items.filter { $0.tag == MenuBarManager.MenuItemTag.stage.rawValue }
        #expect(stageMenuItems.count == 2)
        #expect(stageMenuItems[0].state == .on)
        #expect(stageMenuItems[1].state == .off)
        #expect(stageMenuItems[0].submenu?.items.first?.title == "Xcode — Project.swift")

        // Exposure active surfaces paused warning item.
        harness.desktopExposure.setActiveState(.showDesktop)
        menuBar.refresh()
        #expect(menuBar.snapshot.isExposurePaused == true)
        #expect(menuBar.menu.items.contains { $0.tag == MenuBarManager.MenuItemTag.statusWarning.rawValue })
        harness.desktopExposure.setActiveState(.none)

        // Switching stage updates status item & snapshot.
        _ = await menuBar.triggerSwitchStage(stage2)
        #expect(harness.manager.activeStageID == stage2)
        #expect(menuBar.snapshot.activeStageID == stage2)
        #expect(menuBar.snapshot.activeMode == .bentoBox)
        #expect(statusItem.buttonTitle.contains("Browser"))

        // Switching back preserves stage1 focus check.
        _ = await menuBar.triggerSwitchStage(stage1)
        #expect(harness.manager.activeStageID == stage1)
    }

    @Test("MenuBarManager triggers mode changes, stage creation, window focus, and lifecycle hooks")
    @MainActor
    func menuBarActionsAndLifecycleHooks() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 951, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1]
        )
        try await harness.manager.bootstrap()

        var toggledStagesBar = false
        var openedSettings = false
        var didQuit = false

        let statusItem = FakeStatusItem()
        let menuBar = MenuBarManager(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            desktopExposure: harness.desktopExposure,
            statusItem: statusItem,
            onToggleStagesBar: { toggledStagesBar = true },
            onOpenSettings: { openedSettings = true },
            onQuit: { didQuit = true }
        )
        defer { menuBar.teardown() }

        menuBar.triggerSetMode(.tabbedLayout)
        #expect(harness.manager.activeStage?.mode == .tabbedLayout)
        #expect(menuBar.snapshot.activeMode == .tabbedLayout)

        let created = await menuBar.triggerCreateStage(name: "Research")
        #expect(created?.name == "Research")
        #expect(harness.manager.activeStageID == created?.id)

        await menuBar.triggerFocusWindow(w1.windowID)
        #expect(harness.manager.activeStageID == harness.manager.stages[0].id)
        #expect(harness.windowAccessibility.operationLabels.contains("focus:\(w1.windowID.rawValue)"))

        menuBar.triggerToggleStagesBar()
        menuBar.triggerOpenSettings()
        menuBar.triggerQuit()

        #expect(toggledStagesBar)
        #expect(openedSettings)
        #expect(didQuit)
    }

    @Test("MenuBarManager.triggerFocusWindow skips AX raise/focus when switch is deferred during exposure")
    @MainActor
    func triggerFocusWindowSkipsAXWhenSwitchDeferred() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 981, displayStableKey: monitor.stableKey, displayID: monitor.displayID, isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 982, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()

        let stage1 = harness.manager.stages[0].id
        let stage2 = try await harness.manager.createStage(name: "S2", switchToNewStage: false).id
        try await harness.manager.moveWindow(w2.windowID, toStageID: stage2)

        let statusItem = FakeStatusItem()
        let menuBar = MenuBarManager(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            desktopExposure: harness.desktopExposure,
            statusItem: statusItem
        )
        defer { menuBar.teardown() }

        harness.desktopExposure.setActiveState(.missionControl)
        harness.windowAccessibility.clear()

        await menuBar.triggerFocusWindow(w2.windowID)

        #expect(harness.manager.activeStageID == stage1)
        #expect(harness.manager.pendingDeferredStageID == stage2)
        #expect(harness.windowAccessibility.operationLabels.isEmpty)
    }
}
