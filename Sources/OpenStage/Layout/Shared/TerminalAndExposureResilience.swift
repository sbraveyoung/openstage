import CoreGraphics
import Foundation
import OpenStagePersistence
import OpenStageSystem
import os

/// Tracks TabStack pane lineage for terminal windows (Kitty, Ghostty, Alacritty, WezTerm, iTerm2, Terminal)
/// across Mission Control transitions, tab detach/attach, and process window re-enumeration so terminal
/// panes preserve their slot assignment without losing tabs.
public final class TabbedTerminalPaneLineage: @unchecked Sendable {
    public struct LineageRecord: Sendable, Equatable {
        public let windowID: WindowID
        public let bundleIdentifier: String
        public let stageID: StageID
        public let displayKey: String
        public let paneID: UUID
        public let recordedAt: Date

        public init(
            windowID: WindowID,
            bundleIdentifier: String,
            stageID: StageID,
            displayKey: String,
            paneID: UUID,
            recordedAt: Date
        ) {
            self.windowID = windowID
            self.bundleIdentifier = bundleIdentifier
            self.stageID = stageID
            self.displayKey = displayKey
            self.paneID = paneID
            self.recordedAt = recordedAt
        }
    }

    private struct State: Sendable {
        var byWindowID: [WindowID: LineageRecord] = [:]
        var lastPaneByStageDisplayBundle: [String: UUID] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let policy: TerminalGridQuantizationPolicy
    private let now: @Sendable () -> Date

    public init(
        policy: TerminalGridQuantizationPolicy = TerminalGridQuantizationPolicy(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.policy = policy
        self.now = now
    }

    public func isTerminalBundle(_ bundleIdentifier: String?) -> Bool {
        policy.isCharacterGridApp(bundleIdentifier: bundleIdentifier)
    }

    public func record(
        windowID: WindowID,
        bundleIdentifier: String?,
        stageID: StageID,
        displayKey: String,
        paneID: UUID
    ) {
        guard let bundleIdentifier, policy.isCharacterGridApp(bundleIdentifier: bundleIdentifier) else {
            return
        }
        let rec = LineageRecord(
            windowID: windowID,
            bundleIdentifier: bundleIdentifier,
            stageID: stageID,
            displayKey: displayKey,
            paneID: paneID,
            recordedAt: now()
        )
        let key = Self.compositeKey(stageID: stageID, displayKey: displayKey, bundleID: bundleIdentifier)
        lock.withLock { state in
            state.byWindowID[windowID] = rec
            state.lastPaneByStageDisplayBundle[key] = paneID
        }
    }

    public func preferredPaneID(
        for windowID: WindowID,
        bundleIdentifier: String?,
        stageID: StageID,
        displayKey: String,
        validPaneIDs: Set<UUID>
    ) -> UUID? {
        guard let bundleIdentifier, policy.isCharacterGridApp(bundleIdentifier: bundleIdentifier) else {
            return nil
        }
        let key = Self.compositeKey(stageID: stageID, displayKey: displayKey, bundleID: bundleIdentifier)
        return lock.withLock { state in
            if let direct = state.byWindowID[windowID],
               direct.stageID == stageID,
               direct.displayKey == displayKey,
               validPaneIDs.contains(direct.paneID) {
                return direct.paneID
            }
            if let fallback = state.lastPaneByStageDisplayBundle[key],
               validPaneIDs.contains(fallback) {
                return fallback
            }
            return nil
        }
    }

    public func pruneClosedWindows(liveWindowIDs: Set<WindowID>) {
        lock.withLock { state in
            state.byWindowID = state.byWindowID.filter { liveWindowIDs.contains($0.key) }
        }
    }

    private static func compositeKey(stageID: StageID, displayKey: String, bundleID: String) -> String {
        "\(stageID.rawValue.uuidString)|\(displayKey)|\(bundleID.lowercased())"
    }
}

/// Quarantines windows that enter macOS native fullscreen (`AXFullScreen == true`) so BSP/TabStack
/// layout passes never attempt to overwrite native fullscreen Spaces, and emits release transitions
/// once the window exits fullscreen.
public final class NativeFullscreenQuarantine: @unchecked Sendable {
    private struct State: Sendable {
        var quarantinedWindowIDs: Set<WindowID> = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var quarantinedWindowIDs: Set<WindowID> {
        lock.withLock { $0.quarantinedWindowIDs }
    }

    public func isQuarantined(_ windowID: WindowID) -> Bool {
        lock.withLock { $0.quarantinedWindowIDs.contains(windowID) }
    }

