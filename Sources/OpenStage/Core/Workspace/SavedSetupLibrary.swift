import AppKit
import OpenStagePersistence
import OpenStageSystem
import Combine
import Foundation
import os

/// Details of a corrupt saved setup file quarantined during `SavedSetupLibrary.loadAll()`.
public struct QuarantinedSavedSetup: Sendable, Equatable {
    public let originalURL: URL
    public let quarantineURL: URL
    public let reason: String

    public init(originalURL: URL, quarantineURL: URL, reason: String) {
        self.originalURL = originalURL
        self.quarantineURL = quarantineURL
        self.reason = reason
    }
}

/// Details of an unreadable or unsupported-schema saved setup file skipped during `SavedSetupLibrary.loadAll()`.
public struct UnreadableSavedSetup: Sendable, Equatable {
    public let url: URL
    public let reason: String

    public init(url: URL, reason: String) {
        self.url = url
        self.reason = reason
    }
}

/// Summary returned by `SavedSetupLibrary.loadAll()`.
public struct SavedSetupLoadResult: Sendable, Equatable {
    public let setups: [SavedSetupRecord]
    public let quarantined: [QuarantinedSavedSetup]
    public let unreadable: [UnreadableSavedSetup]

    public init(
        setups: [SavedSetupRecord],
        quarantined: [QuarantinedSavedSetup] = [],
        unreadable: [UnreadableSavedSetup] = []
    ) {
        self.setups = setups
        self.quarantined = quarantined
        self.unreadable = unreadable
    }
}

/// Errors thrown by `SavedSetupLibrary` CRUD operations.
public enum SavedSetupLibraryError: Error, Sendable, Equatable, LocalizedError {
    case invalidSetupName
    case setupNotFound(UUID)

    public var errorDescription: String? {
        switch self {
        case .invalidSetupName:
            return "Saved setup name cannot be empty."
        case let .setupNotFound(id):
            return "Saved setup \(id.uuidString) does not exist."
        }
    }
}

/// Thread-safe, crash-safe library of `SavedSetupRecord`s stored as individual JSON files under
/// `AppSupportPaths.savedSetupsDirectory` (`saved-setups/<UUID>.json`).
public final class SavedSetupLibrary: @unchecked Sendable {
    private struct State: Sendable {
        var setupsByID: [UUID: SavedSetupRecord] = [:]
    }

    public let paths: AppSupportPaths
    public let durableFile: DurableFile
    private let now: @Sendable () -> Date
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let setupsSubject = CurrentValueSubject<[SavedSetupRecord], Never>([])

    public var setupsPublisher: AnyPublisher<[SavedSetupRecord], Never> {
        setupsSubject.eraseToAnyPublisher()
    }

