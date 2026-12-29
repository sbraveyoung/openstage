import OpenStagePersistence
import CoreGraphics
import Foundation
import os

/// High-level `WindowFrameApplying` facade combining per-PID `AppAXThreadScheduling`,
/// `EnhancedUILeasing` (Red Line 2), and `AXReadBudget`.
public final class WindowAccessibility: WindowFrameApplying, @unchecked Sendable {
    private let axClient: any AXClientProviding
    private let scheduler: any AppAXThreadScheduling
    private let enhancedUICoordinator: any EnhancedUILeasing
    private let readBudget: AXReadBudget
    private let pidLookup: @Sendable (WindowID) -> pid_t?
    private let windowToPIDLock = OSAllocatedUnfairLock(initialState: [WindowID: pid_t]())

    public init(
        axClient: any AXClientProviding,
        scheduler: any AppAXThreadScheduling,
        enhancedUICoordinator: any EnhancedUILeasing,
        readBudget: AXReadBudget = AXReadBudget(),
        pidLookup: @escaping @Sendable (WindowID) -> pid_t? = WindowAccessibility.liveWindowServerPIDLookup
    ) {
        self.axClient = axClient
        self.scheduler = scheduler
        self.enhancedUICoordinator = enhancedUICoordinator
        self.readBudget = readBudget
        self.pidLookup = pidLookup
    }

    public var usesLiveAXClient: Bool {
        axClient is LiveAXClient
    }

    public func invalidateLayerZeroEntriesCache() {
        (axClient as? LiveAXClient)?.invalidateLayerZeroEntriesCache()
    }

    public func registerWindows(_ snapshots: [AXWindowSnapshot]) {
        windowToPIDLock.withLock { map in
            for snapshot in snapshots {
                map[snapshot.windowID] = snapshot.pid
            }
        }
    }

    public func registerWindow(_ windowID: WindowID, pid: pid_t) {
        windowToPIDLock.withLock { $0[windowID] = pid }
    }

