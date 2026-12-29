import OpenStagePersistence
import Foundation
import os

public struct StashWindowRequest: Sendable, Equatable {
    public let windowID: WindowID
    public let pid: Int32
    public let bundleIdentifier: String?
    public let stageID: StageID?
    public let displayUUID: String?
    public let originalFrame: PersistedRect?

    public init(
        windowID: WindowID,
        pid: Int32,
        bundleIdentifier: String? = nil,
        stageID: StageID? = nil,
        displayUUID: String? = nil,
        originalFrame: PersistedRect? = nil
    ) {
        self.windowID = windowID
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.stageID = stageID
        self.displayUUID = displayUUID
        self.originalFrame = originalFrame
    }
}

public struct StashExecutionResult: Sendable, Equatable {
    public let records: [StashedWindowRecord]
    public let methodUsed: StashMethod
    public let degradationReason: StashDegradationReason?
    public let stashSpaceID: CGSSpaceID?

    public init(
        records: [StashedWindowRecord],
        methodUsed: StashMethod,
        degradationReason: StashDegradationReason? = nil,
        stashSpaceID: CGSSpaceID? = nil
    ) {
        self.records = records
        self.methodUsed = methodUsed
        self.degradationReason = degradationReason
        self.stashSpaceID = stashSpaceID
    }
}

public struct RestoreExecutionResult: Sendable, Equatable {
    public let restoredWindowIDs: [WindowID]
    public let failedWindowIDs: [WindowID]

    public init(restoredWindowIDs: [WindowID], failedWindowIDs: [WindowID]) {
        self.restoredWindowIDs = restoredWindowIDs
        self.failedWindowIDs = failedWindowIDs
    }
}

public enum WindowSpaceStashError: Error, Sendable, Equatable, LocalizedError {
    case leaseAcquisitionFailed
    case allDegradationMethodsFailed(StashDegradationReason?)

    public var errorDescription: String? {
        switch self {
        case .leaseAcquisitionFailed:
            return "Unable to acquire exclusive WindowStashJournal lock lease."
        case let .allDegradationMethodsFailed(reason):
            return "All window stash strategies failed (last reason: \(reason?.rawValue ?? "unknown"))."
        }
    }
}

/// High-level protocol for stashing and restoring Stage windows with batch compositor freeze.
public protocol WindowSpaceStashing: Sendable {
    var activeDegradationMode: StashMethod { get }
    var lastDegradationReason: StashDegradationReason? { get }

    func stashWindows(_ requests: [StashWindowRequest]) throws -> StashExecutionResult
    func restoreWindows(_ windowIDs: [WindowID], fallbackTargetSpaceID: CGSSpaceID?) throws -> RestoreExecutionResult
    func restoreAllStashedWindows(fallbackTargetSpaceID: CGSSpaceID?) throws -> RestoreExecutionResult
}

/// Coordinates Red Line 3 batch compositor freeze, SkyLight private-space window stashing,
/// automatic `StashDegradation` fallback, write-ahead `WindowStashJournal` persistence,
/// and `WindowStashWatchdog` crash-rescue arming.
public final class WindowSpaceStash: WindowSpaceStashing, @unchecked Sendable {
    private struct State {
        var activeDegradationMode: StashMethod
        var lastDegradationReason: StashDegradationReason?
    }

    public let spaceBridge: WindowSpaceBridge
    public let journal: WindowStashJournal
    public let watchdog: WindowStashWatchdog?
    public let miniaturizer: (any WindowMiniaturizing)?
    public let frameParker: (any WindowFrameParking)?
    public var visibilityContextUpdater: (any WindowVisibilityContextUpdating)? {
        miniaturizer as? any WindowVisibilityContextUpdating
    }
    private let now: @Sendable () -> Date
    private let isPIDAlive: @Sendable (pid_t) -> Bool
    private let stateLock: OSAllocatedUnfairLock<State>

