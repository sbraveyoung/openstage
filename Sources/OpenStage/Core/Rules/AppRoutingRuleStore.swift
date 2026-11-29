import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import Foundation
import os

/// Errors thrown by `AppRoutingRuleStore` during validation, persistence, or updates.
public enum AppRoutingRuleError: Error, Sendable, Equatable, LocalizedError {
    case emptyBundleIdentifier
    case invalidTitleRegex(pattern: String, reason: String)
    case missingRoutingDestination
    case ruleNotFound(UUID)

    public var errorDescription: String? {
        switch self {
        case .emptyBundleIdentifier:
            return "App routing rule bundleIdentifier cannot be empty (use \"*\" for wildcard matching)."
        case let .invalidTitleRegex(pattern, reason):
            return "Invalid title regex '\(pattern)': \(reason)"
        case .missingRoutingDestination:
            return "App routing rule must specify at least one target Stage, preferred mode, or preferred display."
        case let .ruleNotFound(id):
            return "App routing rule \(id.uuidString) was not found."
        }
    }
}

/// A persisted application routing rule mapping window attributes (bundle ID / wildcard,
/// optional title regex, optional AX role/subrole) to a target Stage, window mode, or display.
public struct AppRoutingRule: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: UUID
    public var bundleIdentifier: String
    public var titleRegex: String?
    public var role: String?
    public var subrole: String?
    public var priority: Int
    public var targetStageID: StageID?
    public var targetStageName: String?
    public var preferredMode: DefaultWindowMode?
    public var preferredDisplayKey: String?
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        bundleIdentifier: String,
        titleRegex: String? = nil,
        role: String? = nil,
        subrole: String? = nil,
        priority: Int = 0,
        targetStageID: StageID? = nil,
        targetStageName: String? = nil,
        preferredMode: DefaultWindowMode? = nil,
        preferredDisplayKey: String? = nil,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.bundleIdentifier = bundleIdentifier
        self.titleRegex = titleRegex
        self.role = role
        self.subrole = subrole
        self.priority = priority
        self.targetStageID = targetStageID
        self.targetStageName = targetStageName
        self.preferredMode = preferredMode
        self.preferredDisplayKey = preferredDisplayKey
        self.isEnabled = isEnabled
    }

    public init(record: AppRoutingRuleRecord) {
        self.init(
            id: record.id,
            bundleIdentifier: record.bundleIdentifier,
            titleRegex: record.titleRegex,
            role: nil,
            subrole: nil,
            priority: 0,
            targetStageID: record.targetStageID,
            targetStageName: record.targetStageName,
            preferredMode: record.preferredMode,
            preferredDisplayKey: record.preferredDisplayKey,
            isEnabled: record.isEnabled
        )
    }

    public var record: AppRoutingRuleRecord {
        AppRoutingRuleRecord(
            id: id,
            bundleIdentifier: bundleIdentifier,
            titleRegex: titleRegex,
            targetStageID: targetStageID,
            targetStageName: targetStageName,
            preferredMode: preferredMode,
            preferredDisplayKey: preferredDisplayKey,
            isEnabled: isEnabled
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case bundleIdentifier
        case titleRegex
        case role
        case subrole
        case priority
        case targetStageID
        case targetStageName
        case preferredMode
        case preferredDisplayKey
        case isEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.bundleIdentifier = try container.decode(String.self, forKey: .bundleIdentifier)
        self.titleRegex = try container.decodeIfPresent(String.self, forKey: .titleRegex)
        self.role = try container.decodeIfPresent(String.self, forKey: .role)
        self.subrole = try container.decodeIfPresent(String.self, forKey: .subrole)
        self.priority = try container.decodeIfPresent(Int.self, forKey: .priority) ?? 0
        self.targetStageID = try container.decodeIfPresent(StageID.self, forKey: .targetStageID)
        self.targetStageName = try container.decodeIfPresent(String.self, forKey: .targetStageName)
        self.preferredMode = try container.decodeIfPresent(DefaultWindowMode.self, forKey: .preferredMode)
        self.preferredDisplayKey = try container.decodeIfPresent(String.self, forKey: .preferredDisplayKey)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(bundleIdentifier, forKey: .bundleIdentifier)
        try container.encodeIfPresent(titleRegex, forKey: .titleRegex)
        try container.encodeIfPresent(role, forKey: .role)
        try container.encodeIfPresent(subrole, forKey: .subrole)
        if priority != 0 {
            try container.encode(priority, forKey: .priority)
        }
        try container.encodeIfPresent(targetStageID, forKey: .targetStageID)
        try container.encodeIfPresent(targetStageName, forKey: .targetStageName)
        try container.encodeIfPresent(preferredMode, forKey: .preferredMode)
        try container.encodeIfPresent(preferredDisplayKey, forKey: .preferredDisplayKey)
        try container.encode(isEnabled, forKey: .isEnabled)
    }

    var specificityScore: Int {
        var score = 0
        let trimmedBundle = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBundle.isEmpty && trimmedBundle != "*" {
            score += 8
        }
        if let titleRegex, !titleRegex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            score += 4
        }
        if let role, !role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            score += 2
        }
        if let subrole, !subrole.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            score += 1
        }
        return score
    }
}

