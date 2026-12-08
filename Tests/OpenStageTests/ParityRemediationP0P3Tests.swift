import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI

@Suite("Parity Remediation P0–P3 Regression & Edge-Case Suite")
struct ParityRemediationP0P3Tests {
    // MARK: - P0-1: CGWindowID Strict Dedup & Stashed Alpha-0 Exemption

    @Test("P0-1: Deduplicates strictly by WindowID (preserving identical-frame tabs/windows) and exempts stashed alpha-0 windows")
    func p01WindowDedupAndStashedAlphaExemption() {
        let sharedFrame = CGRect(x: 100, y: 100, width: 900, height: 700)
        let w1 = AXWindowSnapshot(windowID: WindowID(101), pid: 42, title: "Tab A", frame: sharedFrame)
        let w2 = AXWindowSnapshot(windowID: WindowID(102), pid: 42, title: "Tab B", frame: sharedFrame)
        let w1Dup = AXWindowSnapshot(windowID: WindowID(101), pid: 42, title: "Tab A Dup", frame: sharedFrame)

        let deduped = LiveAXClient.deduplicateSnapshotsByWindowID([w1, w2, w1Dup])
        #expect(deduped.count == 2)
        #expect(deduped.map(\.windowID) == [WindowID(101), WindowID(102)])

        let stashed: Set<WindowID> = [WindowID(101)]
        // Alpha-hidden stashed window is NOT skipped
        #expect(LiveAXClient.shouldSkipCGWindow(windowID: WindowID(101), layer: 0, alpha: 0.0, stashedWindowIDs: stashed) == false)
        // Non-stashed invisible ghost window IS skipped
        #expect(LiveAXClient.shouldSkipCGWindow(windowID: WindowID(999), layer: 0, alpha: 0.0, stashedWindowIDs: stashed) == true)
        // Non-layer-0 system surface IS skipped
        #expect(LiveAXClient.shouldSkipCGWindow(windowID: WindowID(101), layer: 20, alpha: 1.0, stashedWindowIDs: stashed) == true)
    }

    // MARK: - P0-3: DesktopExposureMonitor Rejects Dock Wallpaper Surfaces

    @Test("P0-3: LiveDesktopExposureSampler ignores layer <= 0 Dock wallpaper surfaces and detects elevated Mission Control")
    func p03DesktopExposureWallpaperVsMissionControl() {
        let displayBounds = [CGRect(x: 0, y: 0, width: 1920, height: 1080)]
        let wallpaperSurface: [[String: Any]] = [[
            kCGWindowOwnerName as String: "Dock",
            kCGWindowName as String: "Wallpaper-1",
            kCGWindowLayer as String: 0,
            kCGWindowNumber as String: 555,
            kCGWindowBounds as String: ["X": 0.0, "Y": 0.0, "Width": 1920.0, "Height": 1080.0]
        ]]
        #expect(
            LiveDesktopExposureSampler.classifyWindowList(
                wallpaperSurface,
                screenBounds: displayBounds,
                persistentDockSurfaceIDs: [555]
            ) == .none
        )