    public init(
        paths: AppSupportPaths = .live(),
        durableFile: DurableFile = DurableFile(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.paths = paths
        self.durableFile = durableFile
        self.now = now
    }

    @discardableResult
    public func loadAll() throws -> SavedSetupLoadResult {
        try paths.ensureDirectoriesExist()
        let directoryURL = paths.savedSetupsDirectory
        let contents = try FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )

        let jsonFiles = contents
            .filter { url in
                let name = url.lastPathComponent
                return url.pathExtension.lowercased() == "json"
                    && !name.hasSuffix(".corrupt")
                    && !name.contains(".tmp.")
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var loadedByID: [UUID: SavedSetupRecord] = [:]
        var quarantined: [QuarantinedSavedSetup] = []
        var unreadable: [UnreadableSavedSetup] = []

        for fileURL in jsonFiles {
            do {
                let outcome = try durableFile.readMigratableOrQuarantineWithOutcome(
                    SavedSetupRecord.self,
                    from: fileURL
                )
                switch outcome {
                case let .loaded(record):
                    loadedByID[record.id] = record
                case .missing:
                    break
                case let .quarantined(quarantineURL, reason):
                    quarantined.append(
                        QuarantinedSavedSetup(
                            originalURL: fileURL,
                            quarantineURL: quarantineURL,
                            reason: reason
                        )
                    )
                }
            } catch {
                unreadable.append(
                    UnreadableSavedSetup(url: fileURL, reason: error.localizedDescription)
                )
            }
        }

        let loadedMap = loadedByID
        let sorted = Self.sortedSetups(Array(loadedMap.values))
        lock.withLock { state in
            state.setupsByID = loadedMap
        }
        setupsSubject.send(sorted)

        return SavedSetupLoadResult(
            setups: sorted,
            quarantined: quarantined,
            unreadable: unreadable
        )
    }

    public func allSetups() -> [SavedSetupRecord] {
        lock.withLock { Self.sortedSetups(Array($0.setupsByID.values)) }
    }

    public func setup(id: UUID) -> SavedSetupRecord? {
        lock.withLock { $0.setupsByID[id] }
    }

    public func setup(named name: String) -> SavedSetupRecord? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return allSetups().first {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    @discardableResult
    public func save(_ record: SavedSetupRecord) throws -> SavedSetupRecord {
        let trimmedName = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw SavedSetupLibraryError.invalidSetupName
        }

        try paths.ensureDirectoriesExist()
        var updated = record
        updated.name = trimmedName
        updated.updatedAt = now()

        let savedRecord = updated
        let url = paths.savedSetupURL(id: savedRecord.id)
        try durableFile.writeAtomically(savedRecord, to: url)

        let sorted = lock.withLock { state -> [SavedSetupRecord] in
            state.setupsByID[savedRecord.id] = savedRecord
            return Self.sortedSetups(Array(state.setupsByID.values))
        }
        setupsSubject.send(sorted)
        return savedRecord
    }

    @discardableResult
    public func rename(id: UUID, to newName: String) throws -> SavedSetupRecord {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SavedSetupLibraryError.invalidSetupName
        }
        guard var existing = setup(id: id) else {
            throw SavedSetupLibraryError.setupNotFound(id)
        }
        existing.name = trimmed
        return try save(existing)
    }

    @discardableResult
    public func updateMissingDisplayPolicy(id: UUID, policy: MissingDisplayPolicy) throws -> SavedSetupRecord {
        guard var existing = setup(id: id) else {
            throw SavedSetupLibraryError.setupNotFound(id)
        }
        existing.missingDisplayPolicy = policy
        return try save(existing)
    }

    @discardableResult
    public func updateHotkey(id: UUID, hotkey: ShortcutKeyCombo?) throws -> SavedSetupRecord {
        guard var existing = setup(id: id) else {
            throw SavedSetupLibraryError.setupNotFound(id)
        }
        existing.hotkey = hotkey.map {
            let normalized = $0.normalizedForMatching
            return PersistedKeyComboRecord(
                keyCode: normalized.keyCode,
                modifiersRawValue: normalized.modifiers.rawValue
            )
        }
        return try save(existing)
    }

    public func delete(id: UUID) throws {
        guard setup(id: id) != nil else {
            throw SavedSetupLibraryError.setupNotFound(id)
        }
        let url = paths.savedSetupURL(id: id)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let sorted = lock.withLock { state -> [SavedSetupRecord] in
            state.setupsByID.removeValue(forKey: id)
            return Self.sortedSetups(Array(state.setupsByID.values))
        }
        setupsSubject.send(sorted)
    }

    /// Builds a structured preview manifest for hovering / inspecting a Saved Workspace (#24).
    public func previewManifest(
        for setup: SavedSetupRecord,
        connectedMonitors: [MonitorSnapshot]
    ) -> SavedSetupPreviewManifest {
        Self.buildPreviewManifest(for: setup, connectedMonitors: connectedMonitors)
    }

