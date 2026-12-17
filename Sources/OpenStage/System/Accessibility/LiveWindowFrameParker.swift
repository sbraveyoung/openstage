import CoreGraphics
import Foundation
import OpenStagePersistence
import os

/// Concrete `WindowFrameParking` implementation used by `WindowSpaceStash` `.alphaOffscreenHide`
/// degradation so alpha-hidden windows are parked at the bottom-right corner of a valid active
/// display (`(display.maxX - 2, display.maxY - 2)`) rather than intercepting clicks in place.
public final class LiveWindowFrameParker: WindowFrameParking, @unchecked Sendable {
    private let axClient: any AXClientProviding
    private let axThreadRegistry: (any AppAXThreadScheduling)?
    private let fallbackAXQueue = DispatchQueue(label: "com.openstage.frameparker.ax.fallback", qos: .userInitiated)
    private let pidLookup: @Sendable (WindowID) -> pid_t?
    private let frameLookup: @Sendable (WindowID) -> CGRect?
    private struct State: Sendable {
        var synchronousRestore: Bool = false
        var actionEpochByWindowID: [WindowID: UInt64] = [:]
        var parkedOrRolledBackWindowIDs: Set<WindowID> = []
    }

    private let desktopBoundsProvider: (@Sendable () -> CGRect)?
    private let displaysProvider: (@Sendable () -> [CGRect])?
    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(
        axClient: any AXClientProviding,
        axThreadRegistry: (any AppAXThreadScheduling)? = nil,
        pidLookup: @escaping @Sendable (WindowID) -> pid_t? = WindowAccessibility.liveWindowServerPIDLookup,
        frameLookup: @escaping @Sendable (WindowID) -> CGRect? = LiveWindowFrameParker.liveWindowServerFrameLookup,
        desktopBoundsProvider: (@Sendable () -> CGRect)? = nil,
        displaysProvider: (@Sendable () -> [CGRect])? = nil
    ) {
        self.axClient = axClient
        self.axThreadRegistry = axThreadRegistry
        self.pidLookup = pidLookup
        self.frameLookup = frameLookup
        self.desktopBoundsProvider = desktopBoundsProvider
        self.displaysProvider = displaysProvider
    }

    public func readFrame(of windowID: WindowID) -> PersistedRect? {
        if let cgFrame = frameLookup(windowID), !cgFrame.isNull, cgFrame.width > 0, cgFrame.height > 0 {
            return PersistedRect(cgFrame)
        }
        // Red Line 1: never run synchronous LiveAXClient IPC on the main thread.
        guard !(Thread.isMainThread && (axThreadRegistry != nil || axClient is LiveAXClient)) else {
            return nil
        }
        guard axClient.isProcessTrusted(),
              let pid = pidLookup(windowID),
              pid > 0,
              let snapshot = try? axClient.readWindowSnapshot(pid: pid, windowID: windowID),
              !snapshot.frame.isNull,
              snapshot.frame.width > 0,
              snapshot.frame.height > 0 else {
            return nil
        }
        return PersistedRect(snapshot.frame)
    }

    public func parkOffscreen(
        windowID: WindowID,
        originalFrame: PersistedRect?
    ) -> Bool {
        parkOffscreen(
            windowID: windowID,
            originalFrame: originalFrame,
            avoidAdjacentDisplaySpill: true
        )
    }

    public func parkOffscreen(
        windowID: WindowID,
        originalFrame: PersistedRect?,
        avoidAdjacentDisplaySpill: Bool
    ) -> Bool {
        guard let pid = pidLookup(windowID), pid > 0 else {
            return false
        }
        return parkOffscreen(
            windowID: windowID,
            pid: pid,
            originalFrame: originalFrame,
            avoidAdjacentDisplaySpill: avoidAdjacentDisplaySpill
        )
    }