    public func enumerateWindows(pid: pid_t) async throws -> [AXWindowSnapshot] {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return [] }
        if let retryAfter = scheduler.cooldownRemaining(for: pid) {
            throw AXClientError.processInCooldown(pid: pid, retryAfter: retryAfter)
        }
        if case let .exhausted(retryAfter) = readBudget.tryConsume(pid: pid) {
            throw AXClientError.readBudgetExhausted(pid: pid, retryAfter: retryAfter)
        }
        let client = self.axClient
        let snapshots = try await scheduler.schedule(for: pid) {
            try client.enumerateWindows(pid: pid)
        }
        registerWindows(snapshots)
        return snapshots
    }

    public func readWindowSnapshot(windowID: WindowID, pid explicitPID: pid_t? = nil) async throws -> AXWindowSnapshot? {
        let pid = try explicitPID ?? resolvePID(for: windowID)
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        if case let .exhausted(retryAfter) = readBudget.tryConsume(pid: pid) {
            throw AXClientError.readBudgetExhausted(pid: pid, retryAfter: retryAfter)
        }
        registerWindow(windowID, pid: pid)
        let client = self.axClient
        return try await scheduler.schedule(for: pid) {
            try client.readWindowSnapshot(pid: pid, windowID: windowID)
        }
    }

    public func applyFrame(_ frame: CGRect, to windowID: WindowID, animated: Bool = false) async throws -> AXMutationResult {
        let pid = try resolvePID(for: windowID)
        return try await applyFrame(frame, to: windowID, pid: pid, animated: animated)
    }

    public func applyFrame(
        _ frame: CGRect,
        to windowID: WindowID,
        pid: pid_t,
        animated: Bool = false
    ) async throws -> AXMutationResult {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else {
            return AXMutationResult(
                windowID: windowID,
                pid: pid,
                requestedFrame: frame,
                appliedFrame: frame,
                succeeded: false,
                durationNanoseconds: 0,
                error: .processNotFound(pid)
            )
        }
        registerWindow(windowID, pid: pid)
        let start = ContinuousClock.now
        let client = self.axClient
        let scheduler = self.scheduler

        let appliedFrame = try await enhancedUICoordinator.withLease(for: pid, freezeCompositor: false) {
            try await scheduler.schedule(for: pid) {
                try client.setWindowFrame(frame, pid: pid, windowID: windowID)
            }
        }

        let elapsed = Self.elapsedNanoseconds(since: start)
        return AXMutationResult(
            windowID: windowID,
            pid: pid,
            requestedFrame: frame,
            appliedFrame: appliedFrame,
            succeeded: true,
            durationNanoseconds: elapsed,
            error: nil
        )
    }

    public func applyFrameOneShot(
        _ frame: CGRect,
        positionOnly: Bool,
        to windowID: WindowID
    ) async throws -> AXMutationResult {
        let pid = try resolvePID(for: windowID)
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else {
            return AXMutationResult(
                windowID: windowID,
                pid: pid,
                requestedFrame: frame,
                appliedFrame: nil,
                succeeded: false,
                durationNanoseconds: 0,
                error: .processNotFound(pid)
            )
        }
        registerWindow(windowID, pid: pid)
        let start = ContinuousClock.now
        let client = self.axClient
        let scheduler = self.scheduler

        let applied: CGRect
        if positionOnly {
            applied = try await scheduler.schedule(for: pid) {
                try client.setWindowFrameOneShotUnchecked(
                    frame,
                    positionOnly: true,
                    pid: pid,
                    windowID: windowID
                )
            }
        } else {
            applied = try await enhancedUICoordinator.withLease(for: pid, freezeCompositor: false) {
                try await scheduler.schedule(for: pid) {
                    try client.setWindowFrameOneShotUnchecked(
                        frame,
                        positionOnly: false,
                        pid: pid,
                        windowID: windowID
                    )
                }
            }
        }

        let elapsed = Self.elapsedNanoseconds(since: start)
        return AXMutationResult(
            windowID: windowID,
            pid: pid,
            requestedFrame: frame,
            appliedFrame: applied,
            succeeded: true,
            durationNanoseconds: elapsed,
            error: nil
        )
    }

    public func applyBatchFrames(_ mutations: [WindowFrameMutation]) async throws -> [AXMutationResult] {
        try await applyBatchFrames(mutations, freezeCompositor: true)
    }

    public func applyBatchFrames(
        _ mutations: [WindowFrameMutation],
        freezeCompositor: Bool
    ) async throws -> [AXMutationResult] {
        try await applyBatchFrames(
            mutations,
            freezeCompositor: freezeCompositor,
            isIntermediateAnimationFrame: false
        )
    }

    public func applyBatchFrames(
        _ mutations: [WindowFrameMutation],
        freezeCompositor: Bool,
        isIntermediateAnimationFrame: Bool
    ) async throws -> [AXMutationResult] {
        guard !mutations.isEmpty else { return [] }

        var resolvedPIDs: [pid_t?] = Array(repeating: nil, count: mutations.count)
        var affectedPIDs = Set<pid_t>()

        let selfPID = ProcessInfo.processInfo.processIdentifier
        for (index, mutation) in mutations.enumerated() {
            if let pid = mutation.pid ?? lookupPID(for: mutation.windowID), pid > 0, pid != selfPID {
                resolvedPIDs[index] = pid
                affectedPIDs.insert(pid)
                registerWindow(mutation.windowID, pid: pid)
            }
        }

        let groupedByPID = Dictionary(grouping: mutations.indices.compactMap { idx -> (Int, WindowFrameMutation, pid_t)? in
            guard let pid = resolvedPIDs[idx] else { return nil }
            return (idx, mutations[idx], pid)
        }, by: { $0.2 })

        let client = self.axClient
        let scheduler = self.scheduler

        let runBatch: @Sendable () async -> [Int: AXMutationResult] = {
            await withTaskGroup(of: [(Int, AXMutationResult)].self) { group in
                for (pid, items) in groupedByPID {
                    group.addTask {
                        var groupResults: [(Int, AXMutationResult)] = []
                        groupResults.reserveCapacity(items.count)
                        for (index, mutation, _) in items {
                            let start = ContinuousClock.now
                            let useFastIntermediate = isIntermediateAnimationFrame && mutation.animated
                            do {
                                let applied = try await scheduler.schedule(for: pid) {
                                    if mutation.oneShotUnchecked {
                                        return try client.setWindowFrameOneShotUnchecked(
                                            mutation.frame,
                                            positionOnly: mutation.positionOnly,
                                            pid: pid,
                                            windowID: mutation.windowID
                                        )
                                    }
                                    if useFastIntermediate {
                                        return try client.setWindowFrameFastIntermediate(
                                            mutation.frame,
                                            pid: pid,
                                            windowID: mutation.windowID
                                        )
                                    }
                                    return try client.setWindowFrame(
                                        mutation.frame,
                                        pid: pid,
                                        windowID: mutation.windowID
                                    )
                                }
                                let elapsed = Self.elapsedNanoseconds(since: start)
                                groupResults.append((
                                    index,
                                    AXMutationResult(
                                        windowID: mutation.windowID,
                                        pid: pid,
                                        requestedFrame: mutation.frame,
                                        appliedFrame: applied,
                                        succeeded: true,
                                        durationNanoseconds: elapsed,
                                        error: nil
                                    )
                                ))
                            } catch let axError as AXClientError {
                                let elapsed = Self.elapsedNanoseconds(since: start)
                                groupResults.append((
                                    index,
                                    AXMutationResult(
                                        windowID: mutation.windowID,
                                        pid: pid,
                                        requestedFrame: mutation.frame,
                                        appliedFrame: nil,
                                        succeeded: false,
                                        durationNanoseconds: elapsed,
                                        error: axError
                                    )
                                ))
                            } catch {
                                let elapsed = Self.elapsedNanoseconds(since: start)
                                groupResults.append((
                                    index,
                                    AXMutationResult(
                                        windowID: mutation.windowID,
                                        pid: pid,
                                        requestedFrame: mutation.frame,
                                        appliedFrame: nil,
                                        succeeded: false,
                                        durationNanoseconds: elapsed,
                                        error: .axError(-1, context: error.localizedDescription)
                                    )
                                ))
                            }
                        }
                        return groupResults
                    }
                }

                var merged: [Int: AXMutationResult] = [:]
                for await batch in group {
                    for (index, result) in batch {
                        merged[index] = result
                    }
                }
                return merged
            }
        }

        let isPureOneShotPositionBatch = !freezeCompositor
            && mutations.allSatisfy { $0.oneShotUnchecked && $0.positionOnly }
        let perIndexResults: [Int: AXMutationResult]
        if isPureOneShotPositionBatch {
            perIndexResults = await runBatch()
        } else {
            perIndexResults = try await enhancedUICoordinator.withBatchLease(
                for: affectedPIDs,
                freezeCompositor: freezeCompositor
            ) {
                await runBatch()
            }
        }

        return mutations.indices.map { index in
            if let result = perIndexResults[index] {
                return result
            }
            let mutation = mutations[index]
            return AXMutationResult(
                windowID: mutation.windowID,
                pid: 0,
                requestedFrame: mutation.frame,
                appliedFrame: nil,
                succeeded: false,
                durationNanoseconds: 0,
                error: .invalidWindowID(mutation.windowID)
            )
        }
    }

    public func acquireAnimationSessionLeases(
        for mutations: [WindowFrameMutation],
        excludingPIDs: Set<pid_t>
    ) async -> Set<pid_t> {
        guard !mutations.isEmpty else { return [] }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        var pids = Set<pid_t>()
        for mutation in mutations {
            if let pid = mutation.pid ?? lookupPID(for: mutation.windowID),
               pid > 0,
               pid != selfPID,
               !excludingPIDs.contains(pid) {
                pids.insert(pid)
                registerWindow(mutation.windowID, pid: pid)
            }
        }
        guard !pids.isEmpty else { return [] }
        return await enhancedUICoordinator.acquireSessionLease(for: pids)
    }

    public func releaseAnimationSessionLeases(for pids: Set<pid_t>) async {
        guard !pids.isEmpty else { return }
        await enhancedUICoordinator.releaseSessionLease(for: pids)
    }

    public func raiseWindow(_ windowID: WindowID) async throws {
        let pid = try resolvePID(for: windowID)
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return }
        let client = self.axClient
        try await scheduler.schedule(for: pid) {
            try client.raiseWindow(pid: pid, windowID: windowID)
        }
    }

    public func focusWindow(_ windowID: WindowID) async throws {
        let pid = try resolvePID(for: windowID)
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return }
        let client = self.axClient
        try await scheduler.schedule(for: pid) {
            try client.focusWindow(pid: pid, windowID: windowID)
        }
    }

    public func unminimizeWindow(_ windowID: WindowID, pid explicitPID: pid_t? = nil) async {
        guard let pid = explicitPID ?? lookupPID(for: windowID),
              pid > 0,
              pid != ProcessInfo.processInfo.processIdentifier else { return }
        registerWindow(windowID, pid: pid)
        let client = self.axClient
        try? await scheduler.schedule(for: pid) {
            try client.setMinimized(false, pid: pid, windowID: windowID)
        }
    }

    @discardableResult
    public func minimizeWindow(_ windowID: WindowID, pid explicitPID: pid_t? = nil) async -> Bool {
        guard let pid = explicitPID ?? lookupPID(for: windowID),
              pid > 0,
              pid != ProcessInfo.processInfo.processIdentifier else { return false }
        registerWindow(windowID, pid: pid)
        let client = self.axClient
        do {
            try await scheduler.schedule(for: pid) {
                try client.setMinimized(true, pid: pid, windowID: windowID)
            }
            return true
        } catch {
            return false
        }
    }

    public func setApplicationHidden(_ hidden: Bool, pid: pid_t) async {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return }
        let client = self.axClient
        try? await scheduler.schedule(for: pid) {
            try client.setApplicationHidden(hidden, pid: pid)
        }
    }

    public func setApplicationFrontmost(pid: pid_t) async {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return }
        let client = self.axClient
        try? await scheduler.schedule(for: pid) {
            try client.setApplicationFrontmost(pid: pid)
        }
    }

    public func closeWindow(_ windowID: WindowID) async throws {
        let pid = try resolvePID(for: windowID)
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return }
        let client = self.axClient
        try await scheduler.schedule(for: pid) {
            try client.closeWindow(pid: pid, windowID: windowID)
        }
    }

    /// Toggles the native macOS `AXFullScreen` attribute for `windowID` and returns the new target state.
    public func toggleWindowFullscreen(_ windowID: WindowID) async throws -> Bool {
        let pid = try resolvePID(for: windowID)
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return false }
        let client = self.axClient
        return try await scheduler.schedule(for: pid) {
            let isCurrentlyFullscreen = (try? client.readWindowSnapshot(pid: pid, windowID: windowID))?.isFullscreen ?? false
            let target = !isCurrentlyFullscreen
            try client.setWindowFullscreen(target, pid: pid, windowID: windowID)
            return target
        }
    }

    public func adjustHorizontalSplitterIfAvailable(
        for windowID: WindowID,
        targetLeadingWidth: CGFloat
    ) async -> Bool {
        guard let pid = lookupPID(for: windowID),
              pid > 0,
              pid != ProcessInfo.processInfo.processIdentifier else {
            return false
        }
        registerWindow(windowID, pid: pid)
        let client = self.axClient
        return (try? await scheduler.schedule(for: pid) {
            try client.adjustHorizontalSplitterIfAvailable(
                pid: pid,
                windowID: windowID,
                targetLeadingWidth: targetLeadingWidth
            )
        }) ?? false
    }

    public func setExcludedManagedWindowIDsProvider(_ provider: (@Sendable (WindowID) -> Set<WindowID>)?) {
        (axClient as? LiveAXClient)?.setExcludedManagedWindowIDsProvider(provider)
    }

    public func healInvertedCompanionOverlaysIfNeeded(pid: pid_t, windowID: WindowID) async {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return }
        registerWindow(windowID, pid: pid)
        let client = self.axClient
        try? await scheduler.schedule(for: pid) {
            try client.healInvertedCompanionOverlaysIfNeeded(pid: pid, windowID: windowID)
        }
    }

    private func lookupPID(for windowID: WindowID) -> pid_t? {
        if let cached = windowToPIDLock.withLock({ $0[windowID] }) {
            return cached
        }
        if let lookedUp = pidLookup(windowID) {
            registerWindow(windowID, pid: lookedUp)
            return lookedUp
        }
        return nil
    }

    private func resolvePID(for windowID: WindowID) throws -> pid_t {
        guard let pid = lookupPID(for: windowID) else {
            throw AXClientError.invalidWindowID(windowID)
        }
        return pid
    }

    private static func elapsedNanoseconds(since start: ContinuousClock.Instant) -> UInt64 {
        let duration = start.duration(to: ContinuousClock.now)
        let seconds = UInt64(max(0, duration.components.seconds))
        let attoseconds = UInt64(max(0, duration.components.attoseconds))
        return seconds * 1_000_000_000 + attoseconds / 1_000_000_000
    }

    public static func liveWindowServerPIDLookup(_ windowID: WindowID) -> pid_t? {
        if let pid = matchPID(
            in: CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(windowID.rawValue)) as? [[String: Any]],
            windowID: windowID
        ) {
            return pid
        }
        return matchPID(
            in: CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]],
            windowID: windowID
        )
    }

    private static func matchPID(in list: [[String: Any]]?, windowID: WindowID) -> pid_t? {
        guard let list else { return nil }
        for info in list {
            if let num = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
               num == windowID.rawValue,
               let pidNum = info[kCGWindowOwnerPID as String] as? NSNumber {
                return pid_t(pidNum.int32Value)
            }
        }
        return nil
    }
}

