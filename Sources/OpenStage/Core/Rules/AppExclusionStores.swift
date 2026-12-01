import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import Foundation
import os

/// Common interface for normalized bundle-identifier exclusion lists (`PopupApps`, `StageExcludedApps`, `TileIgnoredApps`).
public protocol AppBundleExclusionManaging: Sendable {
    func allBundleIDs() -> [String]
    func contains(bundleIdentifier: String?) -> Bool
    func matches(_ tracked: TrackedWindow) -> Bool
    func matches(_ candidate: WindowLayoutCandidate) -> Bool
    func add(bundleIdentifier: String, persist: Bool) throws
    func remove(bundleIdentifier: String, persist: Bool) throws
    func replaceAll(with bundleIDs: [String], persist: Bool) throws
}

private final class StandaloneExclusionBacking: @unchecked Sendable {
    private let stateLock: OSAllocatedUnfairLock<Set<String>>
    private let mutationLock = NSLock()
    private let onChange: (@Sendable ([String]) -> Void)?

    init(initialBundleIDs: [String], onChange: (@Sendable ([String]) -> Void)?) {
        let initial = Set(AppRoutingRuleStore.normalizeBundleIDList(initialBundleIDs))
        self.stateLock = OSAllocatedUnfairLock(initialState: initial)
        self.onChange = onChange
    }

    func allBundleIDs() -> [String] {
        stateLock.withLock { $0.sorted() }
    }

    func contains(_ normalized: String) -> Bool {
        stateLock.withLock { $0.contains(normalized) }
    }

    func add(_ normalized: String) {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        let sorted = stateLock.withLock { set -> [String] in
            set.insert(normalized)
            return set.sorted()
        }
        onChange?(sorted)
    }

    func remove(_ normalized: String) {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        let sorted = stateLock.withLock { set -> [String] in
            set.remove(normalized)
            return set.sorted()
        }
        onChange?(sorted)
    }

    func replaceAll(_ normalized: [String]) {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        stateLock.withLock { $0 = Set(normalized) }
        onChange?(normalized)
    }
}

private enum ExclusionStoreBacking {
    case ruleStore(AppRoutingRuleStore)
    case standalone(StandaloneExclusionBacking)
}

private enum ExclusionListSlot {
    case popup
    case stageExcluded
    case tileIgnored

    func read(from store: AppRoutingRuleStore) -> [String] {
        switch self {
        case .popup: return store.popupBundleIDs()
        case .stageExcluded: return store.stageExcludedBundleIDs()
        case .tileIgnored: return store.tileIgnoredBundleIDs()
        }
    }

    func write(_ bundleIDs: [String], to store: AppRoutingRuleStore, persist: Bool) throws {
        switch self {
        case .popup:
            try store.setPopupBundleIDs(bundleIDs, persist: persist)
        case .stageExcluded:
            try store.setStageExcludedBundleIDs(bundleIDs, persist: persist)
        case .tileIgnored:
            try store.setTileIgnoredBundleIDs(bundleIDs, persist: persist)
        }
    }

    func add(_ bundleID: String, to store: AppRoutingRuleStore, persist: Bool) throws {
        switch self {
        case .popup:
            try store.addPopupBundleID(bundleID, persist: persist)
        case .stageExcluded:
            try store.addStageExcludedBundleID(bundleID, persist: persist)
        case .tileIgnored:
            try store.addTileIgnoredBundleID(bundleID, persist: persist)
        }
    }

    func remove(_ bundleID: String, from store: AppRoutingRuleStore, persist: Bool) throws {
        switch self {
        case .popup:
            try store.removePopupBundleID(bundleID, persist: persist)
        case .stageExcluded:
            try store.removeStageExcludedBundleID(bundleID, persist: persist)
        case .tileIgnored:
            try store.removeTileIgnoredBundleID(bundleID, persist: persist)
        }
    }
}

private func normalizeExclusionBundleID(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
          !trimmed.isEmpty else {
        return nil
    }
    return trimmed
}

