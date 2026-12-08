@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Carbon.HIToolbox
import Foundation
import os
import SwiftUI
import Testing

@MainActor
private final class MockHapticFeedbackPerformer: HapticFeedbackPerforming, @unchecked Sendable {
    var performed: [NSHapticFeedbackManager.FeedbackPattern] = []

    func perform(
        _ pattern: NSHapticFeedbackManager.FeedbackPattern,
        performanceTime: NSHapticFeedbackManager.PerformanceTime
    ) {
        performed.append(pattern)
    }
}

@MainActor
private func countSystemGlassViews(in view: NSView) -> Int {
    let selfHit = (view is SystemGlassView) ? 1 : 0
    return selfHit + view.subviews.reduce(0) { $0 + countSystemGlassViews(in: $1) }
}

@Suite("Milestone M2 Features #15-#18: SnapWheel Redraw/Context/SendTo & Window Behavior Rules")
@MainActor
struct M2Phase3SnapWheelBehaviorTests {

    // MARK: - Feature #15: Haptics Strength, Capsule Keycaps, Minimal Dual-Ring & Glass Invariants

    @Test("F15: SnapWheelHapticStrength persistence roundtrip, legacy JSON fallback, and ticker patterns")
    func hapticStrengthPersistenceAndTickerPatterns() async throws {
        var encodedRecord = SnapWheelConfiguration.twoRingPreset.toRecord()
        encodedRecord.hapticStrengthRawValue = nil
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(encodedRecord)
        var jsonObj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        jsonObj.removeValue(forKey: "hapticStrengthRawValue")
        let legacyData = try JSONSerialization.data(withJSONObject: jsonObj)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decodedLegacy = try decoder.decode(SnapWheelConfigRecord.self, from: legacyData)
        #expect(decodedLegacy.schemaVersion == 1)
        #expect(decodedLegacy.hapticStrengthRawValue == nil)
        let configFromLegacy = SnapWheelConfiguration(record: decodedLegacy)
        #expect(configFromLegacy.enableHaptics == true)
        #expect(configFromLegacy.hapticStrength == .medium)

        var config = SnapWheelConfiguration.twoRingPreset
        config.hapticStrength = .strong
        #expect(config.enableHaptics == true)
        let recordStrong = config.toRecord()
        #expect(recordStrong.hapticStrengthRawValue == "strong")
        #expect(SnapWheelConfiguration(record: recordStrong).hapticStrength == .strong)

        config.enableHaptics = false
        #expect(config.hapticStrength == .off)
        config.hapticStrength = .subtle
        #expect(config.enableHaptics == true)

        let timeLock = OSAllocatedUnfairLock<TimeInterval>(initialState: 100.0)
        let performer = MockHapticFeedbackPerformer()
        let ticker = SnapWheelHapticTicker(
            performer: performer,
            enableHaptics: true,
            strength: .off,
            debounceInterval: 0.01,
            now: { timeLock.withLock { $0 } }
        )

        ticker.update(selection: .innerSector(index: 0, enteredAt: 100.0, submenuArmed: false))
        ticker.triggerCommit()
        #expect(performer.performed.isEmpty)

        ticker.strength = SnapWheelHapticStrength.subtle
        timeLock.withLock { $0 += 0.1 }
        ticker.update(selection: .innerSector(index: 1, enteredAt: 100.1, submenuArmed: false))
        timeLock.withLock { $0 += 0.1 }
        ticker.update(selection: .outerRingSubmenu(parentIndex: 0, subIndex: 0, lockedAt: 100.2))
        ticker.triggerCommit()
        #expect(performer.performed == [.alignment, .alignment, .alignment])

        performer.performed.removeAll()
        ticker.strength = SnapWheelHapticStrength.strong
        timeLock.withLock { $0 += 0.1 }
        ticker.update(selection: .outerRing(index: 1, enteredAt: 100.3, submenuArmed: true))
        ticker.triggerCommit()
        #expect(performer.performed == [.levelChange, .levelChange, .generic])
    }

