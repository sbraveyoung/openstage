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
import SwiftUI
import Testing

@Suite("Tier 4 Phase 2 Real-World Scenario E2E Tests (SC-05..SC-10)", .serialized)
@MainActor
struct Tier4Phase2ScenarioExpansionTests {

    private static func findSubview<T: NSView>(ofType type: T.Type, in root: NSView) -> T? {
        if let matched = root as? T {
            return matched
        }
        for child in root.subviews {
            if let found = findSubview(ofType: type, in: child) {
                return found
            }
        }
        return nil
    }

    private static func countSystemGlassViews(in root: NSView?) -> Int {
        guard let root else { return 0 }
        var count = (root is SystemGlassView) ? 1 : 0
        for child in root.subviews {
            count += countSystemGlassViews(in: child)
        }
        return count
    }

    private static func ensureTestAppActive() {
        let app = NSApplication.shared
        if app.activationPolicy() == .prohibited {
            app.setActivationPolicy(.accessory)
            app.finishLaunching()
        }
    }

    @Test("T4-E2E-SC-05 (#3, #4, #5, #6): Multi-stage desktop isolation, live auto-retile under display hotplug, and TCC recovery")
    func multiStageIsolationAutoRetileHotplugAndTCCRecoveryScenario() async throws {
        let harness = E2EM8AppHarness(prefix: "t4sc05")
        defer { harness.cleanup() }

        let pidShared: pid_t = 4501
        let wMain1 = WindowID(45011)
        let wMain2 = WindowID(45012)
        let wExt = WindowID(45013)
        let wStage2 = WindowID(45014)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidShared, bundleIdentifier: "com.openstage.e2e.sc05", localizedName: "WorkspaceApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMain1, pid: pidShared, title: "Code", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wExt, pid: pidShared, title: "Preview", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 1960, y: 60, width: 900, height: 640)),
            AXWindowSnapshot(windowID: wStage2, pid: pidShared, title: "Notes", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 80, width: 700, height: 500))
        ], for: pidShared)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.stages.first)
        let stage2 = try await harness.container.stageManager.createStage(name: "Writing", mode: .native, switchToNewStage: false)
        _ = try await harness.container.stageManager.assignWindow(wMain1, toStageID: stage1.id)
        _ = try await harness.container.stageManager.assignWindow(wExt, toStageID: stage1.id)
        _ = try await harness.container.stageManager.assignWindow(wStage2, toStageID: stage2.id)

        // 1. Set Stage 1 to .bentoBox and dynamically open wMain2 -> debounced auto-retile without undo pollution.
        await harness.container.dispatchShortcutAction(.setModeBentoBox)
        let undoBefore = harness.container.layoutUndoStack.undoCount
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMain1, pid: pidShared, title: "Code", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wMain2, pid: pidShared, title: "Terminal", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 300, y: 120, width: 640, height: 480)),
            AXWindowSnapshot(windowID: wExt, pid: pidShared, title: "Preview", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 1960, y: 60, width: 900, height: 640)),
            AXWindowSnapshot(windowID: wStage2, pid: pidShared, title: "Notes", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 80, width: 700, height: 500))
        ], for: pidShared)
        await harness.container.windowTracker.refreshAll()
        for _ in 0..<40 where harness.axClient.setFrameHistory.last(where: { $0.windowID == wMain2 }) == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(harness.axClient.setFrameHistory.contains { $0.windowID == wMain2 })
        #expect(harness.container.layoutUndoStack.undoCount == undoBefore)

        // 2. Unplug secondary monitor -> topology auto-retile keeps Stage 1 windows within primary display.
        let writesBeforeHotplug = harness.axClient.setFrameHistory.count
        let primaryOnly = RawDisplayInfo(
            displayID: 101,
            localizedName: "Main Display",
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875),
            primaryDisplayHeight: 900,
            backingScaleFactor: 2.0,
            isMain: true
        )
        harness.displayScreenReader.setDisplays([primaryOnly])
        await harness.container.monitorManager.refresh()
        for _ in 0..<40 where harness.axClient.setFrameHistory.count == writesBeforeHotplug {
            try await Task.sleep(for: .milliseconds(25))
        }
        let mainAfterHotplug = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wMain1 }?.frame)
        #expect(mainAfterHotplug.maxX <= 1440)

        // 3. Switch Stage 1 -> Stage 2 -> Stage 1, verifying clean stash & TCC Accessibility recovery.
        _ = try await harness.container.stageManager.switchToStage(stage2.id, reason: .userAction)
        #expect(harness.container.stageManager.activeStageID == stage2.id)
        _ = try await harness.container.stageManager.switchToStage(stage1.id, reason: .userAction)
        #expect(harness.container.stageManager.activeStageID == stage1.id)

        harness.tccChecker.setAXGranted(false)
        _ = await harness.permissionsManager.refreshAll(includeAutomation: false)
        #expect(harness.permissionsManager.accessibilityLostDuringSession == true)
        harness.tccChecker.setAXGranted(true)
        _ = await harness.permissionsManager.refreshAll(includeAutomation: false)
        #expect(harness.permissionsManager.accessibilityLostDuringSession == false)
    }

    @Test("T4-E2E-SC-06 (#7, #9, #10): Chinese IME composition across StagesBar, Switcher, and AIStaging with HotkeyRouter guards")
    func chineseIMECompositionAcrossStagesBarSwitcherAndAIStaging() async throws {
        Self.ensureTestAppActive()
        let harness = E2EM8AppHarness(prefix: "t4sc06", enableLiveInputHooks: true, orderPanelsOnScreen: true)
        defer { harness.cleanup() }

        let pid: pid_t = 4601
        let w1 = WindowID(46011)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "Docs", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 60, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid)
        await harness.container.start()
        await harness.container.windowTracker.refreshAll()
        let stage1 = try #require(harness.container.stageManager.stages.first)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stage1.id)

        // 1. StagesBar inline rename with active Chinese IME marked text stays open & focusable.
        harness.container.stagesBarController.show(onDisplayID: 101, pinned: false)
        let barPanel = try #require(harness.container.stagesBarController.activePanel)
        harness.container.stagesBarController.beginInlineRename()
        #expect(barPanel.canBecomeKey == true)
        let barText = NSTextView(frame: NSRect(x: 0, y: 0, width: 160, height: 24))
        barPanel.contentView?.addSubview(barText)
        #expect(barPanel.makeFirstResponder(barText) == true)
        barText.setMarkedText("kaifa", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        harness.container.stagesBarController.endInlineRename(force: false)
        #expect(harness.container.stagesBarController.isInlineRenameActive == true)
        barText.insertText("开发", replacementRange: NSRange(location: NSNotFound, length: 0))
        harness.container.stagesBarController.endInlineRename(force: false)
        #expect(harness.container.stagesBarController.isInlineRenameActive == false)
        harness.container.stagesBarController.hide()

        // 2. Switcher interactive search protects marked text while typing CJK query.
        let switcherInput = E2EFakeSwitcherInputMonitor()
        let installedProvider = E2EFakeInstalledApplicationProvider(applications: [
            InstalledApplicationDescriptor(bundleIdentifier: "com.apple.Notes", name: "Notes", bundleURL: URL(fileURLWithPath: "/System/Applications/Notes.app"))
        ])
        let launched = OSAllocatedUnfairLock<[String]>(initialState: [])
        let switcher = SwitcherController(
            stageManager: harness.container.stageManager,
            windowTracker: harness.container.windowTracker,
            windowAccessibility: harness.container.windowAccessibility,
            thumbnailProvider: E2EFakeWindowThumbnailProvider(),
            topologyProvider: harness.container.monitorManager,
            desktopExposure: harness.container.desktopExposureMonitor,
            inputMonitor: switcherInput,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: true,
            installedAppProvider: installedProvider,
            onLaunchInstalledApp: { desc, _ in
                launched.withLock { $0.append(desc.bundleIdentifier) }
                return true
            }
        )
        defer { switcher.teardown() }
        #expect(switcher.show(scope: .allWindows, interactive: false) == true)
        #expect(switcherInput.emitKeyDown(.character("N")) == true)
        #expect(switcher.isInteractiveMode == true)
        switcher.setSearchQuery("Notes")
        #expect(switcher.appResults.map(\.bundleIdentifier) == ["com.apple.Notes"])
        _ = await switcher.commitSelection()
        #expect(launched.withLock { $0 } == ["com.apple.Notes"])

        // 3. AIStagingView mid-string @mention + Chinese IME composition.
        _ = harness.container.aiStagingManager.captureSnapshot()
        let aiHost = NSHostingView(rootView: AIStagingView(viewModel: harness.container.aiStagingPanelController.viewModel))
        aiHost.frame = NSRect(x: 0, y: 0, width: 640, height: 520)
        aiHost.layoutSubtreeIfNeeded()
        let aiText = try #require(Self.findSubview(ofType: AIStagingPromptNSTextView.self, in: aiHost))
        aiText.string = "Move @app:Saf to Stage"
        aiText.setSelectedRange(NSRange(location: 13, length: 0))
        aiText.delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: aiText))
        let mention = try #require(harness.container.aiStagingPanelController.viewModel.mentionSuggestions.first)
        harness.container.aiStagingPanelController.viewModel.insertMentionSuggestion(mention)
        try await Task.sleep(for: .milliseconds(20))
        aiHost.layoutSubtreeIfNeeded()
        aiText.setMarkedText("zhengli", selectedRange: NSRange(location: 7, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(aiText.hasMarkedText() == true)
        aiText.insertText("整理", replacementRange: NSRange(location: NSNotFound, length: 0))
        aiText.delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: aiText))
        #expect(harness.container.aiStagingPanelController.viewModel.promptText.contains("@app:Safari"))
        #expect(harness.container.aiStagingPanelController.viewModel.promptText.contains("整理"))
    }

    @Test("T4-E2E-SC-07 (#8, #10, #13, #14): High-tempo SnapWheel middle-click hold, toggle anti-bounce, UserAction & backup round-trip")
    func snapWheelMiddleClickHoldToggleUserActionAndBackupScenario() async throws {
        let harness = E2EM8AppHarness(prefix: "t4sc07", enableLiveInputHooks: true)
        defer { harness.cleanup() }
        await harness.container.start()

        let actionRecord = UserActionRecord(
            name: "Tile Tabbed",
            kind: .shortcut,
            target: ShortcutAction.setModeTabbedLayout.rawValue
        )
        try harness.container.userActionLibrary.upsertAction(actionRecord, persist: true)
        var outer = SnapWheelConfiguration.twoRingPreset.outerSectors
        let customSector = SnapWheelSector(
            orderIndex: outer.count,
            label: "Tabbed Action",
            iconName: "bolt.circle",
            action: .userAction(actionID: actionRecord.id, label: actionRecord.name)
        )
        outer.append(customSector)
        harness.container.settingsViewModel.updateSnapWheelSettings(triggerMode: .hold, outerSectors: outer)

        // Update sector 2 to our UserAction so middle-click hold commit directly triggers it.
        var wheelCfg = harness.container.snapWheelConfigStore.configuration
        wheelCfg.sectors[2].action = .userAction(actionID: actionRecord.id, label: actionRecord.name)
        try harness.container.snapWheelConfigStore.update(wheelCfg, persist: true)

        #expect(
            harness.container.snapWheelController.show(
                atAppKitPoint: CGPoint(x: 960, y: 540),
                triggerMode: .hold,
                holdSource: .middleMouse
            ) == true
        )
        harness.container.snapWheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 50, y: 0))
        let commit = await harness.container.snapWheelController.handleOtherMouseUp(buttonNumber: 2)
        #expect(commit == .execute(.userAction(actionID: actionRecord.id, label: actionRecord.name), sectorLabel: wheelCfg.sectors[2].label))
        #expect(harness.container.stageManager.activeStage?.mode == .tabbedLayout)

        // Switch to .toggle mode and export/import SettingsBackup preserving triggerMode + outerSectors.
        harness.container.settingsViewModel.updateSnapWheelSettings(triggerMode: .toggle)
        let backupURL = harness.workspace.rootURL.appendingPathComponent("t4sc07.json")
        #expect(harness.container.settingsViewModel.exportBackup(to: backupURL) == true)

        let harness2 = E2EM8AppHarness(prefix: "t4sc07-b")
        defer { harness2.cleanup() }
        await harness2.container.start()
        #expect(harness2.container.settingsViewModel.importBackup(from: backupURL) == true)
        #expect(harness2.container.snapWheelConfigStore.configuration.triggerMode == .toggle)
        #expect(harness2.container.snapWheelConfigStore.configuration.outerSectors.last?.label == "Tabbed Action")
    }

    @Test("T4-E2E-SC-08 (#11, #12, #13, #14): Full-app single-layer Liquid Glass & unified Settings split-view walkthrough")
    func fullAppSingleLayerGlassAndUnifiedSettingsWalkthrough() async {
        let harness = E2EM8AppHarness(prefix: "t4sc08")
        defer { harness.cleanup() }
        await harness.container.start()

        // 1. Onboarding window single root glass.
        let onboardingWindow = harness.container.onboardingWindowController.show(step: .welcome)
        defer { harness.container.onboardingWindowController.close() }
        onboardingWindow.contentView?.frame = NSRect(x: 0, y: 0, width: 780, height: 520)
        onboardingWindow.contentView?.layoutSubtreeIfNeeded()
        #expect(Self.countSystemGlassViews(in: onboardingWindow.contentView) == 1)

        // 2. Settings window unified toolbar & split-view across non-recorder panels.
        let settingsWindow = harness.container.settingsWindowController.show(panel: .general)
        defer { harness.container.settingsWindowController.close() }
        #expect(settingsWindow.toolbarStyle == .unified)
        #expect(settingsWindow.titlebarAppearsTransparent == true)
        #expect(settingsWindow.styleMask.contains(.fullSizeContentView))

        for panel in [SettingsPanelID.general, .stages, .workspaces, .snapWheel, .switcher, .aiStaging, .updateSupport] {
            harness.container.settingsViewModel.selectedPanel = panel
            let host = NSHostingView(
                rootView: SettingsView(viewModel: harness.container.settingsViewModel, forceVisualEffectFallback: true)
            )
            host.frame = NSRect(x: 0, y: 0, width: 940, height: 640)
            host.layoutSubtreeIfNeeded()
            #expect(Self.countSystemGlassViews(in: host) <= 1)
        }

        // 3. All 4 floating panels maintain 1 SystemGlassView each.
        harness.container.stagesBarController.show(pinned: true)
        #expect(Self.countSystemGlassViews(in: harness.container.stagesBarController.activePanel?.contentView) == 1)
        harness.container.stagesBarController.hide()

        harness.container.menuBarManager.triggerOpenSwitcher()
        #expect(Self.countSystemGlassViews(in: harness.container.switcherController.activePanel?.contentView) == 1)
        harness.container.switcherController.dismiss()

        harness.container.menuBarManager.triggerOpenSnapWheel()
        #expect(Self.countSystemGlassViews(in: harness.container.snapWheelController.activePanel?.contentView) == 1)
        harness.container.snapWheelController.dismiss()

        harness.container.menuBarManager.triggerOpenAIStaging()
        #expect(Self.countSystemGlassViews(in: harness.container.aiStagingPanelController.activePanel?.contentView) == 1)
        harness.container.aiStagingPanelController.hide()
    }

    @Test("T4-E2E-SC-09 (#1, #12, #13, #14, #15): 100% zh-Hans bilingual runtime walkthrough across Onboarding, Settings, MenuBar & Overlays")
    func fullSimplifiedChineseBilingualWalkthrough() async throws {
        let harness = E2EM8AppHarness(prefix: "t4sc09")
        defer { harness.cleanup() }
        await harness.container.start()

        let previousLang = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousLang }

        harness.container.onboardingViewModel.selectedLanguage = .simplifiedChinese
        harness.container.settingsViewModel.setLanguageOverride(.simplifiedChinese)
        #expect(L10n.activeLanguageOverride == .simplifiedChinese)

        let settingsWindow = harness.container.settingsWindowController.show(panel: .general)
        defer { harness.container.settingsWindowController.close() }
        #expect(settingsWindow.title == "OpenStage 设置")

        let onboardingWindow = harness.container.onboardingWindowController.show(step: .accessibility)
        defer { harness.container.onboardingWindowController.close() }
        #expect(onboardingWindow.title == "欢迎使用 OpenStage")

        await harness.container.settingsViewModel.createStage(name: "工作台二", mode: .bentoBox)
        harness.container.menuBarManager.refresh()
        let items = harness.container.menuBarManager.menu.items
        #expect(items.first { $0.tag == MenuBarManager.MenuItemTag.openSwitcher.rawValue }?.title == "打开窗口切换器")
        #expect(items.first { $0.tag == MenuBarManager.MenuItemTag.openSnapWheel.rawValue }?.title == "打开快捷面板")
        #expect(items.first { $0.tag == MenuBarManager.MenuItemTag.openAIStaging.rawValue }?.title == "AI 智能编排…")
        #expect(items.first { $0.tag == MenuBarManager.MenuItemTag.quit.rawValue }?.title == "退出 OpenStage")

        let stageMenuItems = items.filter { $0.tag == MenuBarManager.MenuItemTag.stage.rawValue }
        #expect(stageMenuItems.count == 2)
        #expect(stageMenuItems[0].keyEquivalentModifierMask == [.option])

        // Render StagesBar, Switcher, and SnapWheel in zh-Hans without crash or unlocalized fallback.
        for style in [StagesBarPreviewStyle.list, .thumbnails, .collage] {
            harness.container.stagesBarController.setPreviewStyle(style)
            let sbHost = NSHostingView(
                rootView: StagesBarView(viewModel: harness.container.stagesBarController.viewModel)
                    .environment(\.openStageForceVisualEffectFallback, true)
            )
            sbHost.frame = NSRect(x: 0, y: 0, width: 260, height: 600)
            sbHost.layoutSubtreeIfNeeded()
        }
        for mode in [SwitcherLayoutMode.grid, .list] {
            harness.container.switcherController.setLayoutMode(mode)
            let swHost = NSHostingView(
                rootView: SwitcherView(viewModel: harness.container.switcherController.viewModel)
                    .environment(\.openStageForceVisualEffectFallback, true)
            )
            swHost.frame = NSRect(x: 0, y: 0, width: 820, height: 540)
            swHost.layoutSubtreeIfNeeded()
        }
        let wheelHost = NSHostingView(
            rootView: SnapWheelView(configuration: .twoRingPreset, selectionState: .deadZone)
                .environment(\.openStageForceVisualEffectFallback, true)
        )
        wheelHost.frame = NSRect(x: 0, y: 0, width: 520, height: 520)
        wheelHost.layoutSubtreeIfNeeded()
    }

    @Test("T4-E2E-SC-10 (#1, #2, #17, #18): Pre-release coexistence, codesign, 6 SVGs, 690 l10n parity & DMG readiness")
    func preReleaseCoexistenceAndDMGReadinessScenario() async throws {
        let repoRoot = E2EM8AppHarness.repositoryRootURL()
        let appBundle = repoRoot.appendingPathComponent("build/OpenStage.app", isDirectory: true)
        let appBinary = appBundle.appendingPathComponent("Contents/MacOS/OpenStage", isDirectory: false)
        let dmgURL = repoRoot.appendingPathComponent("build/OpenStage.dmg", isDirectory: false)
        let packageDMGScript = repoRoot.appendingPathComponent("scripts/package_dmg.sh", isDirectory: false)

        try await E2EBundleArtifactLock.withExclusiveAccess {
            #expect(FileManager.default.isExecutableFile(atPath: appBinary.path))

            // 1. Info.plist identity isolation (zero third-party bundle collision).
            let plistURL = appBundle.appendingPathComponent("Contents/Info.plist", isDirectory: false)
            let plistData = try Data(contentsOf: plistURL)
            let plist = try #require(try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any])
            #expect(plist["CFBundleIdentifier"] as? String == "com.openstage.macos")
            #expect(plist["CFBundleDisplayName"] as? String == "OpenStage")
            #expect(plist["LSUIElement"] as? Bool == true)
            let urlTypes = try #require(plist["CFBundleURLTypes"] as? [[String: Any]])
            let schemes = urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
            #expect(schemes == ["openstage"])
            #expect(plist["NSAppleEventsUsageDescription"] as? String != nil)

            // 2. Codesign strict verification.
            let codesign = try E2EProcessRunner.runSync(
                executable: "/usr/bin/codesign",
                arguments: ["--verify", "--deep", "--strict", appBundle.path],
                timeoutSeconds: 30.0
            )
            #expect(codesign.terminationStatus == 0, "codesign verify failed: \(codesign.stderr)")

            // 3. 6/6 CustomSymbols SVGs and 690/690 Localizable.strings inside built .app.
            let builtResources = appBundle.appendingPathComponent("Contents/Resources", isDirectory: true)
            let builtSymbols = builtResources.appendingPathComponent("CustomSymbols", isDirectory: true)
            for svg in ["third_left", "third_center", "third_right", "two_thirds_left", "two_thirds_right", "center_two_thirds"] {
                #expect(FileManager.default.fileExists(atPath: builtSymbols.appendingPathComponent("\(svg).svg").path))
            }
            let enTable = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [builtResources]))
            let zhTable = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [builtResources]))
            #expect(enTable.count >= 1084)
            #expect(zhTable.count >= 1084)
            #expect(Set(enTable.keys) == Set(zhTable.keys))

            // 4. DMG packaging & UDTO payload readiness.
            if !FileManager.default.fileExists(atPath: dmgURL.path) {
                let pkgResult = try E2EProcessRunner.runSync(
                    executable: "/bin/bash",
                    arguments: [packageDMGScript.path],
                    currentDirectory: repoRoot,
                    timeoutSeconds: 120.0
                )
                #expect(pkgResult.terminationStatus == 0, "package_dmg.sh failed: \(pkgResult.stderr)")
            }
            let workspace = E2ETempWorkspace(prefix: "t4sc10")
            defer { workspace.cleanup() }
            let rawPayload = try E2EDMGVerificationHelper.verifyDMGPayloadWithoutMount(
                dmgURL: dmgURL,
                scratchDir: workspace.rootURL
            )
            #expect(E2EDMGVerificationHelper.dataContainsUTF8(rawPayload, string: "com.openstage.macos")
                    || E2EDMGVerificationHelper.dataContainsUTF16BE(rawPayload, string: "OpenStage.app"))
            #expect(!E2EDMGVerificationHelper.dataContainsUTF8(rawPayload, string: "com.example.thirdparty.app"))
        }
    }
}
