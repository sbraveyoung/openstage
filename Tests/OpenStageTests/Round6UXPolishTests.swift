@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import CoreGraphics
import Foundation
import Testing

@Suite("Round 6 UX Polish Regressions", .serialized)
@MainActor
struct Round6UXPolishTests {
    private static func makeMonitor(
        frame: CGRect = CGRect(x: 0, y: 0, width: 1440, height: 900),
        visibleFrame: CGRect = CGRect(x: 0, y: 25, width: 1440, height: 875)
    ) -> MonitorSnapshot {
        let appKitFrame = CGRect(x: frame.minX, y: 0, width: frame.width, height: frame.height)
        let appKitVisible = CGRect(
            x: visibleFrame.minX,
            y: frame.height - visibleFrame.maxY,
            width: visibleFrame.width,
            height: visibleFrame.height
        )
        return MonitorSnapshot(
            displayID: 1,
            fingerprint: DisplayFingerprint(displayUUID: "UUID-R6", hardwareSerial: "SER-R6", vendorID: 0x10AC, modelID: 0x01),
            index: 1,
            localizedName: "Main Display",
            nickname: nil,
            frame: frame,
            visibleFrame: visibleFrame,
            safeAreaFrame: visibleFrame,
            appKitFrame: appKitFrame,
            appKitVisibleFrame: appKitVisible,
            appKitSafeAreaFrame: appKitVisible,
            spacingRule: .zero,
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: false,
            mirroredMasterDisplayID: nil
        )
    }

    @Test("1. SnapWheel & built-in Bento presets localize cleanly to zh-Hans without English leaks")
    func zhHansLocalizationCompleteness() {
        let disallowedEnglish: [String] = [
            "Dual Split",
            "Main + Sidebar",
            "Bento Trio",
            "Grid Trio",
            "Four Grid",
            "Single Stack",
            "Bento Box",
            "TileGrid",
            "SnapDeck",
            "StageStrip",
            "TabStack",
            "Stage 1",
            "Stage 2",
            "More Actions",
            "Proportions",
            "Layout & Presets",
            "Window Modes"
        ]

        for preset in TabbedLayoutPresetStore.builtInPresets {
            let zhName = L10n.localizedPresetName(id: preset.id, fallbackName: preset.name, language: .simplifiedChinese)
            #expect(!zhName.isEmpty)
            for english in disallowedEnglish {
                #expect(!zhName.contains(english), "Preset \(preset.name) leaked '\(english)' in '\(zhName)'")
            }
        }

        for config in [SnapWheelConfiguration.twoRingPreset, SnapWheelConfiguration.defaultPreset] {
            let allSectors = config.sectors + config.sectors.flatMap(\.subItems)
                + config.outerSectors + config.outerSectors.flatMap(\.subItems)
            #expect(!allSectors.isEmpty)
            for sector in allSectors {
                let localized = sector.localizedLabel(language: .simplifiedChinese)
                #expect(!localized.isEmpty)
                for english in disallowedEnglish {
                    #expect(!localized.contains(english), "SnapWheel sector leaked '\(english)' in '\(localized)'")
                }
            }
        }
    }

    @Test("2. SnapWheelController.captionPanelFrame stays cleanly outside wheelFrame and flips above near bottom")
    func snapWheelCaptionFrameDisjointness() {
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 835)

        let centeredWheel = CGRect(x: 500, y: 240, width: 440, height: 440)
        let belowCaption = SnapWheelController.captionPanelFrame(
            forWheelFrame: centeredWheel,
            monitorVisibleFrame: visible
        )
        #expect(belowCaption.intersects(centeredWheel) == false)
        #expect(belowCaption.maxY <= centeredWheel.minY)
        #expect(visible.contains(belowCaption))

