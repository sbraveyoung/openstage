import AppKit
import CoreGraphics
import Foundation
import OpenStagePersistence
import OpenStageSystem
import os

/// Self-hiding application guard (#7), transient overlay session detection, and uninvited inactive-PID re-isolation.
extension StageManager {
    // MARK: - Self-Hiding App Guard (#7)

    public func shouldAutoUnhideDuringSwitch(pid: pid_t) -> Bool {
        guard pid > 0, !selfHidingSuppressedPIDs.contains(pid) else {
            return false
        }
        let liveVisibilityController = (windowStash as? WindowSpaceStash)?.visibilityContextUpdater as? LiveWindowVisibilityController
        if liveVisibilityController?.isPIDHiddenByOpenStage(pid) == true {
            return true
        }
        return isPIDHiddenByOpenStageOverride?(pid) == true
    }

    public func recordOpenStageUnhide(
        pid: pid_t,
        uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        guard pid > 0 else { return }
        lastOpenStageUnhideUptimeByPID[pid] = uptime
    }

    public func wasPIDRecentlyUnhiddenByOpenStage(
        _ pid: pid_t,
        within windowSeconds: TimeInterval = 1.5
    ) -> Bool {
        guard pid > 0, let lastUnhide = lastOpenStageUnhideUptimeByPID[pid] else {
            return false
        }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        guard (nowUptime - lastUnhide) <= windowSeconds else {
            return false
        }
        if let lastHide = recentlyHiddenUptimeByPID[pid], lastHide >= lastUnhide {
            return false
        }
        return true
    }

    /// Re-stashes inactive-stage windows belonging to `pid` when `pid` unhides in the background without an OpenStage switch.
    @discardableResult
    public func reisolateUninvitedInactivePIDIfNeeded(_ pid: pid_t) -> Bool {
        guard pid > 0,
              isBootstrapped,
              !isSwitching,
              !isReStashingLeakedWindows,
              !desktopExposure.isExposureActive,
              !wasPIDRecentlyUnhiddenByOpenStage(pid, within: 1.5),
              !hasActiveOrRecentOverlayWindow(forPID: pid) else {
            return false
        }
        if hasRecentUserInitiatedOpen(forPID: pid) {
            let activeVisible = activeVisibleWindowIDsAcrossDisplays()
            for stage in stages {
                for wid in stage.windows where !activeVisible.contains(wid) {
                    let ownerPID = windowTracker.window(for: wid)?.pid ?? stage.windowRecords[wid]?.pid ?? 0
                    if ownerPID == pid {
                        onConcealInactiveWindowDuringOverlaySession?(wid, pid)
                    }
                }
            }
            return false
        }
        let wsSnapshot: [WindowID: WindowServerSnapshotEntry] = (NSApp != nil && ((windowAccessibility as? WindowAccessibility)?.usesLiveAXClient == true))
            ? Self.captureWindowServerSnapshot()
            : [:]
        return stashLeakedInactiveWindows(matchingPID: pid, wsSnapshot: wsSnapshot)
    }

    /// Records an explicit startup grace window for a screenshot or floating overlay session so
    /// OpenStage will not re-hide `pid` via `app.hide()` before its elevated overlay window appears.
    public func recordRecentOverlaySession(
        forPID pid: pid_t,
        duration: TimeInterval = 3.0,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        guard pid > 0, duration > 0 else { return }
        let until = nowUptime + duration
        if let existing = overlaySessionGraceUntilByPID[pid], existing >= until {
            return
        }
        overlaySessionGraceUntilByPID[pid] = until
    }

