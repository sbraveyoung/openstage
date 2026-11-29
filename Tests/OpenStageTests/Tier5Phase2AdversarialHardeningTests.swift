import AppKit
@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import Testing

@Suite("Tier 5 Phase 2 Adversarial Hardening Unit Tests")
struct Tier5Phase2AdversarialHardeningTests {

    // MARK: - T5-PREF-01 (T5-BUG-1)

    @Test("T5-PREF-01: SettingsPreferencesStore falls back to generalPreferencesData.tilingConfig when extendedPreferencesData is missing or corrupt")
    @MainActor
    func preferencesStoreFallsBackToGeneralTilingConfig() throws {
        let suiteName = "com.openstage.t5.pref01.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 1. Seed ONLY Keys.generalPreferencesData (omit Keys.extendedPreferencesData)
        var record = GeneralPreferencesRecord()
        record.tilingConfig.bentoTabBarPlacementRaw = PresetTabBarPlacement.bottom.rawValue
        record.tilingConfig.bentoAutoHideTabBar = true
        record.tilingConfig.bentoHideSingleWindowTabBar = true
        let recordData = try JSONEncoder().encode(record)
        defaults.set(recordData, forKey: SettingsPreferencesStore.Keys.generalPreferencesData)

        let storeFromGeneralOnly = SettingsPreferencesStore(userDefaults: defaults)
        #expect(storeFromGeneralOnly.bentoTabBarPlacement == .bottom)
        #expect(storeFromGeneralOnly.bentoAutoHideTabBar == true)
        #expect(storeFromGeneralOnly.bentoHideSingleWindowTabBar == true)

        // 2. Also verify corrupt/undecodable extendedPreferencesData still falls back to generalPreferencesData.tilingConfig
        let corruptDefaultsSuite = "com.openstage.t5.pref01.corrupt.\(UUID().uuidString)"
        let corruptDefaults = try #require(UserDefaults(suiteName: corruptDefaultsSuite))
        corruptDefaults.removePersistentDomain(forName: corruptDefaultsSuite)
        defer { corruptDefaults.removePersistentDomain(forName: corruptDefaultsSuite) }
        corruptDefaults.set(recordData, forKey: SettingsPreferencesStore.Keys.generalPreferencesData)
        corruptDefaults.set(Data("{invalid_json".utf8), forKey: SettingsPreferencesStore.Keys.extendedPreferencesData)

        let storeFromCorruptExt = SettingsPreferencesStore(userDefaults: corruptDefaults)
        #expect(storeFromCorruptExt.bentoTabBarPlacement == .bottom)
        #expect(storeFromCorruptExt.bentoAutoHideTabBar == true)
        #expect(storeFromCorruptExt.bentoHideSingleWindowTabBar == true)

        // 3. Round-trip persist preserves parity across both keys, and valid extendedPreferencesData takes precedence
        storeFromGeneralOnly.persist()
        let reloaded = SettingsPreferencesStore(userDefaults: defaults)
        #expect(reloaded.bentoTabBarPlacement == .bottom)
        #expect(reloaded.bentoAutoHideTabBar == true)
        #expect(reloaded.bentoHideSingleWindowTabBar == true)

        var customExt = SettingsPreferencesStore.ExtendedPreferencesPayload()
        customExt.bentoTabBarPlacementRaw = PresetTabBarPlacement.left.rawValue
        customExt.bentoAutoHideTabBar = false
        customExt.bentoHideSingleWindowTabBar = true
        defaults.set(try JSONEncoder().encode(customExt), forKey: SettingsPreferencesStore.Keys.extendedPreferencesData)

        let storeWithExtOverride = SettingsPreferencesStore(userDefaults: defaults)
        #expect(storeWithExtOverride.bentoTabBarPlacement == .left)
        #expect(storeWithExtOverride.bentoAutoHideTabBar == false)
        #expect(storeWithExtOverride.bentoHideSingleWindowTabBar == true)
    }

    // MARK: - T5-CONT-01 (T5-BUG-2 part 1)

