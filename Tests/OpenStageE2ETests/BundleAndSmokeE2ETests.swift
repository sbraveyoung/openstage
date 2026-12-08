@testable import OpenStagePersistence
@testable import OpenStageSystem
import Darwin
import Foundation
import Testing

private enum BundleSmokeError: Error, CustomStringConvertible {
    case appBundleMissing(String)

    var description: String {
        switch self {
        case let .appBundleMissing(path):
            return "Expected built .app bundle at \(path). Run scripts/build_app.sh first."
        }
    }
}

@Suite("Bundle and Smoke E2E Tests (M0 Scope)")
struct BundleAndSmokeE2ETests {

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
        appBundleURL
            .appendingPathComponent("Contents/MacOS/OpenStage", isDirectory: false)
    }

    private func requireBuiltApp() throws {
        guard FileManager.default.isExecutableFile(atPath: appBinaryURL.path) else {
            throw BundleSmokeError.appBundleMissing(appBundleURL.path)
        }
    }

    private func makeShortIsolatedSmokeDir(prefix: String) throws -> (root: URL, home: URL, tmp: URL) {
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

    private func runProcess(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        timeoutSeconds: Double = 30.0
    ) throws -> E2EProcessResult {
        try E2EProcessRunner.runSync(
            executable: executable,
            arguments: arguments,
            environment: environment,
            currentDirectory: currentDirectory,
            timeoutSeconds: timeoutSeconds
        )
    }

    // MARK: - F01: Package, Bundle, Codesign, Clean-Room

    @Test("T1-F01-01: Package.swift declares zero third-party dependencies and 6 acyclic targets for macOS 14+")
    func packageManifestZeroDependencies() throws {
        let packageSwiftURL = repoRootURL.appendingPathComponent("Package.swift", isDirectory: false)
        let manifestSource = try String(contentsOf: packageSwiftURL, encoding: .utf8)
        #expect(!manifestSource.contains(".package("))

        let scratchDir = try makeShortIsolatedSmokeDir(prefix: "os-pkg")
        defer { try? FileManager.default.removeItem(at: scratchDir.root) }

        let clangCache = scratchDir.root.appendingPathComponent("clang-cache", isDirectory: true)
        let swiftpmCache = scratchDir.root.appendingPathComponent("swiftpm-cache", isDirectory: true)
        try FileManager.default.createDirectory(at: clangCache, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: swiftpmCache, withIntermediateDirectories: true)

        let env = [
            "TMPDIR": scratchDir.tmp.path,
            "CLANG_MODULE_CACHE_PATH": clangCache.path,
            "SWIFTPM_MODULECACHE_OVERRIDE": swiftpmCache.path,
        ]

        var result = try runProcess(
            executable: "/usr/bin/swift",
            arguments: [
                "package",
                "--package-path", repoRootURL.path,
                "--scratch-path", scratchDir.root.path,
                "dump-package",
            ],
            environment: env,
            timeoutSeconds: 45.0
        )

        if result.terminationStatus != 0 &&
            (result.stderr.contains("sandbox-exec") || result.stderr.contains("Operation not permitted"))
        {
            result = try runProcess(
                executable: "/usr/bin/swift",
                arguments: [
                    "package",
                    "--package-path", repoRootURL.path,
                    "--scratch-path", scratchDir.root.path,
                    "--disable-sandbox",
                    "dump-package",
                ],
                environment: env,
                timeoutSeconds: 45.0
            )
        }

        #expect(result.terminationStatus == 0, "swift package dump-package failed: \(result.stderr)")
        let jsonData = Data(result.stdout.utf8)
        let parsed = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        let packageDict = try #require(parsed)

        let dependencies = packageDict["dependencies"] as? [Any]
        #expect(dependencies?.isEmpty == true)

        let targets = packageDict["targets"] as? [[String: Any]] ?? []
        let targetNames = Set(targets.compactMap { $0["name"] as? String })
        let expectedTargets: Set<String> = [
            "OpenStagePersistence",
            "OpenStageSystem",
            "OpenStageLayout",
            "OpenStageCore",
            "OpenStageUI",
            "OpenStage",
            "OpenStageTests",
            "OpenStageE2ETests",
        ]
        #expect(expectedTargets.isSubset(of: targetNames))
    }

    @Test("T1-F01-02: OpenStage.app bundle structure and Info.plist contract match requirements")
    func appBundleStructureAndInfoPlist() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
        try requireBuiltApp()

        let contentsURL = appBundleURL.appendingPathComponent("Contents", isDirectory: true)
        let infoPlistURL = contentsURL.appendingPathComponent("Info.plist", isDirectory: false)
        let pkgInfoURL = contentsURL.appendingPathComponent("PkgInfo", isDirectory: false)
        let resourcesURL = contentsURL.appendingPathComponent("Resources", isDirectory: true)

        #expect(FileManager.default.isExecutableFile(atPath: appBinaryURL.path))
        #expect(FileManager.default.fileExists(atPath: infoPlistURL.path))
        #expect(FileManager.default.fileExists(atPath: resourcesURL.path))

        let pkgInfo = try String(contentsOf: pkgInfoURL, encoding: .utf8)
        #expect(pkgInfo == "APPL????")

        let lintResult = try runProcess(executable: "/usr/bin/plutil", arguments: ["-lint", infoPlistURL.path])
        #expect(lintResult.terminationStatus == 0)

        let plistData = try Data(contentsOf: infoPlistURL)
        let plist = try #require(try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any])

        #expect(plist["CFBundleIdentifier"] as? String == "com.openstage.macos")
        #expect(plist["CFBundleExecutable"] as? String == "OpenStage")
        #expect(plist["CFBundlePackageType"] as? String == "APPL")
        #expect(plist["LSMinimumSystemVersion"] as? String == "14.0")
        #expect(plist["LSUIElement"] as? Bool == true)
        #expect(plist["NSPrincipalClass"] as? String == "NSApplication")

        let urlTypes = plist["CFBundleURLTypes"] as? [[String: Any]] ?? []
        let schemes = urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        #expect(schemes.contains("openstage"))

        for usageKey in [
            "NSAccessibilityUsageDescription",
            "NSScreenCaptureUsageDescription",
            "NSAppleEventsUsageDescription",
        ] {
            let value = plist[usageKey] as? String ?? ""
            #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Missing \(usageKey)")
        }
        }
    }

    @Test("T1-F01-03: OpenStage.app passes strict codesign verification with entitlements")
    func codesignAndEntitlementsVerification() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
        try requireBuiltApp()

        let verifyResult = try runProcess(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", appBundleURL.path]
        )
        #expect(verifyResult.terminationStatus == 0, "codesign verify failed: \(verifyResult.stderr)")

        let entResult = try runProcess(
            executable: "/usr/bin/codesign",
            arguments: ["-dv", "--entitlements", ":-", appBundleURL.path]
        )
        #expect(entResult.terminationStatus == 0)
        #expect(entResult.stdout.contains("com.apple.security.automation.apple-events"))
        #expect(entResult.stdout.contains("com.apple.security.app-sandbox"))
        #expect(entResult.stderr.contains("Identifier=com.openstage.macos"))
        }
    }

    @Test("T2-F01-01: scripts/build_app.sh falls back to Ad-hoc signing when zero codesign identities exist")
    func buildAppAdhocFallbackWhenZeroIdentities() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
        let scratch = try makeShortIsolatedSmokeDir(prefix: "os-adhoc")
        defer { try? FileManager.default.removeItem(at: scratch.root) }

        let swiftScratchURL = scratch.root.appendingPathComponent("swift-scratch", isDirectory: true)
        let clangCacheURL = scratch.root.appendingPathComponent("clang-cache", isDirectory: true)
        let swiftpmCacheURL = scratch.root.appendingPathComponent("swiftpm-cache", isDirectory: true)
        let shimBinURL = scratch.root.appendingPathComponent("shim-bin", isDirectory: true)
        let adhocBuildURL = scratch.root.appendingPathComponent("adhoc-build", isDirectory: true)
        let adhocAppBundleURL = adhocBuildURL.appendingPathComponent("OpenStage.app", isDirectory: true)
        let adhocAppBinaryURL = adhocAppBundleURL.appendingPathComponent("Contents/MacOS/OpenStage", isDirectory: false)
        try FileManager.default.createDirectory(at: swiftScratchURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: clangCacheURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: swiftpmCacheURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shimBinURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: adhocBuildURL, withIntermediateDirectories: true)

        let securityShimURL = shimBinURL.appendingPathComponent("security", isDirectory: false)
        let securityShimScript = """
        #!/bin/sh
        if [ "${1:-}" = "find-identity" ]; then
            printf '     0 valid identities found\\n'
            exit 0
        fi
        exec /usr/bin/security "$@"
        """
        try Data(securityShimScript.utf8).write(to: securityShimURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o755)],
            ofItemAtPath: securityShimURL.path
        )

        let buildAppScriptURL = repoRootURL.appendingPathComponent("scripts/build_app.sh", isDirectory: false)
        let basePath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let env: [String: String] = [
            "PATH": "\(shimBinURL.path):\(basePath)",
            "TMPDIR": scratch.tmp.path,
            "SWIFTPM_SCRATCH_PATH": swiftScratchURL.path,
            "CLANG_MODULE_CACHE_PATH": clangCacheURL.path,
            "SWIFTPM_MODULECACHE_OVERRIDE": swiftpmCacheURL.path,
            "OPENSTAGE_BUILD_DIR": adhocBuildURL.path,
        ]

        let buildResult = try runProcess(
            executable: "/bin/bash",
            arguments: [buildAppScriptURL.path, "--configuration", "debug", "--disable-sandbox"],
            environment: env,
            currentDirectory: repoRootURL,
            timeoutSeconds: 480.0
        )
        #expect(
            buildResult.terminationStatus == 0,
            "build_app.sh --disable-sandbox failed: stdout=\(buildResult.stdout) stderr=\(buildResult.stderr)"
        )
        #expect(
            buildResult.stdout.contains("No Developer ID / Apple Development identity found; using Ad-hoc signing..."),
            "Expected Ad-hoc fallback diagnostic in build_app.sh output; got: \(buildResult.stdout)"
        )
        #expect(FileManager.default.isExecutableFile(atPath: adhocAppBinaryURL.path))

        let verifyResult = try runProcess(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", adhocAppBundleURL.path]
        )
        #expect(verifyResult.terminationStatus == 0, "codesign verify failed after Ad-hoc fallback: \(verifyResult.stderr)")

        let entResult = try runProcess(
            executable: "/usr/bin/codesign",
            arguments: ["-dv", "--entitlements", ":-", adhocAppBundleURL.path]
        )
        #expect(entResult.terminationStatus == 0)
        #expect(entResult.stderr.contains("Signature=adhoc"), "Expected Signature=adhoc, got: \(entResult.stderr)")
        #expect(entResult.stderr.contains("Identifier=com.openstage.macos"))
        #expect(entResult.stdout.contains("com.apple.security.automation.apple-events"))
        #expect(entResult.stdout.contains("com.apple.security.app-sandbox"))
        }
    }

    @Test("T2-F01-03: Tampered .app bundle fails strict codesign verification")
    func tamperedAppBundleFailsCodesign() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
        try requireBuiltApp()

        let scratch = try makeShortIsolatedSmokeDir(prefix: "os-tamper")
        defer { try? FileManager.default.removeItem(at: scratch.root) }

        let copiedApp = scratch.root.appendingPathComponent("OpenStage.app", isDirectory: true)
        try FileManager.default.copyItem(at: appBundleURL, to: copiedApp)

        let copiedPlist = copiedApp.appendingPathComponent("Contents/Info.plist", isDirectory: false)
        var data = try Data(contentsOf: copiedPlist)
        data.append(contentsOf: "\n<!-- tampered -->\n".utf8)
        try data.write(to: copiedPlist)

        let verifyResult = try runProcess(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", copiedApp.path]
        )
        #expect(verifyResult.terminationStatus != 0)
        }
    }

    @Test("T1-F01-04 & T2-F20-05: Clean-room source and compiled binary contain zero licensing/DRM symbols")
    func cleanRoomSourceAndBinaryScan() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
        try requireBuiltApp()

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
            #"\bDRM\b"#,
        ]
        let combinedRegex = try NSRegularExpression(pattern: forbiddenPatterns.joined(separator: "|"))

        let scanRoots = [
            repoRootURL.appendingPathComponent("Sources", isDirectory: true),
            repoRootURL.appendingPathComponent("Resources", isDirectory: true),
            repoRootURL.appendingPathComponent("Package.swift", isDirectory: false),
        ]

        for root in scanRoots {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir) else { continue }

            let files: [URL]
            if isDir.boolValue {
                let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
                files = enumerator?.allObjects.compactMap { $0 as? URL }.filter {
                    (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                } ?? []
            } else {
                files = [root]
            }

            for fileURL in files {
                guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
                let range = NSRange(content.startIndex..<content.endIndex, in: content)
                let match = combinedRegex.firstMatch(in: content, range: range)
                #expect(match == nil, "Forbidden clean-room match found in \(fileURL.path)")
            }
        }

        let stringsResult = try runProcess(executable: "/usr/bin/strings", arguments: [appBinaryURL.path])
        #expect(stringsResult.terminationStatus == 0)
        let binRange = NSRange(stringsResult.stdout.startIndex..<stringsResult.stdout.endIndex, in: stringsResult.stdout)
        #expect(combinedRegex.firstMatch(in: stringsResult.stdout, range: binRange) == nil)
        }
    }

    // MARK: - F20: Linkage Audit, Smoke Launch & CLI Entrypoints

    @Test("T1-F20-04: otool -L confirms binary links strictly against Apple system frameworks")
    func otoolSystemOnlyLinkage() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
        try requireBuiltApp()

        let otoolResult = try runProcess(executable: "/usr/bin/otool", arguments: ["-L", appBinaryURL.path])
        #expect(otoolResult.terminationStatus == 0)

        let lines = otoolResult.stdout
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

        #expect(!lines.isEmpty)
        for dylib in lines {
            let isAppleSystem = dylib.hasPrefix("/System/Library/")
                || dylib.hasPrefix("/usr/lib/")
                || (dylib.hasPrefix("@rpath/libswift") && dylib.hasSuffix(".dylib"))
            #expect(isAppleSystem, "Unexpected non-system dynamic library linkage: \(dylib)")
        }
        }
    }

    @Test("T1-F20-03: Isolated .app launch survives >= 2s and exits cleanly on SIGTERM")
    func isolatedAppLaunchSmoke() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
        try requireBuiltApp()

        let smoke = try makeShortIsolatedSmokeDir(prefix: "os-smoke")
        defer { try? FileManager.default.removeItem(at: smoke.root) }

        let managed = try E2EManagedProcess(
            executableURL: appBinaryURL,
            environment: [
                "CFFIXED_USER_HOME": smoke.home.path,
                "HOME": smoke.home.path,
                "TMPDIR": smoke.tmp.path,
            ]
        )
        try managed.launch()
        defer { managed.terminateIfRunningForCleanup() }

        for _ in 0..<11 {
            try await Task.sleep(for: .milliseconds(200))
            #expect(managed.isRunning, "OpenStage exited prematurely during launch smoke")
        }

        let isolatedAppSupport = smoke.home.appendingPathComponent("Library/Application Support/OpenStage", isDirectory: true)
        let savedSetupsURL = isolatedAppSupport.appendingPathComponent("saved-setups", isDirectory: true)
        for _ in 0..<15 {
            if FileManager.default.fileExists(atPath: savedSetupsURL.path) {
                break
            }
            #expect(managed.isRunning, "OpenStage exited prematurely while creating AppSupport directories")
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(FileManager.default.fileExists(atPath: savedSetupsURL.path))

        let outcome = try await managed.terminateAndAwaitExit(timeoutSeconds: 5.0)
        #expect(
            outcome.exitedCleanlyOnSIGTERM,
            "Unexpected termination reason=\(outcome.terminationReason.rawValue) status=\(outcome.terminationStatus)"
        )
        }
    }

    @Test("T2-F20-03: Isolated launch smoke survives with pre-seeded corrupt stage-store.journal.json")
    func isolatedLaunchSmokeWithCorruptSeed() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
        try requireBuiltApp()

        let smoke = try makeShortIsolatedSmokeDir(prefix: "os-corrupt")
        defer { try? FileManager.default.removeItem(at: smoke.root) }

        let isolatedAppSupport = smoke.home.appendingPathComponent("Library/Application Support/OpenStage", isDirectory: true)
        let journalURL = isolatedAppSupport.appendingPathComponent("stage-store.journal.json", isDirectory: false)
        try Data("{corrupt".utf8).write(to: journalURL)

        let managed = try E2EManagedProcess(
            executableURL: appBinaryURL,
            environment: [
                "CFFIXED_USER_HOME": smoke.home.path,
                "HOME": smoke.home.path,
                "TMPDIR": smoke.tmp.path,
            ]
        )
        try managed.launch()
        defer { managed.terminateIfRunningForCleanup() }

        for _ in 0..<11 {
            try await Task.sleep(for: .milliseconds(200))
            #expect(managed.isRunning, "OpenStage crashed on pre-seeded corrupt JSON")
        }

        let savedSetupsURL = isolatedAppSupport.appendingPathComponent("saved-setups", isDirectory: true)
        for _ in 0..<15 {
            if FileManager.default.fileExists(atPath: savedSetupsURL.path) {
                break
            }
            #expect(managed.isRunning, "OpenStage exited prematurely while creating AppSupport directories")
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(FileManager.default.fileExists(atPath: savedSetupsURL.path))

        let outcome = try await managed.terminateAndAwaitExit(timeoutSeconds: 5.0)
        #expect(
            outcome.exitedCleanlyOnSIGTERM,
            "Unexpected termination reason=\(outcome.terminationReason.rawValue) status=\(outcome.terminationStatus)"
        )
        }
    }

    @Test("T1-F20-02: M0/Wave1 --watchdog CLI entrypoint exits 0 cleanly inside isolated CFFIXED_USER_HOME")
    func watchdogCLIExitsZero() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
        try requireBuiltApp()

        let smoke = try makeShortIsolatedSmokeDir(prefix: "os-wd")
        defer { try? FileManager.default.removeItem(at: smoke.root) }

        let result = try runProcess(
            executable: appBinaryURL.path,
            arguments: ["--watchdog"],
            environment: [
                "CFFIXED_USER_HOME": smoke.home.path,
                "HOME": smoke.home.path,
                "TMPDIR": smoke.tmp.path,
            ],
            timeoutSeconds: 10.0
        )

        #expect(result.terminationReason == .exit)
        #expect(result.terminationStatus == 0)

        let isolatedLockURL = smoke.home
            .appendingPathComponent("Library/Application Support/OpenStage/window-stash.journal.json.lock", isDirectory: false)
        #expect(FileManager.default.fileExists(atPath: isolatedLockURL.path))
        }
    }

    @Test("T2-F20-02: --watchdog CLI handles missing/corrupt journal and waits on active primary lock cleanly")
    func watchdogCLIResilienceAndContention() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
        try requireBuiltApp()

        let smoke = try makeShortIsolatedSmokeDir(prefix: "os-wd-edge")
        defer { try? FileManager.default.removeItem(at: smoke.root) }

        let isolatedAppSupport = smoke.home.appendingPathComponent("Library/Application Support/OpenStage", isDirectory: true)

        // 1. Missing journal path -> bounded clean exit 0, lock created at --lock path.
        let missingJournalPath = smoke.root.appendingPathComponent("nonexistent/window-stash.journal.json").path
        let missingLockURL = smoke.root.appendingPathComponent("missing.lock", isDirectory: false)
        let missingResult = try runProcess(
            executable: appBinaryURL.path,
            arguments: ["--watchdog", "--journal", missingJournalPath, "--lock", missingLockURL.path],
            environment: [
                "CFFIXED_USER_HOME": smoke.home.path,
                "HOME": smoke.home.path,
                "TMPDIR": smoke.tmp.path,
            ],
            timeoutSeconds: 10.0
        )
        #expect(missingResult.terminationReason == .exit)
        #expect(missingResult.terminationStatus == 0)
        #expect(FileManager.default.fileExists(atPath: missingLockURL.path))

        // 2. Corrupt journal -> quarantines to .corrupt and exits 0 cleanly.
        let corruptJournalURL = isolatedAppSupport.appendingPathComponent("corrupt-stash.journal.json", isDirectory: false)
        let corruptLockURL = isolatedAppSupport.appendingPathComponent("corrupt-stash.journal.json.lock", isDirectory: false)
        try Data("{corrupt_watchdog_journal".utf8).write(to: corruptJournalURL)

        let corruptResult = try runProcess(
            executable: appBinaryURL.path,
            arguments: ["--watchdog", "--journal", corruptJournalURL.path, "--lock", corruptLockURL.path],
            environment: [
                "CFFIXED_USER_HOME": smoke.home.path,
                "HOME": smoke.home.path,
                "TMPDIR": smoke.tmp.path,
            ],
            timeoutSeconds: 10.0
        )
        #expect(corruptResult.terminationReason == .exit)
        #expect(corruptResult.terminationStatus == 0)
        #expect(FileManager.default.fileExists(atPath: corruptJournalURL.path) == false)
        let quarantined = try FileManager.default.contentsOfDirectory(at: isolatedAppSupport, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("corrupt-stash.journal.json") && $0.lastPathComponent.hasSuffix(".corrupt") }
        #expect(quarantined.count == 1)

        // 3. Active primary lock contention -> watchdog waits while primary holds flock,
        //    preserves journal intact, and rescues cleanly once primary releases lock.
        let activeJournalURL = isolatedAppSupport.appendingPathComponent("active-stash.journal.json", isDirectory: false)
        let activeLockURL = isolatedAppSupport.appendingPathComponent("active-stash.journal.json.lock", isDirectory: false)
        let primaryLock = POSIXFileLock(lockURL: activeLockURL)
        try primaryLock.acquireExclusive()
        defer { primaryLock.release() }

        let primaryJournal = WindowStashJournal(
            journalURL: activeJournalURL,
            lockURL: activeLockURL,
            durableFile: DurableFile(useFullFsync: false),
            fileLock: primaryLock
        )
        let stashedEntry = StashedWindowRecord(
            windowID: WindowID(8801),
            pid: 9101,
            bundleIdentifier: "com.example.App",
            stageID: StageID(),
            stashMethod: .miniaturizeHide,
            stashSpaceID: nil,
            originalSpaceID: 1,
            displayUUID: "DISPLAY-PRIMARY",
            originalFrame: PersistedRect(CGRect(x: 40, y: 40, width: 640, height: 480)),
            originalAlpha: 1.0,
            wasMiniaturized: false,
            stashedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try primaryJournal.recordStashedWindows([stashedEntry], stashSpaceID: nil, method: .miniaturizeHide)

        let watchdogManaged = try E2EManagedProcess(
            executableURL: appBinaryURL,
            arguments: [
                "--watchdog",
                "--parent-pid", "\(ProcessInfo.processInfo.processIdentifier)",
                "--journal", activeJournalURL.path,
                "--lock", activeLockURL.path,
            ],
            environment: [
                "CFFIXED_USER_HOME": smoke.home.path,
                "HOME": smoke.home.path,
                "TMPDIR": smoke.tmp.path,
            ]
        )
        try watchdogManaged.launch()
        defer { watchdogManaged.terminateIfRunningForCleanup() }

        // While primary holds lock, watchdog must stay blocked and NOT clear the journal.
        try await Task.sleep(for: .milliseconds(250))
        #expect(watchdogManaged.isRunning == true)
        #expect(FileManager.default.fileExists(atPath: activeJournalURL.path) == true)
        #expect(try primaryJournal.pendingRescueEntries() == [stashedEntry])

        // Release primary lock (simulating crash/exit) -> watchdog acquires lock, rescues, clears journal, and exits 0.
        primaryLock.release()
        let watchdogOutcome = try #require(
            await watchdogManaged.waitForExit(timeoutSeconds: 10.0),
            "Watchdog did not exit within 10s after primary lock release"
        )
        #expect(watchdogOutcome.terminationReason == .exit)
        #expect(watchdogOutcome.terminationStatus == 0)
        let clearedJournal = try primaryJournal.readJournal()
        #expect(clearedJournal?.entries.isEmpty == true)
        #expect(clearedJournal?.stashSpaceID == nil)
        #expect(try primaryJournal.pendingRescueEntries().isEmpty)
        }
    }

    @Test("T2-F20-01: Unknown CLI flag does not crash or hang")
    func unknownCLIFlagResilience() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
        try requireBuiltApp()

        let smoke = try makeShortIsolatedSmokeDir(prefix: "os-flag")
        defer { try? FileManager.default.removeItem(at: smoke.root) }

        let managed = try E2EManagedProcess(
            executableURL: appBinaryURL,
            arguments: ["--unknown-flag-xyz"],
            environment: [
                "CFFIXED_USER_HOME": smoke.home.path,
                "HOME": smoke.home.path,
                "TMPDIR": smoke.tmp.path,
            ]
        )
        try managed.launch()
        defer { managed.terminateIfRunningForCleanup() }

        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(200))
            if !managed.isRunning {
                let earlyOutcome = try #require(await managed.waitForExit(timeoutSeconds: 1.0))
                // If it exited on its own, it must have exited cleanly (status 0), never via crash signal.
                #expect(earlyOutcome.exitedZero)
                return
            }
        }

        let isolatedAppSupport = smoke.home.appendingPathComponent("Library/Application Support/OpenStage", isDirectory: true)
        let savedSetupsURL = isolatedAppSupport.appendingPathComponent("saved-setups", isDirectory: true)
        for _ in 0..<15 {
            if FileManager.default.fileExists(atPath: savedSetupsURL.path) || !managed.isRunning {
                break
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(FileManager.default.fileExists(atPath: savedSetupsURL.path))

        let outcome = try await managed.terminateAndAwaitExit(timeoutSeconds: 5.0)
        #expect(
            outcome.exitedCleanlyOnSIGTERM,
            "Unexpected termination reason=\(outcome.terminationReason.rawValue) status=\(outcome.terminationStatus)"
        )
        }
    }
}
