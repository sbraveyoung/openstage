import OpenStagePersistence
import OpenStageSystem
import Combine
import CoreGraphics
import Foundation

// MARK: - Stage Domain Model

/// Represents a virtual desktop workspace ("Stage") containing an ordered set of windows,
/// per-display focus memory, and a layout mode.
///
/// ## Z-Order Convention (Reconciled with `StageStoreJournal`)
/// `zOrderWindowIDs` is stored **back-to-front** (`index 0` is the backmost window; `.last` is
/// the frontmost window). This aligns with `StageStoreJournal.assignWindow(..., zIndex: nil)`
/// appending newly added windows to the end of `zOrderWindowIDs`.
/// When restoring window stacking via Accessibility (`WindowFrameApplying`), `StageManager`
/// calls `raiseWindow` strictly in **back-to-front** order (`0 ..< count`), ending with
/// `focusWindow(focusedID)` on the frontmost target window.
public struct Stage: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: StageID
    public var name: String
    public var mode: DefaultWindowMode
    public var windows: [WindowID]
    public var windowRecords: [WindowID: WindowIdentityRecord]
    public var orderIndex: Int
    public var isPinned: Bool
    public var primaryDisplayKey: String?
    public var focusedWindowID: WindowID?
    public var focusedWindowByDisplay: [String: WindowID]
    public var zOrderWindowIDs: [WindowID]
    public var nativeSpaceID: CGSSpaceID?
    public var lastActiveAt: Date?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: StageID = StageID(),
        name: String,
        mode: DefaultWindowMode = .native,
        windows: [WindowID] = [],
        windowRecords: [WindowID: WindowIdentityRecord] = [:],
        orderIndex: Int = 0,
        isPinned: Bool = false,
        primaryDisplayKey: String? = nil,
        focusedWindowID: WindowID? = nil,
        focusedWindowByDisplay: [String: WindowID] = [:],
        zOrderWindowIDs: [WindowID] = [],
        nativeSpaceID: CGSSpaceID? = nil,
        lastActiveAt: Date? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.mode = mode

        let normalizedWindows = Self.deduplicate(windows)
        let windowSet = Set(normalizedWindows)
        self.windows = normalizedWindows
        self.windowRecords = windowRecords.filter { windowSet.contains($0.key) }
        self.orderIndex = orderIndex
        self.isPinned = isPinned
        self.primaryDisplayKey = primaryDisplayKey

        let sanitizedZ = Self.sanitizeZOrder(zOrderWindowIDs, validWindows: normalizedWindows)
        self.zOrderWindowIDs = sanitizedZ

        if let focusedWindowID, windowSet.contains(focusedWindowID) {
            self.focusedWindowID = focusedWindowID
        } else {
            self.focusedWindowID = sanitizedZ.last ?? normalizedWindows.last
        }

        self.focusedWindowByDisplay = focusedWindowByDisplay.filter { windowSet.contains($0.value) }
        self.nativeSpaceID = nativeSpaceID
        self.lastActiveAt = lastActiveAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from record: StageSnapshotRecord) {
        var combinedIDs: [WindowID] = []
        var seen = Set<WindowID>()
        for wid in record.windowIDs where seen.insert(wid).inserted {
            combinedIDs.append(wid)
        }
        var recordsByID: [WindowID: WindowIdentityRecord] = [:]
        for item in record.windows {
            recordsByID[item.windowID] = item
            if seen.insert(item.windowID).inserted {
                combinedIDs.append(item.windowID)
            }
        }

        let validSet = Set(combinedIDs)
        let sanitizedZ = Self.sanitizeZOrder(record.zOrderWindowIDs, validWindows: combinedIDs)
        let resolvedFocus: WindowID?
        if let f = record.focusedWindowID, validSet.contains(f) {
            resolvedFocus = f
        } else {
            resolvedFocus = sanitizedZ.last ?? combinedIDs.last
        }

        var displayFocus: [String: WindowID] = [:]
        for wid in sanitizedZ {
            if let displayKey = recordsByID[wid]?.displayKey, !displayKey.isEmpty {
                displayFocus[displayKey] = wid
            }
        }
        if let resolvedFocus,
           let displayKey = recordsByID[resolvedFocus]?.displayKey,
           !displayKey.isEmpty {
            displayFocus[displayKey] = resolvedFocus
        }

        self.init(
            id: record.id,
            name: record.name,
            mode: record.mode,
            windows: combinedIDs,
            windowRecords: recordsByID,
            orderIndex: record.orderIndex,
            isPinned: record.isPinned,
            primaryDisplayKey: record.primaryDisplayKey,
            focusedWindowID: resolvedFocus,
            focusedWindowByDisplay: displayFocus,
            zOrderWindowIDs: record.zOrderWindowIDs,
            nativeSpaceID: record.nativeSpaceID,
            lastActiveAt: nil,
            createdAt: record.updatedAt,
            updatedAt: record.updatedAt
        )
    }

    public func toSnapshotRecord() -> StageSnapshotRecord {
        let records: [WindowIdentityRecord] = windows.map { wid in
            if let cached = windowRecords[wid] {
                return cached
            }
            return WindowIdentityRecord(
                windowID: wid,
                pid: 0,
                bundleIdentifier: "",
                displayKey: primaryDisplayKey
            )
        }

        return StageSnapshotRecord(
            id: id,
            name: name,
            mode: mode,
            orderIndex: orderIndex,
            isPinned: isPinned,
            primaryDisplayKey: primaryDisplayKey,
            windowIDs: windows,
            windows: records,
            focusedWindowID: focusedWindowID,
            zOrderWindowIDs: zOrderWindowIDs,
            nativeSpaceID: nativeSpaceID,
            updatedAt: updatedAt
        )
    }

    public mutating func upsertWindow(
        _ windowID: WindowID,
        record: WindowIdentityRecord?,
        atZIndex zIndex: Int? = nil,
        timestamp: Date = Date()
    ) {
        if let record {
            windowRecords[windowID] = record
        }
        if !windows.contains(windowID) {
            windows.append(windowID)
        }

        if let zIndex {
            zOrderWindowIDs.removeAll { $0 == windowID }
            let clamped = max(0, min(zIndex, zOrderWindowIDs.count))
            zOrderWindowIDs.insert(windowID, at: clamped)
        } else if !zOrderWindowIDs.contains(windowID) {
            zOrderWindowIDs.append(windowID)
        }

        updatedAt = timestamp
    }

    @discardableResult
    public mutating func removeWindow(_ windowID: WindowID, timestamp: Date = Date()) -> Bool {
        let existed = windows.contains(windowID)
            || zOrderWindowIDs.contains(windowID)
            || windowRecords[windowID] != nil
        guard existed else { return false }

        windows.removeAll { $0 == windowID }
        windowRecords.removeValue(forKey: windowID)
        zOrderWindowIDs.removeAll { $0 == windowID }

        for (key, value) in focusedWindowByDisplay where value == windowID {
            focusedWindowByDisplay.removeValue(forKey: key)
        }

        if focusedWindowID == windowID {
            focusedWindowID = zOrderWindowIDs.last ?? windows.last
        }

        updatedAt = timestamp
        return true
    }

    public mutating func recordFocus(
        _ windowID: WindowID,
        displayKey: String? = nil,
        timestamp: Date = Date()
    ) {
        guard windows.contains(windowID) else { return }
        zOrderWindowIDs.removeAll { $0 == windowID }
        zOrderWindowIDs.append(windowID)
        focusedWindowID = windowID
        if let displayKey, !displayKey.isEmpty {
            focusedWindowByDisplay[displayKey] = windowID
        }
        updatedAt = timestamp
    }

    /// Computes the strictly **back-to-front** window raise sequence and final focus target.
    ///
    /// Index `0` of `ordered` should be passed to `raiseWindow` first, and `focused` (always at
    /// `ordered.last` when non-nil) should be raised last and activated via `focusWindow`.
    public func restorationZOrderBackToFront(
        forActiveDisplayKey displayKey: String? = nil
    ) -> (ordered: [WindowID], focused: WindowID?) {
        let validSet = Set(windows)
        var seen = Set<WindowID>()
        var knownZ: [WindowID] = []
        knownZ.reserveCapacity(windows.count)

        for wid in zOrderWindowIDs where validSet.contains(wid) && seen.insert(wid).inserted {
            knownZ.append(wid)
        }

        var missing: [WindowID] = []
        for wid in windows where seen.insert(wid).inserted {
            missing.append(wid)
        }

        var ordered = missing + knownZ
        let focusCandidate: WindowID?
        if let displayKey,
           let perDisplay = focusedWindowByDisplay[displayKey],
           validSet.contains(perDisplay) {
            focusCandidate = perDisplay
        } else if let focusedWindowID, validSet.contains(focusedWindowID) {
            focusCandidate = focusedWindowID
        } else {
            focusCandidate = ordered.last
        }

        if let focusCandidate {
            ordered.removeAll { $0 == focusCandidate }
            ordered.append(focusCandidate)
        }

        return (ordered: ordered, focused: focusCandidate)
    }

    public static func identityRecord(from tracked: TrackedWindow) -> WindowIdentityRecord {
        WindowIdentityRecord(
            windowID: tracked.windowID,
            pid: Int32(tracked.pid),
            bundleIdentifier: tracked.bundleIdentifier ?? "",
            appName: tracked.appName,
            title: tracked.title,
            displayKey: tracked.displayStableKey,
            lastKnownFrame: PersistedRect(tracked.frame),
            isNativeFullScreen: tracked.isFullscreen,
            isMinimized: tracked.isMinimized
        )
    }

    private static func deduplicate(_ ids: [WindowID]) -> [WindowID] {
        var seen = Set<WindowID>()
        var result: [WindowID] = []
        result.reserveCapacity(ids.count)
        for id in ids where seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }

    private static func sanitizeZOrder(_ zOrder: [WindowID], validWindows: [WindowID]) -> [WindowID] {
        let validSet = Set(validWindows)
        var seen = Set<WindowID>()
        var known: [WindowID] = []
        known.reserveCapacity(validWindows.count)

        for id in zOrder where validSet.contains(id) && seen.insert(id).inserted {
            known.append(id)
        }
        var missing: [WindowID] = []
        for id in validWindows where seen.insert(id).inserted {
            missing.append(id)
        }
        return missing + known
    }
}