private func readExclusionList(backing: ExclusionStoreBacking, slot: ExclusionListSlot) -> [String] {
    switch backing {
    case let .ruleStore(store):
        return slot.read(from: store)
    case let .standalone(standalone):
        return standalone.allBundleIDs()
    }
}

private func containsExclusionBundleID(_ raw: String?, backing: ExclusionStoreBacking, slot: ExclusionListSlot) -> Bool {
    guard let normalized = normalizeExclusionBundleID(raw) else { return false }
    switch backing {
    case let .ruleStore(store):
        return slot.read(from: store).contains(normalized)
    case let .standalone(standalone):
        return standalone.contains(normalized)
    }
}

private func replaceExclusionList(
    with bundleIDs: [String],
    persist: Bool,
    backing: ExclusionStoreBacking,
    slot: ExclusionListSlot
) throws {
    let normalized = AppRoutingRuleStore.normalizeBundleIDList(bundleIDs)
    switch backing {
    case let .ruleStore(store):
        try slot.write(normalized, to: store, persist: persist)
    case let .standalone(standalone):
        standalone.replaceAll(normalized)
    }
}

private func addExclusionBundleID(
    _ raw: String,
    persist: Bool,
    backing: ExclusionStoreBacking,
    slot: ExclusionListSlot
) throws {
    guard let normalized = normalizeExclusionBundleID(raw) else { return }
    switch backing {
    case let .ruleStore(store):
        try slot.add(normalized, to: store, persist: persist)
    case let .standalone(standalone):
        standalone.add(normalized)
    }
}

private func removeExclusionBundleID(
    _ raw: String,
    persist: Bool,
    backing: ExclusionStoreBacking,
    slot: ExclusionListSlot
) throws {
    guard let normalized = normalizeExclusionBundleID(raw) else { return }
    switch backing {
    case let .ruleStore(store):
        try slot.remove(normalized, from: store, persist: persist)
    case let .standalone(standalone):
        standalone.remove(normalized)
    }
}

// MARK: - PopupApps

/// Manages transient popup / launcher / accessory apps excluded from Stage management and tiling.
public final class PopupApps: AppBundleExclusionManaging, @unchecked Sendable {
    public static let recommendedDefaultBundleIDs: [String] = [
        "com.apple.spotlight",
        "com.raycast.macos",
        "com.runningwithcrayons.alfred",
        "com.1password.1password-mini"
    ]

    private let backing: ExclusionStoreBacking

    public init(ruleStore: AppRoutingRuleStore) {
        self.backing = .ruleStore(ruleStore)
    }

    public init(
        initialBundleIDs: [String] = [],
        onChange: (@Sendable ([String]) -> Void)? = nil
    ) {
        self.backing = .standalone(StandaloneExclusionBacking(initialBundleIDs: initialBundleIDs, onChange: onChange))
    }

    public func allBundleIDs() -> [String] {
        readExclusionList(backing: backing, slot: .popup)
    }

    public func contains(bundleIdentifier: String?) -> Bool {
        containsExclusionBundleID(bundleIdentifier, backing: backing, slot: .popup)
    }

    public func matches(_ tracked: TrackedWindow) -> Bool {
        contains(bundleIdentifier: tracked.bundleIdentifier)
    }

    public func matches(_ candidate: WindowLayoutCandidate) -> Bool {
        contains(bundleIdentifier: candidate.bundleIdentifier)
    }

    public func add(bundleIdentifier: String, persist: Bool = true) throws {
        try addExclusionBundleID(bundleIdentifier, persist: persist, backing: backing, slot: .popup)
    }

    public func remove(bundleIdentifier: String, persist: Bool = true) throws {
        try removeExclusionBundleID(bundleIdentifier, persist: persist, backing: backing, slot: .popup)
    }

    public func replaceAll(with bundleIDs: [String], persist: Bool = true) throws {
        try replaceExclusionList(with: bundleIDs, persist: persist, backing: backing, slot: .popup)
    }

    public func restoreRecommendedDefaults(persist: Bool = true) throws {
        try replaceAll(with: Self.recommendedDefaultBundleIDs, persist: persist)
    }
}

