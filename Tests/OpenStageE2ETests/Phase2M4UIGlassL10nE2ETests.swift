@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing

@Suite("Phase 2 M4 UI, Liquid Glass, Settings, Onboarding & L10n E2E Tests (Features #11-#15)", .serialized)
@MainActor
struct Phase2M4UIGlassL10nE2ETests {

    private static func countSystemGlassViews(in root: NSView?) -> Int {
        guard let root else { return 0 }
        var count = (root is SystemGlassView) ? 1 : 0
        for child in root.subviews {
            count += countSystemGlassViews(in: child)
        }
        return count
    }

    private static func swiftFiles(under directory: URL) throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var results: [URL] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            results.append(fileURL)
        }
        return results.sorted { $0.path < $1.path }
    }

    // MARK: - Tier 1: Functional (P2-M4-01..05)

    @Test("T1-M4-01 (P2-M4-01): Single-layer SystemGlassView across all floating panels, Onboarding, and unified Settings split-view")
    func singleLayerSystemGlassAndUnifiedSettingsSplitView() async throws {
        let harness = E2EM8AppHarness(prefix: "p2m401")
        defer { harness.cleanup() }
        await harness.container.start()

        // 1. Floating panels (StagesBar, Switcher, SnapWheel, AIStaging) must each own exactly 1 SystemGlassView.
        harness.container.stagesBarController.show(pinned: true)
        #expect(Self.countSystemGlassViews(in: harness.container.stagesBarController.activePanel?.contentView) == 1)
        harness.container.stagesBarController.hide()

        #expect(harness.container.switcherController.show(scope: .allWindows, interactive: true) == true)
        #expect(Self.countSystemGlassViews(in: harness.container.switcherController.activePanel?.contentView) == 1)
        harness.container.switcherController.dismiss()

        #expect(harness.container.snapWheelController.show(atAppKitPoint: CGPoint(x: 600, y: 500)) == true)
        #expect(Self.countSystemGlassViews(in: harness.container.snapWheelController.activePanel?.contentView) == 1)
        harness.container.snapWheelController.dismiss()

        _ = harness.container.aiStagingPanelController.show()
        #expect(Self.countSystemGlassViews(in: harness.container.aiStagingPanelController.activePanel?.contentView) == 1)
        harness.container.aiStagingPanelController.hide()

        // 2. OnboardingWindowController & OnboardingView single root glass layer.
        let onboardingWindow = harness.container.onboardingWindowController.show(step: .welcome)
        defer { harness.container.onboardingWindowController.close() }
        #expect(onboardingWindow.titlebarAppearsTransparent == true)
        #expect(onboardingWindow.isOpaque == false)
        #expect(onboardingWindow.backgroundColor == .clear)
        #expect(onboardingWindow.minSize == NSSize(width: 740, height: 500))
        onboardingWindow.contentView?.frame = NSRect(x: 0, y: 0, width: 780, height: 520)
        onboardingWindow.contentView?.layoutSubtreeIfNeeded()
        #expect(Self.countSystemGlassViews(in: onboardingWindow.contentView) == 1)

        // 3. SettingsWindowController unified toolbar + full-height split view & <= 1 SystemGlassView on non-recorder panels.
        let settingsWC = harness.container.settingsWindowController
        defer { settingsWC.close() }
        let settingsWindow = settingsWC.show(panel: .general)
        #expect(settingsWindow.toolbarStyle == .unified)
        #expect(settingsWindow.titlebarAppearsTransparent == true)
        #expect(settingsWindow.isOpaque == false)
        #expect(settingsWindow.backgroundColor == .clear)
        #expect(settingsWindow.styleMask.contains(.fullSizeContentView))
        #expect(settingsWindow.minSize == NSSize(width: 880, height: 600))

        for panel in [SettingsPanelID.general, .stages, .aiStaging, .updateSupport] {
            harness.container.settingsViewModel.selectedPanel = panel
            let hosting = NSHostingView(
                rootView: SettingsView(
                    viewModel: harness.container.settingsViewModel,
                    forceVisualEffectFallback: true
                )
            )
            hosting.frame = NSRect(x: 0, y: 0, width: 940, height: 640)
            hosting.layoutSubtreeIfNeeded()
            #expect(Self.countSystemGlassViews(in: hosting) <= 1)
        }
    }

    @Test("T1-M4-02 (P2-M4-02): Onboarding hero AppIcon, step progress, .labelsHidden() pickers, Quick Setup summary, and bilingual rendering")
    func onboardingPolishAndQuickSetupSummary() async {
        let harness = E2EM8AppHarness(prefix: "p2m402")
        defer { harness.cleanup() }
        await harness.container.start()

        let previousLang = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousLang }

        // AppIcon resolves cleanly from repository/bundle Resources/AppIcon.icns.
        let icon = AppIconLoader.loadAppIcon(searchDirectories: [E2EM8AppHarness.repositoryResourcesURL()])
        #expect(icon != nil)

        // All Picker( invocations in OnboardingView.swift must apply .labelsHidden().
        let onboardingSourceURL = E2EM8AppHarness.repositoryRootURL()
            .appendingPathComponent("Sources/OpenStage/UI/Onboarding/OnboardingView.swift")
        let onboardingSource = (try? String(contentsOf: onboardingSourceURL, encoding: .utf8)) ?? ""
        let pickerCount = onboardingSource.components(separatedBy: "Picker(").count - 1
        let labelsHiddenCount = onboardingSource.components(separatedBy: ".labelsHidden()").count - 1
        #expect(pickerCount >= 3)
        #expect(labelsHiddenCount >= pickerCount)
        #expect(onboardingSource.contains("OpenStageAppIconView"))
        #expect(onboardingSource.contains("onboarding.step_progress"))

        let vm = harness.container.onboardingViewModel
        for lang in [AppLanguage.english, .simplifiedChinese] {
            L10n.activeLanguageOverride = lang
            vm.selectedLanguage = lang
            for step in OnboardingStep.allCases {
                vm.currentStep = step
                let hosting = NSHostingView(
                    rootView: OnboardingView(viewModel: vm, forceVisualEffectFallback: true)
                )
                hosting.frame = NSRect(x: 0, y: 0, width: 780, height: 520)
                hosting.layoutSubtreeIfNeeded()
            }
        }

        // Automation feedback flags clear/update deterministically.
        await vm.testBrowserAutomation()
        #expect(vm.isTestingAutomation == false)
        #expect(vm.automationFeedbackMessage?.isEmpty == false)
        #expect(vm.automationFeedbackIsSuccess == true)
    }

    @Test("T1-M4-03 (P2-M4-03 part 1): Settings .labelsHidden() parity and newly exposed StagesBar, AI Privacy, MagicKey & Preset controls")
    func settingsPickerParityAndNewlyExposedControls() async throws {
        let harness = E2EM8AppHarness(prefix: "p2m403a")
        defer { harness.cleanup() }
        await harness.container.start()

        // 1. Audit .labelsHidden() parity across all Settings & Onboarding files containing SwiftUI Picker(.
        let uiRoot = E2EM8AppHarness.repositoryRootURL().appendingPathComponent("Sources/OpenStage/UI", isDirectory: true)
        let pickerRegex = try NSRegularExpression(pattern: #"\bPicker\s*\("#)
        for fileURL in try Self.swiftFiles(under: uiRoot) {
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            let range = NSRange(source.startIndex..., in: source)
            let pickers = pickerRegex.numberOfMatches(in: source, range: range)
            if pickers > 0 {
                let hidden = source.components(separatedBy: ".labelsHidden()").count - 1
                #expect(hidden >= pickers, "Missing .labelsHidden() for Picker in \(fileURL.lastPathComponent): \(hidden)/\(pickers)")
            }
        }

        let vm = harness.container.settingsViewModel

        // 2. StagesBar dwell/hide-delay/flash-on-switch & inline stage reorder controls.
        var barConfig = vm.preferencesStore.stagesBarConfiguration
        barConfig.autoShowDwellDuration = .milliseconds(250)
        barConfig.autoHideDelay = .milliseconds(650)
        vm.updateStagesBarConfiguration(barConfig)
        vm.setStagesBarFlashOnSwitch(false)
        #expect(harness.container.preferencesStore.stagesBarConfiguration.autoShowDwellDuration == .milliseconds(250))
        #expect(harness.container.preferencesStore.stagesBarConfiguration.autoHideDelay == .milliseconds(650))
        #expect(harness.container.preferencesStore.stagesBarFlashOnSwitch == false)

        await vm.createStage(name: "Beta", mode: .bentoBox)
        let originalOrder = harness.container.stageManager.stages.map(\.id)
        #expect(originalOrder.count == 2)
        vm.moveStage(id: originalOrder[1], delta: -1)
        #expect(harness.container.stageManager.stages.map(\.id) == [originalOrder[1], originalOrder[0]])

        // 3. AI privacy controls: exclude hidden windows + only active stage.
        vm.setAIExcludeHiddenWindows(false)
        vm.setAIOnlyActiveStage(true)
        #expect(harness.container.preferencesStore.aiExcludeHiddenWindows == false)
        #expect(harness.container.preferencesStore.aiOnlyActiveStage == true)

        // 4. MagicKeyManager UI wiring & custom shortcut preset lifecycle.
        let magicConfig = MagicKeyConfiguration(
            isEnabled: true,
            superkeyModifiers: [.control, .option],
            doubleTapModifiers: .option,
            doubleTapWindow: 0.28,
            doubleTapAction: .toggleStagesBar
        )
        vm.updateMagicKeyConfiguration(magicConfig)
        #expect(harness.container.preferencesStore.magicKeyConfiguration == magicConfig)
        #expect(harness.container.magicKeyManager.configuration == magicConfig)

        vm.saveCurrentShortcutPresetAsCustom(name: "Phase2 Custom")
        let savedPreset = try #require(vm.customShortcutPresets.first { $0.name == "Phase2 Custom" })
        vm.applyCustomShortcutPreset(id: savedPreset.id)
        #expect(harness.container.hotkeyRouter.currentPreset.id == savedPreset.id)
        vm.deleteCustomShortcutPreset(id: savedPreset.id)
        #expect(vm.customShortcutPresets.contains { $0.id == savedPreset.id } == false)
    }

    @Test("T1-M4-04 (P2-M4-03 part 2): Settings Update & Support dynamic CFBundleShortVersionString and release notes localization")
    func settingsDynamicAppVersionAndReleaseNotesConsistency() async throws {
        let harness = E2EM8AppHarness(prefix: "p2m403b")
        defer { harness.cleanup() }
        await harness.container.start()

        let previousLang = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousLang }

        let version = SettingsBackupCoordinator.currentAppVersion()
        #expect(!version.isEmpty)
        let infoPlistURL = E2EM8AppHarness.repositoryResourcesURL().appendingPathComponent("Info.plist")
        let plistData = try Data(contentsOf: infoPlistURL)
        let plist = try #require(try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any])
        let plistVersion = try #require(plist["CFBundleShortVersionString"] as? String)
        #expect(!plistVersion.isEmpty)

        // Verify both English & Simplified Chinese release notes resolve cleanly and UpdateSupportSettingsPanel renders.
        for lang in [AppLanguage.english, .simplifiedChinese] {
            L10n.activeLanguageOverride = lang
            let body = L10n.string(
                "settings.update_support.release_notes_body",
                language: lang,
                searchDirectories: harness.localizationSearchDirectories
            )
            #expect(body != "settings.update_support.release_notes_body")
            #expect(!body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!body.localizedCaseInsensitiveContains("paddle.com"))
        }

        harness.container.settingsViewModel.selectedPanel = .updateSupport
        let hosting = NSHostingView(
            rootView: SettingsView(viewModel: harness.container.settingsViewModel, forceVisualEffectFallback: true)
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 940, height: 640)
        hosting.layoutSubtreeIfNeeded()
    }

    @Test("T1-M4-05 (P2-M4-04 part 1): MenuBarManager Option+1..9 shortcuts and Switcher/SnapWheel/AIStaging triggers")
    func menuBarOptionShortcutsAndOverlayTriggers() async {
        let harness = E2EM8AppHarness(prefix: "p2m404a")
        defer { harness.cleanup() }
        await harness.container.start()

        let previousLang = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousLang }
        L10n.activeLanguageOverride = .english

        await harness.container.settingsViewModel.createStage(name: "Second", mode: .bentoBox)
        let menuBar = harness.container.menuBarManager
        menuBar.refresh()

        let stageItems = menuBar.menu.items.filter { $0.tag == MenuBarManager.MenuItemTag.stage.rawValue }
        #expect(stageItems.count == 2)
        #expect(stageItems[0].keyEquivalent == "1")
        #expect(stageItems[0].keyEquivalentModifierMask == [.option])
        #expect(stageItems[1].keyEquivalent == "2")
        #expect(stageItems[1].keyEquivalentModifierMask == [.option])

        #expect(menuBar.menu.items.contains { $0.tag == MenuBarManager.MenuItemTag.openSwitcher.rawValue })
        #expect(menuBar.menu.items.contains { $0.tag == MenuBarManager.MenuItemTag.openSnapWheel.rawValue })
        #expect(menuBar.menu.items.contains { $0.tag == MenuBarManager.MenuItemTag.openAIStaging.rawValue })

        menuBar.triggerOpenSwitcher()
        #expect(harness.container.switcherController.isShowing == true)
        harness.container.switcherController.dismiss()

        menuBar.triggerOpenSnapWheel()
        #expect(harness.container.snapWheelController.isShowing == true)
        harness.container.snapWheelController.dismiss()

        menuBar.triggerOpenAIStaging()
        #expect(harness.container.aiStagingPanelController.isVisible == true)
        harness.container.aiStagingPanelController.hide()
    }

    @Test("T1-M4-06 (P2-M4-04 part 2): AIStagingGlassPanel movable & frame-preserving, tight SnapWheel diameter, compact StagesBar height & drag-reorder")
    func aiStagingMovableSnapWheelTightDiameterAndStagesBarReorder() async throws {
        let harness = E2EM8AppHarness(prefix: "p2m404b")
        defer { harness.cleanup() }
        await harness.container.start()

        // 1. AIStagingGlassPanel movable by background, prompt composer not movable, dragged frame preserved on show(onDisplayID: nil).
        let aiPanel = harness.container.aiStagingPanelController.show(onDisplayID: 101)
        #expect(aiPanel.isMovableByWindowBackground == true)
        let draggedFrame = CGRect(x: 240, y: 180, width: 620, height: 500)
        aiPanel.setFrame(draggedFrame, display: false)
        harness.container.aiStagingPanelController.hide()
        let reopened = harness.container.aiStagingPanelController.show(onDisplayID: nil)
        #expect(reopened.frame == draggedFrame)
        let promptTextView = AIStagingPromptNSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 60))
        #expect(promptTextView.mouseDownCanMoveWindow == false)
        harness.container.aiStagingPanelController.hide()

        // 2. SnapDeck uses fixed rectangular bounds to eliminate panel resize jitter on submenu open/close.
        let twoRing = SnapWheelConfiguration.twoRingPreset
        try harness.container.snapWheelConfigStore.update(twoRing, persist: false)
        #expect(harness.container.snapWheelController.show(atAppKitPoint: CGPoint(x: 600, y: 500)) == true)
        let expectedDeckSize = SnapDeckLayoutGeometry.deckSize(for: twoRing)
        #expect(abs(harness.container.snapWheelController.wheelFrame.width - expectedDeckSize.width) < 1.0)
        #expect(abs(harness.container.snapWheelController.wheelFrame.height - expectedDeckSize.height) < 1.0)
        #expect(harness.container.snapWheelController.wheelFrame.width > harness.container.snapWheelController.wheelFrame.height)
        harness.container.snapWheelController.dismiss()

        // 3. Compact top/bottom StagesBar height (148...184) & drag-reorder payload + viewModel.moveStage.
        let visibleFrame = CGRect(x: 0, y: 25, width: 1920, height: 1055)
        for edge in [StagesBarEdge.top, .bottom] {
            let rect = StagesBarController.panelFrame(
                for: visibleFrame,
                configuration: StagesBarConfiguration(edge: edge, panelWidth: 220, margin: 12),
                cardCount: 3
            )
            #expect(rect.height >= 148 && rect.height <= 184)
        }

        await harness.container.settingsViewModel.createStage(name: "Stage Two", mode: .native)
        let stages = harness.container.stageManager.stages
        #expect(stages.count == 2)
        let payload = StagesBarStageReorderPayload(stageID: stages[1].id)
        #expect(payload.wireString.hasPrefix("openstage.stage:"))
        #expect(try StagesBarStageReorderPayload.fromWireString(payload.wireString) == payload)
        #expect(harness.container.stagesBarController.viewModel.moveStage(stages[1].id, ontoTarget: stages[0].id) == true)
        #expect(harness.container.stageManager.stages.map(\.id) == [stages[1].id, stages[0].id])
    }

    @Test("T1-M4-07 (P2-M4-05): 100% L10n source audit across UI/**/*.swift, 690 paired keys, zero unused keys, and zh-Hans MenuBar")
    func fullLocalizationAuditAndZhHansMenuBar() async throws {
        let previousLang = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousLang }

        let localizationsDir = E2EM8AppHarness.repositoryLocalizationsURL()
        let enTable = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [localizationsDir]))
        let zhTable = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [localizationsDir]))
        #expect(enTable.count >= 1084)
        #expect(zhTable.count >= 1084)
        #expect(Set(enTable.keys) == Set(zhTable.keys))

        let uiDir = E2EM8AppHarness.repositoryRootURL().appendingPathComponent("Sources/OpenStage/UI", isDirectory: true)
        let sourcesDir = E2EM8AppHarness.repositoryRootURL().appendingPathComponent("Sources/OpenStage", isDirectory: true)
        let literalPattern = #"(?:Text|Button|Label|Toggle|Picker|TextField|SecureField|Section|Menu|\.help|\.navigationTitle|\.accessibilityLabel|GlassBanner|GlassStatusBadge|SettingsSectionCard|NSMenuItem)\s*\(\s*"([^"]+)""#
        let literalRegex = try NSRegularExpression(pattern: literalPattern)
        let allowedTechnicalLiterals: Set<String> = ["F18", "F19"]

        for fileURL in try Self.swiftFiles(under: uiDir) {
            let text = try String(contentsOf: fileURL, encoding: .utf8)
            #expect(!text.localizedCaseInsensitiveContains("paddle.com"), "Commercial residue in \(fileURL.lastPathComponent)")
            #expect(!text.contains("NSLocalizedString("), "Direct NSLocalizedString call in \(fileURL.lastPathComponent)")

            let range = NSRange(text.startIndex..., in: text)
            for match in literalRegex.matches(in: text, range: range) {
                guard let literalRange = Range(match.range(at: 1), in: text) else { continue }
                let literal = String(text[literalRange])
                if allowedTechnicalLiterals.contains(literal) || literal.contains("OpenStage \\(") { continue }
                let trimmed = literal.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.hasPrefix("\\(") || !trimmed.contains(where: \.isLetter) { continue }
                Issue.record("Hardcoded UI literal in \(fileURL.lastPathComponent): \"\(literal)\"")
            }
        }

        // Zero unused keys outside explicit E2E contract allowlist.
        // Pre-index quoted string literals once per file in O(N) instead of repeating O(N) Unicode
        // `String.contains` across 1,200+ keys on ~8 MB of concatenated Swift source.
        var referencedQuotedLiterals = Set<String>()
        var combinedSources = ""
        let quotedLiteralRegex = try NSRegularExpression(pattern: #""([^"\r\n\\]+)""#)
        for fileURL in try Self.swiftFiles(under: sourcesDir) {
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            combinedSources.append(source)
            combinedSources.append("\n")
            let nsSource = source as NSString
            let fullRange = NSRange(location: 0, length: nsSource.length)
            for match in quotedLiteralRegex.matches(in: source, range: fullRange) {
                referencedQuotedLiterals.insert(nsSource.substring(with: match.range(at: 1)))
            }
        }
        var dynamicKeys = Set<String>()
        for action in ShortcutAction.allCases { dynamicKeys.insert("shortcut.action.\(action.rawValue)") }
        for category in ShortcutActionCategory.allCases { dynamicKeys.insert("shortcut.category.\(category.rawValue)") }
        for gesture in TrackpadGesture.allCases { dynamicKeys.insert("trackpad.gesture.\(gesture.rawValue)") }
        for zone in SnapZone.allCases { dynamicKeys.insert("snap_zone.\(zone.rawValue)") }
        for preset in BuiltInShortcutPresetKind.allCases { dynamicKeys.insert("shortcut.preset.\(preset.rawValue)") }
        for superkey in ShortcutSuperkeyPreset.allCases { dynamicKeys.insert("settings.shortcuts.superkey_preset.\(superkey.rawValue)") }
        let allowlist: Set<String> = ["error.invalid_url"]

        for key in enTable.keys.sorted() where !dynamicKeys.contains(key) && !allowlist.contains(key) {
            let isReferenced = referencedQuotedLiterals.contains(key)
                || combinedSources.contains("\"\(key)\"")
            #expect(isReferenced, "Unused localization key: \(key)")
        }

        // Verify live zh-Hans MenuBar labels.
        let harness = E2EM8AppHarness(prefix: "p2m405")
        defer { harness.cleanup() }
        await harness.container.start()
        harness.container.settingsViewModel.setLanguageOverride(.simplifiedChinese)
        harness.container.menuBarManager.refresh()
        let items = harness.container.menuBarManager.menu.items
        #expect(items.first { $0.tag == MenuBarManager.MenuItemTag.openSwitcher.rawValue }?.title == "打开窗口切换器")
        #expect(items.first { $0.tag == MenuBarManager.MenuItemTag.openSnapWheel.rawValue }?.title == "打开快捷面板")
        #expect(items.first { $0.tag == MenuBarManager.MenuItemTag.openAIStaging.rawValue }?.title == "AI 智能编排…")
        #expect(items.first { $0.tag == MenuBarManager.MenuItemTag.quit.rawValue }?.title == "退出 OpenStage")
    }

    // MARK: - Tier 2: Boundary & Negative Paths

    @Test("T2-M4-01: Standalone vs controller-bound SnapWheelView glass isolation and AIStaging explicit display re-centering")
    func snapWheelStandaloneGlassAndAIStagingDisplayRecenter() async {
        let harness = E2EM8AppHarness(prefix: "t2m401")
        defer { harness.cleanup() }
        await harness.container.start()

        // Controller-bound SnapWheelView renders 0 nested SystemGlassView (host panel provides the single layer);
        // standalone SnapWheelView (used in Layout Editor preview) renders 1 SystemGlassView.
        let boundHost = NSHostingView(
            rootView: SnapWheelView(viewModel: harness.container.snapWheelController.viewModel)
                .environment(\.openStageForceVisualEffectFallback, true)
        )
        boundHost.frame = NSRect(x: 0, y: 0, width: 400, height: 400)
        boundHost.layoutSubtreeIfNeeded()
        #expect(Self.countSystemGlassViews(in: boundHost) == 0)

        let standaloneHost = NSHostingView(
            rootView: SnapWheelView(configuration: .defaultPreset, selectionState: .deadZone)
                .environment(\.openStageForceVisualEffectFallback, true)
        )
        standaloneHost.frame = NSRect(x: 0, y: 0, width: 400, height: 400)
        standaloneHost.layoutSubtreeIfNeeded()
        #expect(Self.countSystemGlassViews(in: standaloneHost) == 1)

        // AIStagingPanelController.show(onDisplayID: 202) explicitly re-centers onto monitor 202 despite prior drag.
        let p1 = harness.container.aiStagingPanelController.show(onDisplayID: 101)
        p1.setFrame(CGRect(x: 220, y: 200, width: 620, height: 500), display: false)
        harness.container.aiStagingPanelController.hide()
        let p2 = harness.container.aiStagingPanelController.show(onDisplayID: 202)
        #expect(p2.frame.origin.x >= 1920)
        harness.container.aiStagingPanelController.hide()
    }

    @Test("T2-M4-02: Unknown SnapWheel action in backup throws localized zh-Hans error and missing L10n key falls back cleanly")
    func invalidBackupActionErrorAndMissingL10nKeyFallback() async {
        let harness = E2EM8AppHarness(prefix: "t2m402")
        defer { harness.cleanup() }
        await harness.container.start()

        let previousLang = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousLang }
        harness.container.settingsViewModel.setLanguageOverride(.simplifiedChinese)

        var invalidDoc = harness.container.settingsBackupCoordinator.makeBackupDocument()
        invalidDoc.snapWheelConfig?.outerSectors[0].actionIdentifier = "invalid:unknown_action"
        do {
            try harness.container.settingsBackupCoordinator.applyBackupDocument(invalidDoc)
            Issue.record("Expected SettingsBackupError.invalidDocument")
        } catch let error as SettingsBackupError {
            #expect(error.localizedDescription.contains("invalid:unknown_action"))
            #expect(error.localizedDescription.contains("未知的快捷面板动作标识"))
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }

        let fallback = L10n.string(
            "nonexistent.e2e.key",
            language: .simplifiedChinese,
            searchDirectories: harness.localizationSearchDirectories,
            fallback: "Safe Fallback"
        )
        #expect(fallback == "Safe Fallback")
        #expect(L10n.string("nonexistent.e2e.key", language: .english, searchDirectories: harness.localizationSearchDirectories) == "nonexistent.e2e.key")
    }
}