// MARK: - Boundary Protocols

@MainActor
public protocol WindowTrackingProviding: AnyObject {
    var windows: [TrackedWindow] { get }
    var focusedWindowID: WindowID? { get }
    var windowsPublisher: AnyPublisher<[TrackedWindow], Never> { get }
    var eventsPublisher: AnyPublisher<WindowInventoryEvent, Never> { get }
    func window(for id: WindowID) -> TrackedWindow?
    func refreshNow() async
}

public extension WindowTrackingProviding {
    func refreshNow() async {}
}

extension WindowTracker: WindowTrackingProviding {}

public protocol NativeSpaceCoordinating: Sendable {
    var isSpaceTransitionActive: Bool { get }
    func isWindowInNativeFullScreen(windowID: WindowID) -> Bool
    func nativeFullScreenWindowIDs(in windowIDs: [WindowID]) -> Set<WindowID>
    func isDisplayInNativeFullScreen(displayIdentifier: String) -> Bool
    func shouldPauseRelayout(forDisplayIdentifier displayIdentifier: String?) -> Bool
    func isWindowEligibleForStageStash(_ window: WindowIdentityRecord) -> Bool
    @discardableResult
    func addTransitionStateObserver(_ observer: @escaping @Sendable (Bool) -> Void) -> UUID
    func removeTransitionStateObserver(_ token: UUID)
}