public struct WindowServerSubwindowEntry: Sendable, Equatable {
    public let windowID: WindowID
    public let ownerPID: pid_t
    public let frame: CGRect
    public let layer: Int
    public let isOnScreen: Bool

    public init(
        windowID: WindowID,
        ownerPID: pid_t,
        frame: CGRect,
        layer: Int,
        isOnScreen: Bool = true
    ) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.frame = frame
        self.layer = layer
        self.isOnScreen = isOnScreen
    }
}

public struct AttachedRightSubwindowMatch: Sendable, Equatable {
    public let entry: WindowServerSubwindowEntry
    public let leadingWidth: CGFloat
    public let attachedWidth: CGFloat

    public init(
        entry: WindowServerSubwindowEntry,
        leadingWidth: CGFloat,
        attachedWidth: CGFloat
    ) {
        self.entry = entry
        self.leadingWidth = leadingWidth
        self.attachedWidth = attachedWidth
    }
}

public struct AttachedSubwindowRebalancePlan: Sendable, Equatable {
    public let desiredLeadingWidth: CGFloat
    public let desiredAttachedWidth: CGFloat
    public let compressFrame: CGRect
    public let restoreFrame: CGRect

    public init(
        desiredLeadingWidth: CGFloat,
        desiredAttachedWidth: CGFloat,
        compressFrame: CGRect,
        restoreFrame: CGRect
    ) {
        self.desiredLeadingWidth = desiredLeadingWidth
        self.desiredAttachedWidth = desiredAttachedWidth
        self.compressFrame = compressFrame
        self.restoreFrame = restoreFrame
    }
}