    public init(
        spaceBridge: WindowSpaceBridge,
        journal: WindowStashJournal,
        watchdog: WindowStashWatchdog? = nil,
        miniaturizer: (any WindowMiniaturizing)? = nil,
        frameParker: (any WindowFrameParking)? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        isPIDAlive: @escaping @Sendable (pid_t) -> Bool = { pid in
            guard pid > 0 else { return false }
            return kill(pid, 0) == 0 || errno == EPERM
        }
    ) {
        self.spaceBridge = spaceBridge
        self.journal = journal
        self.watchdog = watchdog
        self.miniaturizer = miniaturizer
        self.frameParker = frameParker
        self.now = now
        self.isPIDAlive = isPIDAlive

        let initialPlan = StashDegradationPolicy.plan(for: spaceBridge.capabilities)
        self.stateLock = OSAllocatedUnfairLock(
            initialState: State(
                activeDegradationMode: initialPlan.method,
                lastDegradationReason: initialPlan.reason
            )
        )
    }

    public var activeDegradationMode: StashMethod {
        stateLock.withLock { $0.activeDegradationMode }
    }

    public var lastDegradationReason: StashDegradationReason? {
        stateLock.withLock { $0.lastDegradationReason }
    }

    public func stashWindows(_ requests: [StashWindowRequest]) throws -> StashExecutionResult {
        guard !requests.isEmpty else {
            return StashExecutionResult(
                records: [],
                methodUsed: activeDegradationMode,
                degradationReason: lastDegradationReason,
                stashSpaceID: spaceBridge.ownedStashSpaceID
            )
        }

        return try Signpost.measure(.stageSwitch, name: "StashWindows") {
            guard try journal.acquireLease() else {
                throw WindowSpaceStashError.leaseAcquisitionFailed
            }

            if let watchdog {
                do {
                    _ = try watchdog.armIfNeeded(
                        parentPID: journal.ownerPID,
                        journalURL: journal.journalURL,
                        lockURL: journal.lockURL
                    )
                } catch {
                    OpenStageLog.skylight.warning("Watchdog arming failed (continuing stash): \(error.localizedDescription)")
                }
            }

            let timestamp = now()
            let initialPlan = StashDegradationPolicy.plan(for: spaceBridge.capabilities)

            let shouldQueryAlpha = initialPlan.method != .miniaturizeHide && spaceBridge.capabilities.windowAlpha
            var cachedDisplays: [ManagedDisplaySpacesSnapshot]?
            var fallbackSpaceByDisplayUUID: [String: CGSSpaceID] = [:]
            var fallbackSpaceNilChecked = Set<String>()

            let snapshotRecords: [StashedWindowRecord] = requests.map { req in
                let originalSpaceID: CGSSpaceID?
                if let directSpace = spaceBridge.spacesForWindows([req.windowID], mask: .userAndManaged).first {
                    originalSpaceID = directSpace
                } else {
                    let cacheKey = req.displayUUID ?? ""
                    if let cached = fallbackSpaceByDisplayUUID[cacheKey] {
                        originalSpaceID = cached
                    } else if fallbackSpaceNilChecked.contains(cacheKey) {
                        originalSpaceID = nil
                    } else {
                        let displays = cachedDisplays ?? {
                            let fetched = spaceBridge.managedDisplaySpaces()
                            cachedDisplays = fetched
                            return fetched
                        }()
                        let resolved = WindowSpaceBridge.resolveActiveUserSpaceID(
                            forDisplayUUID: req.displayUUID,
                            in: displays
                        )
                        if let resolved {
                            fallbackSpaceByDisplayUUID[cacheKey] = resolved
                        } else {
                            fallbackSpaceNilChecked.insert(cacheKey)
                        }
                        originalSpaceID = resolved
                    }
                }
                let rawAlpha = shouldQueryAlpha ? (spaceBridge.getWindowAlpha(for: req.windowID) ?? 1.0) : 1.0
                let safeAlpha: Float = rawAlpha > 0.01 ? rawAlpha : 1.0
                let liveParkedCheck = frameParker as? LiveWindowFrameParker
                let cleanReqFrame = req.originalFrame.flatMap { rect in
                    (liveParkedCheck?.isFrameCornerParked(rect.cgRect) == true) ? nil : rect
                }
                let readBackFrame = frameParker?.readFrame(of: req.windowID)
                let cleanReadBack = readBackFrame.flatMap { rect in
                    (liveParkedCheck?.isFrameCornerParked(rect.cgRect) == true) ? nil : rect
                }
                let frame = cleanReqFrame ?? cleanReadBack ?? req.originalFrame ?? readBackFrame

                return StashedWindowRecord(
                    windowID: req.windowID,
                    pid: req.pid,
                    bundleIdentifier: req.bundleIdentifier,
                    stageID: req.stageID,
                    stashMethod: initialPlan.method,
                    stashSpaceID: nil,
                    originalSpaceID: originalSpaceID,
                    displayUUID: req.displayUUID,
                    originalFrame: frame,
                    originalAlpha: safeAlpha,
                    wasMiniaturized: false,
                    stashedAt: timestamp
                )
            }

            // Write-ahead persistence BEFORE mutating any window spaces or alpha.
            try journal.recordStashedWindows(
                snapshotRecords,
                stashSpaceID: nil,
                method: initialPlan.method
            )

            let execution = try spaceBridge.withCompositorFrozen {
                try executeStashWithFallback(
                    records: snapshotRecords,
                    initialPlan: initialPlan
                )
            }

            // Update journal only if stash execution changed the planned method, space ID, or per-record metadata.
            if execution.methodUsed != initialPlan.method
                || execution.stashSpaceID != nil
                || execution.records != snapshotRecords {
                try journal.recordStashedWindows(
                    execution.records,
                    stashSpaceID: execution.stashSpaceID,
                    method: execution.methodUsed
                )
            }

            stateLock.withLock { state in
                state.activeDegradationMode = execution.methodUsed
                state.lastDegradationReason = execution.degradationReason
            }

            return execution
        }
    }

