import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation
import os

/// Side-by-side 2-tab Split View pair inside a `NativeTabGroup` (#14).
public struct NativeTabSplitPair: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var leftWindowID: WindowID
    public var rightWindowID: WindowID
    public var ratio: Double

    public static let minRatio: Double = 0.2
    public static let maxRatio: Double = 0.8

    public static func clampRatio(_ ratio: Double) -> Double {
        guard ratio.isFinite else { return 0.5 }
        return min(max(ratio, minRatio), maxRatio)
    }

    public init(
        id: UUID = UUID(),
        leftWindowID: WindowID,
        rightWindowID: WindowID,
        ratio: Double = 0.5
    ) {
        self.id = id
        self.leftWindowID = leftWindowID
        self.rightWindowID = rightWindowID
        self.ratio = Self.clampRatio(ratio)
    }
}

/// Represents a floating tab group of native windows sharing a common CG/AX frame.
public struct NativeTabGroup: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var displayStableKey: String
    public var frame: CGRect
    public var windowIDs: [WindowID]
    public var activeWindowID: WindowID?
    public var splitPairs: [NativeTabSplitPair]

    private enum CodingKeys: String, CodingKey {
        case id
        case displayStableKey
        case frame
        case windowIDs
        case activeWindowID
        case splitPairs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(UUID.self, forKey: .id)
        let displayStableKey = try c.decode(String.self, forKey: .displayStableKey)
        let frame = try c.decode(CGRect.self, forKey: .frame)
        let windowIDs = try c.decode([WindowID].self, forKey: .windowIDs)
        let activeWindowID = try c.decodeIfPresent(WindowID.self, forKey: .activeWindowID)
        let splitPairs = try c.decodeIfPresent([NativeTabSplitPair].self, forKey: .splitPairs) ?? []
        self.init(
            id: id,
            displayStableKey: displayStableKey,
            frame: frame,
            windowIDs: windowIDs,
            activeWindowID: activeWindowID,
            splitPairs: splitPairs
        )
    }

    public init(
        id: UUID = UUID(),
        displayStableKey: String,
        frame: CGRect,
        windowIDs: [WindowID],
        activeWindowID: WindowID? = nil,
        splitPairs: [NativeTabSplitPair] = []
    ) {
        self.id = id
        self.displayStableKey = displayStableKey
        self.frame = frame

        var seen = Set<WindowID>()
        var unique: [WindowID] = []
        for wid in windowIDs where seen.insert(wid).inserted {
            unique.append(wid)
        }
        self.windowIDs = unique
        if let activeWindowID, seen.contains(activeWindowID) {
            self.activeWindowID = activeWindowID
        } else {
            self.activeWindowID = unique.first
        }
        self.splitPairs = splitPairs.filter {
            $0.leftWindowID != $0.rightWindowID && seen.contains($0.leftWindowID) && seen.contains($0.rightWindowID)
        }
    }
}

/// Errors thrown by `NativeTabGroupController` on invalid group or tab mutations.
public enum NativeTabGroupError: Error, Sendable, Equatable, LocalizedError {
    case groupNotFound(UUID)
    case windowNotInGroup(WindowID)
    case insufficientWindows
    case invalidIndex(Int)
    case windowAlreadyGrouped(WindowID)
    case cannotMergeSameGroup(UUID)
    case splitPairNotFound(UUID)
    case splitTooWide(minCombinedWidth: CGFloat, availableWidth: CGFloat)

    public var errorDescription: String? {
        switch self {
        case let .groupNotFound(id):
            return "Native tab group \(id.uuidString) was not found."
        case let .windowNotInGroup(windowID):
            return "Window \(windowID.rawValue) is not part of a native tab group."
        case .insufficientWindows:
            return "A native tab group requires at least two unique windows."
        case let .invalidIndex(index):
            return "Tab index \(index) is out of bounds."
        case let .windowAlreadyGrouped(windowID):
            return "Window \(windowID.rawValue) already belongs to another tab group."
        case let .cannotMergeSameGroup(id):
            return "Cannot merge tab group \(id.uuidString) into itself."
        case let .splitPairNotFound(pairID):
            return "Native split pair \(pairID.uuidString) was not found."
        case let .splitTooWide(minCombinedWidth, availableWidth):
            return "Windows require \(Int(minCombinedWidth))pt width to split side by side, exceeding available \(Int(availableWidth))pt."
        }
    }
}

