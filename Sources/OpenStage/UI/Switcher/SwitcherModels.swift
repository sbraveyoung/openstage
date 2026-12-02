import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation
import SwiftUI

// Bridge `WindowThumbnailProvider` (OpenStageSystem) to `StagesBarThumbnailProviding` (OpenStageUI).
extension WindowThumbnailProvider: StagesBarThumbnailProviding {
    public func thumbnail(for windowID: WindowID, maxSize: CGSize) async -> CGImage? {
        await captureThumbnail(windowID: windowID, maxSize: maxSize)
    }
}

/// Result returned by `FuzzyMatcher.match(query:candidate:)`.
public struct FuzzyMatchResult: Sendable, Equatable {
    public let score: Int
    public let matchedIndices: [Int]

    public init(score: Int, matchedIndices: [Int]) {
        self.score = score
        self.matchedIndices = matchedIndices
    }
}

/// Multi-field match result across window title, app name, and stage name.
public struct SwitcherFieldMatch: Sendable, Equatable {
    public let score: Int
    public let titleMatchedIndices: [Int]
    public let appMatchedIndices: [Int]

    public init(score: Int, titleMatchedIndices: [Int], appMatchedIndices: [Int]) {
        self.score = score
        self.titleMatchedIndices = titleMatchedIndices
        self.appMatchedIndices = appMatchedIndices
    }
}

/// Case-insensitive and diacritic-insensitive subsequence fuzzy matcher with prefix,
/// word-boundary, camelCase, consecutive-run, and gap/length scoring.
public enum FuzzyMatcher: Sendable {
    private static let separators: Set<Character> = [" ", "-", "_", "/", ".", ":", "(", ")", "[", "]"]

    public static func match(query: String, candidate: String) -> FuzzyMatchResult? {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            return FuzzyMatchResult(score: 0, matchedIndices: [])
        }

        let candidateChars = Array(candidate)
        let queryChars = Array(trimmedQuery)
        guard !candidateChars.isEmpty, queryChars.count <= candidateChars.count else {
            return nil
        }

        let foldedCandidate = candidateChars.map(foldCharacter)
        let foldedQuery = queryChars.map(foldCharacter)

        // Precompute word boundary flags for each candidate character index.
        var isBoundary = [Bool](repeating: false, count: candidateChars.count)
        for idx in candidateChars.indices {
            if idx == 0 {
                isBoundary[idx] = true
            } else {
                let prev = candidateChars[idx - 1]
                let curr = candidateChars[idx]
                if separators.contains(prev) || (prev.isLowercase && curr.isUppercase) {
                    isBoundary[idx] = true
                }
            }
        }

        let qCount = queryChars.count
        let cCount = candidateChars.count

        // Quick subsequence feasibility check before DP.
        var scanQ = 0
        for ci in 0..<cCount where scanQ < qCount {
            if foldedCandidate[ci] == foldedQuery[scanQ] {
                scanQ += 1
            }
        }
        guard scanQ == qCount else {
            return nil
        }

        // DP over (qi, ci): tracks best score, consecutive run length, and backpointer.
        struct DPCell {
            var score: Int
            var runLength: Int
            var prevIndex: Int
        }

        let negInf = Int.min / 4
        var dp = Array(
            repeating: Array(repeating: DPCell(score: negInf, runLength: 0, prevIndex: -1), count: cCount),
            count: qCount
        )

        // Base row (qi == 0)
        for ci in 0..<cCount where foldedCandidate[ci] == foldedQuery[0] {
            var s = 10
            if ci == 0 { s += 25 }
            if isBoundary[ci] { s += 20 }
            if candidateChars[ci] == queryChars[0] { s += 3 }
            s -= ci // Slight preference for earlier first match
            dp[0][ci] = DPCell(score: s, runLength: 1, prevIndex: -1)
        }