public struct ParentRaiseZOrderEvaluation: Sendable, Equatable {
    public let shouldSkipParentRaise: Bool
    public let companionsToReRaiseBackToFront: [WindowServerSubwindowEntry]

    public init(
        shouldSkipParentRaise: Bool,
        companionsToReRaiseBackToFront: [WindowServerSubwindowEntry]
    ) {
        self.shouldSkipParentRaise = shouldSkipParentRaise
        self.companionsToReRaiseBackToFront = companionsToReRaiseBackToFront
    }
}

public typealias CompanionOverlayZOrderPolicy = AttachedSubwindowGeometry

public enum AttachedSubwindowGeometry {
    public static let minimumUnoccludedAttachedWidth: CGFloat = 580
    public static let minimumCombinedPaneWidthForInPlaceSplit: CGFloat = 1300

    private static func isRightDockedSubwindowEntry(
        _ entry: WindowServerSubwindowEntry,
        parentWindowID: WindowID,
        parentPID: pid_t,
        parentFrame: CGRect,
        excludedTopLevelWindowIDs: Set<WindowID>,
        isChildProcess: (pid_t) -> Bool
    ) -> Bool {
        let minDockedX = parentFrame.minX + max(240, parentFrame.width * 0.28)
        let topDelta = entry.frame.minY - parentFrame.minY
        let bottomDelta = abs(entry.frame.maxY - parentFrame.maxY)
        let verticallyDocked = (abs(topDelta) <= 48)
            || (topDelta > 48 && topDelta <= 110 && bottomDelta <= 48)
        guard entry.windowID != parentWindowID,
              !excludedTopLevelWindowIDs.contains(entry.windowID),
              entry.layer == 0,
              entry.isOnScreen,
              entry.frame.width >= 180,
              entry.frame.width < parentFrame.width * 0.90,
              entry.frame.height >= parentFrame.height * 0.65,
              verticallyDocked,
              abs(entry.frame.maxX - parentFrame.maxX) <= 24,
              entry.frame.minX >= minDockedX else {
            return false
        }
        return entry.ownerPID == parentPID || isChildProcess(entry.ownerPID)
    }