    /// Updates quarantine membership from a window snapshot list and returns `(entered, exited)`.
    @discardableResult
    public func sync(fullscreenWindowIDs: Set<WindowID>) -> (entered: Set<WindowID>, exited: Set<WindowID>) {
        lock.withLock { state in
            let entered = fullscreenWindowIDs.subtracting(state.quarantinedWindowIDs)
            let exited = state.quarantinedWindowIDs.subtracting(fullscreenWindowIDs)
            state.quarantinedWindowIDs = fullscreenWindowIDs
            return (entered, exited)
        }
    }

    public func release(_ windowID: WindowID) {
        lock.withLock { _ = $0.quarantinedWindowIDs.remove(windowID) }
    }

    public func clear() {
        lock.withLock { $0.quarantinedWindowIDs.removeAll() }
    }
}

/// Bounded debounced post-transition frame drift repair scheduler.
/// Detects windows whose actual AX frame drifted from their tiled target (e.g. after Mission Control exit,
/// app unhide, or Kitty/terminal cell quantization) and schedules at most `maxAttemptsPerWindow` repairs.
public final class DriftRepairScheduler: @unchecked Sendable {
    private struct State: Sendable {
        var attemptCounts: [WindowID: Int] = [:]
        var lastExpectedFrames: [WindowID: CGRect] = [:]
    }

    public let standardTolerance: CGFloat
    public let terminalTolerance: CGFloat
    public let maxAttemptsPerWindow: Int
    private let policy: TerminalGridQuantizationPolicy
    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(
        standardTolerance: CGFloat = 4.0,
        terminalTolerance: CGFloat = 24.0,
        maxAttemptsPerWindow: Int = 3,
        policy: TerminalGridQuantizationPolicy = TerminalGridQuantizationPolicy()
    ) {
        self.standardTolerance = max(1.0, standardTolerance)
        self.terminalTolerance = max(standardTolerance, terminalTolerance)
        self.maxAttemptsPerWindow = max(1, maxAttemptsPerWindow)
        self.policy = policy
    }

    public func recordExpectedFrames(
        _ frames: [WindowID: CGRect],
        resetUnchangedAttempts: Bool = true
    ) {
        lock.withLock { state in
            for (wid, rect) in frames {
                let previous = state.lastExpectedFrames[wid]
                state.lastExpectedFrames[wid] = rect
                if resetUnchangedAttempts
                    || previous == nil
                    || !Self.rectsApproximatelyEqual(previous!, rect, tolerance: 2.0) {
                    state.attemptCounts[wid] = 0
                }
            }
        }
    }

    public func exhaustAttempts(for windowID: WindowID) {
        lock.withLock { state in
            state.attemptCounts[windowID] = maxAttemptsPerWindow
        }
    }

    private static func rectsApproximatelyEqual(
        _ lhs: CGRect,
        _ rhs: CGRect,
        tolerance: CGFloat
    ) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= tolerance
            && abs(lhs.origin.y - rhs.origin.y) <= tolerance
            && abs(lhs.size.width - rhs.size.width) <= tolerance
            && abs(lhs.size.height - rhs.size.height) <= tolerance
    }

    /// Computes windows requiring bounded drift repair given current live AX frames and bundle IDs.
    public func driftedTargets(
        actualFrames: [WindowID: CGRect],
        bundleIDs: [WindowID: String?]
    ) -> [WindowID: CGRect] {
        lock.withLock { state in
            var repairs: [WindowID: CGRect] = [:]
            for (wid, expected) in state.lastExpectedFrames {
                guard let actual = actualFrames[wid] else { continue }
                let attempts = state.attemptCounts[wid, default: 0]
                guard attempts < maxAttemptsPerWindow else { continue }
                let isTerminal = policy.isCharacterGridApp(bundleIdentifier: bundleIDs[wid] ?? nil)
                let tol = isTerminal ? terminalTolerance : standardTolerance
                let dx = abs(actual.minX - expected.minX)
                let dy = abs(actual.minY - expected.minY)
                let dw = abs(actual.width - expected.width)
                let dh = abs(actual.height - expected.height)
                if dx > tol || dy > tol || dw > tol || dh > tol {
                    state.attemptCounts[wid] = attempts + 1
                    repairs[wid] = expected
                }
            }
            return repairs
        }
    }

    public func resetAttempts(for windowIDs: [WindowID]? = nil) {
        lock.withLock { state in
            if let windowIDs {
                for wid in windowIDs {
                    state.attemptCounts[wid] = 0
                }
            } else {
                state.attemptCounts.removeAll()
            }
        }
    }

    public func removeExpectedFrame(for windowID: WindowID) {
        lock.withLock { state in
            _ = state.lastExpectedFrames.removeValue(forKey: windowID)
            _ = state.attemptCounts.removeValue(forKey: windowID)
        }
    }

    public func clear() {
        lock.withLock { state in
            state.attemptCounts.removeAll()
            state.lastExpectedFrames.removeAll()
        }
    }
}