        let missionControlOverlay: [[String: Any]] = [[
            kCGWindowOwnerName as String: "Dock",
            kCGWindowName as String: "Mission Control",
            kCGWindowLayer as String: 18,
            kCGWindowNumber as String: 777,
            kCGWindowBounds as String: ["X": 0.0, "Y": 0.0, "Width": 1920.0, "Height": 1080.0]
        ]]
        #expect(
            LiveDesktopExposureSampler.classifyWindowList(
                missionControlOverlay,
                screenBounds: displayBounds,
                persistentDockSurfaceIDs: [555]
            ) != .none
        )
    }

    // MARK: - P0-6: Decoupled .bentoBox (AutoBSP) vs .tabbedLayout (TabStack)

    @Test("P0-6: Built-in Bento presets default to unlocked and .bentoBox runs AutoBSP without PresetPaneTabOverlay")
    @MainActor
    func p06BentoDecoupledFromTabStackAndPresetsUnlocked() async throws {
        for preset in TabbedLayoutPresetStore.builtInPresets {
            #expect(preset.isBuiltIn == true)
            #expect(preset.isLockedStructure == false)
        }

        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let w1 = WindowID(6001)
        let w2 = WindowID(6002)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 600, bundleIdentifier: "com.example.dev", localizedName: "Dev", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 600, title: "Editor", frame: CGRect(x: 40, y: 60, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 600, title: "Terminal", frame: CGRect(x: 200, y: 120, width: 700, height: 500))
        ], for: 600)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()
        let stageID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stageID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stageID)

        // .bentoBox -> AutoBSP tiling with resize handles, ZERO PresetPaneTabOverlay
        await harness.container.dispatchShortcutAction(.setModeBentoBox)
        #expect(harness.container.presetPaneTabOverlayController.isShowing == false)
        #expect(harness.container.bspResizeOverlayController.isShowing == true)

        // .tabbedLayout -> TabStack preset grid WITH PresetPaneTabOverlay
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        #expect(harness.container.presetPaneTabOverlayController.isShowing == true)
    }

    // MARK: - P1-1: Terminal Quantization & Drift Repair

    @Test("P1-1: TerminalGridQuantizationPolicy quantizes kitty/Terminal frames and DriftRepairScheduler bounds retries")
    func p11TerminalQuantizationAndDriftRepair() {
        let policy = TerminalGridQuantizationPolicy()
        #expect(policy.isCharacterGridApp(bundleIdentifier: "net.kovidgoyal.kitty") == true)
        #expect(policy.isCharacterGridApp(bundleIdentifier: "com.apple.Safari") == false)

        let scheduler = DriftRepairScheduler(standardTolerance: 4.0, terminalTolerance: 24.0, maxAttemptsPerWindow: 2)
        let wTerm = WindowID(7101)
        let expected = CGRect(x: 0, y: 25, width: 960, height: 1000)
        scheduler.recordExpectedFrames([wTerm: expected])
        // Small 10pt grid quantization delta for kitty is within terminal tolerance -> no drift repair
        let withinGrid = scheduler.driftedTargets(
            actualFrames: [wTerm: CGRect(x: 0, y: 25, width: 950, height: 990)],
            bundleIDs: [wTerm: "net.kovidgoyal.kitty"]
        )
        #expect(withinGrid.isEmpty)
        // Large 120pt Mission Control drift triggers repair up to maxAttemptsPerWindow (2), then stops
        let bigDrift = CGRect(x: 0, y: 25, width: 800, height: 800)
        #expect(scheduler.driftedTargets(actualFrames: [wTerm: bigDrift], bundleIDs: [wTerm: "net.kovidgoyal.kitty"])[wTerm] == expected)
        #expect(scheduler.driftedTargets(actualFrames: [wTerm: bigDrift], bundleIDs: [wTerm: "net.kovidgoyal.kitty"])[wTerm] == expected)
        #expect(scheduler.driftedTargets(actualFrames: [wTerm: bigDrift], bundleIDs: [wTerm: "net.kovidgoyal.kitty"]).isEmpty)
    }

    // MARK: - P1-3: Stale-While-Revalidate Thumbnail Cache

    @Test("P1-3: WindowThumbnailProvider serves pre-stashed / stale fallback thumbnails when window is hidden")
    func p13ThumbnailStaleWhileRevalidate() async throws {
        struct AlwaysMissingCapture: ScreenCaptureProviding {
            func captureWindowImage(
                windowID: WindowID,
                pixelSize: CGSize,
                options: ThumbnailCaptureOptions
            ) async throws -> CGImage {
                throw ScreenCaptureError.windowNotFound(windowID)
            }
        }
        let cgImg = M5TestImages.makeSolidCGImage(blue: 255)
        let provider = WindowThumbnailProvider(
            captureProvider: AlwaysMissingCapture(),
            permissionCheck: { true },
            configuration: WindowThumbnailConfiguration(cacheTTL: 15.0, staleTTL: 120.0)
        )
        let wid = WindowID(8801)
        await provider.seedPreStashThumbnail(cgImg, windowID: wid, maxSize: CGSize(width: 320, height: 200))
        let result = await provider.captureThumbnail(windowID: wid, maxSize: CGSize(width: 320, height: 200))
        #expect(result?.width == cgImg.width)
        #expect(await provider.staleCachedThumbnail(windowID: wid, maxSize: CGSize(width: 320, height: 200)) != nil)
    }

    // MARK: - P1-6: SnapZone.centerTwoThirds & Repeated-Snap Cycling

    @Test("P1-6: SnapEngine computes centerTwoThirds and cycles/crosses displays on repeated snap")
    func p16CenterTwoThirdsAndRepeatedSnap() {
        let m1 = M3TestFixtures.makeMonitor(
            displayID: 1,
            appKitFrame: CGRect(x: 0, y: 0, width: 1800, height: 1000),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1800, height: 975),
            primaryDisplayHeight: 1000,
            isMain: true
        )
        let m2 = M3TestFixtures.makeMonitor(
            displayID: 2,
            appKitFrame: CGRect(x: 1800, y: 0, width: 1800, height: 1000),
            appKitVisibleFrame: CGRect(x: 1800, y: 0, width: 1800, height: 975),
            primaryDisplayHeight: 1000,
            isMain: false
        )
        let engine = SnapEngine()
        let c23 = engine.targetFrame(for: .centerTwoThirds, in: m1)
        #expect(abs(c23.width - 1200) <= 2.0)
        #expect(abs(c23.minX - 300) <= 2.0)

        let step1 = engine.resolveRepeatedSnap(
            requestedZone: .leftHalf,
            lastZone: .leftHalf,
            currentMonitor: m1,
            monitors: [m1, m2]
        )
        #expect(step1.zone == .leftTwoThirds)
        #expect(step1.monitor.stableKey == m1.stableKey)
    }

    // MARK: - P2-1 & P2-2 & P2-3: Switcher, SnapWheel & StagesBar Parity

    @Test("P2-1/P2-2/P2-3: JustifiedRowPacker, SnapWheelCustomPalette, SnapWheelTriggerSpec, and StagesBarNotchGeometry")
    func p2ParityComponents() {
        // P2-1 JustifiedRowPacker
        let rows = JustifiedRowPacker.pack(
            items: [
                JustifiedRowItem(id: WindowID(1), aspectRatio: 1.6),
                JustifiedRowItem(id: WindowID(2), aspectRatio: 1.6),
                JustifiedRowItem(id: WindowID(3), aspectRatio: 1.6)
            ],
            availableWidth: 600,
            targetRowHeight: 140,
            spacing: 10
        )
        #expect(!rows.isEmpty)
        #expect(rows.flatMap { $0 }.count == 3)

        // P2-2 SnapWheelFixedBoundsLayout & TriggerSpec
        let fixed = SnapWheelFixedBoundsLayout.fixedOuterDiameter(baseRingRadius: 170, submenuBandWidth: 64, padding: 16)
        #expect(fixed == 500)
        let trigger = SnapWheelTriggerSpec(kind: .extraMouseButton, buttonNumber: 3, modifiers: [.option])
        let snap = EventTapEventSnapshot(kind: .otherMouseDown, modifiers: [.option], buttonNumber: 3)
        #expect(trigger.matches(snapshot: snap) == true)
        #expect(trigger.matches(snapshot: EventTapEventSnapshot(kind: .leftMouseDown)) == false)

        // P2-3 StagesBarNotchGeometry
        let builtIn = MonitorSnapshot(
            displayID: 1,
            fingerprint: DisplayFingerprint(displayUUID: "builtin-1"),
            index: 1,
            localizedName: "Built-in",
            nickname: nil,
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 38, width: 1512, height: 944),
            safeAreaFrame: CGRect(x: 0, y: 38, width: 1512, height: 944),
            appKitFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
            appKitSafeAreaFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
            spacingRule: DisplaySpacingRule(),
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: true,
            mirroredMasterDisplayID: nil
        )
        let clearance = StagesBarNotchGeometry.topSafeClearance(for: builtIn)
        #expect(clearance >= 38.0)
    }

    // MARK: - P3-1..P3-4: 27-Provider Catalog, Streaming Chat, Arbiter, Multi-Space, 4-Pane Junction

    @Test("P3-1..P3-4: ModelsDevCatalog (27 providers), AIStagingChatSession, ForegroundCommandArbiter, NativeSpace multi-space, and 4-pane BSP junction")
    @MainActor
    func p3AdvancedCapabilities() {
        // P3-1: 28 providers (including MiniMax dual-region)
        #expect(ModelsDevCatalog.providers.count == 28)
        #expect(ModelsDevCatalog.provider(id: "anthropic") != nil)
        #expect(ModelsDevCatalog.provider(id: "minimax") != nil)
        #expect(ModelsDevCatalog.provider(id: "deepseek") != nil)
        #expect(ModelsDevCatalog.provider(id: "ollama")?.isLocal == true)

        // P3-1: Streaming multi-turn session
        let session = AIStagingChatSession(systemPrompt: "Organize macOS Stages.")
        _ = session.appendUserMessage("Group Xcode and Kitty together")
        let streamID = session.beginAssistantStream()
        session.appendStreamDelta("Creating Coding stage", messageID: streamID)
        session.appendStreamDelta(" in Bento mode.", messageID: streamID)
        session.finishAssistantStream(messageID: streamID)
        #expect(session.messages.count == 3)
        #expect(session.messages.last?.content == "Creating Coding stage in Bento mode.")
        #expect(session.messages.last?.isStreaming == false)

        // P3-1: AppGroupStore
        let groupStore = AppGroupStore()
        #expect(groupStore.groups(containingBundleIdentifier: "net.kovidgoyal.kitty").first?.name == "Coding")

        // P3-2: ForegroundCommandArbiter
        let arbiter = ForegroundCommandArbiter()
        var dismissedSwitcher = false
        arbiter.register(surface: .switcher) { dismissedSwitcher = true }
        arbiter.activate(.switcher)
        #expect(arbiter.activeSurface == .switcher)
        arbiter.activate(.snapWheel)
        #expect(dismissedSwitcher == true)
        #expect(arbiter.activeSurface == .snapWheel)

        // P3-3: ActivationPolicyCoordinator & InputResponsivenessMonitor
        var appliedPolicies: [NSApplication.ActivationPolicy] = []
        let policyCoord = ActivationPolicyCoordinator { appliedPolicies.append($0) }
        policyCoord.acquireRegularPolicy(token: "settings")
        policyCoord.acquireRegularPolicy(token: "onboarding")
        policyCoord.releaseRegularPolicy(token: "settings")
        #expect(policyCoord.currentPolicy == .regular)
        policyCoord.releaseRegularPolicy(token: "onboarding")
        #expect(policyCoord.currentPolicy == .accessory)
        #expect(appliedPolicies == [.regular, .accessory])

        let respMon = InputResponsivenessMonitor(degradedThresholdSeconds: 0.2)
        let okSample = respMon.recordSample(latencySeconds: 0.02, now: 10)
        let slowSample = respMon.recordSample(latencySeconds: 0.35, now: 15)
        #expect(okSample.isDegraded == false)
        #expect(slowSample.isDegraded == true)
        #expect(respMon.degradedCount == 1)

        // P3-4: 4-pane BSP junction detection
        let vLine = TileSplitHandle(
            splitID: UUID(),
            axis: .horizontal,
            ratio: 0.5,
            containerFrame: CGRect(x: 0, y: 0, width: 1000, height: 800),
            dividerFrame: CGRect(x: 496, y: 0, width: 8, height: 800),
            firstFrame: CGRect(x: 0, y: 0, width: 496, height: 800),
            secondFrame: CGRect(x: 504, y: 0, width: 496, height: 800)
        )
        let hLine = TileSplitHandle(
            splitID: UUID(),
            axis: .vertical,
            ratio: 0.5,
            containerFrame: CGRect(x: 0, y: 0, width: 1000, height: 800),
            dividerFrame: CGRect(x: 0, y: 396, width: 1000, height: 8),
            firstFrame: CGRect(x: 0, y: 0, width: 1000, height: 396),
            secondFrame: CGRect(x: 0, y: 404, width: 1000, height: 396)
        )
        let junctions = BSPResizeOverlayController.detectFourPaneJunctions(
            from: [vLine, hLine],
            primaryDisplayHeight: 1080
        )
        #expect(junctions.count == 1)
        #expect(abs(junctions[0].intersectionCGPoint.x - 500) <= 1.0)
        #expect(abs(junctions[0].intersectionCGPoint.y - 400) <= 1.0)

        // P3-4: BSPResizeOverlayController.showHandles creates & cleans up live 4-pane junction panels
        let resizeController = BSPResizeOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        resizeController.showHandles([vLine, hLine], primaryDisplayHeight: 1080)
        #expect(resizeController.activeJunctionPanels.count == 1)
        #expect(resizeController.activeJunctionModels.count == 1)
        resizeController.dismiss()
        #expect(resizeController.activeJunctionPanels.isEmpty)
        #expect(resizeController.activeJunctionModels.isEmpty)
    }

    // MARK: - Skeptical Review Regression Fixes

    @Test("Review Fix: LiveSwitcherInputMonitor.translateKeyCode works off-main-thread without deadlock and preserves shifted characters")
    func reviewFixSwitcherTranslateKeyCodeOffMainAndShifted() async {
        // Warm cache on main thread, then invoke off-main-thread simulating EventTapThread
        await MainActor.run {
            LiveUCKeyTranslator.warmKeyboardLayoutCache()
        }
        let results = await Task.detached(priority: .userInitiated) {
            let lower = LiveSwitcherInputMonitor.translateKeyCode(0, modifiers: []) // 'a'
            let upper = LiveSwitcherInputMonitor.translateKeyCode(0, modifiers: [.shift]) // 'A'
            return (lower, upper)
        }.value
        #expect(results.0 == .character("a"))
        #expect(results.1 == .character("A"))
    }

    @Test("Review Fix: SnapWheelController evaluates custom triggers (blockDefaultClick) and renders Classic without HUD glass shadow")
    @MainActor
    func reviewFixSnapWheelCustomTriggersAndClassicPanel() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        // Custom mouse trigger with blockDefaultClick: true -> .consume
        var cfg = harness.container.snapWheelConfigStore.configuration
        cfg.middleClickTriggerEnabled = false
        cfg.ctrlOptRightClickTriggerEnabled = false
        cfg.triggers = [
            SnapWheelTriggerSpec(kind: .extraMouseButton, buttonNumber: 3, modifiers: [.option], blockDefaultClick: true)
        ]
        try harness.container.snapWheelConfigStore.update(cfg, persist: false)
        harness.container.snapWheelController.syncEventTapMirror()

        let matching = EventTapEventSnapshot(kind: .otherMouseDown, modifiers: [.option], buttonNumber: 3)
        #expect(harness.container.snapWheelController.handleEventTapSnapshot(matching) == .consume)

        // With blockDefaultClick: false -> .passThrough
        cfg.triggers = [
            SnapWheelTriggerSpec(kind: .extraMouseButton, buttonNumber: 3, modifiers: [.option], blockDefaultClick: false)
        ]
        try harness.container.snapWheelConfigStore.update(cfg, persist: false)
        harness.container.snapWheelController.syncEventTapMirror()
        #expect(harness.container.snapWheelController.handleEventTapSnapshot(matching) == .passThrough)

        // Classic style -> clear glassStyle & no HUD shadow
        cfg.stylePreset = .classic
        try harness.container.snapWheelConfigStore.update(cfg, persist: false)
        #expect(harness.container.snapWheelController.show() == true)
        let classicPanel = try #require(harness.container.snapWheelController.activePanel)
        #expect(classicPanel.glassView.glassStyle == .clear)
        #expect(classicPanel.hasShadow == false)
        harness.container.snapWheelController.dismiss()
    }

    @Test("Review Fix: ForegroundCommandArbiter dismisses Switcher when SnapWheel opens and vice versa")
    @MainActor
    func reviewFixForegroundCommandArbiterMutualExclusion() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        #expect(harness.container.switcherController.show(scope: .allWindows, interactive: false) == true)
        #expect(harness.container.switcherController.isShowing == true)

        #expect(harness.container.snapWheelController.show() == true)
        #expect(harness.container.snapWheelController.isShowing == true)
        #expect(harness.container.switcherController.isShowing == false)

        harness.container.snapWheelController.dismiss()
    }

    @Test("Review Fix: stageScopedAppWindows filters Cmd+` to active Stage and stageSwitchOnSend follows moved windows")
    @MainActor
    func reviewFixStageScopedCmdBacktickAndSwitchOnSend() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let w1 = WindowID(9101)
        let w2 = WindowID(9102)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 910, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 910, title: "Docs https://docs.swift.org", frame: CGRect(x: 40, y: 60, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 910, title: "Mail", frame: CGRect(x: 100, y: 80, width: 700, height: 500))
        ], for: 910)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()
        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage 2", switchToNewStage: false)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stage2.id)

        // Stage-scoped Cmd+` includes only Stage 1's Safari window w1
        harness.container.switcherController.stageScopedAppWindows = true
        #expect(harness.container.switcherController.show(scope: .appWindows(bundleIdentifier: "com.apple.Safari", pid: 910)) == true)
        #expect(harness.container.switcherController.flattenedItems.map(\.windowID) == [w1])
        harness.container.switcherController.dismiss()

        // AIStagingSnapshot populates contentURL from embedded URL and strips it when redacted
        let snapUnredacted = harness.container.aiStagingManager.captureSnapshot()
        #expect(snapUnredacted.window(for: w1)?.contentURL == "https://docs.swift.org")
        harness.container.aiStagingManager.privacyOptions.redactWindowTitles = true
        let snapRedacted = harness.container.aiStagingManager.captureSnapshot()
        #expect(snapRedacted.window(for: w1)?.contentURL == nil)

        // stageSwitchOnSend = true switches active Stage when sending window to next Stage
        harness.container.preferencesStore.stageSwitchOnSend = true
        await harness.container.dispatchShortcutAction(.moveFocusedWindowToNextStage)
        #expect(harness.container.stageManager.activeStageID == stage2.id)
    }

    @Test("Review Fix: PresetPaneTabOverlay.setDropHighlight preserves isZoomed and bottom placement")
    @MainActor
    func reviewFixPresetPaneTabOverlayPreservesZoomAndPlacement() {
        let controller = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        controller.tabBarPlacement = .bottom
        let paneID = UUID()
        controller.zoomedPaneID = paneID
        let runtime = BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: [WindowID(1)], activeTabIndex: 0)
        let pane = BentoSolvedPane(
            id: paneID,
            frame: CGRect(x: 0, y: 25, width: 800, height: 600),
            tabBarFrame: CGRect(x: 0, y: 25, width: 800, height: 30),
            contentFrame: CGRect(x: 0, y: 55, width: 800, height: 570),
            runtime: runtime,
            activeWindowID: WindowID(1),
            inactiveWindowIDs: []
        )
        let layout = BentoSolvedLayout(presetID: UUID(), isLockedStructure: false, panes: [pane], splitHandles: [], windowMutations: [])
        controller.show(layout: layout, primaryDisplayHeight: 900)
        controller.setDropHighlight(.mergeTab, forPane: paneID)
        #expect(controller.activeModels[paneID]?.isZoomed == true)
        #expect(controller.activeModels[paneID]?.placement == .bottom)
        #expect(controller.activeModels[paneID]?.dropHighlight == .mergeTab)
        controller.dismiss()
    }

    @Test("Round 2 Fix: SnapWheelTriggerSpec.titleBarOnly enforces cached title-bar hit region off-main-thread with occlusion & minimized gating")
    @MainActor
    func round2FixSnapWheelTitleBarOnlyEnforcement() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let backWindowID = WindowID(9201)
        let frontWindowID = WindowID(9202)
        let minimizedWindowID = WindowID(9203)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 920, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            // Back window: frame (100, 100, 500, 400), titlebar y in [100, 138]
            AXWindowSnapshot(windowID: backWindowID, pid: 920, title: "Back", frame: CGRect(x: 100, y: 100, width: 500, height: 400), isMain: false, isFocused: false),
            // Front focused window: frame (300, 40, 400, 300), titlebar y in [40, 78]; its body covers backWindow's titlebar for x in [300, 600]
            AXWindowSnapshot(windowID: frontWindowID, pid: 920, title: "Front", frame: CGRect(x: 300, y: 40, width: 400, height: 300), isMain: true, isFocused: true),
            // Minimized window: frame (800, 100, 300, 200)
            AXWindowSnapshot(windowID: minimizedWindowID, pid: 920, title: "Hidden", frame: CGRect(x: 800, y: 100, width: 300, height: 200), isMinimized: true)
        ], for: 920)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        var cfg = harness.container.snapWheelConfigStore.configuration
        cfg.middleClickTriggerEnabled = true
        cfg.ctrlOptRightClickTriggerEnabled = false
        cfg.triggers = [
            SnapWheelTriggerSpec(kind: .extraMouseButton, buttonNumber: 3, modifiers: [], titleBarOnly: true, blockDefaultClick: true),
            SnapWheelTriggerSpec(kind: .middleMouse, buttonNumber: 2, modifiers: [], titleBarOnly: true, blockDefaultClick: true)
        ]
        try harness.container.snapWheelConfigStore.update(cfg, persist: false)
        harness.container.snapWheelController.syncEventTapMirror()

        let controller = harness.container.snapWheelController

        // 1. All negative cases (occluded title bar, window body, empty desktop, minimized window,
        // and custom middleMouse(titleBarOnly: true) in window body) must return .passThrough
        // off-main-thread without triggering SnapWheel.
        let negativeResults = await Task.detached(priority: .userInitiated) {
            let inFrontBodyCoveringBackTitleBar = controller.handleEventTapSnapshot(
                EventTapEventSnapshot(kind: .otherMouseDown, mouseLocation: CGPoint(x: 350, y: 118), buttonNumber: 3)
            )
            let inBackBodyBelowTitleBar = controller.handleEventTapSnapshot(
                EventTapEventSnapshot(kind: .otherMouseDown, mouseLocation: CGPoint(x: 180, y: 260), buttonNumber: 3)
            )
            let onEmptyDesktop = controller.handleEventTapSnapshot(
                EventTapEventSnapshot(kind: .otherMouseDown, mouseLocation: CGPoint(x: 20, y: 20), buttonNumber: 3)
            )
            let onMinimizedTitleBar = controller.handleEventTapSnapshot(
                EventTapEventSnapshot(kind: .otherMouseDown, mouseLocation: CGPoint(x: 900, y: 115), buttonNumber: 3)
            )
            // Custom middleMouse(titleBarOnly: true) outside titlebar must NOT fall through to built-in middleClick
            let middleClickInBody = controller.handleEventTapSnapshot(
                EventTapEventSnapshot(kind: .otherMouseDown, mouseLocation: CGPoint(x: 180, y: 260), buttonNumber: 2)
            )
            return (
                inFrontBodyCoveringBackTitleBar,
                inBackBodyBelowTitleBar,
                onEmptyDesktop,
                onMinimizedTitleBar,
                middleClickInBody
            )
        }.value

        #expect(negativeResults.0 == .passThrough)
        #expect(negativeResults.1 == .passThrough)
        #expect(negativeResults.2 == .passThrough)
        #expect(negativeResults.3 == .passThrough)
        #expect(negativeResults.4 == .passThrough)
        try? await Task.sleep(for: .milliseconds(25))
        #expect(controller.isShowing == false)

        // 2. Positive cases: inside front title bar, inside exposed back title bar, and middle-click in title bar.
        // Dismiss between each so `state.isShowing` is deterministically false before each EventTap evaluation.
        let inFrontTitleBar = await Task.detached(priority: .userInitiated) {
            controller.handleEventTapSnapshot(
                EventTapEventSnapshot(kind: .otherMouseDown, mouseLocation: CGPoint(x: 450, y: 58), buttonNumber: 3)
            )
        }.value
        #expect(inFrontTitleBar == .consume)
        try? await Task.sleep(for: .milliseconds(25))
        #expect(controller.isShowing == true)
        controller.dismiss()

        let inBackExposedTitleBar = await Task.detached(priority: .userInitiated) {
            controller.handleEventTapSnapshot(
                EventTapEventSnapshot(kind: .otherMouseDown, mouseLocation: CGPoint(x: 180, y: 118), buttonNumber: 3)
            )
        }.value
        #expect(inBackExposedTitleBar == .consume)
        try? await Task.sleep(for: .milliseconds(25))
        #expect(controller.isShowing == true)
        controller.dismiss()

        let middleClickInTitleBar = await Task.detached(priority: .userInitiated) {
            controller.handleEventTapSnapshot(
                EventTapEventSnapshot(kind: .otherMouseDown, mouseLocation: CGPoint(x: 450, y: 58), buttonNumber: 2)
            )
        }.value
        #expect(middleClickInTitleBar == .consume)
        try? await Task.sleep(for: .milliseconds(25))
        #expect(controller.isShowing == true)
        controller.dismiss()

        // 3. With titleBarOnly == false, clicks on empty desktop still match and consume
        cfg.triggers = [
            SnapWheelTriggerSpec(kind: .extraMouseButton, buttonNumber: 3, modifiers: [], titleBarOnly: false, blockDefaultClick: true)
        ]
        try harness.container.snapWheelConfigStore.update(cfg, persist: false)
        controller.syncEventTapMirror()
        let anywhereResult = await Task.detached(priority: .userInitiated) {
            controller.handleEventTapSnapshot(
                EventTapEventSnapshot(kind: .otherMouseDown, mouseLocation: CGPoint(x: 20, y: 20), buttonNumber: 3)
            )
        }.value
        #expect(anywhereResult == .consume)
        try? await Task.sleep(for: .milliseconds(25))
        #expect(controller.isShowing == true)
        controller.dismiss()
    }

    @Test("Round 2 Fix: AXDocument propagates through AXWindowSnapshot -> TrackedWindow -> AIStagingSnapshot and respects redaction")
    @MainActor
    func round2FixAXDocumentPropagationAndRedaction() async throws {
        // 1. LiveAXClient.normalizeDocumentAttributeValue handles String, URL, POSIX paths, whitespace, and invalid values
        #expect(LiveAXClient.normalizeDocumentAttributeValue("  file:///Users/alice/spec.md \n") == "file:///Users/alice/spec.md")
        #expect(LiveAXClient.normalizeDocumentAttributeValue(URL(fileURLWithPath: "/tmp/demo.txt")) == "file:///tmp/demo.txt")
        #expect(LiveAXClient.normalizeDocumentAttributeValue("/Users/alice/My Project/spec.md") == "file:///Users/alice/My%20Project/spec.md")
        let expandedTilde = LiveAXClient.normalizeDocumentAttributeValue("~/spec.md")
        #expect(expandedTilde?.hasPrefix("file://") == true)
        #expect(expandedTilde?.hasSuffix("/spec.md") == true)
        #expect(LiveAXClient.normalizeDocumentAttributeValue("   ") == nil)
        #expect(LiveAXClient.normalizeDocumentAttributeValue(nil) == nil)
        #expect(LiveAXClient.normalizeDocumentAttributeValue(42) == nil)

        // 2. End-to-end propagation AXWindowSnapshot -> TrackedWindow -> AIStagingSnapshot
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let docWindowID = WindowID(9301)
        let plainWindowID = WindowID(9302)
        let expectedDocURL = "file:///Users/alice/Projects/OpenStage/README.md"

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 930, bundleIdentifier: "com.apple.dt.Xcode", localizedName: "Xcode", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: docWindowID,
                pid: 930,
                title: "README.md — OpenStage",
                frame: CGRect(x: 60, y: 60, width: 900, height: 650),
                isMain: true,
                isFocused: true,
                documentURL: expectedDocURL
            ),
            AXWindowSnapshot(
                windowID: plainWindowID,
                pid: 930,
                title: "Welcome to Xcode",
                frame: CGRect(x: 120, y: 120, width: 700, height: 500),
                documentURL: nil
            )
        ], for: 930)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        let trackedDoc = try #require(harness.container.windowTracker.window(for: docWindowID))
        #expect(trackedDoc.documentURL == expectedDocURL)
        let trackedPlain = try #require(harness.container.windowTracker.window(for: plainWindowID))
        #expect(trackedPlain.documentURL == nil)

        // Direct AIStagingSnapshotCollector capture (without custom urlContextProvider) propagates TrackedWindow.documentURL
        let directSnapshot = AIStagingSnapshotCollector.capture(
            stageManager: harness.container.stageManager,
            windowTracker: harness.container.windowTracker,
            topologyProvider: harness.container.monitorManager,
            presetStore: harness.container.tabbedPresetStore,
            behaviorRules: harness.container.windowBehaviorRules
        )
        #expect(directSnapshot.window(for: docWindowID)?.documentURL == expectedDocURL)
        #expect(directSnapshot.window(for: plainWindowID)?.documentURL == nil)

        // Whitespace-only urlContextProvider result falls back to TrackedWindow.documentURL
        let fallbackSnapshot = AIStagingSnapshotCollector.capture(
            stageManager: harness.container.stageManager,
            windowTracker: harness.container.windowTracker,
            topologyProvider: harness.container.monitorManager,
            presetStore: harness.container.tabbedPresetStore,
            behaviorRules: harness.container.windowBehaviorRules,
            urlContextProvider: { _ in ("   ", "   ") }
        )
        #expect(fallbackSnapshot.window(for: docWindowID)?.documentURL == expectedDocURL)

        // Updating AXDocument on an existing window propagates through WindowTracker refresh without staleness
        let updatedDocURL = "file:///Users/alice/Projects/OpenStage/CHANGELOG.md"
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: docWindowID,
                pid: 930,
                title: "CHANGELOG.md — OpenStage",
                frame: CGRect(x: 60, y: 60, width: 900, height: 650),
                isMain: true,
                isFocused: true,
                documentURL: updatedDocURL
            ),
            AXWindowSnapshot(
                windowID: plainWindowID,
                pid: 930,
                title: "Welcome to Xcode",
                frame: CGRect(x: 120, y: 120, width: 700, height: 500),
                documentURL: nil
            )
        ], for: 930)
        await harness.container.windowTracker.refreshAll()
        #expect(harness.container.windowTracker.window(for: docWindowID)?.documentURL == updatedDocURL)

        // AIStagingManager capture (using AppContainer's urlContextProvider) also propagates updated documentURL
        harness.container.aiStagingManager.privacyOptions.redactWindowTitles = false
        let managerSnapshot = harness.container.aiStagingManager.captureSnapshot()
        #expect(managerSnapshot.window(for: docWindowID)?.documentURL == updatedDocURL)

        // Redaction strips documentURL strictly in both manager and collector
        harness.container.aiStagingManager.privacyOptions.redactWindowTitles = true
        let redactedManagerSnapshot = harness.container.aiStagingManager.captureSnapshot()
        #expect(redactedManagerSnapshot.window(for: docWindowID)?.documentURL == nil)

        let redactedDirectSnapshot = AIStagingSnapshotCollector.capture(
            stageManager: harness.container.stageManager,
            windowTracker: harness.container.windowTracker,
            topologyProvider: harness.container.monitorManager,
            presetStore: harness.container.tabbedPresetStore,
            behaviorRules: harness.container.windowBehaviorRules,
            options: AIStagingPrivacyOptions(redactWindowTitles: true)
        )
        #expect(redactedDirectSnapshot.window(for: docWindowID)?.documentURL == nil)
    }

    @Test("Round 2 Review Fix: Settings trigger edits auto-sync EventTapMirrorState and extra mouse buttons release cleanly in hold mode")
    @MainActor
    func round2ReviewAutoSyncSettingsTriggersAndExtraMouseHoldMode() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wid = WindowID(9401)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 940, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: 940, title: "Scratch", frame: CGRect(x: 200, y: 100, width: 500, height: 400), isMain: true, isFocused: true)
        ], for: 940)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        // Mutate triggers + hold mode strictly through SettingsViewModel WITHOUT manually calling syncEventTapMirror().
        harness.container.settingsViewModel.updateSnapWheelSettings(
            middleClickEnabled: false,
            ctrlOptRightClickEnabled: false,
            triggerMode: .hold,
            triggers: [
                SnapWheelTriggerSpec(kind: .extraMouseButton, buttonNumber: 3, modifiers: [], titleBarOnly: true, blockDefaultClick: true)
            ]
        )

        let controller = harness.container.snapWheelController

        // Click outside title bar -> passThrough immediately (mirror was auto-synced by SnapWheelConfigStore)
        let outsideResult = await Task.detached(priority: .userInitiated) {
            controller.handleEventTapSnapshot(
                EventTapEventSnapshot(kind: .otherMouseDown, mouseLocation: CGPoint(x: 300, y: 260), buttonNumber: 3)
            )
        }.value
        #expect(outsideResult == .passThrough)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(controller.isShowing == false)

        // Click inside title bar -> consume, open in hold mode with .extraMouse(buttonNumber: 3)
        let insideResult = await Task.detached(priority: .userInitiated) {
            controller.handleEventTapSnapshot(
                EventTapEventSnapshot(kind: .otherMouseDown, mouseLocation: CGPoint(x: 300, y: 118), buttonNumber: 3)
            )
        }.value
        #expect(insideResult == .consume)
        try? await Task.sleep(for: .milliseconds(25))
        #expect(controller.isShowing == true)
        #expect(controller.activeHoldSource == .extraMouse(buttonNumber: 3))

        // Unrelated extra mouse button release (button 4) passes through without closing wheel
        let wrongButtonUp = await Task.detached(priority: .userInitiated) {
            controller.handleEventTapSnapshot(
                EventTapEventSnapshot(kind: .otherMouseUp, mouseLocation: CGPoint(x: 300, y: 118), buttonNumber: 4)
            )
        }.value
        #expect(wrongButtonUp == .passThrough)
        #expect(controller.isShowing == true)

        // Releasing button 3 consumes and dismisses/commits cleanly in hold mode
        let releaseResult = await Task.detached(priority: .userInitiated) {
            controller.handleEventTapSnapshot(
                EventTapEventSnapshot(kind: .otherMouseUp, mouseLocation: CGPoint(x: 300, y: 118), buttonNumber: 3)
            )
        }.value
        #expect(releaseResult == .consume)
        try? await Task.sleep(for: .milliseconds(25))
        #expect(controller.isShowing == false)
    }

    @Test("Round 2 Review Fix: Inactive-stage & stashed windows are excluded from SnapWheel titleBarOnly hit-testing")
    @MainActor
    func round2ReviewInactiveStageAndStashedWindowsExcludedFromTitleBarOnly() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let stage1WindowID = WindowID(9501)
        let stage2WindowID = WindowID(9502)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 950, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            // Stage 1 window covers (100..700, 100..500); its body would overlap Stage 2 window's titlebar at y=160..198
            AXWindowSnapshot(windowID: stage1WindowID, pid: 950, title: "Stage1Doc", frame: CGRect(x: 100, y: 100, width: 600, height: 400), isMain: true, isFocused: true),
            // Stage 2 window sits at (250..750, 160..510), titlebar y in [160, 198]
            AXWindowSnapshot(windowID: stage2WindowID, pid: 950, title: "Stage2Doc", frame: CGRect(x: 250, y: 160, width: 500, height: 350), isMain: false, isFocused: false)
        ], for: 950)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage 2", switchToNewStage: false)
        _ = try await harness.container.stageManager.assignWindow(stage1WindowID, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(stage2WindowID, toStageID: stage2.id)

        harness.container.settingsViewModel.updateSnapWheelSettings(
            middleClickEnabled: false,
            ctrlOptRightClickEnabled: false,
            triggers: [
                SnapWheelTriggerSpec(kind: .extraMouseButton, buttonNumber: 3, modifiers: [], titleBarOnly: true, blockDefaultClick: true)
            ]
        )

        // Switch to Stage 2: Stage 1's window stays tracked (e.g. alpha-0 stashed) but is no longer visible.
        _ = try await harness.container.stageManager.switchToStage(stage2.id)

        let controller = harness.container.snapWheelController
        let hitTester = harness.container.windowHitTester

        // Clicking Stage 1's hidden titlebar (150, 115) must NOT trigger SnapWheel or hit-test Stage 1's window
        #expect(hitTester.windowCandidate(at: CGPoint(x: 150, y: 115)) == nil)
        let onHiddenStage1TitleBar = await Task.detached(priority: .userInitiated) {
            controller.handleEventTapSnapshot(
                EventTapEventSnapshot(kind: .otherMouseDown, mouseLocation: CGPoint(x: 150, y: 115), buttonNumber: 3)
            )
        }.value
        #expect(onHiddenStage1TitleBar == .passThrough)

        // Clicking Stage 2's visible titlebar (350, 175) must NOT be occluded by hidden Stage 1's body
        #expect(hitTester.windowCandidate(at: CGPoint(x: 350, y: 175))?.windowID == stage2WindowID.rawValue)
        let onActiveStage2TitleBar = await Task.detached(priority: .userInitiated) {
            controller.handleEventTapSnapshot(
                EventTapEventSnapshot(kind: .otherMouseDown, mouseLocation: CGPoint(x: 350, y: 175), buttonNumber: 3)
            )
        }.value
        #expect(onActiveStage2TitleBar == .consume)
        try? await Task.sleep(for: .milliseconds(25))
        #expect(controller.isShowing == true)
        controller.dismiss()
    }

    // MARK: - User Feedback #1-#6 Regressions

    @Test("Feedback #1: RawTrackpadGestureMonitor recovers from dropped lift / wake reset and fires 4-finger tap")
    func feedback1MultitouchRecoveryAfterGapAndWake() throws {
        let frameProvider = FakeMultitouchFrameProvider()
        let dispatcher = RecordingActionDispatcher()
        let monitor = RawTrackpadGestureMonitor(
            frameProvider: frameProvider,
            actionDispatcher: dispatcher,
            bindings: [
                TrackpadGestureBinding(gesture: .fourFingerTap, action: .showSnapWheel)
            ]
        )
        try monitor.start()

        // First tap lands and lifts -> fires .fourFingerTap
        frameProvider.emit(MultitouchFrame(timestamp: 10.0, contacts: [
            MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: 0.2, y: 0.5)),
            MultitouchContact(id: 2, phase: .touching, normalizedPosition: CGPoint(x: 0.4, y: 0.5)),
            MultitouchContact(id: 3, phase: .touching, normalizedPosition: CGPoint(x: 0.6, y: 0.5)),
            MultitouchContact(id: 4, phase: .touching, normalizedPosition: CGPoint(x: 0.8, y: 0.5))
        ]))
        frameProvider.emit(MultitouchFrame(timestamp: 10.09, contacts: []))
        #expect(dispatcher.dispatchedActions == [.showSnapWheel])

        // Simulate sleep/wake or dropped lift lock followed by >1.25s idle gap & fresh 4-finger tap
        frameProvider.emit(MultitouchFrame(timestamp: 10.20, contacts: [
            MultitouchContact(id: 10, phase: .touching, normalizedPosition: CGPoint(x: 0.25, y: 0.5))
        ]))
        monitor.resetTransientState()

        frameProvider.emit(MultitouchFrame(timestamp: 14.0, contacts: [
            MultitouchContact(id: 21, phase: .touching, normalizedPosition: CGPoint(x: 0.2, y: 0.5)),
            MultitouchContact(id: 22, phase: .touching, normalizedPosition: CGPoint(x: 0.4, y: 0.5)),
            MultitouchContact(id: 23, phase: .touching, normalizedPosition: CGPoint(x: 0.6, y: 0.5)),
            MultitouchContact(id: 24, phase: .touching, normalizedPosition: CGPoint(x: 0.8, y: 0.5))
        ]))
        frameProvider.emit(MultitouchFrame(timestamp: 14.12, contacts: []))
        #expect(dispatcher.dispatchedActions == [.showSnapWheel, .showSnapWheel])
        monitor.stop()
    }

    @Test("Feedback #2: Native fullscreen windows are excluded from Stage ownership and do not switch Stages on activation")
    @MainActor
    func feedback2FullscreenDetachedAndActivationIgnored() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wechatWin = WindowID(9601)
        let chromeFullWin = WindowID(9602)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 960, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 961, bundleIdentifier: "com.google.Chrome", localizedName: "Chrome", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wechatWin, pid: 960, title: "WeChat", frame: CGRect(x: 100, y: 100, width: 700, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: chromeFullWin, pid: 961, title: "Chrome Fullscreen", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isMain: true, isFocused: false, isFullscreen: true)
        ], for: 960)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: chromeFullWin, pid: 961, title: "Chrome Fullscreen", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isMain: true, isFocused: false, isFullscreen: true)
        ], for: 961)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wechatWin, pid: 960, title: "WeChat", frame: CGRect(x: 100, y: 100, width: 700, height: 600), isMain: true, isFocused: true)
        ], for: 960)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.activeStageID)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage 2", switchToNewStage: true)
        #expect(harness.container.stageManager.activeStageID == stage2.id)

        // Fullscreen Chrome should not belong to any exclusive Stage
        #expect(harness.container.stageManager.stageContaining(windowID: chromeFullWin) == nil)
        #expect(harness.container.stageManager.stage(for: stage1)?.windows.contains(chromeFullWin) == false)

        // Activating Chrome (fullscreen) while in Stage 2 must NOT pull Stage 1 back active
        await harness.container.handleApplicationActivated(pid: 961)
        #expect(harness.container.stageManager.activeStageID == stage2.id)
    }

    @Test("Feedback #3: Switcher hover locks Keep-Open, moves focus selection, and tracks keyboard generation separately")
    @MainActor
    func feedback3SwitcherPointerHoverLocksKeepOpenAndMovesSelection() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let w1 = WindowID(9651)
        let w2 = WindowID(9652)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 965, bundleIdentifier: "com.example.alpha", localizedName: "Alpha", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 966, bundleIdentifier: "com.example.beta", localizedName: "Beta", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 965, title: "Doc 1", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: 965)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: 966, title: "Doc 2", frame: CGRect(x: 150, y: 150, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: 966)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        let controller = harness.container.switcherController
        controller.setLayoutMode(.listPreview)
        #expect(controller.show(scope: .allWindows, interactive: false) == true)
        #expect(controller.isKeepOpenPinned == false)
        let initialKbdGen = controller.viewModel.keyboardSelectionGeneration

        // Move mouse across panel bounds (>3pt delta) -> auto Keep-Open engaged without touching keyboardSelectionGeneration
        let targetPoint = controller.activePanel.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
            ?? CGPoint(x: 20, y: 20)
        controller.handlePointerMoved(globalAppKitPoint: targetPoint)
        controller.handlePointerMoved(globalAppKitPoint: CGPoint(x: targetPoint.x + 12, y: targetPoint.y + 4))
        #expect(controller.isKeepOpenPinned == true)
        #expect(controller.viewModel.isInteractiveMode == true)

        controller.selectWindowFromHover(w2)
        #expect(controller.selectedWindowID == w2)
        #expect(controller.viewModel.keyboardSelectionGeneration == initialKbdGen)

        controller.stepSelection(delta: -1)
        #expect(controller.selectedWindowID == w1)
        #expect(controller.viewModel.keyboardSelectionGeneration == initialKbdGen + 1)
        controller.teardown()
    }

    @Test("Feedback #4: Tabbed layout supports intra-pane tab drag reorder, cross-pane drop merge, and multi-level BSP splits")
    @MainActor
    func feedback4TabbedDragReorderCrossPaneAndTreeSplit() throws {
        let solver = BentoLayoutSolver()
        let paneA = UUID()
        let paneB = UUID()
        var preset = BentoPreset(
            name: "BSP Custom",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                id: UUID(),
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: paneA, title: "Left", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: paneB, title: "Right", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        var states = solver.initialPaneStates(for: preset)
        let w1 = WindowID(8101)
        let w2 = WindowID(8102)
        try solver.mergeTab(w1, fromPane: nil, intoPane: paneA, activate: true, preset: preset, paneStates: &states)
        try solver.mergeTab(w2, fromPane: nil, intoPane: paneA, activate: true, preset: preset, paneStates: &states)
        #expect(states[paneA]?.windowIDs == [w1, w2])

        // Recursive binary tree split on Left pane (Left -> Top-Left / Bottom-Left) -> 3 panes total
        let paneA2 = try solver.splitPane(targetPaneID: paneA, axis: .vertical, ratio: 0.5, newPaneTitle: "Bottom-Left", in: &preset, paneStates: &states)
        #expect(preset.rootNode.paneCount == 3)
        #expect(preset.rootNode.allPaneIDs.contains(paneA2))

        // Overlay controller drag reorder within paneA & cross-pane merge into paneB
        let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        let solved = solver.solve(
            preset: preset,
            in: CGRect(x: 0, y: 0, width: 1200, height: 800),
            gap: 8,
            paneStates: states,
            tabBarHeight: 32,
            reserveTabBarSpace: true
        )
        overlay.show(
            layout: solved,
            windowTitles: [w1: "One", w2: "Two"],
            windowBundleIDs: [:],
            primaryDisplayHeight: 1080
        )

        var reorderedArgs: (UUID, WindowID, Int)?
        overlay.onReorderTab = { p, w, idx in reorderedArgs = (p, w, idx) }
        var mergedArgs: (WindowID, UUID?, UUID)?
        overlay.onMergeDrop = { w, src, dst in mergedArgs = (w, src, dst) }

        let cgCenterA = CGPoint(x: 200, y: 150)
        let appKitA = CGPoint(x: cgCenterA.x, y: 1080 - cgCenterA.y)
        overlay.handleTabDragEnded(
            sourcePaneID: paneA,
            windowID: w1,
            sourceIndex: 0,
            translation: CGSize(width: 90, height: 0),
            globalAppKitPoint: appKitA,
            optionPressed: false
        )
        #expect(reorderedArgs?.0 == paneA && reorderedArgs?.1 == w1 && reorderedArgs?.2 == 1)

        try solver.reorderTab(w1, toIndex: 1, inPane: paneA, paneStates: &states)
        #expect(states[paneA]?.windowIDs == [w2, w1])

        let cgCenterB = CGPoint(x: 900, y: 400)
        let appKitB = CGPoint(x: cgCenterB.x, y: 1080 - cgCenterB.y)
        overlay.handleTabDragEnded(
            sourcePaneID: paneA,
            windowID: w1,
            sourceIndex: 1,
            translation: CGSize(width: 700, height: 0),
            globalAppKitPoint: appKitB,
            optionPressed: false
        )
        #expect(mergedArgs?.0 == w1 && mergedArgs?.1 == paneA && mergedArgs?.2 == paneB)
        overlay.dismiss()
    }

    @Test("Feedback #5: Quit restores stashed windows cleanly and relaunch re-isolates inactive Stages and saved Bento panes")
    @MainActor
    func feedback5QuitRestoreAndRelaunchIsolationAndLayout() async throws {
        let harness1 = M8AppTestHarness()
        defer { harness1.cleanup() }

        let w1 = WindowID(9701)
        let w2 = WindowID(9702)
        harness1.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 970, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 971, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true, isActive: false)
        ])
        harness1.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 970, title: "Safari", frame: CGRect(x: 50, y: 60, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: 970)
        harness1.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: 971, title: "Terminal", frame: CGRect(x: 150, y: 80, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: 971)

        await harness1.container.start()
        await harness1.container.windowTracker.refreshAll()
        let stage1ID = try #require(harness1.container.stageManager.activeStageID)
        let stage2 = try await harness1.container.stageManager.createStage(name: "Stage 2", switchToNewStage: false)
        _ = try await harness1.container.stageManager.assignWindow(w1, toStageID: stage1ID)
        _ = try await harness1.container.stageManager.assignWindow(w2, toStageID: stage2.id)
        await harness1.container.dispatchShortcutAction(.setModeTabbedLayout)

        // Switching Stage 1 -> Stage 2 -> Stage 1 ensures Stage 2 is stashed before quit test
        _ = try await harness1.container.stageManager.switchToStage(stage2.id)
        _ = try await harness1.container.stageManager.switchToStage(stage1ID)
        #expect(try harness1.container.stashJournal.pendingRescueEntries().map(\.windowID) == [w2])

        // Quit under .restoreAllWindows -> saves workspace-layout.json & un-stashes all windows back to desktop
        harness1.container.preferencesStore.quitBehavior = .restoreAllWindows
        harness1.container.shutdown()
        #expect(try harness1.container.stashJournal.pendingRescueEntries().isEmpty)
        #expect(harness1.container.loadWorkspaceLayoutRecord() != nil)

        // Relaunch a fresh AppContainer pointing at the same AppSupportPaths + UserDefaults
        let container2 = AppContainer(
            paths: harness1.paths,
            durableFile: DurableFile(),
            secretStore: harness1.secretStore,
            permissionsManager: harness1.permissionsManager,
            launchAtLoginManager: harness1.launchAtLoginManager,
            singleInstanceCoordinator: SingleInstanceCoordinator(
                lock: FakeSingleInstanceLock(),
                transport: InMemorySingleInstanceTransport()
            ),
            symbolLoader: CustomSymbolLoader(searchDirectories: []),
            urlRouter: URLSchemeRouter(),
            userDefaults: harness1.userDefaults,
            runtimeConfiguration: AppRuntimeConfiguration(
                orderPanelsOnScreen: false,
                forceVisualEffectFallback: true,
                enableLiveInputHooks: false,
                enableDisplayLink: false,
                observeSystemNotifications: false,
                installStatusItem: false
            ),
            axClient: harness1.axClient,
            skyLightBridge: FakeSkyLightBridge(),
            displayScreenReader: harness1.displayScreenReader,
            displaySerialReader: harness1.displaySerialReader,
            windowThumbnailProvider: harness1.thumbnailProvider,
            browserScripting: harness1.browserScripting,
            aiTransport: harness1.aiTransport,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(
                driver: FakeSymbolicHotKeyDriver(initialStates: [:]),
                observeAppTermination: false
            ),
            carbonHotKeyManager: FakeCarbonHotKeyRegister(),
            eventTapManager: FakeEventTapManager(),
            multitouchFrameProvider: harness1.multitouchFrameProvider,
            multitouchWatcher: harness1.multitouchWatcher,
            runningAppProvider: harness1.runningAppProvider
        )
        defer { container2.shutdown() }

        await container2.start()
        #expect(container2.stageManager.activeStageID == stage1ID)
        #expect(container2.stageManager.stage(for: stage2.id)?.windows == [w2])
        // Inactive Stage 2 window w2 MUST be re-isolated off the desktop upon relaunch
        #expect(try container2.stashJournal.pendingRescueEntries().map(\.windowID) == [w2])
        #expect(!container2.bentoPaneStatesByStageDisplay.isEmpty)
    }

    @Test("Feedback #6: LiveWindowVisibilityController uses off-screen corner parking instead of kAXMinimized when frameParker is provided")
    func feedback6VisibilityControllerUsesFrameParkerInsteadOfAXMinimize() throws {
        let axClient = FakeAXClient()
        let pid: pid_t = 980
        let wOutgoing = WindowID(9801)
        let wIncoming = WindowID(9802)
        let originalFrame = CGRect(x: 120, y: 140, width: 700, height: 500)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wOutgoing, pid: pid, title: "Out", frame: originalFrame),
            AXWindowSnapshot(windowID: wIncoming, pid: pid, title: "In", frame: CGRect(x: 200, y: 140, width: 700, height: 500))
        ], for: pid)

        let driver = MockAppVisibilityDriver()
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { $0 == wOutgoing || $0 == wIncoming ? pid : nil },
            frameLookup: { wid in
                (try? axClient.readWindowSnapshot(pid: pid, windowID: wid))?.frame
            },
            displaysProvider: { [CGRect(x: 0, y: 0, width: 1920, height: 1080)] }
        )
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            frameParker: parker
        )
        controller.prepareTransition(
            incomingWindowIDs: [wIncoming],
            windowPIDs: [wOutgoing: pid, wIncoming: pid]
        )

        #expect(controller.miniaturize(windowID: wOutgoing) == true)
        let parkedRaw = try axClient.readWindowSnapshot(pid: pid, windowID: wOutgoing)
        let parkedSnapshot = try #require(parkedRaw)
        // Zero Dock minimize animation: stays unminimized, parked off-screen at (maxX - 2, maxY - 2)
        #expect(parkedSnapshot.isMinimized == false)
        #expect(parkedSnapshot.frame.origin == CGPoint(x: 1918, y: 1078))

        #expect(controller.unminiaturize(windowID: wOutgoing) == true)
        let restoredRaw = try axClient.readWindowSnapshot(pid: pid, windowID: wOutgoing)
        let restoredSnapshot = try #require(restoredRaw)
        #expect(restoredSnapshot.frame == originalFrame)
    }

    // MARK: - User Feedback Round 2 Regressions

    @Test("Round2 #1: Stage switch back preserves uneven Tabbed pane assignments and un-hides windows")
    @MainActor
    func feedbackRound2StageSwitchPreservesTabbedPaneDistributionAndApps() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let w1 = WindowID(9901)
        let w2 = WindowID(9902)
        let w3 = WindowID(9903)
        let w4 = WindowID(9904)
        let w5 = WindowID(9905)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 990, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 991, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 990, title: "Doc 1", frame: CGRect(x: 40, y: 60, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 990, title: "Doc 2", frame: CGRect(x: 80, y: 80, width: 700, height: 500)),
            AXWindowSnapshot(windowID: w3, pid: 990, title: "Doc 3", frame: CGRect(x: 120, y: 100, width: 700, height: 500)),
            AXWindowSnapshot(windowID: w4, pid: 990, title: "Doc 4", frame: CGRect(x: 160, y: 120, width: 700, height: 500))
        ], for: 990)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w5, pid: 991, title: "Term", frame: CGRect(x: 200, y: 140, width: 700, height: 500))
        ], for: 991)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage 2", switchToNewStage: false)
        for wid in [w1, w2, w3, w4] {
            _ = try await harness.container.stageManager.assignWindow(wid, toStageID: stage1ID)
        }
        _ = try await harness.container.stageManager.assignWindow(w5, toStageID: stage2.id)

        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: stage1ID, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let dualPreset = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let paneA = dualPreset.rootNode.allPaneIDs[0]
        let paneB = dualPreset.rootNode.allPaneIDs[1]
        let monitors = harness.container.activeNonMirroredMonitors()
        let displayKey = try #require(monitors.first?.stableKey)
        let sdKey1 = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: displayKey)

        // Arrange unevenly: [w1, w2, w3] in Pane A, [w4] in Pane B
        var states = harness.container.bentoSolver.initialPaneStates(for: dualPreset)
        try harness.container.bentoSolver.mergeTab(w1, fromPane: nil, intoPane: paneA, activate: false, preset: dualPreset, paneStates: &states)
        try harness.container.bentoSolver.mergeTab(w2, fromPane: nil, intoPane: paneA, activate: false, preset: dualPreset, paneStates: &states)
        try harness.container.bentoSolver.mergeTab(w3, fromPane: nil, intoPane: paneA, activate: true, preset: dualPreset, paneStates: &states)
        try harness.container.bentoSolver.mergeTab(w4, fromPane: nil, intoPane: paneB, activate: true, preset: dualPreset, paneStates: &states)
        harness.container.bentoPaneStatesByStageDisplay[sdKey1] = states
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        // Switch Stage 1 -> Stage 2 (and simulate hidden app snapshot with 0 AX windows on hidden PID 990)
        _ = try await harness.container.stageManager.switchToStage(stage2.id)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 990, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isHidden: true, isActive: false),
            RunningApplicationDescriptor(pid: 991, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true, isHidden: false, isActive: true)
        ])
        await harness.container.windowTracker.refreshAll()
        #expect(harness.container.stageManager.stage(for: stage1ID)?.windows.count == 4)

        // Switch back to Stage 1 -> Stage 1 windows un-stashed, Pane A stays [w1, w2, w3] and Pane B stays [w4]
        _ = try await harness.container.stageManager.switchToStage(stage1ID)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let restoredStates = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey1])
        #expect(restoredStates[paneA]?.windowIDs == [w1, w2, w3])
        #expect(restoredStates[paneB]?.windowIDs == [w4])
        #expect(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID) == [w5])
    }

    @Test("Round2 #2: LiveWindowFrameParker detects corner-parked rects and LiveWindowVisibilityController recovers with fallbackOriginalFrame")
    func feedbackRound2FrameParkerEpochAndFallbackRecovery() throws {
        let axClient = FakeAXClient()
        let pid: pid_t = 992
        let wid = WindowID(9921)
        let originalFrame = CGRect(x: 160, y: 120, width: 900, height: 640)
        let parkedFrame = CGRect(x: 1918, y: 1078, width: 900, height: 640)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "CornerParked", frame: parkedFrame)
        ], for: pid)

        let parker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { target in
                (try? axClient.readWindowSnapshot(pid: pid, windowID: target))?.frame
            },
            displaysProvider: { [CGRect(x: 0, y: 0, width: 1920, height: 1080)] }
        )
        #expect(parker.isFrameCornerParked(parkedFrame) == true)
        #expect(parker.isFrameCornerParked(originalFrame) == false)

        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: MockAppVisibilityDriver(),
            frameParker: parker
        )
        controller.registerWindows([wid: pid])
        #expect(controller.unminiaturize(windowID: wid, fallbackOriginalFrame: PersistedRect(originalFrame)) == true)
        let restored = try axClient.readWindowSnapshot(pid: pid, windowID: wid)
        #expect(restored?.frame == originalFrame)
    }

    @Test("Round2 #3: BSPResizeOverlay uses transparent stealth panels (no glass slab) and hides in native fullscreen")
    @MainActor
    func feedbackRound2StealthDividerAndFullscreenDismiss() throws {
        let resizeController = BSPResizeOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        let splitID = UUID()
        let handle = TileSplitHandle(
            splitID: splitID,
            axis: .horizontal,
            ratio: 0.5,
            containerFrame: CGRect(x: 0, y: 0, width: 1000, height: 800),
            dividerFrame: CGRect(x: 496, y: 0, width: 8, height: 800),
            firstFrame: CGRect(x: 0, y: 0, width: 496, height: 800),
            secondFrame: CGRect(x: 504, y: 0, width: 496, height: 800)
        )
        resizeController.showHandles([handle], primaryDisplayHeight: 1080)
        let panel = try #require(resizeController.activePanels[splitID])
        #expect(panel.hasShadow == false)
        #expect(panel.backgroundColor == .clear)
        #expect(panel.contentView !== panel.glassView)
        resizeController.dismiss()

        // Native fullscreen space dismisses active overlays inside presentCombinedOverlays
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let fullDisplay = ManagedDisplaySpacesSnapshot(
            displayIdentifier: "disp-main-101",
            currentSpaceID: 44,
            spaces: [
                SkyLightSpaceDescriptor(spaceID: 1, type: .user, uuid: nil),
                SkyLightSpaceDescriptor(spaceID: 44, type: .fullscreen, uuid: nil)
            ]
        )
        harness.skyLightBridge.configure { $0.managedDisplays = [fullDisplay] }
        resizeController.showHandles([handle], primaryDisplayHeight: 1080)
        harness.container.bspResizeOverlayController.showHandles([handle], primaryDisplayHeight: 1080)
        #expect(harness.container.bspResizeOverlayController.isShowing == true)
        harness.container.presentCombinedOverlays(bentoLayout: nil, resizeHandles: [handle], primaryDisplayHeight: 1080)
        #expect(harness.container.bspResizeOverlayController.isShowing == false)
        #expect(harness.container.presetPaneTabOverlayController.isShowing == false)
    }

    @Test("Round2 #4: BentoPreset canvasBounds supports centered regions, curated presets, and legacy decode fallback")
    func feedbackRound2TabbedCanvasBoundsAndCenteredPresets() throws {
        let storeIDs = Set(TabbedLayoutPresetStore.builtInPresets.map(\.id))
        #expect(storeIDs.contains(TabbedLayoutPresetStore.centeredFocusPresetID))
        #expect(storeIDs.contains(TabbedLayoutPresetStore.centeredDualPresetID))
        #expect(storeIDs.contains(TabbedLayoutPresetStore.topBottomSplitPresetID))
        #expect(storeIDs.contains(TabbedLayoutPresetStore.quadGridPresetID))
        #expect(storeIDs.contains(TabbedLayoutPresetStore.singleFullTabbedPresetID))

        let centeredPreset = try #require(
            TabbedLayoutPresetStore.builtInPresets.first(where: { $0.id == TabbedLayoutPresetStore.centeredFocusPresetID })
        )
        let solver = BentoLayoutSolver(defaultTabBarHeight: 30)
        let safeArea = CGRect(x: 0, y: 25, width: 1920, height: 1055)
        let solved = solver.solve(
            preset: centeredPreset,
            in: safeArea,
            gap: 8,
            paneStates: solver.initialPaneStates(for: centeredPreset),
            tabBarHeight: 30,
            reserveTabBarSpace: true
        )
        let pane = try #require(solved.panes.first)
        #expect(pane.frame.minX > 150)
        #expect(pane.frame.maxX < 1770)
        #expect(abs(pane.frame.midX - safeArea.midX) <= 2.0)

        // Legacy BentoPresetRecord JSON without canvasBounds decodes cleanly as fullScreenCanvasBounds
        let legacyJSON = """
        {
          "id": "11111111-1111-4111-8111-111111111199",
          "name": "Legacy",
          "isBuiltIn": false,
          "isLockedStructure": false,
          "rootNode": {
            "pane": {
              "id": "21111111-1111-4111-8111-111111111199",
              "title": "Main",
              "pinnedBundleIDs": [],
              "activeTabIndex": 0
            }
          }
        }
        """
        let decodedRecord = try JSONDecoder().decode(BentoPresetRecord.self, from: Data(legacyJSON.utf8))
        #expect(decodedRecord.canvasBounds == nil)
        let hydrated = BentoPreset(record: decodedRecord)
        #expect(hydrated.canvasBounds == BentoPreset.fullScreenCanvasBounds)
    }

    @Test("Round2 #5: Window Switcher switches back to Stage 1, activates inactive Tabbed tab, and focuses window")
    @MainActor
    func feedbackRound2SwitcherActivatesStage1AndInactiveTab() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let w1 = WindowID(9951)
        let w2 = WindowID(9952)
        let w3 = WindowID(9953)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 995, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 996, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 995, title: "Note A", frame: CGRect(x: 80, y: 80, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 995, title: "Note B", frame: CGRect(x: 100, y: 100, width: 700, height: 500))
        ], for: 995)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: 996, title: "Stage 2 Notes", frame: CGRect(x: 140, y: 120, width: 700, height: 500))
        ], for: 996)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage 2", switchToNewStage: false)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w3, toStageID: stage2.id)

        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID, to: stage1ID, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let displayKey = try #require(harness.container.activeNonMirroredMonitors().first?.stableKey)
        let sdKey1 = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: displayKey)
        let singlePaneID = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.singleFullTabbedPresetID)?.rootNode.allPaneIDs.first)
        try harness.container.bentoSolver.selectTab(
            index: 0,
            inPane: singlePaneID,
            paneStates: &harness.container.bentoPaneStatesByStageDisplay[sdKey1]!
        )

        // Move to Stage 2 (w1/w2 stashed)
        _ = try await harness.container.stageManager.switchToStage(stage2.id)
        #expect(harness.container.stageManager.activeStageID == stage2.id)

        // Open Switcher, pick Stage 1's inactive tab w2, commitSelection
        let controller = harness.container.switcherController
        #expect(controller.show(scope: .allWindows, interactive: true) == true)
        controller.selectWindow(w2, interactive: true)
        let activated = await controller.commitSelection()
        #expect(activated == w2)
        #expect(harness.container.stageManager.activeStageID == stage1ID)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey1]?[singlePaneID]?.activeWindowID == w2)
        let stashedIDs = Set(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(!stashedIDs.contains(w2))
    }

    // MARK: - User Feedback Round 3 Regressions

    @Test("Round3 #1: Zero-Dock hide never minimizes when frameParker exists and Stage switch restores multi-window/hidden apps")
    @MainActor
    func feedbackRound3ZeroDockEnforcementAndStageRestore() async throws {
        let axClient = FakeAXClient()
        let pid: pid_t = 7711
        let wOutgoing = WindowID(77101)
        let wIncoming = WindowID(77102)
        let originalFrame = CGRect(x: 90, y: 110, width: 820, height: 620)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wOutgoing, pid: pid, title: "Out", frame: originalFrame, isMinimized: false),
            AXWindowSnapshot(windowID: wIncoming, pid: pid, title: "In", frame: CGRect(x: 160, y: 140, width: 700, height: 500), isMinimized: false)
        ], for: pid)

        let fakeParker = FakeWindowFrameParker()
        fakeParker.configure {
            $0.frames[wOutgoing] = PersistedRect(originalFrame)
            $0.failPark = true
        }
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: MockAppVisibilityDriver(),
            frameParker: fakeParker
        )
        controller.prepareTransition(
            incomingWindowIDs: [wIncoming],
            windowPIDs: [wOutgoing: pid, wIncoming: pid]
        )

        // Even when parking fails, Zero-Dock rule forbids falling back to AXMinimized
        _ = controller.miniaturize(windowID: wOutgoing)
        #expect(!fakeParker.snapshot().parkedWindows.contains(wOutgoing))
        #expect(try axClient.readWindowSnapshot(pid: pid, windowID: wOutgoing)?.isMinimized == false)

        fakeParker.configure { $0.failPark = false }
        #expect(controller.miniaturize(windowID: wOutgoing) == true)
        #expect(fakeParker.snapshot().parkedWindows.contains(wOutgoing))
        #expect(try axClient.readWindowSnapshot(pid: pid, windowID: wOutgoing)?.isMinimized == false)

        #expect(controller.unminiaturize(windowID: wOutgoing, fallbackOriginalFrame: PersistedRect(originalFrame)) == true)
        #expect(fakeParker.snapshot().restoredFrames[wOutgoing] == PersistedRect(originalFrame))

        // Full Stage 1 -> Stage 2 -> Stage 1 round-trip restores WeChat-style app without losing Stage 1 ownership
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let s1Win = WindowID(77201)
        let s2Win = WindowID(77202)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 7721, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 7722, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: s1Win, pid: 7721, title: "WeChat", frame: CGRect(x: 100, y: 100, width: 1100, height: 800), isMain: true, isFocused: true)
        ], for: 7721)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: s2Win, pid: 7722, title: "Notes", frame: CGRect(x: 120, y: 120, width: 800, height: 600))
        ], for: 7722)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()
        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage 2", switchToNewStage: false)
        _ = try await harness.container.stageManager.assignWindow(s1Win, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(s2Win, toStageID: stage2.id)

        _ = try await harness.container.stageManager.switchToStage(stage2.id)
        #expect(harness.container.stageManager.activeStageID == stage2.id)

        _ = try await harness.container.stageManager.switchToStage(stage1ID)
        #expect(harness.container.stageManager.activeStageID == stage1ID)
        #expect(harness.container.stageManager.stage(for: stage1ID)?.windows.contains(s1Win) == true)
        let pendingRescue = Set(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(!pendingRescue.contains(s1Win))
    }

    @Test("Round3 #2: HotkeyRouter debounces duplicate Carbon/EventTap stage triggers and drops auto-repeat")
    func feedbackRound3HotkeyRouterDedupAndNonRepeatingStageSwitch() throws {
        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let guardMock = SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false)

        let nextCombo = ShortcutKeyCombo(keyCode: 124, modifiers: [.option])
        let prevCombo = ShortcutKeyCombo(keyCode: 123, modifiers: [.option])
        let stage1Combo = ShortcutKeyCombo(keyCode: 18, modifiers: [.option])
        let preset = ShortcutPreset(
            id: "round3-stage-dedup",
            name: "Round3 Stage Dedup",
            bindings: [
                ShortcutBinding(action: .nextStage, combo: nextCombo, isEnabled: true),
                ShortcutBinding(action: .previousStage, combo: prevCombo, isEnabled: true),
                ShortcutBinding(action: .switchToStage1, combo: stage1Combo, isEnabled: true)
            ]
        )
        let router = HotkeyRouter(
            preset: preset,
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: guardMock,
            actionDispatcher: dispatcher
        )
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        // Simulate Carbon firing immediately followed by live EventTap (timestamp > 0) within 250ms
        #expect(carbon.trigger(combo: nextCombo) == true)
        _ = tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: nextCombo.keyCode, modifiers: nextCombo.modifiers, timestamp: 1.0))
        // Key auto-repeat for stage switching must be suppressed
        _ = tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: nextCombo.keyCode, modifiers: nextCombo.modifiers, isAutoRepeat: true, timestamp: 1.02))
        #expect(dispatcher.dispatchedActions == [.nextStage])

        _ = tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: prevCombo.keyCode, modifiers: prevCombo.modifiers, timestamp: 1.2))
        _ = tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: prevCombo.keyCode, modifiers: prevCombo.modifiers, isAutoRepeat: true, timestamp: 1.22))
        _ = tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: stage1Combo.keyCode, modifiers: stage1Combo.modifiers, timestamp: 1.4))
        _ = tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: stage1Combo.keyCode, modifiers: stage1Combo.modifiers, isAutoRepeat: true, timestamp: 1.42))
        #expect(dispatcher.dispatchedActions == [.nextStage, .previousStage, .switchToStage1])
    }

    @Test("Round3 #3: Tabbed zoom toggle, Virtual App SnapWheel snap, container drag persistence, and multi-tab stage move")
    @MainActor
    func feedbackRound3VirtualAppZoomDragSnapAndMove() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let w1 = WindowID(78101)
        let w2 = WindowID(78102)
        let w3 = WindowID(78103)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 7810, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 7811, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 7812, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([AXWindowSnapshot(windowID: w1, pid: 7810, title: "Safari", frame: CGRect(x: 40, y: 40, width: 700, height: 500), isMain: true, isFocused: true)], for: 7810)
        harness.axClient.setWindows([AXWindowSnapshot(windowID: w2, pid: 7811, title: "TextEdit", frame: CGRect(x: 60, y: 60, width: 700, height: 500))], for: 7811)
        harness.axClient.setWindows([AXWindowSnapshot(windowID: w3, pid: 7812, title: "Notes", frame: CGRect(x: 80, y: 80, width: 700, height: 500))], for: 7812)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage 2", switchToNewStage: false)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w3, toStageID: stage2.id)

        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: stage1ID, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let mon = try #require(harness.container.activeNonMirroredMonitors().first)
        let sdKey1 = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: mon.stableKey)
        let dualPreset = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let paneA = try #require(dualPreset.rootNode.allPaneIDs.first)
        let paneB = try #require(dualPreset.rootNode.allPaneIDs.last)
        #expect(paneA != paneB)
        harness.container.bentoPaneStatesByStageDisplay[sdKey1] = [
            paneA: BentoPaneRuntimeState(id: paneA, title: "Pane 1", windowIDs: [w1], activeTabIndex: 0),
            paneB: BentoPaneRuntimeState(id: paneB, title: "Pane 2", windowIDs: [w2], activeTabIndex: 0)
        ]
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        // Zoom paneA: expands to single zoomed overlay pane, hides paneB's window, then unzooms on second click
        let overlayPaneA = harness.container.overlayToRealPaneID.first(where: { $0.value.realPaneID == paneA })?.key ?? paneA
        await harness.container.handlePresetToggleZoomPane(paneID: overlayPaneA)
        #expect(harness.container.zoomedPaneIDByStageDisplay[sdKey1] == paneA)
        #expect(harness.container.presetPaneTabOverlayController.zoomedPaneID != nil)
        #expect(harness.container.tabStackHiddenWindowIDs.contains(w2))

        let zoomedOverlayA = try #require(harness.container.presetPaneTabOverlayController.zoomedPaneID)
        await harness.container.handlePresetToggleZoomPane(paneID: zoomedOverlayA)
        #expect(harness.container.zoomedPaneIDByStageDisplay[sdKey1] == nil)
        #expect(harness.container.presetPaneTabOverlayController.zoomedPaneID == nil)
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(w2))

        // Virtual App snap via SnapWheel applies normalized region override, and container drag shifts + persists it
        let snapped = await harness.container.handleVirtualAppSnapZone(.center, targetWindowID: w1, monitor: mon)
        #expect(snapped == true)
        let centerBounds = try #require(harness.container.canvasBoundsOverrideByStage[stage1ID])
        #expect(centerBounds.width < 0.99)

        let dragOverlayA = harness.container.overlayToRealPaneID.first(where: { $0.value.realPaneID == paneA })?.key ?? paneA
        // Multi-pane container drag must NOT drag along sibling panes (shared canvasBounds stays pinned).
        await harness.container.handlePresetContainerDragEnded(paneID: dragOverlayA, translation: CGSize(width: 96, height: 32))
        #expect(harness.container.canvasBoundsOverrideByStage[stage1ID] == centerBounds)

        // Single-pane container drag shifts + persists canvasBoundsOverride.
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID, to: stage1ID, persist: false)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        let soloOverlay = try #require(harness.container.presetPaneTabOverlayController.activeModels.keys.first)
        await harness.container.handlePresetContainerDragEnded(paneID: soloOverlay, translation: CGSize(width: 96, height: 32))
        let draggedBounds = try #require(harness.container.canvasBoundsOverrideByStage[stage1ID])
        #expect(draggedBounds != centerBounds)

        #expect(harness.container.saveWorkspaceLayoutNow(reason: .manual) == true)
        let reloaded = try #require(harness.container.loadWorkspaceLayoutRecord())
        let s1Snap = try #require(reloaded.stageSnapshots.first(where: { $0.stageID == stage1ID }))
        #expect(s1Snap.canvasBoundsOverride == draggedBounds)

        try harness.container.tabbedPresetStore.assignPreset(dualPreset.id, to: stage1ID, persist: false)
        harness.container.bentoPaneStatesByStageDisplay[sdKey1] = [
            paneA: BentoPaneRuntimeState(id: paneA, title: "Pane 1", windowIDs: [w1], activeTabIndex: 0),
            paneB: BentoPaneRuntimeState(id: paneB, title: "Pane 2", windowIDs: [w2], activeTabIndex: 0)
        ]

        // Move Virtual App moves all tabs belonging to the same Tabbed pane together to Stage 2
        if var states = harness.container.bentoPaneStatesByStageDisplay[sdKey1] {
            _ = try? harness.container.bentoSolver.mergeTab(w2, fromPane: paneB, intoPane: paneA, activate: false, preset: dualPreset, paneStates: &states)
            harness.container.bentoPaneStatesByStageDisplay[sdKey1] = states
        }
        await harness.container.moveVirtualApp(containing: w1, toStageID: stage2.id)
        let s2Windows = Set(harness.container.stageManager.stage(for: stage2.id)?.windows ?? [])
        #expect(s2Windows.contains(w1))
        #expect(s2Windows.contains(w2))
    }

    @Test("Round3 #4: SnapWheel Layout & Presets submenu exposes modes, retile, and presets <=16 items without duplicate snap zones, and FirstMouseHostingView accepts first mouse")
    @MainActor
    func feedbackRound3SnapWheelRegionsPresetsAndFirstMouse() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let configured = harness.container.injectedLiveStagesConfiguration(from: .twoRingPreset)
        let layoutPresetsID = UUID(uuidString: "51000000-0000-4000-8000-000000000108")!
        let modeSector = try #require(configured.outerSectors.first(where: { $0.id == layoutPresetsID }))
        #expect(modeSector.subItems.count <= SnapWheelConfiguration.maxSubItemCount)

        let targets = modeSector.subItems.map(\.action)
        #expect(targets.contains(.shortcut(.setModeNative)))
        #expect(targets.contains(.shortcut(.setModeBentoBox)))
        #expect(targets.contains(.shortcut(.setModeTabbedLayout)))
        #expect(targets.contains(.shortcut(.retileStage)))
        #expect(!targets.contains(.snapZone(.maximize)))
        #expect(!targets.contains(.snapZone(.center)))
        #expect(!targets.contains(.snapZone(.leftTwoThirds)))
        #expect(!targets.contains(.snapZone(.rightTwoThirds)))
        let hasPresetItem = targets.contains {
            if case .bentoPreset = $0 { return true }
            return false
        }
        #expect(hasPresetItem == true)

        let maximizeSector = try #require(configured.outerSectors.first)
        let maxSubTargets = maximizeSector.subItems.map(\.action)
        #expect(maxSubTargets.contains(.snapZone(.maximize)))
        #expect(maxSubTargets.contains(.snapZone(.almostMaximize)))
        #expect(maxSubTargets.contains(.snapZone(.center)))
        #expect(maxSubTargets.contains(.toggleNativeFullscreen))

        let hosting = FirstMouseHostingView(rootView: EmptyView())
        #expect(hosting.acceptsFirstMouse(for: nil) == true)
        #expect((hosting as Any) is NSHostingView<EmptyView>)
    }

    // MARK: - User Feedback Round 4 Regressions

    @Test("Round4 #1: Self-PID and com.openstage.macos are excluded from Stage management, AX, and purged on bootstrap")
    @MainActor
    func feedbackRound4SelfPIDExclusionAndPurge() async throws {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let fakeSelfTracked = TrackedWindow(
            windowID: WindowID(88991),
            pid: selfPID,
            bundleIdentifier: "com.openstage.macos",
            appName: "OpenStage",
            title: "OpenStage 设置",
            frame: CGRect(x: 100, y: 100, width: 940, height: 640),
            displayStableKey: "main",
            displayID: 1,
            isMinimized: false,
            isFocused: true,
            isMain: true,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: WindowFingerprint(
                bundleIdentifier: "com.openstage.macos",
                processName: "OpenStage",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                axIdentifier: nil,
                normalizedTitle: "OpenStage 设置",
                approximateSize: CGSize(width: 940, height: 640)
            ),
            lastSeenAt: Date(),
            documentURL: nil
        )
        #expect(DefaultStageWindowPolicy().shouldManageWindow(fakeSelfTracked) == false)

        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        #expect(harness.container.stageWindowPolicy.shouldManageWindow(fakeSelfTracked) == false)

        let liveAX = LiveAXClient()
        let selfWindows = try liveAX.enumerateWindows(pid: selfPID)
        #expect(selfWindows.isEmpty)

        await harness.container.start()
        let frameRes = try await harness.container.windowAccessibility.applyFrame(
            CGRect(x: 10, y: 10, width: 400, height: 300),
            to: WindowID(88991),
            pid: selfPID,
            animated: false
        )
        #expect(frameRes.succeeded == false)
        #expect(!harness.container.axThreadRegistry.activeThreadPIDs().contains(selfPID))

        // Seed a persisted stage entry belonging to com.openstage.macos and verify purgeSelfApplicationWindows removes it
        let stageID = try #require(harness.container.stageManager.activeStageID)
        let rec = WindowIdentityRecord(
            windowID: WindowID(88992),
            pid: 999999,
            bundleIdentifier: "com.openstage.macos",
            appName: "OpenStage",
            title: "OpenStage 设置",
            displayKey: "main",
            lastKnownFrame: PersistedRect(x: 100, y: 100, width: 940, height: 640)
        )
        try harness.container.stageStore.assignWindow(rec, toStageID: stageID, zIndex: nil)
        try await harness.container.stageManager.bootstrap()
        #expect(harness.container.stageManager.stage(for: stageID)?.windows.contains(WindowID(88992)) == true)
        let purged = try harness.container.stageManager.purgeSelfApplicationWindows()
        #expect(purged == 1)
        #expect(harness.container.stageManager.stage(for: stageID)?.windows.contains(WindowID(88992)) == false)
    }

    @Test("Round4 #2: MainThreadHeartbeat fails open when stalled and Switcher Escape clears tap interception immediately")
    @MainActor
    func feedbackRound4HeartbeatFailOpenAndSwitcherEscape() async throws {
        let heartbeat = MainThreadHeartbeat()
        #expect(heartbeat.isResponsive(maxStallSeconds: 0.05) == true)

        heartbeat.start(intervalSeconds: 10.0)
        #expect(heartbeat.isResponsive(maxStallSeconds: 0.5) == true)
        try await Task.sleep(for: .milliseconds(120))
        #expect(heartbeat.isResponsive(maxStallSeconds: 0.1) == false)
        heartbeat.beat()
        #expect(heartbeat.isResponsive(maxStallSeconds: 0.5) == true)
        heartbeat.stop()
        #expect(heartbeat.isResponsive(maxStallSeconds: 0.05) == true)

        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let w1 = WindowID(88701)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 8870, bundleIdentifier: "com.example.demo", localizedName: "Demo", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 8870, title: "Demo", frame: CGRect(x: 50, y: 50, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: 8870)
        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        let switcher = harness.container.switcherController
        #expect(switcher.show(scope: .allWindows, interactive: false) == true)
        // Pressing Escape (keyCode 53) immediately flips tap interception off on the tap thread
        let escDisp = switcher.handleEventTapSnapshot(
            EventTapEventSnapshot(kind: .keyDown, keyCode: 53, modifiers: [], timestamp: 1.0)
        )
        #expect(escDisp == .consume)
        let nextKeyDisp = switcher.handleEventTapSnapshot(
            EventTapEventSnapshot(kind: .keyDown, keyCode: 0, modifiers: [], timestamp: 1.01)
        )
        #expect(nextKeyDisp == .passThrough)
    }

    @Test("Round4 #3: Arrow shortcut normalization strips implicit macOS Fn flag in HotkeyRouter and KeyRecorderNSView")
    @MainActor
    func feedbackRound4ArrowFunctionModifierNormalization() throws {
        let withFn = ShortcutKeyCombo(keyCode: 124, modifiers: [.option, .function])
        let withoutFn = ShortcutKeyCombo(keyCode: 124, modifiers: [.option])
        #expect(withFn.normalizedForMatching == withoutFn)

        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let guardMock = SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false)
        let preset = ShortcutPreset(
            id: "round4-fn-norm",
            name: "Round4 Fn Norm",
            bindings: [
                ShortcutBinding(action: .nextStage, combo: withFn, isEnabled: true),
                ShortcutBinding(action: .previousStage, combo: ShortcutKeyCombo(keyCode: 123, modifiers: [.option]), isEnabled: true)
            ]
        )
        let router = HotkeyRouter(
            preset: preset,
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: guardMock,
            actionDispatcher: dispatcher
        )
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        _ = tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: 124, modifiers: [.option], timestamp: 1.0))
        _ = tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: 123, modifiers: [.option, .function], timestamp: 1.4))
        #expect(dispatcher.dispatchedActions == [.nextStage, .previousStage])

        let recorder = KeyRecorderNSView(
            combo: nil,
            placeholder: "Record",
            translator: FakeKeyCodeTranslator(overrides: [124: "→"]),
            forceVisualEffectFallback: true
        )
        recorder.beginRecording()
        let outcome = recorder.processKeyInput(keyCode: 124, modifiers: [.option, .function])
        #expect(outcome == .committed(withoutFn))
    }

    @Test("Round4 #4: Activating an app jumps back to its owning inactive Stage even while hidden/stashed")
    @MainActor
    func feedbackRound4ActivateAppJumpsBackToOwningStage() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wWeChat = WindowID(88601)
        let wNotes = WindowID(88602)
        let wChromeFS = WindowID(88603)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 8860, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 8861, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 8862, bundleIdentifier: "com.google.Chrome", localizedName: "Chrome", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWeChat, pid: 8860, title: "WeChat", frame: CGRect(x: 100, y: 100, width: 1000, height: 700), isMain: true, isFocused: true)
        ], for: 8860)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wNotes, pid: 8861, title: "投资笔记", frame: CGRect(x: 120, y: 120, width: 900, height: 650))
        ], for: 8861)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wChromeFS, pid: 8862, title: "Chrome Fullscreen", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isFullscreen: true)
        ], for: 8862)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        let stage2 = try await harness.container.stageManager.createStage(name: "投资", switchToNewStage: false)
        _ = try await harness.container.stageManager.assignWindow(wWeChat, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(wNotes, toStageID: stage2.id)

        _ = try await harness.container.stageManager.switchToStage(stage2.id)
        #expect(harness.container.stageManager.activeStageID == stage2.id)

        // Simulate WeChat being hidden on macOS (0 AX windows while stashed in Stage 1)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 8860, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isHidden: true, isActive: false),
            RunningApplicationDescriptor(pid: 8861, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isHidden: false, isActive: true),
            RunningApplicationDescriptor(pid: 8862, bundleIdentifier: "com.google.Chrome", localizedName: "Chrome", isRegularActivationPolicy: true, isHidden: false, isActive: false)
        ])
        harness.axClient.setWindows([], for: 8860)
        await harness.container.windowTracker.refreshAll()

        try await Task.sleep(for: .milliseconds(400))

        harness.container.preferencesStore.followActivatedWindowStage = true

        // Fullscreen-only Chrome still does NOT pull away from Stage 2
        await harness.container.handleApplicationActivated(pid: 8862)
        #expect(harness.container.stageManager.activeStageID == stage2.id)

        // Activating hidden WeChat jumps straight back to Stage 1 without absorbing it into Stage 2
        await harness.container.handleApplicationActivated(pid: 8860)
        #expect(harness.container.stageManager.activeStageID == stage1ID)
        #expect(harness.container.stageManager.stage(for: stage1ID)?.windows.contains(wWeChat) == true)
        #expect(harness.container.stageManager.stage(for: stage2.id)?.windows.contains(wWeChat) == false)
    }

    // MARK: - User Feedback Round 5 Regressions

    @Test("Round5 #1: SnapWheel moveToStage moves ONLY the single window and preserves sibling tabs in source pane")
    @MainActor
    func feedbackRound5SnapWheelMovesSingleWindowOnly() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let w1 = WindowID(88501)
        let w2 = WindowID(88502)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 8851, bundleIdentifier: "com.example.alpha", localizedName: "Alpha", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 8852, bundleIdentifier: "com.example.beta", localizedName: "Beta", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 8851, title: "Alpha", frame: CGRect(x: 80, y: 80, width: 900, height: 640), isMain: true, isFocused: true)
        ], for: 8851)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: 8852, title: "Beta", frame: CGRect(x: 120, y: 120, width: 900, height: 640))
        ], for: 8852)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let mon = try #require(harness.container.monitorManager.connectedMonitors().first)
        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        _ = try harness.container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage 2", mode: .native, switchToNewStage: false)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stage1ID)

        let dualPreset = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        await harness.container.handlePresetSelectPreset(dualPreset.id)
        let sdKey1 = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: mon.stableKey)
        let paneA = try #require(dualPreset.rootNode.allPaneIDs.first)
        let paneB = try #require(dualPreset.rootNode.allPaneIDs.last)
        if var states = harness.container.bentoPaneStatesByStageDisplay[sdKey1] {
            _ = try? harness.container.bentoSolver.mergeTab(w2, fromPane: paneB, intoPane: paneA, activate: false, preset: dualPreset, paneStates: &states)
            harness.container.bentoPaneStatesByStageDisplay[sdKey1] = states
        }
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey1]?[paneA]?.windowIDs == [w1, w2])
        #expect(harness.container.tabStackHiddenWindowIDs.contains(w2))

        let executed = await harness.container.snapWheelActionExecutor.execute(
            .moveToStage(stageID: stage2.id, label: stage2.name),
            targetWindowID: w1,
            monitor: mon
        )
        #expect(executed == true)

        let s1Windows = Set(harness.container.stageManager.stage(for: stage1ID)?.windows ?? [])
        let s2Windows = Set(harness.container.stageManager.stage(for: stage2.id)?.windows ?? [])
        #expect(s2Windows.contains(w1))
        #expect(!s2Windows.contains(w2))
        #expect(s1Windows.contains(w2))
        #expect(!s1Windows.contains(w1))
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey1]?[paneA]?.windowIDs == [w2])
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(w2))
    }

    @Test("Round5 #2: Top-left empty-pane delete & green-button hover menu (Move & Resize, Fill & Arrange, Full Screen)")
    @MainActor
    func feedbackRound5TrafficLightsEmptyPaneRemoveAndHoverMenu() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let w1 = WindowID(88511)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 8853, bundleIdentifier: "com.example.gamma", localizedName: "Gamma", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 8853, title: "Gamma", frame: CGRect(x: 60, y: 60, width: 1000, height: 700), isMain: true, isFocused: true)
        ], for: 8853)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        _ = try harness.container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stage1ID)

        let customSingle = try #require(
            harness.container.settingsViewModel.duplicateBentoPreset(
                id: TabbedLayoutPresetStore.singleFullTabbedPresetID,
                newName: "Round5 Custom Single"
            )
        )
        await harness.container.handlePresetSelectPreset(customSingle.id)
        #expect(harness.container.presetPaneTabOverlayController.activeModels.count == 1)
        #expect(harness.container.presetPaneTabOverlayController.onMinimizeWindow != nil)
        let firstOverlayPaneID = try #require(harness.container.presetPaneTabOverlayController.activeModels.keys.first)

        // Split pane horizontally to produce a second empty split pane
        await harness.container.handlePresetSplitPane(paneID: firstOverlayPaneID, axis: .horizontal)
        #expect(harness.container.presetPaneTabOverlayController.activeModels.count == 2)
        let emptyModel = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first(where: { $0.tabs.isEmpty })
        )
        let occupiedModel = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first(where: { !$0.tabs.isEmpty })
        )
        #expect(emptyModel.canRemovePane == true)
        #expect(emptyModel.isLockedStructure == false)

        // Green button hover presents floating LiquidGlassPanel above popUpMenu? (level == .popUpMenu)
        let overlay = harness.container.presetPaneTabOverlayController
        overlay.showZoomMenu(forPane: occupiedModel.paneID)
        #expect(overlay.activeZoomMenuPaneID == occupiedModel.paneID)
        #expect(overlay.zoomHoverMenuPanel != nil)
        #expect(overlay.zoomHoverMenuPanel?.level == .popUpMenu)

        // Move & Resize -> Left Half snaps tabbed canvas bounds and dismisses hover menu
        overlay.triggerSnapZone(paneID: occupiedModel.paneID, zone: .leftHalf)
        for _ in 0..<25 where (harness.container.canvasBoundsOverrideByStage[stage1ID]?.width ?? 1.0) > 0.6 {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(overlay.activeZoomMenuPaneID == nil)
        #expect(overlay.zoomHoverMenuPanel == nil)
        let leftBounds = try #require(harness.container.canvasBoundsOverrideByStage[stage1ID])
        #expect(leftBounds.width < 0.55)

        // Fill & Arrange -> Fill (.maximize) restores full screen canvas bounds
        overlay.showZoomMenu(forPane: occupiedModel.paneID)
        overlay.triggerSnapZone(paneID: occupiedModel.paneID, zone: .maximize)
        for _ in 0..<25 where (harness.container.canvasBoundsOverrideByStage[stage1ID]?.width ?? 0.0) < 0.9 {
            try await Task.sleep(for: .milliseconds(25))
        }
        let maxBounds = try #require(harness.container.canvasBoundsOverrideByStage[stage1ID])
        #expect(maxBounds.width > 0.95)

        // Top-left close / split-menu Remove Pane removes the empty split pane cleanly
        overlay.triggerRemovePane(paneID: emptyModel.paneID)
        for _ in 0..<25 where overlay.activeModels.count != 1 {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(overlay.activeModels.count == 1)

        // Full Screen (AXFullScreen toggle) & Close triggers route cleanly to AXClient
        overlay.triggerToggleNativeFullscreen(w1)
        for _ in 0..<25 where harness.axClient.fullscreenTransitions.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        let enteredFullscreenW1 = harness.axClient.fullscreenTransitions.contains { $0.windowID == w1 && $0.fullscreen == true }
        #expect(enteredFullscreenW1)

        overlay.triggerCloseWindow(w1)
        for _ in 0..<25 where !harness.axClient.closedWindows.contains(w1) {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(harness.axClient.closedWindows.contains(w1))
    }
}

private final class MockAppVisibilityDriver: AppVisibilityControlling, @unchecked Sendable {
    func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus { .visible }
    func hideApplication(pid: pid_t) -> Bool { true }
    func unhideApplication(pid: pid_t) -> Bool { true }
}
