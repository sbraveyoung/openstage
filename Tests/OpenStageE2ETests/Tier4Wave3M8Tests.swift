import AppKit
import OpenStage
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
@preconcurrency import Carbon.HIToolbox
import CoreGraphics
import Darwin
import Foundation
import os
import Testing

private enum Tier4M8ScenarioError: Error, CustomStringConvertible {
    case appBundleMissing(String)
    case scriptMissing(String)

    var description: String {
        switch self {
        case let .appBundleMissing(path):
            return "Expected built .app bundle at \(path). Run scripts/build_app.sh first."
        case let .scriptMissing(path):
            return "Expected packaging script at \(path)."
        }
    }
}

@Suite("Tier 4 Real-World Application Scenarios (M8 & Final: T4-SC-01, T4-SC-10)")
struct Tier4Wave3M8Tests {

    private func makeIsolatedTempDirectory(prefix: String) throws -> URL {
        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(shortID)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func runProcess(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        timeoutSeconds: Double = 45.0
    ) throws -> E2EProcessResult {
        try E2EProcessRunner.runSync(
            executable: executable,
            arguments: arguments,
            environment: environment,
            currentDirectory: currentDirectory,
            timeoutSeconds: timeoutSeconds
        )
    }

    @MainActor
    private func waitUntil(
        timeoutSeconds: Double = 3.0,
        pollMilliseconds: Int = 20,
        condition: @MainActor () -> Bool
    ) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() {
                return true
            }
            try await Task.sleep(for: .milliseconds(pollMilliseconds))
        }
        return condition()
    }

    private func assertCleanRoomStrings(_ content: String, context: String) throws {
        let forbiddenPatterns = [
            "Paddle",
            "StoreKit",
            "LicenseKey",
            "license_key",
            "Paywall",
            "ReceiptValidation",
            "ReceiptValidator",
            "SubscriptionManager",
            "activateLicense",
            "accountLogin",
            #"\bDRM\b"#
        ]
        let regex = try NSRegularExpression(pattern: forbiddenPatterns.joined(separator: "|"))
        let range = NSRange(content.startIndex..<content.endIndex, in: content)
        #expect(regex.firstMatch(in: content, range: range) == nil, "Forbidden clean-room symbol found in \(context)")
    }

    private func assertJSONTreeContainsNoSecretKeys(_ object: Any, path: String = "$") {
        if let dict = object as? [String: Any] {
            for (key, value) in dict {
                let lowerKey = key.lowercased()
                #expect(
                    !SettingsBackupService.forbiddenSecretKeys.contains(lowerKey),
                    "Forbidden secret key '\(key)' found at \(path)"
                )
                assertJSONTreeContainsNoSecretKeys(value, path: "\(path).\(key)")
            }
        } else if let array = object as? [Any] {
            for (idx, item) in array.enumerated() {
                assertJSONTreeContainsNoSecretKeys(item, path: "\(path)[\(idx)]")
            }
        }
    }

    // MARK: - T4-SC-01: Fresh Install, Onboarding, TCC Hot-Recovery & Bilingual Verification

    @Test("T4-SC-01: Built .app bundle/codesign/otool/clean-room, DMG packaging & verify, isolated launch smoke, 5-step Onboarding, AX loss hot-recovery, 212-key bilingual parity & 5/5 SVGs")
    @MainActor
    func freshInstallOnboardingTCCHotRecoveryAndBilingualParity() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
        let repoRoot = E2EM8AppHarness.repositoryRootURL()
        let appBundleURL = E2EM8AppHarness.builtAppBundleURL()
        let appBinaryURL = appBundleURL.appendingPathComponent("Contents/MacOS/OpenStage", isDirectory: false)
        let infoPlistURL = appBundleURL.appendingPathComponent("Contents/Info.plist", isDirectory: false)
        let packageDMGScript = repoRoot.appendingPathComponent("scripts/package_dmg.sh", isDirectory: false)

        guard FileManager.default.isExecutableFile(atPath: appBinaryURL.path) else {
            throw Tier4M8ScenarioError.appBundleMissing(appBundleURL.path)
        }
        guard FileManager.default.isExecutableFile(atPath: packageDMGScript.path) else {
            throw Tier4M8ScenarioError.scriptMissing(packageDMGScript.path)
        }

        // 1. Verify built OpenStage.app: codesign, Info.plist (LSUIElement + openstage://), otool -L, zero DRM/license symbols.
        let codesignVerify = try runProcess(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", appBundleURL.path]
        )
        #expect(codesignVerify.terminationStatus == 0, "codesign verify failed: \(codesignVerify.stderr)")

        let plutilResult = try runProcess(
            executable: "/usr/bin/plutil",
            arguments: ["-lint", infoPlistURL.path]
        )
        #expect(plutilResult.terminationStatus == 0, "Info.plist lint failed: \(plutilResult.stderr)")

        let plistData = try Data(contentsOf: infoPlistURL)
        let plist = try #require(
            try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
        )
        #expect(plist["CFBundleIdentifier"] as? String == "com.openstage.macos")
        #expect(plist["CFBundleExecutable"] as? String == "OpenStage")
        #expect(plist["LSUIElement"] as? Bool == true)
        #expect(plist["LSMinimumSystemVersion"] as? String == "14.0")

        let urlTypes = plist["CFBundleURLTypes"] as? [[String: Any]] ?? []
        let schemes = urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        #expect(schemes.contains("openstage"))

        let otoolResult = try runProcess(
            executable: "/usr/bin/otool",
            arguments: ["-L", appBinaryURL.path]
        )
        #expect(otoolResult.terminationStatus == 0)
        let linkedLibraries = otoolResult.stdout
            .split(separator: "\n")
            .dropFirst()
            .map { rawLine -> String in
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if let range = trimmed.range(of: " (compatibility version ") {
                    return String(trimmed[..<range.lowerBound])
                }
                return trimmed
            }
            .filter { !$0.isEmpty }
        #expect(!linkedLibraries.isEmpty)
        for dylib in linkedLibraries {
            let isAppleSystem = dylib.hasPrefix("/System/Library/")
                || dylib.hasPrefix("/usr/lib/")
                || (dylib.hasPrefix("@rpath/libswift") && dylib.hasSuffix(".dylib"))
            #expect(isAppleSystem, "Unexpected non-system linkage: \(dylib)")
        }

        let stringsResult = try runProcess(
            executable: "/usr/bin/strings",
            arguments: [appBinaryURL.path]
        )
        #expect(stringsResult.terminationStatus == 0)
        try assertCleanRoomStrings(stringsResult.stdout, context: appBinaryURL.path)

        // 2. Package temp .dmg via scripts/package_dmg.sh --app-path <built .app> --output <temp>/SC01.dmg & verify.
        let tempRoot = try makeIsolatedTempDirectory(prefix: "t4sc01-dmg")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let dmgTMPDIR = tempRoot.appendingPathComponent("tmp", isDirectory: true)
        let smokeHome = tempRoot.appendingPathComponent("smoke-home", isDirectory: true)
        let smokeAppSupport = smokeHome.appendingPathComponent("Library/Application Support/OpenStage", isDirectory: true)
        try FileManager.default.createDirectory(at: dmgTMPDIR, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: smokeAppSupport, withIntermediateDirectories: true)

        let sc01DMGURL = tempRoot.appendingPathComponent("SC01.dmg", isDirectory: false)
        let dmgBuildResult = try runProcess(
            executable: "/bin/bash",
            arguments: [
                packageDMGScript.path,
                "--app-path", appBundleURL.path,
                "--output", sc01DMGURL.path,
                "--volname", "OpenStageSC01"
            ],
            environment: ["TMPDIR": dmgTMPDIR.path],
            currentDirectory: repoRoot,
            timeoutSeconds: 90.0
        )
        #expect(dmgBuildResult.terminationStatus == 0, "package_dmg.sh failed: \(dmgBuildResult.stderr)")
        #expect(FileManager.default.fileExists(atPath: sc01DMGURL.path))

        let dmgVerifyResult = try runProcess(
            executable: "/usr/bin/hdiutil",
            arguments: ["verify", sc01DMGURL.path],
            timeoutSeconds: 45.0
        )
        #expect(dmgVerifyResult.terminationStatus == 0, "hdiutil verify failed: \(dmgVerifyResult.stderr)")

        // 3. Smoke-launch .app inside isolated CFFIXED_USER_HOME/HOME/TMPDIR for >= 2.2s and terminate cleanly via SIGTERM.
        let smokeManaged = try E2EManagedProcess(
            executableURL: appBinaryURL,
            environment: [
                "CFFIXED_USER_HOME": smokeHome.path,
                "HOME": smokeHome.path,
                "TMPDIR": dmgTMPDIR.path
            ]
        )
        try smokeManaged.launch()
        defer { smokeManaged.terminateIfRunningForCleanup() }

        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(200))
            #expect(smokeManaged.isRunning, "OpenStage.app terminated prematurely during isolated launch smoke")
        }
        let smokeSavedSetupsURL = smokeAppSupport.appendingPathComponent("saved-setups", isDirectory: true)
        for _ in 0..<15 {
            if FileManager.default.fileExists(atPath: smokeSavedSetupsURL.path) {
                break
            }
            #expect(smokeManaged.isRunning, "OpenStage.app terminated prematurely while creating AppSupport directories")
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(FileManager.default.fileExists(atPath: smokeSavedSetupsURL.path))

        let smokeOutcome = try await smokeManaged.terminateAndAwaitExit(timeoutSeconds: 5.0)
        #expect(smokeOutcome.exitedCleanlyOnSIGTERM)

        // 4. Fresh Install 5-step Onboarding flow (.welcome -> .accessibility -> .screenRecording -> .automation -> .quickSetup -> finishOnboarding).
        let harness = E2EM8AppHarness(
            prefix: "t4sc01-app",
            axGranted: false,
            screenRecordingGranted: false,
            automationStatus: .notDetermined,
            launchAtLoginStatus: .notRegistered,
            enableLiveInputHooks: true,
            onboardingCompleted: false,
            preferBuiltAppResources: true
        )
        defer { harness.teardown() }

        await harness.start()

        let onboardingVM = harness.onboardingViewModel
        let onboardingWC = harness.onboardingWindowController

        #expect(harness.preferencesStore.onboardingCompleted == false)
        #expect(onboardingVM.currentStep == .welcome)
        #expect(onboardingVM.canContinueCurrentStep == true)
        #expect(harness.permissionsManager.accessibilityRecoveryState == .awaitingInitialGrant)

        let onboardingWindow = onboardingWC.show(step: .welcome)
        #expect(onboardingWC.isPresented == true)
        #expect(onboardingWindow.contentView != nil)

        // Step 1 -> 2: Accessibility (gated until granted).
        onboardingVM.nextStep()
        #expect(onboardingVM.currentStep == .accessibility)
        #expect(onboardingVM.isAccessibilityGranted == false)
        #expect(onboardingVM.canContinueCurrentStep == false)

        onboardingVM.openAccessibilitySettings()
        #expect(harness.tccChecker.state.openSettingsKinds.contains(.accessibility))
        #expect(onboardingVM.requestAccessibility() == false)
        #expect(harness.tccChecker.state.axPromptCount == 1)

        harness.tccChecker.setAXGranted(true)
        await onboardingVM.refreshPermissions()
        #expect(onboardingVM.isAccessibilityGranted == true)
        #expect(onboardingVM.canContinueCurrentStep == true)
        #expect(harness.permissionsManager.accessibilityRecoveryState == .healthy)

        // Step 2 -> 3: Screen Recording (skippable).
        onboardingVM.nextStep()
        #expect(onboardingVM.currentStep == .screenRecording)
        #expect(onboardingVM.isScreenRecordingGranted == false)
        #expect(onboardingVM.canContinueCurrentStep == true)

        // Step 3 -> 4: Automation (skippable, verify explicit request flow).
        onboardingVM.nextStep()
        #expect(onboardingVM.currentStep == .automation)
        #expect(onboardingVM.canContinueCurrentStep == true)
        harness.tccChecker.setAutomationStatus(.granted)
        let autoStatus = await onboardingVM.requestAutomation(bundleIdentifier: "com.apple.Safari")
        #expect(autoStatus == .granted)
        #expect(onboardingVM.isAutomationGranted == true)

        // Step 4 -> 5: Quick Setup & finishOnboarding().
        onboardingVM.nextStep()
        #expect(onboardingVM.currentStep == .quickSetup)
        #expect(onboardingVM.isLastStep == true)

        onboardingVM.applyQuickSetupPreset(.rectangleCompatible)
        onboardingVM.selectedStagesBarEdge = .right
        onboardingVM.setLaunchAtLogin(true)
        onboardingVM.finishOnboarding()
        onboardingWC.close()

        #expect(onboardingWC.isPresented == false)
        #expect(harness.preferencesStore.onboardingCompleted == true)
        #expect(harness.preferencesStore.stagesBarConfiguration.edge == .right)
        #expect(harness.container.stagesBarController.configuration.edge == .right)
        #expect(harness.launchAtLoginService.status == .enabled)
        #expect(harness.container.hotkeyRouter.currentPreset.id == BuiltInShortcutPresetKind.rectangleCompatible.rawValue)

        // 5. Simulate AX permission revoke -> .lostAwaitingRecovery -> re-grant -> .recovered hot-recovery via PermissionsManager + AppContainer hooks.
        #expect(harness.container.hotkeyRouter.isStarted == true)
        #expect(harness.container.rawTrackpadGestureMonitor.isRunning == true)

        harness.tccChecker.setAXGranted(false)
        let lostDetected = try await waitUntil(timeoutSeconds: 2.0) {
            if case .lostAwaitingRecovery = harness.permissionsManager.accessibilityRecoveryState {
                return true
            }
            return false
        }
        #expect(lostDetected == true)
        #expect(harness.permissionsManager.accessibilityLostDuringSession == true)
        #expect(harness.permissionsManager.snapshot.accessibility == .denied)
        #expect(harness.container.hotkeyRouter.isStarted == false)
        #expect(harness.container.rawTrackpadGestureMonitor.isRunning == false)

        harness.tccChecker.setAXGranted(true)
        let recoveredDetected = try await waitUntil(timeoutSeconds: 2.0) {
            if case .recovered = harness.permissionsManager.accessibilityRecoveryState {
                return true
            }
            return false
        }
        #expect(recoveredDetected == true)
        #expect(harness.permissionsManager.accessibilityLostDuringSession == false)
        #expect(harness.permissionsManager.snapshot.accessibility == .granted)
        #expect(harness.container.hotkeyRouter.isStarted == true)
        #expect(harness.container.rawTrackpadGestureMonitor.isRunning == true)
        #expect(harness.eventTapManager.isRunning == true)

        // 6. Verify en/zh-Hans bilingual key parity & 5/5 CustomSymbols SVGs.
        let enTable = try #require(harness.loadStringsTable(for: .english))
        let zhTable = try #require(harness.loadStringsTable(for: .simplifiedChinese))
        #expect(enTable.count == 1044)
        #expect(zhTable.count == 1044)
        #expect(Set(enTable.keys) == Set(zhTable.keys))

        for (key, value) in enTable {
            #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty en value for key \(key)")
        }
        for (key, value) in zhTable {
            #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty zh-Hans value for key \(key)")
        }

        for panel in SettingsPanelID.allCases {
            let enTitle = panel.title(language: .english, searchDirectories: harness.localizationSearchDirectories)
            let zhTitle = panel.title(language: .simplifiedChinese, searchDirectories: harness.localizationSearchDirectories)
            #expect(enTitle != panel.localizationKey && !enTitle.isEmpty)
            #expect(zhTitle != panel.localizationKey && !zhTitle.isEmpty)
        }
        for step in OnboardingStep.allCases {
            let enStep = harness.localizedString(step.titleLocalizationKey, language: .english)
            let zhStep = harness.localizedString(step.titleLocalizationKey, language: .simplifiedChinese)
            #expect(enStep != step.titleLocalizationKey && !enStep.isEmpty)
            #expect(zhStep != step.titleLocalizationKey && !zhStep.isEmpty)
        }

        let expectedSymbols = [
            "third_left",
            "third_center",
            "third_right",
            "two_thirds_left",
            "two_thirds_right"
        ]
        for symbolName in expectedSymbols {
            let svgURL = harness.symbolLoader.resolveSVGURL(named: symbolName)
            #expect(svgURL != nil, "Missing SVG asset \(symbolName)")
            let image = harness.symbolLoader.loadSymbol(named: symbolName, pointSize: 18)
            #expect(image != nil, "Failed loading NSImage for \(symbolName)")
            #expect(image?.isTemplate == true)
            #expect(image?.size == NSSize(width: 18, height: 18))
        }
        }
    }

    // MARK: - T4-SC-10: Full Settings Backup/Restore, URL Deep-Link Handoff & Distribution Smoke

    @Test("T4-SC-10: 14-panel SettingsBackup round-trip with Keychain secret exclusion, tamper rejection, SingleInstance IPC deep-link handoff, DMG mount/codesign & checklist completeness")
    @MainActor
    func fullSettingsBackupSingleInstanceIPCDMGAndDocsVerification() async throws {
        let tempRoot = try makeIsolatedTempDirectory(prefix: "t4sc10")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // 1. Populate preferences/settings across all 14 SettingsPanelID panels + Keychain API key "sk-secret-sc10".
        let sourceHarness = E2EM8AppHarness(
            prefix: "t4sc10-src",
            axGranted: true,
            screenRecordingGranted: true,
            automationStatus: .granted,
            launchAtLoginStatus: .notRegistered,
            onboardingCompleted: true
        )
        defer { sourceHarness.teardown() }

        await sourceHarness.start()

        let srcVM = sourceHarness.settingsViewModel
        let srcPrefs = sourceHarness.preferencesStore
        let primaryMonitor = try #require(sourceHarness.container.monitorManager.connectedMonitors().first)
        let primaryKey = primaryMonitor.stableKey

        // Panel 1 (.general)
        srcVM.setLanguageOverride(.simplifiedChinese)
        srcVM.setShowMenuBarIcon(false)
        srcVM.setLaunchAtLogin(true)
        srcPrefs.autoCheckUpdates = false
        srcPrefs.trackpadGesturesEnabled = false

        // Panel 2 (.stages)
        srcVM.setDefaultWindowMode(.bentoBox)
        let customBarConfig = StagesBarConfiguration(
            edge: .right,
            hotEdgeThickness: 8,
            autoShowDwellDuration: .milliseconds(240),
            autoHideDelay: .milliseconds(620),
            panelWidth: 260,
            panelHeightRatio: 0.84,
            margin: 16,
            isAutoHideEnabled: false
        )
        srcVM.updateStagesBarConfiguration(customBarConfig)

        // Panel 3 (.workspaces)
        srcPrefs.workspaceRestoreBrowserTabs = false
        srcPrefs.workspaceLaunchMissingApps = false
        srcPrefs.workspaceDefaultMissingDisplayPolicy = .skip
        let savedWorkspace = SavedSetupRecord(
            name: "SC10 Workspace",
            displayTopology: ContinuityTopologyResolver.makeTopologyRecords(
                from: sourceHarness.container.monitorManager.connectedMonitors()
            ),
            stages: [
                SavedSetupStageRecord(
                    name: "SC10 Stage",
                    mode: .bentoBox,
                    displayKey: primaryKey
                )
            ],
            missingDisplayPolicy: .skip
        )
        try sourceHarness.container.savedSetupLibrary.save(savedWorkspace)

        // Panel 4 (.snapWheel)
        srcVM.updateSnapWheelSettings(
            enableHaptics: false,
            innerRingRadius: 84,
            outerRingRadius: 184,
            antiMisfireDwellMs: 140
        )

        // Panel 5 (.switcher)
        srcVM.setSwitcherLayoutMode(.list)
        srcVM.setSwitcherGroupingMode(.ungrouped)
        srcVM.setSwitcherSortOrder(.appName)
        srcVM.setSwitcherGridColumns(5)
        srcVM.setSwitcherInterceptionEnabled(true)
        srcPrefs.switcherDefaultScope = .activeApp
        srcPrefs.switcherEnableLiveThumbnails = false

        // Panel 6 (.bentoBox)
        srcVM.createCustomBentoPreset(name: "SC10 Custom Bento")
        srcPrefs.bentoTabBarHeight = 28
        srcPrefs.bentoReserveTabBarSpace = false

        // Panel 7 (.tiling)
        srcPrefs.tilingResizeDelta = 0.08
        srcPrefs.tilingMinLeafSize = 180
        srcPrefs.tilingDividerThickness = 8
        srcPrefs.tilingAutoBSPEnabled = false
        srcPrefs.tilingPreferFocusedLeaf = false
        srcPrefs.dragToSnapEnabled = false
        srcPrefs.dragToTileEnabled = false
        srcPrefs.snapGap = 14
        srcPrefs.springAnimationEnabled = false
        srcPrefs.springStiffness = 320
        srcPrefs.springDampingRatio = 0.85
        srcPrefs.springConvergenceThreshold = 1.5
        srcVM.notifyTilingSettingsChanged()

        // Panel 8 (.aiStaging) + Keychain API key "sk-secret-sc10" via byoAITransport
        srcVM.selectAIProvider(.anthropic)
        srcVM.aiEndpointURLInput = "https://anthropic.example.test/v1/messages"
        srcVM.aiModelInput = "claude-3-7-sonnet-latest"
        srcVM.saveAIProviderConfig()
        srcPrefs.aiPrivacyOptions = AIStagingPrivacyOptions(
            redactWindowTitles: true,
            maxWindows: 42,
            maxTitleLength: 64,
            includeMinimizedWindows: false
        )
        srcVM.syncAIPrivacyOptions()
        srcVM.upsertAIPrompt(
            AIPromptTemplateRecord(
                name: "SC10 Focus",
                systemPrompt: "Arrange focused dev workspace",
                userPrompt: "Group @Stage:Work cleanly"
            )
        )
        srcVM.saveAIAPIKey("sk-secret-sc10")
        #expect(sourceHarness.byoAITransport.hasAPIKey(for: .anthropic) == true)
        #expect(try sourceHarness.byoAITransport.loadAPIKey(for: .anthropic) == "sk-secret-sc10")

        // Panel 9 (.apps)
        srcVM.upsertUserAction(
            UserActionRecord(
                name: "SC10 Echo",
                kind: .command,
                target: "/bin/echo",
                arguments: ["sc10"]
            )
        )
        srcVM.setSharedBundleIDs(["com.apple.Notes"])
        srcVM.setFloatingBundleIDs(["com.apple.Calculator"])
        srcVM.setCenteredBundleIDs(["com.apple.TextEdit"])

        // Panel 10 (.excludeApps)
        try sourceHarness.container.popupApps.add(bundleIdentifier: "com.example.sc10popup")
        try sourceHarness.container.stageExcludedApps.add(bundleIdentifier: "com.example.sc10excluded")
        try sourceHarness.container.tileIgnoredApps.add(bundleIdentifier: "com.example.sc10tileignored")

        // Panel 11 (.appRouting)
        let routingRule = AppRoutingRule(
            bundleIdentifier: "com.apple.Terminal",
            titleRegex: ".*SC10.*",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            priority: 9,
            targetStageName: "Ops",
            preferredMode: .bentoBox,
            preferredDisplayKey: primaryKey
        )
        srcVM.upsertRoutingRule(routingRule)

        // Panel 12 (.monitors)
        srcVM.setMonitorNickname("Studio Primary SC10", forStableKey: primaryKey)
        srcVM.setDefaultDisplaySpacing(
            DisplaySpacingRule(
                outerInsets: DisplayEdgeInsets(top: 10, left: 12, bottom: 14, right: 16),
                innerGap: 14
            )
        )
        srcVM.setDisplaySpacingOverride(
            DisplaySpacingRule(outerInsets: .uniform(20), innerGap: 18),
            forStableKey: primaryKey
        )
        srcVM.setDisplayModeOverride(.tabbedLayout, forStableKey: primaryKey)

        // Panel 13 (.shortcuts)
        srcVM.applyBuiltInShortcutPreset(.rectangleCompatible)
        srcVM.updateSuperkeyConfig(
            ShortcutSuperkeyConfig(
                isEnabled: true,
                preset: .hyper,
                customModifiers: .hyper,
                tapFallbackAction: .toggleStagesBar
            )
        )
        let customNextStageCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_Y), modifiers: [.command, .option])
        srcVM.setShortcutBinding(customNextStageCombo, for: .nextStage)
        srcVM.setGestureBinding(gesture: .twoFingerSwipeLeft, action: .previousStage, isEnabled: true)

        // Panel 14 (.updateSupport)
        srcVM.refreshDiagnostics()
        #expect(srcVM.diagnosticsSnapshot.accessibilityStatus == TCCPermissionStatus.granted.rawValue)

        // 2. Export .openstagebackup and assert Keychain secret is completely absent.
        let backupURL = tempRoot.appendingPathComponent("sc10.openstagebackup", isDirectory: false)
        #expect(srcVM.exportBackup(to: backupURL) == true)
        #expect(FileManager.default.fileExists(atPath: backupURL.path))

        let exportedRaw = try String(contentsOf: backupURL, encoding: .utf8)
        #expect(!exportedRaw.contains("sk-secret-sc10"))
        let exportedData = Data(exportedRaw.utf8)
        let exportedJSON = try JSONSerialization.jsonObject(with: exportedData)
        assertJSONTreeContainsNoSecretKeys(exportedJSON)

        // 3. Tamper backup JSON in multiple modes and verify SettingsBackupError rejects without mutating existing stores.
        let baselineLang = srcPrefs.languageOverride
        let baselineSnapGap = srcPrefs.snapGap
        let baselineNicknames = sourceHarness.container.monitorNicknameStore.allNicknames()
        let baselineRules = sourceHarness.container.appRoutingRuleStore.allRules()
        let baselineActions = sourceHarness.container.userActionLibrary.allActions()

        // 3a. Corrupt JSON syntax -> .corruptBackup
        let corruptURL = tempRoot.appendingPathComponent("corrupt.openstagebackup", isDirectory: false)
        try Data("{corrupt-sc10".utf8).write(to: corruptURL)
        do {
            _ = try sourceHarness.backupCoordinator.importBackup(from: corruptURL)
            Issue.record("Expected SettingsBackupError.corruptBackup")
        } catch let error as SettingsBackupError {
            guard case .corruptBackup = error else {
                Issue.record("Expected .corruptBackup, got \(error)")
                return
            }
        }

        // 3b. Secret leakage injection -> .secretLeakageDetected
        var leakedDict = try #require(try JSONSerialization.jsonObject(with: exportedData) as? [String: Any])
        leakedDict["apiKey"] = "sk-secret-tampered-1234567890"
        let leakedData = try JSONSerialization.data(withJSONObject: leakedDict, options: [.prettyPrinted])
        let secretTamperURL = tempRoot.appendingPathComponent("secret-tamper.openstagebackup", isDirectory: false)
        try leakedData.write(to: secretTamperURL)
        do {
            _ = try sourceHarness.backupCoordinator.importBackup(from: secretTamperURL)
            Issue.record("Expected SettingsBackupError.secretLeakageDetected")
        } catch let error as SettingsBackupError {
            guard case .secretLeakageDetected = error else {
                Issue.record("Expected .secretLeakageDetected, got \(error)")
                return
            }
        }

        // 3c. Unsupported future schemaVersion -> .unsupportedSchemaVersion
        var futureDict = try #require(try JSONSerialization.jsonObject(with: exportedData) as? [String: Any])
        futureDict["schemaVersion"] = 999
        if var genPrefs = futureDict["generalPreferences"] as? [String: Any],
           var tiling = genPrefs["tilingConfig"] as? [String: Any] {
            tiling["snapGap"] = 999
            genPrefs["tilingConfig"] = tiling
            futureDict["generalPreferences"] = genPrefs
        }
        let futureData = try JSONSerialization.data(withJSONObject: futureDict, options: [.prettyPrinted])
        let futureURL = tempRoot.appendingPathComponent("future-schema.openstagebackup", isDirectory: false)
        try futureData.write(to: futureURL)
        do {
            _ = try sourceHarness.backupCoordinator.importBackup(from: futureURL)
            Issue.record("Expected SettingsBackupError.unsupportedSchemaVersion")
        } catch let error as SettingsBackupError {
            #expect(
                error == .unsupportedSchemaVersion(
                    found: 999,
                    maxSupported: SettingsBackupDocument.currentSchemaVersion
                )
            )
        }

        // Verify zero mutation of source stores after all rejected tamper imports.
        #expect(srcPrefs.languageOverride == baselineLang)
        #expect(srcPrefs.snapGap == baselineSnapGap)
        #expect(sourceHarness.container.monitorNicknameStore.allNicknames() == baselineNicknames)
        #expect(sourceHarness.container.appRoutingRuleStore.allRules() == baselineRules)
        #expect(sourceHarness.container.userActionLibrary.allActions() == baselineActions)
        #expect(try sourceHarness.byoAITransport.loadAPIKey(for: .anthropic) == "sk-secret-sc10")

        // 4. Import valid backup into a clean second E2EM8AppHarness and verify full round-trip equality.
        let targetHarness = E2EM8AppHarness(
            prefix: "t4sc10-dst",
            axGranted: true,
            screenRecordingGranted: true,
            automationStatus: .granted,
            launchAtLoginStatus: .notRegistered,
            onboardingCompleted: true
        )
        defer { targetHarness.teardown() }

        await targetHarness.start()

        #expect(targetHarness.preferencesStore.defaultWindowMode == .native)
        #expect(targetHarness.byoAITransport.hasAPIKey(for: .anthropic) == false)

        #expect(targetHarness.settingsViewModel.importBackup(from: backupURL) == true)

        let dstPrefs = targetHarness.preferencesStore
        let dstContainer = targetHarness.container

        // Assert round-trip fidelity across all 14 panels & stores.
        #expect(dstPrefs.languageOverride == .simplifiedChinese)
        #expect(dstPrefs.showMenuBarIcon == false)
        #expect(targetHarness.launchAtLoginService.status == .enabled)
        #expect(dstPrefs.autoCheckUpdates == false)
        #expect(dstPrefs.trackpadGesturesEnabled == false)

        #expect(dstPrefs.defaultWindowMode == .bentoBox)
        #expect(dstPrefs.stagesBarConfiguration.edge == .right)
        #expect(dstPrefs.stagesBarConfiguration.hotEdgeThickness == 8)
        #expect(dstPrefs.stagesBarConfiguration.panelWidth == 260)
        #expect(dstPrefs.stagesBarConfiguration.isAutoHideEnabled == false)

        #expect(dstPrefs.workspaceRestoreBrowserTabs == false)
        #expect(dstPrefs.workspaceLaunchMissingApps == false)
        #expect(dstPrefs.workspaceDefaultMissingDisplayPolicy == .skip)
        #expect(dstContainer.savedSetupLibrary.setup(id: savedWorkspace.id)?.name == "SC10 Workspace")

        #expect(dstContainer.snapWheelConfigStore.configuration.enableHaptics == false)
        #expect(dstContainer.snapWheelConfigStore.configuration.innerRingRadius == 84)
        #expect(dstContainer.snapWheelConfigStore.configuration.outerRingRadius == 184)
        #expect(dstContainer.snapWheelConfigStore.configuration.antiMisfireDwellMilliseconds == 140)

        #expect(dstPrefs.switcherLayoutMode == .list)
        #expect(dstPrefs.switcherGroupingMode == .ungrouped)
        #expect(dstPrefs.switcherSortOrder == .appName)
        #expect(dstPrefs.switcherGridColumns == 5)
        #expect(dstPrefs.switcherInterceptionEnabled == true)
        #expect(dstPrefs.switcherDefaultScope == .activeApp)
        #expect(dstPrefs.switcherEnableLiveThumbnails == false)
        #expect(dstContainer.switcherController.layoutMode == .list)
        #expect(dstContainer.switcherController.groupingMode == .ungrouped)
        #expect(dstContainer.switcherController.sortOrder == .appName)
        #expect(dstContainer.hotkeyRouter.isSwitcherInterceptionEnabled == true)

        #expect(dstContainer.tabbedPresetStore.allPresets().contains(where: { $0.name == "SC10 Custom Bento" }))
        #expect(dstPrefs.bentoTabBarHeight == 28)
        #expect(dstPrefs.bentoReserveTabBarSpace == false)

        #expect(dstPrefs.tilingResizeDelta == 0.08)
        #expect(dstPrefs.tilingMinLeafSize == 180)
        #expect(dstPrefs.tilingDividerThickness == 8)
        #expect(dstPrefs.tilingAutoBSPEnabled == false)
        #expect(dstPrefs.tilingPreferFocusedLeaf == false)
        #expect(dstPrefs.dragToSnapEnabled == false)
        #expect(dstPrefs.dragToTileEnabled == false)
        #expect(dstPrefs.snapGap == 14)
        #expect(dstPrefs.springAnimationEnabled == false)
        #expect(dstPrefs.springStiffness == 320)
        #expect(dstPrefs.springDampingRatio == 0.85)
        #expect(dstPrefs.springConvergenceThreshold == 1.5)

        let dstAIProvider = dstContainer.aiPromptLibrary.providerSettings()
        #expect(dstAIProvider.provider == .anthropic)
        #expect(dstAIProvider.endpointURLString == "https://anthropic.example.test/v1/messages")
        #expect(dstAIProvider.modelIdentifier == "claude-3-7-sonnet-latest")
        #expect(dstPrefs.aiPrivacyOptions.redactWindowTitles == true)
        #expect(dstPrefs.aiPrivacyOptions.maxWindows == 42)
        #expect(dstPrefs.aiPrivacyOptions.maxTitleLength == 64)
        #expect(dstPrefs.aiPrivacyOptions.includeMinimizedWindows == false)
        #expect(dstContainer.aiPromptLibrary.allPrompts().contains(where: { $0.name == "SC10 Focus" }))
        // Keychain API key must never be carried inside backup.
        #expect(targetHarness.byoAITransport.hasAPIKey(for: .anthropic) == false)

        let restoredAction = dstContainer.userActionLibrary.action(named: "SC10 Echo")
        #expect(restoredAction?.kind == .command)
        #expect(restoredAction?.target == "/bin/echo")
        #expect(restoredAction?.arguments == ["sc10"])
        #expect(dstPrefs.sharedStageBundleIDs == ["com.apple.notes"])
        #expect(dstContainer.appRoutingRuleStore.floatingBundleIDs().contains("com.apple.calculator"))
        #expect(dstContainer.appRoutingRuleStore.centeredBundleIDs().contains("com.apple.textedit"))

        #expect(dstContainer.popupApps.contains(bundleIdentifier: "com.example.sc10popup"))
        #expect(dstContainer.stageExcludedApps.contains(bundleIdentifier: "com.example.sc10excluded"))
        #expect(dstContainer.tileIgnoredApps.contains(bundleIdentifier: "com.example.sc10tileignored"))

        let restoredRule = try #require(dstContainer.appRoutingRuleStore.rule(id: routingRule.id))
        #expect(restoredRule.bundleIdentifier == "com.apple.terminal")
        #expect(restoredRule.titleRegex == ".*SC10.*")
        #expect(restoredRule.role == "AXWindow")
        #expect(restoredRule.subrole == "AXStandardWindow")
        #expect(restoredRule.priority == 9)
        #expect(restoredRule.targetStageName == "Ops")
        #expect(restoredRule.preferredMode == .bentoBox)
        #expect(restoredRule.preferredDisplayKey == primaryKey)

        #expect(dstContainer.monitorNicknameStore.nickname(forStableKey: primaryKey) == "Studio Primary SC10")
        #expect(dstContainer.displaySpacingConfig.defaultRule().innerGap == 14)
        #expect(dstContainer.displaySpacingConfig.defaultRule().outerInsets.top == 10)
        #expect(dstContainer.displaySpacingConfig.ruleOverride(forStableKey: primaryKey)?.innerGap == 18)
        #expect(dstPrefs.displayModeOverrides[primaryKey] == .tabbedLayout)

        #expect(dstContainer.hotkeyRouter.currentPreset.id == BuiltInShortcutPresetKind.rectangleCompatible.rawValue)
        #expect(dstContainer.hotkeyRouter.currentPreset.superkey.preset == .hyper)
        #expect(dstContainer.hotkeyRouter.currentPreset.superkey.tapFallbackAction == .toggleStagesBar)
        #expect(dstContainer.hotkeyRouter.currentPreset.binding(for: .nextStage)?.combo == customNextStageCombo)
        let hasRestoredSwipeLeftGesture = dstContainer.hotkeyRouter.currentPreset.gestureBindings.contains {
            $0.gesture == .twoFingerSwipeLeft && $0.action == .previousStage && $0.isEnabled
        }
        #expect(hasRestoredSwipeLeftGesture == true)

        // 5. Exercise SingleInstanceCoordinator secondary-to-primary IPC handoff ("openstage://settings/shortcuts")
        //    routing to primary .shortcuts panel.
        let lockURL = targetHarness.workspace.paths.singleInstanceLockURL
        let socketURL = targetHarness.workspace.resolvedSingleInstanceSocketURL()

        let primaryLock = DistributedSingleInstanceLock(lockURL: lockURL)
        let primaryTransport = E2ESandboxAwareSingleInstanceTransport(socketURL: socketURL)
        let primaryCoordinator = SingleInstanceCoordinator(lock: primaryLock, transport: primaryTransport)
        defer { primaryCoordinator.release() }

        let receivedMessages = OSAllocatedUnfairLock<[SingleInstanceMessage]>(initialState: [])
        let primaryAcquire = try primaryCoordinator.acquireOrForward(launchURLs: []) { message in
            receivedMessages.withLock { $0.append(message) }
            if case let .openURL(url) = message {
                Task { @MainActor [dstContainer] in
                    _ = dstContainer.handleIncomingURL(url)
                }
            }
        }
        #expect(primaryAcquire == .primary)
        #expect(FileManager.default.fileExists(atPath: socketURL.path))

        let probeSecondaryLock = DistributedSingleInstanceLock(lockURL: lockURL)
        #expect(probeSecondaryLock.tryAcquire() == false)

        let secondaryLock = DistributedSingleInstanceLock(lockURL: lockURL)
        let secondaryTransport = E2ESandboxAwareSingleInstanceTransport(
            socketURL: socketURL,
            fallbackTarget: primaryTransport
        )
        let secondaryCoordinator = SingleInstanceCoordinator(lock: secondaryLock, transport: secondaryTransport)
        let deepLink = try #require(URL(string: "openstage://settings/shortcuts"))

        let secondaryResult = try secondaryCoordinator.acquireOrForward(launchURL: deepLink)
        #expect(secondaryResult == .secondaryHandledByExistingInstance)

        let routedToPrimary = try await waitUntil(timeoutSeconds: 2.0) {
            dstContainer.lastHandledRoute == .openSettings(panel: .shortcuts)
        }
        #expect(routedToPrimary == true)
        #expect(targetHarness.settingsViewModel.selectedPanel == .shortcuts)
        #expect(targetHarness.settingsWindowController.isPresented == true)

        let ipcLog = receivedMessages.withLock { $0 }
        #expect(ipcLog.contains(.activate))
        #expect(ipcLog.contains(.openURL(deepLink)))

        // 6. Verify .dmg packaging, hdiutil attach (with defer detach), codesign on mounted .app, and docs completeness.
        let repoRoot = E2EM8AppHarness.repositoryRootURL()
        try await E2EBundleArtifactLock.withExclusiveAccess {
        let builtAppURL = E2EM8AppHarness.builtAppBundleURL()
        let packageDMGScript = repoRoot.appendingPathComponent("scripts/package_dmg.sh", isDirectory: false)
        guard FileManager.default.isExecutableFile(atPath: builtAppURL.appendingPathComponent("Contents/MacOS/OpenStage").path) else {
            throw Tier4M8ScenarioError.appBundleMissing(builtAppURL.path)
        }
        guard FileManager.default.isExecutableFile(atPath: packageDMGScript.path) else {
            throw Tier4M8ScenarioError.scriptMissing(packageDMGScript.path)
        }

        let dmgTMP = tempRoot.appendingPathComponent("dmg-tmp", isDirectory: true)
        let mountPoint = tempRoot.appendingPathComponent("mnt", isDirectory: true)
        try FileManager.default.createDirectory(at: dmgTMP, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)

        let sc10DMGURL = tempRoot.appendingPathComponent("SC10.dmg", isDirectory: false)
        let pkgResult = try runProcess(
            executable: "/bin/bash",
            arguments: [
                packageDMGScript.path,
                "--app-path", builtAppURL.path,
                "--output", sc10DMGURL.path,
                "--volname", "OpenStageSC10"
            ],
            environment: ["TMPDIR": dmgTMP.path],
            currentDirectory: repoRoot,
            timeoutSeconds: 90.0
        )
        #expect(pkgResult.terminationStatus == 0, "package_dmg.sh failed: \(pkgResult.stderr)")

        let attachResult = try runProcess(
            executable: "/usr/bin/hdiutil",
            arguments: [
                "attach",
                sc10DMGURL.path,
                "-readonly",
                "-nobrowse",
                "-mountpoint", mountPoint.path
            ],
            timeoutSeconds: 45.0
        )
        var attachedDMG = false
        defer {
            if attachedDMG {
                _ = try? runProcess(
                    executable: "/usr/bin/hdiutil",
                    arguments: ["detach", mountPoint.path, "-force"],
                    timeoutSeconds: 20.0
                )
            }
        }

        if attachResult.terminationStatus == 0 {
            attachedDMG = true
            let mountedApp = mountPoint.appendingPathComponent("OpenStage.app", isDirectory: true)
            let mountedApplicationsLink = mountPoint.appendingPathComponent("Applications", isDirectory: false)
            #expect(FileManager.default.fileExists(atPath: mountedApp.path))
            let appsDestination = try FileManager.default.destinationOfSymbolicLink(atPath: mountedApplicationsLink.path)
            #expect(appsDestination == "/Applications")

            let mountedCodesign = try runProcess(
                executable: "/usr/bin/codesign",
                arguments: ["--verify", "--deep", "--strict", mountedApp.path]
            )
            #expect(mountedCodesign.terminationStatus == 0, "Mounted .app codesign verify failed: \(mountedCodesign.stderr)")
        } else if E2EDMGVerificationHelper.isSandboxDiskArbitrationDenied(attachResult.stderr) {
            let cdrData = try E2EDMGVerificationHelper.verifyDMGPayloadWithoutMount(
                dmgURL: sc10DMGURL,
                scratchDir: tempRoot
            )
            #expect(!cdrData.isEmpty)
            #expect(E2EDMGVerificationHelper.dataContainsUTF16BE(cdrData, string: "OpenStage.app"))
            #expect(E2EDMGVerificationHelper.dataContainsUTF16BE(cdrData, string: "Applications"))
            #expect(E2EDMGVerificationHelper.dataContainsUTF8(cdrData, string: "/Applications"))
            #expect(E2EDMGVerificationHelper.dataContainsUTF8(cdrData, string: "com.openstage.macos"))

            let builtCodesign = try runProcess(
                executable: "/usr/bin/codesign",
                arguments: ["--verify", "--deep", "--strict", builtAppURL.path]
            )
            #expect(builtCodesign.terminationStatus == 0, "Built .app codesign verify failed: \(builtCodesign.stderr)")
        } else {
            Issue.record("hdiutil attach failed unexpectedly: \(attachResult.stderr)")
        }
        }

        // Verify docs/DEVELOPMENT_CHECKLIST.md & docs/HARDWARE_TCC_ACCEPTANCE.md completeness.
        let devChecklistURL = repoRoot.appendingPathComponent("docs/DEVELOPMENT_CHECKLIST.md", isDirectory: false)
        let hardwareTCCURL = repoRoot.appendingPathComponent("docs/HARDWARE_TCC_ACCEPTANCE.md", isDirectory: false)
        let devChecklist = try String(contentsOf: devChecklistURL, encoding: .utf8)
        let hardwareTCC = try String(contentsOf: hardwareTCCURL, encoding: .utf8)

        for milestoneHeading in ["### M0:", "### M1:", "### M2-Base:", "### M2-Core:", "### M3:", "### M4-Input:", "### M5:", "### M6:", "### M7:", "### M8:"] {
            #expect(devChecklist.contains(milestoneHeading), "DEVELOPMENT_CHECKLIST.md missing \(milestoneHeading)")
        }
        for redLine in ["R5.1", "R5.2", "R5.3", "R5.4", "R5.5"] {
            #expect(devChecklist.contains(redLine), "DEVELOPMENT_CHECKLIST.md missing \(redLine)")
        }
        for panel in SettingsPanelID.allCases {
            #expect(devChecklist.contains(panel.rawValue), "DEVELOPMENT_CHECKLIST.md missing panel \(panel.rawValue)")
        }
        for browser in ["Safari", "Google Chrome", "Arc", "Brave", "Microsoft Edge", "Vivaldi", "Zen"] {
            #expect(devChecklist.contains(browser), "DEVELOPMENT_CHECKLIST.md missing browser \(browser)")
        }

        let expectedHardwareChecks = [
            "TCC-01", "TCC-02", "TCC-03", "TCC-04", "TCC-05",
            "DSP-01", "DSP-02", "DSP-03", "DSP-04", "DSP-05",
            "TRK-01", "TRK-02", "TRK-03", "TRK-04",
            "SWT-01", "SWT-02", "SWT-03", "SWT-04",
            "WHL-01",
            "BRW-01", "BRW-02", "BRW-03", "BRW-04", "BRW-05", "BRW-06", "BRW-07"
        ]
        for checkID in expectedHardwareChecks {
            #expect(hardwareTCC.contains(checkID), "HARDWARE_TCC_ACCEPTANCE.md missing \(checkID)")
        }
    }
}