    public static func detectRightDockedSubwindow(
        parentWindowID: WindowID,
        parentPID: pid_t,
        parentFrame: CGRect,
        entries: [WindowServerSubwindowEntry],
        excludedTopLevelWindowIDs: Set<WindowID> = [],
        childProcessCheck: ((pid_t) -> Bool)? = nil
    ) -> AttachedRightSubwindowMatch? {
        guard parentPID > 0,
              parentFrame.width >= 300,
              parentFrame.height >= 200 else {
            return nil
        }
        var childCache: [pid_t: Bool] = [:]
        let isChild: (pid_t) -> Bool = { candidatePID in
            if let childProcessCheck {
                return childProcessCheck(candidatePID)
            }
            if let cached = childCache[candidatePID] {
                return cached
            }
            let result = LiveAXClient.parentProcessID(of: candidatePID) == parentPID
            childCache[candidatePID] = result
            return result
        }
        let matches = entries.filter { entry in
            isRightDockedSubwindowEntry(
                entry,
                parentWindowID: parentWindowID,
                parentPID: parentPID,
                parentFrame: parentFrame,
                excludedTopLevelWindowIDs: excludedTopLevelWindowIDs,
                isChildProcess: isChild
            )
        }
        guard let best = matches.max(by: { lhs, rhs in
            if abs(lhs.frame.height - rhs.frame.height) > 2 {
                return lhs.frame.height < rhs.frame.height
            }
            let lhsEdgeDelta = abs(lhs.frame.maxX - parentFrame.maxX)
            let rhsEdgeDelta = abs(rhs.frame.maxX - parentFrame.maxX)
            if abs(lhsEdgeDelta - rhsEdgeDelta) > 2 {
                return lhsEdgeDelta > rhsEdgeDelta
            }
            return lhs.frame.width < rhs.frame.width
        }) else {
            return nil
        }
        return AttachedRightSubwindowMatch(
            entry: best,
            leadingWidth: max(0, best.frame.minX - parentFrame.minX),
            attachedWidth: best.frame.width
        )
    }

