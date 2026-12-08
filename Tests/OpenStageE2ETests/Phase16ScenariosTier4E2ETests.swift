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
import os
import Testing

@Suite("Phase 16: Real-World Application Scenarios Tier 4 E2E Tests (#1-#32)", .serialized)
@MainActor
struct Phase16ScenariosTier4E2ETests {

    // MARK: - Helpers

    private func twoDisplayInfos() -> [RawDisplayInfo] {
        [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Studio Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
                primaryDisplayHeight: 900,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "External ProDisplay",
                appKitFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
    }

    private func waitUntil(
        timeoutSeconds: Double = 2.0,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(Int(timeoutSeconds * 1000))
        while ContinuousClock.now < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return condition()
    }

    private func nodeExecutablePath() -> String? {
        for candidate in ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    // MARK: - SC-01: Greenfield Developer TabStack Workbench

    @Test("T4-P16-SC-01: Greenfield Developer TabStack Workbench (F1-F7)")
    func scenario01GreenfieldDeveloperTabStackWorkbench() async throws {
        let paneTL = UUID()
        let paneTR = UUID()
        let paneBL = UUID()
        let paneBR = UUID()
        let rootSplitID = UUID()
        let quadPreset = BentoPreset(
            id: UUID(),
            name: "Dev 2x2",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                id: rootSplitID,
                axis: .horizontal,
                ratio: 0.5,
                first: .split(
                    id: UUID(),
                    axis: .vertical,
                    ratio: 0.5,
                    first: .pane(id: paneTL, title: "Browser", pinnedBundleIDs: [], activeTabIndex: 0),
                    second: .pane(id: paneBL, title: "Docs", pinnedBundleIDs: [], activeTabIndex: 0)
                ),
                second: .split(
                    id: UUID(),
                    axis: .vertical,
                    ratio: 0.5,
                    first: .pane(id: paneTR, title: "Shell", pinnedBundleIDs: [], activeTabIndex: 0),
                    second: .pane(id: paneBR, title: "Assistant", pinnedBundleIDs: [], activeTabIndex: 0)
                )
            )
        )

        let harness = E2EM8AppHarness(prefix: "t4-sc01")
        defer { harness.teardown() }
        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        harness.preferencesStore.bentoSplitDropZoneFraction = 0.25
        harness.preferencesStore.ghostFramePreviewEnabled = true

        let stage = try #require(harness.container.stageManager.activeStage)
        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage.id, displayKey: monitor.stableKey)

        try harness.container.tabbedPresetStore.upsertPreset(quadPreset, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(quadPreset.id, to: stage.id, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let overlay = harness.container.presetPaneTabOverlayController
        #expect(overlay.emptyPlaceholderModels.count == 4)
        for lang in [AppLanguage.english, .simplifiedChinese] {
            #expect(!harness.localizedString("overlay.empty_pane.drag_window_here", language: lang).isEmpty)
            #expect(!harness.localizedString("overlay.empty_pane.launch_app_here", language: lang).isEmpty)
        }

        // Launch Safari into paneTL and Terminal into paneTR from empty placeholders
        overlay.triggerLaunchApp(paneID: paneTL, bundleID: "com.apple.Safari")
        let safariPID: pid_t = 9101
        let wSafari = WindowID(91011)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: safariPID, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wSafari, pid: safariPID, title: "Docs", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 40, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: safariPID)
        _ = await harness.container.windowTracker.refreshAll()
        try await Task.sleep(for: .milliseconds(50))
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneTL]?.windowIDs == [wSafari])