/// Outcome produced when a window leaves a tab group (either via removal, close, or tear-off).
public enum NativeTabGroupRemovalOutcome: Sendable, Equatable {
    case updatedGroup(NativeTabGroup)
    case dissolved(groupID: UUID, remainingWindowID: WindowID?)
}

/// Computed frame synchronization plan for all windows inside a `NativeTabGroup`.
public struct NativeTabFrameSyncResult: Sendable, Equatable {
    public let group: NativeTabGroup
    public let mutations: [WindowFrameMutation]
    public let activeWindowID: WindowID?
    public let inactiveWindowIDs: [WindowID]

    public init(
        group: NativeTabGroup,
        mutations: [WindowFrameMutation],
        activeWindowID: WindowID?,
        inactiveWindowIDs: [WindowID]
    ) {
        self.group = group
        self.mutations = mutations
        self.activeWindowID = activeWindowID
        self.inactiveWindowIDs = inactiveWindowIDs
    }
}

/// Result of detaching a single tab into an independent floating frame.
public struct NativeTabDetachResult: Sendable, Equatable {
    public let detachedWindowID: WindowID
    public let newFrame: CGRect
    public let mutation: WindowFrameMutation
    public let removalOutcome: NativeTabGroupRemovalOutcome

    public init(
        detachedWindowID: WindowID,
        newFrame: CGRect,
        mutation: WindowFrameMutation,
        removalOutcome: NativeTabGroupRemovalOutcome
    ) {
        self.detachedWindowID = detachedWindowID
        self.newFrame = newFrame
        self.mutation = mutation
        self.removalOutcome = removalOutcome
    }
}

/// Thread-safe controller managing floating `NativeTabGroup` instances, tab ordering,
/// merging, detachment, window-close cleanup, and `WindowFrameApplying` synchronization.
public final class NativeTabGroupController: @unchecked Sendable {
    private struct State: Sendable {
        var groupsByID: [UUID: NativeTabGroup] = [:]
        var groupOrder: [UUID] = []
        var groupIDByWindowID: [WindowID: UUID] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(initialGroups: [NativeTabGroup] = []) {
        if !initialGroups.isEmpty {
            lock.withLock { state in
                for group in initialGroups {
                    guard state.groupsByID[group.id] == nil else { continue }
                    let availableWindows = group.windowIDs.filter { state.groupIDByWindowID[$0] == nil }
                    let normalized = NativeTabGroup(
                        id: group.id,
                        displayStableKey: group.displayStableKey,
                        frame: group.frame,
                        windowIDs: availableWindows,
                        activeWindowID: group.activeWindowID,
                        splitPairs: group.splitPairs
                    )
                    guard normalized.windowIDs.count >= 2 else { continue }
                    state.groupsByID[normalized.id] = normalized
                    state.groupOrder.append(normalized.id)
                    for wid in normalized.windowIDs {
                        state.groupIDByWindowID[wid] = normalized.id
                    }
                }
            }
        }
    }

    // MARK: - Queries

    public func allGroups() -> [NativeTabGroup] {
        lock.withLock { state in
            state.groupOrder.compactMap { state.groupsByID[$0] }
        }
    }

    public func group(id: UUID) -> NativeTabGroup? {
        lock.withLock { $0.groupsByID[id] }
    }

    public func group(containing windowID: WindowID) -> NativeTabGroup? {
        lock.withLock { state in
            guard let gid = state.groupIDByWindowID[windowID] else { return nil }
            return state.groupsByID[gid]
        }
    }

    public func isWindowGrouped(_ windowID: WindowID) -> Bool {
        lock.withLock { $0.groupIDByWindowID[windowID] != nil }
    }

    // MARK: - Split View Inside NativeStack (#14)