    public static func companionOverlayEntries(
        parentWindowID: WindowID,
        parentPID: pid_t,
        parentFrame: CGRect,
        entries: [WindowServerSubwindowEntry],
        excludedManagedWindowIDs: Set<WindowID> = [],
        childProcessCheck: (pid_t) -> Bool
    ) -> [WindowServerSubwindowEntry] {
        guard parentPID > 0,
              parentFrame.width >= 300,
              parentFrame.height >= 200 else {
            return []
        }
        return entries.filter { entry in
            guard entry.windowID != parentWindowID,
                  !excludedManagedWindowIDs.contains(entry.windowID),
                  entry.layer == 0,
                  entry.isOnScreen else {
                return false
            }
            if isRightDockedSubwindowEntry(
                entry,
                parentWindowID: parentWindowID,
                parentPID: parentPID,
                parentFrame: parentFrame,
                excludedTopLevelWindowIDs: excludedManagedWindowIDs,
                isChildProcess: childProcessCheck
            ) {
                return true
            }
            guard entry.ownerPID != parentPID,
                  childProcessCheck(entry.ownerPID),
                  entry.frame.height >= parentFrame.height * 0.72,
                  abs(entry.frame.minY - parentFrame.minY) <= 48,
                  abs(entry.frame.maxX - parentFrame.maxX) <= 24 else {
                return false
            }
            let overlap = entry.frame.intersection(parentFrame)
            return !overlap.isNull
                && overlap.width >= min(entry.frame.width, parentFrame.width) * 0.85
        }
    }