    @Test("F15: Capsule keycaps, Glass/Classic custom palette rendering, twoRingPreset invariants, and single SystemGlassView")
    func snapWheelCapsuleKeycapsAndSingleGlassInvariant() {
        let combo = ShortcutKeyCombo(keyCode: UInt16(kVK_LeftArrow), modifiers: [.control, .option])
        let tokens = SnapWheelCapsuleKeycaps.tokens(for: combo)
        #expect(tokens.contains("⌃"))
        #expect(tokens.contains("⌥"))
        #expect(tokens.count == 3)

        let preset = SnapWheelConfiguration.twoRingPreset
        #expect(preset.sectors.count == 8)
        #expect(preset.outerSectors.count == 8)
        #expect(preset.outerSectors[1].subItems.count == 5)
        #expect(preset.outerSectors.map(\.label) == [
            "Maximize", "Proportions…", "Window…", "Move to Stage…",
            "Switch Stage…", "Layout & Presets…", "Workspaces & AI…", "Open Settings"
        ])

        let vmGlass = SnapWheelViewModel(configuration: preset)
        vmGlass.selectionState = .innerSector(index: 6, enteredAt: 100.0, submenuArmed: false)
        vmGlass.shortcutLookup = { target in
            target == .snapZone(.leftHalf) ? combo : nil
        }

        let hostedGlass = NSHostingView(
            rootView: SnapWheelView(viewModel: vmGlass)
                .environment(\.openStageForceVisualEffectFallback, true)
        )
        hostedGlass.frame = NSRect(x: 0, y: 0, width: 500, height: 500)
        hostedGlass.layoutSubtreeIfNeeded()
        #expect(countSystemGlassViews(in: hostedGlass) == 1)

        let standaloneGlass = NSHostingView(
            rootView: SnapWheelView(
                configuration: preset,
                selectionState: .innerSector(index: 6, enteredAt: 100.0, submenuArmed: false),
                shortcutLookup: { target in
                    target == .snapZone(.leftHalf) ? combo : nil
                }
            )
            .environment(\.openStageForceVisualEffectFallback, true)
        )
        standaloneGlass.frame = NSRect(x: 0, y: 0, width: 500, height: 500)
        standaloneGlass.layoutSubtreeIfNeeded()
        #expect(countSystemGlassViews(in: standaloneGlass) == 1)

        var classic = preset
        classic.stylePreset = .classic
        classic.customPalette = SnapWheelCustomPalette(
            innerRingHex: "#203040",
            outerRingHex: "#101820",
            accentHighlightHex: "#FF5500"
        )
        let classicHost = NSHostingView(
            rootView: SnapWheelView(configuration: classic, selectionState: .deadZone)
                .environment(\.openStageForceVisualEffectFallback, true)
        )
        classicHost.frame = NSRect(x: 0, y: 0, width: 500, height: 500)
        classicHost.layoutSubtreeIfNeeded()
        #expect(classicHost.fittingSize.width > 0)
    }

    // MARK: - Feature #16: TabStack 8-Way Neighbor Geometry & SnapWheel Context Adaptation

    @Test("F16: BentoLayoutSolver.findAdjacentPane resolves 8-way neighbors across 2x2 grid and 1+2 Trio splits")
    func findAdjacentPaneEightWayGeometry() {
        let nw = UUID()
        let ne = UUID()
        let sw = UUID()
        let se = UUID()
        let gridFrames: [UUID: CGRect] = [
            nw: CGRect(x: 0, y: 0, width: 500, height: 400),
            ne: CGRect(x: 510, y: 0, width: 500, height: 400),
            sw: CGRect(x: 0, y: 410, width: 500, height: 400),
            se: CGRect(x: 510, y: 410, width: 500, height: 400)
        ]

        #expect(BentoLayoutSolver.findAdjacentPane(from: nw, direction: .east, paneFrames: gridFrames) == ne)
        #expect(BentoLayoutSolver.findAdjacentPane(from: nw, direction: .south, paneFrames: gridFrames) == sw)
        #expect(BentoLayoutSolver.findAdjacentPane(from: nw, direction: .southEast, paneFrames: gridFrames) == se)
        #expect(BentoLayoutSolver.findAdjacentPane(from: nw, direction: .north, paneFrames: gridFrames) == nil)
        #expect(BentoLayoutSolver.findAdjacentPane(from: nw, direction: .west, paneFrames: gridFrames) == nil)
        #expect(BentoLayoutSolver.findAdjacentPane(from: se, direction: .northWest, paneFrames: gridFrames) == nw)
        #expect(BentoLayoutSolver.findAdjacentPane(from: sw, direction: .northEast, paneFrames: gridFrames) == ne)

        let leftMain = UUID()
        let topRight = UUID()
        let bottomRight = UUID()
        let trioFrames: [UUID: CGRect] = [
            leftMain: CGRect(x: 0, y: 0, width: 600, height: 800),
            topRight: CGRect(x: 610, y: 0, width: 400, height: 395),
            bottomRight: CGRect(x: 610, y: 405, width: 400, height: 395)
        ]
        #expect(BentoLayoutSolver.findAdjacentPane(from: leftMain, direction: .northEast, paneFrames: trioFrames) == topRight)
        #expect(BentoLayoutSolver.findAdjacentPane(from: leftMain, direction: .southEast, paneFrames: trioFrames) == bottomRight)
        #expect(BentoLayoutSolver.findAdjacentPane(from: topRight, direction: .west, paneFrames: trioFrames) == leftMain)
        #expect(BentoLayoutSolver.findAdjacentPane(from: topRight, direction: .south, paneFrames: trioFrames) == bottomRight)
        #expect(BentoLayoutSolver.findAdjacentPane(from: bottomRight, direction: .north, paneFrames: trioFrames) == topRight)
        #expect(BentoLayoutSolver.findAdjacentPane(from: bottomRight, direction: .west, paneFrames: trioFrames) == leftMain)
    }

    @Test("F16 & F17: TabStack context adaptation, Zoom/Restore, Send to… displays, and cross-display move")
    func snapWheelTabStackContextAndSendToDisplay() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container

        let pid: pid_t = 7001
        let w1 = WindowID(70011)
        let w2 = WindowID(70012)
        let w3 = WindowID(70013)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pid,
                bundleIdentifier: "com.example.work",
                localizedName: "WorkApp",
                isRegularActivationPolicy: true,
                isActive: true
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "Left One", frame: CGRect(x: 50, y: 50, width: 600, height: 700), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid, title: "Right Top", frame: CGRect(x: 700, y: 50, width: 500, height: 500), isMain: false, isFocused: false),
            AXWindowSnapshot(windowID: w3, pid: pid, title: "Left Two", frame: CGRect(x: 60, y: 60, width: 600, height: 700), isMain: false, isFocused: false)
        ], for: pid)

        try container.snapWheelConfigStore.update(.twoRingPreset, persist: true)
        await container.start()
        let activeStageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: activeStageID, mode: .tabbedLayout)
        let monitors = container.activeNonMirroredMonitors()
        #expect(monitors.count == 2)
        let mainMonitor = monitors[0]
        let secondMonitor = monitors[1]

        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        let sdKey = AppContainer.StageDisplayKey(stageID: activeStageID, displayKey: mainMonitor.stableKey)
        let presets = container.tabbedPresetStore.allPresets()
        let activePreset = container.tabbedPresetStore.assignedPreset(for: activeStageID) ?? presets[0]
        let paneIDs = activePreset.rootNode.allPaneIDs
        #expect(paneIDs.count >= 2)

        var paneMap = container.bentoPaneStatesByStageDisplay[sdKey] ?? [:]
        paneMap[paneIDs[0]] = BentoPaneRuntimeState(id: paneIDs[0], title: "P1", windowIDs: [w1, w3], activeTabIndex: 0)
        paneMap[paneIDs[1]] = BentoPaneRuntimeState(id: paneIDs[1], title: "P2", windowIDs: [w2], activeTabIndex: 0)
        container.bentoPaneStatesByStageDisplay[sdKey] = paneMap

        let shown = container.snapWheelController.show(
            atAppKitPoint: CGPoint(x: 400, y: 400),
            monitor: mainMonitor,
            targetWindowID: w1
        )
        #expect(shown == true)
        let adapted = container.snapWheelController.viewModel.configuration
        #expect(adapted.sectors.allSatisfy { if case .moveToPane = $0.action { return true }; return false })
        #expect(adapted.outerSectors[0].action == SnapWheelActionTarget.togglePaneZoom)
        #expect(adapted.outerSectors[0].localizedLabel(language: .english) == "Fullscreen Tab Group")
        #expect(adapted.outerSectors[5].localizedLabel(language: .english).contains("TabStack"))

        let prevLang = container.preferencesStore.languageOverride
        defer { container.preferencesStore.languageOverride = prevLang }
        container.preferencesStore.languageOverride = .english
        let adaptedEN = container.injectedLiveStagesConfiguration(from: .twoRingPreset, monitor: mainMonitor, targetWindowID: w1)
        #expect(adaptedEN.outerSectors[5].localizedLabel(language: .english) == "Layout & Presets… (TabStack)")

        container.preferencesStore.languageOverride = .simplifiedChinese
        _ = try container.stageManager.setStageMode(id: activeStageID, mode: .native)
        let adaptedZHNative = container.injectedLiveStagesConfiguration(from: .twoRingPreset, monitor: mainMonitor, targetWindowID: w1)
        #expect(adaptedZHNative.outerSectors[5].localizedLabel(language: .simplifiedChinese) == "模式与布局… (macOS 原生)")
        _ = try container.stageManager.setStageMode(id: activeStageID, mode: .tabbedLayout)
        container.preferencesStore.languageOverride = prevLang

        #expect(adapted.sectors[2].isEnabled == true)
        #expect(adapted.sectors[0].isEnabled == false)
        #expect(adapted.sectors[0].disabledReason != nil)

        let center = container.snapWheelController.wheelCenterAppKitPoint
        let innerMidR = (adapted.deadZoneRadius + adapted.innerRingRadius) / 2.0
        let northAngle = SnapWheelGeometry.sectorCenterAngle(index: 0, totalSectors: 8)
        container.snapWheelController.handlePointerMoved(
            localAppKitPoint: CGPoint(x: innerMidR * sin(northAngle), y: innerMidR * cos(northAngle))
        )
        let disabledOutcome = await container.snapWheelController.commitSelection()
        if case .cancelled = disabledOutcome { } else {
            Issue.record("Expected disabled sector commit to .cancelled, got \(disabledOutcome)")
        }

        _ = container.snapWheelController.show(atAppKitPoint: center, monitor: mainMonitor, targetWindowID: w1)
        let eastAngle = SnapWheelGeometry.sectorCenterAngle(index: 2, totalSectors: 8)
        container.snapWheelController.handlePointerMoved(
            localAppKitPoint: CGPoint(x: innerMidR * sin(eastAngle), y: innerMidR * cos(eastAngle))
        )
        #expect(container.snapOverlayController.isShowing == true)
        let eastOutcome = await container.snapWheelController.commitSelection()
        if case let .execute(action, _) = eastOutcome {
            #expect(action == .moveToPane(direction: .east))
        } else {
            Issue.record("Expected .execute(.moveToPane(.east)), got \(eastOutcome)")
        }
        let updatedPanes = container.bentoPaneStatesByStageDisplay[sdKey]
        #expect(updatedPanes?[paneIDs[0]]?.windowIDs == [w3])
        #expect(updatedPanes?[paneIDs[1]]?.windowIDs.contains(w1) == true)

        let zoomed = await container.togglePaneZoomForSnapWheel(windowID: w1, on: mainMonitor)
        #expect(zoomed == true)
        #expect(container.zoomedPaneIDByStageDisplay[sdKey] == paneIDs[1])
        let zoomedWheel = container.injectedLiveStagesConfiguration(from: .twoRingPreset, monitor: mainMonitor, targetWindowID: w1)
        #expect(zoomedWheel.outerSectors[0].localizedLabel(language: .english) == "Restore Tab Group")
        _ = await container.togglePaneZoomForSnapWheel(windowID: w1, on: mainMonitor)
        #expect(container.zoomedPaneIDByStageDisplay[sdKey] == nil)

        // Feature #17: Merged `Send to…` has Stage targets + Multi-display targets
        let sendToSector = try #require(
            adapted.outerSectors.first(where: { $0.id == SnapWheelConfiguration.moveToStageSubmenuSectorID })
        )
        #expect(sendToSector.localizedLabel(language: .english) == "Send to…")
        #expect(sendToSector.localizedLabel(language: .simplifiedChinese) == "发送到…")
        #expect(sendToSector.subItems.count <= SnapWheelConfiguration.maxSubItemCount)
        let displayTargets = sendToSector.subItems.filter {
            if case .moveToDisplay = $0.action { return true }
            return false
        }
        #expect(displayTargets.count == 2)
        for item in displayTargets {
            let roundtripped = SnapWheelActionTarget(actionIdentifier: item.action.actionIdentifier)
            #expect(roundtripped == item.action)
        }
        let secondDisplayItem = try #require(displayTargets.first(where: {
            if case let .moveToDisplay(key, _) = $0.action { return key == secondMonitor.stableKey }
            return false
        }))
        #expect(secondDisplayItem.isEnabled == true)

        container.tabStackHiddenWindowIDs.insert(w1)
        let movedDisplay = await container.moveWindow(w1, toDisplayKey: secondMonitor.stableKey)
        #expect(movedDisplay == true)
        #expect(!container.tabStackHiddenWindowIDs.contains(w1))
        let latestFrame = try #require(container.windowTracker.window(for: w1)?.frame)
        #expect(secondMonitor.frame.intersects(latestFrame))

        let customConfig = SnapWheelConfiguration.defaultPreset
        let transformedCustom = container.injectedLiveStagesConfiguration(from: customConfig, monitor: mainMonitor, targetWindowID: w3)
        #expect(transformedCustom.sectors == customConfig.sectors)
    }

    // MARK: - Feature #18: Window Behavior Rules, Precedence, Reconciliation & Popover Entry Points

    @Test("F18: WindowBehaviorRules precedence & persistent CRUD roundtrip")
    func windowBehaviorPrecedenceAndBackupRoundtrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("OpenStageF18-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let durable = DurableFile(useFullFsync: false)
        let store = AppRoutingRuleStore(paths: paths, durableFile: durable)

        let bundle = "com.apple.Safari"
        let anyRule = WindowBehaviorRuleRecord(appBundleID: bundle, titleMatchKind: WindowTitleMatchKindRecord.any, behavior: .manageInLayout)
        let containsRule = WindowBehaviorRuleRecord(appBundleID: bundle, titleMatchKind: WindowTitleMatchKindRecord.contains, titlePattern: "Download", behavior: .keepFloating)
        let regexRule = WindowBehaviorRuleRecord(appBundleID: bundle, titleMatchKind: WindowTitleMatchKindRecord.regex, titlePattern: "^Downloads$", behavior: .manageInLayout)
        let exactRule = WindowBehaviorRuleRecord(appBundleID: bundle, titleMatchKind: WindowTitleMatchKindRecord.exact, titlePattern: "Downloads", behavior: .keepFloating)
        try store.upsertWindowBehaviorRule(anyRule)
        try store.upsertWindowBehaviorRule(containsRule)
        try store.upsertWindowBehaviorRule(regexRule)
        try store.upsertWindowBehaviorRule(exactRule)

        let rules = WindowBehaviorRules(rulesRecord: store.exportRulesRecord())
        let candidate = WindowLayoutCandidate(windowID: WindowID(901), pid: 90, bundleIdentifier: bundle, title: "Downloads")

        // Precedence: exact > regex > contains > any
        let dExact = rules.evaluate(candidate, stageMode: .tabbedLayout)
        #expect(dExact.disposition == .float)

        // Runtime override beats persistent exact rule
        rules.setWindowBehaviorOverride(.manageInLayout, for: WindowID(901))
        let dRuntimeManage = rules.evaluate(candidate, stageMode: .tabbedLayout)
        #expect(dRuntimeManage.disposition == .tile)

        rules.setWindowBehaviorOverride(.keepFloating, for: WindowID(901))
        let dRuntimeFloat = rules.evaluate(candidate, stageMode: .tabbedLayout)
        #expect(dRuntimeFloat.disposition == .float)
        #expect(dRuntimeFloat.reason == "window has runtime float override")

        let minimized = WindowLayoutCandidate(windowID: WindowID(901), pid: 90, bundleIdentifier: bundle, title: "Downloads", isMinimized: true)
        #expect(rules.evaluate(minimized, stageMode: .tabbedLayout).disposition == .exclude)

        let legacyRoutingJSON = """
        {
          "schemaVersion": 1,
          "updatedAt": "2026-01-01T00:00:00Z",
          "routingRules": [],
          "popupBundleIDs": [],
          "stageExcludedBundleIDs": [],
          "tileIgnoredBundleIDs": [],
          "floatingBundleIDs": [],
          "centeredBundleIDs": []
        }
        """.data(using: .utf8)!
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decodedLegacy = try decoder.decode(AppRoutingRulesRecord.self, from: legacyRoutingJSON)
        #expect(decodedLegacy.windowBehaviorRules.isEmpty)

        let reloadedStore = AppRoutingRuleStore(paths: paths, durableFile: durable)
        _ = try reloadedStore.load()
        #expect(reloadedStore.allWindowBehaviorRules().count == 4)
        #expect(try reloadedStore.deleteWindowBehaviorRule(id: exactRule.id) == true)
        #expect(reloadedStore.allWindowBehaviorRules().count == 3)
    }

    @Test("F18: ToggleWindowFloat, BentoBox & TabStack transition, Popover 3 entry points & Settings CRUD")
    func windowBehaviorTransitionsPopoverAndSettingsUI() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container

        let pid: pid_t = 8001
        let w1 = WindowID(80011)
        let w2 = WindowID(80012)
        let initialFrame1 = CGRect(x: 120, y: 120, width: 640, height: 480)
        let initialFrame2 = CGRect(x: 200, y: 150, width: 640, height: 480)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.example.notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "Scratchpad", frame: initialFrame1, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid, title: "Outline", frame: initialFrame2, isMain: false, isFocused: false)
        ], for: pid)

        container.preferencesStore.tilingAutoBSPEnabled = false
        await container.start()
        let activeStageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: activeStageID, mode: .bentoBox)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        await container.dispatchShortcutAction(.toggleWindowFloat)
        #expect(container.windowBehaviorDecision(for: w1)?.disposition == .float)
        #expect(container.windowBehaviorDecision(for: w1)?.reason == "window has runtime float override")

        let sigFloat = container.currentLayoutSignature()
        #expect(sigFloat?.windows.first(where: { $0.windowID == w1 })?.disposition == .float)

        _ = try container.stageManager.setStageMode(id: activeStageID, mode: .tabbedLayout)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        await container.dispatchShortcutAction(.toggleWindowFloat)
        #expect(container.windowBehaviorDecision(for: w1)?.isTileEligible == true)
        #expect(container.lastFloatingFrameByWindowID[w1] != nil)

        container.tabStackHiddenWindowIDs.insert(w1)

        // Entry 1: SnapWheel Window… includes Window Behavior…
        let wheelConfig = container.injectedLiveStagesConfiguration(from: .twoRingPreset, monitor: container.activeNonMirroredMonitors().first, targetWindowID: w1)
        let windowMenu = wheelConfig.outerSectors[2].subItems
        #expect(windowMenu.contains(where: { $0.action == .openWindowBehaviorPopover }))
        let behaviorExecuted = await container.snapWheelActionExecutor.execute(.openWindowBehaviorPopover, targetWindowID: w1, monitor: container.activeNonMirroredMonitors().first)
        #expect(behaviorExecuted == true)
        #expect(container.windowBehaviorPopoverController.isShowing == true)
        #expect(container.windowBehaviorPopoverController.activeContext?.windowID == w1)
        #expect(container.windowBehaviorPopoverController.activePanel?.level == .popUpMenu)
        #expect(container.windowBehaviorPopoverController.activePanel?.canBecomeKey == true)
        container.windowBehaviorPopoverController.dismiss()

        // Entry 2: PresetPaneTabOverlay & NativeTabGroupStripOverlay callbacks
        container.presetPaneTabOverlayController.onWindowBehavior?(w1)
        #expect(container.windowBehaviorPopoverController.isShowing == true)
        container.windowBehaviorPopoverController.dismiss()
        container.nativeTabGroupStripOverlayController.onWindowBehavior?(w1)
        #expect(container.windowBehaviorPopoverController.isShowing == true)
        container.windowBehaviorPopoverController.dismiss()

        // Entry 3: StagesBar & MenuBar callbacks
        container.stagesBarController.onWindowBehavior?(w1)
        #expect(container.windowBehaviorPopoverController.isShowing == true)
        container.windowBehaviorPopoverController.dismiss()
        container.menuBarManager.onOpenWindowBehavior?(w1)
        #expect(container.windowBehaviorPopoverController.isShowing == true)

        let rule = WindowBehaviorRuleRecord(
            appBundleID: "com.example.notes",
            titleMatchKind: WindowTitleMatchKindRecord.exact,
            titlePattern: "Scratchpad",
            behavior: .keepFloating
        )
        container.windowBehaviorPopoverController.onSavePersistentRule?(rule, w1)
        try await Task.sleep(for: .milliseconds(80))
        #expect(container.windowBehaviorDecision(for: w1)?.disposition == .float)
        #expect(!container.tabStackHiddenWindowIDs.contains(w1))
        #expect(container.settingsViewModel.windowBehaviorRulesList().contains(where: { $0.id == rule.id }))
        container.windowBehaviorPopoverController.dismiss()

        container.windowBehaviorPopoverController.onManageAllRules?()
        #expect(container.settingsViewModel.selectedPanel == .apps)
        #expect(container.settingsViewModel.selectedAppsTab == .windowRules)
        #expect(SettingsPanelID.allCases.count == 12)
        #expect(ShortcutAction.allCases.count == 68)

        container.settingsViewModel.deleteWindowBehaviorRule(id: rule.id)
        try await Task.sleep(for: .milliseconds(80))
        #expect(container.settingsViewModel.windowBehaviorRulesList().isEmpty)
        #expect(container.windowBehaviorDecision(for: w1)?.isTileEligible == true)
    }

    // MARK: - Iteration 2 Regression & Coverage Tests

    private static func collectAllSubviews(in root: NSView) -> [NSView] {
        var result: [NSView] = [root]
        for child in root.subviews {
            result.append(contentsOf: collectAllSubviews(in: child))
        }
        return result
    }

    @Test("R2 #2: WindowBehaviorPopover resets SwiftUI @State across consecutive window presentations without dismiss")
    func windowBehaviorPopoverResetsStateAcrossWindowSwitches() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let controller = harness.container.windowBehaviorPopoverController

        let ruleA = WindowBehaviorRuleRecord(
            appBundleID: "com.example.alpha",
            appName: "AlphaApp",
            titleMatchKind: .exact,
            titlePattern: "Alpha Pattern",
            behavior: .keepFloating
        )
        let ctxA = WindowBehaviorTargetContext(
            windowID: WindowID(9101),
            title: "Alpha Window",
            bundleIdentifier: "com.example.alpha",
            appName: "AlphaApp",
            inspection: WindowBehaviorInspection(
                effectiveMode: .keepFloating,
                disposition: .float,
                source: .persistentRule(ruleA),
                matchedRule: ruleA,
                runtimeOverride: nil,
                reason: "rule"
            )
        )

        let ruleB = WindowBehaviorRuleRecord(
            appBundleID: "com.example.beta",
            appName: "BetaApp",
            titleMatchKind: .regex,
            titlePattern: "^Beta.*$",
            behavior: .manageInLayout
        )
        let ctxB = WindowBehaviorTargetContext(
            windowID: WindowID(9102),
            title: "Beta Window",
            bundleIdentifier: "com.example.beta",
            appName: "BetaApp",
            inspection: WindowBehaviorInspection(
                effectiveMode: .manageInLayout,
                disposition: .tile,
                source: .persistentRule(ruleB),
                matchedRule: ruleB,
                runtimeOverride: nil,
                reason: "rule"
            )
        )

        controller.show(context: ctxA, anchorAppKitPoint: CGPoint(x: 400, y: 400), language: .english)
        let firstPresentationID = controller.activePresentationID
        let panel = try #require(controller.activePanel)
        let content = try #require(panel.contentView)
        content.frame = NSRect(origin: .zero, size: WindowBehaviorPopoverController.defaultSize)
        content.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(30))

        let viewsA = Self.collectAllSubviews(in: content)
        let textFieldsA = viewsA.compactMap { $0 as? NSTextField }.filter(\.isEditable).map(\.stringValue)
        let segmentedA = viewsA.compactMap { $0 as? NSSegmentedControl }
        #expect(textFieldsA.contains("Alpha Pattern"))
        let hasSegmentedA2 = segmentedA.contains { $0.segmentCount == 3 && $0.selectedSegment == 2 }
        #expect(hasSegmentedA2)

        // Immediately switch to Window B while Window A's popover is still open
        controller.show(context: ctxB, anchorAppKitPoint: CGPoint(x: 450, y: 450), language: .english)
        #expect(controller.isShowing == true)
        #expect(controller.activeContext?.windowID == WindowID(9102))
        #expect(controller.activePresentationID != firstPresentationID)

        content.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(30))

        let viewsB = Self.collectAllSubviews(in: content)
        let textFieldsB = viewsB.compactMap { $0 as? NSTextField }.filter(\.isEditable).map(\.stringValue)
        let segmentedB = viewsB.compactMap { $0 as? NSSegmentedControl }
        #expect(!textFieldsB.contains("Alpha Pattern"))
        #expect(textFieldsB.contains("^Beta.*$"))
        let hasSegmentedB1 = segmentedB.contains { $0.segmentCount == 3 && $0.selectedSegment == 1 }
        #expect(hasSegmentedB1)

        // updateContext also refreshes presentation identity & rendered view
        let ctxC = WindowBehaviorTargetContext(
            windowID: WindowID(9103),
            title: "Gamma Window",
            bundleIdentifier: "com.example.gamma",
            appName: "GammaApp",
            inspection: WindowBehaviorInspection(
                effectiveMode: .automatic,
                disposition: .tile,
                source: .automaticDefault,
                matchedRule: nil,
                runtimeOverride: nil,
                reason: "auto"
            )
        )
        let secondPresentationID = controller.activePresentationID
        controller.updateContext(ctxC)
        #expect(controller.activePresentationID != secondPresentationID)
        content.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(30))
        let viewsC = Self.collectAllSubviews(in: content)
        let textFieldsC = viewsC.compactMap { $0 as? NSTextField }.filter(\.isEditable).map(\.stringValue)
        let segmentedC = viewsC.compactMap { $0 as? NSSegmentedControl }
        #expect(!textFieldsC.contains("^Beta.*$"))
        #expect(textFieldsC.isEmpty)
        let resetSegmentedCount = segmentedC.filter { $0.segmentCount == 3 && $0.selectedSegment == 0 }.count
        #expect(resetSegmentedCount == 2)
        controller.dismiss()
    }

    @Test("R2 #3: SnapWheel capsule avoids 6 o'clock submenu overlap and stays inside circular mask at max custom radii")
    func snapWheelCapsuleAvoidsSixOClockOverlapAndMaskClipping() {
        let twoRing = SnapWheelConfiguration.twoRingPreset
        let twoRingDefault = SnapWheelView.capsulePlacement(for: twoRing, selection: .deadZone)
        #expect(twoRingDefault.isTopAnchored == false)
        #expect(twoRingDefault.centerY == 442.0)
        #expect(twoRingDefault.maxWidth <= 266.0)
        #expect(twoRingDefault.maxWidth < twoRingDefault.chordWidthAtCapsuleEdge)

        // 6 o'clock submenu (Switch Stage…, index 4) expands [424, 484] at bottom; capsule shifts to top [43, 73]
        let twoRing6Armed = SnapWheelView.capsulePlacement(
            for: twoRing,
            selection: .outerRing(index: 4, enteredAt: 100, submenuArmed: true)
        )
        #expect(twoRing6Armed.isTopAnchored == true)
        #expect(twoRing6Armed.centerY == 58.0)
        #expect(twoRing6Armed.centerY + 15.0 < 250.0 + twoRing.outerRingRadius + 4.0)
        #expect(twoRing6Armed.maxWidth < twoRing6Armed.chordWidthAtCapsuleEdge)

        let twoRing6Sub = SnapWheelView.capsulePlacement(
            for: twoRing,
            selection: .outerRingSubmenu(parentIndex: 4, subIndex: 0, lockedAt: 100)
        )
        #expect(twoRing6Sub.isTopAnchored == true)
        #expect(twoRing6Sub.centerY == 58.0)

        // defaultPreset (352x352): 6 o'clock submenu (Bottom / Center, index 4) expands [252, 336]; capsule shifts to y = 82 ([67, 97])
        let singleRing = SnapWheelConfiguration.defaultPreset
        let singleRing6 = SnapWheelView.capsulePlacement(
            for: singleRing,
            selection: .outerSubmenu(parentIndex: 4, subIndex: 0, lockedAt: 100)
        )
        #expect(singleRing6.isTopAnchored == true)
        #expect(singleRing6.centerY == 82.0)
        #expect(singleRing6.centerY + 15.0 < 176.0 + singleRing.innerRingRadius + 4.0)
        #expect(singleRing6.maxWidth < singleRing6.chordWidthAtCapsuleEdge)

        // Max custom radii (outerRingRadius=260, submenuBandWidth=36 => diameter=624, chord at y=594+15 is ~191.2pt)
        var maxCustom = twoRing
        maxCustom.outerRingRadius = 260.0
        maxCustom.submenuBandWidth = 36.0
        let customBottom = SnapWheelView.capsulePlacement(for: maxCustom, selection: .deadZone)
        #expect(customBottom.isTopAnchored == false)
        #expect(customBottom.centerY == 594.0)
        #expect(customBottom.chordWidthAtCapsuleEdge < 200.0)
        #expect(customBottom.maxWidth < customBottom.chordWidthAtCapsuleEdge)

        let customTop = SnapWheelView.capsulePlacement(
            for: maxCustom,
            selection: .outerRingSubmenu(parentIndex: 4, subIndex: 0, lockedAt: 100)
        )
        #expect(customTop.isTopAnchored == true)
        #expect(customTop.centerY == 30.0)
        #expect(customTop.maxWidth < customTop.chordWidthAtCapsuleEdge)

        let hosted = NSHostingView(
            rootView: SnapWheelView(
                configuration: maxCustom,
                selectionState: .outerRingSubmenu(parentIndex: 4, subIndex: 0, lockedAt: 100)
            )
            .environment(\.openStageForceVisualEffectFallback, true)
        )
        hosted.frame = NSRect(x: 0, y: 0, width: 624, height: 624)
        hosted.layoutSubtreeIfNeeded()
        #expect(countSystemGlassViews(in: hosted) == 1)
    }

    @Test("R2 #4: User-customized twoRingPreset sectors (keeping built-in UUIDs) are preserved in TabStack mode")
    func userEditedTwoRingPresetPreservedInTabStackMode() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container

        try container.snapWheelConfigStore.update(.twoRingPreset, persist: true)
        await container.start()
        let activeStageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: activeStageID, mode: .tabbedLayout)
        let monitor = try #require(container.activeNonMirroredMonitors().first)

        let editorVM = SnapWheelEditorViewModel(configStore: container.snapWheelConfigStore)
        let inner0ID = SnapWheelConfiguration.twoRingPreset.sectors[0].id
        editorVM.updateSector(id: inner0ID, label: "UserRenamed", iconName: "bolt", action: .snapZone(.maximize))
        try editorVM.save()

        var customized = editorVM.draft
        customized.outerSectors[0].label = "CustomRetile"
        customized.outerSectors[0].action = .shortcut(.retileStage)

        let adapted = container.injectedLiveStagesConfiguration(from: customized, monitor: monitor, targetWindowID: nil)
        #expect(adapted.sectors[0].id == inner0ID)
        #expect(adapted.sectors[0].label == "UserRenamed")
        #expect(adapted.sectors[0].iconName == "bolt")
        #expect(adapted.sectors[0].action == .snapZone(.maximize))
        #expect(adapted.sectors[1].action == .moveToPane(direction: .northEast))
        #expect(adapted.outerSectors[0].label == "CustomRetile")
        #expect(adapted.outerSectors[0].action == .shortcut(.retileStage))
    }

    @Test("R2 #5: Empty stages still inject Send to… display targets, Window Behavior…, and Window Modes…")
    func emptyStagesStillInjectDisplayTargetsAndWindowBehavior() async {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        _ = await container.monitorManager.refresh()

        #expect(container.stageManager.stages.isEmpty)
        let monitors = container.activeNonMirroredMonitors()
        #expect(monitors.count == 2)

        container.preferencesStore.languageOverride = .english
        let adapted = container.injectedLiveStagesConfiguration(from: .twoRingPreset, monitor: monitors.first, targetWindowID: nil)
        #expect(adapted.validate().isEmpty)

        let sendTo = adapted.outerSectors.first(where: { $0.id == SnapWheelConfiguration.moveToStageSubmenuSectorID })
        let displayTargets = sendTo?.subItems.filter {
            if case .moveToDisplay = $0.action { return true }
            return false
        } ?? []
        #expect(displayTargets.count == 2)
        #expect(sendTo?.subItems.contains(where: { $0.action == .shortcut(.moveFocusedWindowToNewStage) }) == true)

        let windowActions = adapted.outerSectors[2].subItems
        #expect(windowActions.contains(where: { $0.action == .openWindowBehaviorPopover }))
        #expect(adapted.outerSectors[5].localizedLabel(language: .english).contains("macOS Native"))
    }

    @Test("R2 #6: First tile->float restores clamped savedNativeFramesByStage & SettingsViewModel Window Rules CRUD + SnapWheel haptics UI")
    func firstFloatRestoresSavedNativeFrameAndSettingsUICoverage() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container

        let pid: pid_t = 8201
        let w1 = WindowID(82011)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.example.editor", localizedName: "Editor", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "Draft.txt", frame: CGRect(x: 40, y: 40, width: 500, height: 500), isMain: true, isFocused: true)
        ], for: pid)

        await container.start()
        let stageID = try #require(container.stageManager.activeStageID)
        let monitor = try #require(container.activeNonMirroredMonitors().first)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .bentoBox)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        // Simulate a window that has never floated before (`lastFloatingFrameByWindowID[w1] == nil`)
        // with a pre-tile saved native frame extending beyond the right edge of `monitor.safeAreaFrame`.
        container.lastFloatingFrameByWindowID.removeAll()
        let oversizedNativeFrame = CGRect(
            x: monitor.safeAreaFrame.maxX - 200,
            y: monitor.safeAreaFrame.minY + 40,
            width: 600,
            height: 450
        )
        container.savedNativeFramesByStage[stageID] = [w1: oversizedNativeFrame]
        let expectedClamped = LayoutGeometry.clampRect(oversizedNativeFrame, within: monitor.safeAreaFrame)

        await container.dispatchShortcutAction(.toggleWindowFloat)
        #expect(container.windowBehaviorDecision(for: w1)?.disposition == .float)
        await container.windowTracker.refreshNow()
        let restoredFrame = try #require(container.windowTracker.window(for: w1)?.frame)
        #expect(restoredFrame == expectedClamped)

        // SettingsViewModel Window Rules CRUD + toggle + regex validation + SnapWheel haptic strength
        let settingsVM = container.settingsViewModel
        #expect(settingsVM.isValidRegexPattern("^Draft.*$") == true)
        #expect(settingsVM.isValidRegexPattern("[unclosed") == false)

        let createdRule = WindowBehaviorRuleRecord(
            appBundleID: "com.example.editor",
            appName: "Editor",
            titleMatchKind: .regex,
            titlePattern: "^Draft.*$",
            behavior: .manageInLayout,
            isEnabled: true
        )
        settingsVM.upsertWindowBehaviorRule(createdRule)
        try await Task.sleep(for: .milliseconds(40))
        #expect(settingsVM.windowBehaviorRulesList().count == 1)

        settingsVM.setWindowBehaviorRuleEnabled(false, id: createdRule.id)
        try await Task.sleep(for: .milliseconds(40))
        #expect(settingsVM.windowBehaviorRulesList().first?.isEnabled == false)

        var updatedRule = createdRule
        updatedRule.behavior = .keepFloating
        updatedRule.isEnabled = true
        settingsVM.upsertWindowBehaviorRule(updatedRule)
        try await Task.sleep(for: .milliseconds(40))
        #expect(settingsVM.windowBehaviorRulesList().first?.behavior == .keepFloating)

        settingsVM.setSessionWindowBehaviorOverride(.manageInLayout, for: w1)
        let hasManageInLayoutOverride = settingsVM.runtimeWindowBehaviorOverrides().contains { $0.windowID == w1 && $0.mode == .manageInLayout }
        #expect(hasManageInLayoutOverride)
        settingsVM.setSessionWindowBehaviorOverride(.automatic, for: w1)
        let hasAnyW1Override = settingsVM.runtimeWindowBehaviorOverrides().contains { $0.windowID == w1 }
        #expect(!hasAnyW1Override)

        settingsVM.deleteWindowBehaviorRule(id: createdRule.id)
        try await Task.sleep(for: .milliseconds(40))
        #expect(settingsVM.windowBehaviorRulesList().isEmpty)

        for strength in SnapWheelHapticStrength.allCases {
            settingsVM.updateSnapWheelSettings(hapticStrength: strength)
            #expect(container.snapWheelConfigStore.configuration.hapticStrength == strength)
            #expect(container.snapWheelConfigStore.configuration.enableHaptics == (strength != .off))
            let shown = container.snapWheelController.show(
                atAppKitPoint: CGPoint(x: 400, y: 400),
                monitor: monitor,
                targetWindowID: w1
            )
            #expect(shown == true)
            #expect(container.snapWheelController.hapticTicker.strength == strength)
            #expect(container.snapWheelController.hapticTicker.enableHaptics == (strength != .off))
            container.snapWheelController.dismiss()
        }

        let appsPanelHost = NSHostingView(rootView: AppsSettingsPanel(viewModel: settingsVM))
        appsPanelHost.frame = NSRect(x: 0, y: 0, width: 760, height: 640)
        appsPanelHost.layoutSubtreeIfNeeded()
        #expect(appsPanelHost.fittingSize.height > 0)

        let wheelPanelHost = NSHostingView(rootView: SnapWheelSettingsPanel(viewModel: settingsVM))
        wheelPanelHost.frame = NSRect(x: 0, y: 0, width: 760, height: 640)
        wheelPanelHost.layoutSubtreeIfNeeded()
        #expect(wheelPanelHost.fittingSize.height > 0)
    }

    // MARK: - Iteration 3 Remediation Tests (Challenger R2 Findings)

    @Test("R3 #1: User-renamed built-in SnapWheel sectors preserve custom label via localizedLabel() across save/reload")
    func userRenamedBuiltInSectorPreservesCustomLabelAcrossSaveReload() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("OpenStageR3L10n-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let durable = DurableFile(useFullFsync: false)
        let store = SnapWheelConfigStore(
            paths: paths,
            durableFile: durable,
            initialConfiguration: .twoRingPreset,
            fallbackConfiguration: .twoRingPreset
        )

        let editorVM = SnapWheelEditorViewModel(configStore: store)
        let inner0ID = SnapWheelConfiguration.twoRingPreset.sectors[0].id
        editorVM.updateSector(id: inner0ID, label: "CustomTop", iconName: "bolt", action: .snapZone(.maximize))

        // Unsaved in-memory draft immediately reflects custom label in both locales
        #expect(editorVM.draft.sectors[0].localizedLabel(language: .english) == "CustomTop")
        #expect(editorVM.draft.sectors[0].localizedLabel(language: .simplifiedChinese) == "CustomTop")
        try editorVM.save()

        // Reload via SnapWheelConfigStore / SnapWheelSectorRecord JSON roundtrip
        let reloadedStore = SnapWheelConfigStore(
            paths: paths,
            durableFile: durable,
            initialConfiguration: .defaultPreset,
            fallbackConfiguration: .twoRingPreset
        )
        _ = try reloadedStore.load()
        let reloaded = reloadedStore.configuration
        #expect(reloaded.sectors[0].id == inner0ID)
        #expect(reloaded.sectors[0].label == "CustomTop")
        #expect(reloaded.sectors[0].localizedLabel(language: .english) == "CustomTop")
        #expect(reloaded.sectors[0].localizedLabel(language: .simplifiedChinese) == "CustomTop")

        // Unmodified built-in sectors and sub-items continue to localize cleanly in EN and zh-Hans
        #expect(reloaded.sectors[1].localizedLabel(language: .english) == "Top Right")
        #expect(reloaded.sectors[1].localizedLabel(language: .simplifiedChinese) == "右上角")
        #expect(reloaded.outerSectors[1].localizedLabel(language: .english) == "Proportions…")
        #expect(reloaded.outerSectors[1].localizedLabel(language: .simplifiedChinese) == "比例分屏…")
        #expect(reloaded.outerSectors[1].subItems[0].localizedLabel(language: .english) == "Left Third")
        #expect(reloaded.outerSectors[1].subItems[0].localizedLabel(language: .simplifiedChinese) == "左侧三分之一")
        #expect(reloaded.outerSectors[2].localizedLabel(language: .english) == "Window…")
        #expect(reloaded.outerSectors[2].localizedLabel(language: .simplifiedChinese) == "窗口控制…")
        #expect(reloaded.outerSectors[5].localizedLabel(language: .english) == "Layout & Presets…")
        #expect(reloaded.outerSectors[5].localizedLabel(language: .simplifiedChinese) == "模式与布局…")

        // Also test sub-item rename & record roundtrip (on defaultPreset inner sub-item via updateSubItem)
        let defaultStore = SnapWheelConfigStore(
            fileURL: dir.appendingPathComponent("default-snap.json"),
            durableFile: durable,
            initialConfiguration: .defaultPreset,
            fallbackConfiguration: .defaultPreset
        )
        let defaultEditor = SnapWheelEditorViewModel(configStore: defaultStore)
        let parent0ID = SnapWheelConfiguration.defaultPreset.sectors[0].id
        let sub0ID = SnapWheelConfiguration.defaultPreset.sectors[0].subItems[0].id
        defaultEditor.updateSubItem(sectorID: parent0ID, subItemID: sub0ID, label: "MyCustomMax")
        try defaultEditor.save()
        let reloadedDefaultStore = SnapWheelConfigStore(
            fileURL: dir.appendingPathComponent("default-snap.json"),
            durableFile: durable,
            initialConfiguration: .defaultPreset,
            fallbackConfiguration: .defaultPreset
        )
        _ = try reloadedDefaultStore.load()
        let reloadedSub = reloadedDefaultStore.configuration.sectors[0].subItems[0]
        #expect(reloadedSub.localizedLabel(language: .english) == "MyCustomMax")
        #expect(reloadedSub.localizedLabel(language: .simplifiedChinese) == "MyCustomMax")
        #expect(reloadedDefaultStore.configuration.sectors[0].subItems[1].localizedLabel(language: .simplifiedChinese) == "接近最大化")
    }

    private static func submenuWedgeOverlapsCapsule(
        config: SnapWheelConfiguration,
        parentIndex: Int,
        placement: SnapWheelView.SnapWheelCapsulePlacement,
        hasDisabledReason: Bool
    ) -> Bool {
        let isTwoRing = !config.outerSectors.isEmpty
        let bandWidth = isTwoRing ? config.submenuBandWidth : max(0, config.outerRingRadius - config.innerRingRadius)
        let diameter = SnapWheelFixedBoundsLayout.fixedOuterDiameter(
            baseRingRadius: config.baseRingRadius,
            submenuBandWidth: bandWidth,
            padding: SnapWheelView.wheelPadding * 0.5
        )
        let radius = diameter / 2.0
        let center = CGPoint(x: radius, y: radius)
        let halfH: CGFloat = hasDisabledReason ? 20.0 : 15.0
        let capRect = CGRect(
            x: center.x - placement.maxWidth / 2.0,
            y: placement.centerY - halfH,
            width: placement.maxWidth,
            height: halfH * 2.0
        )

        let totalSectors = isTwoRing ? config.outerSectors.count : config.sectors.count
        let range = SnapWheelGeometry.sectorAngleRange(index: parentIndex, totalSectors: totalSectors)
        let innerR = isTwoRing ? (config.outerRingRadius + 4.0) : (config.innerRingRadius + 4.0)
        let outerR = isTwoRing ? (config.outerRingRadius + config.submenuBandWidth) : config.outerRingRadius

        let angleSteps = 48
        let radialSteps = 12
        for i in 0...angleSteps {
            let theta = range.startAngle + (range.endAngle - range.startAngle) * (Double(i) / Double(angleSteps))
            let swiftUIAngle = theta - .pi / 2.0
            for j in 0...radialSteps {
                let r = innerR + (outerR - innerR) * (CGFloat(j) / CGFloat(radialSteps))
                let pt = CGPoint(
                    x: center.x + r * CGFloat(cos(swiftUIAngle)),
                    y: center.y + r * CGFloat(sin(swiftUIAngle))
                )
                if capRect.contains(pt) {
                    return true
                }
            }
        }
        return false
    }

    @Test("R3 #2: Custom 6-sector outer ring flips 120°/240° capsule to top with zero overlap across 4..8 sector configs")
    func customOuterSectorCountsAvoidCapsuleSubmenuOverlap() {
        let twoRing = SnapWheelConfiguration.twoRingPreset

        // 1. Built-in 8-sector twoRingPreset invariants:
        //    12:00 (0), 1:30 (1), 3:00 (2), 9:00 (6), 10:30 (7) stay bottom; 4:30 (3), 6:00 (4), 7:30 (5) flip top.
        for hasDisabledReason in [false, true] {
            for idx in 0..<twoRing.outerSectors.count {
                var cfg = twoRing
                if cfg.outerSectors[idx].subItems.isEmpty {
                    cfg.outerSectors[idx].subItems = [
                        SnapWheelSector(orderIndex: 0, label: "Sub", action: .snapZone(.center))
                    ]
                }
                let placement = SnapWheelView.capsulePlacement(
                    for: cfg,
                    selection: .outerRingSubmenu(parentIndex: idx, subIndex: 0, lockedAt: 100),
                    hasDisabledReason: hasDisabledReason
                )
                let expectedTop = [3, 4, 5].contains(idx)
                #expect(placement.isTopAnchored == expectedTop, "twoRingPreset idx=\(idx) disabled=\(hasDisabledReason)")
                #expect(placement.maxWidth < placement.chordWidthAtCapsuleEdge)
                #expect(!Self.submenuWedgeOverlapsCapsule(
                    config: cfg,
                    parentIndex: idx,
                    placement: placement,
                    hasDisabledReason: hasDisabledReason
                ))
            }
        }

        // 2. Custom 6-sector outer ring: indices 2 (120°) and 4 (240°) MUST flip to isTopAnchored == true with 0 overlap
        var sixSector = twoRing
        sixSector.outerSectors = (0..<6).map { idx in
            SnapWheelSector(
                orderIndex: idx,
                label: "Outer \(idx)",
                action: .submenuOnly,
                subItems: [SnapWheelSector(orderIndex: 0, label: "Sub \(idx)", action: .snapZone(.center))]
            )
        }
        for hasDisabledReason in [false, true] {
            for idx in 0..<6 {
                let placement = SnapWheelView.capsulePlacement(
                    for: sixSector,
                    selection: .outerRingSubmenu(parentIndex: idx, subIndex: 0, lockedAt: 100),
                    hasDisabledReason: hasDisabledReason
                )
                let expectedTop = [2, 3, 4].contains(idx)
                #expect(placement.isTopAnchored == expectedTop, "6-sector idx=\(idx) disabled=\(hasDisabledReason)")
                #expect(placement.maxWidth < placement.chordWidthAtCapsuleEdge)
                #expect(!Self.submenuWedgeOverlapsCapsule(
                    config: sixSector,
                    parentIndex: idx,
                    placement: placement,
                    hasDisabledReason: hasDisabledReason
                ))
            }
        }

        // 3. Sweep 4, 5, 6, 7, 8 outer sectors across twoRingPreset & maxCustom (260+36), plus defaultPreset (5..8)
        var maxCustomBase = twoRing
        maxCustomBase.outerRingRadius = 260.0
        maxCustomBase.submenuBandWidth = 36.0

        for base in [twoRing, maxCustomBase] {
            for count in 4...8 {
                var cfg = base
                cfg.outerSectors = (0..<count).map { idx in
                    SnapWheelSector(
                        orderIndex: idx,
                        label: "O\(idx)",
                        action: .submenuOnly,
                        subItems: [SnapWheelSector(orderIndex: 0, label: "S\(idx)", action: .snapZone(.center))]
                    )
                }
                for hasDisabledReason in [false, true] {
                    for idx in 0..<count {
                        let placement = SnapWheelView.capsulePlacement(
                            for: cfg,
                            selection: .outerRingSubmenu(parentIndex: idx, subIndex: 0, lockedAt: 100),
                            hasDisabledReason: hasDisabledReason
                        )
                        #expect(placement.maxWidth < placement.chordWidthAtCapsuleEdge)
                        #expect(!Self.submenuWedgeOverlapsCapsule(
                            config: cfg,
                            parentIndex: idx,
                            placement: placement,
                            hasDisabledReason: hasDisabledReason
                        ))
                    }
                }
            }
        }

        for count in 5...8 {
            var singleCfg = SnapWheelConfiguration.defaultPreset
            singleCfg.sectors = (0..<count).map { idx in
                SnapWheelSector(
                    orderIndex: idx,
                    label: "I\(idx)",
                    action: .submenuOnly,
                    subItems: [SnapWheelSector(orderIndex: 0, label: "S\(idx)", action: .snapZone(.center))]
                )
            }
            for idx in 0..<count {
                let placement = SnapWheelView.capsulePlacement(
                    for: singleCfg,
                    selection: .outerSubmenu(parentIndex: idx, subIndex: 0, lockedAt: 100)
                )
                #expect(placement.maxWidth < placement.chordWidthAtCapsuleEdge)
                #expect(!Self.submenuWedgeOverlapsCapsule(
                    config: singleCfg,
                    parentIndex: idx,
                    placement: placement,
                    hasDisabledReason: false
                ))
            }
        }
    }
}