    public func restoreWindows(
        _ windowIDs: [WindowID],
        fallbackTargetSpaceID: CGSSpaceID? = nil
    ) throws -> RestoreExecutionResult {
        try restoreWindows(
            windowIDs,
            fallbackTargetSpaceID: fallbackTargetSpaceID,
            keepHiddenInactiveTabWindowIDs: []
        ).result
    }

    /// Restores stashed windows, optionally handing already process-hidden inactive TabStack windows
    /// (`keepHiddenInactiveTabWindowIDs`) directly back to TabStack tracking without waking their process.
    public func restoreWindows(
        _ windowIDs: [WindowID],
        fallbackTargetSpaceID: CGSSpaceID? = nil,
        keepHiddenInactiveTabWindowIDs: Set<WindowID>,
        onHandOffParkedOriginalFrames: (([WindowID: PersistedRect]) -> Void)? = nil
    ) throws -> (result: RestoreExecutionResult, handedOffHiddenWindowIDs: Set<WindowID>, handedOffHiddenPIDs: Set<pid_t>) {
        guard !windowIDs.isEmpty else {
            return (RestoreExecutionResult(restoredWindowIDs: [], failedWindowIDs: []), [], [])
        }

        return try Signpost.measure(.stageSwitch, name: "RestoreWindows") {
            let journalRecord = try journal.readJournal()
            let entriesByID = Dictionary(
                uniqueKeysWithValues: (journalRecord?.entries ?? []).map { ($0.windowID, $0) }
            )

            let targetEntries = windowIDs.compactMap { entriesByID[$0] }
            guard !targetEntries.isEmpty else {
                return (RestoreExecutionResult(restoredWindowIDs: [], failedWindowIDs: []), [], [])
            }

            var restored: [WindowID] = []
            var failed: [WindowID] = []
            var handedOffHiddenWindowIDs = Set<WindowID>()
            var handedOffHiddenPIDs = Set<pid_t>()
            var handedOffParkedFrames: [WindowID: PersistedRect] = [:]

            let displays = spaceBridge.managedDisplaySpaces()
            var privateSpaceEntries: [StashedWindowRecord] = []
            var alphaOffscreenEntries: [StashedWindowRecord] = []
            var miniaturizeEntries: [StashedWindowRecord] = []

            for entry in targetEntries {
                if keepHiddenInactiveTabWindowIDs.contains(entry.windowID),
                   entry.stashMethod == .miniaturizeHide,
                   let liveVisibility = miniaturizer as? LiveWindowVisibilityController,
                   let released = liveVisibility.releaseAppHiddenWindowWithoutUnhidingWithFrame(windowID: entry.windowID) {
                    restored.append(entry.windowID)
                    handedOffHiddenWindowIDs.insert(entry.windowID)
                    handedOffHiddenPIDs.insert(released.pid)
                    if let parkedOrig = released.parkedOriginalFrame {
                        handedOffParkedFrames[entry.windowID] = parkedOrig
                    }
                    continue
                }
                switch entry.stashMethod {
                case .privateSpace:
                    privateSpaceEntries.append(entry)
                case .alphaOffscreenHide:
                    alphaOffscreenEntries.append(entry)
                case .miniaturizeHide:
                    miniaturizeEntries.append(entry)
                }
            }

            if !privateSpaceEntries.isEmpty {
                spaceBridge.withCompositorFrozen {
                    for entry in privateSpaceEntries {
                        let targetSpace = Self.resolveTargetUserSpace(
                            for: entry,
                            displays: displays,
                            fallbackTargetSpaceID: fallbackTargetSpaceID
                        )
                        if restoreSingleEntry(entry, targetSpaceID: targetSpace) {
                            restored.append(entry.windowID)
                        } else {
                            failed.append(entry.windowID)
                        }
                    }
                }
            }

            if !alphaOffscreenEntries.isEmpty {
                if let liveParker = frameParker as? LiveWindowFrameParker,
                   liveParker.isSynchronousRestoreMode,
                   alphaOffscreenEntries.count > 1 {
                    let batchItems: [(windowID: WindowID, pid: pid_t, originalFrame: PersistedRect)] = alphaOffscreenEntries.compactMap { entry in
                        guard let frame = entry.originalFrame, entry.pid > 0 else { return nil }
                        return (windowID: entry.windowID, pid: entry.pid, originalFrame: frame)
                    }
                    let frameResults = liveParker.restoreFramesBatchSynchronously(batchItems, totalTimeout: .milliseconds(140))
                    for entry in alphaOffscreenEntries {
                        let safeAlpha: Float = entry.originalAlpha > 0.01 ? entry.originalAlpha : 1.0
                        let frameOK = entry.originalFrame == nil ? true : (frameResults[entry.windowID] ?? false)
                        let alphaOK = spaceBridge.setWindowAlpha(safeAlpha, for: entry.windowID)
                        if frameOK && alphaOK {
                            restored.append(entry.windowID)
                        } else {
                            failed.append(entry.windowID)
                        }
                    }
                } else {
                    for entry in alphaOffscreenEntries {
                        if restoreSingleEntry(entry, targetSpaceID: nil) {
                            restored.append(entry.windowID)
                        } else {
                            failed.append(entry.windowID)
                        }
                    }
                }
            }

            if !miniaturizeEntries.isEmpty {
                if let liveVisibility = miniaturizer as? LiveWindowVisibilityController,
                   liveVisibility.isSynchronousRestoreMode,
                   miniaturizeEntries.count > 1 {
                    let batchItems = miniaturizeEntries.map { (windowID: $0.windowID, fallbackOriginalFrame: $0.originalFrame) }
                    let unminResults = liveVisibility.unminiaturizeBatchSynchronously(batchItems, totalTimeout: .milliseconds(140))
                    for entry in miniaturizeEntries {
                        let safeAlpha: Float = entry.originalAlpha > 0.01 ? entry.originalAlpha : 1.0
                        if spaceBridge.capabilities.windowAlpha {
                            _ = spaceBridge.setWindowAlpha(safeAlpha, for: entry.windowID)
                        }
                        if unminResults[entry.windowID] == true {
                            restored.append(entry.windowID)
                        } else {
                            failed.append(entry.windowID)
                        }
                    }
                } else {
                    for entry in miniaturizeEntries {
                        if restoreSingleEntry(entry, targetSpaceID: nil) {
                            restored.append(entry.windowID)
                        } else {
                            failed.append(entry.windowID)
                        }
                    }
                }
            }

            if !restored.isEmpty {
                try journal.removeRestoredWindows(restored)
                let remaining = try journal.pendingRescueEntries()
                if remaining.isEmpty,
                   let stashSID = journalRecord?.stashSpaceID ?? spaceBridge.ownedStashSpaceID {
                    _ = spaceBridge.destroySpace(stashSID)
                }
            }

            if !handedOffParkedFrames.isEmpty {
                onHandOffParkedOriginalFrames?(handedOffParkedFrames)
            }

            return (
                RestoreExecutionResult(restoredWindowIDs: restored, failedWindowIDs: failed),
                handedOffHiddenWindowIDs,
                handedOffHiddenPIDs
            )
        }
    }