    public func parkOffscreen(
        windowID: WindowID,
        pid: pid_t,
        originalFrame: PersistedRect?,
        avoidAdjacentDisplaySpill: Bool = true,
        onRejectedByClamp: (@Sendable (WindowID, pid_t) -> Void)? = nil
    ) -> Bool {
        guard axClient.isProcessTrusted(), pid > 0 else {
            return false
        }
        let sourceRect = originalFrame?.cgRect ?? readFrame(of: windowID)?.cgRect
        guard let sourceRect, !sourceRect.isNull, sourceRect.width > 0, sourceRect.height > 0 else {
            return false
        }
        let validDisplays = resolvedValidDisplays(from: nil)
        guard let parked = Self.selectSafeParkDisplayAndFrame(
            from: validDisplays,
            for: sourceRect,
            avoidAdjacentDisplaySpill: avoidAdjacentDisplaySpill
        ) else {
            return false
        }
        let parkedFrame = parked.frame
        let expectedEpoch = lock.withLock { state -> UInt64 in
            let next = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
            state.actionEpochByWindowID[windowID] = next
            state.parkedOrRolledBackWindowIDs.insert(windowID)
            return next
        }
        if shouldRouteAXAsynchronously {
            dispatchAX(for: pid) { [weak self, axClient] in
                guard let self,
                      self.lock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                    return
                }
                guard let applied = try? axClient.setWindowFrame(parkedFrame, pid: pid, windowID: windowID) else {
                    let stillCurrent = self.lock.withLock { state -> Bool in
                        guard state.actionEpochByWindowID[windowID] == expectedEpoch else { return false }
                        _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                        return true
                    }
                    if stillCurrent {
                        onRejectedByClamp?(windowID, pid)
                    }
                    return
                }
                if applied.width <= 0 || applied.height <= 0 {
                    // Hidden/background processes (e.g. Qt/WeChat during unhide transition) can return
                    // `(0,0,0,0)` from AX read-back; treat this as unreadable rather than an onscreen clamp
                    // so we never write `sourceRect` back or fire `onRejectedByClamp` -> `app.hide()`.
                    self.lock.withLock { state in
                        if state.actionEpochByWindowID[windowID] == expectedEpoch {
                            _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                        }
                    }
                    return
                }
                if !self.isFrameCornerParked(applied, in: validDisplays) {
                    let stillCurrent = self.lock.withLock { state -> Bool in
                        guard state.actionEpochByWindowID[windowID] == expectedEpoch else { return false }
                        _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                        return true
                    }
                    guard stillCurrent else {
                        return
                    }
                    _ = try? axClient.setWindowFrame(sourceRect, pid: pid, windowID: windowID)
                    OpenStageLog.stage.info(
                        "Rolled back clamped offscreen park for window \(windowID.rawValue) (pid \(pid)): applied=(\(Int(applied.origin.x)),\(Int(applied.origin.y))) -> source=(\(Int(sourceRect.origin.x)),\(Int(sourceRect.origin.y)))."
                    )
                    onRejectedByClamp?(windowID, pid)
                }
            }
            return true
        }
        do {
            let applied = try axClient.setWindowFrame(parkedFrame, pid: pid, windowID: windowID)
            if applied.width <= 0 || applied.height <= 0 {
                lock.withLock { state in
                    if state.actionEpochByWindowID[windowID] == expectedEpoch {
                        _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                    }
                }
                return false
            }
            if !isFrameCornerParked(applied, in: validDisplays) {
                lock.withLock { state in
                    if state.actionEpochByWindowID[windowID] == expectedEpoch {
                        _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                    }
                }
                _ = try? axClient.setWindowFrame(sourceRect, pid: pid, windowID: windowID)
                OpenStageLog.stage.info(
                    "Rolled back clamped offscreen park for window \(windowID.rawValue) (pid \(pid)): applied=(\(Int(applied.origin.x)),\(Int(applied.origin.y))) -> source=(\(Int(sourceRect.origin.x)),\(Int(sourceRect.origin.y)))."
                )
                onRejectedByClamp?(windowID, pid)
                return false
            }
            return true
        } catch {
            let stillCurrent = lock.withLock { state -> Bool in
                guard state.actionEpochByWindowID[windowID] == expectedEpoch else { return false }
                _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                return true
            }
            if stillCurrent {
                onRejectedByClamp?(windowID, pid)
            }
            return false
        }
    }

    private func resolvedValidDisplays(from displays: [CGRect]?) -> [CGRect] {
        let candidateDisplays = displays
            ?? displaysProvider?()
            ?? (desktopBoundsProvider.map { [$0()] } ?? Self.liveDisplayBounds())
        return candidateDisplays.filter {
            !$0.isNull && !$0.isEmpty && $0.width >= 4 && $0.height >= 4
        }
    }

    public static func isFrameCornerParked(_ rect: CGRect, in displays: [CGRect]) -> Bool {
        guard !displays.isEmpty else { return false }
        let rectArea = max(0, rect.width) * max(0, rect.height)
        if rectArea > 0 {
            // If >15% of the window's area is visibly inside any display (i.e. <85% offscreen),
            // it is a normal visible window (e.g., a small utility/PiP widget in the bottom-right
            // corner or a window in the top-left of a diagonally adjacent monitor), NOT corner-parked.
            var totalVisibleArea: CGFloat = 0
            for display in displays {
                let overlap = display.intersection(rect)
                if !overlap.isNull && !overlap.isEmpty {
                    let overlapArea = overlap.width * overlap.height
                    if overlapArea > rectArea * 0.15 {
                        return false
                    }
                    totalVisibleArea += overlapArea
                }
            }
            if totalVisibleArea > rectArea * 0.15 {
                return false
            }
        }
        for display in displays {
            if rect.origin.x >= display.maxX - 64
                && rect.origin.y >= display.maxY - 80
                && rect.origin.x <= display.maxX + 64
                && rect.origin.y <= display.maxY + 80 {
                return true
            }
        }
        return !displays.contains(where: { $0.intersects(rect) })
    }

    public func isFrameCornerParked(_ rect: CGRect, in displays: [CGRect]? = nil) -> Bool {
        let validDisplays = resolvedValidDisplays(from: displays)
        return Self.isFrameCornerParked(rect, in: validDisplays)
    }

    /// Ledger-first corner-park check: prefers explicit `parkedOrRolledBackWindowIDs` tracking,
    /// falling back to the strict >=85%-offscreen geometric heuristic for cold-start orphan rescue.
    public func isWindowCornerParked(
        windowID: WindowID,
        frame: CGRect,
        in displays: [CGRect]? = nil
    ) -> Bool {
        if isWindowTrackedAsParkedOrRolledBack(windowID) {
            return true
        }
        return isFrameCornerParked(frame, in: displays)
    }

    /// Detects a window frame that macOS clamped flush against a display's bottom-right edge
    /// (typically after corner-parking `(maxX-2, maxY-2)` when `NSRunningApplication.hide()` declined).
    public static func isFrameClampedToBottomRightCorner(_ rect: CGRect, in displays: [CGRect]) -> Bool {
        guard !displays.isEmpty else { return false }
        return displays.contains { display in
            abs(rect.maxX - display.maxX) <= 12
                && abs(rect.maxY - display.maxY) <= 12
                && (rect.origin.x > display.origin.x + 24 && rect.origin.y > display.origin.y + 80)
        }
    }

    public func isFrameClampedToBottomRightCorner(_ rect: CGRect, in displays: [CGRect]? = nil) -> Bool {
        let validDisplays = resolvedValidDisplays(from: displays)
        return Self.isFrameClampedToBottomRightCorner(rect, in: validDisplays)
    }

    private static func selectSafeParkDisplayAndFrame(
        from displays: [CGRect],
        for sourceRect: CGRect,
        avoidAdjacentDisplaySpill: Bool
    ) -> (display: CGRect, frame: CGRect)? {
        guard !displays.isEmpty else { return nil }
        func candidateFrame(on display: CGRect) -> CGRect? {
            let origin = CGPoint(x: display.maxX - 2, y: display.maxY - 2)
            guard display.contains(origin) else { return nil }
            return CGRect(origin: origin, size: sourceRect.size)
        }
        func spillsOntoOtherDisplay(_ frame: CGRect, anchorDisplay: CGRect) -> Bool {
            displays.contains { other in
                other != anchorDisplay && other.intersects(frame)
            }
        }
        if let preferred = selectParkDisplay(from: displays, for: sourceRect),
           let preferredFrame = candidateFrame(on: preferred),
           (!avoidAdjacentDisplaySpill || !spillsOntoOtherDisplay(preferredFrame, anchorDisplay: preferred)) {
            return (preferred, preferredFrame)
        }
        let cleanCandidates = displays
            .sorted { ($0.maxX, $0.maxY) > ($1.maxX, $1.maxY) }
            .compactMap { display -> (display: CGRect, frame: CGRect)? in
                guard let frame = candidateFrame(on: display),
                      !spillsOntoOtherDisplay(frame, anchorDisplay: display) else {
                    return nil
                }
                return (display, frame)
            }
        if let bestClean = cleanCandidates.first {
            return bestClean
        }
        if let fallbackDisplay = selectParkDisplay(from: displays, for: sourceRect),
           let fallbackFrame = candidateFrame(on: fallbackDisplay) {
            return (fallbackDisplay, fallbackFrame)
        }
        return nil
    }

    private static func selectParkDisplay(from displays: [CGRect], for sourceRect: CGRect) -> CGRect? {
        guard !displays.isEmpty else { return nil }
        let intersecting = displays.compactMap { display -> (display: CGRect, area: CGFloat)? in
            let intersection = display.intersection(sourceRect)
            guard !intersection.isNull, !intersection.isEmpty else { return nil }
            return (display, intersection.width * intersection.height)
        }
        if let best = intersecting.max(by: { $0.area < $1.area }) {
            return best.display
        }
        return displays.max { ($0.maxX, $0.maxY) < ($1.maxX, $1.maxY) }
    }

    public func setSynchronousRestoreMode(_ enabled: Bool) {
        lock.withLock { $0.synchronousRestore = enabled }
    }

    public var isSynchronousRestoreMode: Bool {
        lock.withLock { $0.synchronousRestore }
    }

    public func restoreFrame(windowID: WindowID, originalFrame: PersistedRect) -> Bool {
        guard let pid = pidLookup(windowID), pid > 0 else {
            return false
        }
        return restoreFrame(windowID: windowID, pid: pid, originalFrame: originalFrame)
    }

    public func isWindowTrackedAsParkedOrRolledBack(_ windowID: WindowID) -> Bool {
        lock.withLock { $0.parkedOrRolledBackWindowIDs.contains(windowID) }
    }

    public func clearTrackedParkState(for windowID: WindowID) {
        lock.withLock {
            _ = $0.parkedOrRolledBackWindowIDs.remove(windowID)
            _ = $0.actionEpochByWindowID.removeValue(forKey: windowID)
        }
    }

    public func restoreFrame(
        windowID: WindowID,
        pid: pid_t,
        originalFrame: PersistedRect,
        timeout: DispatchTimeInterval = .milliseconds(450)
    ) -> Bool {
        guard axClient.isProcessTrusted(), pid > 0 else {
            return false
        }
        let targetRect = originalFrame.cgRect
        let (syncMode, expectedEpoch, wasTracked) = lock.withLock { state -> (Bool, UInt64, Bool) in
            let next = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
            state.actionEpochByWindowID[windowID] = next
            let removed = state.parkedOrRolledBackWindowIDs.remove(windowID) != nil
            return (state.synchronousRestore, next, removed)
        }
        if syncMode, let registry = axThreadRegistry {
            let semaphore = DispatchSemaphore(value: 0)
            let stateLock = self.lock
            let succeededBox = OSAllocatedUnfairLock(initialState: false)
            Task.detached(priority: .userInitiated) { [axClient] in
                do {
                    let applied = try await registry.schedule(for: pid) { () throws -> Bool in
                        guard stateLock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                            return false
                        }
                        _ = try axClient.setWindowFrame(targetRect, pid: pid, windowID: windowID)
                        return true
                    }
                    succeededBox.withLock { $0 = applied }
                } catch {
                    succeededBox.withLock { $0 = false }
                }
                semaphore.signal()
            }
            let waitResult = semaphore.wait(timeout: .now() + timeout)
            let ok = (waitResult == .success) && succeededBox.withLock { $0 }
            if !ok, wasTracked {
                lock.withLock { state in
                    if state.actionEpochByWindowID[windowID] == expectedEpoch {
                        state.parkedOrRolledBackWindowIDs.insert(windowID)
                    }
                }
            }
            return ok
        }
        if !syncMode && shouldRouteAXAsynchronously {
            dispatchAX(for: pid) { [weak self, axClient] in
                guard self?.lock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                    return
                }
                _ = try? axClient.setWindowFrame(targetRect, pid: pid, windowID: windowID)
            }
            return true
        }
        do {
            _ = try axClient.setWindowFrame(targetRect, pid: pid, windowID: windowID)
            return true
        } catch {
            if wasTracked {
                lock.withLock { state in
                    if state.actionEpochByWindowID[windowID] == expectedEpoch {
                        state.parkedOrRolledBackWindowIDs.insert(windowID)
                    }
                }
            }
            return false
        }
    }

    /// Restores multiple parked/offscreen frames concurrently grouped by PID under a single
    /// bounded wall-clock deadline (`totalTimeout`), avoiding O(K * 450ms) serial main-thread stalls.
    public func restoreFramesBatchSynchronously(
        _ items: [(windowID: WindowID, pid: pid_t, originalFrame: PersistedRect)],
        totalTimeout: DispatchTimeInterval = .milliseconds(600)
    ) -> [WindowID: Bool] {
        guard !items.isEmpty else { return [:] }
        guard axClient.isProcessTrusted() else {
            return Dictionary(uniqueKeysWithValues: items.map { ($0.windowID, false) })
        }
        guard let registry = axThreadRegistry else {
            var results: [WindowID: Bool] = [:]
            for item in items {
                results[item.windowID] = restoreFrame(
                    windowID: item.windowID,
                    pid: item.pid,
                    originalFrame: item.originalFrame
                )
            }
            return results
        }

        struct PreparedItem: Sendable {
            let windowID: WindowID
            let pid: pid_t
            let targetRect: CGRect
            let expectedEpoch: UInt64
            let wasTracked: Bool
        }

        var prepared: [PreparedItem] = []
        prepared.reserveCapacity(items.count)
        var initialResults: [WindowID: Bool] = [:]
        for item in items {
            guard item.pid > 0 else {
                initialResults[item.windowID] = false
                continue
            }
            let (expectedEpoch, wasTracked) = lock.withLock { state -> (UInt64, Bool) in
                let next = (state.actionEpochByWindowID[item.windowID] ?? 0) &+ 1
                state.actionEpochByWindowID[item.windowID] = next
                let removed = state.parkedOrRolledBackWindowIDs.remove(item.windowID) != nil
                return (next, removed)
            }
            prepared.append(
                PreparedItem(
                    windowID: item.windowID,
                    pid: item.pid,
                    targetRect: item.originalFrame.cgRect,
                    expectedEpoch: expectedEpoch,
                    wasTracked: wasTracked
                )
            )
            initialResults[item.windowID] = false
        }

        let resultsLock = OSAllocatedUnfairLock(initialState: initialResults)
        let grouped = Dictionary(grouping: prepared, by: \.pid)
        let group = DispatchGroup()
        let stateLock = self.lock

        for (pid, pidItems) in grouped {
            group.enter()
            Task.detached(priority: .userInitiated) { [axClient] in
                defer { group.leave() }
                for item in pidItems {
                    do {
                        let applied = try await registry.schedule(for: pid) { () throws -> Bool in
                            guard stateLock.withLock({ $0.actionEpochByWindowID[item.windowID] }) == item.expectedEpoch else {
                                return false
                            }
                            _ = try axClient.setWindowFrame(item.targetRect, pid: pid, windowID: item.windowID)
                            return true
                        }
                        if applied {
                            resultsLock.withLock { $0[item.windowID] = true }
                        }
                    } catch {
                        // Leave false in resultsLock so caller preserves rescue journal entry.
                    }
                }
            }
        }

        _ = group.wait(timeout: .now() + totalTimeout)
        let finalResults = resultsLock.withLock { $0 }
        for item in prepared where finalResults[item.windowID] != true && item.wasTracked {
            lock.withLock { state in
                if state.actionEpochByWindowID[item.windowID] == item.expectedEpoch {
                    state.parkedOrRolledBackWindowIDs.insert(item.windowID)
                }
            }
        }
        return finalResults
    }

    private var shouldRouteAXAsynchronously: Bool {
        axThreadRegistry != nil || (Thread.isMainThread && axClient is LiveAXClient)
    }

    private func dispatchAX(for pid: pid_t, operation: @escaping @Sendable () -> Void) {
        if let registry = axThreadRegistry {
            Task.detached(priority: .userInitiated) {
                _ = try? await registry.schedule(for: pid) {
                    operation()
                }
            }
            return
        }
        fallbackAXQueue.async(execute: operation)
    }

    public static func liveWindowServerFrameLookup(_ windowID: WindowID) -> CGRect? {
        if let rect = matchFrame(
            in: CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(windowID.rawValue)) as? [[String: Any]],
            windowID: windowID
        ) {
            return rect
        }
        return matchFrame(
            in: CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]],
            windowID: windowID
        )
    }

    private static func matchFrame(in list: [[String: Any]]?, windowID: WindowID) -> CGRect? {
        guard let list else { return nil }
        for info in list {
            if let num = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
               num == windowID.rawValue,
               let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
               let rect = CGRect(dictionaryRepresentation: boundsDict) {
                return rect
            }
        }
        return nil
    }

    public static func liveDisplayBounds() -> [CGRect] {
        var displayCount: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &displayCount) == .success, displayCount > 0 else {
            return [CGDisplayBounds(CGMainDisplayID())]
        }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        guard CGGetActiveDisplayList(displayCount, &displays, &displayCount) == .success, displayCount > 0 else {
            return [CGDisplayBounds(CGMainDisplayID())]
        }
        return displays.prefix(Int(displayCount)).map { CGDisplayBounds($0) }
    }

    public static func liveDesktopUnionBounds() -> CGRect {
        let unionRect = liveDisplayBounds().reduce(CGRect.null) { $0.union($1) }
        return unionRect.isNull ? CGDisplayBounds(CGMainDisplayID()) : unionRect
    }
}