public extension NativeSpaceCoordinating {
    func nativeFullScreenWindowIDs(in windowIDs: [WindowID]) -> Set<WindowID> {
        var result = Set<WindowID>()
        for wid in windowIDs where isWindowInNativeFullScreen(windowID: wid) {
            result.insert(wid)
        }
        return result
    }

    @discardableResult
    func addTransitionStateObserver(_ observer: @escaping @Sendable (Bool) -> Void) -> UUID {
        UUID()
    }

    func removeTransitionStateObserver(_ token: UUID) {}
}

extension NativeSpaceCoordinator: NativeSpaceCoordinating {}

public enum WindowStageSharingIneligibility: String, Sendable, Equatable, Hashable {
    case pinnedDisplay
    case stageExcludedApp
    case unsupportedWindow
}

public protocol StageWindowPolicyProviding: Sendable {
    func shouldManageWindow(_ tracked: TrackedWindow) -> Bool
    func isWindowSharedAcrossStages(_ tracked: TrackedWindow) -> Bool
    func isStageExcluded(bundleIdentifier: String?) -> Bool
    func preferredStageTarget(for tracked: TrackedWindow, stages: [Stage]) -> StageID?
}

public extension StageWindowPolicyProviding {
    func isStageExcluded(bundleIdentifier _: String?) -> Bool {
        false
    }
}

public struct DefaultStageWindowPolicy: StageWindowPolicyProviding, Sendable {
    public init() {}