    public func restoreAllStashedWindows(fallbackTargetSpaceID: CGSSpaceID? = nil) throws -> RestoreExecutionResult {
        let entries = try journal.pendingRescueEntries()
        let ids = entries.map(\.windowID)
        return try restoreWindows(ids, fallbackTargetSpaceID: fallbackTargetSpaceID)
    }

    @discardableResult
    public func pruneDeadStashedWindows(notIn liveWindowIDs: Set<WindowID>) throws -> [WindowID] {
        let journalRecord = try journal.readJournal()
        let entries = journalRecord?.entries ?? []
        guard !entries.isEmpty else { return [] }
        let deadIDs: [WindowID]
        if liveWindowIDs.isEmpty {
            // When all tracked windows disappear (e.g. last host process crashed), verify process
            // liveness per entry so genuinely terminated hosts are pruned and private stash spaces
            // are destroyed, while live processes stay protected against transient empty scans.
            deadIDs = entries.filter { !isPIDAlive($0.pid) }.map(\.windowID)
        } else {
            deadIDs = entries.map(\.windowID).filter { !liveWindowIDs.contains($0) }
        }
        guard !deadIDs.isEmpty else { return [] }

        try journal.removeRestoredWindows(deadIDs)
        visibilityContextUpdater?.pruneTrackedWindows(deadIDs)
        if let liveParker = frameParker as? LiveWindowFrameParker {
            for wid in deadIDs {
                liveParker.clearTrackedParkState(for: wid)
            }
        }

        let remaining = try journal.pendingRescueEntries()
        if remaining.isEmpty,
           let stashSID = journalRecord?.stashSpaceID ?? spaceBridge.ownedStashSpaceID {
            _ = spaceBridge.destroySpace(stashSID)
        }
        return deadIDs
    }