    public static func buildPreviewManifest(
        for setup: SavedSetupRecord,
        connectedMonitors: [MonitorSnapshot]
    ) -> SavedSetupPreviewManifest {
        let nonMirrored = connectedMonitors.filter { !$0.isMirrored }
        let activeMonitors = nonMirrored.isEmpty ? connectedMonitors : nonMirrored
        let connectedKeys = Set(activeMonitors.map(\.stableKey))
        let resolver = ContinuityTopologyResolver()

        let stageWindowsByDisplay: [String: Int] = setup.stages.reduce(into: [:]) { counts, stage in
            if let key = stage.displayKey, !key.isEmpty {
                counts[key, default: 0] += stage.windows.count
            }
        }

        let displays: [SavedSetupPreviewDisplaySummary] = setup.displayTopology.map { record in
            let key = record.fingerprint.stableKey
            let displayName = record.nickname
                ?? activeMonitors.first(where: { $0.stableKey == key })?.displayName
                ?? record.fingerprint.hardwareSerial
                ?? key
            let status: SavedSetupPreviewDisplayStatus
            if connectedKeys.contains(key) {
                status = .available
            } else {
                let resolution = resolver.resolveDisplay(
                    forKey: key,
                    fingerprint: record.fingerprint,
                    expectedBounds: record.bounds.cgRect,
                    sourceTopology: record,
                    in: activeMonitors,
                    allowFallbackToPrimary: false
                )
                status = resolution.matchedMonitor != nil ? .relocated : .missing
            }
            return SavedSetupPreviewDisplaySummary(
                displayKey: key,
                displayName: displayName,
                status: status,
                windowCount: stageWindowsByDisplay[key] ?? 0
            )
        }

        let stages: [SavedSetupPreviewStageSummary] = setup.stages.map { stage in
            let tabCount = stage.windows.reduce(0) { sum, win in
                sum + win.browserTabs.reduce(0) { $0 + $1.tabs.count }
            }
            var seenApps = Set<String>()
            var appNames: [String] = []
            var windowSummaries: [SavedSetupPreviewWindowSummary] = []
            for (idx, win) in stage.windows.enumerated() {
                let label = (win.appName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                    $0.isEmpty ? nil : $0
                } ?? win.bundleIdentifier
                if seenApps.insert(label).inserted {
                    appNames.append(label)
                }
                let trimmedTitle = win.titlePattern?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let winTabs = win.browserTabs.reduce(0) { $0 + $1.tabs.count }
                windowSummaries.append(
                    SavedSetupPreviewWindowSummary(
                        id: idx,
                        appName: label,
                        title: trimmedTitle,
                        browserTabCount: winTabs
                    )
                )
            }
            let paneSummaries: [SavedSetupPreviewPaneSummary] = stage.panes.map { pane in
                let labels = pane.windowIndices.compactMap { idx -> String? in
                    guard windowSummaries.indices.contains(idx) else { return nil }
                    let summary = windowSummaries[idx]
                    return summary.title.isEmpty ? summary.appName : "\(summary.appName) — \(summary.title)"
                }
                return SavedSetupPreviewPaneSummary(
                    id: pane.id,
                    title: pane.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                    windowCount: pane.windowIndices.count,
                    windowLabels: labels
                )
            }
            return SavedSetupPreviewStageSummary(
                stageID: stage.stageID,
                name: stage.name,
                mode: stage.mode,
                windowCount: stage.windows.count,
                paneCount: stage.panes.count,
                browserTabCount: tabCount,
                appNames: appNames,
                panes: paneSummaries,
                windows: windowSummaries
            )
        }

        let totalWindows = setup.stages.reduce(0) { $0 + $1.windows.count }
        let totalTabs = stages.reduce(0) { $0 + $1.browserTabCount }
        let missingCount = displays.filter { $0.status == .missing }.count

        return SavedSetupPreviewManifest(
            setupID: setup.id,
            name: setup.name,
            displays: displays,
            stages: stages,
            totalStages: stages.count,
            totalWindows: totalWindows,
            totalBrowserTabs: totalTabs,
            missingDisplayCount: missingCount,
            hotkey: setup.hotkey.map {
                ShortcutKeyCombo(
                    keyCode: $0.keyCode,
                    modifiers: ShortcutModifiers(rawValue: $0.modifiersRawValue)
                )
            }
        )
    }