        overlay.triggerLaunchApp(paneID: paneTR, bundleID: "com.apple.Terminal")
        let termPID: pid_t = 9102
        let wTerm = WindowID(91021)
        let claudePID: pid_t = 9103
        let wClaude = WindowID(91031)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: safariPID, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: termPID, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: claudePID, bundleIdentifier: "com.anthropic.claudefordesktop", localizedName: "Claude", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wTerm, pid: termPID, title: "zsh", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 600, y: 40, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: termPID)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wClaude, pid: claudePID, title: "Claude", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 700, y: 400, width: 600, height: 420))
        ], for: claudePID)
        _ = await harness.container.windowTracker.refreshAll()
        try await Task.sleep(for: .milliseconds(50))
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneTR]?.windowIDs == [wTerm])

        // Edge split preview at 25% + Ghost Frame divider preview + Reflow as Grid (⌘⌥G)
        let solvedBefore = BentoLayoutSolver().solve(preset: quadPreset, in: monitor.visibleFrame, paneStates: [:])
        let targetPane = try #require(solvedBefore.pane(id: paneTR))
        let splitRes = TabStackDropZoneResolver.resolve(
            point: CGPoint(x: targetPane.contentFrame.minX + 6, y: targetPane.contentFrame.midY),
            in: targetPane,
            isLockedStructure: false,
            sourcePaneID: paneTL,
            sourcePaneWindowCount: 1,
            keepEmptyPaneOnLastClose: false,
            splitDropZoneFraction: 0.25,
            swapDropZoneEnabled: true,
            optionPressed: false
        )
        #expect(splitRes.highlight == .split)
        #expect(splitRes.splitZonePercent == 25)

        if let safariIdx = harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneTL]?.windowIDs.firstIndex(of: wSafari) {
            await harness.container.handlePresetSelectTab(paneID: paneTL, index: safariIdx)
        }
        harness.container.previewSplitResizeGhost(splitID: rootSplitID, ratio: 0.65)
        let ghosts = harness.container.bspResizeGhostOverlayController.activeModels
        #expect(!ghosts.isEmpty)
        #expect(ghosts.contains { (model: BSPResizeGhostRectModel) in model.appName == "Safari" && model.cgFrame.width > 0 && model.cgFrame.height > 0 })
        await harness.container.commitSplitResize(splitID: rootSplitID, ratio: 0.65)
        await harness.container.dispatchShortcutAction(.reflowAsGrid)

        // Stack [wSafari, wTerm, wClaude] in paneTL -> visit Safari -> Terminal -> Claude -> prune Claude ghost -> MRU falls back to Terminal
        await harness.container.handlePresetMergeDrop(windowID: wTerm, sourcePaneID: paneTR, targetPaneID: paneTL)
        await harness.container.handlePresetMergeDrop(windowID: wClaude, sourcePaneID: nil, targetPaneID: paneTL)
        let paneTLWindows = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneTL]?.windowIDs)
        let safariIdx = try #require(paneTLWindows.firstIndex(of: wSafari))
        let termIdx = try #require(paneTLWindows.firstIndex(of: wTerm))
        let claudeIdx = try #require(paneTLWindows.firstIndex(of: wClaude))
        await harness.container.handlePresetSelectTab(paneID: paneTL, index: safariIdx)
        await harness.container.handlePresetSelectTab(paneID: paneTL, index: termIdx)
        await harness.container.handlePresetSelectTab(paneID: paneTL, index: claudeIdx)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneTL]?.activeWindowID == wClaude)

        harness.axClient.setWindows([], for: claudePID)
        _ = await harness.container.windowTracker.refreshAll()
        let liveWS: [[String: Any]] = [
            [kCGWindowNumber as String: NSNumber(value: wSafari.rawValue), kCGWindowOwnerPID as String: NSNumber(value: Int32(safariPID)), kCGWindowLayer as String: 0, kCGWindowAlpha as String: 1.0],
            [kCGWindowNumber as String: NSNumber(value: wTerm.rawValue), kCGWindowOwnerPID as String: NSNumber(value: Int32(termPID)), kCGWindowLayer as String: 0, kCGWindowAlpha as String: 1.0]
        ]
        _ = harness.container.pruneDeadStageWindows(from: liveWS)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let postPrune = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneTL])
        #expect(postPrune.activeWindowID == wTerm)
        #expect(Set(postPrune.windowIDs) == Set([wSafari, wTerm]))

        // Safe Quit App restores hidden alpha & Option-Relaunch callback forwards relaunch=true
        await harness.container.handlePresetQuitApp(windowID: wSafari, relaunch: false)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[wSafari] == 1.0)
        var capturedQuit: (WindowID, Bool)?
        let originalQuit = overlay.onQuitApp
        overlay.onQuitApp = { wid, relaunch in capturedQuit = (wid, relaunch) }
        overlay.triggerQuitApp(wTerm, relaunch: true)
        #expect(capturedQuit?.0 == wTerm && capturedQuit?.1 == true)
        overlay.onQuitApp = originalQuit
    }

    // MARK: - SC-02: Ultra-Compact Vertical Coding Setup

    @Test("T4-P16-SC-02: Ultra-Compact Vertical Coding Setup (F8, F9, F10, F13)")
    func scenario02UltraCompactVerticalCodingSetup() async throws {
        let workspace = E2ETempWorkspace(prefix: "t4-sc02")
        defer { workspace.cleanup() }

        let harness = E2EM8AppHarness(prefix: "t4-sc02-a", existingWorkspace: workspace)
        defer { harness.teardown(cleanupWorkspace: true) }

        let pid: pid_t = 9201
        let wInactive = WindowID(92011)
        let wActive = WindowID(92012)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.apple.dt.Xcode", localizedName: "Xcode", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wInactive, pid: pid, title: "Package.swift", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 40, width: 900, height: 640)),
            AXWindowSnapshot(windowID: wActive, pid: pid, title: "AppContainer.swift", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 60, width: 900, height: 640), isMain: true, isFocused: true)
        ], for: pid)

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        _ = await harness.container.windowTracker.refreshAll()

        let stage = try #require(harness.container.stageManager.activeStage)
        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage.id, displayKey: monitor.stableKey)

        let singleID = try #require(TabbedLayoutPresetStore.singleFullTabbedPresetID as UUID?)
        try harness.container.tabbedPresetStore.assignPreset(singleID, to: stage.id, persist: true)
        let singlePreset = try #require(harness.container.tabbedPresetStore.preset(id: singleID))
        let paneID = try #require(singlePreset.rootNode.allPaneIDs.first)

        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        await harness.container.handlePresetSelectTab(paneID: paneID, index: 1)

        // Left Icons Only (40pt) + Auto-hide + Compact -> Custom (height=36pt, accent tint, primary contrast)
        harness.preferencesStore.bentoTabBarPlacement = .left
        harness.preferencesStore.bentoTabBarDisplayMode = .iconsOnly
        harness.preferencesStore.bentoIconRailWidth = 40
        harness.preferencesStore.bentoAutoHideTabBar = true
        harness.preferencesStore.applyBentoAppearanceStyle(.compact)
        harness.preferencesStore.bentoAppearanceStyle = .custom
        harness.preferencesStore.bentoTabBarHeight = 36
        harness.preferencesStore.bentoTabTintMode = .accent
        harness.preferencesStore.bentoActiveTabTextColor = .primary
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let overlay = harness.container.presetPaneTabOverlayController
        #expect(overlay.tabBarPlacement == .left)
        #expect(overlay.tabBarDisplayMode == .iconsOnly)
        #expect(overlay.autoHideTabBar == true)
        #expect(overlay.revealedAutoHidePaneID == nil)
        #expect(overlay.autoHideHandlePanels[paneID] != nil)

        // Auto-hidden bar reserves zero tab bar space -> full-pane content frame
        let activeFrame = try #require(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wActive)?.frame)
        #expect(activeFrame.width >= monitor.visibleFrame.width - 20.0)

        // Hover over left auto-hide edge handle -> reveals opaque left icon rail
        let solved = BentoLayoutSolver().solve(
            preset: singlePreset,
            in: monitor.visibleFrame,
            gap: CGFloat(harness.preferencesStore.snapGap),
            paneStates: harness.container.bentoPaneStatesByStageDisplay[sdKey] ?? [:],
            tabBarConfig: BentoTabBarLayoutConfig(
                placement: .left,
                displayMode: .iconsOnly,
                tabBarHeight: 36,
                iconRailWidth: 40,
                reserveTabBarSpace: true,
                autoHideTabBar: true
            )
        )
        let solvedPane = try #require(solved.pane(id: paneID))
        let handleCG = PresetPaneTabOverlayController.autoHideHandleCGFrame(for: solvedPane, placement: .left)
        let handleAppKit = CGPoint(x: handleCG.midX, y: monitor.frame.height - handleCG.midY)
        overlay.handleCursorMoved(toAppKitPoint: handleAppKit)
        #expect(overlay.revealedAutoHidePaneID == paneID)
        let revealedModel = try #require(overlay.activeModels[paneID])
        #expect(abs(revealedModel.cgTabBarFrame.width - 40.0) <= 1.0)

        // File-drag hover over inactive tab activates it after dwell
        overlay.fileDragHoverDelayNanoseconds = 35_000_000
        let chips = PresetPaneTabOverlayController.tabChipCGFrames(for: revealedModel)
        let inactiveChip = try #require(chips.first(where: { !$0.isActive }))
        let chipAppKit = CGPoint(x: inactiveChip.frame.midX, y: monitor.frame.height - inactiveChip.frame.midY)
        overlay.handleFileDragHover(atAppKitPoint: chipAppKit, hasFileDragPayload: true)
        let didActivate = await waitUntil(timeoutSeconds: 1.0) {
            harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == inactiveChip.windowID
        }
        #expect(didActivate == true)

        // SettingsBackup round-trip
        let backupURL = workspace.rootURL.appendingPathComponent("sc02-backup.json")
        _ = try harness.backupCoordinator.exportBackup(to: backupURL)
        harness.preferencesStore.resetBentoAppearanceToDefaults()
        _ = try harness.backupCoordinator.importBackup(from: backupURL)
        #expect(harness.preferencesStore.bentoTabBarPlacement == .left)
        #expect(harness.preferencesStore.bentoTabBarDisplayMode == .iconsOnly)
        #expect(harness.preferencesStore.bentoAutoHideTabBar == true)
        #expect(harness.preferencesStore.bentoTabBarHeight == 36)
    }

    // MARK: - SC-03: NativeStack Split & Seamless Mode Switch

    @Test("T4-P16-SC-03: NativeStack Split View & Seamless Mode Switch across Relaunch (F11, F12, F14)")
    func scenario03NativeStackSplitAndSeamlessModeSwitch() async throws {
        let workspace = E2ETempWorkspace(prefix: "t4-sc03")
        defer { workspace.cleanup() }

        let pid1: pid_t = 9301
        let pid2: pid_t = 9302
        let pid3: pid_t = 9303
        let w1 = WindowID(93011)
        let w2 = WindowID(93021)
        let w3 = WindowID(93031)
        let f1 = CGRect(x: 60, y: 80, width: 1000, height: 700)
        let f2 = CGRect(x: 340, y: 120, width: 920, height: 660)
        let f3 = CGRect(x: 120, y: 120, width: 760, height: 560)

        let harness1 = E2EM8AppHarness(prefix: "t4-sc03-a", existingWorkspace: workspace)
        var activeHarness: E2EM8AppHarness? = harness1
        defer { activeHarness?.teardown(cleanupWorkspace: false) }

        harness1.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: pid3, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true)
        ])
        harness1.axClient.setWindows([AXWindowSnapshot(windowID: w1, pid: pid1, title: "Spec", role: "AXWindow", subrole: "AXStandardWindow", frame: f1, isMain: true, isFocused: true)], for: pid1)
        harness1.axClient.setWindows([AXWindowSnapshot(windowID: w2, pid: pid2, title: "Docs", role: "AXWindow", subrole: "AXStandardWindow", frame: f2)], for: pid2)
        harness1.axClient.setWindows([AXWindowSnapshot(windowID: w3, pid: pid3, title: "Build", role: "AXWindow", subrole: "AXStandardWindow", frame: f3)], for: pid3)

        await harness1.start()
        harness1.preferencesStore.springAnimationEnabled = false
        harness1.preferencesStore.tilingAutoBSPEnabled = false
        harness1.preferencesStore.nativeStackEnabled = true
        await harness1.container.windowTracker.refreshAll()

        let stage1 = try #require(harness1.container.stageManager.activeStage)
        let stage2 = try await harness1.container.stageManager.createStage(name: "Run", mode: .native, switchToNewStage: false)
        try await harness1.container.stageManager.moveWindow(w3, toStageID: stage2.id, atZIndex: nil)

        // Option-drag w2 onto w1 -> NativeTabGroup [w1, w2]
        let candidateW2 = DraggedWindowCandidate(windowID: w2.rawValue, frame: f2)
        harness1.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: CGPoint(x: f1.midX, y: f1.midY),
                startLocation: CGPoint(x: f2.midX, y: f2.minY + 12),
                window: candidateW2,
                modifiers: [.option],
                edgeProximity: nil
            )
        )
        let stacked = await waitUntil {
            harness1.container.nativeTabGroupController.group(containing: w1) != nil
        }
        #expect(stacked == true)

        let group = try #require(harness1.container.nativeTabGroupController.group(containing: w1))
        let strip = harness1.container.nativeTabGroupStripOverlayController
        strip.onSplitTabs?(group.id, w1, w2)
        let pair = try #require(harness1.container.nativeTabGroupController.splitPair(containing: w1, inGroup: group.id))
        strip.onResizeSplitPair?(group.id, pair.id, 0.15)
        strip.onResizeSplitPairEnded?(group.id, pair.id)
        #expect(abs((harness1.container.nativeTabGroupController.splitPair(containing: w1, inGroup: group.id)?.ratio ?? 0.5) - 0.65) < 0.01)

        strip.onEvenOutSplitPair?(group.id, pair.id)
        #expect(abs((harness1.container.nativeTabGroupController.splitPair(containing: w1, inGroup: group.id)?.ratio ?? 0) - 0.5) < 0.01)

        // Native -> TabStack -> Stage 2 -> Stage 1 -> Native
        await harness1.container.dispatchShortcutAction(.setModeTabbedLayout)
        #expect(harness1.container.nativeTabGroupController.allGroups().isEmpty)

        _ = try await harness1.container.stageManager.switchToStage(stage2.id, reason: .userAction)
        _ = try await harness1.container.stageManager.switchToStage(stage1.id, reason: .userAction)
        await harness1.container.dispatchShortcutAction(.setModeNative)
        let reconverted = try #require(harness1.container.nativeTabGroupController.group(containing: w1))
        #expect(reconverted.windowIDs == [w1, w2])

        // Relaunch container on same workspace -> zero tab loss
        await harness1.container.dispatchShortcutAction(.setModeTabbedLayout)
        harness1.teardown(cleanupWorkspace: false)
        activeHarness = nil

        let harness2 = E2EM8AppHarness(prefix: "t4-sc03-b", existingWorkspace: workspace)
        activeHarness = harness2
        harness2.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: pid3, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true)
        ])
        harness2.axClient.setWindows([AXWindowSnapshot(windowID: w1, pid: pid1, title: "Spec", role: "AXWindow", subrole: "AXStandardWindow", frame: f1, isMain: true, isFocused: true)], for: pid1)
        harness2.axClient.setWindows([AXWindowSnapshot(windowID: w2, pid: pid2, title: "Docs", role: "AXWindow", subrole: "AXStandardWindow", frame: f2)], for: pid2)
        harness2.axClient.setWindows([AXWindowSnapshot(windowID: w3, pid: pid3, title: "Build", role: "AXWindow", subrole: "AXStandardWindow", frame: f3)], for: pid3)
        await harness2.start()

        await harness2.container.dispatchShortcutAction(.setModeNative)
        let persistedGroup = try #require(harness2.container.nativeTabGroupController.group(containing: w1))
        #expect(persistedGroup.windowIDs == [w1, w2])
    }

    // MARK: - SC-04: Context-Aware Snap Wheel Power Workflow

    @Test("T4-P16-SC-04: Context-Aware Snap Wheel Mixed Display, Zoom, Send-To & Window Behavior (F15-F18)")
    func scenario04ContextAwareSnapWheelPowerWorkflow() async throws {
        let harness = E2EM8AppHarness(prefix: "t4-sc04", displays: twoDisplayInfos())
        defer { harness.teardown() }

        let pid: pid_t = 9401
        let wExt = WindowID(94011)
        let wExt2 = WindowID(94012)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wExt, pid: pid, title: "ScratchPad Floating", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 1500, y: 80, width: 640, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wExt2, pid: pid, title: "Main Board", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2400, y: 80, width: 640, height: 500))
        ], for: pid)

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        try harness.container.snapWheelConfigStore.update(.twoRingPreset, persist: true)
        await harness.container.windowTracker.refreshAll()
        try await Task.sleep(for: .milliseconds(50))

        let monitors = harness.container.monitorManager.connectedMonitors()
        let monA = try #require(monitors.first(where: { $0.displayID == 101 }))
        let monB = try #require(monitors.first(where: { $0.displayID == 202 }))
        let stage1 = try #require(harness.container.stageManager.activeStage)

        // Display A = .native, Display B = .tabbedLayout (dual split)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: stage1.id, persist: true)
        harness.settingsViewModel.setDisplayModeOverride(.native, forStableKey: monA.stableKey)
        harness.settingsViewModel.setDisplayModeOverride(.tabbedLayout, forStableKey: monB.stableKey)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        // Show SnapWheel on Display B -> verify 8-way inner .moveToPane arrows and Zoom toggle
        let centerB = CGPoint(x: monB.appKitVisibleFrame.midX, y: monB.appKitVisibleFrame.midY)
        let wheel = harness.container.snapWheelController
        #expect(wheel.show(atAppKitPoint: centerB, monitor: monB, targetWindowID: wExt) == true)
        let adaptedConfig = wheel.viewModel.configuration
        #expect(adaptedConfig.sectors.count == 8)
        #expect(adaptedConfig.sectors.allSatisfy {
            if case .moveToPane = $0.action { return true }
            return false
        })
        let zoomIdx = try #require(adaptedConfig.outerSectors.firstIndex(where: { $0.action == .togglePaneZoom }))
        #expect(!SnapWheelCapsuleKeycaps.tokens(for: ShortcutKeyCombo(keyCode: UInt16(kVK_LeftArrow), modifiers: [.control, .option])).isEmpty)

        // Commit Zoom Pane -> verify zoomedPaneID set -> reopen and see Restore Pane
        let outerR = (adaptedConfig.innerRingRadius + adaptedConfig.outerRingRadius) / 2.0
        let zoomAngle = SnapWheelGeometry.sectorCenterAngle(index: zoomIdx, totalSectors: adaptedConfig.outerSectors.count)
        wheel.handlePointerMoved(localAppKitPoint: CGPoint(x: outerR * sin(zoomAngle), y: outerR * cos(zoomAngle)))
        _ = await wheel.commitSelection()
        let sdKeyB = AppContainer.StageDisplayKey(stageID: stage1.id, displayKey: monB.stableKey)
        #expect(harness.container.zoomedPaneIDByStageDisplay[sdKeyB] != nil)

        #expect(wheel.show(atAppKitPoint: centerB, monitor: monB, targetWindowID: wExt) == true)
        let zoomedLabel = wheel.viewModel.configuration.outerSectors[zoomIdx].label
        #expect(zoomedLabel == L10n.string("snapwheel.action.restore_pane", language: harness.preferencesStore.languageOverride, fallback: "Restore Pane"))
        wheel.dismiss()

        // Send to Display A via SnapWheel moveToDisplay outer subitem
        #expect(wheel.show(atAppKitPoint: centerB, monitor: monB, targetWindowID: wExt) == true)
        let moveConfig = wheel.viewModel.configuration
        let moveSectorIdx = try #require(moveConfig.outerSectors.firstIndex(where: { $0.id == SnapWheelConfiguration.moveToStageSubmenuSectorID }))
        let moveSector = moveConfig.outerSectors[moveSectorIdx]
        let displaySubIdx = try #require(moveSector.subItems.firstIndex(where: { $0.action == .moveToDisplay(displayKey: monA.stableKey, label: monA.localizedName) }))
        let parentAngle = SnapWheelGeometry.sectorCenterAngle(index: moveSectorIdx, totalSectors: moveConfig.outerSectors.count)
        wheel.handlePointerMoved(localAppKitPoint: CGPoint(x: outerR * sin(parentAngle), y: outerR * cos(parentAngle)))
        let submenuR = moveConfig.outerRingRadius + moveConfig.submenuBandWidth * 0.5
        wheel.handlePointerMoved(localAppKitPoint: CGPoint(x: submenuR * sin(parentAngle), y: submenuR * cos(parentAngle)))
        let subAngle = SnapWheelGeometry.outerSubItemAngleRange(
            parentIndex: moveSectorIdx,
            parentCount: moveConfig.outerSectors.count,
            subIndex: displaySubIdx,
            subCount: moveSector.subItems.count
        ).midAngle
        wheel.handlePointerMoved(localAppKitPoint: CGPoint(x: submenuR * sin(subAngle), y: submenuR * cos(subAngle)))
        _ = await wheel.commitSelection()
        let frameAfterSend = try #require(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wExt)?.frame)
        #expect(monA.frame.contains(CGPoint(x: frameAfterSend.midX, y: frameAfterSend.midY)))

        // Mark floating via WindowBehaviorPopoverController + persistent regex rule, then switch Stages
        let popover = harness.container.windowBehaviorPopoverController
        let trackedExt = try #require(harness.container.windowTracker.window(for: wExt))
        let inspection = harness.container.windowBehaviorRules.inspectBehavior(
            for: WindowLayoutCandidate(trackedWindow: trackedExt),
            stageMode: .native
        )
        popover.show(
            context: WindowBehaviorTargetContext(windowID: wExt, title: "ScratchPad Floating", bundleIdentifier: "com.apple.Notes", appName: "Notes", inspection: inspection),
            anchorAppKitPoint: CGPoint(x: 400, y: 400),
            monitor: monA,
            language: .english
        )
        #expect(popover.isShowing == true)
        #expect(popover.activePanel?.level == .popUpMenu)
        popover.dismiss()

        let regexRule = WindowBehaviorRuleRecord(
            appBundleID: "com.apple.Notes",
            titleMatchKind: .regex,
            titlePattern: "^ScratchPad.*",
            behavior: .keepFloating
        )
        harness.settingsViewModel.upsertWindowBehaviorRule(regexRule)
        let decision = harness.container.windowBehaviorRules.evaluate(
            WindowLayoutCandidate(trackedWindow: trackedExt),
            stageMode: .bentoBox
        )
        #expect(decision.disposition == .float)

        let stage2 = try await harness.container.stageManager.createStage(name: "Other", mode: .native, switchToNewStage: true)
        #expect(harness.container.stageManager.stageContaining(windowID: wExt)?.id == stage1.id)
        _ = try await harness.container.stageManager.switchToStage(stage1.id, reason: .userAction)
        #expect(harness.container.stageManager.stage(for: stage1.id)?.windows.contains(wExt) == true)
        _ = stage2
    }

    // MARK: - SC-05: Keyboard-First Command-Tab / Control-Tab Multitasking

    @Test("T4-P16-SC-05: Keyboard-First Switcher Rebind, Launch, Bring Here, Grouping & Needs Attention (F19-F21)")
    func scenario05KeyboardFirstSwitcherMultitasking() async throws {
        let harness = E2EM8AppHarness(prefix: "t4-sc05", enableLiveInputHooks: true)
        defer { harness.teardown() }

        let pid1: pid_t = 9501
        let pid2: pid_t = 9502
        let w1 = WindowID(95011)
        let w2 = WindowID(95021)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.apple.dt.Xcode", localizedName: "Xcode", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([AXWindowSnapshot(windowID: w1, pid: pid1, title: "Main.swift", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 40, width: 900, height: 640), isMain: true, isFocused: true)], for: pid1)
        harness.axClient.setWindows([AXWindowSnapshot(windowID: w2, pid: pid2, title: "PR Review", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 100, width: 880, height: 620))], for: pid2)

        await harness.start()
        await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.activeStage)
        let stage2 = try await harness.container.stageManager.createStage(name: "Web", mode: .native, switchToNewStage: false)
        try await harness.container.stageManager.moveWindow(w2, toStageID: stage2.id, atZIndex: nil)
        _ = try await harness.container.stageManager.switchToStage(stage1.id, reason: .userAction)

        // Enable ⌘Tab interception -> then rebind Switcher to ⌃Tab -> system ⌘Tab cleanly restored
        let vm = harness.settingsViewModel
        vm.setSwitcherInterceptionEnabled(true)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == false)

        let ctrlTab = ShortcutKeyCombo(keyCode: UInt16(kVK_Tab), modifiers: [.control])
        vm.applySwitcherTriggerPreset(ctrlTab)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == true)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabBackward) == true)

        // ⌃Tab opens Switcher
        #expect(harness.eventTapManager.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.control])) == .consume)
        let opened = await waitUntil { harness.container.switcherController.isShowing }
        #expect(opened == true)

        let switcher = harness.container.switcherController
        switcher.installedAppProvider = E2EFakeInstalledApplicationProvider(applications: [
            InstalledApplicationDescriptor(bundleIdentifier: "com.apple.Notes", name: "Notes", bundleURL: URL(fileURLWithPath: "/System/Applications/Notes.app"))
        ])
        switcher.setSearchQuery("Notes")
        #expect(switcher.appResults.map(\.bundleIdentifier) == ["com.apple.Notes"])
        #expect(await switcher.launchApp("com.apple.Notes") == true)
        #expect(switcher.isShowing == false)

        // Reopen, Bring Here (⌘⌥B) moves w2 from stage2 into stage1 without switching Stage
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        switcher.selectWindow(w2, interactive: true)
        #expect(await switcher.bringSelectedWindowToActiveStage() == w2)
        #expect(harness.container.stageManager.activeStageID == stage1.id)
        #expect(harness.container.stageManager.stage(for: stage1.id)?.windows.contains(w2) == true)

        // ⌘⌥G cycles grouping Stage -> App -> Display -> Ungrouped -> Stage
        let cycleEv = try #require(LiveSwitcherInputMonitor.translateKeyCode(UInt16(kVK_ANSI_G), modifiers: [.command, .option]))
        #expect(switcher.handleKeyEvent(cycleEv, modifiers: [.command, .option]) == true)
        #expect(switcher.groupingMode == .byApp)
        #expect(switcher.handleKeyEvent(cycleEv, modifiers: [.command, .option]) == true)
        #expect(switcher.groupingMode == .byDisplay)

        // Background tint slider
        vm.setSwitcherBackgroundTint(0.72)
        #expect(abs(switcher.backgroundTint - 0.72) < 0.001)

        // ⌘⌥W close on dirty doc that stays open -> Needs attention
        switcher.closeVerificationDelay = .milliseconds(20)
        switcher.windowCloseVerifier = { $0 == w2 }
        switcher.selectWindow(w2, interactive: true)
        #expect(switcher.handleKeyEvent(.closeWindow, modifiers: [.command, .option]) == true)
        await Task.yield()
        try await Task.sleep(for: .milliseconds(40))
        await switcher.waitForPendingCloseVerifications()
        #expect(switcher.flattenedItems.first(where: { $0.windowID == w2 })?.needsAttention == true)

        // ⌘2 jumps directly to Stage 2
        switcher.setSearchQuery("")
        let jumpEv = try #require(LiveSwitcherInputMonitor.translateKeyCode(UInt16(kVK_ANSI_2), modifiers: [.command]))
        #expect(switcher.handleKeyEvent(jumpEv, modifiers: [.command]) == true)
        let jumped = await waitUntil { harness.container.stageManager.activeStageID == stage2.id }
        #expect(jumped == true)
    }

    // MARK: - SC-06: Cross-Stage Reference Window + Dock/Undock Continuity

    @Test("T4-P16-SC-06: Cross-Stage Reference Window, Multi-Display Continuity & 7-Day Forget (F22, F23)")
    func scenario06CrossStageReferenceAndDockUndockContinuity() async throws {
        let harness = E2EM8AppHarness(prefix: "t4-sc06", displays: twoDisplayInfos())
        defer { harness.teardown() }

        let pid: pid_t = 9601
        let wNotes = WindowID(96011)
        let fStage1 = CGRect(x: 40, y: 60, width: 640, height: 500)
        let fStage2 = CGRect(x: 520, y: 120, width: 780, height: 600)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wNotes, pid: pid, title: "Architecture Notes", role: "AXWindow", subrole: "AXStandardWindow", frame: fStage1, isMain: true, isFocused: true)
        ], for: pid)

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.activeStage)
        let stage2 = try await harness.container.stageManager.createStage(name: "Review", mode: .native, switchToNewStage: false)

        // Share via StagesBar Option-drag + distinct per-Stage frames
        harness.container.stagesBarController.currentModifierFlagsProvider = { .option }
        let didShare = await harness.container.stagesBarController.handleDrop(
            StagesBarDragPayload(windowID: wNotes, sourceStageID: stage1.id),
            ontoStage: stage2.id
        )
        #expect(didShare == true)
        harness.container.stageManager.updateWindowFrameRecord(wNotes, inStageID: stage2.id, frame: PersistedRect(fStage2))

        _ = try await harness.container.stageManager.switchToStage(stage2.id, reason: .userAction)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wNotes)?.frame == fStage2)
        _ = try await harness.container.stageManager.switchToStage(stage1.id, reason: .userAction)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wNotes)?.frame == fStage1)

        // Move to external Display B with custom per-display spacing
        let monitors = harness.container.monitorManager.connectedMonitors()
        let mon1 = try #require(monitors.first(where: { $0.displayID == 101 }))
        let mon2 = try #require(monitors.first(where: { $0.displayID == 202 }))
        try harness.container.displaySpacingConfig.setRule(
            DisplaySpacingRule(outerInsets: DisplayEdgeInsets(top: 12, left: 12, bottom: 12, right: 12), innerGap: 6),
            forStableKey: mon2.stableKey
        )
        #expect(harness.container.effectiveSnapSpacingOverride(for: mon2)?.innerGap == 6.0)

        let moved = await harness.container.moveWindow(wNotes, toDisplayKey: mon2.stableKey, crossingDirection: .right, targetSnapZone: .leftHalf)
        #expect(moved == true)
        let movedFrame = try #require(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wNotes)?.frame)
        #expect(mon2.frame.contains(CGPoint(x: movedFrame.midX, y: movedFrame.midY)))

        // Disconnect Display B -> migrate cleanly -> reconnect -> restore + 7-day reminder forget
        _ = try harness.container.continuityCoordinator.captureCheckpoint(reason: .manual)
        harness.displayScreenReader.setDisplays([twoDisplayInfos()[0]])
        _ = await harness.container.monitorManager.refresh()
        harness.container.continuityCoordinator.syncKnownDisplayHistory()
        #expect(harness.container.knownDisplayHistoryStore.record(forDisplayKey: mon2.stableKey) != nil)

        harness.displayScreenReader.setDisplays(twoDisplayInfos())
        _ = await harness.container.monitorManager.refresh()
        #expect(harness.container.monitorManager.connectedMonitors().contains(where: { $0.stableKey == mon2.stableKey }))

        // Verify 7-day stale reminder + forget flow on isolated KnownDisplayHistoryStore & ReminderController
        let reminderWS = E2ETempWorkspace(prefix: "t4-sc06-rem")
        defer { reminderWS.cleanup() }
        let clock = E2EMutableClock()
        let history = KnownDisplayHistoryStore(fileURL: reminderWS.paths.knownDisplaysURL, durableFile: reminderWS.durableFile)
        try history.reconcileConnectedDisplays([mon1, mon2], now: clock.now)
        try history.reconcileConnectedDisplays([mon1], now: clock.now)
        clock.advance(by: KnownDisplayHistoryStore.sevenDayReminderThreshold + 120)
        let due = history.staleDisconnectedDisplays(connectedDisplayKeys: [mon1.stableKey], now: clock.now)
        #expect(due.map(\.displayKey) == [mon2.stableKey])

        let reminderUI = DisconnectedDisplayReminderController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { reminderUI.teardown() }
        var forgottenKeys: [String] = []
        reminderUI.onForgetDisplay = { key in
            forgottenKeys.append(key)
            harness.settingsViewModel.forgetDisconnectedDisplay(displayKey: key)
        }
        reminderUI.present(records: due, heldCountsByKey: [mon2.stableKey: 1], language: .english)
        #expect(reminderUI.isShowing == true)
        reminderUI.onForgetDisplay?(mon2.stableKey)
        #expect(forgottenKeys == [mon2.stableKey])
        #expect(harness.container.displaySpacingConfig.ruleOverride(forStableKey: mon2.stableKey) == nil)
    }

    // MARK: - SC-07: Saved Workspace Capture, Browser TCC Recovery & Clean Undo

    @Test("T4-P16-SC-07: Saved Workspace Capture, Browser TCC Denial/Retry & Clean Undo (F24, F26)")
    func scenario07SavedWorkspaceCaptureBrowserTCCAndUndo() async throws {
        let harness = E2EM8AppHarness(prefix: "t4-sc07", enableLiveInputHooks: true)
        defer { harness.teardown() }

        let pid: pid_t = 9701
        let wSafari = WindowID(97011)
        let savedFrame = CGRect(x: 60, y: 80, width: 820, height: 600)
        let shiftedFrame = CGRect(x: 260, y: 180, width: 540, height: 420)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wSafari, pid: pid, title: "OpenStage Repo", role: "AXWindow", subrole: "AXStandardWindow", frame: savedFrame, isMain: true, isFocused: true)
        ], for: pid)
        harness.appleScriptExecutor.enqueueResult(
            AppleScriptExecutionResult(
                stdout: "OS_WIN\t1\tOpenStage Repo\nOS_TAB\t1\t1\thttps://github.com/sbraveyoung/openstage\tOpenStage\n",
                stderr: "",
                terminationStatus: 0
            )
        )

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let setup = try #require(await harness.container.captureSavedWorkspace(name: "Release Prep"))
        let singleKey = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_R), modifiers: [])
        harness.settingsViewModel.updateWorkspaceHotkey(singleKey, id: setup.id)
        let updatedSetup = try #require(harness.container.savedSetupLibrary.setup(id: setup.id))
        let manifest = harness.container.savedSetupLibrary.previewManifest(
            for: updatedSetup,
            connectedMonitors: harness.container.monitorManager.connectedMonitors()
        )
        #expect(manifest.totalWindows == 1)
        #expect(manifest.totalBrowserTabs == 1)
        #expect(manifest.hotkey == singleKey)

        // Move window, then restore with Browser TCC (-1743) denied -> HUD surfaces denied browser -> grant & retry -> Undo
        _ = try harness.axClient.setWindowFrame(shiftedFrame, pid: pid, windowID: wSafari)
        await harness.container.windowTracker.refreshAll()

        harness.appleScriptExecutor.enqueueResult(
            AppleScriptExecutionResult(stdout: "", stderr: "Not authorized to send Apple events to Safari (-1743)", terminationStatus: 1)
        )
        let restoreRes = try #require(await harness.container.restoreSavedWorkspace(id: setup.id))
        #expect(restoreRes.appliedFrameCount >= 1)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wSafari)?.frame == savedFrame)

        let hud = harness.container.workspaceRestoreHUDController
        #expect(hud.isShowing == true)
        #expect(hud.deniedBrowserBundleIDs == ["com.apple.Safari"])
        #expect(harness.settingsViewModel.deniedBrowserAutomationBundleIDs == ["com.apple.Safari"])

        harness.appleScriptExecutor.enqueueResult(AppleScriptExecutionResult(stdout: "1", stderr: "", terminationStatus: 0))
        await hud.triggerRetryDeniedBrowsers()
        #expect(hud.deniedBrowserBundleIDs.isEmpty)
        #expect(hud.canUndo == true)

        await hud.triggerUndo()
        #expect(hud.didCompleteUndo == true)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wSafari)?.frame == shiftedFrame)
    }

    // MARK: - SC-08: European Keyboard & 3-Track Ergonomics Setup

    @Test("T4-P16-SC-08: European Keyboard, 3-Track Shortcuts, Pin-on-Top & Cursor Screen Settings (F25, F26)")
    func scenario08EuropeanKeyboardAndThreeTrackErgonomics() async throws {
        let harness = E2EM8AppHarness(prefix: "t4-sc08", enableLiveInputHooks: true, displays: twoDisplayInfos())
        defer { harness.teardown() }
        await harness.start()

        let screenA = (frame: NSRect(x: 0, y: 0, width: 1440, height: 900), visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 875))
        let screenB = (frame: NSRect(x: 1440, y: 0, width: 1920, height: 1080), visibleFrame: NSRect(x: 1440, y: 0, width: 1920, height: 1055))
        let wc = harness.settingsWindowController
        wc.visibleScreenFramesProvider = { [screenA, screenB] }
        wc.pointerLocationProvider = { NSPoint(x: 2100, y: 500) }

        let win = wc.show(panel: .shortcuts)
        #expect(screenB.visibleFrame.contains(NSPoint(x: win.frame.midX, y: win.frame.midY)))
        wc.togglePinnedOnTop()
        #expect(wc.isPinnedOnTop == true)
        #expect(win.level == .floating)

        // 4 sidebar groups covering every SettingsPanelID + 3 Apps tabs
        let grouped = SettingsSidebarGroup.allCases.flatMap(\.panels)
        #expect(Set(grouped) == Set(SettingsPanelID.allCases))
        #expect(AppsSettingsTab.allCases == [.routing, .exceptions, .windowRules])

        // Standard -> European flavor + Keyboard + Mouse + Trackpad tracks on .retileStage
        let vm = harness.settingsViewModel
        vm.setShortcutKeyboardFlavor(.european)
        #expect(vm.shortcutBinding(for: .switchToStage1)?.modifiers == [.control, .option])

        let customKey = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_L), modifiers: [.command, .option])
        vm.setShortcutBinding(customKey, for: .retileStage)
        vm.setMouseButtonBinding(buttonNumber: 4, modifiers: [.command], for: .retileStage)
        vm.setTrackpadGestureForAction(.threeFingerSwipeUp, action: .retileStage)

        #expect(vm.shortcutBinding(for: .retileStage) == customKey)
        #expect(vm.activeShortcutPreset.mouseBinding(for: .retileStage)?.buttonNumber == 4)
        #expect(vm.activeShortcutPreset.gestureBindings.first(where: { $0.action == .retileStage })?.gesture == .threeFingerSwipeUp)
        #expect(SystemWindowCycleShortcutResolver.defaultSystemCombo(for: .european) == ShortcutKeyCombo(keyCode: UInt16(kVK_ISO_Section), modifiers: [.command]))

        // Apps 3-tab rules + SettingsBackup round-trip
        let stage1 = try #require(harness.container.stageManager.activeStage)
        vm.upsertRoutingRule(AppRoutingRule(bundleIdentifier: "com.apple.Safari", targetStageID: stage1.id))
        try harness.container.stageExcludedApps.add(bundleIdentifier: "com.private.notes", persist: true)
        vm.upsertWindowBehaviorRule(WindowBehaviorRuleRecord(appBundleID: "com.apple.Notes", titleMatchKind: .contains, titlePattern: "Float", behavior: .keepFloating))

        let backupURL = harness.workspace.rootURL.appendingPathComponent("sc08-backup.json")
        _ = try harness.backupCoordinator.exportBackup(to: backupURL)
        vm.resetAllSettingsToDefaults()
        _ = try harness.backupCoordinator.importBackup(from: backupURL)

        #expect(vm.activeShortcutPreset.keyboardFlavor == .european)
        #expect(vm.activeShortcutPreset.mouseBinding(for: .retileStage)?.buttonNumber == 4)
        #expect(harness.container.appRoutingRuleStore.allRules().contains(where: { $0.bundleIdentifier.lowercased() == "com.apple.safari" }))
        #expect(harness.container.stageExcludedApps.contains(bundleIdentifier: "com.private.notes"))
        #expect(harness.container.appRoutingRuleStore.allWindowBehaviorRules().contains(where: { $0.titlePattern == "Float" }))
    }

    // MARK: - SC-09: MenuBar Customization & Diagnostic Rescue Loop

    @Test("T4-P16-SC-09: MenuBar Customization, Mixed Display Mode, Rescue Windows & 10MB Redacted Log (F27)")
    func scenario09MenuBarCustomizationAndDiagnosticRescueLoop() async throws {
        let harness = E2EM8AppHarness(prefix: "t4-sc09", displays: twoDisplayInfos())
        defer { harness.teardown() }

        let pid: pid_t = 9901
        let wStranded = WindowID(99011)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.sc09", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wStranded, pid: pid, title: "Confidential Salary Plan", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 40, width: 640, height: 500), isMain: true, isFocused: true)
        ], for: pid)

        await harness.start()
        await harness.container.windowTracker.refreshAll()

        // Reorder MenuBar modules & enforce >= 1 module guard
        let vm = harness.settingsViewModel
        _ = vm.setMenuBarModuleEnabled(.stageName, enabled: true)
        vm.moveMenuBarModule(.stageName, to: .logo)
        #expect(harness.preferencesStore.menuBarConfiguration.orderedModules.first == .stageName)

        for module in MenuBarModuleKind.allCases where module != .stageName {
            _ = vm.setMenuBarModuleEnabled(module, enabled: false)
        }
        #expect(vm.setMenuBarModuleEnabled(.stageName, enabled: false) == false)
        #expect(harness.preferencesStore.menuBarConfiguration.enabledModules == [.stageName])

        // Heterogeneous displays -> MenuBar Mixed summary
        let monitors = harness.container.monitorManager.connectedMonitors()
        let mon2 = try #require(monitors.first(where: { $0.displayID == 202 }))
        vm.setDisplayModeOverride(.tabbedLayout, forStableKey: mon2.stableKey)
        let mixedSnapshot = MenuBarSnapshot(
            activeStageID: StageID(),
            activeStageName: "Focus",
            activeMode: .native,
            connectedDisplayModes: [.native, .tabbedLayout],
            degradationMode: .privateSpace,
            isExposurePaused: false,
            stages: []
        )
        #expect(mixedSnapshot.isMixedDisplayModes == true)
        #expect(mixedSnapshot.windowModesSummary == L10n.string("menubar.mode.mixed", fallback: "Mixed"))

        // Rescue Windows restores TabStack-hidden / alpha-hidden window
        harness.container.tabStackHiddenWindowIDs.insert(wStranded)
        _ = harness.container.windowSpaceBridge.setWindowAlpha(0.0, for: wStranded)
        let report = harness.container.rescueAllWindows()
        #expect(report.restoredTabStackCount >= 1)
        #expect(harness.container.tabStackHiddenWindowIDs.isEmpty)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[wStranded] == 1.0)

        // Rolling 10 MB diagnostic log cap + redaction + revealDiagnosticLog
        #expect(RollingDiagnosticFileLogger.defaultMaxTotalBytes == 10 * 1024 * 1024)
        let logDir = harness.workspace.paths.rootURL.appendingPathComponent("DiagLogs", isDirectory: true)
        let logger = RollingDiagnosticFileLogger(directoryURL: logDir, fileName: "OpenStage.log", maxTotalBytes: 4096)
        let redactor = DiagnosticLogRedactor()
        redactor.updateExcludedWindowTitles(["Confidential Salary Plan"])

        let payload = String(repeating: "A", count: 350)
        for idx in 0..<25 {
            let line = redactor.redact("idx=\(idx) title='Confidential Salary Plan' Authorization: Bearer jwt_secret api=sk-live-secret999 \(payload)")
            logger.append(level: "INFO", category: "rescue", message: line)
        }
        logger.flush()

        let activeText = try String(contentsOf: logger.activeFileURL, encoding: .utf8)
        #expect(!activeText.contains("Confidential Salary Plan"))
        #expect(!activeText.contains("jwt_secret"))
        #expect(!activeText.contains("sk-live-secret999"))
        #expect(activeText.contains("[REDACTED_TITLE]"))

        let activeSize = (try FileManager.default.attributesOfItem(atPath: logger.activeFileURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
        let rotatedSize = (try? FileManager.default.attributesOfItem(atPath: logger.rotatedFileURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
        #expect(activeSize + rotatedSize <= 4096)

        var revealedURL: URL?
        harness.container.revealDiagnosticLogHandler = { revealedURL = $0 }
        harness.container.revealDiagnosticLog()
        #expect(revealedURL == OpenStageLog.diagnosticLogFileURL)
    }

    // MARK: - SC-10: Keyless AI Staging Audit -> Chat Refinement -> Keyed Apply & Undo

    @Test("T4-P16-SC-10: Keyless Prompt Preview Redaction, Qwen Regional Switch, 2-Turn Change Request & Undo (F25, F28)")
    func scenario10AIStagingAuditRefinementApplyAndUndo() async throws {
        let harness = E2EM8AppHarness(prefix: "t4-sc10", useFakeAITransport: true)
        defer { harness.teardown() }

        let pidExcl: pid_t = 10001
        let pidNorm: pid_t = 10002
        let wExcl = WindowID(100011)
        let wNorm = WindowID(100021)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidExcl, bundleIdentifier: "com.1password.1password", localizedName: "1Password", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: pidNorm, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wExcl, pid: pidExcl, title: "BankVaultMasterKey", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 40, width: 600, height: 480))
        ], for: pidExcl)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wNorm, pid: pidNorm, title: "Swift Docs", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 700, y: 40, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: pidNorm)

        await harness.start()
        try harness.container.stageExcludedApps.add(bundleIdentifier: "com.1password.1password", persist: true)
        _ = await harness.container.windowTracker.refreshAll()

        // 1. Keyless Prompt Preview redacts excluded window title while preserving Safari
        let aiVM = harness.container.aiStagingPanelController.viewModel
        #expect(aiVM.hasStoredAPIKey == false)
        aiVM.promptText = "Group dev browser"
        let preview = try #require(aiVM.buildPromptPreview())
        #expect(preview.fullSerializedPayload.contains("Swift Docs"))
        #expect(!preview.fullSerializedPayload.contains("BankVaultMasterKey"))
        #expect(!preview.snapshotJSON.contains("BankVaultMasterKey"))

        // 2. Configure Qwen (DashScope) domestic vs international endpoint + Keychain key
        let dashscope = try #require(ModelsDevCatalog.provider(id: "dashscope"))
        aiVM.applyCatalogProvider(dashscope)
        aiVM.saveAPIKey("sk-qwen-sc10-secret")
        aiVM.selectEndpointRegion(.domestic)
        #expect(aiVM.endpointURLString == dashscope.domesticBaseURL)
        aiVM.selectEndpointRegion(.international)
        #expect(aiVM.endpointURLString == dashscope.internationalBaseURL)
        #expect(aiVM.hasStoredAPIKey == true)

        // 3. Initial prompt + 2 Change request turns -> Confirm -> Undo cleanly
        let originalStageIDs = harness.container.stageManager.stages.map(\.id)
        harness.fakeAITransport.enqueuePlan(
            AIStagingPlanPayload(summary: "Turn 0", actions: [.createStage(name: "Research", mode: .native, displayKey: nil, switchToStage: false)])
        )
        harness.fakeAITransport.enqueuePlan(
            AIStagingPlanPayload(summary: "Turn 1", actions: [.createStage(name: "Research", mode: .bentoBox, displayKey: nil, switchToStage: false)])
        )
        harness.fakeAITransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Turn 2",
                actions: [
                    .createStage(name: "Research", mode: .bentoBox, displayKey: nil, switchToStage: true),
                    .moveWindow(windowID: wNorm, appBundleID: nil, windowTitle: nil, targetStageID: nil, targetStageName: "Research", targetDisplayKey: nil)
                ]
            )
        )

        _ = try #require(await aiVM.submitPrompt())
        #expect(aiVM.chatTurnCount == 1)

        aiVM.changeRequestText = "Switch to Bento Box"
        _ = try #require(await aiVM.submitChangeRequest())
        #expect(aiVM.chatTurnCount == 2)

        aiVM.changeRequestText = "Move Safari into Research and switch there"
        let finalPlan = try #require(await aiVM.submitChangeRequest())
        #expect(aiVM.chatTurnCount == 3)
        #expect(finalPlan.steps.count == 2)
        #expect(harness.container.stageManager.stages.map(\.id) == originalStageIDs)

        let execResult = try #require(await aiVM.confirmPlan())
        #expect(execResult.executedSteps.count == 2)
        #expect(harness.container.stageManager.stages.contains(where: { $0.name == "Research" }))
        #expect(aiVM.canUndo == true)

        _ = try #require(await aiVM.undoLastExecution())
        #expect(harness.container.stageManager.stages.map(\.id) == originalStageIDs)
    }

    // MARK: - SC-11: First-Run Interactive Onboarding Walkthrough

    @Test("T4-P16-SC-11: First-Run Onboarding TCC Gate, didBecomeActive Refresh & 5-Task Sandbox (F29)")
    func scenario11FirstRunInteractiveOnboardingWalkthrough() async throws {
        let harness = E2EM8AppHarness(
            prefix: "t4-sc11",
            axGranted: false,
            screenRecordingGranted: false,
            automationStatus: .denied,
            onboardingCompleted: false
        )
        defer { harness.teardown() }
        await harness.start()

        let vm = harness.onboardingViewModel
        #expect(vm.currentStep == .welcome)
        vm.nextStep()
        #expect(vm.currentStep == .accessibility)
        #expect(vm.canContinueCurrentStep == false)

        // Reset TCC and reopen Settings
        var settingsOpened = false
        vm.onAccessibilitySettingsOpened = { settingsOpened = true }
        await vm.resetPermissionAndReopen(.accessibility)
        #expect(settingsOpened == true)
        #expect(harness.tccChecker.state.openSettingsKinds.contains(.accessibility))

        // Grant AX + verify didBecomeActive notification refresh unlocks step
        let liveChecker = FakeTCCChecker(axGranted: false)
        let livePerm = PermissionsManager(
            checker: liveChecker,
            fastPollingInterval: .milliseconds(25),
            normalPollingInterval: .milliseconds(50),
            observeSystemNotifications: true
        )
        livePerm.startMonitoring()
        defer { livePerm.stopMonitoring() }
        _ = await livePerm.refreshAll(includeAutomation: false)
        liveChecker.setAXGranted(true)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        let refreshedActive = await waitUntil { livePerm.snapshot.accessibility == .granted }
        #expect(refreshedActive == true)

        harness.tccChecker.setAXGranted(true)
        await vm.refreshPermissions()
        #expect(vm.canContinueCurrentStep == true)

        // Skip optional Screen Recording & Automation steps cleanly
        vm.nextStep()
        #expect(vm.currentStep == .screenRecording)
        #expect(vm.canContinueCurrentStep == true)
        vm.nextStep()
        #expect(vm.currentStep == .automation)
        #expect(vm.canContinueCurrentStep == true)
        vm.nextStep()
        #expect(vm.currentStep == .quickSetup)

        // Complete all 5 interactive sandbox trials + European preset detect
        let initialStages = harness.container.stageManager.stages.map(\.id)
        let sandbox = OnboardingSandboxState()
        sandbox.switchStage(2)
        sandbox.addStage()
        sandbox.moveCard("safari", toStage: 2)
        sandbox.selectLayoutMode(.tabbedLayout)
        sandbox.triggerSnapSector("leftHalf")
        sandbox.selectKeyboardFlavor(.european)
        sandbox.updateSwitcherQuery("Xcode")
        #expect(sandbox.completedTasks == Set(OnboardingSandboxTaskKind.allCases))
        #expect(harness.container.stageManager.stages.map(\.id) == initialStages)

        vm.applyQuickSetupKeyboardFlavor(.european)
        vm.finishOnboarding()
        #expect(harness.preferencesStore.onboardingCompleted == true)
        #expect(harness.container.hotkeyRouter.currentPreset.keyboardFlavor == .european)
        #expect(harness.container.stageManager.stages.map(\.id) == initialStages)
    }

    // MARK: - SC-12: Crash Recovery & Hotkey Guard Resilience

    @Test("T4-P16-SC-12: Crash Recovery, SymbolicHotKeyGuard Restore, Corrupt Quarantine & Rescue (F21, F23, F27)")
    func scenario12CrashRecoveryAndHotkeyGuardResilience() async throws {
        let workspace = E2ETempWorkspace(prefix: "t4-sc12")
        defer { workspace.cleanup() }

        // 1. Simulate crashed session leaving symbolic-hotkey-guard.json & window-stash.journal.json
        let guardURL = workspace.paths.rootURL.appendingPathComponent("symbolic-hotkey-guard.json")
        let crashedDriver = E2EFakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: true
        ])
        let priorGuard = SymbolicHotKeyGuard(driver: crashedDriver, observeAppTermination: false, persistenceURL: guardURL)
        _ = priorGuard.suppress([.commandTabForward, .commandTabBackward])
        let guardSnapshotData = try Data(contentsOf: guardURL)

        let relaunchGuardURL = workspace.paths.rootURL.appendingPathComponent("symbolic-hotkey-guard-relaunch.json")
        try guardSnapshotData.write(to: relaunchGuardURL, options: .atomic)
        let relaunchDriver = E2EFakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: false,
            .commandTabBackward: false
        ])
        let recoveredGuard = SymbolicHotKeyGuard(driver: relaunchDriver, observeAppTermination: false, persistenceURL: relaunchGuardURL)
        recoveredGuard.recoverFromUncleanExitIfNeeded()
        #expect(relaunchDriver.currentState(.commandTabForward) == true)
        #expect(relaunchDriver.currentState(.commandTabBackward) == true)

        // 2. Seed corrupt stage-store.journal.json + active window-stash.journal.json, verify fresh AppContainer survives and rescues
        try Data("{corrupt_stage_journal".utf8).write(to: workspace.paths.stageStoreJournalURL)

        let stashJournal = WindowStashJournal(paths: workspace.paths, durableFile: workspace.durableFile, fileLock: E2EInMemoryFileLock(), ownerPID: 99999)
        let strandedEntry = StashedWindowRecord(
            windowID: WindowID(102011),
            pid: 10201,
            bundleIdentifier: "com.apple.TextEdit",
            stageID: StageID(),
            stashMethod: .alphaOffscreenHide,
            stashSpaceID: nil,
            originalSpaceID: 1,
            displayUUID: "MAIN-UUID",
            originalFrame: PersistedRect(CGRect(x: 80, y: 80, width: 700, height: 500)),
            originalAlpha: 1.0,
            wasMiniaturized: false,
            stashedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try stashJournal.recordStashedWindows([strandedEntry], stashSpaceID: nil, method: .alphaOffscreenHide)
        #expect(try stashJournal.pendingRescueEntries() == [strandedEntry])

        let harness = E2EM8AppHarness(prefix: "t4-sc12-relaunch", existingWorkspace: workspace)
        defer { harness.teardown(cleanupWorkspace: false) }
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 10201, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: WindowID(102011), pid: 10201, title: "Stranded Note", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 700, height: 500), isMinimized: true),
            AXWindowSnapshot(windowID: WindowID(102012), pid: 10201, title: "Secondary Note", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 160, y: 120, width: 640, height: 480))
        ], for: 10201)
        harness.skyLightBridge.configure {
            $0.windowAlphas[WindowID(102011)] = 0.0
        }
        await harness.start()

        let quarantined = try FileManager.default.contentsOfDirectory(at: workspace.paths.rootURL, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("stage-store.journal.json") && $0.lastPathComponent.hasSuffix(".corrupt") }
        #expect(!quarantined.isEmpty)
        let activeStageID = try #require(harness.container.stageManager.activeStageID)

        // Explicit rescue restores the stranded entry and unminimizes stranded window cleanly
        let rescueReport = harness.container.rescueAllWindows()
        #expect(rescueReport.restoredStashCount >= 1)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[WindowID(102011)] == 1.0)
        #expect(try harness.axClient.readWindowSnapshot(pid: 10201, windowID: WindowID(102011))?.isMinimized == false)
        #expect(try harness.container.stashJournal.pendingRescueEntries().isEmpty)

        // 3. Post-start pending stash rescued explicitly via rescueAllWindows()
        let postStartEntry = StashedWindowRecord(
            windowID: WindowID(102012),
            pid: 10201,
            bundleIdentifier: "com.apple.TextEdit",
            stageID: activeStageID,
            stashMethod: .alphaOffscreenHide,
            stashSpaceID: nil,
            originalSpaceID: 1,
            displayUUID: "MAIN-UUID",
            originalFrame: PersistedRect(CGRect(x: 160, y: 120, width: 640, height: 480)),
            originalAlpha: 1.0,
            wasMiniaturized: false,
            stashedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
        try harness.container.stashJournal.recordStashedWindows([postStartEntry], stashSpaceID: nil, method: .alphaOffscreenHide)
        harness.skyLightBridge.configure {
            $0.windowAlphas[WindowID(102012)] = 0.0
        }
        let postStartRescue = harness.container.rescueAllWindows()
        #expect(postStartRescue.restoredStashCount >= 1)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[WindowID(102012)] == 1.0)
        #expect(try harness.container.stashJournal.pendingRescueEntries().isEmpty)

        // 4. Startup recovery on clean relaunch restores active-Stage stranded stashes (alpha & privateSpace) during start()
        let startupAlphaEntry = StashedWindowRecord(
            windowID: WindowID(102012),
            pid: 10201,
            bundleIdentifier: "com.apple.TextEdit",
            stageID: activeStageID,
            stashMethod: .alphaOffscreenHide,
            stashSpaceID: nil,
            originalSpaceID: 1,
            displayUUID: "MAIN-UUID",
            originalFrame: PersistedRect(CGRect(x: 160, y: 120, width: 640, height: 480)),
            originalAlpha: 1.0,
            wasMiniaturized: false,
            stashedAt: Date(timeIntervalSince1970: 1_700_000_200)
        )
        let startupPrivateSpaceEntry = StashedWindowRecord(
            windowID: WindowID(102011),
            pid: 10201,
            bundleIdentifier: "com.apple.TextEdit",
            stageID: activeStageID,
            stashMethod: .privateSpace,
            stashSpaceID: 9000,
            originalSpaceID: 101,
            displayUUID: "DISPLAY-101-UUID",
            originalFrame: PersistedRect(CGRect(x: 80, y: 80, width: 700, height: 500)),
            originalAlpha: 1.0,
            wasMiniaturized: false,
            stashedAt: Date(timeIntervalSince1970: 1_700_000_200)
        )
        harness.teardown(cleanupWorkspace: false)
        try stashJournal.recordStashedWindows([startupAlphaEntry, startupPrivateSpaceEntry], stashSpaceID: 9000, method: .privateSpace)

        let startupHarness = E2EM8AppHarness(prefix: "t4-sc12-startup", existingWorkspace: workspace)
        defer { startupHarness.teardown(cleanupWorkspace: false) }
        startupHarness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 10201, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true)
        ])
        startupHarness.axClient.setWindows([
            AXWindowSnapshot(windowID: WindowID(102011), pid: 10201, title: "Stranded Note", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 700, height: 500)),
            AXWindowSnapshot(windowID: WindowID(102012), pid: 10201, title: "Secondary Note", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 160, y: 120, width: 640, height: 480))
        ], for: 10201)
        startupHarness.skyLightBridge.configure {
            $0.privateSpaces = [9000]
            $0.windowSpaces[WindowID(102011)] = [9000]
            $0.windowAlphas[WindowID(102012)] = 0.0
        }
        await startupHarness.start()

        let skySnapshot = startupHarness.skyLightBridge.snapshot()
        #expect(skySnapshot.windowAlphas[WindowID(102012)] == 1.0)
        #expect(skySnapshot.windowSpaces[WindowID(102011)] == [101])
        #expect(skySnapshot.destroyedSpaces.contains(9000))
        #expect(try startupHarness.container.stashJournal.pendingRescueEntries().isEmpty)
    }

    // MARK: - SC-13: Bilingual Parity & v0.0.1 Release Hygiene

    @Test("T4-P16-SC-13: Bilingual en/zh-Hans Parity, Zero UI Literals & v0.0.1 Release Hygiene (F25, F29, F30)")
    func scenario13BilingualParityAndReleaseHygiene() async throws {
        let harness = E2EM8AppHarness(prefix: "t4-sc13")
        defer { harness.teardown() }
        await harness.start()

        // 1. Dynamic L10n key & format-specifier parity
        let locDir = E2EM8AppHarness.repositoryLocalizationsURL()
        let en = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [locDir]))
        let zh = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [locDir]))
        #expect(!en.isEmpty)
        #expect(Set(en.keys) == Set(zh.keys))

        let specRegex = try NSRegularExpression(pattern: #"%(\d+\$)?[-+# 0]*\d*(\.\d+)?(hh|h|ll|l|q|z|t|j)?[@dDuUxXoOfeEgGcCsSp]"#)
        let forbiddenMarkers = ["license key", "buy pro", "gumroad", "paddle.com", "storekit"]
        for key in en.keys.sorted() {
            let enVal = try #require(en[key])
            let zhVal = try #require(zh[key])
            #expect(!enVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!zhVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            for marker in forbiddenMarkers {
                #expect(!enVal.lowercased().contains(marker))
                #expect(!zhVal.lowercased().contains(marker))
            }
            let enEsc = enVal.replacingOccurrences(of: "%%", with: "")
            let zhEsc = zhVal.replacingOccurrences(of: "%%", with: "")
            let enSpecs = specRegex.matches(in: enEsc, range: NSRange(enEsc.startIndex..., in: enEsc)).compactMap {
                Range($0.range, in: enEsc).map { String(enEsc[$0]) }
            }
            let zhSpecs = specRegex.matches(in: zhEsc, range: NSRange(zhEsc.startIndex..., in: zhEsc)).compactMap {
                Range($0.range, in: zhEsc).map { String(zhEsc[$0]) }
            }
            #expect(enSpecs.sorted() == zhSpecs.sorted(), "Specifier mismatch for \(key)")
        }

        // 2. Bilingual switching across Settings, Onboarding, MenuBar, SnapWheel, Switcher, and AI Staging
        let sampleKeys = [
            "settings.group.core",
            "settings.group.controls",
            "settings.group.automation",
            "settings.group.system",
            OnboardingStep.welcome.titleLocalizationKey,
            "menubar.mode.mixed",
            "snapwheel.action.zoom_pane",
            "switcher.search_placeholder",
            "settings.nav.ai_staging"
        ]
        for key in sampleKeys {
            let enText = L10n.string(key, language: .english, searchDirectories: harness.localizationSearchDirectories)
            let zhText = L10n.string(key, language: .simplifiedChinese, searchDirectories: harness.localizationSearchDirectories)
            #expect(!enText.isEmpty && enText != key)
            #expect(!zhText.isEmpty && zhText != key)
            #expect(enText != zhText, "Expected distinct en vs zh-Hans copy for \(key)")
        }

        // 3. Zero hardcoded UI literals in Sources/OpenStage/UI/**/*.swift
        let uiDir = E2EM8AppHarness.repositoryRootURL().appendingPathComponent("Sources/OpenStage/UI", isDirectory: true)
        let literalRegex = try NSRegularExpression(
            pattern: #"(?:Text|Button|Label|Toggle|Picker|TextField|SecureField|Section|Menu|\.help|\.navigationTitle|\.accessibilityLabel|GlassBanner|GlassStatusBadge|SettingsSectionCard|NSMenuItem)\s*\(\s*"([^"]+)""#
        )
        let allowedTech: Set<String> = ["F18", "F19"]
        let swiftFiles: [URL] = {
            guard let enumerator = FileManager.default.enumerator(at: uiDir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else {
                return []
            }
            return enumerator.allObjects.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        }()
        for fileURL in swiftFiles {
            let text = try String(contentsOf: fileURL, encoding: .utf8)
            #expect(!text.contains("NSLocalizedString("), "Direct NSLocalizedString in \(fileURL.lastPathComponent)")
            let matches = literalRegex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for match in matches {
                guard let r = Range(match.range(at: 1), in: text) else { continue }
                let lit = String(text[r])
                if allowedTech.contains(lit) || lit.contains("OpenStage \\(") { continue }
                let trimmed = lit.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.hasPrefix("\\(") || !trimmed.contains(where: \.isLetter) { continue }
                Issue.record("Hardcoded UI literal in \(fileURL.lastPathComponent): \"\(lit)\"")
            }
        }

        // 4. Resources/Info.plist & SettingsBackupCoordinator v0.0.1 alignment
        let infoURL = E2EM8AppHarness.repositoryResourcesURL().appendingPathComponent("Info.plist")
        let plist = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: infoURL), format: nil) as? [String: Any])
        #expect(plist["CFBundleShortVersionString"] as? String == "0.0.1")
        #expect(plist["CFBundleVersion"] as? String == "1")
        #expect(plist["CFBundleIdentifier"] as? String == "com.openstage.macos")
        #expect(SettingsBackupCoordinator.currentAppVersion() == "0.0.1")
    }

    // MARK: - SC-14: End-to-End Bundle, Codesign, DMG & Clean-Room Gate

    @Test("T4-P16-SC-14: End-to-End Bundle, Codesign, otool, 6 SVGs, DMG Verify, Smoke Launch & Watchdog (F30)")
    func scenario14EndToEndBundleCodesignDMGAndSmokeGate() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
            let repoRoot = E2EM8AppHarness.repositoryRootURL()
            let appBundleURL = E2EM8AppHarness.builtAppBundleURL()
            let appBinaryURL = appBundleURL.appendingPathComponent("Contents/MacOS/OpenStage", isDirectory: false)
            let infoPlistURL = appBundleURL.appendingPathComponent("Contents/Info.plist", isDirectory: false)
            let packageDMGScript = repoRoot.appendingPathComponent("scripts/package_dmg.sh", isDirectory: false)

            #expect(FileManager.default.isExecutableFile(atPath: appBinaryURL.path), "Missing built bundle at \(appBundleURL.path)")
            #expect(FileManager.default.isExecutableFile(atPath: packageDMGScript.path))

            // 1. Info.plist + L10n parity + 6 CustomSymbols SVGs inside built bundle
            let plist = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: infoPlistURL), format: nil) as? [String: Any])
            #expect(plist["CFBundleShortVersionString"] as? String == "0.0.1")
            #expect(plist["CFBundleVersion"] as? String == "1")
            #expect(plist["CFBundleIdentifier"] as? String == "com.openstage.macos")
            #expect(plist["LSUIElement"] as? Bool == true)

            let builtRes = E2EM8AppHarness.builtAppResourcesURL()
            let enBuilt = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [builtRes]))
            let zhBuilt = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [builtRes]))
            #expect(Set(enBuilt.keys) == Set(zhBuilt.keys))

            let svgNames = ["third_left.svg", "third_center.svg", "third_right.svg", "two_thirds_left.svg", "center_two_thirds.svg", "two_thirds_right.svg"]
            let customSymbolsDir = builtRes.appendingPathComponent("CustomSymbols", isDirectory: true)
            for svg in svgNames {
                let path = customSymbolsDir.appendingPathComponent(svg, isDirectory: false).path
                #expect(FileManager.default.fileExists(atPath: path), "Missing bundled SVG \(svg)")
            }

            // 2. Strict codesign, otool -L Apple-only linkage, and clean-room binary scan
            let codesignRes = try E2EProcessRunner.runSync(executable: "/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", appBundleURL.path])
            #expect(codesignRes.terminationStatus == 0, "codesign failed: \(codesignRes.stderr)")

            let otoolRes = try E2EProcessRunner.runSync(executable: "/usr/bin/otool", arguments: ["-L", appBinaryURL.path])
            #expect(otoolRes.terminationStatus == 0)
            for line in otoolRes.stdout.split(separator: "\n").dropFirst() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let dylib = trimmed.range(of: " (compatibility version ").map { String(trimmed[..<$0.lowerBound]) } ?? trimmed
                if dylib.isEmpty { continue }
                let isApple = dylib.hasPrefix("/System/Library/") || dylib.hasPrefix("/usr/lib/") || (dylib.hasPrefix("@rpath/libswift") && dylib.hasSuffix(".dylib"))
                #expect(isApple, "Non-Apple linkage: \(dylib)")
            }

            let stringsRes = try E2EProcessRunner.runSync(executable: "/usr/bin/strings", arguments: [appBinaryURL.path])
            #expect(stringsRes.terminationStatus == 0)
            let forbiddenRegex = try NSRegularExpression(pattern: #"Paddle|StoreKit|LicenseKey|Paywall|ReceiptValidation"#)
            #expect(forbiddenRegex.firstMatch(in: stringsRes.stdout, range: NSRange(stringsRes.stdout.startIndex..., in: stringsRes.stdout)) == nil)

            // 3. DMG package + hdiutil verify + isolated launch smoke (>= 2.2s) + --watchdog inside E2ETempWorkspace
            let ws = E2ETempWorkspace(prefix: "t4-sc14")
            defer { ws.cleanup() }
            let smokeHome = ws.rootURL.appendingPathComponent("smoke-home", isDirectory: true)
            let smokeTmp = ws.rootURL.appendingPathComponent("smoke-tmp", isDirectory: true)
            let smokeAppSupport = smokeHome.appendingPathComponent("Library/Application Support/OpenStage", isDirectory: true)
            try FileManager.default.createDirectory(at: smokeAppSupport, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: smokeTmp, withIntermediateDirectories: true)

            let dmgURL = ws.rootURL.appendingPathComponent("SC14.dmg", isDirectory: false)
            let dmgBuild = try E2EProcessRunner.runSync(
                executable: "/bin/bash",
                arguments: [packageDMGScript.path, "--app-path", appBundleURL.path, "--output", dmgURL.path, "--volname", "OpenStageSC14"],
                environment: ["TMPDIR": smokeTmp.path],
                currentDirectory: repoRoot,
                timeoutSeconds: 90.0
            )
            #expect(dmgBuild.terminationStatus == 0, "package_dmg.sh failed: \(dmgBuild.stderr)")
            let hdiVerify = try E2EProcessRunner.runSync(executable: "/usr/bin/hdiutil", arguments: ["verify", dmgURL.path], timeoutSeconds: 45.0)
            #expect(hdiVerify.terminationStatus == 0, "hdiutil verify failed: \(hdiVerify.stderr)")

            let smokeProc = try E2EManagedProcess(
                executableURL: appBinaryURL,
                environment: ["CFFIXED_USER_HOME": smokeHome.path, "HOME": smokeHome.path, "TMPDIR": smokeTmp.path]
            )
            try smokeProc.launch()
            defer { smokeProc.terminateIfRunningForCleanup() }
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(200))
                #expect(smokeProc.isRunning)
            }
            let savedSetupsURL = smokeAppSupport.appendingPathComponent("saved-setups", isDirectory: true)
            #expect(FileManager.default.fileExists(atPath: savedSetupsURL.path))
            let smokeOutcome = try await smokeProc.terminateAndAwaitExit(timeoutSeconds: 5.0)
            #expect(smokeOutcome.exitedCleanlyOnSIGTERM)

            let wdRes = try E2EProcessRunner.runSync(
                executable: appBinaryURL.path,
                arguments: ["--watchdog"],
                environment: ["CFFIXED_USER_HOME": smokeHome.path, "HOME": smokeHome.path, "TMPDIR": smokeTmp.path],
                timeoutSeconds: 15.0
            )
            #expect(wdRes.terminationReason == .exit && wdRes.terminationStatus == 0)
        }
    }

    // MARK: - SC-15: Open-Source Repository & Pages CI Integrity

    @Test("T4-P16-SC-15: Open-Source Repository Docs, GPL-3.0 LICENSE, .gitignore & Pages CI Integrity (F31)")
    func scenario15OpenSourceRepositoryAndPagesCIIntegrity() throws {
        let root = E2EM8AppHarness.repositoryRootURL()
        func read(_ rel: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
        }

        let readmeEn = try read("README.md")
        let readmeZh = try read("README.zh-CN.md")
        let contributing = try read("CONTRIBUTING.md")
        let license = try read("LICENSE")
        let gitignore = try read(".gitignore")
        let workflow = try read(".github/workflows/deploy-pages.yml")

        #expect(license.contains("GNU GENERAL PUBLIC LICENSE") && license.contains("Version 3, 29 June 2007"))
        #expect(readmeEn.contains("README.zh-CN.md") && readmeZh.contains("README.md"))
        for doc in [readmeEn, readmeZh, contributing] {
            #expect(doc.contains("https://github.com/sbraveyoung/openstage"))
            #expect(doc.contains("GPL-3.0"))
            let normalized = doc
                .lowercased()
                .replacingOccurrences(of: "no license keys", with: "")
                .replacingOccurrences(of: "no license key", with: "")
            for forbidden in ["paddle.com", "gumroad", "license key", "buy pro"] {
                #expect(!normalized.contains(forbidden))
            }
        }
        #expect(readmeEn.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces) == "# OpenStage")
        #expect(readmeZh.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces) == "# OpenStage")
        #expect(readmeEn.contains("https://sbraveyoung.github.io/openstage/") && readmeZh.contains("https://sbraveyoung.github.io/openstage/"))

        // Relative markdown links resolve on disk
        let linkRegex = try NSRegularExpression(pattern: #"\]\(([^)#\s]+)\)"#)
        for doc in [readmeEn, readmeZh] {
            for m in linkRegex.matches(in: doc, range: NSRange(doc.startIndex..., in: doc)) {
                guard let r = Range(m.range(at: 1), in: doc) else { continue }
                let target = String(doc[r])
                if target.hasPrefix("http://") || target.hasPrefix("https://") { continue }
                #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(target).path), "Missing link target: \(target)")
            }
        }

        // .gitignore & deploy-pages.yml
        let gitLines = Set(gitignore.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) })
        for expected in [".DS_Store", ".build/", ".swiftpm/", "build/", "*.log", ".env"] {
            #expect(gitLines.contains(expected))
        }
        for tracked in ["site", "site/", "Sources/", "Resources/", "Tests/", "LICENSE", "README.md"] {
            #expect(!gitLines.contains(tracked))
        }
        for token in ["actions/checkout@v4", "actions/configure-pages@v5", "actions/upload-pages-artifact@v3", "path: site", "actions/deploy-pages@v4"] {
            #expect(workflow.contains(token))
        }
        #expect(!workflow.lowercased().contains("npm ") && !workflow.lowercased().contains("vite"))
    }

    // MARK: - SC-16: Static Website Interactive & Bilingual Completeness (site/)

    @Test("T4-P16-SC-16: Static Website zh-Hans/EN, Studio Glass Theme, Alt+1..6, 4 Sandboxes & llms*.txt (F32)")
    func scenario16StaticWebsiteInteractiveAndBilingualCompleteness() throws {
        let root = E2EM8AppHarness.repositoryRootURL()
        let siteDir = root.appendingPathComponent("site", isDirectory: true)
        func readSite(_ name: String) throws -> String {
            try String(contentsOf: siteDir.appendingPathComponent(name), encoding: .utf8)
        }

        let indexHTML = try readSite("index.html")
        let docsHTML = try readSite("docs.html")
        let stylesCSS = try readSite("styles.css")
        let llmsEn = try readSite("llms.txt")
        let llmsZh = try readSite("llms-zh.txt")

        #expect(FileManager.default.fileExists(atPath: siteDir.appendingPathComponent(".nojekyll").path))
        #expect(indexHTML.contains("<html lang=\"zh-Hans\" data-theme=\"auto\">"))
        #expect(indexHTML.contains("v0.0.1"))
        #expect(stylesCSS.contains("data-theme=\"dark\"") && stylesCSS.contains("data-theme=\"light\""))
        #expect(llmsEn.contains("llms-zh.txt") && llmsZh.contains("llms.txt"))
        for idx in 1...6 {
            #expect(indexHTML.contains("data-section-index=\"\(idx)\""))
        }
        for mountID in ["sandbox-stages", "sandbox-tabstack", "sandbox-snapwheel", "sandbox-switcher"] {
            #expect(indexHTML.contains("id=\"\(mountID)\""))
        }

        // Zero external CDN refs and all local assets exist on disk
        let refRegex = try NSRegularExpression(pattern: ##"(?:src|href)="([^"#?:]+(?:\.[a-z0-9]+)?)""##)
        for html in [indexHTML, docsHTML] {
            for m in refRegex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
                guard let r = Range(m.range(at: 1), in: html) else { continue }
                let ref = String(html[r])
                #expect(!ref.hasPrefix("http://") && !ref.hasPrefix("https://") && !ref.hasPrefix("//"))
                if ref.contains(".") && !ref.hasSuffix(".html") {
                    #expect(FileManager.default.fileExists(atPath: siteDir.appendingPathComponent(ref).path), "Missing asset: \(ref)")
                }
            }
        }

        guard let nodePath = nodeExecutablePath() else {
            Issue.record("node executable not found")
            return
        }
        for js in ["site/i18n.js", "site/app.js", "site/sandboxes.js", "site/docs.js"] {
            let chk = try E2EProcessRunner.runSync(executable: nodePath, arguments: ["--check", js], currentDirectory: root)
            #expect(chk.terminationStatus == 0, "JS syntax error in \(js): \(chk.stderr)")
        }

        let vmProbe = #"""
        const fs = require('fs');
        const vm = require('vm');

        const VOID_TAGS = new Set(['area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input', 'link', 'meta', 'param', 'source', 'track', 'wbr']);

        function decodeEntities(str) {
          return String(str)
            .replace(/&amp;/g, '&')
            .replace(/&lt;/g, '<')
            .replace(/&gt;/g, '>')
            .replace(/&quot;/g, '"')
            .replace(/&#39;/g, "'");
        }

        function encodeEntities(str) {
          return String(str)
            .replace(/&/g, '&amp;')
            .replace(/</g, '&lt;')
            .replace(/>/g, '&gt;');
        }

        function camelCaseDataAttr(name) {
          return name.slice(5).replace(/-([a-z])/g, (_, ch) => ch.toUpperCase());
        }

        function kebabCaseDataAttr(prop) {
          return 'data-' + prop.replace(/[A-Z]/g, (m) => '-' + m.toLowerCase());
        }

        class DOMText {
          constructor(text) {
            this.nodeType = 3;
            this.nodeValue = String(text);
            this.parentNode = null;
          }
          get textContent() { return this.nodeValue; }
          set textContent(v) { this.nodeValue = String(v); }
        }

        function parseAttrs(raw) {
          const attrs = {};
          const re = /([a-zA-Z0-9_:-]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?/g;
          let m;
          while ((m = re.exec(raw)) !== null) {
            const key = m[1].toLowerCase();
            const val = m[2] !== undefined ? m[2] : (m[3] !== undefined ? m[3] : (m[4] !== undefined ? m[4] : ''));
            attrs[key] = decodeEntities(val);
          }
          return attrs;
        }

        function parseHTMLFragment(html, ownerDoc) {
          const root = { children: [], appendChild(c) { c.parentNode = null; this.children.push(c); } };
          const stack = [root];
          const src = String(html);
          let pos = 0;
          while (pos < src.length) {
            const lt = src.indexOf('<', pos);
            if (lt === -1) {
              const tail = src.slice(pos);
              if (tail) stack[stack.length - 1].appendChild(new DOMText(decodeEntities(tail)));
              break;
            }
            if (lt > pos) {
              const txt = src.slice(pos, lt);
              if (txt) stack[stack.length - 1].appendChild(new DOMText(decodeEntities(txt)));
            }
            if (src.startsWith('<!--', lt)) {
              const endComment = src.indexOf('-->', lt + 4);
              pos = endComment === -1 ? src.length : endComment + 3;
              continue;
            }
            if (src.slice(lt, lt + 2).toLowerCase() === '<!') {
              const gt = src.indexOf('>', lt + 2);
              pos = gt === -1 ? src.length : gt + 1;
              continue;
            }
            const gt = src.indexOf('>', lt + 1);
            if (gt === -1) break;
            const inside = src.slice(lt + 1, gt).trim();
            pos = gt + 1;
            if (!inside) continue;
            if (inside[0] === '/') {
              const closeTag = inside.slice(1).trim().toLowerCase();
              for (let i = stack.length - 1; i >= 1; i--) {
                if (stack[i].tagName.toLowerCase() === closeTag) {
                  stack.length = i;
                  break;
                }
              }
              continue;
            }
            const selfClosing = inside.endsWith('/');
            const cleanInside = selfClosing ? inside.slice(0, -1).trim() : inside;
            const spaceIdx = cleanInside.search(/\s/);
            const tagName = (spaceIdx === -1 ? cleanInside : cleanInside.slice(0, spaceIdx)).toLowerCase();
            const attrStr = spaceIdx === -1 ? '' : cleanInside.slice(spaceIdx + 1);
            const el = new DOMElement(tagName, parseAttrs(attrStr), ownerDoc);
            stack[stack.length - 1].appendChild(el);
            if (tagName === 'script' || tagName === 'style') {
              if (!selfClosing) {
                const closeRe = new RegExp('</' + tagName + '\\s*>', 'i');
                const rest = src.slice(pos);
                const cm = closeRe.exec(rest);
                if (cm) {
                  el.appendChild(new DOMText(rest.slice(0, cm.index)));
                  pos += cm.index + cm[0].length;
                }
              }
              continue;
            }
            if (!selfClosing && !VOID_TAGS.has(tagName)) {
              stack.push(el);
            }
          }
          return root.children;
        }

        function matchesSimpleSelector(el, part) {
          if (!el || el.nodeType !== 1) return false;
          let rest = part.trim();
          if (!rest) return false;
          const tagMatch = /^[a-zA-Z0-9_-]+/.exec(rest);
          if (tagMatch) {
            if (el.tagName.toLowerCase() !== tagMatch[0].toLowerCase()) return false;
            rest = rest.slice(tagMatch[0].length);
          }
          while (rest.length > 0) {
            if (rest[0] === '#') {
              const m = /^#([a-zA-Z0-9_-]+)/.exec(rest);
              if (!m || el.id !== m[1]) return false;
              rest = rest.slice(m[0].length);
            } else if (rest[0] === '.') {
              const m = /^\.([a-zA-Z0-9_-]+)/.exec(rest);
              if (!m || !el.classList.contains(m[1])) return false;
              rest = rest.slice(m[0].length);
            } else if (rest[0] === '[') {
              const closeIdx = rest.indexOf(']');
              if (closeIdx === -1) return false;
              const expr = rest.slice(1, closeIdx);
              rest = rest.slice(closeIdx + 1);
              const eqIdx = expr.indexOf('=');
              if (eqIdx === -1) {
                if (!el.hasAttribute(expr.trim().toLowerCase())) return false;
              } else {
                const attrName = expr.slice(0, eqIdx).trim().toLowerCase();
                let expected = expr.slice(eqIdx + 1).trim();
                if ((expected.startsWith('"') && expected.endsWith('"')) || (expected.startsWith("'") && expected.endsWith("'"))) {
                  expected = expected.slice(1, -1);
                }
                if (el.getAttribute(attrName) !== expected) return false;
              }
            } else {
              return false;
            }
          }
          return true;
        }

        function matchesSingleChain(el, chain) {
          const parts = chain.trim().split(/\s+/).filter(Boolean);
          if (!parts.length) return false;
          if (!matchesSimpleSelector(el, parts[parts.length - 1])) return false;
          let cur = el.parentNode;
          for (let i = parts.length - 2; i >= 0; i--) {
            while (cur && !matchesSimpleSelector(cur, parts[i])) {
              cur = cur.parentNode;
            }
            if (!cur) return false;
            cur = cur.parentNode;
          }
          return true;
        }

        function matchesSelector(el, selector) {
          return String(selector).split(',').some((s) => matchesSingleChain(el, s));
        }

        class DOMElement {
          constructor(tagName, attrs, ownerDoc) {
            this.nodeType = 1;
            this.tagName = tagName.toUpperCase();
            this.attributes = Object.assign({}, attrs || {});
            this.children = [];
            this.parentNode = null;
            this.ownerDocument = ownerDoc || null;
            this.listeners = {};
            this.style = {};
            this._value = Object.prototype.hasOwnProperty.call(this.attributes, 'value') ? this.attributes.value : '';
            this.hidden = Object.prototype.hasOwnProperty.call(this.attributes, 'hidden');
            this.isContentEditable = this.attributes.contenteditable === 'true';
            this.offsetTop = 0;
            this.offsetWidth = 100;
            this.colSpan = 1;
            const self = this;
            this.classList = {
              _list() {
                return (self.attributes.class || '').split(/\s+/).filter(Boolean);
              },
              contains(c) { return this._list().includes(c); },
              add(...cs) {
                const list = this._list();
                cs.forEach((c) => { if (c && !list.includes(c)) list.push(c); });
                self.attributes.class = list.join(' ');
              },
              remove(...cs) {
                const list = this._list().filter((c) => !cs.includes(c));
                self.attributes.class = list.join(' ');
              },
              toggle(c, force) {
                const has = this.contains(c);
                const next = force !== undefined ? !!force : !has;
                if (next) this.add(c); else this.remove(c);
                return next;
              }
            };
            this.dataset = new Proxy({}, {
              get(_, prop) {
                if (typeof prop !== 'string') return undefined;
                return self.attributes[kebabCaseDataAttr(prop)];
              },
              set(_, prop, val) {
                if (typeof prop === 'string') {
                  self.setAttribute(kebabCaseDataAttr(prop), String(val));
                }
                return true;
              }
            });
          }
          get id() { return this.attributes.id || ''; }
          set id(v) { this.attributes.id = String(v); }
          get className() { return this.attributes.class || ''; }
          set className(v) { this.attributes.class = String(v); }
          get lang() { return this.attributes.lang || ''; }
          set lang(v) { this.attributes.lang = String(v); }
          get type() { return this.attributes.type || ''; }
          set type(v) { this.attributes.type = String(v); }
          get value() { return this._value; }
          set value(v) { this._value = String(v); }
          get disabled() { return Object.prototype.hasOwnProperty.call(this.attributes, 'disabled'); }
          set disabled(v) {
            if (v) this.attributes.disabled = '';
            else delete this.attributes.disabled;
          }
          getAttribute(k) {
            const key = String(k).toLowerCase();
            return Object.prototype.hasOwnProperty.call(this.attributes, key) ? this.attributes[key] : null;
          }
          setAttribute(k, v) {
            const key = String(k).toLowerCase();
            this.attributes[key] = String(v);
            if (key === 'value') this._value = String(v);
          }
          hasAttribute(k) {
            return Object.prototype.hasOwnProperty.call(this.attributes, String(k).toLowerCase());
          }
          appendChild(node) {
            if (node.parentNode) {
              const idx = node.parentNode.children.indexOf(node);
              if (idx !== -1) node.parentNode.children.splice(idx, 1);
            }
            node.parentNode = this;
            this.children.push(node);
            return node;
          }
          get textContent() {
            return this.children.map((c) => c.textContent).join('');
          }
          set textContent(v) {
            this.children = [new DOMText(String(v))];
            this.children[0].parentNode = this;
          }
          get innerHTML() {
            return this.children.map((c) => {
              if (c.nodeType === 3) return encodeEntities(c.nodeValue);
              const attrs = Object.entries(c.attributes).map(([k, val]) => `${k}="${val}"`).join(' ');
              const open = attrs ? `<${c.tagName.toLowerCase()} ${attrs}>` : `<${c.tagName.toLowerCase()}>`;
              return `${open}${c.innerHTML}</${c.tagName.toLowerCase()}>`;
            }).join('');
          }
          set innerHTML(html) {
            this.children = [];
            const parsed = parseHTMLFragment(html, this.ownerDocument);
            parsed.forEach((child) => this.appendChild(child));
          }
          querySelectorAll(selector) {
            const results = [];
            const walk = (node) => {
              for (const child of node.children) {
                if (child.nodeType === 1) {
                  if (matchesSelector(child, selector)) results.push(child);
                  walk(child);
                }
              }
            };
            walk(this);
            return results;
          }
          querySelector(selector) {
            return this.querySelectorAll(selector)[0] || null;
          }
          closest(selector) {
            let cur = this;
            while (cur && cur.nodeType === 1) {
              if (matchesSelector(cur, selector)) return cur;
              cur = cur.parentNode;
            }
            return null;
          }
          getBoundingClientRect() {
            return { width: 960, height: 420, left: 0, top: 0, right: 960, bottom: 420 };
          }
          scrollIntoView() {}
          addEventListener(type, fn) {
            (this.listeners[type] = this.listeners[type] || []).push(fn);
          }
          removeEventListener(type, fn) {
            if (!this.listeners[type]) return;
            this.listeners[type] = this.listeners[type].filter((f) => f !== fn);
          }
          dispatchEvent(ev) {
            const eventObj = Object.assign({
              type: '',
              target: this,
              currentTarget: this,
              preventDefault() {},
              stopPropagation() {}
            }, ev || {});
            const fns = (this.listeners[eventObj.type] || []).slice();
            fns.forEach((fn) => fn.call(this, eventObj));
          }
          click() {
            this.dispatchEvent({ type: 'click', target: this });
          }
        }

        function buildDocumentFromHTML(html) {
          const doc = {
            readyState: 'complete',
            title: '',
            activeElement: null,
            documentElement: null,
            body: null,
            listeners: {},
            createElement(tag) {
              return new DOMElement(tag, {}, doc);
            },
            getElementById(id) {
              return this.documentElement ? this.documentElement.querySelector('#' + id) : null;
            },
            querySelector(sel) {
              return this.documentElement ? this.documentElement.querySelector(sel) : null;
            },
            querySelectorAll(sel) {
              return this.documentElement ? this.documentElement.querySelectorAll(sel) : [];
            },
            addEventListener(type, fn) {
              (this.listeners[type] = this.listeners[type] || []).push(fn);
            },
            dispatchEvent(ev) {
              (this.listeners[ev.type] || []).slice().forEach((fn) => fn(ev));
            }
          };
          const parsed = parseHTMLFragment(html, doc);
          doc.documentElement = parsed.find((n) => n.nodeType === 1 && n.tagName === 'HTML') || new DOMElement('html', {}, doc);
          doc.body = doc.documentElement.querySelector('body') || new DOMElement('body', {}, doc);
          return doc;
        }

        function createSiteSandbox(htmlPath, urlHref, initialStore) {
          const store = Object.assign({}, initialStore || {});
          const winListeners = {};
          const doc = buildDocumentFromHTML(fs.readFileSync(htmlPath, 'utf8'));
          const sandbox = {
            window: null,
            global: null,
            console,
            setTimeout, clearTimeout,
            localStorage: {
              getItem(k) { return Object.prototype.hasOwnProperty.call(store, k) ? store[k] : null; },
              setItem(k, v) { store[k] = String(v); }
            },
            location: { href: urlHref, search: '' },
            history: { replaceState() {} },
            navigator: {},
            scrollY: 0,
            matchMedia() { return { matches: false }; },
            CustomEvent: function(n, o) { this.type = n; this.detail = o && o.detail; },
            dispatchEvent(ev) {
              const eventObj = Object.assign({
                preventDefault() {},
                stopPropagation() {}
              }, ev || {});
              (winListeners[eventObj.type] || []).slice().forEach((fn) => fn.call(sandbox, eventObj));
            },
            addEventListener(type, fn) {
              (winListeners[type] = winListeners[type] || []).push(fn);
            },
            removeEventListener(type, fn) {
              if (winListeners[type]) winListeners[type] = winListeners[type].filter((f) => f !== fn);
            },
            document: doc
          };
          sandbox.window = sandbox;
          sandbox.global = sandbox;
          return { sandbox, doc, store };
        }

        // 1. Real parsed site/index.html + i18n.js + app.js + sandboxes.js
        const idxEnv = createSiteSandbox(
          'site/index.html',
          'https://sbraveyoung.github.io/openstage/',
          { 'openstage.site.theme': 'corrupt_theme' }
        );
        const i18nSrc = fs.readFileSync('site/i18n.js', 'utf8').replace('var DICT =', 'var DICT = global.__DICT =');
        vm.runInNewContext(i18nSrc, idxEnv.sandbox);
        vm.runInNewContext(fs.readFileSync('site/app.js', 'utf8'), idxEnv.sandbox);
        vm.runInNewContext(fs.readFileSync('site/sandboxes.js', 'utf8'), idxEnv.sandbox);

        const initialTheme = idxEnv.doc.documentElement.getAttribute('data-theme');
        const initialLang = idxEnv.sandbox.OpenStageI18n.getLanguage();
        const initialHeroTitle = idxEnv.doc.querySelector('[data-i18n="hero.title"]').textContent;

        // Toggle language via real #lang-toggle button click
        idxEnv.doc.getElementById('lang-toggle').click();
        const toggledLang = idxEnv.sandbox.OpenStageI18n.getLanguage();
        const englishHeroTitle = idxEnv.doc.querySelector('[data-i18n="hero.title"]').textContent;
        idxEnv.doc.getElementById('lang-toggle').click();
        const restoredZhLang = idxEnv.sandbox.OpenStageI18n.getLanguage();

        // Cycle theme via real #theme-toggle button click: auto -> light -> dark
        const themeBtn = idxEnv.doc.getElementById('theme-toggle');
        themeBtn.click();
        const lightTheme = idxEnv.doc.documentElement.getAttribute('data-theme');
        themeBtn.click();
        const darkTheme = idxEnv.doc.documentElement.getAttribute('data-theme');

        // Alt+3 keyboard jump + input suppression check
        idxEnv.doc.activeElement = null;
        idxEnv.sandbox.dispatchEvent({ type: 'keydown', altKey: true, ctrlKey: false, metaKey: false, shiftKey: false, code: 'Digit3' });
        const toastAfterAlt3 = idxEnv.doc.getElementById('hud-toast').textContent;

        const swInput = idxEnv.doc.getElementById('sw-search-input');
        idxEnv.doc.activeElement = swInput;
        idxEnv.sandbox.dispatchEvent({ type: 'keydown', altKey: true, ctrlKey: false, metaKey: false, shiftKey: false, code: 'Digit5' });
        const toastAfterSuppressedAlt5 = idxEnv.doc.getElementById('hud-toast').textContent;
        idxEnv.doc.activeElement = null;

        // Sandbox #1: Stages switcher + new stage creation + mode toggle
        const sb1InitialStages = idxEnv.doc.querySelectorAll('#sandbox-stages [data-stage-id]').length;
        idxEnv.doc.getElementById('sb1-new-stage').click();
        const sb1AfterNewStage = idxEnv.doc.querySelectorAll('#sandbox-stages [data-stage-id]').length;
        const sb1PrimaryBefore = idxEnv.doc.querySelector('#sandbox-stages [data-toggle-disp-mode="primary"]').textContent;
        idxEnv.doc.querySelector('#sandbox-stages [data-toggle-disp-mode="primary"]').click();
        const sb1PrimaryAfter = idxEnv.doc.querySelector('#sandbox-stages [data-toggle-disp-mode="primary"]').textContent;

        // Sandbox #2: TabStack empty pane + launch + edge dock + iconsOnly + autoHide + green zoom + NativeStack split
        const sb2InitialPanes = idxEnv.doc.querySelectorAll('#sandbox-tabstack [data-pane-box]').length;
        idxEnv.doc.getElementById('ts-add-empty').click();
        const sb2AfterAddEmpty = idxEnv.doc.querySelectorAll('#sandbox-tabstack [data-pane-box]').length;
        idxEnv.doc.querySelector('#sandbox-tabstack [data-launch-app="Safari"]').click();
        idxEnv.doc.querySelector('#sandbox-tabstack [data-ts-edge="left"]').click();
        idxEnv.doc.getElementById('ts-icons-only').click();
        idxEnv.doc.getElementById('ts-auto-hide').click();
        const sb2FirstPaneClasses = idxEnv.doc.querySelector('#sandbox-tabstack [data-pane-box]').className;
        idxEnv.doc.querySelector('#sandbox-tabstack [data-pane-green]').click();
        idxEnv.doc.querySelector('#sandbox-tabstack [data-gm-act="zoom"]').click();
        const sb2ZoomedCount = idxEnv.doc.querySelectorAll('#sandbox-tabstack .ts-pane.is-zoomed').length;
        idxEnv.doc.querySelector('#sandbox-tabstack [data-ts-mode="nativestack"]').click();
        const nsRatioSlider = idxEnv.doc.getElementById('ns-ratio-slider');
        nsRatioSlider.value = '65';
        nsRatioSlider.dispatchEvent({ type: 'input' });
        const nsRatioLabel = idxEnv.doc.getElementById('ns-ratio-label').textContent;

        // Sandbox #3: Snap Wheel mode toggle + sector click + classic style
        const sb3SectorCount = idxEnv.doc.querySelectorAll('#sandbox-snapwheel .wheel-sector').length;
        idxEnv.doc.querySelector('#sandbox-snapwheel [data-swheel-mode="tabstack"]').click();
        const sb3HasZoomSector = !!idxEnv.doc.querySelector('#sandbox-snapwheel .wheel-action-capsule');
        idxEnv.doc.querySelector('#sandbox-snapwheel .wheel-sector[data-wheel-ring="inner"][data-wheel-idx="2"]').click();
        const sb3CapsuleAfterClick = idxEnv.doc.querySelector('#sandbox-snapwheel .wheel-action-capsule').textContent;
        idxEnv.doc.querySelector('#sandbox-snapwheel [data-swheel-style="classic"]').click();
        const sb3ClassicPresent = !!idxEnv.doc.querySelector('#sandbox-snapwheel .wheel-stage.style-classic');

        // Sandbox #4: Switcher live search + launch unlaunched app + grouping + Needs attention close guard
        const sb4InitialCards = idxEnv.doc.querySelectorAll('#sandbox-switcher [data-sw-card]').length;
        swInput.value = 'Preview';
        swInput.dispatchEvent({ type: 'input' });
        const sb4PreviewOffer = !!idxEnv.doc.querySelector('#sandbox-switcher [data-sw-open-app="Preview"]');
        idxEnv.doc.querySelector('#sandbox-switcher [data-sw-open-app="Preview"]').click();
        const sb4AfterLaunchCards = idxEnv.doc.querySelectorAll('#sandbox-switcher [data-sw-card]').length;
        idxEnv.doc.getElementById('sw-cycle-group').click();
        const sb4GroupHeadings = idxEnv.doc.querySelectorAll('#sandbox-switcher .sw-group-heading').length;
        idxEnv.doc.querySelector('#sandbox-switcher [data-sw-close="sw-draft"]').click();
        const sb4DraftHtml = idxEnv.doc.querySelector('#sandbox-switcher [data-sw-card="sw-draft"]').innerHTML;

        // 2. Real parsed site/docs.html + i18n.js + docs.js + app.js
        const docsEnv = createSiteSandbox('site/docs.html', 'https://sbraveyoung.github.io/openstage/docs.html', {});
        vm.runInNewContext(i18nSrc, docsEnv.sandbox);
        const docsSrc = fs.readFileSync('site/docs.js', 'utf8').replace('var DOCS_I18N =', 'var DOCS_I18N = global.__DOCS_I18N =');
        vm.runInNewContext(docsSrc, docsEnv.sandbox);
        vm.runInNewContext(fs.readFileSync('site/app.js', 'utf8'), docsEnv.sandbox);

        const docsRenderedRows = docsEnv.doc.querySelectorAll('#docs-shortcut-tbody tr').length;
        const docsProviderCards = docsEnv.doc.querySelectorAll('#docs-providers-grid .provider-card').length;
        const docsSnapZoneCards = docsEnv.doc.querySelectorAll('#docs-snap-zones-grid .zone-card').length;
        const docsGestureChips = docsEnv.doc.querySelectorAll('#docs-gestures-grid .gesture-chip').length;
        const docsUrlRows = docsEnv.doc.querySelectorAll('#docs-url-tbody tr').length;

        docsEnv.doc.getElementById('preset-btn-european').click();
        const docsFirstEuKey = docsEnv.doc.querySelector('#docs-shortcut-tbody tr kbd').textContent;

        const docsSearch = docsEnv.doc.getElementById('docs-shortcut-search');
        docsSearch.value = '⌃⌥Y';
        docsSearch.dispatchEvent({ type: 'input' });
        const docsFilteredCountText = docsEnv.doc.getElementById('docs-shortcut-count').textContent;

        const zhKeys = Object.keys(idxEnv.sandbox.__DICT['zh-Hans']).sort();
        const enKeys = Object.keys(idxEnv.sandbox.__DICT['en']).sort();
        const docsZh = Object.keys(docsEnv.sandbox.__DOCS_I18N['zh-Hans']).sort();
        const docsEn = Object.keys(docsEnv.sandbox.__DOCS_I18N['en']).sort();

        console.log(JSON.stringify({
          initialTheme,
          initialLang,
          toggledLang,
          restoredZhLang,
          initialHeroTitle,
          englishHeroTitle,
          lightTheme,
          darkTheme,
          toastAfterAlt3,
          toastAfterSuppressedAlt5,
          sb1InitialStages,
          sb1AfterNewStage,
          sb1PrimaryChanged: sb1PrimaryBefore !== sb1PrimaryAfter,
          sb2InitialPanes,
          sb2AfterAddEmpty,
          sb2FirstPaneClasses,
          sb2ZoomedCount,
          nsRatioLabel,
          sb3SectorCount,
          sb3HasZoomSector,
          sb3CapsuleAfterClick,
          sb3ClassicPresent,
          sb4InitialCards,
          sb4PreviewOffer,
          sb4AfterLaunchCards,
          sb4GroupHeadings,
          sb4NeedsAttention: sb4DraftHtml.includes('Needs attention'),
          docsRenderedRows,
          docsProviderCards,
          docsSnapZoneCards,
          docsGestureChips,
          docsUrlRows,
          docsFirstEuKey,
          docsFilteredCountText,
          dictParity: JSON.stringify(zhKeys) === JSON.stringify(enKeys),
          docsParity: JSON.stringify(docsZh) === JSON.stringify(docsEn),
          shortcuts: docsEnv.sandbox.OpenStageDocs.getShortcutCount(),
          providers: docsEnv.sandbox.OpenStageDocs.getProviderCount(),
          snapZones: docsEnv.sandbox.OpenStageDocs.getSnapZoneCount(),
          gestures: docsEnv.sandbox.OpenStageDocs.getGestureCount()
        }));
        """#
        let res = try E2EProcessRunner.runSync(executable: nodePath, arguments: ["-e", vmProbe], currentDirectory: root)
        #expect(res.terminationStatus == 0, "Node VM site probe failed: \(res.stderr)")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(res.stdout.utf8)) as? [String: Any])
        #expect(json["initialTheme"] as? String == "auto")
        #expect(json["initialLang"] as? String == "zh-Hans")
        #expect(json["toggledLang"] as? String == "en")
        #expect(json["restoredZhLang"] as? String == "zh-Hans")
        #expect((json["initialHeroTitle"] as? String)?.contains("工作台") == true)
        #expect((json["englishHeroTitle"] as? String)?.contains("Studio Glass") == true)
        #expect(json["lightTheme"] as? String == "light")
        #expect(json["darkTheme"] as? String == "dark")
        #expect((json["toastAfterAlt3"] as? String)?.contains("⌥3") == true)
        #expect(json["toastAfterSuppressedAlt5"] as? String == json["toastAfterAlt3"] as? String)
        #expect(json["sb1InitialStages"] as? Int == 3)
        #expect(json["sb1AfterNewStage"] as? Int == 4)
        #expect(json["sb1PrimaryChanged"] as? Bool == true)
        #expect(json["sb2InitialPanes"] as? Int == 2)
        #expect(json["sb2AfterAddEmpty"] as? Int == 3)
        let sb2Classes = try #require(json["sb2FirstPaneClasses"] as? String)
        #expect(sb2Classes.contains("edge-left") && sb2Classes.contains("icons-only") && sb2Classes.contains("auto-hide"))
        #expect(json["sb2ZoomedCount"] as? Int == 1)
        #expect((json["nsRatioLabel"] as? String)?.contains("65%") == true)
        #expect(json["sb3SectorCount"] as? Int == 17)
        #expect(json["sb3HasZoomSector"] as? Bool == true)
        #expect((json["sb3CapsuleAfterClick"] as? String)?.contains("⌘⌥→") == true)
        #expect(json["sb3ClassicPresent"] as? Bool == true)
        #expect(json["sb4InitialCards"] as? Int == 7)
        #expect(json["sb4PreviewOffer"] as? Bool == true)
        #expect(json["sb4AfterLaunchCards"] as? Int == 8)
        #expect((json["sb4GroupHeadings"] as? Int ?? 0) >= 3)
        #expect(json["sb4NeedsAttention"] as? Bool == true)
        #expect(json["dictParity"] as? Bool == true)
        #expect(json["docsParity"] as? Bool == true)

        let shortcuts = try #require(json["shortcuts"] as? Int)
        let providers = try #require(json["providers"] as? Int)
        let snapZones = try #require(json["snapZones"] as? Int)
        let gestures = try #require(json["gestures"] as? Int)
        #expect(shortcuts == ShortcutAction.allCases.count)
        #expect(json["docsRenderedRows"] as? Int == shortcuts)
        #expect(json["docsProviderCards"] as? Int == providers)
        #expect(json["docsSnapZoneCards"] as? Int == snapZones)
        #expect(json["docsGestureChips"] as? Int == gestures)
        #expect(json["docsUrlRows"] as? Int == 20)
        #expect(json["docsFirstEuKey"] as? String == "⌃⌥1")
        #expect((json["docsFilteredCountText"] as? String)?.hasPrefix("1 / ") == true)
        #expect(llmsEn.contains("\(providers) built-in provider presets"))
        #expect(llmsZh.contains("\(providers) 个服务商预设"))
        #expect(llmsEn.contains("\(snapZones) snap zones"))
        #expect(llmsZh.contains("\(snapZones) 个吸附热区"))
        #expect(llmsEn.contains("\(gestures) gestures") || llmsEn.contains("`\(gestures)` gestures"))
        #expect(llmsZh.contains("`\(gestures)` 种手势"))
    }
}