    @discardableResult
    public func pruneStashedWindows(_ windowIDs: [WindowID]) throws -> [WindowID] {
        let targetSet = Set(windowIDs)
        guard !targetSet.isEmpty else { return [] }
        let journalRecord = try journal.readJournal()
        let entries = journalRecord?.entries ?? []
        let matchedIDs = entries.map(\.windowID).filter { targetSet.contains($0) }
        guard !matchedIDs.isEmpty else { return [] }

        try journal.removeRestoredWindows(matchedIDs)
        visibilityContextUpdater?.pruneTrackedWindows(matchedIDs)
        if let liveParker = frameParker as? LiveWindowFrameParker {
            for wid in matchedIDs {
                liveParker.clearTrackedParkState(for: wid)
            }
        }

        let remaining = try journal.pendingRescueEntries()
        if remaining.isEmpty,
           let stashSID = journalRecord?.stashSpaceID ?? spaceBridge.ownedStashSpaceID {
            _ = spaceBridge.destroySpace(stashSID)
        }
        return matchedIDs
    }

    public func shutdownCleanly() {
        _ = try? restoreAllStashedWindows(fallbackTargetSpaceID: nil)
        _ = spaceBridge.destroyPrivateStashSpaceIfOwned()
        watchdog?.disarm()
        journal.releaseLease()
    }