    public func shouldManageWindow(_ tracked: TrackedWindow) -> Bool {
        guard tracked.windowID.rawValue != 0 else { return false }
        if tracked.pid == ProcessInfo.processInfo.processIdentifier
            || tracked.bundleIdentifier?.lowercased() == "com.openstage.macos" {
            return false
        }
        return true
    }

    public func isWindowSharedAcrossStages(_ tracked: TrackedWindow) -> Bool {
        false
    }

    public func isStageExcluded(bundleIdentifier: String?) -> Bool {
        false
    }

    public func preferredStageTarget(for tracked: TrackedWindow, stages: [Stage]) -> StageID? {
        nil
    }
}

// MARK: - Switch Outcomes, Events, and Errors

public enum StageSwitchReason: String, Codable, Sendable, Equatable, Hashable {
    case userAction
    case shortcut
    case urlScheme
    case stagesBar
    case menuBar
    case deferredExposureResume
    case bootstrapRecovery
    case continuity
}

public enum StageSwitchDeferralReason: Sendable, Equatable {
    case desktopExposureActive(DesktopExposureState)
    case nativeSpaceTransition
}

public struct StageSwitchSummary: Sendable, Equatable {
    public let fromStageID: StageID?
    public let toStageID: StageID
    public let reason: StageSwitchReason
    public let stashedWindowCount: Int
    public let restoredWindowCount: Int
    public let focusedWindowID: WindowID?
    public let stashMethodUsed: StashMethod?
    public let degradationReason: StashDegradationReason?
    public let isLayoutPaused: Bool
    public let completedAt: Date

    public init(
        fromStageID: StageID?,
        toStageID: StageID,
        reason: StageSwitchReason,
        stashedWindowCount: Int,
        restoredWindowCount: Int,
        focusedWindowID: WindowID?,
        stashMethodUsed: StashMethod?,
        degradationReason: StashDegradationReason?,
        isLayoutPaused: Bool,
        completedAt: Date = Date()
    ) {
        self.fromStageID = fromStageID
        self.toStageID = toStageID
        self.reason = reason
        self.stashedWindowCount = stashedWindowCount
        self.restoredWindowCount = restoredWindowCount
        self.focusedWindowID = focusedWindowID
        self.stashMethodUsed = stashMethodUsed
        self.degradationReason = degradationReason
        self.isLayoutPaused = isLayoutPaused
        self.completedAt = completedAt
    }
}

public enum StageSwitchResult: Sendable, Equatable {
    case switched(StageSwitchSummary)
    case alreadyActive(StageID)
    case coalesced(supersededBy: StageID)
    case deferred(StageSwitchDeferralReason)
    case cancelled
}

public enum StageManagerEvent: Sendable, Equatable {
    case stagesUpdated([Stage])
    case stageSwitched(StageSwitchSummary)
    case stageModeChanged(stageID: StageID, mode: DefaultWindowMode)
    case switchDeferred(targetStageID: StageID, reason: StageSwitchDeferralReason)
    case windowMoved(windowID: WindowID, from: StageID?, to: StageID)
    case windowStageAssignmentsChanged(windowID: WindowID, removedFromStageIDs: [StageID], addedToStageIDs: [StageID])
}

public enum StageManagerError: Error, Sendable, Equatable, LocalizedError {
    case stageNotFound(StageID)
    case invalidStageName
    case cannotDeleteLastStage
    case invalidDestinationStage(StageID)
    case windowNotManaged(WindowID)
    case windowIneligibleForSharing(WindowID, WindowStageSharingIneligibility)
    case cannotRemoveWindowFromOnlyStage(WindowID)
    case switchFailed(underlying: String)

    public var errorDescription: String? {
        switch self {
        case let .stageNotFound(id):
            return "Stage \(id) was not found."
        case .invalidStageName:
            return "Stage name cannot be empty."
        case .cannotDeleteLastStage:
            return "Cannot delete the last remaining Stage."
        case let .invalidDestinationStage(id):
            return "Destination Stage \(id) is invalid."
        case let .windowNotManaged(windowID):
            return "Window \(windowID.rawValue) is not managed by any Stage."
        case let .windowIneligibleForSharing(windowID, reason):
            return "Window \(windowID.rawValue) cannot be shared across Stages (\(reason.rawValue))."
        case let .cannotRemoveWindowFromOnlyStage(windowID):
            return "Window \(windowID.rawValue) must remain in at least one Stage."
        case let .switchFailed(underlying):
            return "Stage switch failed: \(underlying)"
        }
    }
}
