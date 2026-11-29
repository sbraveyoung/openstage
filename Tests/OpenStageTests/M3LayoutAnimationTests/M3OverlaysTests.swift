import AppKit
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import SwiftUI
import Testing

@Suite("M3 UI Glass Overlays (Headless AppKit Coordinate Verification)")
@MainActor
struct M3OverlaysTests {
    @Test("SnapOverlayController converts CG/AX snap frames to AppKit coordinates and dismisses cleanly")
    func snapOverlayPreviewAndDismiss() {
        let primaryHeight: CGFloat = 1080
        let monitor = M3TestFixtures.makeMonitor(
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015), // menu bar 25, dock 40
            primaryDisplayHeight: primaryHeight
        )
        let controller = SnapOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )

        controller.showPreview(zone: .topLeftQuarter, on: monitor, primaryDisplayHeight: primaryHeight)
        #expect(controller.isShowing == true)

        let model = controller.activeModel!
        let panel = controller.activePanel!
        #expect(model.zone == .topLeftQuarter)
        #expect(model.cgFrame == CGRect(x: 0, y: 25, width: 960, height: 507.5))

        let expectedAppKit = SafeAreaCalculator.toAppKitCoordinates(model.cgFrame, primaryDisplayHeight: primaryHeight)
        #expect(model.appKitFrame == expectedAppKit)
        #expect(abs(panel.frame.origin.x - expectedAppKit.origin.x) <= 1.0)
        #expect(abs(panel.frame.origin.y - expectedAppKit.origin.y) <= 1.0)
        #expect(panel.ignoresMouseEvents == true)
        #expect(panel.glassView.activeBackend == .visualEffect)

        controller.dismiss()
        #expect(controller.isShowing == false)
        #expect(controller.activePanel == nil)
    }

    @Test("BSPInsertionOverlayController renders target split half in AppKit coordinates")
    func bspInsertionOverlay() {
        let primaryHeight: CGFloat = 1080
        let leafCG = CGRect(x: 100, y: 80, width: 1000, height: 800)
        let controller = BSPInsertionOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )

        controller.showInsertion(
            targetLeafCGFrame: leafCG,
            axis: .horizontal,
            slot: .second,
            ratio: 0.5,
            gap: 10,
            primaryDisplayHeight: primaryHeight
        )

        #expect(controller.isShowing == true)
        let model = controller.activeModel!
        #expect(model.insertionCGFrame == CGRect(x: 605, y: 80, width: 495, height: 800))
        let expectedAppKit = SafeAreaCalculator.toAppKitCoordinates(
            model.insertionCGFrame,
            primaryDisplayHeight: primaryHeight
        )
        #expect(model.appKitFrame == expectedAppKit)
        #expect(controller.activePanel?.ignoresMouseEvents == true)

        controller.dismiss()
        #expect(controller.isShowing == false)
    }

    @Test("BSPResizeOverlayController and BSPResizeGhostOverlayController coordinate drag and ghost rects")
    func bspResizeAndGhostOverlays() {
        let primaryHeight: CGFloat = 1080
        let engine = TileEngine()
        let safeArea = CGRect(x: 0, y: 0, width: 1010, height: 800)
        var tree = TileTreeRoot(stageID: StageID(), displayStableKey: "MAIN")
        engine.insertWindow(WindowID(1), into: &tree)
        engine.insertWindow(WindowID(2), into: &tree, targetWindowID: WindowID(1), placement: .split(axis: .horizontal, slot: .second))

        let handles = engine.resolveSplits(tree: tree, in: safeArea, gap: 10)
        let splitID = handles[0].splitID

        let resizeController = BSPResizeOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        let ghostController = BSPResizeGhostOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )

        var beganCalled = false
        var latestChangedRatio: CGFloat?
        var finalEndedRatio: CGFloat?

        resizeController.onDragBegan = { id, _, _ in
            if id == splitID { beganCalled = true }
        }
        resizeController.onDragChanged = { id, newRatio in
            if id == splitID {
                latestChangedRatio = newRatio
                var previewTree = tree
                engine.resizeSplit(splitID: id, newRatio: newRatio, in: &previewTree)
                let previewFrames = engine.resolveFrames(tree: previewTree, in: safeArea, gap: 10)
                ghostController.showGhostRects(
                    Array(previewFrames.values),
                    primaryDisplayHeight: primaryHeight,
                    labels: ["Pane 1", "Pane 2"]
                )
            }
        }
        resizeController.onDragEnded = { id, finalRatio in
            if id == splitID {
                finalEndedRatio = finalRatio
                ghostController.dismiss()
            }
        }

        resizeController.showHandles(handles, primaryDisplayHeight: primaryHeight)
        #expect(resizeController.isShowing == true)
        #expect(resizeController.activePanels[splitID]?.ignoresMouseEvents == false)

        resizeController.beginDrag(splitID: splitID)
        #expect(beganCalled == true)

        // Drag right by +202pt on a 1010pt container -> ratio ~0.70
        let updatedRatio = resizeController.updateDrag(splitID: splitID, cgDelta: CGSize(width: 202, height: 0))
        #expect(updatedRatio != nil)
        #expect(abs((latestChangedRatio ?? 0) - 0.70) < 0.01)
        #expect(ghostController.isShowing == true)
        #expect(ghostController.activePanels.count == 2)
        #expect(ghostController.activePanels.allSatisfy { $0.ignoresMouseEvents == true })

        _ = resizeController.endDrag(splitID: splitID)
        #expect(abs((finalEndedRatio ?? 0) - 0.70) < 0.01)
        #expect(ghostController.isShowing == false)

        resizeController.dismiss()
        #expect(resizeController.isShowing == false)
    }

    @Test("PresetPaneTabOverlayController renders top-edge AppKit tab strips, launcher, lock indicator, and drop highlights")
    func presetPaneTabOverlay() {
        let primaryHeight: CGFloat = 1080
        let safeArea = CGRect(x: 0, y: 25, width: 1600, height: 975)
        let solver = BentoLayoutSolver(defaultTabBarHeight: 28)
        let preset = TabbedLayoutPresetStore.builtInPresets.first(where: { $0.id == TabbedLayoutPresetStore.dualSplitPresetID })!

        let paneIDs = preset.rootNode.allPaneIDs
        var paneStates = solver.initialPaneStates(for: preset)
        paneStates[paneIDs[0]]?.windowIDs = [WindowID(11), WindowID(12)]
        paneStates[paneIDs[0]]?.activeTabIndex = 0
        paneStates[paneIDs[1]]?.launcherState.suggestedBundleIDs = ["com.apple.Terminal"]

        let solved = solver.solve(preset: preset, in: safeArea, gap: 8, paneStates: paneStates)
        let controller = PresetPaneTabOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )

        var selectedTab: (UUID, Int)?
        var tornOff: (UUID, WindowID)?
        var launched: (UUID, String)?

        controller.onSelectTab = { selectedTab = ($0, $1) }
        controller.onTearOffTab = { tornOff = ($0, $1) }
        controller.onLaunchAppInEmptyPane = { launched = ($0, $1) }

        controller.show(
            layout: solved,
            windowTitles: [WindowID(11): "Xcode", WindowID(12): "Docs"],
            primaryDisplayHeight: primaryHeight
        )

        #expect(controller.isShowing == true)
        #expect(controller.activePanels.count == 2)

        let model0 = controller.activeModels[paneIDs[0]]!
        #expect(model0.isLockedStructure == false)
        #expect(model0.tabs.count == 2)
        #expect(model0.tabs[0].isActive == true)
        #expect(model0.cgTabBarFrame == CGRect(x: 0, y: 25, width: 796, height: 28))
        let expectedAppKitStrip = SafeAreaCalculator.toAppKitCoordinates(
            model0.cgTabBarFrame,
            primaryDisplayHeight: primaryHeight
        )
        #expect(model0.appKitTabBarFrame == expectedAppKitStrip)
        #expect(controller.activePanels[paneIDs[0]]?.ignoresMouseEvents == false)

        let model1 = controller.activeModels[paneIDs[1]]!
        #expect(model1.tabs.isEmpty == true)
        #expect(model1.launcherState.isEmpty == true)
        #expect(model1.launcherState.suggestedBundleIDs == ["com.apple.Terminal"])

        controller.setDropHighlight(.optionSwap, forPane: paneIDs[1])
        #expect(controller.activeModels[paneIDs[1]]?.dropHighlight == .optionSwap)

        controller.triggerSelectTab(paneID: paneIDs[0], index: 1)
        controller.triggerTearOffTab(paneID: paneIDs[0], windowID: WindowID(11))
        controller.triggerLaunchApp(paneID: paneIDs[1], bundleID: "com.apple.Terminal")

        #expect(selectedTab?.0 == paneIDs[0] && selectedTab?.1 == 1)
        #expect(tornOff?.0 == paneIDs[0] && tornOff?.1 == WindowID(11))
        #expect(launched?.0 == paneIDs[1] && launched?.1 == "com.apple.Terminal")

        controller.dismiss()
        #expect(controller.isShowing == false)
    }

    @Test("BSPResizeHandleView DragGesture callback maps +Y downward translation directly to CG +height delta")
    func bspResizeVerticalHandleCallbackMapping() throws {
        let primaryHeight: CGFloat = 1080
        let engine = TileEngine()
        let safeArea = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        var tree = TileTreeRoot(stageID: StageID(), displayStableKey: "MAIN")
        engine.insertWindow(WindowID(1), into: &tree)
        engine.insertWindow(WindowID(2), into: &tree, targetWindowID: WindowID(1), placement: .split(axis: .vertical, slot: .second))

        let handles = engine.resolveSplits(tree: tree, in: safeArea, gap: 0)
        let splitID = try #require(handles.first?.splitID)

        let controller = BSPResizeOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        var changedRatios: [CGFloat] = []
        var endedRatio: CGFloat?
        controller.onDragChanged = { id, ratio in
            if id == splitID { changedRatios.append(ratio) }
        }
        controller.onDragEnded = { id, ratio in
            if id == splitID { endedRatio = ratio }
        }

        controller.showHandles(handles, primaryDisplayHeight: primaryHeight)
        let panel = try #require(controller.activePanels[splitID])

        func findHostingView(in root: NSView?) -> NSHostingView<BSPResizeHandleView>? {
            guard let root else { return nil }
            if let match = root as? NSHostingView<BSPResizeHandleView> {
                return match
            }
            for subview in root.subviews {
                if let match = findHostingView(in: subview) {
                    return match
                }
            }
            return nil
        }

        let hostingView = try #require(findHostingView(in: panel.contentView))
        #expect(hostingView.isFlipped == true)

        // Downward DragGesture translation (+100pt height) must increase `.vertical` split ratio from 0.5 to 0.6.
        hostingView.rootView.onDragChanged(CGSize(width: 0, height: 100))
        #expect(abs((changedRatios.last ?? 0) - 0.6) < 0.001)

        // Re-fetch hosting view after model update and complete drag with +150pt downward translation -> 0.65.
        let updatedHostingView = try #require(findHostingView(in: panel.contentView))
        updatedHostingView.rootView.onDragEnded(CGSize(width: 0, height: 150))
        #expect(abs((endedRatio ?? 0) - 0.65) < 0.001)

        controller.dismiss()
    }

    @Test("PresetPaneTabOverlayController clamps tab strip height to tiny pane heights (< 24pt)")
    func presetPaneTabOverlayClampsTinyPaneHeight() throws {
        let primaryHeight: CGFloat = 1080
        let tinySafeArea = CGRect(x: 0, y: 0, width: 200, height: 15)
        let solver = BentoLayoutSolver(defaultTabBarHeight: 28)
        let paneID = UUID()
        let preset = BentoPreset(
            name: "Single Tiny Pane",
            rootNode: .pane(id: paneID, title: "Tiny", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let paneStates = solver.initialPaneStates(for: preset)
        let solved = solver.solve(preset: preset, in: tinySafeArea, gap: 0, paneStates: paneStates)

        let controller = PresetPaneTabOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        controller.show(layout: solved, primaryDisplayHeight: primaryHeight)

        let model = try #require(controller.activeModels[paneID])
        #expect(model.cgTabBarFrame.height == 15)
        #expect(model.cgTabBarFrame.height <= tinySafeArea.height)

        controller.dismiss()
    }
}