    /// Cleanly suspends stash monitoring/lease on app termination without restoring hidden windows
    /// when the user opted for `.keepCurrentLayout` quit behavior.
    /// Pre-parked frames are restored without unhiding hidden apps so macOS never persists off-screen coords.
    public func suspendWithoutRestoring(restorePreParkedFrames: Bool = true) {
        if restorePreParkedFrames, let liveVisibility = miniaturizer as? LiveWindowVisibilityController {
            _ = liveVisibility.restorePreParkedFramesSynchronouslyWithoutUnhiding()
        }
        watchdog?.disarm()
        journal.releaseLease()
    }

    private func executeStashWithFallback(
        records: [StashedWindowRecord],
        initialPlan: StashPlan
    ) throws -> StashExecutionResult {
        var currentPlan: StashPlan? = initialPlan
        var degradationReason = initialPlan.reason
        let windowIDs = records.map(\.windowID)

        while let plan = currentPlan {
            switch plan.method {
            case .privateSpace:
                guard let stashSpaceID = spaceBridge.ensurePrivateStashSpace(level: 100) else {
                    degradationReason = .privateSpaceCreateFailed
                    currentPlan = StashDegradationPolicy.nextFallback(
                        after: .privateSpace,
                        capabilities: spaceBridge.capabilities,
                        reason: .privateSpaceCreateFailed
                    )
                    continue
                }
                guard spaceBridge.moveWindowsToPrivateSpace(windowIDs, spaceID: stashSpaceID) else {
                    degradationReason = .spaceMoveFailed
                    currentPlan = StashDegradationPolicy.nextFallback(
                        after: .privateSpace,
                        capabilities: spaceBridge.capabilities,
                        reason: .spaceMoveFailed
                    )
                    continue
                }
                let updated = records.map { rec in
                    var copy = rec
                    copy.stashMethod = .privateSpace
                    copy.stashSpaceID = stashSpaceID
                    return copy
                }
                return StashExecutionResult(
                    records: updated,
                    methodUsed: .privateSpace,
                    degradationReason: degradationReason,
                    stashSpaceID: stashSpaceID
                )

            case .alphaOffscreenHide:
                // When a miniaturizer fallback is configured, .alphaOffscreenHide requires a working
                // frameParker so we never leave an alpha=0.0 click-absorbing ghost window on screen.
                if frameParker == nil, miniaturizer != nil {
                    degradationReason = .parkOffscreenUnavailable
                    currentPlan = StashDegradationPolicy.nextFallback(
                        after: .alphaOffscreenHide,
                        capabilities: spaceBridge.capabilities,
                        reason: .parkOffscreenUnavailable
                    )
                    continue
                }
                var hiddenRecords: [StashedWindowRecord] = []
                var parkedEntries: [(windowID: WindowID, originalFrame: PersistedRect)] = []
                var alphaFailed = false
                var parkFailed = false
                var parkFailedHadKnownFrame = false
                for record in records {
                    if spaceBridge.setWindowAlpha(0.0, for: record.windowID) {
                        hiddenRecords.append(record)
                        if let frameParker {
                            let parked: Bool
                            if let liveParker = frameParker as? LiveWindowFrameParker, record.pid > 0 {
                                let safeAlpha: Float = record.originalAlpha > 0.01 ? record.originalAlpha : 1.0
                                let spaceBridgeRef = self.spaceBridge
                                let miniaturizerRef = self.miniaturizer
                                let journalRef = self.journal
                                let originalFrameRef = record.originalFrame
                                let recordCopy = record
                                parked = liveParker.parkOffscreen(
                                    windowID: record.windowID,
                                    pid: record.pid,
                                    originalFrame: record.originalFrame,
                                    avoidAdjacentDisplaySpill: true,
                                    onRejectedByClamp: { rejectedWID, _ in
                                        // Clamp rolled the window back on-screen: immediately restore alpha
                                        // and escalate to process-level hide / AX minimize so no invisible
                                        // ghost window stays behind swallowing clicks.
                                        _ = spaceBridgeRef.setWindowAlpha(safeAlpha, for: rejectedWID)
                                        if let liveVisibility = miniaturizerRef as? LiveWindowVisibilityController {
                                            _ = liveVisibility.miniaturize(
                                                windowID: rejectedWID,
                                                fallbackOriginalFrame: originalFrameRef
                                            )
                                        } else {
                                            _ = miniaturizerRef?.miniaturize(windowID: rejectedWID)
                                        }
                                        var updatedRecord = recordCopy
                                        updatedRecord.stashMethod = .miniaturizeHide
                                        updatedRecord.stashSpaceID = nil
                                        updatedRecord.wasMiniaturized = true
                                        try? journalRef.recordStashedWindows(
                                            [updatedRecord],
                                            stashSpaceID: nil,
                                            method: .miniaturizeHide
                                        )
                                    }
                                )
                            } else {
                                parked = frameParker.parkOffscreen(
                                    windowID: record.windowID,
                                    originalFrame: record.originalFrame
                                )
                            }
                            if parked {
                                if let originalFrame = record.originalFrame {
                                    parkedEntries.append((record.windowID, originalFrame))
                                }
                            } else {
                                parkFailed = true
                                if record.originalFrame != nil {
                                    parkFailedHadKnownFrame = true
                                }
                                if miniaturizer != nil || parkFailedHadKnownFrame {
                                    break
                                }
                            }
                        }
                    } else {
                        alphaFailed = true
                        break
                    }
                }
                if alphaFailed || (parkFailed && (miniaturizer != nil || parkFailedHadKnownFrame)) {
                    for (wid, originalFrame) in parkedEntries.reversed() {
                        _ = frameParker?.restoreFrame(windowID: wid, originalFrame: originalFrame)
                    }
                    for rec in hiddenRecords {
                        let safeAlpha: Float = rec.originalAlpha > 0.01 ? rec.originalAlpha : 1.0
                        _ = spaceBridge.setWindowAlpha(safeAlpha, for: rec.windowID)
                    }
                    degradationReason = parkFailed ? .parkOffscreenUnavailable : .alphaSetFailed
                    currentPlan = StashDegradationPolicy.nextFallback(
                        after: .alphaOffscreenHide,
                        capabilities: spaceBridge.capabilities,
                        reason: degradationReason ?? .alphaSetFailed
                    )
                    continue
                }
                let updated = records.map { rec in
                    var copy = rec
                    copy.stashMethod = .alphaOffscreenHide
                    copy.stashSpaceID = nil
                    return copy
                }
                return StashExecutionResult(
                    records: updated,
                    methodUsed: .alphaOffscreenHide,
                    degradationReason: degradationReason,
                    stashSpaceID: nil
                )

            case .miniaturizeHide:
                guard let miniaturizer else {
                    try? journal.removeRestoredWindows(windowIDs)
                    throw WindowSpaceStashError.allDegradationMethodsFailed(degradationReason)
                }
                if let liveVisibility = miniaturizer as? LiveWindowVisibilityController,
                   liveVisibility.preParkBeforeAppHide {
                    liveVisibility.preParkOutgoingWindowsBatch(
                        records.map { ($0.windowID, $0.originalFrame) }
                    )
                }
                var miniaturizedIDs: [WindowID] = []
                var anyFailed = false
                for record in records {
                    let hidden: Bool
                    if let liveVisibility = miniaturizer as? LiveWindowVisibilityController {
                        hidden = liveVisibility.miniaturize(
                            windowID: record.windowID,
                            fallbackOriginalFrame: record.originalFrame
                        )
                    } else {
                        hidden = miniaturizer.miniaturize(windowID: record.windowID)
                    }
                    if hidden {
                        miniaturizedIDs.append(record.windowID)
                    } else {
                        anyFailed = true
                        break
                    }
                }
                if anyFailed {
                    for wid in miniaturizedIDs {
                        _ = miniaturizer.unminiaturize(windowID: wid)
                    }
                    try? journal.removeRestoredWindows(windowIDs)
                    throw WindowSpaceStashError.allDegradationMethodsFailed(degradationReason)
                }
                let updated = records.map { rec in
                    var copy = rec
                    copy.stashMethod = .miniaturizeHide
                    copy.stashSpaceID = nil
                    copy.wasMiniaturized = true
                    return copy
                }
                return StashExecutionResult(
                    records: updated,
                    methodUsed: .miniaturizeHide,
                    degradationReason: degradationReason,
                    stashSpaceID: nil
                )
            }
        }

        try? journal.removeRestoredWindows(windowIDs)
        throw WindowSpaceStashError.allDegradationMethodsFailed(degradationReason)
    }