/// Wire-compatible superset of `AppRoutingRulesRecord` persisted to `app-routing-rules.json`.
public struct AppRoutingRulesDocument: SchemaMigratable, Equatable {
    public static let currentSchemaVersion = AppRoutingRulesRecord.currentSchemaVersion

    public var schemaVersion: Int
    public var updatedAt: Date
    public var routingRules: [AppRoutingRule]
    public var popupBundleIDs: [String]
    public var stageExcludedBundleIDs: [String]
    public var tileIgnoredBundleIDs: [String]
    public var floatingBundleIDs: [String]
    public var centeredBundleIDs: [String]
    public var windowBehaviorRules: [WindowBehaviorRuleRecord]

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case updatedAt
        case routingRules
        case popupBundleIDs
        case stageExcludedBundleIDs
        case tileIgnoredBundleIDs
        case floatingBundleIDs
        case centeredBundleIDs
        case windowBehaviorRules
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        self.routingRules = try c.decode([AppRoutingRule].self, forKey: .routingRules)
        self.popupBundleIDs = try c.decode([String].self, forKey: .popupBundleIDs)
        self.stageExcludedBundleIDs = try c.decode([String].self, forKey: .stageExcludedBundleIDs)
        self.tileIgnoredBundleIDs = try c.decode([String].self, forKey: .tileIgnoredBundleIDs)
        self.floatingBundleIDs = try c.decode([String].self, forKey: .floatingBundleIDs)
        self.centeredBundleIDs = try c.decode([String].self, forKey: .centeredBundleIDs)
        self.windowBehaviorRules = try c.decodeIfPresent([WindowBehaviorRuleRecord].self, forKey: .windowBehaviorRules) ?? []
    }

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        updatedAt: Date = Date(),
        routingRules: [AppRoutingRule] = [],
        popupBundleIDs: [String] = [],
        stageExcludedBundleIDs: [String] = [],
        tileIgnoredBundleIDs: [String] = [],
        floatingBundleIDs: [String] = [],
        centeredBundleIDs: [String] = [],
        windowBehaviorRules: [WindowBehaviorRuleRecord] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.routingRules = routingRules
        self.popupBundleIDs = popupBundleIDs
        self.stageExcludedBundleIDs = stageExcludedBundleIDs
        self.tileIgnoredBundleIDs = tileIgnoredBundleIDs
        self.floatingBundleIDs = floatingBundleIDs
        self.centeredBundleIDs = centeredBundleIDs
        self.windowBehaviorRules = windowBehaviorRules
    }

    public init(record: AppRoutingRulesRecord) {
        self.init(
            schemaVersion: record.schemaVersion,
            updatedAt: record.updatedAt,
            routingRules: record.routingRules.map(AppRoutingRule.init(record:)),
            popupBundleIDs: record.popupBundleIDs,
            stageExcludedBundleIDs: record.stageExcludedBundleIDs,
            tileIgnoredBundleIDs: record.tileIgnoredBundleIDs,
            floatingBundleIDs: record.floatingBundleIDs,
            centeredBundleIDs: record.centeredBundleIDs,
            windowBehaviorRules: record.windowBehaviorRules
        )
    }

    public var rulesRecord: AppRoutingRulesRecord {
        AppRoutingRulesRecord(
            schemaVersion: schemaVersion,
            updatedAt: updatedAt,
            routingRules: routingRules.map(\.record),
            popupBundleIDs: popupBundleIDs,
            stageExcludedBundleIDs: stageExcludedBundleIDs,
            tileIgnoredBundleIDs: tileIgnoredBundleIDs,
            floatingBundleIDs: floatingBundleIDs,
            centeredBundleIDs: centeredBundleIDs,
            windowBehaviorRules: windowBehaviorRules
        )
    }

    public static func migrate(from version: Int, data: Data, decoder: JSONDecoder) throws -> Self {
        if version == currentSchemaVersion {
            return try decoder.decode(Self.self, from: data)
        }
        throw SchemaError.legacyVersionRequiresMigration(found: version, current: currentSchemaVersion)
    }
}

/// Normalized window attributes evaluated against `AppRoutingRuleStore`.
public struct AppRoutingMatchCandidate: Sendable, Equatable {
    public let bundleIdentifier: String?
    public let title: String?
    public let role: String?
    public let subrole: String?

    public init(
        bundleIdentifier: String?,
        title: String? = nil,
        role: String? = nil,
        subrole: String? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.title = title
        self.role = role
        self.subrole = subrole
    }

