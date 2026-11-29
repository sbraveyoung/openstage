@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import Testing

@Suite("M5 Switcher FuzzyMatcher, Grouping & Sorting Models")
struct SwitcherFuzzyMatcherAndModelsTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage_m5_switcher_models_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("FuzzyMatcher handles empty queries, diacritics, camelCase/word boundaries, consecutive runs, and matchedIndices")
    func fuzzyMatcherScoringAndIndices() throws {
        // Empty / whitespace matches everything with score 0
        let empty = try #require(FuzzyMatcher.match(query: "   ", candidate: "Safari"))
        #expect(empty.score == 0)
        #expect(empty.matchedIndices.isEmpty)

        // Diacritic and case insensitivity
        let cafe = try #require(FuzzyMatcher.match(query: "cafe", candidate: "Café Notes"))
        #expect(cafe.matchedIndices == [0, 1, 2, 3])

        // Prefix + consecutive match outscores sparse/mid-string match
        let exactPrefix = try #require(FuzzyMatcher.match(query: "saf", candidate: "Safari"))
        let midString = try #require(FuzzyMatcher.match(query: "saf", candidate: "My Safari Browser"))
        #expect(exactPrefix.score > midString.score)
        #expect(exactPrefix.matchedIndices == [0, 1, 2])
        #expect(midString.matchedIndices == [3, 4, 5])

        // camelCase word boundary wins over earlier lowercase occurrence
        let camel = try #require(FuzzyMatcher.match(query: "os", candidate: "OpenStage"))
        #expect(camel.matchedIndices == [0, 4])

        // Non-subsequence returns nil
        #expect(FuzzyMatcher.match(query: "xyz", candidate: "Safari") == nil)

        // AttributedString highlight helper constructs non-empty attributed output
        let highlighted = FuzzyMatcher.highlightedAttributedString("OpenStage", matchedIndices: camel.matchedIndices)
        #expect(String(highlighted.characters) == "OpenStage")
    }

    @Test("FuzzyMatcher multi-field ranking scores appName, title, stageName, and combined queries")
    func multiFieldRanking() throws {
        let appMatch = try #require(
            FuzzyMatcher.bestMatch(
                query: "xcode",
                appName: "Xcode",
                title: "WindowController.swift",
                stageName: "Coding"
            )
        )
        let titleOnlyMatch = try #require(
            FuzzyMatcher.bestMatch(
                query: "xcode",
                appName: "Notes",
                title: "xcode checklist",
                stageName: "Planning"
            )
        )
        #expect(appMatch.score > titleOnlyMatch.score)
        #expect(appMatch.appMatchedIndices == [0, 1, 2, 3, 4])
        #expect(titleOnlyMatch.titleMatchedIndices == [0, 1, 2, 3, 4])

        // Cross-field combined match ("Terminal Build")
        let combined = try #require(
            FuzzyMatcher.bestMatch(
                query: "ter build",
                appName: "Terminal",
                title: "Build Logs",
                stageName: "Dev"
            )
        )
        #expect(!combined.appMatchedIndices.isEmpty)
        #expect(!combined.titleMatchedIndices.isEmpty)
    }

    @Test("SwitcherController groups byStage vs ungrouped and sorts by mru, stageOrder, appName, and windowTitle")
    @MainActor
    func groupingAndSortOrders() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(
            id: 101,
            pid: 10,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Zebra Docs",
            isFocused: true
        )
        let w2 = M2StageTestFixtures.makeTrackedWindow(
            id: 102,
            pid: 20,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Alpha Shell"
        )
        let w3 = M2StageTestFixtures.makeTrackedWindow(
            id: 103,
            pid: 30,
            bundleIdentifier: "com.apple.Notes",
            appName: "Notes",
            title: "Beta Memo"
        )

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            initialWindows: [w1, w2, w3],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()
        let stage1 = try #require(harness.manager.stages.first)
        let stage2 = try await harness.manager.createStage(name: "Research")
        try await harness.manager.moveWindow(w3.windowID, toStageID: stage2.id)

        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(controller.show(scope: .allWindows))
        #expect(controller.groupingMode == .byStage)
        #expect(controller.groups.count == 2)
        #expect(controller.groups[0].stageID == stage1.id)
        #expect(controller.groups[0].isActiveStage == true)
        #expect(controller.groups[1].stageID == stage2.id)

        // Switch to ungrouped + sort by appName -> Notes, Safari, Terminal
        controller.setGroupingMode(.ungrouped)
        controller.setSortOrder(.appName)
        #expect(controller.groups.count == 1)
        #expect(controller.flattenedItems.map(\.appName) == ["Notes", "Safari", "Terminal"])

        // Sort by windowTitle -> Alpha Shell, Beta Memo, Zebra Docs
        controller.setSortOrder(.windowTitle)
        #expect(controller.flattenedItems.map(\.title) == ["Alpha Shell", "Beta Memo", "Zebra Docs"])

        // Sort by stageOrder -> Stage 1 items first, then Research (w3)
        controller.setSortOrder(.stageOrder)
        #expect(controller.flattenedItems.last?.windowID == w3.windowID)
    }

    @Test("FuzzyMatcher titleMatchedIndices align 1:1 with trimmed SwitcherWindowItem.displayTitle")
    @MainActor
    func titleMatchedIndicesAlignWithTrimmedDisplayTitle() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(
            id: 201,
            pid: 10,
            bundleIdentifier: "com.apple.Preview",
            appName: "Preview",
            title: "   Document.pdf  ",
            isFocused: true
        )
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            initialWindows: [w1],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()

        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(controller.show(scope: .allWindows, interactive: true))
        controller.setSearchQuery("Doc")
        let item = try #require(controller.flattenedItems.first)
        #expect(item.displayTitle == "Document.pdf")
        #expect(item.matchedTitleIndices == [0, 1, 2])
    }
}