    private func restoreSingleEntry(
        _ entry: StashedWindowRecord,
        targetSpaceID: CGSSpaceID?
    ) -> Bool {
        let safeAlpha: Float = entry.originalAlpha > 0.01 ? entry.originalAlpha : 1.0

        switch entry.stashMethod {
        case .privateSpace:
            guard let targetSpaceID else {
                return false
            }
            let moved = spaceBridge.moveWindows([entry.windowID], toManagedSpace: targetSpaceID)
            if spaceBridge.capabilities.windowAlpha {
                _ = spaceBridge.setWindowAlpha(safeAlpha, for: entry.windowID)
            }
            return moved

        case .alphaOffscreenHide:
            var frameRestored = true
            if let originalFrame = entry.originalFrame, let frameParker {
                if let liveParker = frameParker as? LiveWindowFrameParker, entry.pid > 0 {
                    frameRestored = liveParker.restoreFrame(
                        windowID: entry.windowID,
                        pid: entry.pid,
                        originalFrame: originalFrame
                    )
                } else {
                    frameRestored = frameParker.restoreFrame(windowID: entry.windowID, originalFrame: originalFrame)
                }
            }
            let alphaRestored = spaceBridge.setWindowAlpha(safeAlpha, for: entry.windowID)
            return frameRestored && alphaRestored

        case .miniaturizeHide:
            let restored: Bool
            if let liveVisibility = miniaturizer as? LiveWindowVisibilityController {
                restored = liveVisibility.unminiaturize(windowID: entry.windowID, fallbackOriginalFrame: entry.originalFrame)
            } else {
                restored = miniaturizer?.unminiaturize(windowID: entry.windowID) ?? false
            }
            if spaceBridge.capabilities.windowAlpha {
                _ = spaceBridge.setWindowAlpha(safeAlpha, for: entry.windowID)
            }
            return restored
        }
    }