        if qCount > 1 {
            for qi in 1..<qCount {
                for ci in qi..<cCount where foldedCandidate[ci] == foldedQuery[qi] {
                    var bestScore = negInf
                    var bestRun = 1
                    var bestPrev = -1

                    for prevCi in (qi - 1)..<ci {
                        let prevCell = dp[qi - 1][prevCi]
                        guard prevCell.score > negInf / 2 else { continue }

                        let isConsecutive = (prevCi == ci - 1)
                        let run = isConsecutive ? (prevCell.runLength + 1) : 1
                        let gap = ci - prevCi - 1

                        var stepScore = 10
                        if isBoundary[ci] { stepScore += 20 }
                        if isConsecutive { stepScore += 15 * run }
                        if candidateChars[ci] == queryChars[qi] { stepScore += 3 }
                        stepScore -= 2 * gap

                        let candidateTotal = prevCell.score + stepScore
                        if candidateTotal > bestScore {
                            bestScore = candidateTotal
                            bestRun = run
                            bestPrev = prevCi
                        }
                    }

                    if bestPrev >= 0 {
                        dp[qi][ci] = DPCell(score: bestScore, runLength: bestRun, prevIndex: bestPrev)
                    }
                }
            }
        }

        // Pick best ending index in final row.
        var bestEndIdx = -1
        var bestFinalScore = negInf
        let lengthPenalty = cCount / 8
        for ci in (qCount - 1)..<cCount {
            let cell = dp[qCount - 1][ci]
            guard cell.score > negInf / 2 else { continue }
            let adjusted = cell.score - lengthPenalty
            if adjusted > bestFinalScore {
                bestFinalScore = adjusted
                bestEndIdx = ci
            }
        }

        guard bestEndIdx >= 0 else { return nil }

        // Reconstruct matched indices.
        var indices = [Int](repeating: 0, count: qCount)
        var cursor = bestEndIdx
        for qi in stride(from: qCount - 1, through: 0, by: -1) {
            indices[qi] = cursor
            cursor = dp[qi][cursor].prevIndex
        }

