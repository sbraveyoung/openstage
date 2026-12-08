@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import Testing

@Suite("M7 Feature #36A — AIStagingSnapshot & @ Mention Resolution")
struct AIStagingSnapshotAndMentionsTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-m7-snap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("AIStagingSnapshotCollector produces deterministic sorted JSON and applies privacy redaction/limits")
    @MainActor
    func snapshotDeterminismAndPrivacy() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let monitor1 = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-1", hardwareSerial: "SN-1", index: 1, isMain: true)
        let monitor2 = M2StageTestFixtures.makeMonitor(displayID: 2, displayUUID: "UUID-2", hardwareSerial: "SN-2", index: 2, isMain: false)
        let winA = M7TestFixtures.makeTrackedWindow(id: 302, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Secret Banking Page", displayStableKey: monitor1.stableKey, displayID: 1)
        let winB = M7TestFixtures.makeTrackedWindow(id: 301, bundleIdentifier: "com.apple.Terminal", appName: "Terminal", title: "Very Long Terminal Title That Exceeds Twenty Characters", displayStableKey: monitor2.stableKey, displayID: 2, isFocused: true)
        let winMin = M7TestFixtures.makeTrackedWindow(id: 303, bundleIdentifier: "com.apple.Notes", appName: "Notes", title: "Scratch", displayStableKey: monitor1.stableKey, displayID: 1, isMinimized: true)

        let harness = M7TestFixtures.makeAIStagingHarness(
            tempDir: tempDir,
            monitors: [monitor2, monitor1],
            initialWindows: [winA, winB, winMin],
            focusedWindowID: winB.windowID
        )
        let s1 = try await harness.stageHarness.manager.createStage(name: "Coding", mode: .bentoBox, primaryDisplayKey: monitor1.stableKey)
        try await harness.stageHarness.manager.moveWindow(winB.windowID, toStageID: s1.id)
        try await harness.stageHarness.manager.moveWindow(winA.windowID, toStageID: s1.id)
        try await harness.stageHarness.manager.moveWindow(winMin.windowID, toStageID: s1.id)
        harness.behaviorRules.setWindowFloating(true, windowID: winA.windowID)

        let snapA = AIStagingSnapshotCollector.capture(
            stageManager: harness.stageHarness.manager,
            windowTracker: harness.stageHarness.windowTracker,
            topologyProvider: harness.stageHarness.topologyProvider,
            presetStore: harness.presetStore,
            behaviorRules: harness.behaviorRules,
            options: AIStagingPrivacyOptions(redactWindowTitles: false, maxWindows: 10, maxTitleLength: 20, includeMinimizedWindows: true),
            now: harness.stageHarness.clock.now
        )
        let snapB = AIStagingSnapshotCollector.capture(
            stageManager: harness.stageHarness.manager,
            windowTracker: harness.stageHarness.windowTracker,
            topologyProvider: harness.stageHarness.topologyProvider,
            presetStore: harness.presetStore,
            behaviorRules: harness.behaviorRules,
            options: AIStagingPrivacyOptions(redactWindowTitles: false, maxWindows: 10, maxTitleLength: 20, includeMinimizedWindows: true),
            now: harness.stageHarness.clock.now
        )

        #expect(try snapA.encodedJSONString() == snapB.encodedJSONString())
        #expect(snapA.displays.map(\.index) == [1, 2])
        #expect(snapA.windows.map(\.windowID) == [winB.windowID, winA.windowID, winMin.windowID])
        #expect(snapA.window(for: winA.windowID)?.isFloating == true)
        #expect((snapA.window(for: winB.windowID)?.title.count ?? 0) <= 20)

        // Redacted titles + exclude minimized windows
        let redacted = AIStagingSnapshotCollector.capture(
            stageManager: harness.stageHarness.manager,
            windowTracker: harness.stageHarness.windowTracker,
            topologyProvider: harness.stageHarness.topologyProvider,
            presetStore: harness.presetStore,
            behaviorRules: harness.behaviorRules,
            options: AIStagingPrivacyOptions(redactWindowTitles: true, maxWindows: 2, maxTitleLength: 50, includeMinimizedWindows: false),
            now: harness.stageHarness.clock.now
        )
        #expect(redacted.windows.count == 2)
        let allRedactedAndVisible = redacted.windows.allSatisfy { $0.title == "[Redacted]" && !$0.isMinimized }
        #expect(allRedactedAndVisible)
    }

    @Test("AIMentionResolver parses and resolves @stage, @app, @window, @display, ambiguity, and autocomplete")
    @MainActor
    func mentionParsingResolutionAndAutocomplete() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let monitor1 = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-1", hardwareSerial: "SN-1", index: 1, isMain: true)
        let w1 = M7TestFixtures.makeTrackedWindow(id: 101, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Docs")
        let w2 = M7TestFixtures.makeTrackedWindow(id: 102, bundleIdentifier: "com.apple.dt.Xcode", appName: "Xcode", title: "Project")
        let w3 = M7TestFixtures.makeTrackedWindow(id: 103, bundleIdentifier: "com.apple.Terminal", appName: "Terminal", title: "Shell")

        let harness = M7TestFixtures.makeAIStagingHarness(
            tempDir: tempDir,
            monitors: [monitor1],
            initialWindows: [w1, w2, w3]
        )
        let workStage = try await harness.stageHarness.manager.createStage(name: "Work Stage", mode: .native)
        _ = try await harness.stageHarness.manager.createStage(name: "Work Notes", mode: .native)
        try await harness.stageHarness.manager.moveWindow(w1.windowID, toStageID: workStage.id)

        let snapshot = harness.aiManager.captureSnapshot()

        // Valid explicit + quoted mentions (email address should not be treated as a mention).
        let prompt = "Move @app:Safari and @window:102 into @stage:\"Work Stage\" on @display:\"Display 1\" (ignore user@example.com)"
        let report = AIMentionResolver.resolveMentions(in: prompt, snapshot: snapshot)
        #expect(!report.hasIssues)
        #expect(report.resolvedEntities.count == 4)
        let hasSafariApp = report.resolvedEntities.contains { $0.kind == .app && $0.bundleIdentifier == "com.apple.Safari" }
        let hasWindow102 = report.resolvedEntities.contains { $0.kind == .window && $0.windowID == WindowID(102) }
        let hasWorkStage = report.resolvedEntities.contains { $0.kind == .stage && $0.stageID == workStage.id }
        let hasPrimaryDisplay = report.resolvedEntities.contains { $0.kind == .display && $0.displayKey == monitor1.stableKey }
        #expect(hasSafariApp)
        #expect(hasWindow102)
        #expect(hasWorkStage)
        #expect(hasPrimaryDisplay)

        // Ambiguous + missing mention detection
        let issuePrompt = "Organize @Work and @NonExistentApp"
        let issueReport = AIMentionResolver.resolveMentions(in: issuePrompt, snapshot: snapshot)
        #expect(issueReport.hasIssues)
        #expect(issueReport.ambiguousMentions.count == 1)
        #expect(issueReport.unresolvedMentions.count == 1)

        // Autocomplete suggestions for partial `@app:Saf`
        let typing = "Focus @app:Saf"
        let auto = AIMentionResolver.autocompleteSuggestions(
            for: typing,
            cursorUTF16Offset: typing.utf16.count,
            in: snapshot
        )
        #expect(auto.activeTokenRange != nil)
        #expect(auto.suggestions.count == 1)
        #expect(auto.suggestions.first?.kind == .app)
        #expect(auto.suggestions.first?.insertText == "@app:Safari")
    }

    @Test("AIMentionResolver strips trailing punctuation, handles mid-surrogate UTF-16 offsets, and stops autocomplete after closed quotes")
    @MainActor
    func mentionTrailingPunctuationUTF16AndClosedQuotes() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let monitor1 = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-1", hardwareSerial: "SN-1", index: 1, isMain: true)
        let w1 = M7TestFixtures.makeTrackedWindow(id: 201, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Docs")
        let harness = M7TestFixtures.makeAIStagingHarness(tempDir: tempDir, monitors: [monitor1], initialWindows: [w1])
        let workStage = try await harness.stageHarness.manager.createStage(name: "Work", mode: .native)
        let spaceStage = try await harness.stageHarness.manager.createStage(name: "Work Stage", mode: .native)
        let dottedStage = try await harness.stageHarness.manager.createStage(name: "My Stage.", mode: .native)

        let snapshot = harness.aiManager.captureSnapshot()

        // 1. Trailing sentence punctuation trimmed while preserving interior bundle dots and quoted trailing dots
        let sentence = "Move @app:com.apple.Safari. to @Work. Check @\"My Stage.\" and @Work: also @Work…"
        let tokens = AIMentionResolver.parseTokens(in: sentence)
        #expect(tokens.map(\.query) == ["com.apple.Safari", "Work", "My Stage.", "Work", "Work"])

        let report = AIMentionResolver.resolveMentions(in: "Move @Safari to @Work.", snapshot: snapshot)
        #expect(!report.hasIssues)
        let hasTrimmedSafari = report.resolvedEntities.contains { $0.kind == .app && $0.bundleIdentifier == "com.apple.Safari" }
        let hasTrimmedWork = report.resolvedEntities.contains { $0.kind == .stage && $0.stageID == workStage.id }
        #expect(hasTrimmedSafari)
        #expect(hasTrimmedWork)

        let quotedReport = AIMentionResolver.resolveMentions(in: "Focus @\"My Stage.\"", snapshot: snapshot)
        #expect(!quotedReport.hasIssues)
        let hasDottedStage = quotedReport.resolvedEntities.contains { $0.stageID == dottedStage.id }
        #expect(hasDottedStage)

        // 2. Mid-surrogate UTF-16 offset must clamp backward rather than jump to endIndex
        let emojiPrompt = "🚀 @Work"
        let atZero = AIMentionResolver.autocompleteSuggestions(for: emojiPrompt, cursorUTF16Offset: 0, in: snapshot)
        #expect(atZero.activeTokenRange == nil)
        #expect(atZero.suggestions.isEmpty)

        let midSurrogate = AIMentionResolver.autocompleteSuggestions(for: emojiPrompt, cursorUTF16Offset: 1, in: snapshot)
        #expect(midSurrogate.activeTokenRange == nil)
        #expect(midSurrogate.suggestions.isEmpty)

        let afterWord = AIMentionResolver.autocompleteSuggestions(for: emojiPrompt, cursorUTF16Offset: emojiPrompt.utf16.count, in: snapshot)
        #expect(afterWord.activeTokenRange != nil)
        #expect(!afterWord.suggestions.isEmpty)

        // 3. Closed quoted mentions stop autocomplete while unclosed quotes keep suggesting
        let closedPlain = "@\"Work Stage\" please organize"
        let closedPlainAuto = AIMentionResolver.autocompleteSuggestions(for: closedPlain, cursorUTF16Offset: closedPlain.utf16.count, in: snapshot)
        #expect(closedPlainAuto.activeTokenRange == nil)
        #expect(closedPlainAuto.suggestions.isEmpty)

        let closedPrefixed = "@stage:\"Work Stage\""
        let closedPrefixedAuto = AIMentionResolver.autocompleteSuggestions(for: closedPrefixed, cursorUTF16Offset: closedPrefixed.utf16.count, in: snapshot)
        #expect(closedPrefixedAuto.activeTokenRange == nil)
        #expect(closedPrefixedAuto.suggestions.isEmpty)

        let unclosedPrefixed = "@stage:\"Work "
        let unclosedAuto = AIMentionResolver.autocompleteSuggestions(for: unclosedPrefixed, cursorUTF16Offset: unclosedPrefixed.utf16.count, in: snapshot)
        #expect(unclosedAuto.activeTokenRange != nil)
        #expect(unclosedAuto.suggestions.contains(where: { $0.entity.stageID == spaceStage.id }))
    }
}