    public func splitPair(containing windowID: WindowID, inGroup groupID: UUID) -> NativeTabSplitPair? {
        lock.withLock { state in
            state.groupsByID[groupID]?.splitPairs.first {
                $0.leftWindowID == windowID || $0.rightWindowID == windowID
            }
        }
    }

    @discardableResult
    public func openSplitPair(
        leftWindowID: WindowID,
        rightWindowID: WindowID,
        inGroup groupID: UUID,
        availableWidth: CGFloat? = nil,
        minCombinedWidth: CGFloat = 640,
        ratio: Double = 0.5
    ) throws -> (group: NativeTabGroup, pair: NativeTabSplitPair) {
        guard leftWindowID != rightWindowID else {
            throw NativeTabGroupError.insufficientWindows
        }
        if let availableWidth, availableWidth > 0, minCombinedWidth > availableWidth {
            throw NativeTabGroupError.splitTooWide(minCombinedWidth: minCombinedWidth, availableWidth: availableWidth)
        }
        return try lock.withLock { state in
            guard var group = state.groupsByID[groupID] else {
                throw NativeTabGroupError.groupNotFound(groupID)
            }
            guard group.windowIDs.contains(leftWindowID) else {
                throw NativeTabGroupError.windowNotInGroup(leftWindowID)
            }
            guard group.windowIDs.contains(rightWindowID) else {
                throw NativeTabGroupError.windowNotInGroup(rightWindowID)
            }
            group.splitPairs.removeAll {
                $0.leftWindowID == leftWindowID || $0.rightWindowID == leftWindowID
                    || $0.leftWindowID == rightWindowID || $0.rightWindowID == rightWindowID
            }
            let pair = NativeTabSplitPair(
                leftWindowID: leftWindowID,
                rightWindowID: rightWindowID,
                ratio: ratio
            )
            group.splitPairs.append(pair)
            group.activeWindowID = leftWindowID
            state.groupsByID[groupID] = group
            return (group, pair)
        }
    }

    @discardableResult
    public func resizeSplitPair(
        pairID: UUID,
        ratio: Double,
        inGroup groupID: UUID
    ) throws -> NativeTabGroup {
        try lock.withLock { state in
            guard var group = state.groupsByID[groupID] else {
                throw NativeTabGroupError.groupNotFound(groupID)
            }
            guard let idx = group.splitPairs.firstIndex(where: { $0.id == pairID }) else {
                throw NativeTabGroupError.splitPairNotFound(pairID)
            }
            group.splitPairs[idx].ratio = NativeTabSplitPair.clampRatio(ratio)
            state.groupsByID[groupID] = group
            return group
        }
    }

    @discardableResult
    public func evenOutSplitPair(pairID: UUID, inGroup groupID: UUID) throws -> NativeTabGroup {
        try resizeSplitPair(pairID: pairID, ratio: 0.5, inGroup: groupID)
    }

    @discardableResult
    public func closeSplitPair(pairID: UUID, inGroup groupID: UUID) throws -> NativeTabGroup {
        try lock.withLock { state in
            guard var group = state.groupsByID[groupID] else {
                throw NativeTabGroupError.groupNotFound(groupID)
            }
            let before = group.splitPairs.count
            group.splitPairs.removeAll { $0.id == pairID }
            guard group.splitPairs.count != before else {
                throw NativeTabGroupError.splitPairNotFound(pairID)
            }
            state.groupsByID[groupID] = group
            return group
        }
    }

    public static func resolvedSplitFrames(
        for pair: NativeTabSplitPair,
        in containerFrame: CGRect,
        gap: CGFloat = 0,
        dividerThickness: CGFloat = 10
    ) -> (left: CGRect, right: CGRect, divider: CGRect) {
        let (first, second, divider) = LayoutGeometry.splitRect(
            containerFrame,
            axis: .horizontal,
            ratio: CGFloat(NativeTabSplitPair.clampRatio(pair.ratio)),
            gap: gap,
            dividerThickness: max(dividerThickness, gap)
        )
        return (left: first, right: second, divider: divider)
    }

    // MARK: - Group Lifecycle

