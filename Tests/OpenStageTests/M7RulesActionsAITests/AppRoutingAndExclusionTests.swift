@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
import Foundation
import os
import Testing

@Suite("M7 Feature #34 — App Routing Rules & Exclusions")
struct AppRoutingAndExclusionTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-m7-rules-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("AppRoutingRuleStore persists atomically, interoperates with AppRoutingRulesRecord, and quarantines corrupt JSON")
    func persistenceCompatibilityAndQuarantine() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let paths = AppSupportPaths(rootURL: tempDir)
        let durable = DurableFile(useFullFsync: false)
        let stageID = StageID()

        let store = AppRoutingRuleStore(paths: paths, durableFile: durable)
        try store.upsertRule(
            AppRoutingRule(
                bundleIdentifier: "com.apple.dt.Xcode",
                titleRegex: "OpenStage.*",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                priority: 10,
                targetStageID: stageID,
                targetStageName: "Coding",
                preferredMode: .bentoBox,
                preferredDisplayKey: "0610:0001:SN-PRIMARY"
            )
        )
        try store.setPopupBundleIDs([" com.raycast.macos ", "COM.APPLE.SPOTLIGHT"])
        try store.setStageExcludedBundleIDs(["com.apple.systemuiserver"])
        try store.setTileIgnoredBundleIDs(["com.apple.calculator"])

        // Reload via new AppRoutingRuleStore instance.
        let reloaded = AppRoutingRuleStore(paths: paths, durableFile: durable)
        let loadOutcome = try reloaded.load()
        guard case let .loaded(doc) = loadOutcome else {
            Issue.record("Expected .loaded outcome")
            return
        }
        #expect(doc.routingRules.count == 1)
        #expect(doc.routingRules[0].priority == 10)
        #expect(doc.routingRules[0].role == "AXWindow")
        #expect(reloaded.popupBundleIDs() == ["com.apple.spotlight", "com.raycast.macos"])

        // Verify wire-compatibility with PersistenceRecords.AppRoutingRulesRecord.
        let rawRecordOutcome = try durable.readMigratableOrQuarantineWithOutcome(
            AppRoutingRulesRecord.self,
            from: paths.appRoutingRulesURL
        )
        guard case let .loaded(compatRecord) = rawRecordOutcome else {
            Issue.record("Expected AppRoutingRulesRecord to decode from app-routing-rules.json")
            return
        }
        #expect(compatRecord.routingRules.count == 1)
        #expect(compatRecord.routingRules[0].bundleIdentifier == "com.apple.dt.xcode")
        #expect(compatRecord.popupBundleIDs == ["com.apple.spotlight", "com.raycast.macos"])

        // Corrupt JSON should quarantine cleanly and reset store.
        try Data("{not valid json".utf8).write(to: paths.appRoutingRulesURL)
        let corruptOutcome = try reloaded.load()
        guard case let .quarantined(quarantineURL, _) = corruptOutcome else {
            Issue.record("Expected .quarantined outcome for corrupt file")
            return
        }
        #expect(FileManager.default.fileExists(atPath: quarantineURL.path))
        #expect(reloaded.allRules().isEmpty)

        // Unsupported future schema version throws SchemaError.unsupportedFutureVersion.
        let futureJSON = """
        {
          "schemaVersion": 999,
          "updatedAt": "2026-01-01T00:00:00Z",
          "routingRules": [],
          "popupBundleIDs": [],
          "stageExcludedBundleIDs": [],
          "tileIgnoredBundleIDs": [],
          "floatingBundleIDs": [],
          "centeredBundleIDs": []
        }
        """
        try Data(futureJSON.utf8).write(to: paths.appRoutingRulesURL)
        #expect(throws: SchemaError.unsupportedFutureVersion(found: 999, maxSupported: 1)) {
            try reloaded.load()
        }
    }

    @Test("AppRoutingRuleStore validates empty bundleID, invalid regex, and missing destination")
    func validationRejectsInvalidRules() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AppRoutingRuleStore(paths: AppSupportPaths(rootURL: tempDir), durableFile: DurableFile(useFullFsync: false))

        #expect(throws: AppRoutingRuleError.emptyBundleIdentifier) {
            try store.upsertRule(AppRoutingRule(bundleIdentifier: "   ", targetStageName: "Work"))
        }

        #expect {
            try store.upsertRule(AppRoutingRule(bundleIdentifier: "com.apple.Safari", titleRegex: "[unclosed", targetStageName: "Web"))
        } throws: { error in
            if case .invalidTitleRegex = error as? AppRoutingRuleError { return true }
            return false
        }

        #expect(throws: AppRoutingRuleError.missingRoutingDestination) {
            try store.upsertRule(AppRoutingRule(bundleIdentifier: "com.apple.Safari"))
        }
    }

    @Test("Rule matching ranks by priority, specificity, and index while respecting enabled state and Stage name fallback")
    func matchingPrecedenceAndStageResolution() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AppRoutingRuleStore(paths: AppSupportPaths(rootURL: tempDir), durableFile: DurableFile(useFullFsync: false))
        let webStage = Stage(name: "Web", mode: .native)
        let docsStage = Stage(name: "Docs", mode: .bentoBox)
        let priorityStage = Stage(name: "Focus", mode: .tabbedLayout)
        let stages = [webStage, docsStage, priorityStage]

        let wildcardRule = AppRoutingRule(
            bundleIdentifier: "*",
            titleRegex: "Documentation",
            priority: 0,
            targetStageID: docsStage.id
        )
        let safariBaseRule = AppRoutingRule(
            bundleIdentifier: "com.apple.Safari",
            priority: 0,
            targetStageName: "web"
        )
        let safariDocsSpecificRule = AppRoutingRule(
            bundleIdentifier: "com.apple.Safari",
            titleRegex: "Documentation",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            priority: 0,
            targetStageID: docsStage.id,
            preferredMode: .bentoBox
        )
        let disabledHigherPriority = AppRoutingRule(
            bundleIdentifier: "com.apple.Safari",
            priority: 100,
            targetStageID: priorityStage.id,
            isEnabled: false
        )

        try store.upsertRule(wildcardRule, persist: false)
        try store.upsertRule(safariBaseRule, persist: false)
        try store.upsertRule(safariDocsSpecificRule, persist: false)
        try store.upsertRule(disabledHigherPriority, persist: false)

        let docsWindow = M7TestFixtures.makeTrackedWindow(
            id: 11,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Swift Documentation",
            role: "AXWindow",
            subrole: "AXStandardWindow"
        )
        let decision1 = store.match(trackedWindow: docsWindow, stages: stages)
        #expect(decision1?.rule.id == safariDocsSpecificRule.id)
        #expect(decision1?.resolvedStageID == docsStage.id)
        #expect(decision1?.preferredMode == .bentoBox)

        // Enabling the higher-priority rule makes priority beat higher specificity.
        try store.setRuleEnabled(true, forRuleID: disabledHigherPriority.id, persist: false)
        let decision2 = store.match(trackedWindow: docsWindow, stages: stages)
        #expect(decision2?.rule.id == disabledHigherPriority.id)
        #expect(decision2?.resolvedStageID == priorityStage.id)

        // Non-matching app still matches wildcard title rule.
        let previewDoc = M7TestFixtures.makeTrackedWindow(
            id: 12,
            bundleIdentifier: "com.apple.Preview",
            appName: "Preview",
            title: "Architecture Documentation.pdf"
        )
        let decision3 = store.match(trackedWindow: previewDoc, stages: stages)
        #expect(decision3?.rule.id == wildcardRule.id)
        #expect(decision3?.resolvedStageID == docsStage.id)
    }

    @Test("PopupApps, StageExcludedApps, TileIgnoredApps integrate with WindowBehaviorRules and StageManager")
    @MainActor
    func exclusionsSyncBehaviorRulesAndStageManager() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let harness = M2StageTestFixtures.makeStageHarness(tempDir: tempDir)
        let defaultStage = try await harness.manager.createStage(name: "Main", mode: .native)
        let codingStage = try await harness.manager.createStage(name: "Coding", mode: .bentoBox)
        try await harness.manager.switchToStage(defaultStage.id, reason: .userAction)

        let behaviorRules = WindowBehaviorRules()
        let ruleStore = AppRoutingRuleStore(
            paths: harness.paths,
            durableFile: DurableFile(useFullFsync: false),
            behaviorRules: behaviorRules
        )
        let popupApps = PopupApps(ruleStore: ruleStore)
        let stageExcluded = StageExcludedApps(ruleStore: ruleStore)
        let tileIgnored = TileIgnoredApps(ruleStore: ruleStore)

        try popupApps.add(bundleIdentifier: " com.raycast.macos ")
        try stageExcluded.add(bundleIdentifier: "com.apple.systemuiserver")
        try tileIgnored.add(bundleIdentifier: "com.apple.calculator")
        try ruleStore.upsertRule(
            AppRoutingRule(
                bundleIdentifier: "com.apple.dt.Xcode",
                targetStageID: codingStage.id
            )
        )

        let policy = RuleBackedStageWindowPolicy(
            ruleStore: ruleStore,
            popupApps: popupApps,
            stageExcludedApps: stageExcluded
        )

        let raycastWin = M7TestFixtures.makeTrackedWindow(
            id: 201,
            bundleIdentifier: "com.raycast.macos",
            appName: "Raycast",
            title: "Raycast"
        )
        let sysUIWin = M7TestFixtures.makeTrackedWindow(
            id: 202,
            bundleIdentifier: "com.apple.systemuiserver",
            appName: "SystemUIServer",
            title: "Menu"
        )
        let calcWin = M7TestFixtures.makeTrackedWindow(
            id: 203,
            bundleIdentifier: "com.apple.calculator",
            appName: "Calculator",
            title: "Calculator"
        )
        let xcodeWin = M7TestFixtures.makeTrackedWindow(
            id: 204,
            bundleIdentifier: "com.apple.dt.Xcode",
            appName: "Xcode",
            title: "OpenStage.swift"
        )

        // StageWindowPolicyProviding contract
        #expect(policy.shouldManageWindow(raycastWin) == false)
        #expect(policy.shouldManageWindow(sysUIWin) == false)
        #expect(policy.shouldManageWindow(calcWin) == true)
        #expect(policy.shouldManageWindow(xcodeWin) == true)
        #expect(policy.preferredStageTarget(for: xcodeWin, stages: harness.manager.stages) == codingStage.id)

        // WindowBehaviorRules automatic sync
        #expect(behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: raycastWin), stageMode: .native).disposition == .exclude)
        #expect(behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: sysUIWin), stageMode: .native).disposition == .exclude)
        #expect(behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: calcWin), stageMode: .native).disposition == .ignoreTile)
        #expect(behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: xcodeWin), stageMode: .native).disposition == .tile)

        // Real StageManager integration using RuleBackedStageWindowPolicy
        let clock = harness.clock
        let wiredManager = StageManager(
            stageStore: harness.stageStore,
            windowStash: harness.windowStash,
            spaceBridge: harness.spaceBridge,
            nativeSpaceCoordinator: harness.nativeSpaceCoordinator,
            desktopExposure: harness.desktopExposure,
            topologyProvider: harness.topologyProvider,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            policy: policy,
            stashJournal: harness.stashJournal,
            now: { clock.now }
        )
        try await wiredManager.bootstrap()

        harness.windowTracker.emit(.windowAdded(raycastWin))
        harness.windowTracker.emit(.windowAdded(sysUIWin))
        harness.windowTracker.emit(.windowAdded(calcWin))
        harness.windowTracker.emit(.windowAdded(xcodeWin))
        await wiredManager.waitForPendingTrackerEvents()

        #expect(wiredManager.stageContaining(windowID: raycastWin.windowID) == nil)
        #expect(wiredManager.stageContaining(windowID: sysUIWin.windowID) == nil)
        #expect(wiredManager.stageContaining(windowID: calcWin.windowID)?.id == defaultStage.id)
        #expect(wiredManager.stageContaining(windowID: xcodeWin.windowID)?.id == codingStage.id)
    }

    @Test("Concurrent AppRoutingRuleStore reads and mutations do not corrupt state")
    func concurrentAccessSafety() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AppRoutingRuleStore(paths: AppSupportPaths(rootURL: tempDir), durableFile: DurableFile(useFullFsync: false))
        let stage = Stage(name: "Work")

        try await withThrowingTaskGroup(of: Void.self) { group in
            for idx in 0..<20 {
                group.addTask {
                    try store.upsertRule(
                        AppRoutingRule(
                            bundleIdentifier: "com.example.app\(idx)",
                            priority: idx,
                            targetStageID: stage.id
                        ),
                        persist: true
                    )
                }
                group.addTask {
                    let candidate = AppRoutingMatchCandidate(bundleIdentifier: "com.example.app\(idx)", title: "Window \(idx)")
                    _ = store.match(candidate: candidate, stages: [stage])
                }
            }
            try await group.waitForAll()
        }

        #expect(store.allRules().count == 20)
    }

    @Test("Concurrent add and remove on ruleStore-backed exclusion stores lose zero updates")
    func concurrentExclusionAddRemoveRuleStoreBacked() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let paths = AppSupportPaths(rootURL: tempDir)
        let behaviorRules = WindowBehaviorRules()
        let store = AppRoutingRuleStore(
            paths: paths,
            durableFile: DurableFile(useFullFsync: false),
            behaviorRules: behaviorRules
        )
        let popup = PopupApps(ruleStore: store)
        let excluded = StageExcludedApps(ruleStore: store)
        let tileIgnored = TileIgnoredApps(ruleStore: store)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<25 {
                group.addTask { try popup.add(bundleIdentifier: "com.test.popup.\(i)", persist: false) }
                group.addTask { try excluded.add(bundleIdentifier: "com.test.excluded.\(i)", persist: false) }
                group.addTask { try tileIgnored.add(bundleIdentifier: "com.test.tile.\(i)", persist: false) }
            }
            try await group.waitForAll()
        }

        let expectedPopups = (0..<25).map { "com.test.popup.\($0)" }.sorted()
        let expectedExcluded = (0..<25).map { "com.test.excluded.\($0)" }.sorted()
        let expectedTile = (0..<25).map { "com.test.tile.\($0)" }.sorted()

        #expect(popup.allBundleIDs() == expectedPopups)
        #expect(excluded.allBundleIDs() == expectedExcluded)
        #expect(tileIgnored.allBundleIDs() == expectedTile)

        // Concurrently remove even entries while adding persisted new entries.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<25 where i.isMultiple(of: 2) {
                group.addTask { try popup.remove(bundleIdentifier: "com.test.popup.\(i)", persist: true) }
                group.addTask { try excluded.remove(bundleIdentifier: "com.test.excluded.\(i)", persist: true) }
                group.addTask { try tileIgnored.remove(bundleIdentifier: "com.test.tile.\(i)", persist: true) }
            }
            for i in 25..<30 {
                group.addTask { try popup.add(bundleIdentifier: "com.test.popup.\(i)", persist: true) }
                group.addTask { try excluded.add(bundleIdentifier: "com.test.excluded.\(i)", persist: true) }
                group.addTask { try tileIgnored.add(bundleIdentifier: "com.test.tile.\(i)", persist: true) }
            }
            try await group.waitForAll()
        }

        let remainingOdd = (0..<25).filter { !$0.isMultiple(of: 2) }
        let finalExpectedPopups = (remainingOdd + Array(25..<30)).map { "com.test.popup.\($0)" }.sorted()
        let finalExpectedExcluded = (remainingOdd + Array(25..<30)).map { "com.test.excluded.\($0)" }.sorted()
        let finalExpectedTile = (remainingOdd + Array(25..<30)).map { "com.test.tile.\($0)" }.sorted()

        #expect(popup.allBundleIDs() == finalExpectedPopups)
        #expect(excluded.allBundleIDs() == finalExpectedExcluded)
        #expect(tileIgnored.allBundleIDs() == finalExpectedTile)

        let reloaded = AppRoutingRuleStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        guard case .loaded = try reloaded.load() else {
            Issue.record("Expected .loaded after concurrent persisted updates")
            return
        }
        #expect(reloaded.popupBundleIDs() == finalExpectedPopups)
        #expect(reloaded.stageExcludedBundleIDs() == finalExpectedExcluded)
        #expect(reloaded.tileIgnoredBundleIDs() == finalExpectedTile)

        let calcWin = M7TestFixtures.makeTrackedWindow(id: 88, bundleIdentifier: "com.test.tile.27", appName: "Tile27", title: "W")
        #expect(behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: calcWin), stageMode: .native).disposition == .ignoreTile)
    }

    @Test("Concurrent add and remove on standalone exclusion stores lose zero updates and keep ordered snapshots")
    func concurrentExclusionAddRemoveStandalone() async throws {
        let lastPopupSnapshot = OSAllocatedUnfairLock<[String]>(initialState: [])
        let popup = PopupApps(onChange: { list in lastPopupSnapshot.withLock { $0 = list } })
        let excluded = StageExcludedApps()
        let tileIgnored = TileIgnoredApps()

        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<25 {
                group.addTask { try popup.add(bundleIdentifier: "com.standalone.popup.\(i)", persist: false) }
                group.addTask { try excluded.add(bundleIdentifier: "com.standalone.excluded.\(i)", persist: false) }
                group.addTask { try tileIgnored.add(bundleIdentifier: "com.standalone.tile.\(i)", persist: false) }
            }
            try await group.waitForAll()
        }

        let expectedPopups = (0..<25).map { "com.standalone.popup.\($0)" }.sorted()
        #expect(popup.allBundleIDs() == expectedPopups)
        #expect(lastPopupSnapshot.withLock { $0 } == expectedPopups)
        #expect(excluded.allBundleIDs().count == 25)
        #expect(tileIgnored.allBundleIDs().count == 25)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<10 {
                group.addTask { try popup.remove(bundleIdentifier: "com.standalone.popup.\(i)", persist: false) }
                group.addTask { try excluded.remove(bundleIdentifier: "com.standalone.excluded.\(i)", persist: false) }
                group.addTask { try tileIgnored.remove(bundleIdentifier: "com.standalone.tile.\(i)", persist: false) }
            }
            try await group.waitForAll()
        }

        let afterRemovalPopups = (10..<25).map { "com.standalone.popup.\($0)" }.sorted()
        #expect(popup.allBundleIDs() == afterRemovalPopups)
        #expect(lastPopupSnapshot.withLock { $0 } == afterRemovalPopups)
        #expect(excluded.allBundleIDs().count == 15)
        #expect(tileIgnored.allBundleIDs().count == 15)
    }
}