    public init(trackedWindow: TrackedWindow) {
        self.init(
            bundleIdentifier: trackedWindow.bundleIdentifier,
            title: trackedWindow.title,
            role: trackedWindow.fingerprint.role,
            subrole: trackedWindow.fingerprint.subrole
        )
    }

    public init(identityRecord: WindowIdentityRecord) {
        self.init(
            bundleIdentifier: identityRecord.bundleIdentifier,
            title: identityRecord.title,
            role: identityRecord.role,
            subrole: identityRecord.subrole
        )
    }

    public init(layoutCandidate: WindowLayoutCandidate) {
        self.init(
            bundleIdentifier: layoutCandidate.bundleIdentifier,
            title: layoutCandidate.title,
            role: layoutCandidate.role,
            subrole: layoutCandidate.subrole
        )
    }
}

/// Output of matching an `AppRoutingMatchCandidate` against `AppRoutingRuleStore`.
public struct AppRoutingDecision: Sendable, Equatable {
    public let rule: AppRoutingRule
    public let resolvedStageID: StageID?
    public let preferredMode: DefaultWindowMode?
    public let preferredDisplayKey: String?

    public init(
        rule: AppRoutingRule,
        resolvedStageID: StageID?,
        preferredMode: DefaultWindowMode?,
        preferredDisplayKey: String?
    ) {
        self.rule = rule
        self.resolvedStageID = resolvedStageID
        self.preferredMode = preferredMode
        self.preferredDisplayKey = preferredDisplayKey
    }
}

/// Thread-safe, atomically persisted store for automatic window routing rules and app exclusion/behavior lists.
///
/// Uses a two-lock discipline: `ioLock` (`NSLock`) serializes disk persistence and writes via `DurableFile`
/// *before* committing updated state to `stateLock` (`OSAllocatedUnfairLock`), preventing in-memory/disk divergence
/// and keeping lock hold times minimal on macOS 14.0+.
public final class AppRoutingRuleStore: @unchecked Sendable {
    private struct CompiledRegexBox: @unchecked Sendable {
        let regex: NSRegularExpression
    }

    private struct State: Sendable {
        var routingRules: [AppRoutingRule]
        var compiledRegexes: [UUID: CompiledRegexBox]
        var invalidRegexRuleIDs: Set<UUID>
        var popupBundleIDs: [String]
        var stageExcludedBundleIDs: [String]
        var tileIgnoredBundleIDs: [String]
        var floatingBundleIDs: [String]
        var centeredBundleIDs: [String]
        var windowBehaviorRules: [WindowBehaviorRuleRecord]
        var updatedAt: Date
    }

    public let fileURL: URL
    private let durableFile: DurableFile
    private let now: @Sendable () -> Date
    private weak var behaviorRules: WindowBehaviorRules?
    private let onRulesChanged: (@Sendable (AppRoutingRulesRecord) -> Void)?
    private let stateLock: OSAllocatedUnfairLock<State>
    private let ioLock = NSLock()

    public init(
        fileURL: URL,
        durableFile: DurableFile = DurableFile(),
        behaviorRules: WindowBehaviorRules? = nil,
        onRulesChanged: (@Sendable (AppRoutingRulesRecord) -> Void)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fileURL = fileURL
        self.durableFile = durableFile
        self.behaviorRules = behaviorRules
        self.onRulesChanged = onRulesChanged
        self.now = now
        self.stateLock = OSAllocatedUnfairLock(
            initialState: State(
                routingRules: [],
                compiledRegexes: [:],
                invalidRegexRuleIDs: [],
                popupBundleIDs: [],
                stageExcludedBundleIDs: [],
                tileIgnoredBundleIDs: [],
                floatingBundleIDs: [],
                centeredBundleIDs: [],
                windowBehaviorRules: [],
                updatedAt: now()
            )
        )
    }