    /// Creates a new floating tab group containing at least 2 unique ungrouped windows.
    @discardableResult
    public func createGroup(
        id: UUID = UUID(),
        windowIDs: [WindowID],
        frame: CGRect,
        displayStableKey: String,
        activeWindowID: WindowID? = nil
    ) throws -> NativeTabGroup {
        let candidate = NativeTabGroup(
            id: id,
            displayStableKey: displayStableKey,
            frame: frame,
            windowIDs: windowIDs,
            activeWindowID: activeWindowID
        )
        guard candidate.windowIDs.count >= 2 else {
            throw NativeTabGroupError.insufficientWindows
        }

        return try lock.withLock { state in
            for wid in candidate.windowIDs {
                if state.groupIDByWindowID[wid] != nil {
                    throw NativeTabGroupError.windowAlreadyGrouped(wid)
                }
            }
            state.groupsByID[candidate.id] = candidate
            state.groupOrder.append(candidate.id)
            for wid in candidate.windowIDs {
                state.groupIDByWindowID[wid] = candidate.id
            }
            return candidate
        }
    }

    /// Adds `windowID` to `targetGroupID` (moving it cleanly out of any prior group).
    @discardableResult
    public func addWindow(
        _ windowID: WindowID,
        toGroup targetGroupID: UUID,
        atIndex index: Int? = nil,
        activate: Bool = true
    ) throws -> NativeTabGroup {
        try lock.withLock { state in
            guard state.groupsByID[targetGroupID] != nil else {
                throw NativeTabGroupError.groupNotFound(targetGroupID)
            }

            if let existingGroupID = state.groupIDByWindowID[windowID] {
                if existingGroupID == targetGroupID {
                    if let index {
                        var group = try Self.reorderWindowLocked(windowID, toIndex: index, inGroup: targetGroupID, state: &state)
                        if activate {
                            group.activeWindowID = windowID
                            state.groupsByID[targetGroupID] = group
                        }
                        return group
                    }
                    if activate, var group = state.groupsByID[targetGroupID] {
                        group.activeWindowID = windowID
                        state.groupsByID[targetGroupID] = group
                        return group
                    }
                    return state.groupsByID[targetGroupID]!
                } else {
                    _ = Self.removeWindowLocked(windowID, state: &state)
                }
            }

            guard var targetGroup = state.groupsByID[targetGroupID] else {
                throw NativeTabGroupError.groupNotFound(targetGroupID)
            }
            let insertionIndex: Int
            if let index {
                guard index >= 0 && index <= targetGroup.windowIDs.count else {
                    throw NativeTabGroupError.invalidIndex(index)
                }
                insertionIndex = index
            } else {
                insertionIndex = targetGroup.windowIDs.count
            }

            targetGroup.windowIDs.insert(windowID, at: insertionIndex)
            if activate || targetGroup.activeWindowID == nil {
                targetGroup.activeWindowID = windowID
            }
            state.groupsByID[targetGroupID] = targetGroup
            state.groupIDByWindowID[windowID] = targetGroupID
            return targetGroup
        }
    }

    /// Removes `windowID` from its group, dissolving the group if fewer than 2 windows remain.
    @discardableResult
    public func removeWindow(_ windowID: WindowID) throws -> NativeTabGroupRemovalOutcome {
        try lock.withLock { state in
            guard let outcome = Self.removeWindowLocked(windowID, state: &state) else {
                throw NativeTabGroupError.windowNotInGroup(windowID)
            }
            return outcome
        }
    }

    /// Handles an external window close event; dissolves or shifts active tab cleanly.
    @discardableResult
    public func handleWindowClosed(_ windowID: WindowID) -> NativeTabGroupRemovalOutcome? {
        lock.withLock { state in
            Self.removeWindowLocked(windowID, state: &state)
        }
    }

    /// Switches the active tab in `groupID`.
    @discardableResult
    public func switchTab(to windowID: WindowID, inGroup groupID: UUID) throws -> NativeTabGroup {
        try lock.withLock { state in
            guard var group = state.groupsByID[groupID] else {
                throw NativeTabGroupError.groupNotFound(groupID)
            }
            guard group.windowIDs.contains(windowID) else {
                throw NativeTabGroupError.windowNotInGroup(windowID)
            }
            group.activeWindowID = windowID
            state.groupsByID[groupID] = group
            return group
        }
    }

