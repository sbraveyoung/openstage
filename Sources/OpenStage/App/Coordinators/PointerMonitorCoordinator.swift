import AppKit
import Combine
import CoreGraphics
import Foundation
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import os

/// Domain coordinator managing coalesced live pointer monitors and fallback desktop window discovery (P3-5).
extension AppContainer {
    func installLivePointerMonitors() {
        @MainActor
        final class DragPasteboardCheckCache {
            var lastChangeCount: Int = Int.min
            var hasFileURLs: Bool = false
        }
        let dragPasteboardCache = DragPasteboardCheckCache()
        var monitors: [Any] = []
        let moveDrainLock = OSAllocatedUnfairLock<Bool>(initialState: false)
        let pendingReleaseModifiersLock = OSAllocatedUnfairLock<ShortcutModifiers?>(initialState: nil)
        let schedulePointerMoveDrain: @Sendable () -> Void = { [weak self] in
            let shouldSchedule = moveDrainLock.withLock { scheduled -> Bool in
                if scheduled { return false }
                scheduled = true
                return true
            }
            guard shouldSchedule else { return }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    moveDrainLock.withLock { $0 = false }
                    let releasedModifiers = pendingReleaseModifiersLock.withLock { pending -> ShortcutModifiers? in
                        defer { pending = nil }
                        return pending
                    }
                    guard let self else { return }
                    let pt = NSEvent.mouseLocation
                    if (releasedModifiers != nil || (NSEvent.pressedMouseButtons & 1) == 0),
                       self.dragCoordinator.isDragging {
                        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: self.monitorManager.connectedMonitors())
                        let cgPt = CGPoint(x: pt.x, y: primaryHeight - pt.y)
                        let mods = releasedModifiers ?? ShortcutModifiers(nsEventFlags: NSEvent.modifierFlags)
                        _ = self.dragCoordinator.processPointerEvent(kind: .leftMouseUp, location: cgPt, modifiers: mods)
                    }
                    self.stagesBarController.handleCursorMoved(toAppKitPoint: pt)
                    if self.switcherController.isShowing {
                        self.switcherController.handlePointerMoved(globalAppKitPoint: pt)
                    }
                    if self.presetPaneTabOverlayController.autoHideTabBar {
                        self.presetPaneTabOverlayController.handleCursorMoved(
                            toAppKitPoint: pt,
                            isResizingDivider: self.bspResizeOverlayController.isResizingDivider,
                            dividerFramesCG: self.bspResizeOverlayController.activeDividerCGFrames
                        )
                    }
                    let isExposure = self.desktopExposureMonitor.isExposureActive
                    if !isExposure {
                        let monitors = self.monitorManager.connectedMonitors()
                        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitors)
                        let cgPt = CGPoint(x: pt.x, y: primaryHeight - pt.y)
                        if EventTapThread.isPointInDisplayHotCorner(cgPt, displays: monitors.map(\.frame)) {
                            let nowUptime = ProcessInfo.processInfo.systemUptime
                            if nowUptime - self.lastHotCornerExposurePollUptime >= 0.35 {
                                self.lastHotCornerExposurePollUptime = nowUptime
                                self.desktopExposureMonitor.requestOnDemandPoll()
                                Task { @MainActor [weak self] in
                                    for delayMs in [60, 80] {
                                        try? await Task.sleep(for: .milliseconds(delayMs))
                                        guard let self, !Task.isCancelled, !self.isShutDown, self.isStarted else { return }
                                        self.desktopExposureMonitor.requestOnDemandPoll()
                                    }
                                }
                            }
                        }
                    }
                    let isDraggingLeft = (NSEvent.pressedMouseButtons & 1) != 0
                    let isInternalOpenStageDrag = self.dragCoordinator.isDragging
                        || self.stagesBarController.isDraggingWindow
                        || self.stagesBarController.isDraggingStage
                        || self.tabStackOverviewController.isShowing
                    let hasTabPanels = !self.presetPaneTabOverlayController.activePanels.isEmpty
                    let hasFileDrag: Bool
                    if hasTabPanels && !isExposure && isDraggingLeft && !isInternalOpenStageDrag {
                        let dragPasteboard = NSPasteboard(name: .drag)
                        let changeCount = dragPasteboard.changeCount
                        if changeCount != dragPasteboardCache.lastChangeCount {
                            dragPasteboardCache.lastChangeCount = changeCount
                            dragPasteboardCache.hasFileURLs = dragPasteboard.canReadObject(
                                forClasses: [NSURL.self],
                                options: [.urlReadingFileURLsOnly: true]
                            )
                        }
                        hasFileDrag = dragPasteboardCache.hasFileURLs
                    } else {
                        hasFileDrag = false
                    }
                    self.presetPaneTabOverlayController.handleFileDragHover(
                        atAppKitPoint: hasFileDrag ? pt : nil,
                        hasFileDragPayload: hasFileDrag
                    )
                }
            }
        }

        if let localMove = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged, .leftMouseUp],
            handler: { event in
                if event.type == .leftMouseUp {
                    let mods = ShortcutModifiers(nsEventFlags: event.modifierFlags)
                    pendingReleaseModifiersLock.withLock { $0 = mods }
                }
                schedulePointerMoveDrain()
                return event
            }
        ) {
            monitors.append(localMove)
        }
        if let globalMove = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp],
            handler: { [weak self] event in
                if event.type == .leftMouseDown || event.type == .leftMouseUp {
                    let isDown = (event.type == .leftMouseDown)
                    let uptime = ProcessInfo.processInfo.systemUptime
                    let pt = NSEvent.mouseLocation
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self, !self.hotkeyRouter.isEventTapRunning else { return }
                            let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: self.monitorManager.connectedMonitors())
                            let cgPt = CGPoint(x: pt.x, y: primaryHeight - pt.y)
                            _ = self.recordObservedPointerClickForSystemChrome(
                                atCGPoint: cgPt,
                                isDown: isDown,
                                uptime: uptime
                            )
                        }
                    }
                }
                if event.type == .leftMouseUp {
                    let mods = ShortcutModifiers(nsEventFlags: event.modifierFlags)
                    pendingReleaseModifiersLock.withLock { $0 = mods }
                }
                schedulePointerMoveDrain()
            }
        ) {
            monitors.append(globalMove)
        }
        // Fallback mouse-trigger capture only when CGEventTap is NOT running (e.g. before Accessibility grant);
        // when CGEventTap IS running, EventTapThread intercepts and consumes mouse triggers directly.
        if let localClick = NSEvent.addLocalMonitorForEvents(
            matching: [.otherMouseDown, .rightMouseDown],
            handler: { [weak self] event in
                guard let self, !self.hotkeyRouter.isEventTapRunning else { return event }
                let config = self.snapWheelConfigStore.configuration
                let isMiddle = config.middleClickTriggerEnabled
                    && event.type == .otherMouseDown
                    && event.buttonNumber == 2
                    && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
                let isCtrlOptRight = config.ctrlOptRightClickTriggerEnabled
                    && event.type == .rightMouseDown
                    && event.modifierFlags.contains([.control, .option])
                if isMiddle || isCtrlOptRight {
                    _ = self.snapWheelController.toggle(
                        atAppKitPoint: NSEvent.mouseLocation,
                        holdSource: isMiddle ? .middleMouse : .rightMouse
                    )
                    return nil
                }
                return event
            }
        ) {
            monitors.append(localClick)
        }
        if let globalClick = NSEvent.addGlobalMonitorForEvents(
            matching: [.otherMouseDown, .rightMouseDown],
            handler: { [weak self] event in
                guard let self, !self.hotkeyRouter.isEventTapRunning else { return }
                let isMiddleEvent = event.type == .otherMouseDown
                    && event.buttonNumber == 2
                    && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
                let isCtrlOptRightEvent = event.type == .rightMouseDown
                    && event.modifierFlags.contains([.control, .option])
                guard isMiddleEvent || isCtrlOptRightEvent else { return }
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        let config = self.snapWheelConfigStore.configuration
                        if (isMiddleEvent && config.middleClickTriggerEnabled)
                            || (isCtrlOptRightEvent && config.ctrlOptRightClickTriggerEnabled) {
                            _ = self.snapWheelController.toggle(
                                atAppKitPoint: NSEvent.mouseLocation,
                                holdSource: isMiddleEvent ? .middleMouse : .rightMouse,
                                verifyHoldStillActive: true
                            )
                        }
                    }
                }
            }
        ) {
            monitors.append(globalClick)
        }
        // Option + scroll wheel Stage switching (P2-3 `stageOptionScrollEnabled`) with debounce cooldown
        // so trackpad scroll inertia advances exactly one Stage per gesture.
        let lastOptionScrollUptime = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)
        let handleOptionScroll: @Sendable (NSEvent) -> Bool = { [weak self] event in
            guard event.modifierFlags.contains(.option),
                  !event.modifierFlags.contains(.command),
                  !event.modifierFlags.contains(.control),
                  event.momentumPhase.isEmpty else {
                return false
            }
            let delta = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
                ? event.scrollingDeltaY
                : event.scrollingDeltaX
            guard abs(delta) >= 8.0 else { return false }
            let now = ProcessInfo.processInfo.systemUptime
            let allowed = lastOptionScrollUptime.withLock { prev -> Bool in
                guard (now - prev) >= 0.45 else { return false }
                prev = now
                return true
            }
            guard allowed else { return false }
            let goNext = delta < 0
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self,
                          self.isStarted,
                          self.preferencesStore.stageOptionScrollEnabled,
                          !self.desktopExposureMonitor.isExposureActive,
                          !self.stageManager.isSwitching,
                          (ProcessInfo.processInfo.systemUptime - self.stageManager.lastSwitchCompletedUptime) >= 0.45,
                          self.stageManager.stages.count > 1 else {
                        return
                    }
                    Task { @MainActor [weak self] in
                        if goNext {
                            _ = try? await self?.stageManager.switchToNextStage(reason: .userAction)
                        } else {
                            _ = try? await self?.stageManager.switchToPreviousStage(reason: .userAction)
                        }
                    }
                }
            }
            return true
        }
        if let localScroll = NSEvent.addLocalMonitorForEvents(
            matching: [.scrollWheel],
            handler: { [weak self] event in
                guard let self, self.preferencesStore.stageOptionScrollEnabled else { return event }
                return handleOptionScroll(event) ? nil : event
            }
        ) {
            monitors.append(localScroll)
        }
        if let globalScroll = NSEvent.addGlobalMonitorForEvents(
            matching: [.scrollWheel],
            handler: { event in
                _ = handleOptionScroll(event)
            }
        ) {
            monitors.append(globalScroll)
        }
        resources.setPointerMonitors(monitors)
    }

    internal static func liveWindowIDs(
        from windowInfoList: [[String: Any]],
        stashedWindowIDs: Set<WindowID>,
        liveAXWindowIDsByPID: [pid_t: Set<WindowID>] = [:]
    ) -> Set<WindowID> {
        Set(windowInfoList.compactMap { info -> WindowID? in
            guard let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  number > 0 else {
                return nil
            }
            let wid = WindowID(number)
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            if layer != 0 {
                return nil
            }
            let isStashed = stashedWindowIDs.contains(wid)
            if !isStashed,
               let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue,
               alpha < 0.02 {
                return nil
            }
            let cgRect: CGRect? = {
                guard let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
                return CGRect(dictionaryRepresentation: bounds)
            }()
            if !isStashed, let rect = cgRect, rect.width < 80 || rect.height < 60 {
                return nil
            }
            let isOnscreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
            if !isOnscreen,
               let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
               let axIDs = liveAXWindowIDsByPID[pid],
               !axIDs.contains(wid) {
                let isCompactBubble = cgRect.map { $0.width <= 460 && $0.height <= 300 } ?? false
                if !isStashed || isCompactBubble {
                    return nil
                }
            }
            return wid
        })
    }

    /// Removes Stage memberships and stale stash journal entries for windows WindowServer no longer knows about.
    /// Uses `.optionAll` so windows of hidden apps and other Spaces (including stashed ones) stay alive.
    func pruneDeadStageWindows() {
        guard !isSystemPoweringOff, runtimeConfiguration.orderPanelsOnScreen else { return }
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return
        }
        var axByPID: [pid_t: Set<WindowID>] = [:]
        for win in windowTracker.windows where win.pid > 0 && !win.isHiddenByApp {
            axByPID[win.pid, default: []].insert(win.windowID)
        }
        _ = pruneDeadStageWindows(from: list, liveAXWindowIDsByPID: axByPID)
    }

    @discardableResult
    internal func pruneDeadStageWindows(
        from list: [[String: Any]],
        liveAXWindowIDsByPID: [pid_t: Set<WindowID>] = [:]
    ) -> (removedFromStages: Int, removedFromStash: [WindowID]) {
        guard !isSystemPoweringOff else { return (0, []) }
        var protectedIDs = protectedAlphaHiddenWindowIDs()
            .union(collectActiveMonitorTabStackVisibilitySets().inactive)
        // Protect windows belonging to currently visible Stages whose owning PID was recently unhidden
        // by OpenStage while the process is still running (e.g. WeChat re-exposing after Stage switch-in).
        let runningApps = runningAppProvider.runningApplications()
        let runningPIDs = Set(runningApps.map(\.pid))
        let runningBundles = Set(
            runningApps.compactMap { $0.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        var switchGraceProtectedIDs = Set<WindowID>()
        for stage in stageManager.stages where stageManager.isStageVisibleOnAnyDisplay(stage.id) {
            for wid in stage.windows {
                let rec = stage.windowRecords[wid]
                let pid = windowTracker.window(for: wid)?.pid ?? rec?.pid ?? 0
                let pidRecentlyUnhidden = pid > 0 && stageManager.wasPIDRecentlyUnhiddenByOpenStage(pid, within: 3.0)
                guard pidRecentlyUnhidden else { continue }
                let normalizedBundle = (windowTracker.window(for: wid)?.bundleIdentifier ?? rec?.bundleIdentifier ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if (pid > 0 && runningPIDs.contains(pid))
                    || (!normalizedBundle.isEmpty && runningBundles.contains(normalizedBundle)) {
                    protectedIDs.insert(wid)
                    switchGraceProtectedIDs.insert(wid)
                }
            }
        }
        let live = Self.liveWindowIDs(
            from: list,
            stashedWindowIDs: protectedIDs,
            liveAXWindowIDsByPID: liveAXWindowIDsByPID
        ).union(switchGraceProtectedIDs)
        guard !live.isEmpty else { return (0, []) }
        let allCGIDs = Set(list.compactMap { info -> WindowID? in
            guard let num = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  num > 0 else {
                return nil
            }
            return WindowID(num)
        })
        if !allCGIDs.isEmpty {
            tabStackHiddenWindowIDs.formIntersection(allCGIDs)
            retainedAlphaZeroTabWindowIDs.formIntersection(allCGIDs)
            tabStackAppHiddenWindowIDs.formIntersection(allCGIDs)
            tabStackMinimizedWindowIDs.formIntersection(allCGIDs)
            retainedMinimizedTabWindowIDs.formIntersection(allCGIDs)
            lastTabStackMinimizeUptimeByWindowID = lastTabStackMinimizeUptimeByWindowID.filter {
                allCGIDs.contains($0.key)
            }
            tabStackVisibilityEpochByWindowID = tabStackVisibilityEpochByWindowID.filter {
                allCGIDs.contains($0.key)
            }
            tabStackOverviewController.thumbnailCache.prune(keeping: allCGIDs)
            pruneOrphanedTabStackAppHiddenPIDs(unhideEligible: false)
        }
        if stageManager.stages.contains(where: { stage in stage.windows.contains { !live.contains($0) } }) {
            updatePreShutdownLayoutBaselineIfHealthy()
        }
        let unmanageable = (try? stageManager.pruneUnmanageablePersistedWindows())
            ?? (removedFromStages: 0, removedFromStash: [])
        let removedFromStages = unmanageable.removedFromStages + ((try? stageManager.pruneWindows(notIn: live)) ?? 0)
        let removedFromStash = unmanageable.removedFromStash + ((try? windowSpaceStash.pruneDeadStashedWindows(notIn: live)) ?? [])
        if removedFromStages > 0 {
            OpenStageLog.stage.info("Pruned \(removedFromStages) stale window membership(s) from Stages.")
            stagesBarController.rebuildCards()
            menuBarManager.refresh()
        }
        if !removedFromStash.isEmpty {
            OpenStageLog.stage.info("Pruned \(removedFromStash.count) dead stashed window(s) from WindowStashJournal.")
        }
        return (removedFromStages, removedFromStash)
    }

    func ensureLiveDesktopWindowsTracked(pruneDeadWindows: Bool = true) async {
        guard runtimeConfiguration.orderPanelsOnScreen else { return }
        if permissionsManager.snapshot.accessibility == .granted && windowTracker.windows.isEmpty {
            await windowTracker.refreshNow()
        }
        guard windowTracker.windows.isEmpty else {
            if pruneDeadWindows {
                pruneDeadStageWindows()
            }
            return
        }
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return
        }

        let selfPID = ProcessInfo.processInfo.processIdentifier
        let nowDate = Date()
        let monitors = monitorManager.connectedMonitors()
        var discovered: [TrackedWindow] = []
        var seenWindowIDs = Set<UInt32>()

        for info in list {
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha >= 0.02,
                  (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? true,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue, layer == 0,
                  let widNum = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value, widNum > 0,
                  let pidInt = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pidInt > 0, pidInt != selfPID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict),
                  cgRect.width >= 80, cgRect.height >= 60,
                  let app = NSRunningApplication(processIdentifier: pid_t(pidInt)),
                  app.activationPolicy == .regular,
                  !app.isHidden,
                  !WindowBehaviorRules.isHelperOrBackgroundBundleID(app.bundleIdentifier),
                  !popupApps.contains(bundleIdentifier: app.bundleIdentifier),
                  !stageExcludedApps.contains(bundleIdentifier: app.bundleIdentifier) else {
                continue
            }

            // Dedup strictly by CGWindowID so overlapping/tabbed windows at identical frames are preserved.
            guard seenWindowIDs.insert(widNum).inserted else { continue }

            let windowID = WindowID(widNum)
            let pid = pid_t(pidInt)
            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? app.localizedName
            let title = (info[kCGWindowName as String] as? String) ?? ""
            let monitor = monitors.first(where: { $0.frame.intersects(cgRect) }) ?? monitors.first(where: \.isMain) ?? monitors.first
            let fingerprint = WindowFingerprint(
                bundleIdentifier: app.bundleIdentifier,
                processName: ownerName,
                role: "AXWindow",
                subrole: "AXStandardWindow",
                axIdentifier: nil,
                normalizedTitle: title,
                approximateSize: cgRect.size
            )
            discovered.append(
                TrackedWindow(
                    windowID: windowID,
                    pid: pid,
                    bundleIdentifier: app.bundleIdentifier,
                    appName: ownerName,
                    title: title,
                    frame: cgRect,
                    displayStableKey: monitor?.stableKey,
                    displayID: monitor?.displayID,
                    isMinimized: false,
                    isFocused: app.isActive,
                    isMain: true,
                    isFullscreen: false,
                    isHiddenByApp: false,
                    fingerprint: fingerprint,
                    lastSeenAt: nowDate
                )
            )
        }

        if !discovered.isEmpty {
            windowTracker.seedFallbackSnapshotIfEmpty(discovered)
            stagesBarController.rebuildCards()
            menuBarManager.refresh()
        }
        if pruneDeadWindows {
            pruneDeadStageWindows()
        }
    }
}