    public static func evaluateParentRaiseZOrder(
        parentWindowID: WindowID,
        parentPID: pid_t,
        frontToBackEntries: [WindowServerSubwindowEntry],
        companions: [WindowServerSubwindowEntry],
        selfPID: pid_t,
        childProcessCheck: (pid_t) -> Bool
    ) -> ParentRaiseZOrderEvaluation {
        _ = childProcessCheck
        guard !companions.isEmpty,
              let parentIdx = frontToBackEntries.firstIndex(where: { $0.windowID == parentWindowID }) else {
            return ParentRaiseZOrderEvaluation(shouldSkipParentRaise: false, companionsToReRaiseBackToFront: [])
        }

        var indexByWID: [WindowID: Int] = [:]
        indexByWID.reserveCapacity(frontToBackEntries.count)
        for (idx, entry) in frontToBackEntries.enumerated() where indexByWID[entry.windowID] == nil {
            indexByWID[entry.windowID] = idx
        }

        let allCompanionsAboveParent = companions.allSatisfy { comp in
            guard let compIdx = indexByWID[comp.windowID] else { return false }
            return compIdx < parentIdx
        }
        let companionIDs = Set(companions.map(\.windowID))
        let hasOccludingAboveParent = frontToBackEntries.prefix(parentIdx).contains { entry in
            entry.layer == 0
                && entry.isOnScreen
                && entry.windowID != parentWindowID
                && entry.ownerPID != selfPID
                && !companionIDs.contains(entry.windowID)
        }
        if allCompanionsAboveParent && !hasOccludingAboveParent {
            return ParentRaiseZOrderEvaluation(shouldSkipParentRaise: true, companionsToReRaiseBackToFront: [])
        }

        // Order full-frame child-process overlays (`WeChatAppEx`) before same-PID right-docked
        // subwindows so back-to-front raising restores `[subwindow, WeChatAppEx, mainWindow]`.
        let orderedBackToFront = companions.sorted { lhs, rhs in
            let lhsIsChildProcess = lhs.ownerPID != parentPID
            let rhsIsChildProcess = rhs.ownerPID != parentPID
            if lhsIsChildProcess != rhsIsChildProcess {
                return lhsIsChildProcess && !rhsIsChildProcess
            }
            let lhsIdx = indexByWID[lhs.windowID] ?? -1
            let rhsIdx = indexByWID[rhs.windowID] ?? -1
            return lhsIdx > rhsIdx
        }
        return ParentRaiseZOrderEvaluation(
            shouldSkipParentRaise: false,
            companionsToReRaiseBackToFront: orderedBackToFront
        )
    }