    /// Cycles to the next or previous tab inside `groupID`.
    @discardableResult
    public func cycleTab(next: Bool, inGroup groupID: UUID) throws -> NativeTabGroup {
        try lock.withLock { state in
            guard var group = state.groupsByID[groupID] else {
                throw NativeTabGroupError.groupNotFound(groupID)
            }
            guard !group.windowIDs.isEmpty else {
                throw NativeTabGroupError.insufficientWindows
            }
            let currentIndex = group.activeWindowID.flatMap { group.windowIDs.firstIndex(of: $0) } ?? 0
            let count = group.windowIDs.count
            let nextIndex = next
                ? (currentIndex + 1) % count
                : (currentIndex - 1 + count) % count
            group.activeWindowID = group.windowIDs[nextIndex]
            state.groupsByID[groupID] = group
            return group
        }
    }

    /// Reorders `windowID` to `newIndex` inside `groupID`.
    @discardableResult
    public func reorderTab(_ windowID: WindowID, toIndex newIndex: Int, inGroup groupID: UUID) throws -> NativeTabGroup {
        try lock.withLock { state in
            try Self.reorderWindowLocked(windowID, toIndex: newIndex, inGroup: groupID, state: &state)
        }
    }

    /// Merges all windows from `sourceID` into `targetID`, preserving `targetID`'s frame and dissolving `sourceID`.
    @discardableResult
    public func mergeGroups(sourceID: UUID, into targetID: UUID, activateMergedFirst: Bool = false) throws -> NativeTabGroup {
        guard sourceID != targetID else {
            throw NativeTabGroupError.cannotMergeSameGroup(sourceID)
        }

        return try lock.withLock { state in
            guard let source = state.groupsByID[sourceID] else {
                throw NativeTabGroupError.groupNotFound(sourceID)
            }
            guard var target = state.groupsByID[targetID] else {
                throw NativeTabGroupError.groupNotFound(targetID)
            }

            var existingSet = Set(target.windowIDs)
            for wid in source.windowIDs {
                if existingSet.insert(wid).inserted {
                    target.windowIDs.append(wid)
                }
                state.groupIDByWindowID[wid] = targetID
            }

            var splitPairedWindowIDs = Set(target.splitPairs.flatMap { [$0.leftWindowID, $0.rightWindowID] })
            for pair in source.splitPairs {
                if !splitPairedWindowIDs.contains(pair.leftWindowID),
                   !splitPairedWindowIDs.contains(pair.rightWindowID),
                   target.windowIDs.contains(pair.leftWindowID),
                   target.windowIDs.contains(pair.rightWindowID) {
                    target.splitPairs.append(pair)
                    splitPairedWindowIDs.insert(pair.leftWindowID)
                    splitPairedWindowIDs.insert(pair.rightWindowID)
                }
            }

            if activateMergedFirst, let mergedActive = source.activeWindowID ?? source.windowIDs.first {
                target.activeWindowID = mergedActive
            } else if target.activeWindowID == nil {
                target.activeWindowID = target.windowIDs.first
            }

            state.groupsByID.removeValue(forKey: sourceID)
            state.groupOrder.removeAll { $0 == sourceID }
            state.groupsByID[targetID] = target
            return target
        }
    }