    public convenience init(
        paths: AppSupportPaths,
        durableFile: DurableFile = DurableFile(),
        behaviorRules: WindowBehaviorRules? = nil,
        onRulesChanged: (@Sendable (AppRoutingRulesRecord) -> Void)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            fileURL: paths.appRoutingRulesURL,
            durableFile: durableFile,
            behaviorRules: behaviorRules,
            onRulesChanged: onRulesChanged,
            now: now
        )
    }

    // MARK: - Persistence & Synchronization

    @discardableResult
    public func load() throws -> DurableReadOutcome<AppRoutingRulesDocument> {
        ioLock.lock()
        defer { ioLock.unlock() }

        let outcome = try durableFile.readMigratableOrQuarantineWithOutcome(
            AppRoutingRulesDocument.self,
            from: fileURL
        )

        let nextState: State
        switch outcome {
        case let .loaded(document):
            nextState = buildState(from: document)
        case .missing:
            nextState = emptyState()
        case let .quarantined(quarantineURL, reason):
            OpenStageLog.persistence.warning(
                "Quarantined corrupt app-routing-rules.json to \(quarantineURL.path): \(reason)"
            )
            nextState = emptyState()
        }

        stateLock.withLock { $0 = nextState }
        let record = Self.makeRulesRecord(from: nextState)
        syncBehaviorRules(with: record)
        return outcome
    }

    public func save() throws {
        ioLock.lock()
        defer { ioLock.unlock() }

        let timestamp = now()
        let document = stateLock.withLock { state -> AppRoutingRulesDocument in
            state.updatedAt = timestamp
            return Self.makeDocument(from: state)
        }
        try durableFile.writeAtomically(document, to: fileURL)
    }

    public func syncBehaviorRules(_ target: WindowBehaviorRules? = nil) {
        let record = exportRulesRecord()
        if let target {
            target.apply(rulesRecord: record)
        } else {
            behaviorRules?.apply(rulesRecord: record)
        }
    }

    public func exportRulesRecord() -> AppRoutingRulesRecord {
        stateLock.withLock { Self.makeRulesRecord(from: $0) }
    }

    // MARK: - Rule Queries & CRUD

    public func allRules() -> [AppRoutingRule] {
        stateLock.withLock { $0.routingRules }
    }

    public func enabledRules() -> [AppRoutingRule] {
        stateLock.withLock { $0.routingRules.filter(\.isEnabled) }
    }

    public func rule(id: UUID) -> AppRoutingRule? {
        stateLock.withLock { $0.routingRules.first(where: { $0.id == id }) }
    }

    public func upsertRule(_ rule: AppRoutingRule, persist: Bool = true) throws {
        let (sanitized, compiledRegex) = try Self.validateAndSanitize(rule)

        ioLock.lock()
        defer { ioLock.unlock() }

        let timestamp = now()
        var candidate = stateLock.withLock { $0 }
        candidate.updatedAt = timestamp

        if let index = candidate.routingRules.firstIndex(where: { $0.id == sanitized.id }) {
            candidate.routingRules[index] = sanitized
        } else {
            candidate.routingRules.append(sanitized)
        }

        candidate.invalidRegexRuleIDs.remove(sanitized.id)
        if let compiledRegex {
            candidate.compiledRegexes[sanitized.id] = CompiledRegexBox(regex: compiledRegex)
        } else {
            candidate.compiledRegexes.removeValue(forKey: sanitized.id)
        }

        try commitState(candidate, persist: persist)
    }

    @discardableResult
    public func deleteRule(id: UUID, persist: Bool = true) throws -> Bool {
        ioLock.lock()
        defer { ioLock.unlock() }

        var candidate = stateLock.withLock { $0 }
        let beforeCount = candidate.routingRules.count
        candidate.routingRules.removeAll { $0.id == id }
        guard candidate.routingRules.count != beforeCount else {
            return false
        }

        candidate.compiledRegexes.removeValue(forKey: id)
        candidate.invalidRegexRuleIDs.remove(id)
        candidate.updatedAt = now()

        try commitState(candidate, persist: persist)
        return true
    }

    public func setRuleEnabled(_ isEnabled: Bool, forRuleID id: UUID, persist: Bool = true) throws {
        ioLock.lock()
        defer { ioLock.unlock() }

        var candidate = stateLock.withLock { $0 }
        guard let index = candidate.routingRules.firstIndex(where: { $0.id == id }) else {
            throw AppRoutingRuleError.ruleNotFound(id)
        }
        candidate.routingRules[index].isEnabled = isEnabled
        candidate.updatedAt = now()

        try commitState(candidate, persist: persist)
    }

    // MARK: - Persistent Window Behavior Rules (#18)

    public func allWindowBehaviorRules() -> [WindowBehaviorRuleRecord] {
        stateLock.withLock { $0.windowBehaviorRules }
    }

    public func windowBehaviorRule(id: UUID) -> WindowBehaviorRuleRecord? {
        stateLock.withLock { $0.windowBehaviorRules.first(where: { $0.id == id }) }
    }

    public func upsertWindowBehaviorRule(_ rule: WindowBehaviorRuleRecord, persist: Bool = true) throws {
        let sanitized = try Self.validateAndSanitizeWindowBehaviorRule(rule, timestamp: now())

        ioLock.lock()
        defer { ioLock.unlock() }

        var candidate = stateLock.withLock { $0 }
        candidate.updatedAt = sanitized.updatedAt

        if let index = candidate.windowBehaviorRules.firstIndex(where: { $0.id == sanitized.id }) {
            var updated = sanitized
            updated.createdAt = candidate.windowBehaviorRules[index].createdAt
            candidate.windowBehaviorRules[index] = updated
        } else {
            candidate.windowBehaviorRules.append(sanitized)
        }

        try commitState(candidate, persist: persist)
    }

    @discardableResult
    public func setWindowBehaviorRuleEnabled(_ isEnabled: Bool, forRuleID id: UUID, persist: Bool = true) throws -> Bool {
        ioLock.lock()
        defer { ioLock.unlock() }

        var candidate = stateLock.withLock { $0 }
        guard let index = candidate.windowBehaviorRules.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let timestamp = now()
        candidate.windowBehaviorRules[index].isEnabled = isEnabled
        candidate.windowBehaviorRules[index].updatedAt = timestamp
        candidate.updatedAt = timestamp

        try commitState(candidate, persist: persist)
        return true
    }

    @discardableResult
    public func deleteWindowBehaviorRule(id: UUID, persist: Bool = true) throws -> Bool {
        ioLock.lock()
        defer { ioLock.unlock() }

        var candidate = stateLock.withLock { $0 }
        let before = candidate.windowBehaviorRules.count
        candidate.windowBehaviorRules.removeAll { $0.id == id }
        guard candidate.windowBehaviorRules.count != before else {
            return false
        }
        candidate.updatedAt = now()

        try commitState(candidate, persist: persist)
        return true
    }

    public func replaceAllWindowBehaviorRules(_ rules: [WindowBehaviorRuleRecord], persist: Bool = true) throws {
        let timestamp = now()
        let sanitized = try rules.map { try Self.validateAndSanitizeWindowBehaviorRule($0, timestamp: $0.updatedAt) }

        ioLock.lock()
        defer { ioLock.unlock() }

        var candidate = stateLock.withLock { $0 }
        candidate.windowBehaviorRules = sanitized
        candidate.updatedAt = timestamp

        try commitState(candidate, persist: persist)
    }

    // MARK: - Exclusion & Behavior Bundle Lists

    public func popupBundleIDs() -> [String] {
        stateLock.withLock { $0.popupBundleIDs }
    }

    public func stageExcludedBundleIDs() -> [String] {
        stateLock.withLock { $0.stageExcludedBundleIDs }
    }

    public func tileIgnoredBundleIDs() -> [String] {
        stateLock.withLock { $0.tileIgnoredBundleIDs }
    }

    public func floatingBundleIDs() -> [String] {
        stateLock.withLock { $0.floatingBundleIDs }
    }

    public func centeredBundleIDs() -> [String] {
        stateLock.withLock { $0.centeredBundleIDs }
    }

    public func setPopupBundleIDs(_ bundleIDs: [String], persist: Bool = true) throws {
        try updateBundleLists(popupBundleIDs: bundleIDs, persist: persist)
    }

    public func setStageExcludedBundleIDs(_ bundleIDs: [String], persist: Bool = true) throws {
        try updateBundleLists(stageExcludedBundleIDs: bundleIDs, persist: persist)
    }

    public func setTileIgnoredBundleIDs(_ bundleIDs: [String], persist: Bool = true) throws {
        try updateBundleLists(tileIgnoredBundleIDs: bundleIDs, persist: persist)
    }

    public func setFloatingBundleIDs(_ bundleIDs: [String], persist: Bool = true) throws {
        try updateBundleLists(floatingBundleIDs: bundleIDs, persist: persist)
    }

    public func setCenteredBundleIDs(_ bundleIDs: [String], persist: Bool = true) throws {
        try updateBundleLists(centeredBundleIDs: bundleIDs, persist: persist)
    }

    public func addPopupBundleID(_ bundleID: String, persist: Bool = true) throws {
        try mutateBundleList(keyPath: \.popupBundleIDs, bundleID: bundleID, isAdding: true, persist: persist)
    }

    public func removePopupBundleID(_ bundleID: String, persist: Bool = true) throws {
        try mutateBundleList(keyPath: \.popupBundleIDs, bundleID: bundleID, isAdding: false, persist: persist)
    }

    public func addStageExcludedBundleID(_ bundleID: String, persist: Bool = true) throws {
        try mutateBundleList(keyPath: \.stageExcludedBundleIDs, bundleID: bundleID, isAdding: true, persist: persist)
    }

    public func removeStageExcludedBundleID(_ bundleID: String, persist: Bool = true) throws {
        try mutateBundleList(keyPath: \.stageExcludedBundleIDs, bundleID: bundleID, isAdding: false, persist: persist)
    }

    public func addTileIgnoredBundleID(_ bundleID: String, persist: Bool = true) throws {
        try mutateBundleList(keyPath: \.tileIgnoredBundleIDs, bundleID: bundleID, isAdding: true, persist: persist)
    }

    public func removeTileIgnoredBundleID(_ bundleID: String, persist: Bool = true) throws {
        try mutateBundleList(keyPath: \.tileIgnoredBundleIDs, bundleID: bundleID, isAdding: false, persist: persist)
    }

    private func mutateBundleList(
        keyPath: WritableKeyPath<State, [String]>,
        bundleID: String,
        isAdding: Bool,
        persist: Bool
    ) throws {
        let normalized = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return }

        ioLock.lock()
        defer { ioLock.unlock() }

        var candidate = stateLock.withLock { $0 }
        var list = candidate[keyPath: keyPath]
        var changed = false
        if isAdding {
            if !list.contains(normalized) {
                list.append(normalized)
                candidate[keyPath: keyPath] = Self.normalizeBundleIDList(list)
                changed = true
            }
        } else {
            let before = list.count
            list.removeAll { $0 == normalized }
            if list.count != before {
                candidate[keyPath: keyPath] = list
                changed = true
            }
        }
        guard changed || persist else { return }
        candidate.updatedAt = now()
        try commitState(candidate, persist: persist)
    }

    public func updateBundleLists(
        popupBundleIDs: [String]? = nil,
        stageExcludedBundleIDs: [String]? = nil,
        tileIgnoredBundleIDs: [String]? = nil,
        floatingBundleIDs: [String]? = nil,
        centeredBundleIDs: [String]? = nil,
        persist: Bool = true
    ) throws {
        ioLock.lock()
        defer { ioLock.unlock() }

        var candidate = stateLock.withLock { $0 }
        if let popupBundleIDs {
            candidate.popupBundleIDs = Self.normalizeBundleIDList(popupBundleIDs)
        }
        if let stageExcludedBundleIDs {
            candidate.stageExcludedBundleIDs = Self.normalizeBundleIDList(stageExcludedBundleIDs)
        }
        if let tileIgnoredBundleIDs {
            candidate.tileIgnoredBundleIDs = Self.normalizeBundleIDList(tileIgnoredBundleIDs)
        }
        if let floatingBundleIDs {
            candidate.floatingBundleIDs = Self.normalizeBundleIDList(floatingBundleIDs)
        }
        if let centeredBundleIDs {
            candidate.centeredBundleIDs = Self.normalizeBundleIDList(centeredBundleIDs)
        }
        candidate.updatedAt = now()

        try commitState(candidate, persist: persist)
    }

    // MARK: - Rule Evaluation & Stage Resolution

    public func match(
        candidate: AppRoutingMatchCandidate,
        stages: [Stage] = []
    ) -> AppRoutingDecision? {
        let normalizedBundle = candidate.bundleIdentifier?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let titleText = candidate.title ?? ""

        let snapshot = stateLock.withLock { $0 }
        var matched: [(index: Int, rule: AppRoutingRule)] = []

        for (index, rule) in snapshot.routingRules.enumerated() where rule.isEnabled {
            if snapshot.invalidRegexRuleIDs.contains(rule.id) {
                continue
            }

            if rule.bundleIdentifier != "*" {
                guard let normalizedBundle,
                      !normalizedBundle.isEmpty,
                      normalizedBundle == rule.bundleIdentifier.lowercased() else {
                    continue
                }
            }

            if let requiredRole = rule.role, candidate.role != requiredRole {
                continue
            }

            if let requiredSubrole = rule.subrole, candidate.subrole != requiredSubrole {
                continue
            }

            if let regexBox = snapshot.compiledRegexes[rule.id] {
                let range = NSRange(titleText.startIndex..<titleText.endIndex, in: titleText)
                guard regexBox.regex.firstMatch(in: titleText, options: [], range: range) != nil else {
                    continue
                }
            }

            matched.append((index, rule))
        }

        guard let winner = matched.min(by: { lhs, rhs in
            if lhs.rule.priority != rhs.rule.priority {
                return lhs.rule.priority > rhs.rule.priority
            }
            let lhsSpecificity = lhs.rule.specificityScore
            let rhsSpecificity = rhs.rule.specificityScore
            if lhsSpecificity != rhsSpecificity {
                return lhsSpecificity > rhsSpecificity
            }
            return lhs.index < rhs.index
        }) else {
            return nil
        }

        let resolvedStageID = Self.resolveStageID(for: winner.rule, in: stages)
        return AppRoutingDecision(
            rule: winner.rule,
            resolvedStageID: resolvedStageID,
            preferredMode: winner.rule.preferredMode,
            preferredDisplayKey: winner.rule.preferredDisplayKey
        )
    }

    public func match(
        trackedWindow: TrackedWindow,
        stages: [Stage] = []
    ) -> AppRoutingDecision? {
        match(candidate: AppRoutingMatchCandidate(trackedWindow: trackedWindow), stages: stages)
    }

    public func match(
        identityRecord: WindowIdentityRecord,
        stages: [Stage] = []
    ) -> AppRoutingDecision? {
        match(candidate: AppRoutingMatchCandidate(identityRecord: identityRecord), stages: stages)
    }

    public static func resolveStageID(for rule: AppRoutingRule, in stages: [Stage]) -> StageID? {
        if let stageID = rule.targetStageID,
           stages.contains(where: { $0.id == stageID }) {
            return stageID
        }
        if let rawName = rule.targetStageName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawName.isEmpty {
            if let exact = stages.first(where: { $0.name == rawName }) {
                return exact.id
            }
            if let insensitive = stages.first(where: { $0.name.caseInsensitiveCompare(rawName) == .orderedSame }) {
                return insensitive.id
            }
        }
        return nil
    }

    // MARK: - Helpers

    private func commitState(_ nextState: State, persist: Bool) throws {
        if persist {
            let document = Self.makeDocument(from: nextState)
            try durableFile.writeAtomically(document, to: fileURL)
        }
        stateLock.withLock { $0 = nextState }
        let record = Self.makeRulesRecord(from: nextState)
        syncBehaviorRules(with: record)
    }

    private func syncBehaviorRules(with record: AppRoutingRulesRecord) {
        behaviorRules?.apply(rulesRecord: record)
        onRulesChanged?(record)
    }

    private func emptyState() -> State {
        State(
            routingRules: [],
            compiledRegexes: [:],
            invalidRegexRuleIDs: [],
            popupBundleIDs: [],
            stageExcludedBundleIDs: [],
            tileIgnoredBundleIDs: [],
            floatingBundleIDs: [],
            centeredBundleIDs: [],
            windowBehaviorRules: [],
            updatedAt: now()
        )
    }

    private func buildState(from document: AppRoutingRulesDocument) -> State {
        var sanitizedRules: [AppRoutingRule] = []
        var compiled: [UUID: CompiledRegexBox] = [:]
        var invalidRegexes = Set<UUID>()

        for rawRule in document.routingRules {
            let trimmedBundle = rawRule.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBundle.isEmpty else {
                OpenStageLog.persistence.warning(
                    "Skipping routing rule \(rawRule.id.uuidString) with empty bundleIdentifier"
                )
                continue
            }

            let normalizedBundle = (trimmedBundle == "*") ? "*" : trimmedBundle.lowercased()
            let trimmedRegex = Self.trimOptional(rawRule.titleRegex)
            let sanitizedRule = AppRoutingRule(
                id: rawRule.id,
                bundleIdentifier: normalizedBundle,
                titleRegex: trimmedRegex,
                role: Self.trimOptional(rawRule.role),
                subrole: Self.trimOptional(rawRule.subrole),
                priority: rawRule.priority,
                targetStageID: rawRule.targetStageID,
                targetStageName: Self.trimOptional(rawRule.targetStageName),
                preferredMode: rawRule.preferredMode,
                preferredDisplayKey: Self.trimOptional(rawRule.preferredDisplayKey),
                isEnabled: rawRule.isEnabled
            )

            if let pattern = trimmedRegex {
                do {
                    let regex = try NSRegularExpression(pattern: pattern, options: [])
                    compiled[sanitizedRule.id] = CompiledRegexBox(regex: regex)
                } catch {
                    OpenStageLog.persistence.warning(
                        "Routing rule \(sanitizedRule.id.uuidString) has invalid regex '\(pattern)': \(error.localizedDescription)"
                    )
                    invalidRegexes.insert(sanitizedRule.id)
                }
            }

            sanitizedRules.append(sanitizedRule)
        }

        let sanitizedBehaviorRules: [WindowBehaviorRuleRecord] = document.windowBehaviorRules.compactMap { rawRule in
            do {
                return try Self.validateAndSanitizeWindowBehaviorRule(rawRule, timestamp: rawRule.updatedAt)
            } catch {
                OpenStageLog.persistence.warning(
                    "Skipping invalid window behavior rule \(rawRule.id.uuidString): \(error.localizedDescription)"
                )
                return nil
            }
        }

        return State(
            routingRules: sanitizedRules,
            compiledRegexes: compiled,
            invalidRegexRuleIDs: invalidRegexes,
            popupBundleIDs: Self.normalizeBundleIDList(document.popupBundleIDs),
            stageExcludedBundleIDs: Self.normalizeBundleIDList(document.stageExcludedBundleIDs),
            tileIgnoredBundleIDs: Self.normalizeBundleIDList(document.tileIgnoredBundleIDs),
            floatingBundleIDs: Self.normalizeBundleIDList(document.floatingBundleIDs),
            centeredBundleIDs: Self.normalizeBundleIDList(document.centeredBundleIDs),
            windowBehaviorRules: sanitizedBehaviorRules,
            updatedAt: document.updatedAt
        )
    }

    private static func validateAndSanitizeWindowBehaviorRule(
        _ rule: WindowBehaviorRuleRecord,
        timestamp: Date
    ) throws -> WindowBehaviorRuleRecord {
        let trimmedBundle = rule.appBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBundle.isEmpty else {
            throw AppRoutingRuleError.emptyBundleIdentifier
        }
        let normalizedBundle = (trimmedBundle == "*") ? "*" : trimmedBundle.lowercased()
        let trimmedAppName = trimOptional(rule.appName)
        let trimmedPattern = rule.titlePattern.trimmingCharacters(in: .whitespacesAndNewlines)

        if rule.titleMatchKind == .regex {
            guard !trimmedPattern.isEmpty else {
                throw AppRoutingRuleError.invalidTitleRegex(pattern: "", reason: "Pattern cannot be empty")
            }
            do {
                _ = try NSRegularExpression(pattern: trimmedPattern, options: [])
            } catch {
                throw AppRoutingRuleError.invalidTitleRegex(
                    pattern: trimmedPattern,
                    reason: error.localizedDescription
                )
            }
        }

        return WindowBehaviorRuleRecord(
            id: rule.id,
            appBundleID: normalizedBundle,
            appName: trimmedAppName,
            titleMatchKind: rule.titleMatchKind,
            titlePattern: rule.titleMatchKind == .any ? "" : (rule.titleMatchKind == .exact ? rule.titlePattern : trimmedPattern),
            behavior: rule.behavior,
            isEnabled: rule.isEnabled,
            createdAt: rule.createdAt,
            updatedAt: timestamp
        )
    }

    private static func validateAndSanitize(_ rule: AppRoutingRule) throws -> (AppRoutingRule, NSRegularExpression?) {
        let trimmedBundle = rule.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBundle.isEmpty else {
            throw AppRoutingRuleError.emptyBundleIdentifier
        }
        let normalizedBundle = (trimmedBundle == "*") ? "*" : trimmedBundle.lowercased()
        let trimmedRegex = trimOptional(rule.titleRegex)
        let trimmedRole = trimOptional(rule.role)
        let trimmedSubrole = trimOptional(rule.subrole)
        let trimmedStageName = trimOptional(rule.targetStageName)
        let trimmedDisplayKey = trimOptional(rule.preferredDisplayKey)

        guard rule.targetStageID != nil
            || trimmedStageName != nil
            || rule.preferredMode != nil
            || trimmedDisplayKey != nil else {
            throw AppRoutingRuleError.missingRoutingDestination
        }

        let compiledRegex: NSRegularExpression?
        if let trimmedRegex {
            do {
                compiledRegex = try NSRegularExpression(pattern: trimmedRegex, options: [])
            } catch {
                throw AppRoutingRuleError.invalidTitleRegex(
                    pattern: trimmedRegex,
                    reason: error.localizedDescription
                )
            }
        } else {
            compiledRegex = nil
        }

        let sanitized = AppRoutingRule(
            id: rule.id,
            bundleIdentifier: normalizedBundle,
            titleRegex: trimmedRegex,
            role: trimmedRole,
            subrole: trimmedSubrole,
            priority: rule.priority,
            targetStageID: rule.targetStageID,
            targetStageName: trimmedStageName,
            preferredMode: rule.preferredMode,
            preferredDisplayKey: trimmedDisplayKey,
            isEnabled: rule.isEnabled
        )
        return (sanitized, compiledRegex)
    }

    private static func trimOptional(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    public static func normalizeBundleIDList(_ bundleIDs: [String]) -> [String] {
        var seen = Set<String>()
        var normalized: [String] = []
        for raw in bundleIDs {
            let item = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !item.isEmpty && seen.insert(item).inserted {
                normalized.append(item)
            }
        }
        return normalized.sorted()
    }

    private static func makeDocument(from state: State) -> AppRoutingRulesDocument {
        AppRoutingRulesDocument(
            schemaVersion: AppRoutingRulesDocument.currentSchemaVersion,
            updatedAt: state.updatedAt,
            routingRules: state.routingRules,
            popupBundleIDs: state.popupBundleIDs,
            stageExcludedBundleIDs: state.stageExcludedBundleIDs,
            tileIgnoredBundleIDs: state.tileIgnoredBundleIDs,
            floatingBundleIDs: state.floatingBundleIDs,
            centeredBundleIDs: state.centeredBundleIDs,
            windowBehaviorRules: state.windowBehaviorRules
        )
    }

    private static func makeRulesRecord(from state: State) -> AppRoutingRulesRecord {
        AppRoutingRulesRecord(
            schemaVersion: AppRoutingRulesRecord.currentSchemaVersion,
            updatedAt: state.updatedAt,
            routingRules: state.routingRules.map(\.record),
            popupBundleIDs: state.popupBundleIDs,
            stageExcludedBundleIDs: state.stageExcludedBundleIDs,
            tileIgnoredBundleIDs: state.tileIgnoredBundleIDs,
            floatingBundleIDs: state.floatingBundleIDs,
            centeredBundleIDs: state.centeredBundleIDs,
            windowBehaviorRules: state.windowBehaviorRules
        )
    }
}