    public func hasActiveOrRecentOverlayWindow(
        forPID pid: pid_t,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard pid > 0 else { return false }
        let isActiveOverlay: Bool
        if let provider = pidHasActiveOverlayWindowProvider {
            isActiveOverlay = provider(pid)
        } else if NSApp != nil && ((windowAccessibility as? WindowAccessibility)?.usesLiveAXClient == true) {
            isActiveOverlay = Self.pidHasElevatedTransientOverlayWindow(pid, monitors: topologyProvider.connectedMonitors())
        } else {
            isActiveOverlay = false
        }
        if isActiveOverlay {
            overlaySessionGraceUntilByPID.removeValue(forKey: pid)
            lastObservedOverlayUptimeByPID[pid] = nowUptime
            return true
        }
        if let graceUntil = overlaySessionGraceUntilByPID[pid] {
            if nowUptime < graceUntil {
                return true
            }
            overlaySessionGraceUntilByPID.removeValue(forKey: pid)
        }
        if let lastObserved = lastObservedOverlayUptimeByPID[pid] {
            if (nowUptime - lastObserved) <= overlayTransitionGraceSeconds {
                return true
            }
            lastObservedOverlayUptimeByPID.removeValue(forKey: pid)
        }
        return false
    }

    public func recordApplicationSelfHidden(
        pid: pid_t,
        uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        guard pid > 0 else { return }
        if let hiddenAt = recentlyHiddenUptimeByPID[pid],
           uptime >= hiddenAt,
           (uptime - hiddenAt) <= 2.5,
           hiddenAt >= (lastOpenStageUnhideUptimeByPID[pid] ?? -.infinity) {
            return
        }
        removePendingPostStashMaterializations(forPID: pid)
        if let lastUnhide = lastOpenStageUnhideUptimeByPID[pid], (uptime - lastUnhide) <= 2.5 {
            let nextCount = (consecutiveSelfHideCountByPID[pid] ?? 0) + 1
            consecutiveSelfHideCountByPID[pid] = nextCount
            if nextCount >= 2 {
                selfHidingSuppressedPIDs.insert(pid)
            }
        }
    }

