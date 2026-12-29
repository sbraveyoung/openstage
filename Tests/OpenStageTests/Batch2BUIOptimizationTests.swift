@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Carbon
import Foundation
import os
import Testing

private final class Batch2BCallCountBox: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<TimeInterval>(initialState: 100.0)

    func now() -> TimeInterval {
        lock.withLock { $0 }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { $0 += seconds }
    }
}

@Suite("Batch 2B-1 UI Optimization Regression Suite")
@MainActor
struct Batch2BUIOptimizationTests {
    @Test("SnapOverlay diffing, 40-item submenu layout clamp, SnapWheel selection timestamp dedupe & editor icon auto-update")
    func snapDeckAndSnapOverlayRegressions() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        _ = await harness.container.monitorManager.refresh()
        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)

        // 1. SnapOverlay skips redundant present() when model matches activeModel
        let snapOverlay = SnapOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { snapOverlay.teardown() }
        snapOverlay.showPreview(zone: .leftHalf, on: monitor, primaryDisplayHeight: 1080)
        let panel = snapOverlay.activePanel
        #expect(panel != nil)
        #expect(snapOverlay.activeModel?.zone == .leftHalf)
        snapOverlay.showPreview(zone: .leftHalf, on: monitor, primaryDisplayHeight: 1080)
        #expect(snapOverlay.activePanel === panel)
        snapOverlay.showPreview(zone: .rightHalf, on: monitor, primaryDisplayHeight: 1080)
        #expect(snapOverlay.activeModel?.zone == .rightHalf)

        // 2. 40-item submenu clamps itemW >= 12.0 and itemH >= 14.0
        var config = SnapWheelConfiguration.defaultPreset
        let subItems = (0..<40).map { idx in
            SnapWheelSector(
                orderIndex: idx,
                label: "Sub \(idx)",
                iconName: "rectangle",
                action: .snapZone(.leftHalf)
            )
        }
        config.sectors[0].subItems = subItems
        let layout = SnapDeckLayoutGeometry.layout(for: config, activeSubmenuParent: .inner(0))
        #expect(layout.submenuItemRects.count == 40)
        for idx in 0..<40 {
            let rect = layout.submenuItemRects[idx] ?? .zero
            #expect(rect.origin.x.isFinite)
            #expect(rect.origin.y.isFinite)
            #expect(rect.width >= 12.0)
            #expect(rect.height >= 14.0)
        }

        // 3. SnapWheelSelectionState ignores timestamps when comparing equivalent selections
        let innerA = SnapWheelSelectionState.innerSector(index: 2, enteredAt: 10.0, submenuArmed: true)
        let innerB = SnapWheelSelectionState.innerSector(index: 2, enteredAt: 99.0, submenuArmed: true)
        let innerDifferentArm = SnapWheelSelectionState.innerSector(index: 2, enteredAt: 10.0, submenuArmed: false)
        let innerDifferentIdx = SnapWheelSelectionState.innerSector(index: 3, enteredAt: 10.0, submenuArmed: true)
        #expect(innerA.matchesSelectionIgnoringTimestamp(innerB) == true)
        #expect(innerA.matchesSelectionIgnoringTimestamp(innerDifferentArm) == false)
        #expect(innerA.matchesSelectionIgnoringTimestamp(innerDifferentIdx) == false)

        let subA = SnapWheelSelectionState.outerSubmenu(parentIndex: 1, subIndex: 4, lockedAt: 1.0)
        let subB = SnapWheelSelectionState.outerSubmenu(parentIndex: 1, subIndex: 4, lockedAt: 55.0)
        #expect(subA.matchesSelectionIgnoringTimestamp(subB) == true)

        // 4. SnapWheelEditorViewModel updates default iconName on action change and preserves custom iconName
        let editorVM = SnapWheelEditorViewModel(configStore: harness.container.snapWheelConfigStore)
        let targetSectorID = editorVM.draft.sectors[0].id
        editorVM.updateSector(id: targetSectorID, iconName: .some(nil), action: .snapZone(.leftHalf))
        editorVM.updateSector(id: targetSectorID, action: .snapZone(.bottomHalf))
        #expect(editorVM.draft.sectors[0].iconName == SnapWheelActionTarget.snapZone(.bottomHalf).defaultSymbolName)

        editorVM.updateSector(id: targetSectorID, iconName: .some("star.fill"))
        editorVM.updateSector(id: targetSectorID, action: .snapZone(.maximize))
        #expect(editorVM.draft.sectors[0].iconName == "star.fill")

        // 5. LiveUCKeyTranslator cache invalidation re-resolves cleanly
        LiveUCKeyTranslator.warmKeyboardLayoutCache()
        LiveUCKeyTranslator.invalidateKeyboardLayoutCache()
        let translator = LiveUCKeyTranslator()
        let label = translator.keyLabel(for: UInt16(kVK_ANSI_A), modifiers: [])
        #expect(label == "A")
    }

    @Test("PresetPaneTabOverlay auto-hide gating, vertical tab reorder drag, and OptionModifierMonitor cleanup")
    func presetPaneTabOverlayRegressions() {
        let monitor = OptionModifierMonitor()
        monitor.start()
        monitor.stop()

        let overlay = PresetPaneTabOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { overlay.dismiss() }

        let paneID = UUID()
        let w1 = WindowID(7101)
        let w2 = WindowID(7102)
        let solvedPane = BentoSolvedPane(
            id: paneID,
            frame: CGRect(x: 100, y: 100, width: 600, height: 400),
            tabBarFrame: CGRect(x: 100, y: 100, width: 120, height: 400),
            contentFrame: CGRect(x: 224, y: 100, width: 476, height: 400),
            runtime: BentoPaneRuntimeState(id: paneID, windowIDs: [w1, w2], activeTabIndex: 0),
            activeWindowID: w1,
            inactiveWindowIDs: [w2]
        )
        let layout = BentoSolvedLayout(
            presetID: UUID(),
            isLockedStructure: false,
            panes: [solvedPane],
            splitHandles: [],
            windowMutations: []
        )

        overlay.autoHideTabBar = false
        overlay.show(
            layout: layout,
            windowTitles: [w1: "First", w2: "Second"],
            primaryDisplayHeight: 1080,
            placementByPaneID: [paneID: .left],
            singlePaneIDs: [paneID]
        )

        // Gated when autoHideTabBar is false
        overlay.setAutoHidePinnedOpen(true, forPane: paneID)
        #expect(overlay.pinnedOpenAutoHidePaneIDs.contains(paneID) == true)
        #expect(overlay.activePanels[paneID] != nil)

        // Vertical rail drag inside target pane reorders via translation.height (even if translation.width == 0)
        var reorderedToIndex: Int?
        overlay.onReorderTab = { _, _, toIndex in
            reorderedToIndex = toIndex
        }
        // CG center inside pane is (350, 300) -> AppKit y = 1080 - 300 = 780
        overlay.handleTabDragEnded(
            sourcePaneID: paneID,
            windowID: w1,
            sourceIndex: 0,
            translation: CGSize(width: 0, height: 80),
            globalAppKitPoint: CGPoint(x: 350, y: 780),
            optionPressed: false
        )
        #expect(reorderedToIndex == 1)
    }

    @Test("Switcher ⌘F non-interactive no-'f', '/' search shortcut, mruOrder prune, 10pt jitter guard, and app cache warm")
    func switcherAndAppCacheRegressions() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let w1 = WindowID(8101)
        let w2 = WindowID(8102)
        let w3 = WindowID(8103)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 810, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 811, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 810, title: "Alpha", frame: CGRect(x: 0, y: 0, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 810, title: "Best Two", frame: CGRect(x: 40, y: 40, width: 700, height: 500))
        ], for: 810)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: 811, title: "Gamma", frame: CGRect(x: 80, y: 80, width: 700, height: 500))
        ], for: 811)
        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        let controller = harness.container.switcherController
        let initialPointer = CGPoint(x: 960, y: 500)
        controller.pointerLocationProvider = { initialPointer }
        controller.liveHardwareModifiersProvider = { [.command] }

        // 1. ⌘F from non-interactive empty state activates search without appending "f"
        #expect(controller.show(scope: .allWindows, interactive: false) == true)
        #expect(controller.isInteractiveMode == false)
        #expect(controller.handleKeyEvent(.focusSearch, modifiers: [.command]) == true)
        #expect(controller.isInteractiveMode == true)
        #expect(controller.searchQuery == "")
        controller.dismiss()

        // 2. Typing non-empty query then pressing ⌘F while holding ⌘ still preserves "f"
        #expect(controller.show(scope: .allWindows, interactive: false) == true)
        #expect(controller.handleKeyEvent(.character("b"), modifiers: [.command]) == true)
        #expect(controller.handleKeyEvent(.focusSearch, modifiers: [.command]) == true)
        #expect(controller.searchQuery == "bf")
        controller.dismiss()

        // 3. '/' keyCode 44 maps to .focusSearch without modifiers, not with Shift
        let slashEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "/",
                charactersIgnoringModifiers: "/",
                isARepeat: false,
                keyCode: 44
            )
        )
        let questionEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.shift],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "?",
                charactersIgnoringModifiers: "/",
                isARepeat: false,
                keyCode: 44
            )
        )
        #expect(LiveSwitcherInputMonitor.translateKeyEvent(slashEvent, modifiers: []) == .focusSearch)
        #expect(LiveSwitcherInputMonitor.translateKeyCode(44, modifiers: []) == .focusSearch)
        #expect(LiveSwitcherInputMonitor.translateKeyEvent(questionEvent, modifiers: [.shift]) != .focusSearch)
        #expect(LiveSwitcherInputMonitor.translateKeyCode(44, modifiers: [.shift]) != .focusSearch)

        // 4. Pointer jitter < 10pt does not pin keep-open; >= 10pt does pin
        #expect(controller.show(scope: .allWindows, interactive: false) == true)
        controller.handlePointerMoved(globalAppKitPoint: CGPoint(x: 965, y: 500))
        #expect(controller.isKeepOpenPinned == false)
        controller.handlePointerMoved(globalAppKitPoint: CGPoint(x: 972, y: 500))
        #expect(controller.isKeepOpenPinned == true)
        controller.dismiss()

        // 5. snapshotUpdated / windowClosed prunes closed window IDs from mruOrder
        let initialMRUDeadline = ContinuousClock().now + .seconds(1)
        while ContinuousClock().now < initialMRUDeadline && !controller.mruOrder.contains(w3) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.mruOrder.contains(w3) == true)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 810, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([], for: 811)
        await harness.container.windowTracker.refreshAll()
        let pruneDeadline = ContinuousClock().now + .seconds(1)
        while ContinuousClock().now < pruneDeadline && controller.mruOrder.contains(w3) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.mruOrder.contains(w3) == false)
        #expect(controller.mruOrder.contains(w1) == true)
        #expect(controller.mruOrder.contains(w2) == true)

        // 6. CachedInstalledApplicationProvider stale-while-revalidate after TTL expiry
        let clock = Batch2BCallCountBox()
        let cacheProvider = CachedInstalledApplicationProvider(
            wrapped: LiveInstalledApplicationProvider(),
            ttlSeconds: 5.0,
            now: { clock.now() }
        )
        cacheProvider.warmInBackgroundIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        let first = cacheProvider.installedApplications()
        clock.advance(by: 10.0)
        let staleFast = cacheProvider.installedApplications()
        #expect(staleFast.count == first.count)
    }

    @Test("MenuBarManager defers open-menu rebuild and routes shared-window clicks to clicked Stage; StagesBar hide/drop/create regressions; Tooltip dismiss")
    func menuBarStagesBarAndTooltipRegressions() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let w1 = WindowID(9101)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 910, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 910, title: "Shared Doc", frame: CGRect(x: 50, y: 50, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: 910)
        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        let stageManager = harness.container.stageManager
        let stage1 = try #require(stageManager.stages.first)
        _ = try await stageManager.assignWindow(w1, toStageID: stage1.id)

        let menuBar = harness.container.menuBarManager
        menuBar.refresh()
        let beforeOpenCount = menuBar.menu.items.filter { $0.tag == MenuBarManager.MenuItemTag.stage.rawValue }.count
        #expect(beforeOpenCount == 1)

        // 1. Open menu defers rebuild until menuDidClose
        menuBar.menuWillOpen(menuBar.menu)
        let stage2 = try await stageManager.createStage(name: "Stage 2", switchToNewStage: false)
        _ = try await stageManager.shareWindow(w1, toStageID: stage2.id)
        menuBar.refresh()
        let whileOpenCount = menuBar.menu.items.filter { $0.tag == MenuBarManager.MenuItemTag.stage.rawValue }.count
        #expect(whileOpenCount == 1)

        menuBar.menuDidClose(menuBar.menu)
        let afterCloseCount = menuBar.menu.items.filter { $0.tag == MenuBarManager.MenuItemTag.stage.rawValue }.count
        #expect(afterCloseCount == 2)

        // 2. Focusing shared window with preferredStageID == stage2 switches to stage2
        #expect(stageManager.activeStageID == stage1.id)
        await menuBar.triggerFocusWindow(w1, preferredStageID: stage2.id)
        #expect(stageManager.activeStageID == stage2.id)
        _ = try await stageManager.switchToStage(stage1.id, reason: .userAction)

        // 3. StagesBarController: hide() clears thumbnails, optionShare overrides live modifier, createStage(switchToNewStage: false)
        let stagesBar = harness.container.stagesBarController
        stagesBar.show(pinned: true)
        await stagesBar.refreshThumbnails()
        stagesBar.hide()
        #expect(stagesBar.thumbnails.isEmpty == true)

        stagesBar.currentModifierFlagsProvider = { [] }
        let s3 = await stagesBar.createStage(name: "Stage 3", switchToNewStage: false)
        let createdStage3 = try #require(s3)
        #expect(stageManager.activeStageID == stage1.id)

        let dropOK = await stagesBar.handleDrop(
            StagesBarDragPayload(windowID: w1, sourceStageID: stage1.id),
            ontoStage: createdStage3.id,
            optionShare: true
        )
        #expect(dropOK == true)
        #expect(stageManager.stage(for: stage1.id)?.windows.contains(w1) == true)
        #expect(stageManager.stage(for: createdStage3.id)?.windows.contains(w1) == true)

        // 4. CompactHoverTooltipController dismisses cleanly
        let tooltip = CompactHoverTooltipController(orderPanelsOnScreen: false)
        tooltip.presentNow(
            ownerID: UUID(),
            text: "Ready",
            anchorScreenRect: CGRect(x: 100, y: 100, width: 40, height: 24),
            placement: .top
        )
        #expect(tooltip.isShowing == true)
        tooltip.dismiss()
        #expect(tooltip.isShowing == false)
    }
}