// MARK: - StageExcludedApps

/// Manages applications completely excluded from OpenStage Stage assignment, stashing, and layout.
public final class StageExcludedApps: AppBundleExclusionManaging, @unchecked Sendable {
    public static let recommendedDefaultBundleIDs: [String] = [
        "com.apple.systemuiserver",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui"
    ]

    private let backing: ExclusionStoreBacking

    public init(ruleStore: AppRoutingRuleStore) {
        self.backing = .ruleStore(ruleStore)
    }

    public init(
        initialBundleIDs: [String] = [],
        onChange: (@Sendable ([String]) -> Void)? = nil
    ) {
        self.backing = .standalone(StandaloneExclusionBacking(initialBundleIDs: initialBundleIDs, onChange: onChange))
    }

    public func allBundleIDs() -> [String] {
        readExclusionList(backing: backing, slot: .stageExcluded)
    }

    public func contains(bundleIdentifier: String?) -> Bool {
        containsExclusionBundleID(bundleIdentifier, backing: backing, slot: .stageExcluded)
    }

    public func matches(_ tracked: TrackedWindow) -> Bool {
        contains(bundleIdentifier: tracked.bundleIdentifier)
    }

    public func matches(_ candidate: WindowLayoutCandidate) -> Bool {
        contains(bundleIdentifier: candidate.bundleIdentifier)
    }

    public func add(bundleIdentifier: String, persist: Bool = true) throws {
        try addExclusionBundleID(bundleIdentifier, persist: persist, backing: backing, slot: .stageExcluded)
    }

    public func remove(bundleIdentifier: String, persist: Bool = true) throws {
        try removeExclusionBundleID(bundleIdentifier, persist: persist, backing: backing, slot: .stageExcluded)
    }

    public func replaceAll(with bundleIDs: [String], persist: Bool = true) throws {
        try replaceExclusionList(with: bundleIDs, persist: persist, backing: backing, slot: .stageExcluded)
    }

    public func restoreRecommendedDefaults(persist: Bool = true) throws {
        try replaceAll(with: Self.recommendedDefaultBundleIDs, persist: persist)
    }
}

// MARK: - TileIgnoredApps

/// Manages applications that remain managed by Stages and eligible for manual Snap,
/// while being skipped by automatic BSP/Bento/Tab tiling.
public final class TileIgnoredApps: AppBundleExclusionManaging, @unchecked Sendable {
    public static let recommendedDefaultBundleIDs: [String] = [
        "com.apple.calculator",
        "com.apple.stickies"
    ]

    private let backing: ExclusionStoreBacking

    public init(ruleStore: AppRoutingRuleStore) {
        self.backing = .ruleStore(ruleStore)
    }

    public init(
        initialBundleIDs: [String] = [],
        onChange: (@Sendable ([String]) -> Void)? = nil
    ) {
        self.backing = .standalone(StandaloneExclusionBacking(initialBundleIDs: initialBundleIDs, onChange: onChange))
    }

    public func allBundleIDs() -> [String] {
        readExclusionList(backing: backing, slot: .tileIgnored)
    }

    public func contains(bundleIdentifier: String?) -> Bool {
        containsExclusionBundleID(bundleIdentifier, backing: backing, slot: .tileIgnored)
    }

    public func matches(_ tracked: TrackedWindow) -> Bool {
        contains(bundleIdentifier: tracked.bundleIdentifier)
    }

    public func matches(_ candidate: WindowLayoutCandidate) -> Bool {
        contains(bundleIdentifier: candidate.bundleIdentifier)
    }

    public func add(bundleIdentifier: String, persist: Bool = true) throws {
        try addExclusionBundleID(bundleIdentifier, persist: persist, backing: backing, slot: .tileIgnored)
    }

    public func remove(bundleIdentifier: String, persist: Bool = true) throws {
        try removeExclusionBundleID(bundleIdentifier, persist: persist, backing: backing, slot: .tileIgnored)
    }