    /// Captures the live Stage, display topology, window frames, panes, and optional browser tabs into a persisted `SavedSetupRecord`.
    @MainActor
    @discardableResult
    public func captureCurrentSetup(
        name: String,
        stageCoordinator: any ContinuityStageCoordinating,
        topologyProvider: any DisplayTopologyProviding,
        windowTracker: any WindowTrackingProviding,
        browserScripting: BrowserTabScripting? = nil,
        missingDisplayPolicy: MissingDisplayPolicy = .moveToPrimary,
        includeBrowserTabs: Bool = true,
        paneLayoutProvider: ((StageID) -> [SavedSetupPaneRecord])? = nil,
        onCaptureBrowserOutcomes: (([BrowserCaptureOutcome]) -> Void)? = nil
    ) async throws -> SavedSetupRecord {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SavedSetupLibraryError.invalidSetupName
        }

        let monitors = topologyProvider.connectedMonitors()
        let topologies = ContinuityTopologyResolver.makeTopologyRecords(from: monitors)
        let liveWindows = windowTracker.windows
        let liveByID = Dictionary(uniqueKeysWithValues: liveWindows.map { ($0.windowID, $0) })

        var browserTabsByBundleID: [String: [SavedBrowserTabGroupRecord]] = [:]
        if includeBrowserTabs, let browserScripting {
            let bundleIDs = liveWindows.compactMap(\.bundleIdentifier).filter {
                SupportedBrowser.match(bundleIdentifier: $0) != nil
            }
            if !bundleIDs.isEmpty {
                let outcomes = await browserScripting.captureTabsSafely(forBundleIDs: bundleIDs)
                onCaptureBrowserOutcomes?(outcomes)
                for outcome in outcomes {
                    if case let .captured(bundleID, groups, _) = outcome {
                        browserTabsByBundleID[bundleID.lowercased()] = groups
                    }
                }
            }
        }

        var consumedTabGroupIndices: [String: Int] = [:]
        let capturedStages: [SavedSetupStageRecord] = stageCoordinator.stages.map { stage in
            var savedWindows: [SavedSetupWindowRecord] = []
            for wid in stage.windows {
                let live = liveByID[wid]
                let cached = stage.windowRecords[wid]
                let bundleID = live?.bundleIdentifier ?? cached?.bundleIdentifier ?? ""
                guard !bundleID.isEmpty else { continue }

                let frame = live.map { PersistedRect($0.frame) }
                    ?? cached?.lastKnownFrame
                    ?? PersistedRect(x: 0, y: 0, width: 800, height: 600)
                let appName = live?.appName ?? cached?.appName
                let title = live?.title ?? cached?.title
                let launchPath = Self.resolveBundleURL(for: bundleID, pid: live?.pid ?? cached?.pid)

                var matchedTabGroups: [SavedBrowserTabGroupRecord] = []
                let lowerBundle = bundleID.lowercased()
                if let groups = browserTabsByBundleID[lowerBundle], !groups.isEmpty {
                    if let title,
                       !title.isEmpty,
                       let exactIdx = groups.firstIndex(where: {
                           ($0.windowTitle ?? "").localizedCaseInsensitiveContains(title)
                               || title.localizedCaseInsensitiveContains($0.windowTitle ?? "\u{FFFF}")
                       }) {
                        matchedTabGroups = [groups[exactIdx]]
                    } else {
                        let nextIdx = consumedTabGroupIndices[lowerBundle] ?? 0
                        if groups.indices.contains(nextIdx) {
                            matchedTabGroups = [groups[nextIdx]]
                            consumedTabGroupIndices[lowerBundle] = nextIdx + 1
                        }
                    }
                }

                savedWindows.append(
                    SavedSetupWindowRecord(
                        bundleIdentifier: bundleID,
                        appName: appName,
                        titlePattern: title,
                        frame: frame,
                        launchPath: launchPath,
                        browserTabs: matchedTabGroups
                    )
                )
            }

            return SavedSetupStageRecord(
                stageID: stage.id,
                name: stage.name,
                mode: stage.mode,
                displayKey: stage.primaryDisplayKey ?? monitors.first(where: \.isMain)?.stableKey,
                windows: savedWindows,
                panes: paneLayoutProvider?(stage.id) ?? []
            )
        }