    @Test("T5-CONT-01: Disconnecting D1 does not relocate a live shared window currently on connected D2 despite stale inactive Stage 2 record")
    @MainActor
    func disconnectDoesNotRelocateLiveSharedWindowOnHealthyDisplay() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "t5-cont-01")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let d1 = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "D1-UUID",
            hardwareSerial: "D1-SER",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: true
        )
        let d2 = M6ContinuityFixtures.makeMonitor(
            displayID: 2,
            displayUUID: "D2-UUID",
            hardwareSerial: "D2-SER",
            index: 2,
            frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            isMain: false
        )

        let d2Frame = CGRect(x: 1520, y: 80, width: 800, height: 600)
        let d1OnlyFrame = CGRect(x: 80, y: 80, width: 700, height: 500)
        let wShared = M6ContinuityFixtures.makeTrackedWindow(
            id: 5101,
            title: "SharedLiveOnD2",
            frame: d2Frame,
            displayStableKey: d2.stableKey,
            displayID: d2.displayID
        )
        let wD1Only = M6ContinuityFixtures.makeTrackedWindow(
            id: 5102,
            title: "D1OnlyWindow",
            frame: d1OnlyFrame,
            displayStableKey: d1.stableKey,
            displayID: d1.displayID
        )

        let stage1 = Stage(
            id: StageID(),
            name: "Stage 1 (Active)",
            windows: [wShared.windowID, wD1Only.windowID],
            windowRecords: [
                wShared.windowID: Stage.identityRecord(from: wShared),
                wD1Only.windowID: Stage.identityRecord(from: wD1Only)
            ],
            primaryDisplayKey: d2.stableKey
        )
        let staleD1RecordForShared = WindowIdentityRecord(
            windowID: wShared.windowID,
            pid: wShared.pid,
            bundleIdentifier: wShared.bundleIdentifier ?? "com.test.app",
            appName: wShared.appName,
            title: wShared.title,
            displayKey: d1.stableKey,
            lastKnownFrame: PersistedRect(CGRect(x: 100, y: 100, width: 640, height: 480))
        )
        let stage2 = Stage(
            id: StageID(),
            name: "Stage 2 (Inactive)",
            windows: [wShared.windowID],
            windowRecords: [wShared.windowID: staleD1RecordForShared],
            primaryDisplayKey: d1.stableKey
        )

        let harness = try M6ContinuityFixtures.makeContinuityHarness(
            tempDir: tempDir,
            monitors: [d1, d2],
            initialWindows: [wShared, wD1Only],
            stages: [stage1, stage2],
            activeStageID: stage1.id
        )

        await harness.coordinator.handleTopologyChange(
            DisplayTopologyChange(monitors: [d2], events: [.disconnected(d1)])
        )

        // Shared live window on healthy D2 must NOT be relocated or held on D1
        let relocatedShared = harness.frameApplier.operations.contains { op in
            if case let .applyFrame(wid, _, _) = op { return wid == wShared.windowID }
            return false
        }
        #expect(relocatedShared == false)
        let heldEntries = harness.holdingStage.entry(forDisplayKey: d1.stableKey)?.activeHeldWindows ?? []
        let heldIDs = Set(heldEntries.map(\.record.windowID))
        #expect(!heldIDs.contains(wShared.windowID))

        // D1-only window MUST still relocate to D2 and be held on D1
        let relocatedD1Only = harness.frameApplier.operations.contains { op in
            if case let .applyFrame(wid, _, _) = op { return wid == wD1Only.windowID }
            return false
        }
        #expect(relocatedD1Only == true)
        #expect(heldIDs.contains(wD1Only.windowID))
    }

    // MARK: - T5-CONT-02 (T5-BUG-2 part 2)

    @Test("T5-CONT-02: Reconnecting D1 does not hijack a live shared window actively owned by Stage 1 on connected D2")
    @MainActor
    func reconnectDoesNotHijackSharedWindowActivelyOwnedOnConnectedDisplay() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "t5-cont-02")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let d1 = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "D1-UUID",
            hardwareSerial: "D1-SER",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: false
        )
        let d2 = M6ContinuityFixtures.makeMonitor(
            displayID: 2,
            displayUUID: "D2-UUID",
            hardwareSerial: "D2-SER",
            index: 2,
            frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            isMain: true
        )

        let d2Frame = CGRect(x: 1520, y: 90, width: 820, height: 620)
        let d1Frame = CGRect(x: 60, y: 60, width: 640, height: 480)
        let wShared = M6ContinuityFixtures.makeTrackedWindow(
            id: 5201,
            title: "SharedWindow",
            frame: d2Frame,
            displayStableKey: d2.stableKey,
            displayID: d2.displayID
        )

        let stage1 = Stage(
            id: StageID(),
            name: "Stage 1 (Active on D2)",
            windows: [wShared.windowID],
            windowRecords: [wShared.windowID: Stage.identityRecord(from: wShared)],
            primaryDisplayKey: d2.stableKey
        )
        let stage2 = Stage(
            id: StageID(),
            name: "Stage 2 (Inactive on D1)",
            windows: [wShared.windowID],
            windowRecords: [
                wShared.windowID: WindowIdentityRecord(
                    windowID: wShared.windowID,
                    pid: wShared.pid,
                    bundleIdentifier: wShared.bundleIdentifier ?? "com.test.app",
                    appName: wShared.appName,
                    title: wShared.title,
                    displayKey: d1.stableKey,
                    lastKnownFrame: PersistedRect(d1Frame)
                )
            ],
            primaryDisplayKey: d1.stableKey
        )

        let d1Topo = DisplayTopologyRecord(
            fingerprint: d1.fingerprint,
            bounds: PersistedRect(d1.frame),
            safeArea: PersistedRect(d1.safeAreaFrame),
            isPrimary: false
        )
        let heldRecord = WindowIdentityRecord(
            windowID: wShared.windowID,
            pid: wShared.pid,
            bundleIdentifier: wShared.bundleIdentifier ?? "com.test.app",
            appName: wShared.appName,
            title: wShared.title,
            displayKey: d1.stableKey,
            lastKnownFrame: PersistedRect(d1Frame)
        )

        let harness = try M6ContinuityFixtures.makeContinuityHarness(
            tempDir: tempDir,
            monitors: [d2],
            initialWindows: [wShared],
            stages: [stage1, stage2],
            activeStageID: stage1.id
        )
        _ = harness.holdingStage.holdDisplay(
            topology: d1Topo,
            stages: [
                StageSnapshotRecord(
                    id: stage2.id,
                    name: stage2.name,
                    mode: stage2.mode,
                    orderIndex: 1,
                    isPinned: false,
                    primaryDisplayKey: d1.stableKey,
                    windowIDs: [wShared.windowID],
                    windows: [heldRecord],
                    focusedWindowID: wShared.windowID,
                    zOrderWindowIDs: [wShared.windowID],
                    nativeSpaceID: nil
                )
            ],
            windows: [(window: heldRecord, stageID: stage2.id)]
        )
        harness.topologyProvider.setMonitors([d1, d2])

        await harness.coordinator.handleTopologyChange(
            DisplayTopologyChange(monitors: [d1, d2], events: [.connected(d1)])
        )

        let movedShared = harness.frameApplier.operations.contains { op in
            if case let .applyFrame(wid, _, _) = op { return wid == wShared.windowID }
            return false
        }
        #expect(movedShared == false)
        #expect(harness.coordinator.lastRestoreSummary?.restoredWindowCount == 0)
    }

    // MARK: - T5-LOG-01 (T5-BUG-7)

    @Test("T5-LOG-01: DiagnosticLogRedactor strips 2-char CJK excluded titles and multi-provider API tokens while respecting RollingDiagnosticFileLogger cap")
    func diagnosticLogRedactorStripsCJKAndAllProviderTokens() throws {
        let redactor = DiagnosticLogRedactor()
        redactor.updateExcludedWindowTitles(["  微信  ", "邮件", "OK", "a"])

        let raw = """
        Titles: 微信 邮件 OK a
        Keys: AIzaSyDummyKey1234567890abcd gsk_AbCdEf1234567890 hf_AbCdEf1234567890 \
        ghp_AbCdEf1234567890123456 github_pat_AbCdEf1234567890123456 \
        sk-proj-AbCdEf12345678 Bearer secretTokenValue12345
        """
        let redacted = redactor.redact(raw)

        #expect(!redacted.contains("微信"))
        #expect(!redacted.contains("邮件"))
        #expect(redacted.contains("OK"))
        #expect(!redacted.contains("AIzaSyDummyKey1234567890abcd"))
        #expect(!redacted.contains("gsk_AbCdEf1234567890"))
        #expect(!redacted.contains("hf_AbCdEf1234567890"))
        #expect(!redacted.contains("ghp_AbCdEf1234567890123456"))
        #expect(!redacted.contains("github_pat_AbCdEf1234567890123456"))
        #expect(!redacted.contains("sk-proj-AbCdEf12345678"))
        #expect(!redacted.contains("secretTokenValue12345"))
        #expect(redacted.contains("[REDACTED_TITLE]"))
        #expect(redacted.contains("[REDACTED_KEY]"))
        #expect(redacted.contains("Bearer [REDACTED]"))

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-t5-log-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let capBytes: UInt64 = 4096
        let logger = RollingDiagnosticFileLogger(directoryURL: tempDir, maxTotalBytes: capBytes, redactor: redactor)
        for i in 0..<100 {
            logger.append(
                level: "INFO",
                category: "T5",
                message: "Line \(i) 微信 AIzaSyDummyKey1234567890abcd Bearer secretTokenValue12345 \(String(repeating: "Z", count: 80))"
            )
        }
        logger.flush()
        let activeSize = (try? FileManager.default.attributesOfItem(atPath: logger.activeFileURL.path)[.size] as? UInt64) ?? 0
        let rotatedSize = (try? FileManager.default.attributesOfItem(atPath: logger.rotatedFileURL.path)[.size] as? UInt64) ?? 0
        #expect(activeSize <= capBytes / 2 + 512)
        #expect(activeSize + rotatedSize <= capBytes + 512)

        let activeContent = try String(contentsOf: logger.activeFileURL, encoding: .utf8)
        #expect(!activeContent.contains("微信"))
        #expect(!activeContent.contains("AIzaSyDummyKey1234567890abcd"))
        #expect(!activeContent.contains("secretTokenValue12345"))
    }

    // MARK: - T5-BENTO-01

    @Test("T5-BENTO-01: BentoLayoutSolver deterministic MRU fallback, empty pane preservation, and finite non-negative tiny/excessive padding geometry")
    func bentoSolverMRUAndExtremeGeometry() throws {
        let paneA = UUID()
        let paneB = UUID()
        let paneC = UUID()
        let preset = BentoPreset(
            name: "ThreePane",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: paneA, title: "A", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .split(
                    axis: .vertical,
                    ratio: 0.5,
                    first: .pane(id: paneB, title: "B", pinnedBundleIDs: [], activeTabIndex: 0),
                    second: .pane(id: paneC, title: "C", pinnedBundleIDs: [], activeTabIndex: 0)
                )
            )
        )

        let solver = BentoLayoutSolver()
        var states = solver.initialPaneStates(for: preset)
        let w1 = WindowID(6001)
        let w2 = WindowID(6002)
        let w3 = WindowID(6003)
        let w4 = WindowID(6004)
        try solver.mergeTab(w1, fromPane: nil, intoPane: paneA, activate: true, preset: preset, paneStates: &states)
        try solver.mergeTab(w2, fromPane: nil, intoPane: paneA, activate: true, preset: preset, paneStates: &states)
        try solver.mergeTab(w3, fromPane: nil, intoPane: paneA, activate: true, preset: preset, paneStates: &states)
        try solver.mergeTab(w4, fromPane: nil, intoPane: paneB, activate: true, preset: preset, paneStates: &states)
        // Re-activate w1 (index 0) then w3 (index 2) so MRU order in paneA is [w3, w1, w2]
        try solver.selectTab(index: 0, inPane: paneA, paneStates: &states)
        try solver.selectTab(index: 2, inPane: paneA, paneStates: &states)
        #expect(states[paneA]?.activeWindowID == w3)

        // Rapid close/detach/float of active MRU windows falls back deterministically to w1, then w2, then empty placeholder
        _ = try solver.tearOffToFloat(w3, fromPane: paneA, floatFrame: CGRect(x: 20, y: 20, width: 300, height: 300), paneStates: &states)
        #expect(states[paneA]?.activeWindowID == w1)

        var stateA = try #require(states[paneA])
        stateA.removeWindowsWithMRUFallback([w1])
        states[paneA] = stateA
        #expect(states[paneA]?.activeWindowID == w2)

        stateA = try #require(states[paneA])
        stateA.removeWindowsWithMRUFallback([w2])
        states[paneA] = stateA
        #expect(states[paneA]?.windowIDs.isEmpty == true)
        #expect(states[paneA]?.launcherState.isEmpty == true)
        #expect(states[paneA]?.activeWindowID == nil)

        // Tiny pane width (40pt) + excessive padding (100pt) never yields NaN or negative dimensions
        let tinySolved = solver.solve(
            preset: preset,
            in: CGRect(x: 0, y: 0, width: 40, height: 40),
            gap: 8,
            paneStates: states,
            tabBarConfig: BentoTabBarLayoutConfig(
                placement: .left,
                displayMode: .iconAndTitle,
                tabBarHeight: 36,
                verticalBarWidth: 200,
                reserveTabBarSpace: true,
                panePadding: 100,
                tabBarPadding: 40
            )
        )
        #expect(tinySolved.panes.count == 3)
        for pane in tinySolved.panes {
            for rect in [pane.frame, pane.tabBarFrame, pane.contentFrame] {
                #expect(rect.origin.x.isFinite && rect.origin.y.isFinite)
                #expect(rect.width.isFinite && rect.height.isFinite)
                #expect(rect.width >= 0 && rect.height >= 0)
            }
        }
    }

    // MARK: - T5-NATIVE-01

    @Test("T5-NATIVE-01: NativeTabGroupController + BentoLayoutSolver lossless conversion, 2-tab split pair preservation, and tab reorder/detach")
    @MainActor
    func nativeTabStackConversionAndSplitPairPreservation() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let w1 = WindowID(6101)
        let w2 = WindowID(6102)
        let w3 = WindowID(6103)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 6100, bundleIdentifier: "com.t5.native", localizedName: "NativeApp", isRegularActivationPolicy: true, isActive: true)
        ])
        let baseFrame = CGRect(x: 60, y: 60, width: 1000, height: 700)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 6100, title: "Tab1", frame: baseFrame, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 6100, title: "Tab2", frame: baseFrame),
            AXWindowSnapshot(windowID: w3, pid: 6100, title: "Tab3", frame: baseFrame)
        ], for: 6100)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainMon = try #require(monitors.first { $0.isMain })
        let stageID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stageID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stageID)
        _ = try await harness.container.stageManager.assignWindow(w3, toStageID: stageID)

        // Create native group with 2-tab Split View pair + 3rd tab, reorder, and switch active tab
        let group = try harness.container.nativeTabGroupController.createGroup(
            windowIDs: [w1, w2, w3],
            frame: baseFrame,
            displayStableKey: mainMon.stableKey,
            activeWindowID: w1
        )
        let splitOutcome = try harness.container.nativeTabGroupController.openSplitPair(
            leftWindowID: w1,
            rightWindowID: w2,
            inGroup: group.id,
            ratio: 0.4
        )
        #expect(splitOutcome.pair.leftWindowID == w1)
        #expect(splitOutcome.pair.rightWindowID == w2)
        #expect(abs(splitOutcome.pair.ratio - 0.4) < 0.001)

        let reordered = try harness.container.nativeTabGroupController.reorderTab(w3, toIndex: 0, inGroup: group.id)
        #expect(reordered.windowIDs == [w3, w1, w2])
        #expect(reordered.splitPairs.first?.leftWindowID == w1)
        #expect(reordered.splitPairs.first?.rightWindowID == w2)

        let switched = try harness.container.nativeTabGroupController.switchTab(to: w2, inGroup: group.id)
        #expect(switched.activeWindowID == w2)

        // Convert Native -> TabStack (`.tabbedLayout`) and verify all 3 windows survive without duplicates/orphans
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mainMon.stableKey)
        let tabbedStates = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey])
        let allTabbedIDs: [WindowID] = tabbedStates.values.flatMap { $0.windowIDs }
        #expect(Set(allTabbedIDs) == Set([w1, w2, w3]))
        #expect(allTabbedIDs.count == 3)

        // Convert back TabStack -> Native and verify Native group remains intact without duplicate WindowIDs
        await harness.container.dispatchShortcutAction(.setModeNative)

        let restoredGroups = harness.container.nativeTabGroupController.allGroups()
        let restoredGroup = try #require(restoredGroups.first(where: { $0.windowIDs.contains(w1) }))
        #expect(Set(restoredGroup.windowIDs).isSuperset(of: [w1, w2]))
        #expect(restoredGroup.windowIDs.count == Set(restoredGroup.windowIDs).count)

        // Detach w3 cleanly while preserving [w1, w2] in group (and verify split pair preservation on standalone group)
        let detached = try harness.container.nativeTabGroupController.detachWindow(w3, newFrame: CGRect(x: 120, y: 120, width: 500, height: 400))
        if case let .updatedGroup(remaining) = detached.removalOutcome {
            #expect(remaining.windowIDs == [w1, w2])
        } else {
            Issue.record("Expected updatedGroup when detaching w3 from 3-window group")
        }

        let standaloneSplit = NativeTabGroupController()
        let gSplit = try standaloneSplit.createGroup(windowIDs: [w1, w2, w3], frame: baseFrame, displayStableKey: mainMon.stableKey)
        _ = try standaloneSplit.openSplitPair(leftWindowID: w1, rightWindowID: w2, inGroup: gSplit.id, ratio: 0.35)
        let afterDetach = try standaloneSplit.detachWindow(w3, newFrame: CGRect(x: 100, y: 100, width: 400, height: 300))
        if case let .updatedGroup(rem) = afterDetach.removalOutcome {
            #expect(rem.windowIDs == [w1, w2])
            #expect(rem.splitPairs.count == 1)
            #expect(rem.splitPairs.first?.leftWindowID == w1)
            #expect(rem.splitPairs.first?.rightWindowID == w2)
        } else {
            Issue.record("Expected split pair metadata preserved after detaching 3rd tab")
        }
    }

    // MARK: - T5-RULE-01

    @Test("T5-RULE-01: WindowBehaviorRules resolves exact > regex > contains > bundle > global specificity and filters zero-area/helper candidates")
    func windowBehaviorRuleSpecificityAndHelperExclusion() throws {
        let globalAny = WindowBehaviorRuleRecord(
            appBundleID: "*",
            titleMatchKind: .any,
            titlePattern: "",
            behavior: .keepFloating
        )
        let bundleAny = WindowBehaviorRuleRecord(
            appBundleID: "com.example.Editor",
            titleMatchKind: .any,
            titlePattern: "",
            behavior: .keepFloating
        )
        let containsRule = WindowBehaviorRuleRecord(
            appBundleID: "com.example.Editor",
            titleMatchKind: .contains,
            titlePattern: "Workspace",
            behavior: .keepFloating
        )
        let regexRule = WindowBehaviorRuleRecord(
            appBundleID: "com.example.Editor",
            titleMatchKind: .regex,
            titlePattern: "^Main Workspace.*",
            behavior: .manageInLayout
        )
        let exactRule = WindowBehaviorRuleRecord(
            appBundleID: "com.example.Editor",
            titleMatchKind: .exact,
            titlePattern: "Main Workspace - Float",
            behavior: .keepFloating
        )

        let rules = WindowBehaviorRules(
            rulesRecord: AppRoutingRulesRecord(
                windowBehaviorRules: [globalAny, bundleAny, containsRule, regexRule, exactRule]
            )
        )

        // Exact title rule beats regex/contains/bundle/global
        let exactCandidate = WindowLayoutCandidate(
            windowID: WindowID(7001),
            pid: 700,
            bundleIdentifier: "com.example.Editor",
            appName: "Editor",
            title: "Main Workspace - Float",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: CGRect(x: 0, y: 0, width: 900, height: 700),
            isResizable: true
        )
        let exactInspection = rules.inspectBehavior(for: exactCandidate, stageMode: .bentoBox)
        #expect(exactInspection.disposition == .float)
        #expect(exactInspection.matchedRule?.id == exactRule.id)

        // Regex rule beats contains/bundle/global
        let regexCandidate = WindowLayoutCandidate(
            windowID: WindowID(7002),
            pid: 700,
            bundleIdentifier: "com.example.Editor",
            appName: "Editor",
            title: "Main Workspace - ProjectA",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: CGRect(x: 0, y: 0, width: 900, height: 700),
            isResizable: true
        )
        let regexInspection = rules.inspectBehavior(for: regexCandidate, stageMode: .bentoBox)
        #expect(regexInspection.disposition == .tile)
        #expect(regexInspection.matchedRule?.id == regexRule.id)

        // Helper bundle ID and zero-area window are deterministically excluded
        #expect(WindowBehaviorRules.isHelperOrBackgroundBundleID("com.openai.chat.helper.renderer") == true)
        let helperCandidate = WindowLayoutCandidate(
            windowID: WindowID(7003),
            pid: 701,
            bundleIdentifier: "com.openai.chat.helper.renderer",
            appName: "Helper",
            title: "Main Workspace - Float",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: CGRect(x: 0, y: 0, width: 300, height: 300),
            isResizable: true
        )
        #expect(rules.evaluate(helperCandidate, stageMode: .bentoBox).disposition == .exclude)

        let nonMovableCandidate = WindowLayoutCandidate(
            windowID: WindowID(7004),
            pid: 702,
            bundleIdentifier: "com.example.Normal",
            appName: "Normal",
            title: "NonMovable",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: CGRect(x: 0, y: 0, width: 300, height: 200),
            isResizable: true,
            isMovable: false
        )
        #expect(rules.evaluate(nonMovableCandidate, stageMode: .bentoBox).disposition == .exclude)

        // Stage policy excludes zero-area (<80x60) and accessory/helper windows before staging
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "t5-rule-01")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let ruleStore = AppRoutingRuleStore(paths: AppSupportPaths(rootURL: tempDir), durableFile: DurableFile())
        let policy = RuleBackedStageWindowPolicy(ruleStore: ruleStore)
        let zeroAreaTracked = M6ContinuityFixtures.makeTrackedWindow(
            id: 7005,
            title: "ZeroArea",
            frame: CGRect(x: 0, y: 0, width: 0, height: 100)
        )
        #expect(policy.shouldManageWindow(zeroAreaTracked) == false)
    }

    // MARK: - T5-HOTKEY-01

    @Test("T5-HOTKEY-01: HotkeyRouter suppresses single-key shortcuts in text inputs, prevents Carbon+EventTap double-fire, and restores SymbolicHotKeyGuard")
    func hotkeyRouterSingleKeySuppressionDedupeAndSymbolicRestore() throws {
        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let driver = FakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: true,
            .commandBacktick: true
        ])
        let guardObj = SymbolicHotKeyGuard(driver: driver, observeAppTermination: false)
        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.openStageDefault),
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: guardObj,
            actionDispatcher: dispatcher
        )
        let textInputActive = OSAllocatedUnfairLock(initialState: false)
        router.setSingleKeyTextInputSuppressionCheck { textInputActive.withLock { $0 } }

        // Bind single-key 'k' to toggleAutoTile and Cmd+Opt+G to reflowAsGrid
        let singleK = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_K), modifiers: [])
        let reflowCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_G), modifiers: [.command, .option])
        router.bind(singleK, to: .toggleAutoTile)
        router.bind(reflowCombo, to: .reflowAsGrid)

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)

        // System symbolic hotkeys suppressed while interception is enabled
        #expect(driver.currentState(.commandTabForward) == false)
        #expect(driver.currentState(.commandTabBackward) == false)
        #expect(driver.currentState(.commandBacktick) == false)

        // Single-key shortcut must NOT register in Carbon
        #expect(!carbon.registrations.values.contains(singleK))

        // While text input is focused, single-key 'k' passes through untouched
        textInputActive.withLock { $0 = true }
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_K), modifiers: [])) == .passThrough)
        #expect(dispatcher.dispatchedActions.isEmpty)

        // Outside text input, single-key 'k' fires once
        textInputActive.withLock { $0 = false }
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_K), modifiers: [])) == .consume)
        #expect(dispatcher.dispatchedActions == [.toggleAutoTile])

        // Carbon + EventTap duplicate suppression for live modifier combo (Cmd+Opt+G)
        dispatcher.clear()
        let reflowCarbonID = try #require(carbon.registrations.first(where: { $0.value == reflowCombo })?.key)
        carbon.trigger(id: reflowCarbonID)
        let tapDisp = tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_G), modifiers: [.command, .option], timestamp: 1))
        #expect(tapDisp == .consume)
        #expect(dispatcher.dispatchedActions == [.reflowAsGrid])

        // Disabling switcher interception & stopping router restores original system symbolic hotkeys
        router.setSwitcherInterceptionEnabled(false)
        #expect(driver.currentState(.commandTabForward) == true)
        #expect(driver.currentState(.commandTabBackward) == true)
        #expect(driver.currentState(.commandBacktick) == true)

        router.setSwitcherInterceptionEnabled(true)
        #expect(driver.currentState(.commandTabForward) == false)
        router.stop()
        #expect(driver.currentState(.commandTabForward) == true)
        #expect(driver.currentState(.commandTabBackward) == true)
        #expect(driver.currentState(.commandBacktick) == true)
    }
}