    /// Restores captured `NativeTabGroup` snapshots scoped to `scopedWindowIDs` (e.g. during Layout Undo).
    public func restoreGroups(
        scopedToWindowIDs scopedWindowIDs: Set<WindowID>,
        from snapshots: [NativeTabGroup]
    ) {
        lock.withLock { state in
            let currentIDsToRemove = state.groupsByID.values.compactMap { group -> UUID? in
                group.windowIDs.contains(where: { scopedWindowIDs.contains($0) }) ? group.id : nil
            }
            for gid in currentIDsToRemove {
                if let removed = state.groupsByID.removeValue(forKey: gid) {
                    for wid in removed.windowIDs where state.groupIDByWindowID[wid] == gid {
                        state.groupIDByWindowID.removeValue(forKey: wid)
                    }
                }
                state.groupOrder.removeAll { $0 == gid }
            }

            for group in snapshots {
                let matchingWindows = group.windowIDs.filter { scopedWindowIDs.contains($0) }
                guard matchingWindows.count >= 2 else { continue }
                for wid in matchingWindows where state.groupIDByWindowID[wid] != nil {
                    _ = Self.removeWindowLocked(wid, state: &state)
                }
                let restoredActive = group.activeWindowID.flatMap { matchingWindows.contains($0) ? $0 : nil } ?? matchingWindows.first
                let restoredPairs = group.splitPairs.filter {
                    matchingWindows.contains($0.leftWindowID) && matchingWindows.contains($0.rightWindowID)
                }
                let restoredGroup = NativeTabGroup(
                    id: group.id,
                    displayStableKey: group.displayStableKey,
                    frame: group.frame,
                    windowIDs: matchingWindows,
                    activeWindowID: restoredActive,
                    splitPairs: restoredPairs
                )
                state.groupsByID[restoredGroup.id] = restoredGroup
                if !state.groupOrder.contains(restoredGroup.id) {
                    state.groupOrder.append(restoredGroup.id)
                }
                for wid in restoredGroup.windowIDs {
                    state.groupIDByWindowID[wid] = restoredGroup.id
                }
            }
        }
    }

    /// Detaches `windowID` out of its group into `newFrame` and returns the frame mutation + removal outcome.
    public func detachWindow(_ windowID: WindowID, newFrame: CGRect) throws -> NativeTabDetachResult {
        try lock.withLock { state in
            guard let outcome = Self.removeWindowLocked(windowID, state: &state) else {
                throw NativeTabGroupError.windowNotInGroup(windowID)
            }
            return NativeTabDetachResult(
                detachedWindowID: windowID,
                newFrame: newFrame,
                mutation: WindowFrameMutation(windowID: windowID, frame: newFrame, animated: false),
                removalOutcome: outcome
            )
        }
    }

    /// Updates `groupID`'s frame (and optionally displayStableKey) and builds frame mutations for all member windows.
    public func syncGroupFrame(
        _ groupID: UUID,
        to frame: CGRect,
        displayStableKey: String? = nil,
        animated: Bool = false
    ) throws -> NativeTabFrameSyncResult {
        try lock.withLock { state in
            guard var group = state.groupsByID[groupID] else {
                throw NativeTabGroupError.groupNotFound(groupID)
            }
            group.frame = frame
            if let displayStableKey {
                group.displayStableKey = displayStableKey
            }
            state.groupsByID[groupID] = group

            let mutations: [WindowFrameMutation] = group.windowIDs.map { wid in
                if let pair = group.splitPairs.first(where: { $0.leftWindowID == wid || $0.rightWindowID == wid }) {
                    let split = Self.resolvedSplitFrames(for: pair, in: frame)
                    let targetRect = pair.leftWindowID == wid ? split.left : split.right
                    return WindowFrameMutation(windowID: wid, frame: targetRect, animated: animated)
                }
                return WindowFrameMutation(windowID: wid, frame: frame, animated: animated)
            }
            let active = group.activeWindowID
            let inactive = group.windowIDs.filter { $0 != active }
            return NativeTabFrameSyncResult(
                group: group,
                mutations: mutations,
                activeWindowID: active,
                inactiveWindowIDs: inactive
            )
        }
    }

    // MARK: - WindowFrameApplying Coordination

    /// Applies `groupID`'s frame to all member windows and raises/focuses the active tab.
    @discardableResult
    public func applyGroupFrame(
        _ groupID: UUID,
        to frame: CGRect,
        displayStableKey: String? = nil,
        animated: Bool = false,
        using applier: any WindowFrameApplying
    ) async throws -> NativeTabFrameSyncResult {
        let sync = try syncGroupFrame(groupID, to: frame, displayStableKey: displayStableKey, animated: animated)
        _ = try await applier.applyBatchFrames(sync.mutations)
        if let active = sync.activeWindowID {
            try await applier.raiseWindow(active)
            try await applier.focusWindow(active)
        }
        return sync
    }