    public static func needsRebalanceOrFallback(
        parentFrame: CGRect,
        targetPaneFrame: CGRect,
        match: AttachedRightSubwindowMatch
    ) -> Bool {
        let overflowX = parentFrame.width > targetPaneFrame.width + 12
            || abs(parentFrame.minX - targetPaneFrame.minX) > 12
        let crushedAttached = match.attachedWidth < minimumUnoccludedAttachedWidth
        return overflowX || crushedAttached
    }

    public static func makeRebalancePlan(
        targetPaneFrame: CGRect,
        match: AttachedRightSubwindowMatch
    ) -> AttachedSubwindowRebalancePlan {
        let preferredLeadingMin: CGFloat = 720
        let desiredAttachedMin: CGFloat = 620
        let desiredAttached = min(
            max(desiredAttachedMin, round(targetPaneFrame.width * 0.44)),
            max(desiredAttachedMin, targetPaneFrame.width - preferredLeadingMin)
        )
        let desiredLeading = max(480, targetPaneFrame.width - desiredAttached)
        let estimatedAttachedFloor = min(max(match.attachedWidth, 280), 360)
        let rawCompressedWidth = desiredLeading + estimatedAttachedFloor
        let minCompressedWidth = min(max(640, targetPaneFrame.width - 120), max(760, desiredLeading + 220))
        let maxCompressedWidth = max(minCompressedWidth, targetPaneFrame.width - 180)
        let compressedWidth = min(maxCompressedWidth, max(minCompressedWidth, rawCompressedWidth))
        let compressFrame = CGRect(
            x: targetPaneFrame.minX,
            y: targetPaneFrame.minY,
            width: compressedWidth,
            height: targetPaneFrame.height
        )
        return AttachedSubwindowRebalancePlan(
            desiredLeadingWidth: desiredLeading,
            desiredAttachedWidth: desiredAttached,
            compressFrame: compressFrame,
            restoreFrame: targetPaneFrame
        )
    }

    public static func symmetricCenteredFallbackFrame(
        targetPaneFrame: CGRect,
        currentParentFrame: CGRect,
        postAttemptMatch: AttachedRightSubwindowMatch?,
        safeArea: CGRect
    ) -> CGRect {
        let currentLeading = postAttemptMatch.map { max(0, $0.leadingWidth) }
            ?? max(0, currentParentFrame.width - minimumUnoccludedAttachedWidth)
        let desiredWidthForAttached = currentLeading + 620
        let candidateWidth = max(targetPaneFrame.width, max(currentParentFrame.width, desiredWidthForAttached))
        let clampedWidth = min(safeArea.width, candidateWidth)
        let clampedHeight = min(safeArea.height, max(targetPaneFrame.height, currentParentFrame.height))
        let centeredX = safeArea.minX + floor((safeArea.width - clampedWidth) * 0.5)
        let centeredY = max(safeArea.minY, min(targetPaneFrame.minY, safeArea.maxY - clampedHeight))
        return CGRect(x: centeredX, y: centeredY, width: clampedWidth, height: clampedHeight)
    }
}
