@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Darwin
import Foundation
import os
import Testing

@Suite("Phase 1 Rename Isolation & Coexistence E2E Tests (Features #1, #2, #16, #18)", .serialized)
@MainActor
struct Phase1RenameAndCoexistenceE2ETests {

    private var repoRootURL: URL {
        E2EM8AppHarness.repositoryRootURL()
    }

    private var appBundleURL: URL {
        E2EM8AppHarness.builtAppBundleURL()
    }

    private var appBinaryURL: URL {
        appBundleURL.appendingPathComponent("Contents/MacOS/OpenStage", isDirectory: false)
    }

    private var builtDMGURL: URL {
        repoRootURL.appendingPathComponent("build/OpenStage.dmg", isDirectory: false)
    }

    private static func waitUntil(
        timeout: Duration = .seconds(5),
        interval: Duration = .milliseconds(15),
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: interval)
        }
        return condition()
    }

    private func makeShortIsolatedDir(prefix: String) throws -> (root: URL, home: URL, tmp: URL) {
        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(shortID)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let appSupport = home.appendingPathComponent("Library/Application Support/OpenStage", isDirectory: true)
        let tmp = root.appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return (root, home, tmp)
    }

    // MARK: - Tier 1: Functional Rename & Isolation (T1-RENAME-01..05)

    @Test("T1-RENAME-01: Brand, runtime identifiers, Keychain service, FourCC 'OSTG', and paths match OpenStage contract")
    func brandAndSymbolConstants() {
        #expect(KeychainSecretStore().service == "com.openstage.secrets")
        #expect(OpenStageLog.subsystem == "com.openstage.macos")
        #expect(CarbonHotKeyManager.signature == 0x4F53_5447) // 'OSTG'
        #expect(URLSchemeRouter.supportedScheme == "openstage")

        let livePaths = AppSupportPaths.live()
        #expect(livePaths.rootURL.path.hasSuffix("/Library/Application Support/OpenStage"))
        #expect(livePaths.singleInstanceLockURL.lastPathComponent == "openstage.lock")
        #expect(livePaths.singleInstanceSocketURL.lastPathComponent == "ipc.sock")

        let dragPayload = StagesBarDragPayload(windowID: WindowID(42), sourceStageID: nil)
        #expect(dragPayload.wireString.hasPrefix("openstage.window:"))
        #expect(SettingsPreferencesStore.Keys.onboardingCompleted == "com.openstage.onboarding.completed.v1")
        #expect(SettingsPreferencesStore.Keys.generalPreferencesData == "com.openstage.preferences.general.v1")
        #expect(StagesBarPreviewStyle.userDefaultsKey == "com.openstage.stagesBar.previewStyle.v1")

        let missingResult = L10n.string("nonexistent.rename.sentinel.key", language: .english)
        #expect(!missingResult.localizedCaseInsensitiveContains("paddle.com"))
        #expect(!missingResult.localizedCaseInsensitiveContains("license key"))
    }

    @Test("T1-RENAME-02: All 6 CustomSymbols SVGs including center_two_thirds.svg load across Resources/ and OpenStage.app")
    func allSixCustomSymbolSVGsLoadInRepoAndBundle() async throws {
        let allSixSymbols = [
            "third_left",
            "third_center",
            "third_right",
            "two_thirds_left",
            "two_thirds_right",
            "center_two_thirds"
        ]

        let repoSymbolsDir = E2EM8AppHarness.repositoryCustomSymbolsURL()
        let repoLoader = CustomSymbolLoader(searchDirectories: [repoSymbolsDir])

        for symbol in allSixSymbols {
            let repoURL = try #require(repoLoader.resolveSVGURL(named: symbol), "Missing repo SVG \(symbol).svg")
            #expect(FileManager.default.fileExists(atPath: repoURL.path))
            let image = try #require(repoLoader.loadSymbol(named: symbol, pointSize: 16))
            #expect(image.isTemplate == true)
            #expect(image.size == NSSize(width: 16, height: 16))
        }

        try await E2EBundleArtifactLock.withExclusiveAccess {
            #expect(FileManager.default.isExecutableFile(atPath: appBinaryURL.path))
            let builtSymbolsDir = E2EM8AppHarness.builtAppResourcesURL()
                .appendingPathComponent("CustomSymbols", isDirectory: true)
            let builtLoader = CustomSymbolLoader(searchDirectories: [builtSymbolsDir])

            for symbol in allSixSymbols {
                let repoSVG = repoSymbolsDir.appendingPathComponent("\(symbol).svg", isDirectory: false)
                let builtSVG = try #require(builtLoader.resolveSVGURL(named: symbol), "Missing built SVG \(symbol).svg")
                #expect(try Data(contentsOf: repoSVG) == Data(contentsOf: builtSVG))

                let builtImage = try #require(builtLoader.loadSymbol(named: symbol, pointSize: 18))
                #expect(builtImage.isTemplate == true)
                #expect(builtImage.size.width > 0 && builtImage.size.height > 0)
            }
        }
    }

    @Test("T1-RENAME-03: Bilingual Localizable.strings maintain 100% parity and all 14+ brand/URL keys use OpenStage")
    func localizationBrandKeysAndParity() throws {
        let localizationsDir = E2EM8AppHarness.repositoryLocalizationsURL()
        let enTable = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [localizationsDir]))
        let zhTable = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [localizationsDir]))

        #expect(enTable.count >= 245)
        #expect(Set(enTable.keys) == Set(zhTable.keys))

        let brandKeys: [(key: String, expectedToken: String)] = [
            ("app.name", "OpenStage"),
            ("menubar.quit", "OpenStage"),
            ("tcc.recovery.awaiting", "OpenStage"),
            ("onboarding.title", "OpenStage"),
            ("onboarding.step.accessibility.subtitle", "OpenStage"),
            ("onboarding.launch_at_login", "OpenStage"),
            ("settings.title", "OpenStage"),
            ("error.invalid_url", "openstage://"),
            ("onboarding.automation.feedback_denied", "OpenStage"),
            ("onboarding.automation.feedback_not_determined", "OpenStage"),
            ("onboarding.automation.feedback_not_running", "OpenStage"),
            ("tcc.reset.feedback", "OpenStage"),
            ("settings.permissions.screen_recording_manual_hint", "OpenStage"),
            ("settings.permissions.reveal_in_finder", "OpenStage"),
            ("settings.permissions.install_applications_not_bundle", "OpenStage")
        ]

        for entry in brandKeys {
            let enVal = try #require(enTable[entry.key], "Missing en key \(entry.key)")
            let zhVal = try #require(zhTable[entry.key], "Missing zh-Hans key \(entry.key)")
            #expect(enVal.contains(entry.expectedToken), "en[\(entry.key)] missing \(entry.expectedToken): \(enVal)")
            #expect(zhVal.contains(entry.expectedToken), "zh[\(entry.key)] missing \(entry.expectedToken): \(zhVal)")
            #expect(!enVal.localizedCaseInsensitiveContains("paddle.com"))
            #expect(!zhVal.localizedCaseInsensitiveContains("paddle.com"))
            #expect(!enVal.localizedCaseInsensitiveContains("license key"))
            #expect(!zhVal.localizedCaseInsensitiveContains("license key"))
        }
    }

    @Test("T1-RENAME-04: Long-path AF_UNIX socket resolves to os-<hash>.sock and completes SingleInstanceCoordinator IPC")
    func longPathSocketResolutionAndLiveIPCHandshake() throws {
        let workspace = E2ETempWorkspace(prefix: "t1r04")
        defer { workspace.cleanup() }

        let deepDir = workspace.rootURL
            .appendingPathComponent(String(repeating: "nested-stage-segment-", count: 6), isDirectory: true)
        try FileManager.default.createDirectory(at: deepDir, withIntermediateDirectories: true)
        let preferredLongSocket = deepDir.appendingPathComponent("openstage.sock", isDirectory: false)
        #expect(preferredLongSocket.path.utf8.count > UnixSocketSingleInstanceTransport.maxSunPathBytes)

        let resolved = workspace.resolvedSingleInstanceSocketURL(preferred: preferredLongSocket)
        #expect(resolved.path.utf8.count <= UnixSocketSingleInstanceTransport.maxSunPathBytes)
        let filename = resolved.lastPathComponent
        let regex = try NSRegularExpression(pattern: #"^os-[0-9a-f]{16}\.sock$"#)
        let range = NSRange(filename.startIndex..<filename.endIndex, in: filename)
        #expect(regex.firstMatch(in: filename, range: range) != nil, "Unexpected shortened socket name: \(filename)")

        let lockA = DistributedSingleInstanceLock(lockURL: workspace.paths.singleInstanceLockURL)
        let lockB = DistributedSingleInstanceLock(lockURL: workspace.paths.singleInstanceLockURL)
        let transportA = E2ESandboxAwareSingleInstanceTransport(socketURL: resolved)
        let transportB = E2ESandboxAwareSingleInstanceTransport(socketURL: resolved, fallbackTarget: transportA)

        let coordinatorA = SingleInstanceCoordinator(lock: lockA, transport: transportA, currentPID: { 5101 })
        let coordinatorB = SingleInstanceCoordinator(lock: lockB, transport: transportB, currentPID: { 5102 })
        defer {
            coordinatorB.release()
            coordinatorA.release()
        }

        let received = OSAllocatedUnfairLock<[SingleInstanceMessage]>(initialState: [])
        let primaryOutcome = try coordinatorA.acquireOrForward { message in
            received.withLock { $0.append(message) }
        }
        #expect(primaryOutcome == .primary)

        let url = try #require(URL(string: "openstage://settings/general"))
        let secondaryOutcome = try coordinatorB.acquireOrForward(launchURL: url)
        #expect(secondaryOutcome == .secondaryHandledByExistingInstance)

        let captured = received.withLock { $0 }
        #expect(captured == [.ping, .activate, .openURL(url)])
    }

    @Test("T1-RENAME-05: URLSchemeRouter accepts all 20 OpenStageRoute cases and Info.plist exclusively declares openstage://")
    func allTwentyRoutesAndInfoPlistExclusivity() async throws {
        let router = URLSchemeRouter()
        let sampleID = UUID()
        let routes: [(String, OpenStageRoute)] = [
            ("openstage://settings/general", .openSettings(panel: .general)),
            ("openstage://stage/switch?name=Main", .switchStage(.name("Main"))),
            ("openstage://stage/create?name=Coding&mode=bentoBox", .createStage(name: "Coding", mode: .bentoBox)),
            ("openstage://stage/rename?id=\(sampleID.uuidString)&name=Focus", .renameStage(id: sampleID, name: "Focus")),
            ("openstage://stage/close?id=\(sampleID.uuidString)", .closeStage(id: sampleID)),
            ("openstage://stages-bar/toggle", .toggleStagesBar),
            ("openstage://workspace/restore?name=Desk", .restoreWorkspace(id: nil, name: "Desk")),
            ("openstage://workspace/save?name=Desk", .saveWorkspace(name: "Desk")),
            ("openstage://snap/leftHalf", .snapWindow(zone: .leftHalf)),
            ("openstage://tile/retile", .tileAction(.retile)),
            ("openstage://layout/mode?mode=tabbedLayout", .setLayoutMode(.tabbedLayout)),
            ("openstage://layout/undo", .undoLayout),
            ("openstage://switcher/show?scope=app", .showSwitcher(appOnly: true)),
            ("openstage://snap-wheel/show", .showSnapWheel),
            ("openstage://ai-staging/open?prompt=Organize", .openAIStaging(prompt: "Organize")),
            ("openstage://action/run?name=Build", .runUserAction(id: nil, name: "Build")),
            ("openstage://onboarding", .openOnboarding),
            ("openstage://permissions/automation", .openPermissions(kind: .automation)),
            ("openstage://backup/export", .exportBackup),
            ("openstage://backup/import?path=/tmp/demo.openstagebackup", .importBackup(path: "/tmp/demo.openstagebackup"))
        ]
        #expect(routes.count == 20)

        for (raw, expected) in routes {
            let parsed = try router.parse(try #require(URL(string: raw)))
            #expect(parsed == expected)
        }

        try await E2EBundleArtifactLock.withExclusiveAccess {
            let infoPlistURL = appBundleURL.appendingPathComponent("Contents/Info.plist", isDirectory: false)
            let plistData = try Data(contentsOf: infoPlistURL)
            let plist = try #require(
                try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
            )
            #expect(plist["CFBundleIdentifier"] as? String == "com.openstage.macos")
            #expect(plist["CFBundleDisplayName"] as? String == "OpenStage")
            #expect(plist["CFBundleName"] as? String == "OpenStage")
            #expect(plist["CFBundleExecutable"] as? String == "OpenStage")

            let urlTypes = try #require(plist["CFBundleURLTypes"] as? [[String: Any]])
            #expect(urlTypes.count == 1)
            #expect(urlTypes[0]["CFBundleURLName"] as? String == "com.openstage.macos.url")
            #expect(urlTypes[0]["CFBundleURLSchemes"] as? [String] == ["openstage"])
        }
    }

    // MARK: - Tier 2: Negative & Boundary Rename Isolation (T2-RENAME-01..06)

    @Test("T2-RENAME-01: Package.swift, Resources/, and scripts/ contain zero legacy commercial or third-party residuals")
    func zeroLegacyBrandResidualsInRepoConfigResourcesAndScripts() throws {
        let legacyRegex = try NSRegularExpression(
            pattern: #"thirdpartywm|com\.example\.thirdparty|app\.thirdparty|thirdparty://|paddle\.com|gumroad|StoreKit|Paywall|LicenseKey|ReceiptValidation"#,
            options: [.caseInsensitive]
        )
        // `verify_e2e.sh` itself defines `CLEANROOM_PATTERN` containing StoreKit/Paywall/etc. to scan the binary,
        // so still enforce zero third-party/payment brand residuals on it without self-matching its audit regex.
        let verifierScriptBrandRegex = try NSRegularExpression(
            pattern: #"thirdpartywm|com\.example\.thirdparty|app\.thirdparty|thirdparty://|paddle\.com|gumroad"#,
            options: [.caseInsensitive]
        )

        let targets = [
            repoRootURL.appendingPathComponent("Package.swift", isDirectory: false),
            repoRootURL.appendingPathComponent("Resources", isDirectory: true),
            repoRootURL.appendingPathComponent("scripts", isDirectory: true)
        ]

        for target in targets {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir) else { continue }
            let files: [URL]
            if isDir.boolValue {
                let enumerator = FileManager.default.enumerator(at: target, includingPropertiesForKeys: [.isRegularFileKey])
                files = enumerator?.allObjects.compactMap { $0 as? URL }.filter {
                    (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                } ?? []
            } else {
                files = [target]
            }

            let knownBinaryAssetExtensions: Set<String> = ["icns", "pdf", "png", "jpg", "jpeg", "car"]
            for fileURL in files {
                if fileURL.lastPathComponent == ".DS_Store" { continue }
                let ext = fileURL.pathExtension.lowercased()
                if knownBinaryAssetExtensions.contains(ext) { continue }

                if ext == "strings" {
                    let jsonRes = try E2EProcessRunner.runSync(
                        executable: "/usr/bin/plutil",
                        arguments: ["-convert", "json", "-o", "-", fileURL.path]
                    )
                    #expect(jsonRes.terminationStatus == 0, "plutil failed on \(fileURL.path): \(jsonRes.stderr)")
                    let jsonRange = NSRange(jsonRes.stdout.startIndex..<jsonRes.stdout.endIndex, in: jsonRes.stdout)
                    #expect(legacyRegex.firstMatch(in: jsonRes.stdout, range: jsonRange) == nil, "Legacy brand residual found in \(fileURL.path) JSON")
                }

                let content: String
                if let utf8 = try? String(contentsOf: fileURL, encoding: .utf8) {
                    content = utf8
                } else if let utf16 = try? String(contentsOf: fileURL, encoding: .utf16) {
                    content = utf16
                } else {
                    Issue.record("Failed to decode expected text file as UTF-8 or UTF-16: \(fileURL.path)")
                    continue
                }
                let range = NSRange(content.startIndex..<content.endIndex, in: content)
                let activeRegex = fileURL.lastPathComponent == "verify_e2e.sh" ? verifierScriptBrandRegex : legacyRegex
                let match = activeRegex.firstMatch(in: content, range: range)
                #expect(match == nil, "Legacy brand residual found in \(fileURL.path)")
            }
        }
    }

    @Test("T2-RENAME-02: Built OpenStage.app Info.plist, PkgInfo, Localizable.strings, and binary strings have zero commercial or third-party residuals")
    func zeroLegacyBrandResidualsInBuiltAppBundle() async throws {
        let legacyRegex = try NSRegularExpression(
            pattern: #"thirdpartywm|com\.example\.thirdparty|app\.thirdparty|thirdparty://|paddle\.com|gumroad|StoreKit|Paywall|LicenseKey|ReceiptValidation"#,
            options: [.caseInsensitive]
        )

        try await E2EBundleArtifactLock.withExclusiveAccess {
            #expect(FileManager.default.isExecutableFile(atPath: appBinaryURL.path))

            let textFiles = [
                appBundleURL.appendingPathComponent("Contents/Info.plist", isDirectory: false),
                appBundleURL.appendingPathComponent("Contents/PkgInfo", isDirectory: false),
                appBundleURL.appendingPathComponent("Contents/Resources/en.lproj/Localizable.strings", isDirectory: false),
                appBundleURL.appendingPathComponent("Contents/Resources/zh-Hans.lproj/Localizable.strings", isDirectory: false)
            ]

            for url in textFiles {
                if url.pathExtension == "strings" {
                    let jsonRes = try E2EProcessRunner.runSync(
                        executable: "/usr/bin/plutil",
                        arguments: ["-convert", "json", "-o", "-", url.path]
                    )
                    #expect(jsonRes.terminationStatus == 0)
                    let range = NSRange(jsonRes.stdout.startIndex..<jsonRes.stdout.endIndex, in: jsonRes.stdout)
                    #expect(legacyRegex.firstMatch(in: jsonRes.stdout, range: range) == nil, "Legacy string in \(url.path)")
                } else {
                    let content = try String(contentsOf: url, encoding: .utf8)
                    let range = NSRange(content.startIndex..<content.endIndex, in: content)
                    #expect(legacyRegex.firstMatch(in: content, range: range) == nil, "Legacy string in \(url.path)")
                }
            }

            let stringsResult = try E2EProcessRunner.runSync(
                executable: "/usr/bin/strings",
                arguments: [appBinaryURL.path]
            )
            #expect(stringsResult.terminationStatus == 0)

            let repoCheckoutPath = repoRootURL.standardizedFileURL.path
            for rawLine in stringsResult.stdout.split(separator: "\n") {
                let line = String(rawLine)
                // Compiler-embedded #filePath literals contain the local checkout directory name; strip that prefix before scanning.
                let scrubbed = line.replacingOccurrences(of: repoCheckoutPath, with: "<REPO>")
                let range = NSRange(scrubbed.startIndex..<scrubbed.endIndex, in: scrubbed)
                let hit = legacyRegex.firstMatch(in: scrubbed, range: range)
                #expect(hit == nil, "Unexpected legacy brand string in OpenStage binary: \(line)")
            }
        }
    }

    @Test("T2-RENAME-03: Explicit thirdparty:// and app.thirdparty.macos:// URLs are rejected with zero state mutation")
    func legacyURLSchemesRejectedCleanly() async throws {
        let harness = E2EM8AppHarness(prefix: "t2r03")
        defer { harness.teardown() }
        await harness.start()

        #expect(harness.handleIncomingURL("openstage://settings/general") == true)
        let baselineRoute = harness.container.lastHandledRoute
        let baselinePanel = harness.settingsViewModel.selectedPanel
        let baselineStageCount = harness.container.stageManager.stages.count
        let baselineActiveStageID = harness.container.stageManager.activeStageID

        let router = URLSchemeRouter()
        let legacyInputs: [(String, String)] = [
            ("thirdparty://settings/general", "thirdparty"),
            ("thirdparty://stage/next", "thirdparty"),
            ("thirdparty://onboarding", "thirdparty"),
            ("app.thirdparty.macos://open", "app.thirdparty.macos")
        ]

        for (raw, expectedScheme) in legacyInputs {
            let url = try #require(URL(string: raw))
            #expect(throws: URLRouteError.unsupportedScheme(expectedScheme)) {
                _ = try router.parse(url)
            }
            #expect(harness.handleIncomingURL(url) == false)
        }

        #expect(harness.container.lastHandledRoute == baselineRoute)
        #expect(harness.settingsViewModel.selectedPanel == baselinePanel)
        #expect(harness.container.stageManager.stages.count == baselineStageCount)
        #expect(harness.container.stageManager.activeStageID == baselineActiveStageID)
    }

    @Test("T2-RENAME-04: openstage.lock isolates from sibling thirdparty.lock and recovers stale lock when ping fails")
    func singleInstanceLockIsolationAndStaleRecovery() throws {
        let workspace = E2ETempWorkspace(prefix: "t2r04")
        defer { workspace.cleanup() }

        let legacyLockURL = workspace.paths.rootURL.appendingPathComponent("thirdparty.lock", isDirectory: false)
        let legacyLock = DistributedSingleInstanceLock(lockURL: legacyLockURL)
        #expect(legacyLock.tryAcquire() == true)
        defer { legacyLock.release() }

        // Holding thirdparty.lock must NOT block openstage.lock acquisition.
        let openStageLock = DistributedSingleInstanceLock(lockURL: workspace.paths.singleInstanceLockURL)
        let transport = FakeSingleInstanceTransport(replyPID: 777)
        let coordinator = SingleInstanceCoordinator(
            lock: openStageLock,
            transport: transport,
            currentPID: { 778 }
        )
        defer { coordinator.release() }

        let received = OSAllocatedUnfairLock<[SingleInstanceMessage]>(initialState: [])
        let outcome = try coordinator.acquireOrForward { msg in
            received.withLock { $0.append(msg) }
        }
        #expect(outcome == .primary)

        // Now verify stale openstage.lock recovery when lock cannot be acquired and transport ping exhausts all retries.
        let staleLock = FakeSingleInstanceLock(canAcquire: false, acquireAfterBreak: true)
        let deadTransport = FakeSingleInstanceTransport(replyPID: 888, pingFailuresRemaining: 10)
        let staleCoordinator = SingleInstanceCoordinator(
            lock: staleLock,
            transport: deadTransport,
            currentPID: { 889 }
        )
        defer { staleCoordinator.release() }

        let staleOutcome = try staleCoordinator.acquireOrForward { _ in }
        #expect(staleOutcome == .primary)
        #expect(staleLock.state.breakCalls == 1)
        #expect(staleLock.state.isHeld == true)
    }

    @Test("T2-RENAME-05: Diagnostics report and OpenStage-Backup.json contain zero legacy brand terms or Keychain secrets")
    func diagnosticsAndBackupBrandIsolation() async throws {
        let harness = E2EM8AppHarness(prefix: "t2r05")
        defer { harness.teardown() }
        await harness.start()

        harness.settingsViewModel.selectAIProvider(.openAI)
        harness.settingsViewModel.saveAIAPIKey("sk-openstage-secret-999")
        harness.settingsViewModel.refreshDiagnostics()

        let diagURL = harness.workspace.rootURL.appendingPathComponent("OpenStage-Diagnostics.json")
        #expect(harness.settingsViewModel.exportDiagnosticsReport(to: diagURL) == true)
        let diagText = try String(contentsOf: diagURL, encoding: .utf8)
        #expect(!diagText.localizedCaseInsensitiveContains("paddle.com"))
        #expect(!diagText.contains("sk-openstage-secret-999"))

        #expect(harness.handleIncomingURL("openstage://backup/export") == true)
        let defaultBackupURL = harness.paths.rootURL.appendingPathComponent("OpenStage-Backup.json")
        #expect(FileManager.default.fileExists(atPath: defaultBackupURL.path))
        let backupText = try String(contentsOf: defaultBackupURL, encoding: .utf8)
        #expect(!backupText.localizedCaseInsensitiveContains("paddle.com"))
        #expect(!backupText.contains("sk-openstage-secret-999"))
        #expect(!backupText.contains("apiKey"))
    }

    @Test("T2-RENAME-06: AppBundleInstaller handles non-bundle test runner safely with OpenStage localization and zero /Applications mutation")
    func appBundleInstallerNonBundleSafety() async {
        // Test runner is xctest/swiftpm binary, not an .app bundle.
        #expect(AppBundleInstaller.isRunningOutsideApplications == false)
        let result = await AppBundleInstaller.installToApplicationsFolder(language: .english)
        #expect(result.success == false)
        #expect(result.message.contains("OpenStage.app"))
        #expect(!result.message.localizedCaseInsensitiveContains("paddle.com"))

        let zhResult = await AppBundleInstaller.installToApplicationsFolder(language: .simplifiedChinese)
        #expect(zhResult.success == false)
        #expect(zhResult.message.contains("OpenStage.app"))
    }

    // MARK: - Tier 3: Pairwise Rename & Coexistence (T3-RENAME-PW-01..02)

    @Test("T3-RENAME-PW-01: OpenStage.dmg payload isolation + openstage:// deep-link dispatch vs thirdparty:// rejection")
    func dmgPayloadIsolationAndDeepLinkDispatch() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
            #expect(FileManager.default.fileExists(atPath: builtDMGURL.path))
            let scratch = try makeShortIsolatedDir(prefix: "t3rpw01")
            defer { try? FileManager.default.removeItem(at: scratch.root) }

            let mountURL = scratch.root.appendingPathComponent("mnt", isDirectory: true)
            try FileManager.default.createDirectory(at: mountURL, withIntermediateDirectories: true)

            let attachRes = try E2EProcessRunner.runSync(
                executable: "/usr/bin/hdiutil",
                arguments: ["attach", "-readonly", "-nobrowse", "-mountpoint", mountURL.path, builtDMGURL.path],
                timeoutSeconds: 45.0
            )
            if attachRes.terminationStatus == 0 {
                defer {
                    _ = try? E2EProcessRunner.runSync(
                        executable: "/usr/bin/hdiutil",
                        arguments: ["detach", "-force", mountURL.path],
                        timeoutSeconds: 20.0
                    )
                }
                #expect(FileManager.default.fileExists(atPath: mountURL.appendingPathComponent("OpenStage.app").path))
                #expect(!FileManager.default.fileExists(atPath: mountURL.appendingPathComponent("ThirdPartyWM.app").path))
                let linkTarget = try FileManager.default.destinationOfSymbolicLink(
                    atPath: mountURL.appendingPathComponent("Applications").path
                )
                #expect(linkTarget == "/Applications")
            } else if E2EDMGVerificationHelper.isSandboxDiskArbitrationDenied(attachRes.stderr) {
                let cdrData = try E2EDMGVerificationHelper.verifyDMGPayloadWithoutMount(
                    dmgURL: builtDMGURL,
                    scratchDir: scratch.root
                )
                #expect(E2EDMGVerificationHelper.dataContainsUTF16BE(cdrData, string: "OpenStage.app"))
                #expect(!E2EDMGVerificationHelper.dataContainsUTF16BE(cdrData, string: "ThirdPartyWM.app"))
                #expect(E2EDMGVerificationHelper.dataContainsUTF8(cdrData, string: "com.openstage.macos"))
            } else {
                Issue.record("hdiutil attach failed unexpectedly: \(attachRes.stderr)")
            }
        }

        let harness = E2EM8AppHarness(prefix: "t3rpw01-app")
        defer { harness.teardown() }
        await harness.start()

        #expect(harness.handleIncomingURL("openstage://stage/create?name=E2E&mode=bentoBox") == true)
        let stageReady = await Self.waitUntil {
            harness.container.stageManager.stages.contains { $0.name == "E2E" && $0.mode == .bentoBox }
        }
        #expect(stageReady == true)

        #expect(harness.handleIncomingURL("openstage://settings/monitors") == true)
        #expect(harness.settingsViewModel.selectedPanel == .monitors)
        #expect(harness.handleIncomingURL("thirdparty://stage/create?name=Blocked") == false)
        #expect(!harness.container.stageManager.stages.contains { $0.name == "Blocked" })
    }

    @Test("T3-RENAME-PW-02: openstage://permissions/<kind> routing pairs cleanly with PermissionsManager resetAndRefreshPermission")
    func permissionsRoutingAndResetRefreshPair() async throws {
        let harness = E2EM8AppHarness(
            prefix: "t3rpw02",
            axGranted: false,
            screenRecordingGranted: false,
            automationStatus: .denied
        )
        defer { harness.teardown() }
        await harness.start()

        #expect(harness.handleIncomingURL("openstage://permissions/accessibility") == true)
        #expect(harness.handleIncomingURL("openstage://permissions/screen-recording") == true)
        #expect(harness.handleIncomingURL("openstage://permissions/automation") == true)
        #expect(harness.tccChecker.state.openSettingsKinds == [.accessibility, .screenRecording, .automation])

        harness.tccChecker.setAXGranted(true)
        harness.tccChecker.setScreenRecordingGranted(true)
        harness.tccChecker.setAutomationStatus(.granted)

        let refreshed = await harness.permissionsManager.resetAndRefreshPermission(.accessibility)
        #expect(refreshed.accessibility == .granted)
        #expect(refreshed.screenRecording == .granted)
        #expect(refreshed.automation == .granted)
    }

    // MARK: - Tier 4: Clean-Machine Coexistence Workload (T4-RENAME-SC-01)

    @Test("T4-RENAME-SC-01: Clean-machine isolated .app launch, --watchdog lock, IPC forwarding, and SettingsBackup round-trip")
    func cleanMachineCoexistenceAndLifecycleScenario() async throws {
        let smoke = try makeShortIsolatedDir(prefix: "t4r01")
        defer { try? FileManager.default.removeItem(at: smoke.root) }

        try await E2EBundleArtifactLock.withExclusiveAccess {
            #expect(FileManager.default.isExecutableFile(atPath: appBinaryURL.path))

            let managed = try E2EManagedProcess(
                executableURL: appBinaryURL,
                environment: [
                    "CFFIXED_USER_HOME": smoke.home.path,
                    "HOME": smoke.home.path,
                    "TMPDIR": smoke.tmp.path
                ]
            )
            try managed.launch()
            defer { managed.terminateIfRunningForCleanup() }

            let appSupportOpenStage = smoke.home.appendingPathComponent("Library/Application Support/OpenStage", isDirectory: true)
            let savedSetupsDir = appSupportOpenStage.appendingPathComponent("saved-setups", isDirectory: true)
            for _ in 0..<20 {
                if FileManager.default.fileExists(atPath: savedSetupsDir.path) { break }
                #expect(managed.isRunning)
                try await Task.sleep(for: .milliseconds(150))
            }
            #expect(FileManager.default.fileExists(atPath: savedSetupsDir.path))
            let foreignAppSupport = smoke.home.appendingPathComponent("Library/Application Support/ThirdPartyWM", isDirectory: true)
            #expect(!FileManager.default.fileExists(atPath: foreignAppSupport.path))

            let outcome = try await managed.terminateAndAwaitExit(timeoutSeconds: 5.0)
            #expect(outcome.exitedCleanlyOnSIGTERM)

            let watchdogResult = try E2EProcessRunner.runSync(
                executable: appBinaryURL.path,
                arguments: ["--watchdog"],
                environment: [
                    "CFFIXED_USER_HOME": smoke.home.path,
                    "HOME": smoke.home.path,
                    "TMPDIR": smoke.tmp.path
                ],
                timeoutSeconds: 10.0
            )
            #expect(watchdogResult.terminationStatus == 0)
            #expect(FileManager.default.fileExists(
                atPath: appSupportOpenStage.appendingPathComponent("window-stash.journal.json.lock").path
            ))
        }

        // Complete real SingleInstanceCoordinator + URLSchemeRouter + SettingsBackupCoordinator round-trip on isolated AppContainer
        let harnessA = E2EM8AppHarness(prefix: "t4r01-a")
        defer { harnessA.teardown() }
        await harnessA.start()
        harnessA.settingsViewModel.setDefaultWindowMode(.bentoBox)
        harnessA.settingsViewModel.setLanguageOverride(.simplifiedChinese)

        let backupURL = harnessA.workspace.rootURL.appendingPathComponent("OpenStage-Backup.json")
        _ = try harnessA.backupCoordinator.exportBackup(to: backupURL)

        let harnessB = E2EM8AppHarness(prefix: "t4r01-b")
        defer { harnessB.teardown() }
        await harnessB.start()

        #expect(harnessB.paths.singleInstanceLockURL.lastPathComponent == "openstage.lock")
        let resolvedSocket = harnessB.workspace.resolvedSingleInstanceSocketURL(
            preferred: harnessB.paths.singleInstanceSocketURL
        )
        let lockPrimary = DistributedSingleInstanceLock(lockURL: harnessB.paths.singleInstanceLockURL)
        let lockSecondary = DistributedSingleInstanceLock(lockURL: harnessB.paths.singleInstanceLockURL)
        let transportPrimary = E2ESandboxAwareSingleInstanceTransport(socketURL: resolvedSocket)
        let transportSecondary = E2ESandboxAwareSingleInstanceTransport(
            socketURL: resolvedSocket,
            fallbackTarget: transportPrimary
        )

        let primaryCoordinator = SingleInstanceCoordinator(
            lock: lockPrimary,
            transport: transportPrimary,
            currentPID: { 6101 }
        )
        let secondaryCoordinator = SingleInstanceCoordinator(
            lock: lockSecondary,
            transport: transportSecondary,
            currentPID: { 6102 }
        )
        defer {
            secondaryCoordinator.release()
            primaryCoordinator.release()
        }

        let forwardedMessages = OSAllocatedUnfairLock<[SingleInstanceMessage]>(initialState: [])
        let primaryOutcome = try primaryCoordinator.acquireOrForward { message in
            forwardedMessages.withLock { $0.append(message) }
            if case let .openURL(url) = message {
                Task { @MainActor in
                    _ = harnessB.container.handleIncomingURL(url)
                }
            }
        }
        #expect(primaryOutcome == .primary)

        let encodedPath = try #require(backupURL.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed))
        let importURL = try #require(URL(string: "openstage://backup/import?path=\(encodedPath)"))
        let settingsURL = try #require(URL(string: "openstage://settings/stages"))
        let urlRouter = URLSchemeRouter()
        let expectedSettingsRoute = try urlRouter.parse(settingsURL)

        let secondaryOutcome = try secondaryCoordinator.acquireOrForward(launchURLs: [importURL, settingsURL])
        #expect(secondaryOutcome == .secondaryHandledByExistingInstance)

        let routed = await Self.waitUntil {
            harnessB.preferencesStore.defaultWindowMode == .bentoBox
                && harnessB.preferencesStore.languageOverride == .simplifiedChinese
                && harnessB.settingsViewModel.selectedPanel == .stages
                && harnessB.container.lastHandledRoute == expectedSettingsRoute
        }
        #expect(routed == true)
        let capturedMessages = forwardedMessages.withLock { $0 }
        #expect(capturedMessages == [.ping, .activate, .openURL(importURL), .openURL(settingsURL)])
    }
}
