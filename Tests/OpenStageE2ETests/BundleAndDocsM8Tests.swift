import AppKit
import OpenStageUI
import Darwin
import Foundation
import Testing

private enum BundleDocsTestError: Error, CustomStringConvertible {
    case appBundleMissing(String)

    var description: String {
        switch self {
        case let .appBundleMissing(path):
            return "Expected built .app bundle at \(path). Run scripts/build_app.sh first."
        }
    }
}

@Suite("Bundle, DMG Packaging, Module Cache & Docs E2E Tests (M8 Delta: F01 & F20)", .serialized)
struct BundleAndDocsM8Tests {

    private var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // OpenStageE2ETests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private var appBundleURL: URL {
        repoRootURL.appendingPathComponent("build/OpenStage.app", isDirectory: true)
    }

    private var appBinaryURL: URL {
        appBundleURL.appendingPathComponent("Contents/MacOS/OpenStage", isDirectory: false)
    }

    private var packageDMGScriptURL: URL {
        repoRootURL.appendingPathComponent("scripts/package_dmg.sh", isDirectory: false)
    }

    private func requireBuiltApp() throws {
        guard FileManager.default.isExecutableFile(atPath: appBinaryURL.path) else {
            throw BundleDocsTestError.appBundleMissing(appBundleURL.path)
        }
    }

    private func makeIsolatedScratchDir(prefix: String) throws -> (root: URL, tmp: URL) {
        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(shortID)", isDirectory: true)
        let tmp = root.appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return (root, tmp)
    }

    private func runProcess(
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

    private func parseStringsFileViaPlutil(at url: URL) throws -> [String: String] {
        let lintResult = try runProcess(executable: "/usr/bin/plutil", arguments: ["-lint", url.path])
        #expect(lintResult.terminationStatus == 0, "plutil -lint failed for \(url.path): \(lintResult.stderr)")

        let jsonResult = try runProcess(executable: "/usr/bin/plutil", arguments: ["-convert", "json", "-o", "-", url.path])
        #expect(jsonResult.terminationStatus == 0, "plutil -convert json failed for \(url.path): \(jsonResult.stderr)")

        let data = Data(jsonResult.stdout.utf8)
        let parsed = try JSONSerialization.jsonObject(with: data) as? [String: String]
        return try #require(parsed, "Expected [String: String] dictionary from \(url.path)")
    }

    private func detachDMGMountIfNeeded(at mountURL: URL) {
        let normalDetach = try? runProcess(
            executable: "/usr/bin/hdiutil",
            arguments: ["detach", mountURL.path],
            timeoutSeconds: 20.0
        )
        if normalDetach?.terminationStatus != 0 {
            _ = try? runProcess(
                executable: "/usr/bin/hdiutil",
                arguments: ["detach", "-force", mountURL.path],
                timeoutSeconds: 20.0
            )
        }
    }

    // MARK: - F01: M8 Bundle Resources, DMG Packaging, Isolated Build & Error/Idempotency

    @Test("T1-F01-05: Bilingual Localizable.strings parity & 5 CustomSymbols SVGs match across Resources/ and OpenStage.app")
    func bundleResourcesLocalizationParityAndCustomSymbols() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
        try requireBuiltApp()

        let repoResourcesURL = repoRootURL.appendingPathComponent("Resources", isDirectory: true)
        let repoLocalizationsURL = repoResourcesURL.appendingPathComponent("Localizations", isDirectory: true)
        let repoSymbolsURL = repoResourcesURL.appendingPathComponent("CustomSymbols", isDirectory: true)

        let builtResourcesURL = appBundleURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        let builtSymbolsURL = builtResourcesURL.appendingPathComponent("CustomSymbols", isDirectory: true)

        let locales = ["en", "zh-Hans"]
        var repoTables: [String: [String: String]] = [:]
        var builtTables: [String: [String: String]] = [:]

        for locale in locales {
            let repoStringsURL = repoLocalizationsURL
                .appendingPathComponent("\(locale).lproj", isDirectory: true)
                .appendingPathComponent("Localizable.strings", isDirectory: false)
            let builtStringsURL = builtResourcesURL
                .appendingPathComponent("\(locale).lproj", isDirectory: true)
                .appendingPathComponent("Localizable.strings", isDirectory: false)

            #expect(FileManager.default.fileExists(atPath: repoStringsURL.path), "Missing \(repoStringsURL.path)")
            #expect(FileManager.default.fileExists(atPath: builtStringsURL.path), "Missing \(builtStringsURL.path)")

            let repoTable = try parseStringsFileViaPlutil(at: repoStringsURL)
            let builtTable = try parseStringsFileViaPlutil(at: builtStringsURL)

            #expect(!repoTable.isEmpty, "\(locale) repo Localizable.strings must not be empty")
            #expect(repoTable == builtTable, "\(locale) built bundle Localizable.strings differs from Resources/")

            let emptyRepoValues = repoTable.filter { $0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let emptyBuiltValues = builtTable.filter { $0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            #expect(emptyRepoValues.isEmpty, "Empty values in repo \(locale): \(Array(emptyRepoValues.keys))")
            #expect(emptyBuiltValues.isEmpty, "Empty values in bundle \(locale): \(Array(emptyBuiltValues.keys))")

            repoTables[locale] = repoTable
            builtTables[locale] = builtTable
        }

        let enKeys = Set(try #require(repoTables["en"]).keys)
        let zhKeys = Set(try #require(repoTables["zh-Hans"]).keys)
        #expect(enKeys == zhKeys, "100% key parity required between en.lproj and zh-Hans.lproj")
        #expect(Set(try #require(builtTables["en"]).keys) == Set(try #require(builtTables["zh-Hans"]).keys))

        // Cross-check runtime L10n table loader against built app Resources/.
        let runtimeEnglish = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [builtResourcesURL]))
        let runtimeChinese = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [builtResourcesURL]))
        #expect(Set(runtimeEnglish.keys) == enKeys)
        #expect(Set(runtimeChinese.keys) == zhKeys)

        let requiredSymbols = [
            "third_left",
            "third_center",
            "third_right",
            "two_thirds_left",
            "two_thirds_right",
        ]

        let repoSymbolLoader = CustomSymbolLoader(searchDirectories: [repoSymbolsURL])
        let builtSymbolLoader = CustomSymbolLoader(searchDirectories: [builtSymbolsURL])

        for symbol in requiredSymbols {
            let repoSVGURL = repoSymbolsURL.appendingPathComponent("\(symbol).svg", isDirectory: false)
            let builtSVGURL = builtSymbolsURL.appendingPathComponent("\(symbol).svg", isDirectory: false)

            #expect(FileManager.default.fileExists(atPath: repoSVGURL.path), "Missing repo SVG \(repoSVGURL.path)")
            #expect(FileManager.default.fileExists(atPath: builtSVGURL.path), "Missing bundle SVG \(builtSVGURL.path)")

            let repoData = try Data(contentsOf: repoSVGURL)
            let builtData = try Data(contentsOf: builtSVGURL)
            #expect(!repoData.isEmpty, "Empty repo SVG \(symbol).svg")
            #expect(repoData == builtData, "Built bundle SVG differs from Resources/: \(symbol).svg")

            let svgContent = String(decoding: builtData, as: UTF8.self)
            #expect(svgContent.localizedCaseInsensitiveContains("<svg"), "Invalid SVG markup in \(symbol).svg")

            #expect(repoSymbolLoader.resolveSVGURL(named: symbol) != nil)
            #expect(builtSymbolLoader.resolveSVGURL(named: symbol) != nil)

            let image = try #require(
                builtSymbolLoader.loadSymbol(named: symbol, pointSize: 16),
                "CustomSymbolLoader failed to load \(symbol).svg"
            )
            #expect(image.isTemplate == true)
            #expect(image.size.width > 0 && image.size.height > 0)
        }
        }
    }

    @Test("T1-F01-06: scripts/package_dmg.sh packages OpenStage.dmg cleanly, passes hdiutil verify, and mounts OpenStage.app + /Applications")
    func packageDMGVerifyAndMount() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
        try requireBuiltApp()

        let scratch = try makeIsolatedScratchDir(prefix: "os-m8-dmg")
        defer { try? FileManager.default.removeItem(at: scratch.root) }

        let outputDMGURL = scratch.root.appendingPathComponent("OpenStage.dmg", isDirectory: false)
        let mountURL = scratch.root.appendingPathComponent("mnt", isDirectory: true)
        try FileManager.default.createDirectory(at: mountURL, withIntermediateDirectories: true)

        let packageResult = try runProcess(
            executable: "/bin/bash",
            arguments: [
                packageDMGScriptURL.path,
                "--app-path", appBundleURL.path,
                "--output", outputDMGURL.path,
                "--volname", "OpenStageE2E",
            ],
            environment: ["TMPDIR": scratch.tmp.path],
            timeoutSeconds: 90.0
        )
        #expect(
            packageResult.terminationStatus == 0,
            "package_dmg.sh failed: stdout=\(packageResult.stdout) stderr=\(packageResult.stderr)"
        )
        #expect(FileManager.default.fileExists(atPath: outputDMGURL.path))

        let dmgAttributes = try FileManager.default.attributesOfItem(atPath: outputDMGURL.path)
        let dmgSize = (dmgAttributes[.size] as? NSNumber)?.int64Value ?? 0
        #expect(dmgSize > 0, "Generated DMG file must be non-empty")

        let verifyResult = try runProcess(
            executable: "/usr/bin/hdiutil",
            arguments: ["verify", outputDMGURL.path],
            timeoutSeconds: 45.0
        )
        #expect(verifyResult.terminationStatus == 0, "hdiutil verify failed: \(verifyResult.stderr)")

        var mounted = false
        defer {
            if mounted {
                detachDMGMountIfNeeded(at: mountURL)
            }
        }

        let attachResult = try runProcess(
            executable: "/usr/bin/hdiutil",
            arguments: [
                "attach",
                "-readonly",
                "-nobrowse",
                "-mountpoint", mountURL.path,
                outputDMGURL.path,
            ],
            timeoutSeconds: 45.0
        )
        if attachResult.terminationStatus == 0 {
            mounted = true

            let mountedAppURL = mountURL.appendingPathComponent("OpenStage.app", isDirectory: true)
            let mountedBinaryURL = mountedAppURL.appendingPathComponent("Contents/MacOS/OpenStage", isDirectory: false)
            let mountedPlistURL = mountedAppURL.appendingPathComponent("Contents/Info.plist", isDirectory: false)
            let mountedApplicationsLinkURL = mountURL.appendingPathComponent("Applications", isDirectory: false)

            #expect(FileManager.default.fileExists(atPath: mountedAppURL.path))
            #expect(FileManager.default.isExecutableFile(atPath: mountedBinaryURL.path))
            #expect(FileManager.default.fileExists(atPath: mountedPlistURL.path))

            let symlinkTarget = try FileManager.default.destinationOfSymbolicLink(atPath: mountedApplicationsLinkURL.path)
            #expect(symlinkTarget == "/Applications")
        } else if E2EDMGVerificationHelper.isSandboxDiskArbitrationDenied(attachResult.stderr) {
            let cdrData = try E2EDMGVerificationHelper.verifyDMGPayloadWithoutMount(
                dmgURL: outputDMGURL,
                scratchDir: scratch.root
            )
            #expect(!cdrData.isEmpty)
            #expect(E2EDMGVerificationHelper.dataContainsUTF16BE(cdrData, string: "OpenStage.app"))
            #expect(E2EDMGVerificationHelper.dataContainsUTF16BE(cdrData, string: "Applications"))
            #expect(E2EDMGVerificationHelper.dataContainsUTF8(cdrData, string: "/Applications"))
            #expect(E2EDMGVerificationHelper.dataContainsUTF8(cdrData, string: "APPL????"))
            #expect(E2EDMGVerificationHelper.dataContainsUTF8(cdrData, string: "com.openstage.macos"))
        } else {
            Issue.record("hdiutil attach failed unexpectedly: \(attachResult.stderr)")
        }
        }
    }

    @Test("T2-F01-02: Isolated scratch swift build compiles OpenStagePersistence with custom TMPDIR and module caches")
    func isolatedScratchSwiftBuildModuleCache() throws {
        let scratch = try makeIsolatedScratchDir(prefix: "os-m8-swbuild")
        defer { try? FileManager.default.removeItem(at: scratch.root) }

        let swiftScratchURL = scratch.root.appendingPathComponent("swift-scratch", isDirectory: true)
        let clangCacheURL = scratch.root.appendingPathComponent("clang-cache", isDirectory: true)
        let swiftpmCacheURL = scratch.root.appendingPathComponent("swiftpm-cache", isDirectory: true)
        try FileManager.default.createDirectory(at: swiftScratchURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: clangCacheURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: swiftpmCacheURL, withIntermediateDirectories: true)

        let env = [
            "TMPDIR": scratch.tmp.path,
            "CLANG_MODULE_CACHE_PATH": clangCacheURL.path,
            "SWIFTPM_MODULECACHE_OVERRIDE": swiftpmCacheURL.path,
        ]

        let baseArgs = [
            "build",
            "--package-path", repoRootURL.path,
            "--scratch-path", swiftScratchURL.path,
            "--target", "OpenStagePersistence",
            "-Xswiftc", "-module-cache-path", "-Xswiftc", clangCacheURL.path,
        ]

        var result = try runProcess(
            executable: "/usr/bin/swift",
            arguments: baseArgs,
            environment: env,
            timeoutSeconds: 120.0
        )

        if result.terminationStatus != 0 &&
            (result.stderr.contains("sandbox-exec") ||
                result.stderr.contains("sandbox_apply") ||
                result.stderr.contains("Operation not permitted"))
        {
            result = try runProcess(
                executable: "/usr/bin/swift",
                arguments: baseArgs + ["--disable-sandbox", "-Xswiftc", "-disable-sandbox"],
                environment: env,
                timeoutSeconds: 120.0
            )
        }

        #expect(
            result.terminationStatus == 0,
            "Isolated swift build failed: stdout=\(result.stdout) stderr=\(result.stderr)"
        )

        let scratchItems = FileManager.default.enumerator(at: swiftScratchURL, includingPropertiesForKeys: nil)?
            .allObjects.compactMap { $0 as? URL } ?? []
        let builtPersistenceModule = scratchItems.contains {
            $0.lastPathComponent.hasPrefix("OpenStagePersistence.swiftmodule") ||
                $0.lastPathComponent == "OpenStagePersistence.build"
        }
        #expect(builtPersistenceModule, "Expected OpenStagePersistence build artifacts inside isolated scratch path")

        let clangCacheEntries = try FileManager.default.contentsOfDirectory(atPath: clangCacheURL.path)
        #expect(!clangCacheEntries.isEmpty, "Expected Clang module cache files inside isolated cache directory")
    }

    @Test("T2-F01-04: scripts/package_dmg.sh rejects missing arguments and nonexistent --app-path without creating corrupt .dmg")
    func packageDMGFailureHandling() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
        let scratch = try makeIsolatedScratchDir(prefix: "os-m8-dmgfail")
        defer { try? FileManager.default.removeItem(at: scratch.root) }

        // Case (a): Missing value for --app-path -> exit 2, diagnostic on stderr, zero .dmg written.
        let argFailDMGURL = scratch.root.appendingPathComponent("argfail.dmg", isDirectory: false)
        let missingArgResult = try runProcess(
            executable: "/bin/bash",
            arguments: [
                packageDMGScriptURL.path,
                "--output", argFailDMGURL.path,
                "--app-path",
            ],
            environment: ["TMPDIR": scratch.tmp.path],
            timeoutSeconds: 20.0
        )
        #expect(missingArgResult.terminationStatus == 2)
        #expect(missingArgResult.stderr.contains("Missing value for --app-path"))
        #expect(!FileManager.default.fileExists(atPath: argFailDMGURL.path))

        // Unknown CLI flag -> exit 2, diagnostic on stderr.
        let unknownFlagResult = try runProcess(
            executable: "/bin/bash",
            arguments: [packageDMGScriptURL.path, "--unknown-e2e-flag"],
            environment: ["TMPDIR": scratch.tmp.path],
            timeoutSeconds: 20.0
        )
        #expect(unknownFlagResult.terminationStatus == 2)
        #expect(unknownFlagResult.stderr.contains("Unknown argument: --unknown-e2e-flag"))

        // Case (b): Nonexistent --app-path -> triggers isolated build_app.sh, then fails at "App bundle not found" with exit 1 and zero .dmg created.
        let swiftScratchURL = scratch.root.appendingPathComponent("swift-scratch", isDirectory: true)
        let clangCacheURL = scratch.root.appendingPathComponent("clang-cache", isDirectory: true)
        let swiftpmCacheURL = scratch.root.appendingPathComponent("swiftpm-cache", isDirectory: true)
        try FileManager.default.createDirectory(at: swiftScratchURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: clangCacheURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: swiftpmCacheURL, withIntermediateDirectories: true)

        let nonexistentAppURL = scratch.root
            .appendingPathComponent("nonexistent", isDirectory: true)
            .appendingPathComponent("OpenStage.app", isDirectory: true)
        let failDMGURL = scratch.root.appendingPathComponent("fail.dmg", isDirectory: false)

        let missingAppResult = try runProcess(
            executable: "/bin/bash",
            arguments: [
                packageDMGScriptURL.path,
                "--app-path", nonexistentAppURL.path,
                "--output", failDMGURL.path,
            ],
            environment: [
                "TMPDIR": scratch.tmp.path,
                "SWIFTPM_SCRATCH_PATH": swiftScratchURL.path,
                "CLANG_MODULE_CACHE_PATH": clangCacheURL.path,
                "SWIFTPM_MODULECACHE_OVERRIDE": swiftpmCacheURL.path,
                "OPENSTAGE_SWIFTPM_DISABLE_SANDBOX": "1",
            ],
            timeoutSeconds: 240.0
        )

        #expect(missingAppResult.terminationStatus == 1)
        #expect(missingAppResult.stderr.contains("App bundle not found at: \(nonexistentAppURL.path)"))
        #expect(!FileManager.default.fileExists(atPath: failDMGURL.path))
        }
    }

    @Test("T2-F01-05: Sequential scripts/package_dmg.sh runs overwrite existing .dmg idempotently without error")
    func packageDMGSequentialOverwriteIdempotency() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
        try requireBuiltApp()

        let scratch = try makeIsolatedScratchDir(prefix: "os-m8-dmgrepeat")
        defer { try? FileManager.default.removeItem(at: scratch.root) }

        let repeatedDMGURL = scratch.root.appendingPathComponent("Repeated.dmg", isDirectory: false)
        let mountURL = scratch.root.appendingPathComponent("mnt", isDirectory: true)
        try FileManager.default.createDirectory(at: mountURL, withIntermediateDirectories: true)

        for attempt in 1...2 {
            let result = try runProcess(
                executable: "/bin/bash",
                arguments: [
                    packageDMGScriptURL.path,
                    "--app-path", appBundleURL.path,
                    "--output", repeatedDMGURL.path,
                    "--volname", "OpenStageRepeated",
                ],
                environment: ["TMPDIR": scratch.tmp.path],
                timeoutSeconds: 90.0
            )
            #expect(
                result.terminationStatus == 0,
                "package_dmg.sh attempt \(attempt) failed: stdout=\(result.stdout) stderr=\(result.stderr)"
            )
            #expect(!result.stderr.localizedCaseInsensitiveContains("file exists"))
            #expect(!result.stderr.localizedCaseInsensitiveContains("permission denied"))

            let attrs = try FileManager.default.attributesOfItem(atPath: repeatedDMGURL.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            #expect(size > 0, "Repeated.dmg empty on attempt \(attempt)")

            let verify = try runProcess(
                executable: "/usr/bin/hdiutil",
                arguments: ["verify", repeatedDMGURL.path],
                timeoutSeconds: 45.0
            )
            #expect(verify.terminationStatus == 0, "hdiutil verify failed on attempt \(attempt): \(verify.stderr)")
        }

        var mounted = false
        defer {
            if mounted {
                detachDMGMountIfNeeded(at: mountURL)
            }
        }

        let attach = try runProcess(
            executable: "/usr/bin/hdiutil",
            arguments: [
                "attach",
                "-readonly",
                "-nobrowse",
                "-mountpoint", mountURL.path,
                repeatedDMGURL.path,
            ],
            timeoutSeconds: 45.0
        )
        if attach.terminationStatus == 0 {
            mounted = true
            let mountedBinary = mountURL.appendingPathComponent("OpenStage.app/Contents/MacOS/OpenStage", isDirectory: false)
            #expect(FileManager.default.isExecutableFile(atPath: mountedBinary.path))
        } else if E2EDMGVerificationHelper.isSandboxDiskArbitrationDenied(attach.stderr) {
            let cdrData = try E2EDMGVerificationHelper.verifyDMGPayloadWithoutMount(
                dmgURL: repeatedDMGURL,
                scratchDir: scratch.root
            )
            #expect(!cdrData.isEmpty)
            #expect(E2EDMGVerificationHelper.dataContainsUTF16BE(cdrData, string: "OpenStage.app"))
            #expect(E2EDMGVerificationHelper.dataContainsUTF8(cdrData, string: "com.openstage.macos"))
        } else {
            Issue.record("hdiutil attach failed after repeated overwrite: \(attach.stderr)")
        }
        }
    }

    // MARK: - F20: Required Documentation Completeness

    @Test("T1-F20-05: docs/DEVELOPMENT_CHECKLIST.md and docs/HARDWARE_TCC_ACCEPTANCE.md satisfy M0-M8, Red Lines, R4, and TCC/Hardware contracts")
    func requiredDocumentationCompleteness() throws {
        let docsDir = repoRootURL.appendingPathComponent("docs", isDirectory: true)
        let checklistURL = docsDir.appendingPathComponent("DEVELOPMENT_CHECKLIST.md", isDirectory: false)
        let hardwareTCCURL = docsDir.appendingPathComponent("HARDWARE_TCC_ACCEPTANCE.md", isDirectory: false)

        #expect(FileManager.default.fileExists(atPath: checklistURL.path))
        #expect(FileManager.default.fileExists(atPath: hardwareTCCURL.path))

        let checklist = try String(contentsOf: checklistURL, encoding: .utf8)
        let hardwareTCC = try String(contentsOf: hardwareTCCURL, encoding: .utf8)

        #expect(!checklist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(!hardwareTCC.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        // 1. M0-M8 milestone sections and [x] sign-offs.
        let milestonePrefixes = [
            "### M0:",
            "### M1:",
            "### M2-Base:",
            "### M2-Core:",
            "### M3:",
            "### M4-Input:",
            "### M5:",
            "### M6:",
            "### M7:",
            "### M8:",
        ]

        let lines = checklist.components(separatedBy: .newlines)
        for prefix in milestonePrefixes {
            guard let startIndex = lines.firstIndex(where: { $0.hasPrefix(prefix) }) else {
                Issue.record("Missing milestone section header '\(prefix)' in DEVELOPMENT_CHECKLIST.md")
                continue
            }
            let endIndex = lines[(startIndex + 1)...].firstIndex(where: { $0.hasPrefix("### ") }) ?? lines.endIndex
            let sectionLines = lines[startIndex..<endIndex]
            let checkedCount = sectionLines.filter { $0.contains("- [x]") }.count
            let uncheckedCount = sectionLines.filter { $0.contains("- [ ]") }.count
            #expect(checkedCount > 0, "Expected completed [x] sign-offs in \(prefix)")
            #expect(uncheckedCount == 0, "Expected zero unchecked items in \(prefix), found \(uncheckedCount)")
        }

        // 2. Five Experience Red Lines (R5.1 - R5.5).
        for redLineMarker in [
            "R5.1",
            "R5.2",
            "R5.3",
            "R5.4",
            "R5.5",
            "AppAXThreadRegistry",
            "AXEnhancedUserInterface",
            "WindowStashWatchdog",
            "DesktopExposureMonitor",
            "AnimationWriteMailbox",
        ] {
            #expect(checklist.contains(redLineMarker), "Missing Red Line reference '\(redLineMarker)' in DEVELOPMENT_CHECKLIST.md")
        }

        // 3. R4 persistence files & Keychain.
        for persistenceArtifact in [
            "stage-store.journal.json",
            "window-stash.journal.json",
            "window-stash.journal.json.lock",
            "workspace-checkpoint.json",
            "saved-setups/*.json",
            "tabbed-presets.json",
            "snap-wheel.json",
            "app-routing-rules.json",
            "user-actions.json",
            "ai-prompts.json",
            "Keychain",
        ] {
            #expect(checklist.contains(persistenceArtifact), "Missing R4 persistence item '\(persistenceArtifact)' in DEVELOPMENT_CHECKLIST.md")
        }

        // 4. HARDWARE_TCC_ACCEPTANCE.md coverage: Accessibility, Screen Recording, Automation,
        //    multi-display hotplug, sleep/wake, Trackpad, Command-Tab, and all 7 browsers.
        for requiredTopic in [
            "TCC-01",
            "TCC-02",
            "TCC-03",
            "TCC-04",
            "TCC-05",
            "Accessibility",
            "Screen Recording",
            "Automation",
            "NSAppleEventsUsageDescription",
            "DSP-01",
            "DSP-03",
            "DSP-04",
            "DSP-05",
            "PreSleepTransitionGate",
            "TRK-01",
            "TRK-02",
            "TRK-03",
            "TRK-04",
            "TrackpadGesture",
            "TipTap",
            "SWT-01",
            "⌘Tab",
            "BRW-01",
            "BRW-02",
            "BRW-03",
            "BRW-04",
            "BRW-05",
            "BRW-06",
            "BRW-07",
            "Safari",
            "Google Chrome",
            "Arc",
            "Brave",
            "Microsoft Edge",
            "Vivaldi",
            "Zen / Firefox",
        ] {
            #expect(hardwareTCC.contains(requiredTopic), "Missing required acceptance topic '\(requiredTopic)' in HARDWARE_TCC_ACCEPTANCE.md")
        }
    }
}