    static func resolveTargetUserSpace(
        for entry: StashedWindowRecord,
        displays: [ManagedDisplaySpacesSnapshot],
        fallbackTargetSpaceID: CGSSpaceID?
    ) -> CGSSpaceID? {
        // 1. Prefer the target display's CURRENT active .user Space so windows unstashed after
        //    switching macOS desktop Spaces appear on the visible Space rather than a background Space.
        if let displayUUID = entry.displayUUID,
           let matchedDisplay = displays.first(where: { $0.displayIdentifier == displayUUID }) {
            if let current = matchedDisplay.currentSpaceID,
               matchedDisplay.spaces.first(where: { $0.spaceID == current })?.type == .user {
                return current
            }
            // Target display is currently on a native fullscreen Space: fall back to originalSpaceID
            // on that display if it's still a .user Space, else its first .user Space.
            if let originalSpaceID = entry.originalSpaceID,
               matchedDisplay.spaces.first(where: { $0.spaceID == originalSpaceID })?.type == .user {
                return originalSpaceID
            }
            if let firstUser = matchedDisplay.spaces.first(where: { $0.type == .user }) {
                return firstUser.spaceID
            }
        }

        // 2. Display missing or unspecified: prefer primary/first display's active .user Space.
        for display in displays {
            if let current = display.currentSpaceID,
               display.spaces.first(where: { $0.spaceID == current })?.type == .user {
                return current
            }
        }

        // 3. All displays are currently in fullscreen/non-user Spaces: fall back to originalSpaceID if .user.
        if let originalSpaceID = entry.originalSpaceID {
            for display in displays {
                if let space = display.spaces.first(where: { $0.spaceID == originalSpaceID }),
                   space.type == .user {
                    return originalSpaceID
                }
            }
        }

        for display in displays {
            if let firstUser = display.spaces.first(where: { $0.type == .user }) {
                return firstUser.spaceID
            }
        }

        return fallbackTargetSpaceID
    }
}