    public func replaceAll(with bundleIDs: [String], persist: Bool = true) throws {
        try replaceExclusionList(with: bundleIDs, persist: persist, backing: backing, slot: .tileIgnored)
    }

    public func restoreRecommendedDefaults(persist: Bool = true) throws {
        try replaceAll(with: Self.recommendedDefaultBundleIDs, persist: persist)
    }
}

// MARK: - StageManager Integration Policy

/// Connects `AppRoutingRuleStore`, `PopupApps`, and `StageExcludedApps` to `StageManager`
/// via `StageWindowPolicyProviding`, without modifying `StageManager.swift` or `WindowBehaviorRules.swift`.
public final class RuleBackedStageWindowPolicy: StageWindowPolicyProviding, @unchecked Sendable {
    public let ruleStore: AppRoutingRuleStore
    public let popupApps: PopupApps
    public let stageExcludedApps: StageExcludedApps
    private let sharedBundleIDsLock: OSAllocatedUnfairLock<Set<String>>

    public init(
        ruleStore: AppRoutingRuleStore,
        popupApps: PopupApps? = nil,
        stageExcludedApps: StageExcludedApps? = nil,
        sharedBundleIDs: [String] = []
    ) {
        self.ruleStore = ruleStore
        self.popupApps = popupApps ?? PopupApps(ruleStore: ruleStore)
        self.stageExcludedApps = stageExcludedApps ?? StageExcludedApps(ruleStore: ruleStore)
        self.sharedBundleIDsLock = OSAllocatedUnfairLock(
            initialState: Set(AppRoutingRuleStore.normalizeBundleIDList(sharedBundleIDs))
        )
    }

    public func setSharedBundleIDs(_ bundleIDs: [String]) {
        let normalized = Set(AppRoutingRuleStore.normalizeBundleIDList(bundleIDs))
        sharedBundleIDsLock.withLock { $0 = normalized }
    }

    public func sharedBundleIDs() -> [String] {
        sharedBundleIDsLock.withLock { $0.sorted() }
    }

    public func shouldManageWindow(_ tracked: TrackedWindow) -> Bool {
        guard tracked.windowID.rawValue != 0 else { return false }
        if tracked.pid == ProcessInfo.processInfo.processIdentifier
            || tracked.bundleIdentifier?.lowercased() == "com.openstage.macos" {
            return false
        }
        if WindowBehaviorRules.isExcludedSubrole(tracked.fingerprint.subrole) {
            return false
        }
        if WindowBehaviorRules.isHelperOrBackgroundBundleID(tracked.bundleIdentifier) {
            return false
        }
        if LiveAXClient.isSmallTransientDialogOrBubble(
            subrole: tracked.fingerprint.subrole,
            bundleIdentifier: tracked.bundleIdentifier,
            frame: tracked.frame,
            isMain: tracked.isMain,
            isMinimized: tracked.isMinimized,
            isFullscreen: tracked.isFullscreen
        ) {
            return false
        }
        if !tracked.isMinimized && !tracked.isFullscreen
            && (tracked.frame.width < 80 || tracked.frame.height < 60) {
            return false
        }
        if popupApps.matches(tracked) {
            return false
        }
        if stageExcludedApps.matches(tracked) {
            return false
        }
        return true
    }

    public func isWindowSharedAcrossStages(_ tracked: TrackedWindow) -> Bool {
        guard let normalized = normalizeExclusionBundleID(tracked.bundleIdentifier) else {
            return false
        }
        return sharedBundleIDsLock.withLock { $0.contains(normalized) }
    }

    public func isStageExcluded(bundleIdentifier: String?) -> Bool {
        stageExcludedApps.contains(bundleIdentifier: bundleIdentifier)
    }

    public func preferredStageTarget(for tracked: TrackedWindow, stages: [Stage]) -> StageID? {
        ruleStore.match(trackedWindow: tracked, stages: stages)?.resolvedStageID
    }

    public func syncBehaviorRules(_ behaviorRules: WindowBehaviorRules) {
        ruleStore.syncBehaviorRules(behaviorRules)
    }
}
