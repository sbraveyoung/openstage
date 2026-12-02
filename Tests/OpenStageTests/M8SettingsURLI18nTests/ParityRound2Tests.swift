@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import Testing

@Suite("Parity Round 2: gestures, native tiling default, StagesBar grouping, two-ring SnapWheel")
struct ParityRound2Tests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ParityRound2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Gestures & shortcuts

    @Test("Default gesture bindings only bind a four-finger tap to the SnapWheel (no macOS system-gesture collisions)")
    func defaultGestureBindingsAreFourFingerTapOnly() {
        let bindings = ShortcutPreset.defaultGestureBindings()
        #expect(bindings.count == 1)
        #expect(bindings.first?.gesture == .fourFingerTap)
        #expect(bindings.first?.action == .showSnapWheel)
    }

    @Test("A four-finger tap frame sequence dispatches showSnapWheel with default bindings")
    func fourFingerTapDispatchesSnapWheel() throws {
        let provider = FakeMultitouchFrameProvider()
        let dispatcher = RecordingActionDispatcher()
        let monitor = RawTrackpadGestureMonitor(
            frameProvider: provider,
            actionDispatcher: dispatcher,
            bindings: ShortcutPreset.defaultGestureBindings()
        )
        try monitor.start()

        let contacts = (0..<4).map { i in
            MultitouchContact(
                id: Int32(i + 1),
                phase: .makeTouch,
                normalizedPosition: CGPoint(x: 0.2 + CGFloat(i) * 0.12, y: 0.5)
            )
        }
        provider.emit(MultitouchFrame(timestamp: 10.01, contacts: contacts))
        provider.emit(MultitouchFrame(timestamp: 10.09, contacts: []))
        #expect(dispatcher.dispatchedActions == [.showSnapWheel])
        // Verify staggered finger lift (4 -> 3 -> 1 -> 0) also dispatches showSnapWheel.
        let staggeredMonitor = RawTrackpadGestureMonitor(
            frameProvider: provider,
            actionDispatcher: dispatcher,
            bindings: ShortcutPreset.defaultGestureBindings()
        )
        try staggeredMonitor.start()
        let baseContacts = (0..<3).map { i in
            MultitouchContact(id: Int32(i + 1), phase: .makeTouch, normalizedPosition: CGPoint(x: 0.2 + CGFloat(i) * 0.12, y: 0.5))
        }
        let allFour = baseContacts + [
            MultitouchContact(id: 4, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.56, y: 0.5))
        ]
        provider.emit(MultitouchFrame(timestamp: 11.00, contacts: baseContacts))
        provider.emit(MultitouchFrame(timestamp: 11.02, contacts: allFour))
        provider.emit(MultitouchFrame(timestamp: 11.08, contacts: Array(allFour.dropLast())))
        provider.emit(MultitouchFrame(timestamp: 11.10, contacts: [allFour[0]]))
        provider.emit(MultitouchFrame(timestamp: 11.12, contacts: []))
        #expect(dispatcher.dispatchedActions == [.showSnapWheel, .showSnapWheel])
        staggeredMonitor.stop()
        monitor.stop()
    }

    @Test("Default preset binds Option+1…5, Option+Arrows, Option+N/X/B/Z, Ctrl+Opt A/S/D/Q/R/W and Option+Cmd J/K/I/L with zero collisions")
    func optionDigitStageShortcuts() {
        let preset = ShortcutPreset.builtIn(.openStageDefault)
        let stage1 = preset.bindings.first { $0.action == .switchToStage1 }
        #expect(stage1?.combo?.keyCode == 18) // kVK_ANSI_1
        #expect(stage1?.combo?.modifiers == [.option])

        let prevStage = preset.bindings.first { $0.action == .previousStage }
        #expect(prevStage?.combo?.keyCode == 123) // kVK_LeftArrow
        #expect(prevStage?.combo?.modifiers == [.option])

        let toggleBar = preset.bindings.first { $0.action == .toggleStagesBar }
        #expect(toggleBar?.combo?.keyCode == 126) // kVK_UpArrow
        #expect(toggleBar?.combo?.modifiers == [.option])

        let cycleMode = preset.bindings.first { $0.action == .cycleWindowMode }
        #expect(cycleMode?.combo?.keyCode == 11) // kVK_ANSI_B
        #expect(cycleMode?.combo?.modifiers == [.option])

        let combos = preset.bindings.compactMap { $0.isEnabled ? $0.combo : nil }
        #expect(Set(combos).count == combos.count)
    }

    @Test("Auto BSP tiling is off by default so native mode never resizes windows")
    func autoBSPDefaultsOff() {
        #expect(TilingConfigRecord().autoBSPEnabled == false)
    }

    // MARK: - Stage window pruning & StagesBar grouping

    @Test("StageManager.pruneWindows drops dead window IDs and keeps live ones")
    @MainActor
    func pruneWindowsRemovesDeadIDs() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 9001, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 9002, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, monitors: [monitor], initialWindows: [w1, w2])
        try await harness.manager.bootstrap()

        #expect(Set(harness.manager.stages.flatMap(\.windows)) == [w1.windowID, w2.windowID])
        #expect(try harness.manager.pruneWindows(notIn: []) == 0)

        let removed = try harness.manager.pruneWindows(notIn: [w1.windowID])
        #expect(removed == 1)
        #expect(Set(harness.manager.stages.flatMap(\.windows)) == [w1.windowID])
    }

    @Test("StageCardViewModel.appGroups collapses multiple windows of one app into a single group")
    func appGroupsCollapseWindowsPerApp() {
        func item(_ id: UInt32, bundle: String, name: String, focused: Bool = false) -> StageCardWindowItem {
            StageCardWindowItem(
                windowID: WindowID(id),
                title: "T\(id)",
                appName: name,
                bundleIdentifier: bundle,
                isFocused: focused,
                isMinimized: false,
                isFullscreen: false
            )
        }
        let card = StageCardViewModel(
            id: StageID(),
            name: "Stage 1",
            mode: .native,
            orderIndex: 0,
            isActive: true,
            isPinned: false,
            windows: [
                item(1, bundle: "com.tencent.xinWeChat", name: "微信"),
                item(2, bundle: "com.apple.Terminal", name: "Terminal"),
                item(3, bundle: "com.tencent.xinWeChat", name: "微信", focused: true)
            ]
        )
        let groups = card.appGroups
        #expect(groups.count == 2)
        #expect(groups[0].windowCount == 2)
        #expect(groups[0].frontmostWindowID == WindowID(3))
        #expect(groups[0].isFocused)
        #expect(groups[1].windowCount == 1)
        #expect(card.windows.count == 3)
    }

    @Test("StagesBarPreviewStyle persists and toggles")
    func previewStylePersistence() {
        let suite = "ParityRound2-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(StagesBarPreviewStyle.load(from: defaults) == .list)
        StagesBarPreviewStyle.thumbnails.save(to: defaults)
        #expect(StagesBarPreviewStyle.load(from: defaults) == .thumbnails)
        #expect(StagesBarPreviewStyle.thumbnails.toggled == .collage)
        #expect(StagesBarPreviewStyle.collage.toggled == .list)
        StagesBarPreviewStyle.collage.save(to: defaults)
        #expect(StagesBarPreviewStyle.load(from: defaults) == .collage)
    }

    // MARK: - Two-ring SnapWheel

    private func point(radius: CGFloat, degreesClockwiseFromTop degrees: Double) -> CGPoint {
        let radians = degrees * .pi / 180.0
        return CGPoint(x: radius * CGFloat(sin(radians)), y: radius * CGFloat(cos(radians)))
    }

    @Test("Two-ring preset: inner ring commits snap zones, outer ring commits actions")
    func twoRingInnerAndOuterCommit() {
        let config = SnapWheelConfiguration.twoRingPreset
        #expect(config.validate().isEmpty)
        #expect(config.sectors.count == 8)
        #expect(config.outerSectors.count == 8)
        #expect(config.wheelExtentRadius == config.outerRingRadius + config.submenuBandWidth)

        var inner = SnapWheelTrajectoryGuard()
        _ = inner.update(localAppKitPoint: .zero, timestamp: 1.0, configuration: config)
        let innerState = inner.update(
            localAppKitPoint: point(radius: 60, degreesClockwiseFromTop: 90),
            timestamp: 1.1,
            configuration: config
        )
        #expect(innerState.activeInnerIndex == 2)
        #expect(inner.resolveCommit(configuration: config) == .execute(.snapZone(.rightHalf), sectorLabel: "Right Half"))

        var outer = SnapWheelTrajectoryGuard()
        _ = outer.update(localAppKitPoint: .zero, timestamp: 2.0, configuration: config)
        let outerState = outer.update(
            localAppKitPoint: point(radius: 130, degreesClockwiseFromTop: 0),
            timestamp: 2.1,
            configuration: config
        )
        #expect(outerState.activeOuterRingIndex == 0)
        #expect(outer.resolveCommit(configuration: config) == .execute(.snapZone(.maximize), sectorLabel: "Maximize"))
    }

    @Test("Two-ring preset: dwelling on a submenu sector then pushing outward locks its submenu fan")
    func twoRingSubmenuLock() {
        let config = SnapWheelConfiguration.twoRingPreset
        var guardState = SnapWheelTrajectoryGuard()
        _ = guardState.update(localAppKitPoint: .zero, timestamp: 5.0, configuration: config)

        // Outer index 1 ("Proportions…") sits at 45 degrees (8 sectors, 45 degrees each).
        let enter = guardState.update(
            localAppKitPoint: point(radius: 130, degreesClockwiseFromTop: 45),
            timestamp: 5.10,
            configuration: config
        )
        #expect(enter.activeOuterRingIndex == 1)
        // Submenu-only sector commits nothing until a sub-item is chosen.
        #expect(guardState.resolveCommit(configuration: config) == .cancelled)

        _ = guardState.update(
            localAppKitPoint: point(radius: 132, degreesClockwiseFromTop: 45),
            timestamp: 5.25,
            configuration: config
        )
        let locked = guardState.update(
            localAppKitPoint: point(radius: 200, degreesClockwiseFromTop: 45),
            timestamp: 5.30,
            configuration: config
        )
        guard case let .outerRingSubmenu(parentIndex, subIndex, _) = locked else {
            Issue.record("Expected outer ring submenu lock, got \(locked)")
            return
        }
        #expect(parentIndex == 1)
        #expect(subIndex != nil)
        if case let .execute(target, _) = guardState.resolveCommit(configuration: config) {
            if case .snapZone = target {} else if case .shortcut = target {} else {
                Issue.record("Expected a snap zone or shortcut from Proportions submenu, got \(target)")
            }
        } else {
            Issue.record("Expected submenu commit to execute")
        }

        // Verify outer sector slots & style defaults
        #expect(config.outerSectors.map(\.label) == [
            "Maximize", "Proportions…", "Window…", "Move to Stage…",
            "Switch Stage…", "Layout & Presets…", "Workspaces & AI…", "Open Settings"
        ])
        #expect(config.stylePreset == .glass)
        #expect(config.middleClickTriggerEnabled == true)
        #expect(config.ctrlOptRightClickTriggerEnabled == true)
    }

    @Test("Legacy SnapWheelConfigRecord without outerSectors decodes and upgrades through the store")
    func legacyRecordDecodesAndUpgrades() throws {
        // JSON without the `outerSectors` key must still decode.
        let legacyConfig = SnapWheelConfiguration.defaultPreset
        let record = legacyConfig.toRecord()
        var json = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any]
        )
        json.removeValue(forKey: "outerSectors")
        let data = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(SnapWheelConfigRecord.self, from: data)
        #expect(decoded.outerSectors.isEmpty)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = AppSupportPaths(rootURL: dir)
        let legacyStore = SnapWheelConfigStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        try legacyStore.update(.defaultPreset, persist: true)

        let upgradingStore = SnapWheelConfigStore(
            paths: paths,
            durableFile: DurableFile(useFullFsync: false),
            fallbackConfiguration: .twoRingPreset,
            legacyUpgradeTarget: .twoRingPreset
        )
        try upgradingStore.load()
        #expect(upgradingStore.configuration.outerSectors.count == 8)
        #expect(upgradingStore.configuration.sectors.map(\.label) == SnapWheelConfiguration.twoRingPreset.sectors.map(\.label))
    }
}