        return FuzzyMatchResult(score: bestFinalScore, matchedIndices: indices)
    }

    /// Evaluates a search query across `appName`, `title`, and `stageName` and returns the strongest score
    /// along with highlight character indices for `title` and `appName`.
    public static func bestMatch(
        query: String,
        appName: String?,
        title: String,
        stageName: String?
    ) -> SwitcherFieldMatch? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return SwitcherFieldMatch(score: 0, titleMatchedIndices: [], appMatchedIndices: [])
        }

        let appMatch = appName.flatMap { match(query: trimmed, candidate: $0) }
        let titleMatch = match(query: trimmed, candidate: title)
        let stageMatch = stageName.flatMap { match(query: trimmed, candidate: $0) }

        var bestScore: Int?
        var titleIndices: [Int] = []
        var appIndices: [Int] = []

        if let appMatch {
            bestScore = appMatch.score + 12
            appIndices = appMatch.matchedIndices
        }

        if let titleMatch {
            if let current = bestScore {
                if titleMatch.score > current {
                    bestScore = titleMatch.score
                }
            } else {
                bestScore = titleMatch.score
            }
            titleIndices = titleMatch.matchedIndices
        }

        if let stageMatch {
            let stageScore = stageMatch.score + 4
            if let current = bestScore {
                if stageScore > current {
                    bestScore = stageScore
                }
            } else {
                bestScore = stageScore
            }
        }

        // Cross-field combined match ("AppName Title") for queries spanning app + window title.
        if let appName, !appName.isEmpty, !title.isEmpty {
            let combined = "\(appName) \(title)"
            if let combinedMatch = match(query: trimmed, candidate: combined) {
                let appCount = appName.count
                let combinedScore = combinedMatch.score - 4
                let splitApp = combinedMatch.matchedIndices.filter { $0 < appCount }
                let splitTitle = combinedMatch.matchedIndices
                    .filter { $0 > appCount }
                    .map { $0 - (appCount + 1) }

                if bestScore == nil || combinedScore > bestScore! {
                    bestScore = combinedScore
                    if appIndices.isEmpty { appIndices = splitApp }
                    if titleIndices.isEmpty { titleIndices = splitTitle }
                }
            }
        }

        guard let finalScore = bestScore else {
            return nil
        }

        return SwitcherFieldMatch(
            score: finalScore,
            titleMatchedIndices: titleIndices,
            appMatchedIndices: appIndices
        )
    }

    /// Builds an `AttributedString` emphasizing matched character indices for Switcher rows/cards.
    public static func highlightedAttributedString(
        _ text: String,
        matchedIndices: [Int],
        highlightColor: Color = ObsidianTheme.primaryAccent(for: .dark)
    ) -> AttributedString {
        var result = AttributedString(text)
        guard !matchedIndices.isEmpty, !text.isEmpty else {
            return result
        }

        let matchedSet = Set(matchedIndices)
        let characters = Array(text)
        for index in characters.indices where matchedSet.contains(index) {
            let startStrIdx = text.index(text.startIndex, offsetBy: index)
            let endStrIdx = text.index(after: startStrIdx)
            if let lower = AttributedString.Index(startStrIdx, within: result),
               let upper = AttributedString.Index(endStrIdx, within: result) {
                result[lower..<upper].foregroundColor = highlightColor
                result[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
            }
        }
        return result
    }

    private static func foldCharacter(_ character: Character) -> String {
        String(character).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}

/// Visual layout modes supported by `SwitcherView`.
public enum SwitcherLayoutMode: String, Codable, Sendable, CaseIterable, Hashable {
    case grid
    case list
    case listPreview
}

/// Grouping modes supported by `SwitcherController` and `SwitcherView`.
public enum SwitcherGroupingMode: String, Codable, Sendable, CaseIterable, Hashable {
    case byStage
    case byApp
    case byDisplay
    case ungrouped
}

/// Sorting strategies supported by `SwitcherController`.
public enum SwitcherSortOrder: String, Codable, Sendable, CaseIterable, Hashable {
    case mru
    case stageOrder
    case appName
    case windowTitle
}

/// Scope filtering all windows vs windows belonging to the currently focused application.
public enum SwitcherScope: Sendable, Equatable, Hashable {
    case allWindows
    case appWindows(bundleIdentifier: String?, pid: pid_t?)
}

/// Keyboard events handled by `SwitcherController`.
public enum SwitcherKeyEvent: Sendable, Equatable {
    case tab(shift: Bool)
    case left
    case right
    case up
    case down
    case returnKey
    case escape
    case closeWindow
    case bringHere
    case cycleGrouping
    case jumpToStage(Int)
    case focusSearch
    case character(String)
    case backspace
}

/// Composite selection identity distinguishing the same window when displayed under multiple Stages.
public struct SwitcherItemSelectionKey: Hashable, Sendable, Equatable {
    public let windowID: WindowID
    public let stageID: StageID?

    public init(windowID: WindowID, stageID: StageID?) {
        self.windowID = windowID
        self.stageID = stageID
    }
}

/// Immutable presentation item representing a single window in the Switcher.
public struct SwitcherWindowItem: Identifiable, Sendable, Equatable {
    public var selectionKey: SwitcherItemSelectionKey {
        SwitcherItemSelectionKey(windowID: windowID, stageID: stageID)
    }
    public var id: SwitcherItemSelectionKey { selectionKey }
    public let windowID: WindowID
    public let pid: pid_t
    public let bundleIdentifier: String?
    public let appName: String
    public let title: String
    public let stageID: StageID?
    public let stageName: String
    public let stageOrderIndex: Int
    public let isInActiveStage: Bool
    public let isFocused: Bool
    public let isMinimized: Bool
    public let isFullscreen: Bool
    public let mruRank: Int
    public let score: Int
    public let matchedTitleIndices: [Int]
    public let matchedAppIndices: [Int]
    public let displayKey: String?
    public let displayName: String?
    public let needsAttention: Bool

    public init(
        windowID: WindowID,
        pid: pid_t,
        bundleIdentifier: String?,
        appName: String,
        title: String,
        stageID: StageID?,
        stageName: String,
        stageOrderIndex: Int,
        isInActiveStage: Bool,
        isFocused: Bool,
        isMinimized: Bool,
        isFullscreen: Bool,
        mruRank: Int,
        score: Int,
        matchedTitleIndices: [Int] = [],
        matchedAppIndices: [Int] = [],
        displayKey: String? = nil,
        displayName: String? = nil,
        needsAttention: Bool = false
    ) {
        self.windowID = windowID
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.title = title
        self.stageID = stageID
        self.stageName = stageName
        self.stageOrderIndex = stageOrderIndex
        self.isInActiveStage = isInActiveStage
        self.isFocused = isFocused
        self.isMinimized = isMinimized
        self.isFullscreen = isFullscreen
        self.mruRank = mruRank
        self.score = score
        self.matchedTitleIndices = matchedTitleIndices
        self.matchedAppIndices = matchedAppIndices
        self.displayKey = displayKey
        self.displayName = displayName
        self.needsAttention = needsAttention
    }

    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? appName : trimmed
    }
}