        let timestamp = now()
        let record = SavedSetupRecord(
            id: UUID(),
            name: trimmed,
            createdAt: timestamp,
            updatedAt: timestamp,
            displayTopology: topologies,
            stages: capturedStages,
            missingDisplayPolicy: missingDisplayPolicy
        )
        return try save(record)
    }

    private static func sortedSetups(_ records: [SavedSetupRecord]) -> [SavedSetupRecord] {
        records.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private static func resolveBundleURL(for bundleIdentifier: String, pid: pid_t?) -> String? {
        if let pid, pid > 0, let running = NSRunningApplication(processIdentifier: pid) {
            return running.bundleURL?.path
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)?.path
    }
}

public enum SavedSetupPreviewDisplayStatus: String, Codable, Sendable, Equatable, Hashable {
    case available
    case relocated
    case missing
}

public struct SavedSetupPreviewDisplaySummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String { displayKey }
    public let displayKey: String
    public let displayName: String
    public let status: SavedSetupPreviewDisplayStatus
    public let windowCount: Int

    public init(
        displayKey: String,
        displayName: String,
        status: SavedSetupPreviewDisplayStatus,
        windowCount: Int
    ) {
        self.displayKey = displayKey
        self.displayName = displayName
        self.status = status
        self.windowCount = windowCount
    }
}

public struct SavedSetupPreviewPaneSummary: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let title: String
    public let windowCount: Int
    public let windowLabels: [String]

    public init(
        id: UUID = UUID(),
        title: String,
        windowCount: Int,
        windowLabels: [String] = []
    ) {
        self.id = id
        self.title = title
        self.windowCount = windowCount
        self.windowLabels = windowLabels
    }
}

public struct SavedSetupPreviewWindowSummary: Codable, Sendable, Equatable, Identifiable {
    public let id: Int
    public let appName: String
    public let title: String
    public let browserTabCount: Int

    public init(
        id: Int,
        appName: String,
        title: String = "",
        browserTabCount: Int = 0
    ) {
        self.id = id
        self.appName = appName
        self.title = title
        self.browserTabCount = browserTabCount
    }
}

public struct SavedSetupPreviewStageSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: StageID { stageID }
    public let stageID: StageID
    public let name: String
    public let mode: DefaultWindowMode
    public let windowCount: Int
    public let paneCount: Int
    public let browserTabCount: Int
    public let appNames: [String]
    public let panes: [SavedSetupPreviewPaneSummary]
    public let windows: [SavedSetupPreviewWindowSummary]

    public init(
        stageID: StageID,
        name: String,
        mode: DefaultWindowMode,
        windowCount: Int,
        paneCount: Int,
        browserTabCount: Int,
        appNames: [String],
        panes: [SavedSetupPreviewPaneSummary] = [],
        windows: [SavedSetupPreviewWindowSummary] = []
    ) {
        self.stageID = stageID
        self.name = name
        self.mode = mode
        self.windowCount = windowCount
        self.paneCount = paneCount
        self.browserTabCount = browserTabCount
        self.appNames = appNames
        self.panes = panes
        self.windows = windows
    }
}

public struct SavedSetupPreviewManifest: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID { setupID }
    public let setupID: UUID
    public let name: String
    public let displays: [SavedSetupPreviewDisplaySummary]
    public let stages: [SavedSetupPreviewStageSummary]
    public let totalStages: Int
    public let totalWindows: Int
    public let totalBrowserTabs: Int
    public let missingDisplayCount: Int
    public let hotkey: ShortcutKeyCombo?

    public init(
        setupID: UUID,
        name: String,
        displays: [SavedSetupPreviewDisplaySummary],
        stages: [SavedSetupPreviewStageSummary],
        totalStages: Int,
        totalWindows: Int,
        totalBrowserTabs: Int,
        missingDisplayCount: Int,
        hotkey: ShortcutKeyCombo?
    ) {
        self.setupID = setupID
        self.name = name
        self.displays = displays
        self.stages = stages
        self.totalStages = totalStages
        self.totalWindows = totalWindows
        self.totalBrowserTabs = totalBrowserTabs
        self.missingDisplayCount = missingDisplayCount
        self.hotkey = hotkey
    }
}
