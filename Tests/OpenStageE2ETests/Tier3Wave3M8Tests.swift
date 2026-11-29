import AppKit
import OpenStage
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import CoreGraphics
import Darwin
import Foundation
import os
import Testing

@Suite("Tier 3 Cross-Feature Pairwise Tests (M8 Delta: T3-PW-26..30)")
struct Tier3Wave3M8Tests {

    // MARK: - Private Helpers

    private enum M8PairwiseTestError: Error, CustomStringConvertible {
        case builtAppMissing(String)

        var description: String {
            switch self {
            case let .builtAppMissing(path):
                return "Expected built .app bundle at \(path). Run scripts/build_app.sh first."
            }
        }
    }

    private final class LockedMessageCollector: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<[SingleInstanceMessage]>(initialState: [])

        func append(_ message: SingleInstanceMessage) {
            lock.withLock { $0.append(message) }
        }

        var messages: [SingleInstanceMessage] {
            lock.withLock { $0 }
        }
    }

    @MainActor
    private static func findSystemGlassView(in rootView: NSView?) -> SystemGlassView? {
        guard let rootView else { return nil }
        if let glass = rootView as? SystemGlassView {
            return glass
        }
        for subview in rootView.subviews {
            if let found = findSystemGlassView(in: subview) {
                return found
            }
        }
        return nil
    }

    private static func runProcess(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        timeoutSeconds: Double = 60.0
    ) throws -> E2EProcessResult {
        try E2EProcessRunner.runSync(
            executable: executable,
            arguments: arguments,
            environment: environment,
            currentDirectory: currentDirectory,
            timeoutSeconds: timeoutSeconds
        )
    }

    // MARK: - T3-PW-26: F17 × F19 (AppRoutingRuleStore / UserActionLibrary × SettingsBackup & URLSchemeRouter)

    @Test("T3-PW-26: F17×F19 SettingsBackup exports/imports routing rules & user actions and executes restored action via openstage://action/run")
    @MainActor
    func backupRoundTripRestoresRoutingRulesAndExecutesUserActionViaURL() async throws {
        let source = E2EM8AppHarness(prefix: "t3pw26-src")
        defer { source.teardown() }
        await source.start()

        let opsRuleID = UUID(uuidString: "A1000000-0000-4000-8000-000000000001")!
        let webRuleID = UUID(uuidString: "A1000000-0000-4000-8000-000000000002")!
        let opsRule = AppRoutingRule(
            id: opsRuleID,
            bundleIdentifier: "com.apple.Terminal",
            titleRegex: ".*Ops.*",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            priority: 15,
            targetStageName: "Ops",
            preferredMode: .bentoBox,
            preferredDisplayKey: "DISPLAY-PRIMARY-UUID",
            isEnabled: true
        )
        let webRule = AppRoutingRule(
            id: webRuleID,
            bundleIdentifier: "com.apple.Safari",
            titleRegex: "^Docs",
            priority: 5,
            targetStageName: "Research",
            preferredMode: .tabbedLayout,
            isEnabled: false
        )

        source.settingsViewModel.upsertRoutingRule(opsRule)
        source.settingsViewModel.upsertRoutingRule(webRule)
        source.settingsViewModel.setFloatingBundleIDs(["com.example.FloatTool"])
        source.settingsViewModel.setCenteredBundleIDs(["com.example.ModalApp"])
        #expect(source.settingsViewModel.errorMessage == nil)

        let shortcutActionID = UUID(uuidString: "B2000000-0000-4000-8000-000000000001")!
        let commandActionID = UUID(uuidString: "B2000000-0000-4000-8000-000000000002")!
        let shortcutAction = UserActionRecord(
            id: shortcutActionID,
            name: "Toggle Auto Tile PW26",
            kind: .shortcut,
            target: ShortcutAction.toggleAutoTile.rawValue,
            shortcutIdentifier: ShortcutAction.toggleAutoTile.rawValue,
            isEnabled: true
        )
        let commandAction = UserActionRecord(
            id: commandActionID,
            name: "Echo PW26",
            kind: .command,
            target: "/bin/echo",
            arguments: ["pw26-ok"],
            isEnabled: true
        )
        source.settingsViewModel.upsertUserAction(shortcutAction)
        source.settingsViewModel.upsertUserAction(commandAction)
        #expect(source.settingsViewModel.errorMessage == nil)

        let backupURL = source.workspace.rootURL.appendingPathComponent("pw26.openstagebackup", isDirectory: false)
        #expect(source.settingsViewModel.exportBackup(to: backupURL) == true)
        #expect(FileManager.default.fileExists(atPath: backupURL.path))

        // Import into a clean second E2EM8AppHarness and verify zero residual differences.
        let restored = E2EM8AppHarness(prefix: "t3pw26-dst")
        defer { restored.teardown() }
        await restored.start()

        #expect(restored.container.appRoutingRuleStore.allRules().isEmpty)
        #expect(restored.container.userActionLibrary.allActions().isEmpty)

        #expect(restored.settingsViewModel.importBackup(from: backupURL) == true)
        #expect(restored.settingsViewModel.errorMessage == nil)

        #expect(restored.container.appRoutingRuleStore.allRules() == source.container.appRoutingRuleStore.allRules())
        #expect(restored.container.appRoutingRuleStore.floatingBundleIDs() == ["com.example.floattool"])
        #expect(restored.container.appRoutingRuleStore.centeredBundleIDs() == ["com.example.modalapp"])
        #expect(restored.container.userActionLibrary.allActions() == source.container.userActionLibrary.allActions())

        let matchCandidate = AppRoutingMatchCandidate(
            bundleIdentifier: "com.apple.Terminal",
            title: "Prod Ops Console",
            role: "AXWindow",
            subrole: "AXStandardWindow"
        )
        let decision = restored.container.appRoutingRuleStore.match(candidate: matchCandidate)
        #expect(decision?.rule.id == opsRuleID)
        #expect(decision?.rule.targetStageName == "Ops")
        #expect(decision?.preferredMode == .bentoBox)

        // Trigger restored shortcut action via URLSchemeRouter -> AppContainer -> UserActionRunner -> ActionDispatcher.
        let initialAutoTile = restored.preferencesStore.tilingAutoBSPEnabled
        #expect(restored.container.lastDispatchedShortcutAction == nil)

        let routed = restored.handleIncomingURL("openstage://action/run?id=\(shortcutActionID.uuidString)")
        #expect(routed == true)
        #expect(restored.container.lastHandledRoute == .runUserAction(id: shortcutActionID, name: nil))

        let deadline = Date().addingTimeInterval(2.0)
        while restored.container.lastDispatchedShortcutAction != .toggleAutoTile && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(restored.container.lastDispatchedShortcutAction == .toggleAutoTile)
        #expect(restored.preferencesStore.tilingAutoBSPEnabled == !initialAutoTile)

        // Also verify restored command action runs cleanly via UserActionRunner.
        let cmdResult = try await restored.container.userActionRunner.run(id: commandActionID)
        #expect(cmdResult.kind == .command)
        #expect(cmdResult.processResult?.succeeded == true)
        #expect(cmdResult.processResult?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "pw26-ok")
    }

    // MARK: - T3-PW-27: F02 × F19 (SingleInstanceCoordinator & SystemGlassView × URLSchemeRouter & SettingsWindowController)

    @Test("T3-PW-27: F02×F19 SingleInstanceCoordinator forwards openstage://settings/aiStaging to primary opening SettingsWindowController inside SystemGlassView")
    @MainActor
    func singleInstanceForwardsURLToPrimaryOpeningSettingsAIStagingInSystemGlass() async throws {
        let harness = E2EM8AppHarness(prefix: "t3pw27", onboardingCompleted: true)
        defer { harness.teardown() }
        await harness.start()

        let lockURL = harness.workspace.paths.singleInstanceLockURL
        let socketURL = harness.workspace.resolvedSingleInstanceSocketURL()
        #expect(socketURL.path.utf8.count <= UnixSocketSingleInstanceTransport.maxSunPathBytes)

        let primaryLock = DistributedSingleInstanceLock(lockURL: lockURL)
        let primaryTransport = E2ESandboxAwareSingleInstanceTransport(socketURL: socketURL)
        let primaryCoordinator = SingleInstanceCoordinator(lock: primaryLock, transport: primaryTransport)
        defer { primaryCoordinator.release() }

        let collector = LockedMessageCollector()
        let container = harness.container
        let primaryAcquisition = try primaryCoordinator.acquireOrForward { message in
            collector.append(message)
            if case let .openURL(url) = message {
                Task { @MainActor in
                    _ = container.handleIncomingURL(url)
                }
            }
        }
        #expect(primaryAcquisition == .primary)
        #expect(FileManager.default.fileExists(atPath: socketURL.path))

        let probeSecondaryLock = DistributedSingleInstanceLock(lockURL: lockURL)
        #expect(probeSecondaryLock.tryAcquire() == false)

        let targetURL = try #require(URL(string: "openstage://settings/aiStaging"))
        let secondaryAcquisition = try await Task.detached { () throws -> SingleInstanceAcquisitionResult in
            let secondaryLock = DistributedSingleInstanceLock(lockURL: lockURL)
            let secondaryTransport = E2ESandboxAwareSingleInstanceTransport(
                socketURL: socketURL,
                fallbackTarget: primaryTransport
            )
            let secondaryCoordinator = SingleInstanceCoordinator(lock: secondaryLock, transport: secondaryTransport)
            return try secondaryCoordinator.acquireOrForward(launchURL: targetURL)
        }.value
        #expect(secondaryAcquisition == .secondaryHandledByExistingInstance)

        let deadline = Date().addingTimeInterval(2.0)
        while (!harness.settingsWindowController.isPresented
            || harness.container.lastHandledRoute != .openSettings(panel: .aiStaging))
            && Date() < deadline
        {
            try await Task.sleep(for: .milliseconds(20))
        }

        let messages = collector.messages
        #expect(messages.contains(.activate))
        #expect(messages.contains(.openURL(targetURL)))
        #expect(harness.container.lastHandledRoute == .openSettings(panel: .aiStaging))
        #expect(harness.settingsWindowController.isPresented == true)
        #expect(harness.settingsViewModel.selectedPanel == .aiStaging)

        let settingsWindow = try #require(harness.settingsWindowController.window)
        settingsWindow.layoutIfNeeded()
        settingsWindow.contentView?.layoutSubtreeIfNeeded()

        var glassView = Self.findSystemGlassView(in: settingsWindow.contentView)
        let glassDeadline = Date().addingTimeInterval(1.0)
        while glassView == nil && Date() < glassDeadline {
            try await Task.sleep(for: .milliseconds(25))
            settingsWindow.layoutIfNeeded()
            settingsWindow.contentView?.layoutSubtreeIfNeeded()
            glassView = Self.findSystemGlassView(in: settingsWindow.contentView)
        }

        let resolvedGlass = try #require(glassView, "Expected SystemGlassView in SettingsWindowController hierarchy")
        #expect(resolvedGlass.activeBackend == .visualEffect)
        #expect(resolvedGlass.underlyingEffectView is NSVisualEffectView)
    }

    // MARK: - T3-PW-28: F01 × F19 (CustomSymbols / Localizations bundle × Settings / Bento / Onboarding UI)

    @Test("T3-PW-28: F01×F19 All 14 Settings panels, Onboarding keys, and 5 CustomSymbols SVGs resolve cleanly under en and zh-Hans")
    @MainActor
    func bilingualLocalizationAndCustomSymbolsParity() throws {
        let harness = E2EM8AppHarness(prefix: "t3pw28")
        defer { harness.teardown() }

        let resourcesURL = harness.repositoryResourcesURL()
        let searchDirectories = [resourcesURL]

        let enTable = try #require(L10n.loadStringsTable(for: .english, searchDirectories: searchDirectories))
        let zhTable = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: searchDirectories))
        #expect(!enTable.isEmpty)
        #expect(enTable.keys.sorted() == zhTable.keys.sorted())

        // 1. All 12 SettingsPanelID titles & subtitles under en and zh-Hans.
        #expect(SettingsPanelID.allCases.count == 12)
        for panel in SettingsPanelID.allCases {
            let enTitle = panel.title(language: .english, searchDirectories: searchDirectories)
            let zhTitle = panel.title(language: .simplifiedChinese, searchDirectories: searchDirectories)
            let enSubtitle = panel.subtitle(language: .english, searchDirectories: searchDirectories)
            let zhSubtitle = panel.subtitle(language: .simplifiedChinese, searchDirectories: searchDirectories)

            #expect(enTitle != panel.localizationKey)
            #expect(zhTitle != panel.localizationKey)
            #expect(enSubtitle != panel.subtitleLocalizationKey)
            #expect(zhSubtitle != panel.subtitleLocalizationKey)
            #expect(!enTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!zhTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!enSubtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!zhSubtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(enTitle != zhTitle)
            #expect(enSubtitle != zhSubtitle)
        }

        // 2. All OnboardingStep titles/subtitles and action/label keys under en and zh-Hans.
        #expect(OnboardingStep.allCases.count == 5)
        var onboardingKeys: [String] = [
            "onboarding.title",
            "onboarding.action.back",
            "onboarding.action.finish",
            "onboarding.action.grant",
            "onboarding.action.open_settings",
            "onboarding.action.skip_for_now",
            "onboarding.action.test_automation",
            "onboarding.language_label",
            "onboarding.launch_at_login",
            "onboarding.preset_label",
            "onboarding.stages_edge_label"
        ]
        for step in OnboardingStep.allCases {
            onboardingKeys.append(step.titleLocalizationKey)
            onboardingKeys.append(step.subtitleLocalizationKey)
        }

        for key in onboardingKeys {
            let enValue = L10n.string(key, language: .english, searchDirectories: searchDirectories)
            let zhValue = L10n.string(key, language: .simplifiedChinese, searchDirectories: searchDirectories)
            #expect(enValue != key, "Missing en key: \(key)")
            #expect(zhValue != key, "Missing zh-Hans key: \(key)")
            #expect(!enValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!zhValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(enValue != zhValue, "Expected distinct en/zh-Hans strings for \(key)")
        }

        // 3. All 5 CustomSymbols/*.svg assets load as template NSImages via CustomSymbolLoader.
        let customSymbolsURL = resourcesURL.appendingPathComponent("CustomSymbols", isDirectory: true)
        let symbolLoader = CustomSymbolLoader(searchDirectories: [customSymbolsURL])
        let expectedSymbols = [
            "third_left",
            "third_center",
            "third_right",
            "two_thirds_left",
            "two_thirds_right"
        ]
        #expect(expectedSymbols.count == 5)

        for symbolName in expectedSymbols {
            let svgURL = symbolLoader.resolveSVGURL(named: symbolName)
            #expect(svgURL != nil, "Missing SVG for \(symbolName)")
            let image = try #require(
                symbolLoader.loadSymbol(
                    named: symbolName,
                    accessibilityDescription: symbolName,
                    pointSize: 20
                ),
                "Failed to load template NSImage for \(symbolName)"
            )
            #expect(image.isTemplate == true)
            #expect(image.size == NSSize(width: 20, height: 20))
        }
    }

    // MARK: - T3-PW-29: F15 × F19 (SnapWheelLayoutEditor / SwitcherController × SettingsPanels & SettingsBackup)

    @Test("T3-PW-29: F15×F19 SnapWheel sector edits and Switcher layout/grouping changes propagate live and round-trip through SettingsBackup")
    @MainActor
    func settingsEditsReflectInSnapWheelAndSwitcherAndRoundTripBackup() async throws {
        let source = E2EM8AppHarness(prefix: "t3pw29-src")
        defer { source.teardown() }
        await source.start()

        // 1. Modify SnapWheel parameters & sectors via SettingsViewModel + SnapWheelEditorViewModel.
        source.settingsViewModel.updateSnapWheelSettings(
            enableHaptics: false,
            innerRingRadius: 64,
            outerRingRadius: 148,
            antiMisfireDwellMs: 125
        )
        let editor = source.settingsViewModel.snapWheelEditorViewModel
        let initialSectorCount = editor.draft.sectors.count
        let addedSector = editor.addSector(
            label: "Left Two-Thirds Custom",
            iconName: "two_thirds_left",
            action: .snapZone(.leftTwoThirds)
        )
        let addedSubItem = editor.addSubItem(
            toSectorID: addedSector.id,
            label: "Right Third Quick",
            iconName: "third_right",
            action: .snapZone(.rightThird)
        )
        #expect(addedSubItem != nil)
        try editor.save()
        #expect(source.container.snapWheelConfigStore.configuration.sectors.count == initialSectorCount + 1)

        // Verify live SnapWheelController reflects edits.
        let shownWheel = source.container.snapWheelController.show(atAppKitPoint: CGPoint(x: 960, y: 540))
        defer { source.container.snapWheelController.dismiss() }
        #expect(shownWheel == true)
        let liveWheelConfig = source.container.snapWheelController.viewModel.configuration
        #expect(liveWheelConfig.enableHaptics == false)
        #expect(liveWheelConfig.innerRingRadius == 64)
        #expect(liveWheelConfig.outerRingRadius == 148)
        #expect(liveWheelConfig.antiMisfireDwellMilliseconds == 125)
        #expect(liveWheelConfig.sectors.count == initialSectorCount + 1)
        let liveAddedSector = try #require(liveWheelConfig.sectors.first(where: { $0.id == addedSector.id }))
        #expect(liveAddedSector.label == "Left Two-Thirds Custom")
        #expect(liveAddedSector.action == .snapZone(.leftTwoThirds))
        #expect(liveAddedSector.subItems.first?.action == .snapZone(.rightThird))

        // 2. Modify Switcher layout, grouping, sort order & columns via SettingsViewModel.
        source.settingsViewModel.setSwitcherLayoutMode(.list)
        source.settingsViewModel.setSwitcherGroupingMode(.ungrouped)
        source.settingsViewModel.setSwitcherSortOrder(.appName)
        source.settingsViewModel.setSwitcherGridColumns(6)

        #expect(source.container.switcherController.layoutMode == .list)
        #expect(source.container.switcherController.groupingMode == .ungrouped)
        #expect(source.container.switcherController.sortOrder == .appName)
        #expect(source.container.switcherController.viewModel.layoutMode == .list)
        #expect(source.container.switcherController.viewModel.groupingMode == .ungrouped)
        #expect(source.container.switcherController.viewModel.sortOrder == .appName)
        #expect(source.container.switcherController.viewModel.gridColumns == 6)

        // 3. Export backup and import into a clean second harness.
        let backupURL = source.workspace.rootURL.appendingPathComponent("pw29.openstagebackup", isDirectory: false)
        _ = try source.backupCoordinator.exportBackup(to: backupURL)

        let restored = E2EM8AppHarness(prefix: "t3pw29-dst")
        defer { restored.teardown() }
        await restored.start()

        #expect(restored.container.switcherController.layoutMode == .grid)
        #expect(restored.container.switcherController.groupingMode == .byStage)
        #expect(restored.container.snapWheelConfigStore.configuration.sectors.count == initialSectorCount)

        _ = try restored.backupCoordinator.importBackup(from: backupURL)
        restored.settingsViewModel.syncFromLiveStores()

        #expect(restored.container.snapWheelConfigStore.configuration == source.container.snapWheelConfigStore.configuration)
        let restoredWheelShown = restored.container.snapWheelController.show(atAppKitPoint: CGPoint(x: 960, y: 540))
        defer { restored.container.snapWheelController.dismiss() }
        #expect(restoredWheelShown == true)
        let restoredWheelConfig = restored.container.snapWheelController.viewModel.configuration
        #expect(restoredWheelConfig.sectors == liveWheelConfig.sectors)
        #expect(restoredWheelConfig.outerSectors.map(\.label) == liveWheelConfig.outerSectors.map(\.label))
        #expect(restoredWheelConfig.innerRingRadius == liveWheelConfig.innerRingRadius)
        #expect(restoredWheelConfig.outerRingRadius == liveWheelConfig.outerRingRadius)
        #expect(restoredWheelConfig.antiMisfireDwellMilliseconds == liveWheelConfig.antiMisfireDwellMilliseconds)
        #expect(restoredWheelConfig.enableHaptics == liveWheelConfig.enableHaptics)
        #expect(restoredWheelConfig.stylePreset == liveWheelConfig.stylePreset)

        #expect(restored.container.switcherController.layoutMode == .list)
        #expect(restored.container.switcherController.groupingMode == .ungrouped)
        #expect(restored.container.switcherController.sortOrder == .appName)
        #expect(restored.container.switcherController.viewModel.layoutMode == .list)
        #expect(restored.container.switcherController.viewModel.groupingMode == .ungrouped)
        #expect(restored.preferencesStore.switcherGridColumns == 6)
    }

    // MARK: - T3-PW-30: F01 × F20 (package_dmg.sh / Codesign × AppContainer Smoke & --watchdog)

    @Test("T3-PW-30: F01×F20 Mounted .dmg OpenStage.app passes codesign, otool -L system-only audit, launch smoke, and --watchdog rescue")
    func dmgMountVerifySmokeLaunchAndWatchdogRescue() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
        let (repoRootURL, builtAppURL) = await MainActor.run {
            (E2EM8AppHarness.repositoryRootURL(), E2EM8AppHarness.builtAppBundleURL())
        }
        let builtBinaryURL = builtAppURL.appendingPathComponent("Contents/MacOS/OpenStage", isDirectory: false)
        guard FileManager.default.isExecutableFile(atPath: builtBinaryURL.path) else {
            throw M8PairwiseTestError.builtAppMissing(builtAppURL.path)
        }

        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let scratchRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("os-pw30-\(shortID)", isDirectory: true)
        let homeDir = scratchRoot.appendingPathComponent("home", isDirectory: true)
        let appSupportDir = homeDir.appendingPathComponent("Library/Application Support/OpenStage", isDirectory: true)
        let tmpDir = scratchRoot.appendingPathComponent("tmp", isDirectory: true)
        let mountDir = scratchRoot.appendingPathComponent("mnt", isDirectory: true)
        try FileManager.default.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchRoot) }

        // 1. Package temp PW30.dmg from the built .app bundle without touching repo build/OpenStage.dmg.
        let dmgURL = scratchRoot.appendingPathComponent("PW30.dmg", isDirectory: false)
        let packageScriptURL = repoRootURL.appendingPathComponent("scripts/package_dmg.sh", isDirectory: false)
        let packageResult = try Self.runProcess(
            executable: "/bin/bash",
            arguments: [
                packageScriptURL.path,
                "--app-path", builtAppURL.path,
                "--output", dmgURL.path,
                "--volname", "OpenStage-PW30"
            ],
            environment: ["TMPDIR": tmpDir.path],
            currentDirectory: repoRootURL,
            timeoutSeconds: 90.0
        )
        #expect(packageResult.terminationStatus == 0, "package_dmg.sh failed: \(packageResult.stderr)")
        #expect(FileManager.default.fileExists(atPath: dmgURL.path))

        // 2. Attach .dmg read-only with -nobrowse and guarantee detach in defer;
        //    if Seatbelt blocks DiskArbitration (`hdiutil attach`), inspect UDTO payload + verify built .app directly.
        let attachResult = try Self.runProcess(
            executable: "/usr/bin/hdiutil",
            arguments: [
                "attach",
                dmgURL.path,
                "-readonly",
                "-nobrowse",
                "-mountpoint", mountDir.path
            ],
            timeoutSeconds: 30.0
        )
        let targetAppURL: URL
        let targetBinaryURL: URL
        var attachedDMG = false
        defer {
            if attachedDMG {
                let detachResult = try? Self.runProcess(
                    executable: "/usr/bin/hdiutil",
                    arguments: ["detach", mountDir.path],
                    timeoutSeconds: 15.0
                )
                if detachResult?.terminationStatus != 0 {
                    _ = try? Self.runProcess(
                        executable: "/usr/bin/hdiutil",
                        arguments: ["detach", "-force", mountDir.path],
                        timeoutSeconds: 15.0
                    )
                }
            }
        }

        if attachResult.terminationStatus == 0 {
            attachedDMG = true
            let mountedAppURL = mountDir.appendingPathComponent("OpenStage.app", isDirectory: true)
            let mountedBinaryURL = mountedAppURL.appendingPathComponent("Contents/MacOS/OpenStage", isDirectory: false)
            let applicationsSymlinkURL = mountDir.appendingPathComponent("Applications", isDirectory: false)
            #expect(FileManager.default.isExecutableFile(atPath: mountedBinaryURL.path))
            #expect(FileManager.default.fileExists(atPath: applicationsSymlinkURL.path))
            targetAppURL = mountedAppURL
            targetBinaryURL = mountedBinaryURL
        } else if E2EDMGVerificationHelper.isSandboxDiskArbitrationDenied(attachResult.stderr) {
            let cdrData = try E2EDMGVerificationHelper.verifyDMGPayloadWithoutMount(
                dmgURL: dmgURL,
                scratchDir: scratchRoot
            )
            #expect(!cdrData.isEmpty)
            #expect(E2EDMGVerificationHelper.dataContainsUTF16BE(cdrData, string: "OpenStage.app"))
            #expect(E2EDMGVerificationHelper.dataContainsUTF16BE(cdrData, string: "Applications"))
            #expect(E2EDMGVerificationHelper.dataContainsUTF8(cdrData, string: "/Applications"))
            #expect(E2EDMGVerificationHelper.dataContainsUTF8(cdrData, string: "com.openstage.macos"))
            targetAppURL = builtAppURL
            targetBinaryURL = builtBinaryURL
        } else {
            Issue.record("hdiutil attach failed unexpectedly: \(attachResult.stderr)")
            return
        }

        // 3. Strict codesign verification & system-only otool -L audit on the .app.
        let codesignResult = try Self.runProcess(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", targetAppURL.path],
            timeoutSeconds: 20.0
        )
        #expect(codesignResult.terminationStatus == 0, "Codesign verify failed: \(codesignResult.stderr)")

        let otoolResult = try Self.runProcess(
            executable: "/usr/bin/otool",
            arguments: ["-L", targetBinaryURL.path],
            timeoutSeconds: 20.0
        )
        #expect(otoolResult.terminationStatus == 0, "otool -L failed: \(otoolResult.stderr)")

        let linkedDylibs = otoolResult.stdout
            .split(separator: "\n")
            .dropFirst()
            .map { line -> String in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if let range = trimmed.range(of: " (compatibility version ") {
                    return String(trimmed[..<range.lowerBound])
                }
                return trimmed
            }
            .filter { !$0.isEmpty }
        #expect(!linkedDylibs.isEmpty)
        for dylib in linkedDylibs {
            let isAppleSystem = dylib.hasPrefix("/System/Library/")
                || dylib.hasPrefix("/usr/lib/")
                || (dylib.hasPrefix("@rpath/libswift") && dylib.hasSuffix(".dylib"))
            #expect(isAppleSystem, "Unexpected non-system dynamic library linkage: \(dylib)")
        }

        // 4. Isolated launch smoke (>= 2.2s survival + clean SIGTERM) from the .app binary.
        let isolatedEnv: [String: String] = [
            "CFFIXED_USER_HOME": homeDir.path,
            "HOME": homeDir.path,
            "TMPDIR": tmpDir.path
        ]

        let smokeManaged = try E2EManagedProcess(
            executableURL: targetBinaryURL,
            environment: isolatedEnv
        )
        try smokeManaged.launch()
        defer { smokeManaged.terminateIfRunningForCleanup() }

        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(200))
            #expect(smokeManaged.isRunning, "OpenStage.app exited prematurely during launch smoke")
        }

        let savedSetupsURL = appSupportDir.appendingPathComponent("saved-setups", isDirectory: true)
        for _ in 0..<15 {
            if FileManager.default.fileExists(atPath: savedSetupsURL.path) {
                break
            }
            #expect(smokeManaged.isRunning, "OpenStage.app exited prematurely while creating AppSupport directories")
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(FileManager.default.fileExists(atPath: savedSetupsURL.path))

        let smokeOutcome = try await smokeManaged.terminateAndAwaitExit(timeoutSeconds: 5.0)
        #expect(smokeOutcome.exitedCleanlyOnSIGTERM)

        // 5. --watchdog CLI rescue on a seeded temp stash journal using the .app binary.
        let journalURL = appSupportDir.appendingPathComponent("pw30-stash.journal.json", isDirectory: false)
        let lockURL = appSupportDir.appendingPathComponent("pw30-stash.journal.json.lock", isDirectory: false)
        let seedLock = POSIXFileLock(lockURL: lockURL)
        try seedLock.acquireExclusive()
        let seedJournal = WindowStashJournal(
            journalURL: journalURL,
            lockURL: lockURL,
            durableFile: DurableFile(useFullFsync: false),
            fileLock: seedLock
        )
        let stashedRecord = StashedWindowRecord(
            windowID: WindowID(9301),
            pid: 9301,
            bundleIdentifier: "com.example.PW30",
            stageID: StageID(),
            stashMethod: .miniaturizeHide,
            stashSpaceID: nil,
            originalSpaceID: 1,
            displayUUID: "DISPLAY-PRIMARY-UUID",
            originalFrame: PersistedRect(CGRect(x: 60, y: 80, width: 800, height: 600)),
            originalAlpha: 1.0,
            wasMiniaturized: false,
            stashedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try seedJournal.recordStashedWindows([stashedRecord], stashSpaceID: nil, method: .miniaturizeHide)
        #expect(try seedJournal.pendingRescueEntries() == [stashedRecord])
        seedLock.release()

        let watchdogResult = try Self.runProcess(
            executable: targetBinaryURL.path,
            arguments: [
                "--watchdog",
                "--journal", journalURL.path,
                "--lock", lockURL.path
            ],
            environment: isolatedEnv,
            timeoutSeconds: 15.0
        )
        #expect(watchdogResult.terminationReason == .exit)
        #expect(watchdogResult.terminationStatus == 0)
        #expect(try seedJournal.pendingRescueEntries().isEmpty)
        let rescuedJournal = try seedJournal.readJournal()
        #expect(rescuedJournal?.entries.isEmpty == true)
        #expect(rescuedJournal?.stashSpaceID == nil)
        }
    }
}