        let bottomEdgeWheel = CGRect(x: 500, y: 44, width: 440, height: 440)
        let flippedCaption = SnapWheelController.captionPanelFrame(
            forWheelFrame: bottomEdgeWheel,
            monitorVisibleFrame: visible
        )
        #expect(flippedCaption.intersects(bottomEdgeWheel) == false)
        #expect(flippedCaption.minY >= bottomEdgeWheel.maxY)
        #expect(visible.contains(flippedCaption))
    }

    @Test("3. WindowThumbnailProvider.resolvedCapturePixelSize preserves irregular aspect ratios")
    func thumbnailCapturePreservesAspectRatio() {
        let maxSize = CGSize(width: 1120, height: 720)

        let tallNarrow = WindowThumbnailProvider.resolvedCapturePixelSize(
            windowFrame: CGRect(x: 0, y: 0, width: 360, height: 900),
            maxPixelSize: maxSize,
            preservesAspectRatio: true
        )
        #expect(tallNarrow.height == 720)
        #expect(abs(tallNarrow.width - 288) <= 1)

        let ultraWide = WindowThumbnailProvider.resolvedCapturePixelSize(
            windowFrame: CGRect(x: 0, y: 0, width: 1600, height: 320),
            maxPixelSize: maxSize,
            preservesAspectRatio: true
        )
        #expect(ultraWide.width == 1120)
        #expect(abs(ultraWide.height - 224) <= 1)

        let disabled = WindowThumbnailProvider.resolvedCapturePixelSize(
            windowFrame: CGRect(x: 0, y: 0, width: 360, height: 900),
            maxPixelSize: maxSize,
            preservesAspectRatio: false
        )
        #expect(disabled == maxSize)
    }

    @Test("4. AppContainer.detachedFloatFrame clears top and left tab bars cleanly")
    func detachedFloatFrameClearsTabBars() {
        let monitor = Self.makeMonitor(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875)
        )

        let topBarConfig = BentoTabBarLayoutConfig(
            placement: .top,
            displayMode: .iconAndTitle,
            tabBarHeight: 30,
            verticalBarWidth: 180,
            iconRailWidth: 40,
            reserveTabBarSpace: true,
            autoHideTabBar: false,
            panePadding: 0,
            tabBarPadding: 4
        )
        let topBarFrame = CGRect(x: 4, y: 29, width: 1432, height: 30)
        let topDetached = AppContainer.detachedFloatFrame(
            for: CGSize(width: 1400, height: 850),
            in: monitor,
            tabBarConfig: topBarConfig,
            paneTabBarFrames: [topBarFrame]
        )
        #expect(topDetached.minY >= topBarFrame.maxY + 12)
        #expect(!topDetached.intersects(topBarFrame))

        let leftBarConfig = BentoTabBarLayoutConfig(
            placement: .left,
            displayMode: .iconAndTitle,
            tabBarHeight: 30,
            verticalBarWidth: 180,
            iconRailWidth: 40,
            reserveTabBarSpace: true,
            autoHideTabBar: false,
            panePadding: 0,
            tabBarPadding: 4
        )
        let leftBarFrame = CGRect(x: 4, y: 29, width: 180, height: 867)
        let leftDetached = AppContainer.detachedFloatFrame(
            for: CGSize(width: 1400, height: 800),
            in: monitor,
            tabBarConfig: leftBarConfig,
            paneTabBarFrames: [leftBarFrame]
        )
        #expect(leftDetached.minX >= leftBarFrame.maxX + 12)
        #expect(!leftDetached.intersects(leftBarFrame))
    }

    @Test("5. Empty placeholder frosted glass panels stay behind normal and floating windows")
    func emptyPlaceholderPanelBehindNormalWindows() {
        let controller = PresetPaneTabOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.dismiss() }

        let emptyPaneID = UUID()
        let emptyPane = BentoSolvedPane(
            id: emptyPaneID,
            frame: CGRect(x: 100, y: 100, width: 600, height: 500),
            tabBarFrame: CGRect(x: 100, y: 100, width: 600, height: 30),
            contentFrame: CGRect(x: 100, y: 130, width: 600, height: 470),
            runtime: BentoPaneRuntimeState(
                id: emptyPaneID,
                title: "Empty",
                windowIDs: [],
                activeTabIndex: 0
            ),
            activeWindowID: nil,
            inactiveWindowIDs: []
        )
        let layout = BentoSolvedLayout(
            presetID: TabbedLayoutPresetStore.dualSplitPresetID,
            isLockedStructure: false,
            panes: [emptyPane],
            splitHandles: [],
            windowMutations: []
        )
        controller.show(layout: layout, primaryDisplayHeight: 900)

        let placeholder = controller.emptyPlaceholderPanels[emptyPaneID]
        #expect(placeholder != nil)
        if let placeholder {
            #expect(placeholder.isFloatingPanel == false)
            #expect(placeholder.level.rawValue < NSWindow.Level.normal.rawValue)
        }
    }

    @Test("6. Single-pane vertical tabs setting persists and resolves .left only for 1-pane presets")
    func singlePaneVerticalTabsPersistenceAndLayout() throws {
        // Legacy JSON without bentoSinglePaneVerticalTabs decodes cleanly to false.
        let legacyJSON = Data(#"{"bentoTabBarPlacementRaw":"top"}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(TilingConfigRecord.self, from: legacyJSON)
        #expect(decodedLegacy.bentoSinglePaneVerticalTabs == false)

        let roundTripped = try JSONDecoder().decode(
            TilingConfigRecord.self,
            from: JSONEncoder().encode(TilingConfigRecord(bentoSinglePaneVerticalTabs: true))
        )
        #expect(roundTripped.bentoSinglePaneVerticalTabs == true)

        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        harness.container.preferencesStore.bentoTabBarPlacement = .top
        harness.container.preferencesStore.bentoSinglePaneVerticalTabs = true

        let singlePreset = BentoPreset(
            name: "Single Stack",
            isBuiltIn: true,
            isLockedStructure: false,
            rootNode: .pane(id: UUID(), title: "Main", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let twoPanePreset = BentoPreset(
            name: "Dual Split",
            isBuiltIn: true,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: UUID(), title: "Left", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: UUID(), title: "Right", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )

        let singleConfig = harness.container.currentTabBarLayoutConfig(for: singlePreset)
        let dualConfig = harness.container.currentTabBarLayoutConfig(for: twoPanePreset)
        #expect(singleConfig.placement == .left)
        #expect(dualConfig.placement == .top)

        harness.container.preferencesStore.resetBentoAppearanceToDefaults()
        #expect(harness.container.preferencesStore.bentoSinglePaneVerticalTabs == false)
    }

    @Test("7. PresetPaneTabOverlay propagates window PIDs and computes consistent horizontal tabChipCGFrames")
    func tabPIDPropagationAndChipFrames() {
        let controller = PresetPaneTabOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.dismiss() }

        let paneID = UUID()
        let w1 = WindowID(1001)
        let w2 = WindowID(1002)
        let pane = BentoSolvedPane(
            id: paneID,
            frame: CGRect(x: 0, y: 25, width: 900, height: 600),
            tabBarFrame: CGRect(x: 4, y: 29, width: 892, height: 30),
            contentFrame: CGRect(x: 4, y: 63, width: 892, height: 558),
            runtime: BentoPaneRuntimeState(
                id: paneID,
                title: "Main",
                windowIDs: [w1, w2],
                activeTabIndex: 0
            ),
            activeWindowID: w1,
            inactiveWindowIDs: [w2]
        )
        let layout = BentoSolvedLayout(
            presetID: TabbedLayoutPresetStore.singleFullTabbedPresetID,
            isLockedStructure: false,
            panes: [pane],
            splitHandles: [],
            windowMutations: []
        )
        controller.show(
            layout: layout,
            windowTitles: [w1: "Terminal", w2: "Notes"],
            windowBundleIDs: [w1: "com.apple.Terminal", w2: "com.apple.Notes"],
            windowPIDs: [w1: 4242, w2: 4343],
            primaryDisplayHeight: 900
        )

        let model = controller.activeModels[paneID]
        #expect(model?.tabs.map(\.pid) == [4242, 4343])
        if let model {
            let chipFrames = PresetPaneTabOverlayController.tabChipCGFrames(for: model)
            #expect(chipFrames.count == 2)
            #expect(chipFrames[0].frame.maxX <= chipFrames[1].frame.minX)
            #expect(model.cgTabBarFrame.contains(chipFrames[0].frame))
            #expect(model.cgTabBarFrame.contains(chipFrames[1].frame))
        }
    }
}
