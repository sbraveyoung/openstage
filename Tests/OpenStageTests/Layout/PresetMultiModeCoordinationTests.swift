@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import Testing

@Suite("Preset Multi-Mode Coordination & Persistence")
@MainActor
struct PresetMultiModeCoordinationTests {

    // MARK: - Resolution & Precedence

    @Test("PresetApplyTargetMode resolves Follow Stage vs explicit modes and preserves legacy .tabbedLayout default")
    func targetModeResolutionAndPrecedence() {
        #expect(PresetApplyTargetMode.allCases == [.followStage, .native, .bentoBox, .tabbedLayout])
        #expect(PresetApplyTargetMode.followStage.resolvedMode(currentStageMode: .native) == .native)
        #expect(PresetApplyTargetMode.followStage.resolvedMode(currentStageMode: .bentoBox) == .bentoBox)
        #expect(PresetApplyTargetMode.followStage.resolvedMode(currentStageMode: .tabbedLayout) == .tabbedLayout)

        #expect(PresetApplyTargetMode.native.resolvedMode(currentStageMode: .bentoBox) == .native)
        #expect(PresetApplyTargetMode.bentoBox.resolvedMode(currentStageMode: .native) == .bentoBox)
        #expect(PresetApplyTargetMode.tabbedLayout.resolvedMode(currentStageMode: .native) == .tabbedLayout)

        // Precedence: explicit > preset.preferredMode > global presetApplyTargetMode
        #expect(
            AppContainer.resolvePresetApplyMode(
                explicitTargetMode: .native,
                presetPreferredMode: .bentoBox,
                globalTargetMode: .tabbedLayout,
                currentStageMode: .tabbedLayout
            ) == .native
        )
        #expect(
            AppContainer.resolvePresetApplyMode(
                explicitTargetMode: nil,
                presetPreferredMode: .bentoBox,
                globalTargetMode: .tabbedLayout,
                currentStageMode: .native
            ) == .bentoBox
        )
        #expect(
            AppContainer.resolvePresetApplyMode(
                explicitTargetMode: nil,
                presetPreferredMode: nil,
                globalTargetMode: .followStage,
                currentStageMode: .bentoBox
            ) == .bentoBox
        )
        #expect(
            AppContainer.resolvePresetApplyMode(
                explicitTargetMode: nil,
                presetPreferredMode: nil,
                globalTargetMode: .native,
                currentStageMode: .tabbedLayout
            ) == .native
        )
    }

    // MARK: - Persistence & Backward Compatibility

    @Test("Legacy BentoPresetRecord and SettingsBackupDocument decode cleanly without new keys and ignore unknown preferredMode")
    func legacyAndResilientDecoding() throws {
        let presetID = UUID(uuidString: "12345678-1234-4123-8123-123456789012")!
        let sampleRecord = BentoPresetRecord(
            id: presetID,
            name: "Legacy Split",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .pane(
                id: UUID(uuidString: "22345678-1234-4123-8123-123456789012")!,
                title: "Main",
                pinnedBundleIDs: [],
                activeTabIndex: 0
            )
        )
        let encodedSample = try JSONEncoder().encode(sampleRecord)
        var legacyObj = try #require(JSONSerialization.jsonObject(with: encodedSample) as? [String: Any])
        legacyObj.removeValue(forKey: "preferredMode")
        let legacyData = try JSONSerialization.data(withJSONObject: legacyObj)

        let decodedLegacy = try JSONDecoder().decode(BentoPresetRecord.self, from: legacyData)
        #expect(decodedLegacy.preferredMode == nil)
        #expect(BentoPreset(record: decodedLegacy).preferredMode == nil)

        var futureObj = legacyObj
        futureObj["preferredMode"] = "futureSpaceGrid"
        let futureData = try JSONSerialization.data(withJSONObject: futureObj)
        let decodedFuture = try JSONDecoder().decode(BentoPresetRecord.self, from: futureData)
        #expect(decodedFuture.preferredMode == nil)

        let legacyBackupDoc = SettingsBackupDocument(
            schemaVersion: SettingsBackupDocument.currentSchemaVersion,
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000),
            appVersion: "0.0.1",
            generalPreferences: GeneralPreferencesRecord()
        )
        let encoded = try JSONEncoder().encode(legacyBackupDoc)
        var rawObj = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        rawObj.removeValue(forKey: "presetApplyTargetModeRawValue")
        let strippedData = try JSONSerialization.data(withJSONObject: rawObj)
        let decodedLegacyBackup = try JSONDecoder().decode(SettingsBackupDocument.self, from: strippedData)
        #expect(decodedLegacyBackup.presetApplyTargetModeRawValue == nil)
    }

    @Test("TabbedLayoutPresetStore persists preferredMode and SettingsBackupCoordinator round-trips presetApplyTargetMode")
    func storeBackupAndViewModelRoundTrip() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let vm = harness.container.settingsViewModel
        let prefs = harness.container.preferencesStore
        let store = harness.container.tabbedPresetStore

        // Default unconfigured fallback stays .tabbedLayout for backwards compatibility
        #expect(prefs.presetApplyTargetMode == .tabbedLayout)
        #expect(vm.presetApplyTargetMode == .tabbedLayout)

        vm.setPresetApplyTargetMode(.followStage)
        #expect(prefs.presetApplyTargetMode == .followStage)
        #expect(vm.presetApplyTargetMode == .followStage)

        // Built-in & custom preset preferredMode
        try vm.setBentoPresetPreferredMode(.bentoBox, presetID: TabbedLayoutPresetStore.dualSplitPresetID)
        #expect(store.preset(id: TabbedLayoutPresetStore.dualSplitPresetID)?.preferredMode == .bentoBox)

        vm.createCustomBentoPreset(name: "Custom Mode Preset")
        let custom = try #require(store.allPresets().first { $0.name == "Custom Mode Preset" })
        try vm.setBentoPresetPreferredMode(.native, presetID: custom.id)
        _ = vm.duplicateBentoPreset(id: custom.id)
        let copy = try #require(store.allPresets().first { $0.id != custom.id && $0.name.contains("Custom Mode Preset") })
        #expect(copy.preferredMode == .native)

        // Reload store from disk to verify persistence
        let reloadedStore = TabbedLayoutPresetStore(paths: harness.container.paths)
        _ = try reloadedStore.load(ensureBuiltInsPresent: true)
        #expect(reloadedStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID)?.preferredMode == .bentoBox)
        #expect(reloadedStore.preset(id: custom.id)?.preferredMode == .native)

        // Reload preferences store from UserDefaults to verify persistence
        let reloadedPrefs = SettingsPreferencesStore(userDefaults: harness.userDefaults)
        #expect(reloadedPrefs.presetApplyTargetMode == .followStage)

        // Backup export -> reset -> import round-trip
        let backupURL = harness.rootURL.appendingPathComponent("preset-mode-backup.json")
        let exported = try harness.container.settingsBackupCoordinator.exportBackup(to: backupURL)
        #expect(exported.presetApplyTargetModeRawValue == PresetApplyTargetMode.followStage.rawValue)

        try harness.container.settingsBackupCoordinator.resetAllSettingsToDefaults()
        #expect(prefs.presetApplyTargetMode == .tabbedLayout)
        #expect(vm.presetApplyTargetMode == .tabbedLayout)

        _ = try harness.container.settingsBackupCoordinator.importBackup(from: backupURL)
        #expect(prefs.presetApplyTargetMode == .followStage)
        #expect(vm.presetApplyTargetMode == .followStage)
        #expect(store.preset(id: TabbedLayoutPresetStore.dualSplitPresetID)?.preferredMode == .bentoBox)
    }

    // MARK: - SettingsViewModel & Multi-Display Assignment Coordination

    @Test("assignBentoPresetToActiveStage(_:targetMode:) coordinates .native and .bentoBox with synchronous undo support")
    func explicitAssignTargetModeAndUndo() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let vm = harness.container.settingsViewModel
        let stageManager = harness.container.stageManager
        let activeStageID = try #require(stageManager.activeStageID)

        // Seed 2 windows on active stage
        let w1 = WindowID(9101)
        let w2 = WindowID(9102)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 910, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 910, title: "Doc 1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 80, width: 600, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 910, title: "Doc 2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 220, y: 140, width: 640, height: 520))
        ], for: 910)
        await harness.container.windowTracker.refreshAll()
        harness.container.stageManager.reconcileTrackedWindowsNow()

        // Ensure stage starts in .native
        vm.setStageMode(id: activeStageID, mode: .native)
        #expect(stageManager.stage(for: activeStageID)?.mode == .native)

        let undoBeforeNative = harness.container.layoutUndoStack.undoCount
        vm.assignBentoPresetToActiveStage(TabbedLayoutPresetStore.dualSplitPresetID, targetMode: .native)
        #expect(harness.container.layoutUndoStack.undoCount == undoBeforeNative + 1)
        #expect(stageManager.stage(for: activeStageID)?.mode == .native)
        #expect(harness.container.presetPaneTabOverlayController.activeModels.isEmpty)

        await Task.yield()

        // Now assign Centered Dual explicitly as .bentoBox (TileGrid)
        vm.assignBentoPresetToActiveStage(TabbedLayoutPresetStore.centeredDualPresetID, targetMode: .bentoBox)
        #expect(stageManager.stage(for: activeStageID)?.mode == .bentoBox)
        #expect(harness.container.presetPaneTabOverlayController.activeModels.isEmpty)

        let mainDisplayKey = try #require(harness.container.monitorManager.connectedMonitors().first?.stableKey)
        let sdKey = AppContainer.StageDisplayKey(stageID: activeStageID, displayKey: mainDisplayKey)
        #expect(harness.container.tileTreesByStageDisplay[sdKey] != nil)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[sdKey] == BentoPreset.centeredWideCanvasBounds)

        // Undo restores prior .native mode & clears partial TileGrid canvasBounds override
        await harness.container.performLayoutUndo()
        #expect(stageManager.stage(for: activeStageID)?.mode == .native)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[sdKey] == nil)
        #expect(harness.container.presetPaneTabOverlayController.activeModels.isEmpty)
    }

    // MARK: - Localization Parity

    @Test("All 12 Feature 002 localization keys exist in EN and zh-Hans with non-empty localized values")
    func localizationKeysParity() throws {
        let keys = [
            "settings.bento_box.apply_target_mode",
            "settings.bento_box.apply_target_mode_hint",
            "settings.bento_box.target_mode.follow_stage",
            "settings.bento_box.target_mode.native",
            "settings.bento_box.target_mode.bento_box",
            "settings.bento_box.target_mode.tabstack",
            "settings.bento_box.preset_preferred_mode",
            "settings.bento_box.preset_preferred_mode.follow_global",
            "settings.bento_box.apply_as_menu",
            "settings.bento_box.apply_as_native",
            "settings.bento_box.apply_as_tilegrid",
            "settings.bento_box.apply_as_tabstack"
        ]

        let root = M8AppTestHarness.repositoryResourcesURL()
        let enTable = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [root]))
        let zhTable = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [root]))

        for key in keys {
            let en = try #require(enTable[key], "Missing EN key: \(key)")
            let zh = try #require(zhTable[key], "Missing zh-Hans key: \(key)")
            #expect(!en.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!zh.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(en != zh, "zh-Hans should be localized for \(key)")
        }
    }

    // MARK: - Reviewer Fixes (P1 / P2 / P3)

    @Test("P2: setBentoPresetPreferredMode does not trigger onTilingPreferencesChanged and P3 fallback honors explicit targetMode")
    func preferredModeDoesNotTriggerRetileAndFallbackHonorsExplicitTargetMode() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let vm = harness.container.settingsViewModel
        var tilingChangedCount = 0
        let existingTilingChanged = vm.callbacks.onTilingPreferencesChanged
        vm.callbacks.onTilingPreferencesChanged = {
            tilingChangedCount += 1
            existingTilingChanged?()
        }

        try vm.setBentoPresetPreferredMode(.bentoBox, presetID: TabbedLayoutPresetStore.dualSplitPresetID)
        #expect(tilingChangedCount == 0)

        // P3 #5: When onAssignBentoPresetWithModeRequested is nil and only onAssignBentoPresetRequested exists,
        // passing an explicit targetMode must NOT silently drop targetMode by delegating to the legacy nil-mode hook.
        let stageID = try #require(harness.container.stageManager.activeStageID)
        try harness.container.stageManager.setStageMode(id: stageID, mode: .native)
        var legacyCalls = 0
        vm.callbacks.onAssignBentoPresetWithModeRequested = nil
        vm.callbacks.onAssignBentoPresetRequested = { _ in
            legacyCalls += 1
        }
        vm.assignBentoPresetToActiveStage(TabbedLayoutPresetStore.dualSplitPresetID, targetMode: .bentoBox)
        #expect(legacyCalls == 0)
        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .bentoBox)
    }

    @Test("P3: undoLayout from .bentoBox restores nil preset assignment when stage originally had no assigned preset")
    func undoFromBentoBoxRestoresNilPresetAssignment() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let stageID = try #require(harness.container.stageManager.activeStageID)
        try harness.container.stageManager.setStageMode(id: stageID, mode: .bentoBox)
        try harness.container.tabbedPresetStore.clearAssignment(for: stageID, persist: true)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: stageID) == nil)

        harness.container.settingsViewModel.assignBentoPresetToActiveStage(TabbedLayoutPresetStore.dualSplitPresetID, targetMode: .bentoBox)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: stageID) == TabbedLayoutPresetStore.dualSplitPresetID)

        await harness.container.performLayoutUndo()
        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .bentoBox)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: stageID) == nil)
        #expect(harness.container.lastKnownBentoPresetIDByStage[stageID] == nil)
    }

    @Test("P1: targetMonitor == nil resolves per-display overrides under Follow Stage without erasing overrides")
    func followStageRespectsPerDisplayOverridesWhenTargetMonitorNil() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let monitors = harness.container.monitorManager.connectedMonitors()
        #expect(monitors.count >= 2)
        let mon1 = monitors[0]
        let mon2 = monitors[1]

        let w1 = WindowID(9201)
        let w2 = WindowID(9202)
        let w3 = WindowID(9203)
        let w4 = WindowID(9204)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 920, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 920, title: "M1-A", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 80, width: 640, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 920, title: "M1-B", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 160, y: 140, width: 640, height: 500)),
            AXWindowSnapshot(windowID: w3, pid: 920, title: "M2-A", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2020, y: 100, width: 680, height: 520)),
            AXWindowSnapshot(windowID: w4, pid: 920, title: "M2-B", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2220, y: 180, width: 680, height: 520))
        ], for: 920)
        await harness.container.windowTracker.refreshAll()
        harness.container.stageManager.reconcileTrackedWindowsNow()
        await harness.container.stageManager.waitForPendingTrackerEvents()

        let stageID = try #require(harness.container.stageManager.activeStageID)
        try harness.container.stageManager.setStageMode(id: stageID, mode: .native)
        harness.container.windowBehaviorRules.setDisplayModeOverride(.bentoBox, forDisplayStableKey: mon2.stableKey)
        harness.container.preferencesStore.displayModeOverrides = harness.container.windowBehaviorRules.allDisplayModeOverrides()
        harness.container.settingsViewModel.setPresetApplyTargetMode(.followStage)

        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID, onMonitor: nil, targetMode: nil)

        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .native)
        #expect(harness.container.windowBehaviorRules.allDisplayModeOverrides()[mon2.stableKey] == .bentoBox)
        let sdKey1 = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon1.stableKey)
        let sdKey2 = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon2.stableKey)
        #expect(harness.container.tileTreesByStageDisplay[sdKey1] == nil)
        #expect(harness.container.tileTreesByStageDisplay[sdKey2] != nil)
        #expect(Set(harness.container.tileTreesByStageDisplay[sdKey2]?.allWindowIDs ?? []) == Set([w3, w4]))
    }

    @Test("P1: scoped onMonitor keeps sibling monitor state untouched and restores displayModeOverride on undo")
    func scopedTargetMonitorPreservesSiblingAndUndoRestoresDisplayOverride() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let monitors = harness.container.monitorManager.connectedMonitors()
        #expect(monitors.count >= 2)
        let mon1 = monitors[0]
        let mon2 = monitors[1]

        let w1 = WindowID(9301)
        let w2 = WindowID(9302)
        let w3 = WindowID(9303)
        let w4 = WindowID(9304)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 930, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 930, title: "M1-A", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 80, width: 640, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 930, title: "M1-B", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 180, y: 120, width: 640, height: 500)),
            AXWindowSnapshot(windowID: w3, pid: 930, title: "M2-A", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2020, y: 100, width: 680, height: 520)),
            AXWindowSnapshot(windowID: w4, pid: 930, title: "M2-B", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2220, y: 180, width: 680, height: 520))
        ], for: 930)
        await harness.container.windowTracker.refreshAll()
        harness.container.stageManager.reconcileTrackedWindowsNow()
        await harness.container.stageManager.waitForPendingTrackerEvents()

        let stageID = try #require(harness.container.stageManager.activeStageID)
        try harness.container.stageManager.setStageMode(id: stageID, mode: .bentoBox)
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.centeredDualPresetID, onMonitor: mon1, targetMode: .bentoBox)

        let sdKey1 = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon1.stableKey)
        let sdKey2 = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon2.stableKey)
        let originalTree1 = try #require(harness.container.tileTreesByStageDisplay[sdKey1])
        let originalBounds1 = try #require(harness.container.canvasBoundsOverrideByStageDisplay[sdKey1])

        // Apply on monitor2 explicitly as .native -> monitor1 tree/bounds & stage mode must stay intact; mon2 gets override .native
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID, onMonitor: mon2, targetMode: .native)

        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .bentoBox)
        #expect(harness.container.windowBehaviorRules.allDisplayModeOverrides()[mon2.stableKey] == .native)
        #expect(harness.container.tileTreesByStageDisplay[sdKey1] == originalTree1)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[sdKey1] == originalBounds1)
        #expect(harness.container.tileTreesByStageDisplay[sdKey2] == nil)

        // Undo restores monitor2 displayModeOverride (nil) and monitor2 TileGrid tree cleanly
        await harness.container.performLayoutUndo()
        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .bentoBox)
        #expect(harness.container.windowBehaviorRules.allDisplayModeOverrides()[mon2.stableKey] == nil)
        #expect(harness.container.tileTreesByStageDisplay[sdKey1] == originalTree1)
    }

    @Test("P2: TabStack preset switch preserves ordinal pane migration instead of collapsing windows into pane 0")
    func tabStackPresetSwitchMigratesOrdinalPanes() async throws {
        let singleDisplay = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = M8AppTestHarness(displays: singleDisplay)
        defer { harness.cleanup() }
        await harness.container.start()

        let w1 = WindowID(9401)
        let w2 = WindowID(9402)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 940, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 940, title: "Left Doc", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 640, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 940, title: "Right Doc", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 800, y: 60, width: 640, height: 500))
        ], for: 940)
        await harness.container.windowTracker.refreshAll()
        harness.container.stageManager.reconcileTrackedWindowsNow()
        await harness.container.stageManager.waitForPendingTrackerEvents()

        let stageID = try #require(harness.container.stageManager.activeStageID)
        let mon1 = try #require(harness.container.monitorManager.connectedMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon1.stableKey)

        // Apply Dual Split in TabStack -> w1 in pane 0, w2 in pane 1
        await harness.container.handlePresetSelectPreset(
            TabbedLayoutPresetStore.dualSplitPresetID,
            onMonitor: mon1,
            targetMode: .tabbedLayout
        )
        let dualPreset = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let dualPanes = dualPreset.rootNode.allPaneIDs
        #expect(dualPanes.count == 2)
        let initialStates = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey])
        #expect(initialStates[dualPanes[0]]?.windowIDs.contains(w1) == true)
        #expect(initialStates[dualPanes[1]]?.windowIDs.contains(w2) == true)

        // Switch to Focus + Sidebar in TabStack -> w2 must migrate ordinally into new pane 1, NOT collapse into pane 0
        await harness.container.handlePresetSelectPreset(
            TabbedLayoutPresetStore.focusSidebarPresetID,
            onMonitor: mon1,
            targetMode: .tabbedLayout
        )
        let sidebarPreset = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.focusSidebarPresetID))
        let sidebarPanes = sidebarPreset.rootNode.allPaneIDs
        #expect(sidebarPanes.count == 2)
        let migratedStates = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey])
        #expect(migratedStates[sidebarPanes[0]]?.windowIDs.contains(w2) == false)
        #expect(migratedStates[sidebarPanes[1]]?.windowIDs == [w2])
    }

    @Test("P3: Single-display onMonitor under Follow Stage preserves displayModeOverride and stage.mode")
    func singleDisplayOnMonitorFollowStagePreservesOverrideAndStageMode() async throws {
        let singleDisplay = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = M8AppTestHarness(displays: singleDisplay)
        defer { harness.cleanup() }
        await harness.container.start()

        let w1 = WindowID(9501)
        let w2 = WindowID(9502)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 950, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 950, title: "Doc 1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 640, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 950, title: "Doc 2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 300, y: 120, width: 640, height: 500))
        ], for: 950)
        await harness.container.windowTracker.refreshAll()
        harness.container.stageManager.reconcileTrackedWindowsNow()
        await harness.container.stageManager.waitForPendingTrackerEvents()

        let stageID = try #require(harness.container.stageManager.activeStageID)
        let mon1 = try #require(harness.container.monitorManager.connectedMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon1.stableKey)

        try harness.container.stageManager.setStageMode(id: stageID, mode: .native)
        harness.container.windowBehaviorRules.setDisplayModeOverride(.bentoBox, forDisplayStableKey: mon1.stableKey)
        harness.container.preferencesStore.displayModeOverrides = harness.container.windowBehaviorRules.allDisplayModeOverrides()
        harness.container.settingsViewModel.setPresetApplyTargetMode(.followStage)

        await harness.container.handlePresetSelectPreset(
            TabbedLayoutPresetStore.dualSplitPresetID,
            onMonitor: mon1,
            targetMode: nil
        )

        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .native)
        #expect(harness.container.windowBehaviorRules.allDisplayModeOverrides()[mon1.stableKey] == .bentoBox)
        #expect(Set(harness.container.tileTreesByStageDisplay[sdKey]?.allWindowIDs ?? []) == Set([w1, w2]))
    }
}