/// Stage section grouping `SwitcherWindowItem`s when `groupingMode == .byStage`.
public struct SwitcherStageGroup: Identifiable, Sendable, Equatable {
    public let id: String
    public let stageID: StageID?
    public let stageName: String
    public let isActiveStage: Bool
    public let orderIndex: Int
    public let items: [SwitcherWindowItem]

    public init(
        id: String,
        stageID: StageID?,
        stageName: String,
        isActiveStage: Bool,
        orderIndex: Int,
        items: [SwitcherWindowItem]
    ) {
        self.id = id
        self.stageID = stageID
        self.stageName = stageName
        self.isActiveStage = isActiveStage
        self.orderIndex = orderIndex
        self.items = items
    }
}

/// Metadata descriptor for an installed application that can be launched from Switcher search.
public struct InstalledApplicationDescriptor: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { bundleIdentifier }
    public let bundleIdentifier: String
    public let name: String
    public let bundleURL: URL

    public init(bundleIdentifier: String, name: String, bundleURL: URL) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.bundleURL = bundleURL
    }
}

/// Supplies installed applications for non-running Switcher search launch suggestions.
public protocol InstalledApplicationProviding: Sendable {
    func installedApplications() -> [InstalledApplicationDescriptor]
}

/// Scans standard macOS application directories for installed `.app` bundles.
public struct LiveInstalledApplicationProvider: InstalledApplicationProviding, Sendable {
    private let searchDirectories: [URL]

    public init(searchDirectories: [URL]? = nil) {
        if let searchDirectories {
            self.searchDirectories = searchDirectories
        } else {
            let homeApps = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications", isDirectory: true)
            self.searchDirectories = [
                URL(fileURLWithPath: "/Applications", isDirectory: true),
                URL(fileURLWithPath: "/System/Applications", isDirectory: true),
                URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
                homeApps
            ]
        }
    }

    public func installedApplications() -> [InstalledApplicationDescriptor] {
        let fm = FileManager.default
        var results: [InstalledApplicationDescriptor] = []
        var seenBundleIDs = Set<String>()

        for dir in searchDirectories {
            guard let urls = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for url in urls where url.pathExtension.lowercased() == "app" {
                guard let bundle = Bundle(url: url),
                      let bundleID = bundle.bundleIdentifier,
                      !bundleID.isEmpty,
                      seenBundleIDs.insert(bundleID).inserted else {
                    continue
                }
                let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                results.append(
                    InstalledApplicationDescriptor(
                        bundleIdentifier: bundleID,
                        name: displayName,
                        bundleURL: url
                    )
                )
            }
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Search-matched non-running application result shown below open windows in Switcher.
public struct SwitcherAppItem: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { bundleIdentifier }
    public let bundleIdentifier: String
    public let name: String
    public let bundleURL: URL
    public let score: Int
    public let matchedNameIndices: [Int]

    public init(
        bundleIdentifier: String,
        name: String,
        bundleURL: URL,
        score: Int,
        matchedNameIndices: [Int] = []
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.bundleURL = bundleURL
        self.score = score
        self.matchedNameIndices = matchedNameIndices
    }
}

/// Live browser tab item shown inside Switcher's split preview pane (#5).
public struct SwitcherBrowserTabItem: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let browserName: String
    public let bundleIdentifier: String
    public let windowIndex: Int
    public let tabIndex: Int
    public let title: String
    public let urlString: String
    public let isActive: Bool

    public init(
        id: String,
        browserName: String,
        bundleIdentifier: String,
        windowIndex: Int,
        tabIndex: Int,
        title: String,
        urlString: String,
        isActive: Bool
    ) {
        self.id = id
        self.browserName = browserName
        self.bundleIdentifier = bundleIdentifier
        self.windowIndex = windowIndex
        self.tabIndex = tabIndex
        self.title = title
        self.urlString = urlString
        self.isActive = isActive
    }
}

public enum SwitcherBrowserTabsState: Sendable, Equatable {
    case idle
    case loading
    case loaded([SwitcherBrowserTabItem])
    case permissionDenied
    case unsupported
}