    public static func isWindowVisibleOnScreenInWindowServer(_ windowID: WindowID) -> Bool {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return true
        }
        for info in list {
            guard let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  number == windowID.rawValue else {
                continue
            }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            let isOnscreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? true
            if isOnscreen && alpha >= 0.05 {
                return true
            }
        }
        return false
    }

    public func clearSelfHidingSuppression(pid: pid_t) {
        selfHidingSuppressedPIDs.remove(pid)
        consecutiveSelfHideCountByPID.removeValue(forKey: pid)
        lastOpenStageUnhideUptimeByPID.removeValue(forKey: pid)
    }

    /// Marks `pid` as the target of a user-initiated open/handoff (e.g. Finder opening a document/image)
    /// so a brand-new focused window created on the active Stage stays there instead of being routed to
    /// an inactive Stage owning older windows of the same app.
    public func recordRecentUserInitiatedOpen(
        pid: pid_t,
        duration: TimeInterval = 2.0,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        guard pid > 0 else { return }
        recentUserInitiatedOpenExpiryByPID[pid] = max(
            recentUserInitiatedOpenExpiryByPID[pid] ?? 0,
            nowUptime + max(0.2, duration)
        )
    }

    public func hasRecentUserInitiatedOpen(
        forPID pid: pid_t,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard pid > 0, let expiry = recentUserInitiatedOpenExpiryByPID[pid] else { return false }
        if nowUptime <= expiry {
            return true
        }
        recentUserInitiatedOpenExpiryByPID.removeValue(forKey: pid)
        return false
    }

    public func clearRecentUserInitiatedOpen(pid: pid_t) {
        recentUserInitiatedOpenExpiryByPID.removeValue(forKey: pid)
    }

    /// Purges all per-PID transient suppression and grace-period state when a host process terminates,
    /// preventing unbounded map growth and state pollution if the kernel reuses `pid` for a new process.
    public func purgeTerminatedPID(_ pid: pid_t) {
        guard pid > 0 else { return }
        selfHidingSuppressedPIDs.remove(pid)
        removePendingPostStashMaterializations(forPID: pid)
        lastOpenStageUnhideUptimeByPID.removeValue(forKey: pid)
        recentlyHiddenUptimeByPID.removeValue(forKey: pid)
        consecutiveSelfHideCountByPID.removeValue(forKey: pid)
        lastObservedOverlayUptimeByPID.removeValue(forKey: pid)
        overlaySessionGraceUntilByPID.removeValue(forKey: pid)
        recentUserInitiatedOpenExpiryByPID.removeValue(forKey: pid)
    }

    func pidOwnsAnyActiveVisibleWindow(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        let activeVisible = activeVisibleWindowIDsAcrossDisplays()
        return activeVisible.contains { wid in
            if windowTracker.window(for: wid)?.pid == pid {
                return true
            }
            return stages.contains { $0.windowRecords[wid]?.pid == pid }
        }
    }

    func shouldForceRecaptureFocusedLeak(
        tracked: TrackedWindow,
        stashedEntry: StashedWindowRecord?
    ) -> Bool {
        if isInactiveFocusStealIsolationActive,
           tracked.pid > 0,
           !wasPIDRecentlyUnhiddenByOpenStage(tracked.pid, within: 1.5),
           !policy.isWindowSharedAcrossStages(tracked),
           !pidOwnsAnyActiveVisibleWindow(tracked.pid) {
            return true
        }
        guard NSApp != nil, lastSwitchCompletedUptime > 0 else {
            return false
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - lastSwitchCompletedUptime
        guard elapsed >= inactiveLeakGuardGraceSeconds, elapsed <= 1.5 else {
            return false
        }
        return stashedEntry != nil || wasPIDRecentlyHiddenBySwitch(tracked.pid, within: 1.5)
    }

    func isInactiveTrackedWindowLeakedOnScreen(
        _ tracked: TrackedWindow,
        pendingEntry: StashedWindowRecord?,
        wsSnapshot: [WindowID: WindowServerSnapshotEntry]? = nil
    ) -> Bool {
        let usesLiveHostServices = NSApp != nil && ((windowAccessibility as? WindowAccessibility)?.usesLiveAXClient == true)
        let wsEntry = wsSnapshot?[tracked.windowID]
        let wsProvesOnScreen: Bool = {
            if let wsEntry {
                return wsEntry.isOnscreen && wsEntry.alpha >= 0.05 && wsEntry.frame.width >= 80 && wsEntry.frame.height >= 60
            }
            if wsSnapshot == nil && usesLiveHostServices {
                return Self.isWindowOnScreenInWindowServer(tracked.windowID)
            }
            return false
        }()
        guard (!tracked.isHiddenByApp || wsProvesOnScreen),
              !tracked.isMinimized,
              !tracked.isFullscreen,
              !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: tracked.windowID) else {
            return false
        }
        let monitors = activeNonMirroredMonitors()
        guard !monitors.isEmpty else { return false }
        let monitorBounds = monitors.map(\.frame)
        let effectiveFrame: CGRect = wsEntry?.frame
            ?? (usesLiveHostServices ? (LiveWindowFrameParker.liveWindowServerFrameLookup(tracked.windowID) ?? tracked.frame) : tracked.frame)
        if let parker = (windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker,
           parker.isFrameCornerParked(effectiveFrame, in: monitorBounds) {
            return false
        }
        if tracked.pid > 0,
           usesLiveHostServices,
           !wsProvesOnScreen,
           let app = NSRunningApplication(processIdentifier: tracked.pid),
           !app.isTerminated,
           app.isHidden {
            return false
        }
        if let pendingEntry {
            switch pendingEntry.stashMethod {
            case .privateSpace:
                let userSpaces = spaceBridge.spacesForWindows([tracked.windowID], mask: .userAndManaged)
                if userSpaces.isEmpty {
                    return false
                }
            case .alphaOffscreenHide:
                if let alpha = spaceBridge.getWindowAlpha(for: tracked.windowID), alpha < 0.05 {
                    return false
                }
            case .miniaturizeHide:
                break
            }
        }
        guard effectiveFrame.width >= 80,
              effectiveFrame.height >= 60,
              monitorBounds.contains(where: { $0.intersects(effectiveFrame) }) else {
            return false
        }
        return true
    }

    public static func isElevatedTransientOverlayWindow(
        layer: Int,
        bounds: CGRect,
        alpha: Double,
        isOnscreen: Bool,
        monitors: [(frame: CGRect, safeArea: CGRect)]
    ) -> Bool {
        // Qt 6 (`QCocoaWindow` with `WindowStaysOnTopHint`) uses `layer == 3` (`kCGFloatingWindowLevel`)
        // for full-display screenshot capture canvases; recognize full-display layer >= 3 canvases while
        // excluding smaller layer-3 panels (Finder Quick Look, floating VoIP/mini widgets).
        let isFullDisplayCaptureCanvas: Bool = layer >= 3
            && !monitors.isEmpty
            && monitors.contains { mon in
                bounds.minX <= mon.frame.minX + 4
                    && bounds.minY <= mon.frame.minY + 4
                    && bounds.width >= mon.frame.width - 8
                    && bounds.height >= mon.frame.height - 8
            }
        let isTransparentCaptureShield = (
            (layer >= 20 && bounds.width >= 400 && bounds.height >= 300)
                || isFullDisplayCaptureCanvas
        ) && alpha >= 0.0
        guard isOnscreen,
              (layer >= 8 || isFullDisplayCaptureCanvas),
              (alpha > 0.01 || isTransparentCaptureShield),
              bounds.width >= 16,
              bounds.height >= 16 else {
            return false
        }
        // Exclude top-edge menu bar NSStatusItem icons (layer 25) while keeping in-desktop screenshot toolbars (layer 25/101/1000).
        if layer == 25 {
            let inTopMenuStrip: Bool
            if monitors.isEmpty {
                inTopMenuStrip = bounds.minY <= 4 && bounds.height <= 44 && bounds.width <= 180
            } else {
                inTopMenuStrip = monitors.contains { mon in
                    let horizontalMatch = bounds.minX >= mon.frame.minX - 4 && bounds.maxX <= mon.frame.maxX + 4
                    guard horizontalMatch else { return false }
                    if mon.safeArea.minY > mon.frame.minY {
                        return bounds.maxY <= mon.safeArea.minY + 2
                    }
                    return bounds.minY <= mon.frame.minY + 4 && bounds.height <= 40 && bounds.width <= 180
                }
            }
            if inTopMenuStrip {
                return false
            }
        }
        return true
    }

    private static func pidHasElevatedTransientOverlayWindow(_ pid: pid_t, monitors: [MonitorSnapshot]) -> Bool {
        guard pid > 0,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let targetBundlePrefix = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let monitorBounds = monitors.map { (frame: $0.frame, safeArea: $0.safeAreaFrame) }
        for info in list {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = info[kCGWindowLayer as String] as? Int else {
                continue
            }
            let matchesOwner: Bool
            if ownerPID == pid {
                matchesOwner = true
            } else if layer >= 20 {
                let ownerName = (info[kCGWindowOwnerName as String] as? String)?.lowercased() ?? ""
                if ownerName == "screencaptureui" {
                    matchesOwner = true
                } else if let targetBundlePrefix, !targetBundlePrefix.isEmpty,
                          let ownerBundle = NSRunningApplication(processIdentifier: ownerPID)?.bundleIdentifier?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .lowercased(),
                          ownerBundle.hasPrefix(targetBundlePrefix) {
                    matchesOwner = true
                } else {
                    matchesOwner = false
                }
            } else {
                matchesOwner = false
            }
            guard matchesOwner else { continue }
            let isOnscreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? false
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            var rect = CGRect.zero
            if let boundsDict = info[kCGWindowBounds as String] as? NSDictionary {
                _ = CGRectMakeWithDictionaryRepresentation(boundsDict, &rect)
            }
            if isElevatedTransientOverlayWindow(
                layer: layer,
                bounds: rect,
                alpha: alpha,
                isOnscreen: isOnscreen,
                monitors: monitorBounds
            ) {
                return true
            }
        }
        return false
    }
}