    /// Switches active tab to `windowID` inside `groupID`, aligns frames if needed, and focuses it.
    @discardableResult
    public func activateTab(
        _ windowID: WindowID,
        inGroup groupID: UUID,
        using applier: any WindowFrameApplying
    ) async throws -> NativeTabGroup {
        let group = try switchTab(to: windowID, inGroup: groupID)
        if let pair = group.splitPairs.first(where: { $0.leftWindowID == windowID || $0.rightWindowID == windowID }) {
            let splitFrames = Self.resolvedSplitFrames(for: pair, in: group.frame)
            _ = try await applier.applyBatchFrames([
                WindowFrameMutation(windowID: pair.leftWindowID, frame: splitFrames.left, animated: false),
                WindowFrameMutation(windowID: pair.rightWindowID, frame: splitFrames.right, animated: false)
            ])
            let partnerID = pair.leftWindowID == windowID ? pair.rightWindowID : pair.leftWindowID
            try await applier.raiseWindow(partnerID)
            try await applier.raiseWindow(windowID)
            try await applier.focusWindow(windowID)
        } else {
            _ = try await applier.applyFrame(group.frame, to: windowID, animated: false)
            try await applier.raiseWindow(windowID)
            try await applier.focusWindow(windowID)
        }
        return group
    }

    /// Detaches `windowID` to `newFrame` and applies the new frame via `WindowFrameApplying`.
    @discardableResult
    public func detachWindow(
        _ windowID: WindowID,
        newFrame: CGRect,
        animated: Bool = false,
        using applier: any WindowFrameApplying
    ) async throws -> NativeTabDetachResult {
        let result = try detachWindow(windowID, newFrame: newFrame)
        _ = try await applier.applyFrame(newFrame, to: windowID, animated: animated)
        try await applier.focusWindow(windowID)
        return result
    }

    // MARK: - Locked Helpers

    private static func reorderWindowLocked(
        _ windowID: WindowID,
        toIndex newIndex: Int,
        inGroup groupID: UUID,
        state: inout State
    ) throws -> NativeTabGroup {
        guard var group = state.groupsByID[groupID] else {
            throw NativeTabGroupError.groupNotFound(groupID)
        }
        guard let currentIndex = group.windowIDs.firstIndex(of: windowID) else {
            throw NativeTabGroupError.windowNotInGroup(windowID)
        }
        guard newIndex >= 0 && newIndex < group.windowIDs.count else {
            throw NativeTabGroupError.invalidIndex(newIndex)
        }
        guard currentIndex != newIndex else {
            return group
        }
        group.windowIDs.remove(at: currentIndex)
        group.windowIDs.insert(windowID, at: newIndex)
        state.groupsByID[groupID] = group
        return group
    }

    private static func removeWindowLocked(
        _ windowID: WindowID,
        state: inout State
    ) -> NativeTabGroupRemovalOutcome? {
        guard let groupID = state.groupIDByWindowID.removeValue(forKey: windowID),
              var group = state.groupsByID[groupID],
              let removedIndex = group.windowIDs.firstIndex(of: windowID) else {
            return nil
        }

        group.windowIDs.remove(at: removedIndex)
        group.splitPairs.removeAll { $0.leftWindowID == windowID || $0.rightWindowID == windowID }

        if group.windowIDs.count < 2 {
            let remaining = group.windowIDs.first
            if let remaining {
                state.groupIDByWindowID.removeValue(forKey: remaining)
            }
            state.groupsByID.removeValue(forKey: groupID)
            state.groupOrder.removeAll { $0 == groupID }
            return .dissolved(groupID: groupID, remainingWindowID: remaining)
        }

        if group.activeWindowID == windowID {
            let fallbackIndex = min(removedIndex, group.windowIDs.count - 1)
            group.activeWindowID = group.windowIDs[fallbackIndex]
        }
        state.groupsByID[groupID] = group
        return .updatedGroup(group)
    }
}

public typealias NativeTabGroupManager = NativeTabGroupController
