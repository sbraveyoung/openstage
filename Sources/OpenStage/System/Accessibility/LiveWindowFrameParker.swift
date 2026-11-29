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
            avoidAdjacentDisplaySpill: false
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
        avoidAdjacentDisplaySpill: Bool = false
    ) -> Bool {
        guard axClient.isProcessTrusted(), pid > 0 else {
            return false
        }
        let sourceRect = originalFrame?.cgRect ?? readFrame(of: windowID)?.cgRect
        guard let sourceRect, !sourceRect.isNull, sourceRect.width > 0, sourceRect.height > 0 else {
            return false
        }
        let candidateDisplays: [CGRect]
        if let displaysProvider {
            candidateDisplays = displaysProvider()
        } else if let desktopBoundsProvider {
            candidateDisplays = [desktopBoundsProvider()]
        } else {
            candidateDisplays = Self.liveDisplayBounds()
        }
        let validDisplays = candidateDisplays.filter {
            !$0.isNull && !$0.isEmpty && $0.width >= 4 && $0.height >= 4
        }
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
            return next
        }
        if shouldRouteAXAsynchronously {
            dispatchAX(for: pid) { [weak self, axClient] in
                guard self?.lock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                    return
                }
                _ = try? axClient.setWindowFrame(parkedFrame, pid: pid, windowID: windowID)
            }
            return true
        }
        do {
            _ = try axClient.setWindowFrame(parkedFrame, pid: pid, windowID: windowID)
            return true
        } catch {
            return false
        }
    }

    public func isFrameCornerParked(_ rect: CGRect, in displays: [CGRect]? = nil) -> Bool {
        let candidateDisplays = displays
            ?? displaysProvider?()
            ?? (desktopBoundsProvider.map { [$0()] } ?? Self.liveDisplayBounds())
        let validDisplays = candidateDisplays.filter {
            !$0.isNull && !$0.isEmpty && $0.width >= 4 && $0.height >= 4
        }
        guard !validDisplays.isEmpty else { return false }
        for display in validDisplays {
            if rect.origin.x >= display.maxX - 36
                && rect.origin.y >= display.maxY - 36
                && rect.origin.x <= display.maxX + 36
                && rect.origin.y <= display.maxY + 36 {
                return true
            }
        }
        return !validDisplays.contains(where: { $0.intersects(rect) })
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

    public func restoreFrame(windowID: WindowID, originalFrame: PersistedRect) -> Bool {
        guard let pid = pidLookup(windowID), pid > 0 else {
            return false
        }
        return restoreFrame(windowID: windowID, pid: pid, originalFrame: originalFrame)
    }

    public func restoreFrame(windowID: WindowID, pid: pid_t, originalFrame: PersistedRect) -> Bool {
        guard axClient.isProcessTrusted(), pid > 0 else {
            return false
        }
        let targetRect = originalFrame.cgRect
        let (syncMode, expectedEpoch) = lock.withLock { state -> (Bool, UInt64) in
            let next = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
            state.actionEpochByWindowID[windowID] = next
            return (state.synchronousRestore, next)
        }
        if syncMode, let registry = axThreadRegistry {
            let semaphore = DispatchSemaphore(value: 0)
            let stateLock = self.lock
            Task.detached(priority: .userInitiated) { [axClient] in
                _ = try? await registry.schedule(for: pid) {
                    guard stateLock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                        return
                    }
                    _ = try? axClient.setWindowFrame(targetRect, pid: pid, windowID: windowID)
                }
                semaphore.signal()
            }
            _ = semaphore.wait(timeout: .now() + .milliseconds(450))
            return true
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
            return false
        }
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
