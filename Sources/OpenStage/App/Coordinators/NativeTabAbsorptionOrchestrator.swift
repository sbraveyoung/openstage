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

/// Cross-stage native window tab snapshot, polling, tab detachment, migration, and transient overlay concealment orchestration.
extension AppContainer {
    // MARK: - Cross-Stage Native Window Tab Absorption & Overlay Session Concealment

    static let screenshotCapableBundleIDs: Set<String> = [
        "com.tencent.xinwechat",
        "com.tencent.weworkmac",
        "com.alibaba.dingtalkmac",
        "com.electron.lark",
        "com.bytedance.feishu",
        "cc.ffitch.shottr",
        "pl.maketheweb.cleanshotx",
        "com.snipaste.snipaste"
    ]

    nonisolated static func isObservedScreenshotShortcut(
        keyCode: UInt16,
        modifiers: ShortcutModifiers
    ) -> Bool {
        let primary = modifiers.intersection([.command, .option, .control, .shift])
        // macOS built-in screenshot keys (3 / 4 / 5) with ⌘⇧ or ⌃⌘⇧
        if keyCode == 20 || keyCode == 21 || keyCode == 23 {
            return primary == [.command, .shift] || primary == [.command, .control, .shift]
        }
        // WeChat / WeCom / DingTalk / Lark / Snipaste / custom screenshot triggers on 'A'
        if keyCode == 0 {
            return primary == [.control, .command]
                || primary == [.command, .option]
                || primary == [.control, .shift]
                || primary == [.control, .option]
                || primary == [.control, .option, .command]
                || primary == [.control, .shift, .command]
        }
        return false
    }

    nonisolated static func handleObservedScreenshotShortcutFromEventTap(box: WeakAppContainerBox) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                box.container?.prepareInactiveScreenshotAppsForShortcut()
            }
            return
        }
        let semaphore = DispatchSemaphore(value: 0)
        Task { @MainActor in
            box.container?.prepareInactiveScreenshotAppsForShortcut()
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + .milliseconds(15))
    }

    func currentVisibleStageIDSet() -> Set<StageID> {
        var visibleIDs = Set<StageID>()
        if let activeID = stageManager.activeStageID {
            visibleIDs.insert(activeID)
        }
        for monitor in activeNonMirroredMonitors() {
            if let sid = stageManager.activeStageID(forDisplayKey: monitor.stableKey) {
                visibleIDs.insert(sid)
            }
        }
        return visibleIDs
    }

    private func resolveNonParkedOverlayOriginalFrame(for windowID: WindowID) -> PersistedRect? {
        if let stored = overlayConcealedOriginalFramesByWindowID[windowID] {
            return stored.frame
        }
        if let owningStage = stageManager.stageContaining(windowID: windowID),
           owningStage.mode != .native,
           let requested = lastRequestedFrameByWindowID[windowID],
           requested.width > 0,
           requested.height > 0,
           !liveWindowFrameParker.isFrameCornerParked(requested) {
            return PersistedRect(requested)
        }
        let recordCandidate = stageManager.stageContaining(windowID: windowID)?.windowRecords[windowID]?.lastKnownFrame
        if let recordCandidate, !liveWindowFrameParker.isFrameCornerParked(recordCandidate.cgRect) {
            return recordCandidate
        }
        if let tracked = windowTracker.window(for: windowID) {
            let candidate = PersistedRect(tracked.frame)
            if !liveWindowFrameParker.isFrameCornerParked(candidate.cgRect) {
                return candidate
            }
        }
        return recordCandidate
    }

    func concealInactiveWindowDuringOverlaySession(windowID: WindowID, pid: pid_t) {
        let originalFrame = resolveNonParkedOverlayOriginalFrame(for: windowID)
        if let originalFrame, overlayConcealedOriginalFramesByWindowID[windowID] == nil {
            overlayConcealedOriginalFramesByWindowID[windowID] = (pid, originalFrame)
        }
        _ = windowSpaceBridge.setWindowAlpha(0.0, for: windowID)
        if isTabStackSIPFallbackEnabled {
            // `parkOffscreen` itself short-circuits already-parked windows with zero AX IPC while still
            // bumping the action epoch (cancelling in-flight restores) and recording tracked-parked state.
            _ = liveWindowFrameParker.parkOffscreen(
                windowID: windowID,
                pid: pid,
                originalFrame: originalFrame,
                avoidAdjacentDisplaySpill: true,
                onRejectedByClamp: nil
            )
        }
    }

    func concealAllInactiveStageWindows(forPID pid: pid_t, visibleStageIDs: Set<StageID>) {
        guard pid > 0 else { return }
        for stage in stageManager.stages where !visibleStageIDs.contains(stage.id) {
            for wid in stage.windows {
                let ownerPID = windowTracker.window(for: wid)?.pid ?? stage.windowRecords[wid]?.pid ?? 0
                if ownerPID == pid {
                    concealInactiveWindowDuringOverlaySession(windowID: wid, pid: pid)
                }
            }
        }
    }

    func concealAllNonActiveWindowsForOverlaySession(forPID pid: pid_t, visibleStageIDs: Set<StageID>) {
        guard pid > 0 else { return }
        concealAllInactiveStageWindows(forPID: pid, visibleStageIDs: visibleStageIDs)
        let tabVis = collectActiveMonitorTabStackVisibilitySets()
        let pidOwnsActiveTab = tabVis.active.contains { resolvePIDForTabWindow($0) == pid }
        if !pidOwnsActiveTab {
            for wid in tabVis.inactive.subtracting(tabVis.active) where resolvePIDForTabWindow(wid) == pid {
                concealInactiveWindowDuringOverlaySession(windowID: wid, pid: pid)
            }
        }
    }

    private func pidOwnsTrulyVisibleActiveWindow(
        _ pid: pid_t,
        in visibleStageIDs: Set<StageID>,
        tabVis: (active: Set<WindowID>, inactive: Set<WindowID>)? = nil
    ) -> Bool {
        guard pid > 0, !tabStackAppHiddenPIDs.contains(pid) else { return false }
        let vis = tabVis ?? collectActiveMonitorTabStackVisibilitySets()
        let inactiveTabs = vis.inactive.subtracting(vis.active)
        let visibleNonFullscreen = windowTracker.windows.contains { win in
            guard win.pid == pid,
                  !win.isFullscreen,
                  !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: win.windowID),
                  !inactiveTabs.contains(win.windowID),
                  let owner = stageManager.stageContaining(windowID: win.windowID) else {
                return false
            }
            return visibleStageIDs.contains(owner.id)
                && stageManager.isWindowCurrentlyVisibleInStage(win.windowID, stageID: owner.id)
        }
        if visibleNonFullscreen {
            return true
        }
        return stageManager.stages.contains { stage in
            guard visibleStageIDs.contains(stage.id) else { return false }
            return stage.windows.contains { wid in
                guard !inactiveTabs.contains(wid),
                      stageManager.isWindowCurrentlyVisibleInStage(wid, stageID: stage.id),
                      let rec = stage.windowRecords[wid] else {
                    return false
                }
                return !rec.isNativeFullScreen && rec.pid == pid
            }
        }
    }

    func scheduleOverlayCleanupTasksIfNeeded(forPID pid: pid_t, visibleStageIDs: Set<StageID>) {
        let ownsInactiveStageWindow = stageManager.stages.contains { stage in
            guard !visibleStageIDs.contains(stage.id) else { return false }
            return stage.windows.contains { wid in
                (windowTracker.window(for: wid)?.pid ?? stage.windowRecords[wid]?.pid ?? 0) == pid
            }
        }
        let tabVis = collectActiveMonitorTabStackVisibilitySets()
        let ownsInactiveTabStackWindow = tabVis.inactive.subtracting(tabVis.active).contains { wid in
            resolvePIDForTabWindow(wid) == pid
        }
        let ownsVisibleWindow = pidOwnsTrulyVisibleActiveWindow(pid, in: visibleStageIDs, tabVis: tabVis)
        if ownsInactiveStageWindow || (!ownsInactiveTabStackWindow && !ownsVisibleWindow) {
            scheduleDeferredInactivePIDReisolation(for: pid)
        }
        if ownsInactiveTabStackWindow {
            scheduleDeferredTabStackOverlayResync(for: pid)
        }
    }

    private func schedulePostUnhideOverlayConcealment(forPID pid: pid_t) {
        postUnhideOverlayConcealTasksByPID[pid]?.cancel()
        let taskToken = UUID()
        postUnhideOverlayConcealTokensByPID[pid] = taskToken
        postUnhideOverlayConcealTasksByPID[pid] = Task { @MainActor [weak self] in
            defer {
                if self?.postUnhideOverlayConcealTokensByPID[pid] == taskToken {
                    self?.postUnhideOverlayConcealTokensByPID.removeValue(forKey: pid)
                    self?.postUnhideOverlayConcealTasksByPID.removeValue(forKey: pid)
                }
            }
            for delayMs in [25, 65] {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard let self,
                      !Task.isCancelled,
                      self.isStarted,
                      !self.isShutDown,
                      !self.stageManager.isSwitching,
                      self.stageManager.hasActiveOrRecentOverlayWindow(forPID: pid) else {
                    return
                }
                self.concealAllNonActiveWindowsForOverlaySession(
                    forPID: pid,
                    visibleStageIDs: self.currentVisibleStageIDSet()
                )
            }
        }
    }

    func cleanupOverlayConcealedWindowsAfterReisolation(forPID pid: pid_t, isPIDNowHidden: Bool) {
        let concealedForPID = overlayConcealedOriginalFramesByWindowID.filter { $0.value.pid == pid }
        guard !concealedForPID.isEmpty else { return }
        let entries = (try? stashJournal.pendingRescueEntries()) ?? []
        let stashMethodByWID = Dictionary(
            entries.map { ($0.windowID, $0.stashMethod) },
            uniquingKeysWith: { first, _ in first }
        )
        let tabVis = collectActiveMonitorTabStackVisibilitySets()
        let inactiveTabs = tabVis.inactive.subtracting(tabVis.active)
        let visibleStageIDs = currentVisibleStageIDSet()
        for (wid, entry) in concealedForPID {
            overlayConcealedOriginalFramesByWindowID.removeValue(forKey: wid)
            guard stashMethodByWID[wid] != .alphaOffscreenHide else { continue }
            let isAlphaHiddenInTabStack = retainedAlphaZeroTabWindowIDs.contains(wid)
                || (tabStackHiddenWindowIDs.contains(wid)
                    && !tabStackAppHiddenWindowIDs.contains(wid)
                    && !tabStackMinimizedWindowIDs.contains(wid)
                    && !tabStackParkedWindowIDs.contains(wid)
                    && !tabStackCoveredBehindWindowIDs.contains(wid))
            if isAlphaHiddenInTabStack {
                _ = windowSpaceBridge.setWindowAlpha(0.0, for: wid)
                if isTabStackSIPFallbackEnabled {
                    _ = liveWindowFrameParker.restoreFrame(windowID: wid, pid: pid, originalFrame: entry.frame)
                }
                continue
            }
            _ = windowSpaceBridge.setWindowAlpha(1.0, for: wid)
            let isStashedByStageStash = stashMethodByWID[wid] != nil
                || liveWindowVisibilityController.isWindowHiddenParkedOrMinimized(wid)
            let isActivelyVisibleNow = !isStashedByStageStash && (
                tabVis.active.contains(wid)
                || (!inactiveTabs.contains(wid)
                    && (stageManager.stageContaining(windowID: wid).map {
                        visibleStageIDs.contains($0.id)
                            && stageManager.isWindowCurrentlyVisibleInStage(wid, stageID: $0.id)
                    } ?? false))
            )
            if isTabStackSIPFallbackEnabled
                && (isPIDNowHidden || tabStackAppHiddenWindowIDs.contains(wid) || isActivelyVisibleNow) {
                _ = liveWindowFrameParker.restoreFrame(windowID: wid, pid: pid, originalFrame: entry.frame)
            }
        }
    }

    func prepareInactiveScreenshotAppsForShortcut() {
        guard isStarted, !isShutDown, !stageManager.isSwitching else { return }
        let visibleIDs = currentVisibleStageIDSet()
        let tabVis = collectActiveMonitorTabStackVisibilitySets()
        let inactiveTabs = tabVis.inactive.subtracting(tabVis.active)
        let driver = resolvedTabStackVisibilityDriver()
        let sipFallback = isTabStackSIPFallbackEnabled
        let runningApps = runningAppProvider.runningApplications()
        for app in runningApps where app.pid > 0 {
            guard let bid = app.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  Self.screenshotCapableBundleIDs.contains(bid) else {
                continue
            }
            guard !pidOwnsTrulyVisibleActiveWindow(app.pid, in: visibleIDs, tabVis: tabVis) else {
                continue
            }
            let ownsInactiveStageWindow = stageManager.stages.contains { stage in
                guard !visibleIDs.contains(stage.id) else { return false }
                return stage.windows.contains { wid in
                    (windowTracker.window(for: wid)?.pid ?? stage.windowRecords[wid]?.pid ?? 0) == app.pid
                }
            }
            let ownsInactiveTabStackWindow = inactiveTabs.contains { wid in
                resolvePIDForTabWindow(wid) == app.pid
            }
            let isDriverHidden = sipFallback && driver.visibilityStatus(for: app.pid) == .hidden
            guard ownsInactiveStageWindow
                || ownsInactiveTabStackWindow
                || tabStackAppHiddenPIDs.contains(app.pid)
                || isDriverHidden else {
                continue
            }
            stageManager.recordRecentOverlaySession(forPID: app.pid, duration: 4.0)
            if ownsInactiveTabStackWindow || tabStackAppHiddenPIDs.contains(app.pid) {
                tabStackAppHiddenPIDs.remove(app.pid)
                lastTabStackHideUptimeByPID.removeValue(forKey: app.pid)
                tabStackDeclinedHideRetryTasksByPID.removeValue(forKey: app.pid)?.cancel()
                tabStackDeclinedHideRetryEpochByPID[app.pid] = (tabStackDeclinedHideRetryEpochByPID[app.pid] ?? 0) &+ 1
            }
            concealAllNonActiveWindowsForOverlaySession(forPID: app.pid, visibleStageIDs: visibleIDs)
            if sipFallback && driver.visibilityStatus(for: app.pid) == .hidden {
                _ = driver.unhideApplication(pid: app.pid)
                windowTracker.markApplicationsUnhidden(pids: [app.pid])
            }
            schedulePostUnhideOverlayConcealment(forPID: app.pid)
            if ownsInactiveStageWindow {
                scheduleDeferredInactivePIDReisolation(for: app.pid)
            }
            if ownsInactiveTabStackWindow {
                scheduleDeferredTabStackOverlayResync(for: app.pid)
            }
        }
    }

    func isLikelyFinderInitiatedHandoff(
        toPID pid: pid_t,
        bundleID: String?,
        visibleStageIDs: Set<StageID>,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        if isCommittingTabStackSelection || hasInFlightTabStackVisibilityTransition {
            return false
        }
        if stageManager.hasActiveOrRecentOverlayWindow(forPID: pid) {
            return false
        }
        let normalized = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized != "com.openstage.macos",
              normalized != "com.apple.finder" else {
            return false
        }
        if lastObservedFrontmostBundleID == "com.apple.finder", lastObservedFrontmostPID != pid {
            return true
        }
        if lastFinderActiveUptime > 0, (nowUptime - lastFinderActiveUptime) <= 1.5 {
            return true
        }
        if runtimeConfiguration.observeSystemNotifications,
           NSWorkspace.shared.frontmostApplication?.bundleIdentifier?.lowercased() == "com.apple.finder" {
            return true
        }
        if !hasRecentSystemChromeActivationClick(),
           lastObservedFrontmostPID > 0,
           lastObservedFrontmostPID != pid,
           !pidOwnsVisibleStageWindow(pid, in: visibleStageIDs) {
            return true
        }
        return false
    }

    private func pidOwnsVisibleStageWindow(_ pid: pid_t, in visibleStageIDs: Set<StageID>) -> Bool {
        let visibleNonFullscreen = windowTracker.windows.contains { win in
            guard win.pid == pid,
                  !win.isFullscreen,
                  !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: win.windowID),
                  let owner = stageManager.stageContaining(windowID: win.windowID) else {
                return false
            }
            return visibleStageIDs.contains(owner.id)
                && stageManager.isWindowCurrentlyVisibleInStage(win.windowID, stageID: owner.id)
        }
        if visibleNonFullscreen {
            return true
        }
        return stageManager.stages.contains { stage in
            guard visibleStageIDs.contains(stage.id) else { return false }
            return stage.windows.contains { wid in
                guard stageManager.isWindowCurrentlyVisibleInStage(wid, stageID: stage.id),
                      let rec = stage.windowRecords[wid] else { return false }
                return !rec.isNativeFullScreen && rec.pid == pid
            }
        }
    }

    func handleApplicationActivated(pid: pid_t) async {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let activatedBundleID = runningAppProvider.application(for: pid)?.bundleIdentifier?.lowercased()
            ?? windowTracker.windows.first(where: { $0.pid == pid })?.bundleIdentifier?.lowercased()
            ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.lowercased()
        let initialVisibleStageIDs = currentVisibleStageIDSet()
        let priorFrontmostBundleID = lastObservedFrontmostBundleID
        let activationNowUptime = ProcessInfo.processInfo.systemUptime
        let wasExplicitFinderHandoff = (priorFrontmostBundleID == "com.apple.finder")
            || (lastFinderActiveUptime > 0 && (activationNowUptime - lastFinderActiveUptime) <= 2.5)
        var inactivePreExistingPIDWindowIDs = Set<WindowID>()
        var inactivePreExistingWindowMeta: [WindowID: NativeWindowTabSnapshot] = [:]
        if pid > 0 {
            for stage in stageManager.stages where !initialVisibleStageIDs.contains(stage.id) {
                for wid in stage.windows {
                    let tracked = windowTracker.window(for: wid)
                    let record = stage.windowRecords[wid]
                    if tracked?.pid == pid || record?.pid == pid {
                        inactivePreExistingPIDWindowIDs.insert(wid)
                        let baseTitle = (tracked?.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                            ? (tracked?.title ?? "")
                            : (record?.title ?? "")
                        inactivePreExistingWindowMeta[wid] = NativeWindowTabSnapshot(
                            windowID: wid,
                            pid: pid,
                            title: baseTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                            documentURL: tracked?.documentURL?.trimmingCharacters(in: .whitespacesAndNewlines),
                            nativeTabCount: nil
                        )
                    }
                }
            }
        }
        if isStarted, pid > 0, pid != selfPID, activatedBundleID != "com.openstage.macos" {
            let nowUptime = activationNowUptime
            if isLikelyFinderInitiatedHandoff(
                toPID: pid,
                bundleID: activatedBundleID,
                visibleStageIDs: initialVisibleStageIDs,
                nowUptime: nowUptime
            ) {
                stageManager.recordRecentUserInitiatedOpen(pid: pid, duration: 3.5)
            }
            if activatedBundleID == "com.apple.finder" {
                lastFinderActiveUptime = nowUptime
            }
            lastObservedFrontmostPID = pid
            lastObservedFrontmostBundleID = activatedBundleID
        }
        let isExplicitSystemChromeClick = hasRecentSystemChromeActivationClick()
        let postSwitchCooldownCleared = isExplicitSystemChromeClick
            || ((ProcessInfo.processInfo.systemUptime - stageManager.lastSwitchCompletedUptime) >= 0.30
                && !stageManager.wasPIDRecentlyHiddenBySwitch(pid, within: 0.30))
        guard isStarted,
              pid > 0,
              pid != selfPID,
              !stageManager.isSwitching,
              postSwitchCooldownCleared,
              !shouldSuppressTabStackFocusBounce(forPID: pid, isExplicitSystemChromeClick: isExplicitSystemChromeClick),
              !desktopExposureMonitor.isExposureActive,
              !isAnyDisplayOrFocusedWindowInNativeFullscreen(),
              !nativeSpaceCoordinator.isSpaceTransitionActive else {
            return
        }
        stageManager.isolateInactiveAppFocusSteals = !preferencesStore.followActivatedWindowStage
        let shouldFollowActivatedStage = preferencesStore.followActivatedWindowStage || isExplicitSystemChromeClick
        if activatedBundleID == "com.openstage.macos" {
            return
        }
        stageManager.clearSelfHidingSuppression(pid: pid)
        if let activatedBundleID,
           stageWindowPolicy.sharedBundleIDs().contains(where: { $0.lowercased() == activatedBundleID }) {
            return
        }
        guard let activeStageID = stageManager.activeStageID,
              let activeStage = stageManager.stage(for: activeStageID) else {
            return
        }

        var trackedAppWindows = windowTracker.windows.filter {
            $0.pid == pid
                && !$0.isFullscreen
                && !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: $0.windowID)
        }
        var nonFullscreenAppWindows = trackedAppWindows.filter { !$0.isMinimized }

        // Never auto-switch Stages away when the activated app only owns native fullscreen windows
        // with no non-fullscreen windows tracked or recorded in any Stage.
        let hasFullscreenSibling = windowTracker.windows.contains {
            $0.pid == pid && ($0.isFullscreen || nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: $0.windowID))
        }
        let hasRecordedNonFullscreenInAnyStage = stageManager.stages.contains { stage in
            stage.windows.contains { wid in
                guard let rec = stage.windowRecords[wid] else { return false }
                return rec.pid == pid && !rec.isNativeFullScreen
            }
        }
        if hasFullscreenSibling && nonFullscreenAppWindows.isEmpty && !hasRecordedNonFullscreenInAnyStage {
            return
        }

        var visibleStages: [Stage] = [activeStage]
        var seenVisibleStageIDs: Set<StageID> = [activeStageID]
        for monitor in activeNonMirroredMonitors() {
            if let sid = stageManager.activeStageID(forDisplayKey: monitor.stableKey),
               seenVisibleStageIDs.insert(sid).inserted,
               let st = stageManager.stage(for: sid) {
                visibleStages.append(st)
            }
        }
        let tabVis = collectActiveMonitorTabStackVisibilitySets()

        if !isExplicitSystemChromeClick,
           stageManager.hasActiveOrRecentOverlayWindow(forPID: pid) {
            concealAllNonActiveWindowsForOverlaySession(forPID: pid, visibleStageIDs: seenVisibleStageIDs)
            scheduleOverlayCleanupTasksIfNeeded(forPID: pid, visibleStageIDs: seenVisibleStageIDs)
            return
        }

        if let focusedWID = windowTracker.focusedWindowID,
           let focusedTracked = nonFullscreenAppWindows.first(where: { $0.windowID == focusedWID }),
           let visibleFocusedStage = stageManager.stages.first(where: {
               $0.windows.contains(focusedTracked.windowID)
                   && stageManager.isWindowCurrentlyVisibleInStage(focusedTracked.windowID, stageID: $0.id)
           }) {
            if !isExplicitSystemChromeClick,
               stageManager.hasActiveOrRecentOverlayWindow(forPID: pid),
               tabVis.inactive.contains(focusedTracked.windowID),
               !tabVis.active.contains(focusedTracked.windowID) {
                return
            }
            activateTabbedPaneForWindowIfNeeded(
                windowID: focusedTracked.windowID,
                stageID: visibleFocusedStage.id,
                isExplicitSelection: hasRecentSystemChromeActivationClick()
            )
            return
        }

        // If an already-visible Stage owns a non-fullscreen window of this app, stay here (and select its tab if Tabbed).
        for visibleStage in visibleStages {
            let visibleStageWindows = Set(visibleStage.windows)
            if let visibleOwnedTracked = trackedAppWindows.first(where: {
                visibleStageWindows.contains($0.windowID)
                    && stageManager.isWindowCurrentlyVisibleInStage($0.windowID, stageID: visibleStage.id)
            }) {
                if !isExplicitSystemChromeClick,
                   tabVis.inactive.contains(visibleOwnedTracked.windowID),
                   !tabVis.active.contains(visibleOwnedTracked.windowID) {
                    return
                }
                activateTabbedPaneForWindowIfNeeded(
                    windowID: visibleOwnedTracked.windowID,
                    stageID: visibleStage.id,
                    isExplicitSelection: isExplicitSystemChromeClick
                )
                return
            }
            if let visibleOwnedRecordWID = visibleStage.windows.first(where: { wid in
                guard stageManager.isWindowCurrentlyVisibleInStage(wid, stageID: visibleStage.id),
                      let rec = visibleStage.windowRecords[wid] else { return false }
                return !rec.isNativeFullScreen && (rec.pid == pid || (activatedBundleID != nil && rec.bundleIdentifier.lowercased() == activatedBundleID))
            }) {
                if !isExplicitSystemChromeClick,
                   tabVis.inactive.contains(visibleOwnedRecordWID),
                   !tabVis.active.contains(visibleOwnedRecordWID) {
                    return
                }
                activateTabbedPaneForWindowIfNeeded(
                    windowID: visibleOwnedRecordWID,
                    stageID: visibleStage.id,
                    isExplicitSelection: isExplicitSystemChromeClick
                )
                return
            }
        }

        if !isExplicitSystemChromeClick,
           stageManager.hasActiveOrRecentOverlayWindow(forPID: pid) {
            concealAllNonActiveWindowsForOverlaySession(forPID: pid, visibleStageIDs: seenVisibleStageIDs)
            scheduleOverlayCleanupTasksIfNeeded(forPID: pid, visibleStageIDs: seenVisibleStageIDs)
            return
        }

        // Cross-stage document/file open handoff (e.g. Preview opening a new file from WeChat/Finder/Terminal
        // while older Preview windows live in an inactive Stage): immediately conceal inactive-Stage siblings
        // per-window and poll up to ~1.4s for a brand-new CGWindowID, an in-place native-tab/document reuse,
        // or an explicit Finder handoff focusing an already-open document — NEVER jumping back to the old Stage.
        if !isExplicitSystemChromeClick,
           stageManager.hasRecentUserInitiatedOpen(forPID: pid) {
            for oldWID in inactivePreExistingPIDWindowIDs {
                concealInactiveWindowDuringOverlaySession(windowID: oldWID, pid: pid)
                if let existing = inactivePreExistingWindowMeta[oldWID] {
                    let initialCount = await nativeWindowTabController.inspectNativeTabCount(pid: pid, windowID: oldWID)
                    inactivePreExistingWindowMeta[oldWID] = NativeWindowTabSnapshot(
                        windowID: oldWID,
                        pid: pid,
                        title: existing.title,
                        documentURL: existing.documentURL,
                        nativeTabCount: initialCount
                    )
                }
            }
            var resolvedTargetWindow: TrackedWindow?
            var attemptedNativeTabDetach = false
            // FR-011: Universal zero-whitelist poll schedule applied identically to all macOS apps.
            let pollDelays = [0, 50, 80, 120, 180, 240, 320, 420]
            for delayMs in pollDelays {
                if delayMs > 0 {
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    guard !Task.isCancelled,
                          isStarted,
                          !stageManager.isSwitching,
                          stageManager.activeStageID == activeStageID,
                          !isAnyDisplayOrFocusedWindowInNativeFullscreen() else {
                        return
                    }
                }
                await windowTracker.refresh(pid: pid)
                stageManager.reconcileTrackedWindowsNow()
                await stageManager.waitForPendingTrackerEvents()
                let livePIDWindows = windowTracker.windows.filter {
                    $0.pid == pid
                        && !$0.isFullscreen
                        && !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: $0.windowID)
                }
                if let candidate = livePIDWindows.first(where: {
                    !inactivePreExistingPIDWindowIDs.contains($0.windowID)
                }) {
                    resolvedTargetWindow = candidate
                    break
                }
                var mutatedCandidate: TrackedWindow?
                for win in livePIDWindows where inactivePreExistingPIDWindowIDs.contains(win.windowID) {
                    guard let before = inactivePreExistingWindowMeta[win.windowID] else { continue }
                    let currentTitle = win.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let currentURL = win.documentURL?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let titleChanged = !currentTitle.isEmpty && !before.title.isEmpty && currentTitle != before.title
                    let urlChanged = (currentURL?.isEmpty == false) && (before.documentURL?.isEmpty == false) && currentURL != before.documentURL
                    let currentTabCount = await nativeWindowTabController.inspectNativeTabCount(pid: pid, windowID: win.windowID)
                    let tabCountGrew: Bool = {
                        guard let currentTabCount else { return false }
                        if let priorCount = before.nativeTabCount {
                            return currentTabCount > priorCount
                        }
                        // P1-3: Never treat a transient nil initial count as growth when a window
                        // already had >= 2 native tabs; record baseline on first readable poll instead.
                        inactivePreExistingWindowMeta[win.windowID] = NativeWindowTabSnapshot(
                            windowID: win.windowID,
                            pid: pid,
                            title: before.title,
                            documentURL: before.documentURL,
                            nativeTabCount: currentTabCount
                        )
                        return false
                    }()
                    if titleChanged || urlChanged || tabCountGrew {
                        mutatedCandidate = win
                        break
                    }
                }
                if let mutated = mutatedCandidate {
                    if !attemptedNativeTabDetach {
                        attemptedNativeTabDetach = true
                        if await nativeWindowTabController.detachActiveNativeTabViaIdentifier(pid: pid, windowID: mutated.windowID) {
                            // P2-5: Poll multiple times for the detached CGWindowID before falling back
                            // to migrating the entire inactive-Stage window.
                            for detachDelayMs in [60, 100, 160, 240] {
                                try? await Task.sleep(for: .milliseconds(detachDelayMs))
                                guard !Task.isCancelled,
                                      isStarted,
                                      !stageManager.isSwitching,
                                      stageManager.activeStageID == activeStageID,
                                      !isAnyDisplayOrFocusedWindowInNativeFullscreen() else {
                                    return
                                }
                                await windowTracker.refresh(pid: pid)
                                stageManager.reconcileTrackedWindowsNow()
                                await stageManager.waitForPendingTrackerEvents()
                                if let detached = windowTracker.windows.first(where: {
                                    $0.pid == pid
                                        && !$0.isFullscreen
                                        && !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: $0.windowID)
                                        && !inactivePreExistingPIDWindowIDs.contains($0.windowID)
                                }) {
                                    resolvedTargetWindow = detached
                                    break
                                }
                            }
                            if resolvedTargetWindow != nil {
                                break
                            }
                        }
                    }
                    resolvedTargetWindow = mutated
                    break
                }
            }
            // Explicit Finder double-click on an already-open document: only after the full poll window confirms
            // no brand-new CGWindowID and no in-place title/documentURL mutation appeared (so slow PDF opens
            // taking 300ms–1.2s are never prematurely hijacked by the transiently focused pre-existing window),
            // bring only that requested already-open document into activeStageID.
            if resolvedTargetWindow == nil,
               wasExplicitFinderHandoff,
               let focusedExisting = windowTracker.windows.first(where: {
                   $0.pid == pid
                       && !$0.isFullscreen
                       && !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: $0.windowID)
                       && inactivePreExistingPIDWindowIDs.contains($0.windowID)
                       && ($0.isFocused || windowTracker.focusedWindowID == $0.windowID)
               }) {
                resolvedTargetWindow = focusedExisting
            }
            if let wTarget = resolvedTargetWindow {
                // P3-5: Filter candidate restore frames against isFrameCornerParked so fallback
                // never writes a window back to the off-screen parked corner.
                let restoreCandidates: [PersistedRect?] = [
                    liveWindowVisibilityController.parkedOriginalFrame(for: wTarget.windowID),
                    tabStackParkedOriginalFramesByWindowID[wTarget.windowID],
                    stageManager.stageContaining(windowID: wTarget.windowID)?.windowRecords[wTarget.windowID]?.lastKnownFrame,
                    PersistedRect(wTarget.frame)
                ]
                let restoreFrame: PersistedRect = restoreCandidates
                    .compactMap { $0 }
                    .first { !liveWindowFrameParker.isFrameCornerParked($0.cgRect) }
                    ?? {
                        let monitors = activeNonMirroredMonitors()
                        let safe = (monitors.first(where: \.isMain) ?? monitors.first)?.safeAreaFrame
                            ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
                        let w = min(max(wTarget.frame.width, 1.0), max(1.0, safe.width))
                        let h = min(max(wTarget.frame.height, 1.0), max(1.0, safe.height))
                        return PersistedRect(CGRect(x: safe.midX - w / 2.0, y: safe.midY - h / 2.0, width: w, height: h))
                    }()
                if runtimeConfiguration.orderPanelsOnScreen && NSApp != nil {
                    // Bug 4: a brand-new document window that AppKit already opened on screen must not be
                    // re-written (double move/flash); only restore pre-existing/parked/off-screen targets.
                    let targetNeedsFrameRestore = inactivePreExistingPIDWindowIDs.contains(wTarget.windowID)
                        || liveWindowVisibilityController.parkedOriginalFrame(for: wTarget.windowID) != nil
                        || tabStackParkedOriginalFramesByWindowID[wTarget.windowID] != nil
                        || liveWindowFrameParker.isWindowTrackedAsParkedOrRolledBack(wTarget.windowID)
                        || liveWindowFrameParker.isFrameCornerParked(wTarget.frame)
                        || liveWindowFrameParker.isWindowAlreadyCornerParkedInWindowServer(wTarget.windowID)
                    if targetNeedsFrameRestore {
                        _ = liveWindowFrameParker.restoreFrame(
                            windowID: wTarget.windowID,
                            pid: pid,
                            originalFrame: restoreFrame
                        )
                    }
                }
                _ = windowSpaceBridge.setWindowAlpha(1.0, for: wTarget.windowID)
                if stageManager.stageContaining(windowID: wTarget.windowID)?.id != activeStageID {
                    try? await stageManager.moveWindow(
                        wTarget.windowID,
                        toStageID: activeStageID,
                        atZIndex: nil,
                        performVisibilityTransition: false
                    )
                }
                for oldWID in inactivePreExistingPIDWindowIDs where oldWID != wTarget.windowID {
                    concealInactiveWindowDuringOverlaySession(windowID: oldWID, pid: pid)
                }
                _ = windowSpaceBridge.setWindowAlpha(1.0, for: wTarget.windowID)
                activateTabbedPaneForWindowIfNeeded(
                    windowID: wTarget.windowID,
                    stageID: activeStageID,
                    isExplicitSelection: true
                )
                if shouldAutoRetileAnyActiveMonitor() {
                    lastRetileStructureSignature = nil
                    scheduleAutoRetile(delayMilliseconds: 15)
                }
                await activateAndFocusWindow(wTarget.windowID)
                return
            }
            // No new document window or title/URL change materialized within the poll window.
            if wasExplicitFinderHandoff {
                // Never jump back to an inactive Stage on an explicit Finder open handoff;
                // schedule deferred re-isolation once the open grace expires.
                scheduleDeferredInactivePIDReisolation(for: pid)
                return
            }
            // Clear the speculative open token for non-Finder activations (e.g. Cmd+Tab / Spotlight /
            // uninvited background activation) so `followActivatedWindowStage == true` switches cleanly
            // to the app's owning Stage while `followActivatedWindowStage == false` isolates it immediately.
            stageManager.clearRecentUserInitiatedOpen(pid: pid)
            if shouldFollowActivatedStage {
                for oldWID in inactivePreExistingPIDWindowIDs {
                    if runtimeConfiguration.orderPanelsOnScreen && NSApp != nil,
                       let restoreFrame = stageManager.stageContaining(windowID: oldWID)?.windowRecords[oldWID]?.lastKnownFrame
                        ?? windowTracker.window(for: oldWID).map({ PersistedRect($0.frame) }) {
                        _ = liveWindowFrameParker.restoreFrame(
                            windowID: oldWID,
                            pid: pid,
                            originalFrame: restoreFrame
                        )
                    }
                    _ = windowSpaceBridge.setWindowAlpha(1.0, for: oldWID)
                }
            }
            trackedAppWindows = windowTracker.windows.filter {
                $0.pid == pid
                    && !$0.isFullscreen
                    && !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: $0.windowID)
            }
            nonFullscreenAppWindows = trackedAppWindows.filter { !$0.isMinimized }
        }

        if !shouldFollowActivatedStage {
            await windowTracker.refresh(pid: pid)
            stageManager.reconcileTrackedWindowsNow()
            await stageManager.waitForPendingTrackerEvents()
            if pidOwnsVisibleStageWindow(pid, in: seenVisibleStageIDs) {
                if let activeOwnedWID = windowTracker.focusedWindowID.flatMap({ wid -> WindowID? in
                    guard let owner = stageManager.stageContaining(windowID: wid),
                          seenVisibleStageIDs.contains(owner.id),
                          windowTracker.window(for: wid)?.pid == pid else { return nil }
                    return wid
                }) {
                    activateTabbedPaneForWindowIfNeeded(windowID: activeOwnedWID, stageID: nil)
                }
                _ = stageManager.reisolateUninvitedInactivePIDIfNeeded(pid)
                return
            }
            let hasInactiveOwnedWindow = trackedAppWindows.contains { win in
                if let stage = stageManager.stageContaining(windowID: win.windowID) {
                    return !seenVisibleStageIDs.contains(stage.id)
                }
                return false
            } || stageManager.stages.contains { stage in
                guard !seenVisibleStageIDs.contains(stage.id) else { return false }
                return stage.windows.contains { wid in
                    guard let rec = stage.windowRecords[wid], !rec.isNativeFullScreen else { return false }
                    return rec.pid == pid
                }
            }
            if hasInactiveOwnedWindow, !stageManager.wasPIDRecentlyUnhiddenByOpenStage(pid, within: 1.5) {
                if stageManager.hasActiveOrRecentOverlayWindow(forPID: pid) {
                    concealAllNonActiveWindowsForOverlaySession(forPID: pid, visibleStageIDs: seenVisibleStageIDs)
                    scheduleOverlayCleanupTasksIfNeeded(forPID: pid, visibleStageIDs: seenVisibleStageIDs)
                } else {
                    _ = stageManager.reisolateUninvitedInactivePIDIfNeeded(pid)
                    let excludedWID = windowTracker.focusedWindowID.flatMap { wid in
                        stageManager.isWindowCurrentlyVisibleInStage(wid, stageID: activeStageID) ? nil : wid
                    }
                    await stageManager.restoreActiveStageFocusAfterBackgroundInterruption(excludingWindowID: excludedWID)
                    try? await Task.sleep(for: .milliseconds(120))
                    if !Task.isCancelled,
                       isStarted,
                       !stageManager.isSwitching,
                       stageManager.activeStageID == activeStageID,
                       !preferencesStore.followActivatedWindowStage,
                       !hasRecentSystemChromeActivationClick() {
                        if stageManager.hasActiveOrRecentOverlayWindow(forPID: pid) {
                            concealAllNonActiveWindowsForOverlaySession(forPID: pid, visibleStageIDs: seenVisibleStageIDs)
                            scheduleOverlayCleanupTasksIfNeeded(forPID: pid, visibleStageIDs: seenVisibleStageIDs)
                        } else {
                            _ = stageManager.reisolateUninvitedInactivePIDIfNeeded(pid)
                        }
                    }
                }
            }
            return
        }

        if let focusedWID = windowTracker.focusedWindowID,
           let focusedTracked = nonFullscreenAppWindows.first(where: { $0.windowID == focusedWID }),
           let focusedStage = stageManager.stageContaining(windowID: focusedTracked.windowID) {
            let recScope = stageManager.recommendedWindowFocusSwitchScope(
                forWindowID: focusedTracked.windowID,
                inStageID: focusedStage.id
            )
            let scope: StageSwitchScope
            if case .display = recScope {
                scope = recScope
            } else {
                let nonPinnedMonitors = activeNonMirroredMonitors().filter { !$0.isPinned }
                let activeStageSet = Set(nonPinnedMonitors.compactMap { stageManager.activeStageID(forDisplayKey: $0.stableKey) })
                if nonPinnedMonitors.count > 1,
                   activeStageSet.count > 1,
                   let monitor = activeMonitor(for: focusedTracked.windowID),
                   !monitor.isPinned {
                    scope = .display(monitor.stableKey)
                } else {
                    scope = recScope
                }
            }
            _ = try? await stageManager.switchToStage(focusedStage.id, scope: scope, reason: .userAction)
            activateTabbedPaneForWindowIfNeeded(windowID: focusedTracked.windowID, stageID: focusedStage.id)
            return
        }

        // Otherwise, follow the activated app back to the Stage that owns it (checking live windows first,
        // then persisted/cached stage windowRecords so hidden/stashed apps still jump back cleanly).
        var targetMatch: (stage: Stage, windowID: WindowID)?
        for win in nonFullscreenAppWindows {
            if let owningStage = stageManager.stageContaining(windowID: win.windowID),
               !stageManager.isWindowCurrentlyVisibleInStage(win.windowID, stageID: owningStage.id) {
                targetMatch = (owningStage, win.windowID)
                break
            }
        }
        if targetMatch == nil {
            for win in trackedAppWindows {
                if let owningStage = stageManager.stageContaining(windowID: win.windowID),
                   !stageManager.isWindowCurrentlyVisibleInStage(win.windowID, stageID: owningStage.id) {
                    targetMatch = (owningStage, win.windowID)
                    break
                }
            }
        }
        if targetMatch == nil {
            let visibleStageIDs = Set(visibleStages.map(\.id))
            let orderedCandidateStages = stageManager.stages.sorted { lhs, rhs in
                let lhsVisible = visibleStageIDs.contains(lhs.id)
                let rhsVisible = visibleStageIDs.contains(rhs.id)
                if lhsVisible != rhsVisible {
                    return !lhsVisible
                }
                return (lhs.lastActiveAt ?? .distantPast) > (rhs.lastActiveAt ?? .distantPast)
            }
            let hiddenWindowPredicate: (Stage, WindowID) -> Bool = { stage, wid in
                !self.stageManager.isWindowCurrentlyVisibleInStage(wid, stageID: stage.id)
            }
            for candidateStage in orderedCandidateStages {
                if let wid = Self.bestMatchingWindowID(
                    in: candidateStage,
                    pid: pid,
                    bundleIdentifier: nil,
                    matchingPredicate: { hiddenWindowPredicate(candidateStage, $0) }
                ) {
                    targetMatch = (candidateStage, wid)
                    break
                }
            }
            if targetMatch == nil, let activatedBundleID {
                for candidateStage in orderedCandidateStages {
                    if let wid = Self.bestMatchingWindowID(
                        in: candidateStage,
                        pid: nil,
                        bundleIdentifier: activatedBundleID,
                        matchingPredicate: { hiddenWindowPredicate(candidateStage, $0) }
                    ) {
                        targetMatch = (candidateStage, wid)
                        break
                    }
                }
            }
        }

        guard let targetMatch else { return }
        if !stageManager.isWindowCurrentlyVisibleInStage(targetMatch.windowID, stageID: targetMatch.stage.id) {
            let scope = stageManager.recommendedWindowFocusSwitchScope(
                forWindowID: targetMatch.windowID,
                inStageID: targetMatch.stage.id
            )
            _ = try? await stageManager.switchToStage(targetMatch.stage.id, scope: scope, reason: .userAction)
        }
        activateTabbedPaneForWindowIfNeeded(windowID: targetMatch.windowID, stageID: targetMatch.stage.id)
        await stageManager.ensureWindowVisible(targetMatch.windowID)
        await activateAndFocusWindow(targetMatch.windowID)
    }

    func scheduleDeferredInactivePIDReisolation(
        for pid: pid_t,
        pollInterval: Duration = .milliseconds(250),
        maxAttempts: Int = 480
    ) {
        guard pid > 0, !isShutDown else { return }
        deferredReisolationTasksByPID[pid]?.cancel()
        let taskToken = UUID()
        deferredReisolationTokensByPID[pid] = taskToken
        deferredReisolationTasksByPID[pid] = Task { @MainActor [weak self] in
            defer {
                if self?.deferredReisolationTokensByPID[pid] == taskToken {
                    self?.deferredReisolationTokensByPID.removeValue(forKey: pid)
                    self?.deferredReisolationTasksByPID.removeValue(forKey: pid)
                }
            }
            var consecutiveClearChecks = 0
            for _ in 0..<maxAttempts {
                try? await Task.sleep(for: pollInterval)
                guard let self,
                      !Task.isCancelled,
                      !self.isShutDown,
                      self.isStarted else {
                    return
                }
                if self.stageManager.isSwitching {
                    consecutiveClearChecks = 0
                    continue
                }
                if self.hasRecentSystemChromeActivationClick() {
                    let isNowHidden = self.resolvedTabStackVisibilityDriver().visibilityStatus(for: pid) == .hidden
                    self.cleanupOverlayConcealedWindowsAfterReisolation(forPID: pid, isPIDNowHidden: isNowHidden)
                    return
                }
                let visibleIDs = self.currentVisibleStageIDSet()
                let ownsInactiveStageWindow = self.stageManager.stages.contains { stage in
                    guard !visibleIDs.contains(stage.id) else { return false }
                    return stage.windows.contains { wid in
                        (self.windowTracker.window(for: wid)?.pid ?? stage.windowRecords[wid]?.pid ?? 0) == pid
                    }
                }
                if !ownsInactiveStageWindow || self.pidOwnsTrulyVisibleActiveWindow(pid, in: visibleIDs) {
                    let isNowHidden = self.resolvedTabStackVisibilityDriver().visibilityStatus(for: pid) == .hidden
                    self.cleanupOverlayConcealedWindowsAfterReisolation(forPID: pid, isPIDNowHidden: isNowHidden)
                    return
                }
                if self.stageManager.hasActiveOrRecentOverlayWindow(forPID: pid)
                    || self.stageManager.hasRecentUserInitiatedOpen(forPID: pid) {
                    consecutiveClearChecks = 0
                    continue
                }
                consecutiveClearChecks += 1
                if consecutiveClearChecks >= 2 {
                    _ = self.stageManager.reisolateUninvitedInactivePIDIfNeeded(pid)
                    let isNowHidden = self.resolvedTabStackVisibilityDriver().visibilityStatus(for: pid) == .hidden
                    self.cleanupOverlayConcealedWindowsAfterReisolation(
                        forPID: pid,
                        isPIDNowHidden: isNowHidden
                    )
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                        await self.stageManager.restoreActiveStageFocusAfterBackgroundInterruption(
                            excludingWindowID: nil,
                            excludingPID: pid
                        )
                    }
                    return
                }
            }
        }
    }

    func scheduleDeferredTabStackOverlayResync(
        for pid: pid_t,
        pollInterval: Duration = .milliseconds(250),
        maxAttempts: Int = 480
    ) {
        guard pid > 0, !isShutDown else { return }
        tabStackDeferredResyncTasksByPID[pid]?.cancel()
        let taskToken = UUID()
        tabStackDeferredResyncTokensByPID[pid] = taskToken
        tabStackDeferredResyncTasksByPID[pid] = Task { @MainActor [weak self] in
            defer {
                if self?.tabStackDeferredResyncTokensByPID[pid] == taskToken {
                    self?.tabStackDeferredResyncTokensByPID.removeValue(forKey: pid)
                    self?.tabStackDeferredResyncTasksByPID.removeValue(forKey: pid)
                }
            }
            var consecutiveClearChecks = 0
            for _ in 0..<maxAttempts {
                try? await Task.sleep(for: pollInterval)
                guard let self,
                      !Task.isCancelled,
                      !self.isShutDown,
                      self.isStarted else {
                    return
                }
                if self.stageManager.isSwitching || self.desktopExposureMonitor.isExposureActive {
                    consecutiveClearChecks = 0
                    continue
                }
                if self.stageManager.hasActiveOrRecentOverlayWindow(forPID: pid)
                    || self.stageManager.hasRecentUserInitiatedOpen(forPID: pid) {
                    consecutiveClearChecks = 0
                    continue
                }
                if self.hasRecentSystemChromeActivationClick() {
                    let isNowHidden = self.resolvedTabStackVisibilityDriver().visibilityStatus(for: pid) == .hidden
                    self.cleanupOverlayConcealedWindowsAfterReisolation(forPID: pid, isPIDNowHidden: isNowHidden)
                    return
                }
                let vis = self.collectActiveMonitorTabStackVisibilitySets()
                let inactiveOnly = vis.inactive.subtracting(vis.active)
                let pidOwnsActiveTab = vis.active.contains(where: { self.resolvePIDForTabWindow($0) == pid })
                guard inactiveOnly.contains(where: { self.resolvePIDForTabWindow($0) == pid }) else {
                    self.cleanupOverlayConcealedWindowsAfterReisolation(forPID: pid, isPIDNowHidden: false)
                    return
                }
                consecutiveClearChecks += 1
                if consecutiveClearChecks >= 2 {
                    self.syncTabStackInactiveVisibility(activeWindows: vis.active, inactiveWindows: vis.inactive)
                    let isNowHidden = self.resolvedTabStackVisibilityDriver().visibilityStatus(for: pid) == .hidden
                    self.cleanupOverlayConcealedWindowsAfterReisolation(
                        forPID: pid,
                        isPIDNowHidden: isNowHidden
                    )
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                        await self.stageManager.restoreActiveStageFocusAfterBackgroundInterruption(
                            excludingWindowID: nil,
                            excludingPID: pidOwnsActiveTab ? nil : pid
                        )
                    }
                    return
                }
            }
        }
    }

    private static func bestMatchingWindowID(
        in stage: Stage,
        pid: pid_t?,
        bundleIdentifier: String?,
        matchingPredicate: ((WindowID) -> Bool)? = nil
    ) -> WindowID? {
        let matching = stage.windows.filter { wid in
            if let matchingPredicate, !matchingPredicate(wid) {
                return false
            }
            guard let rec = stage.windowRecords[wid], !rec.isNativeFullScreen else { return false }
            if let pid, rec.pid == pid {
                return true
            }
            if let bundleIdentifier, rec.bundleIdentifier.lowercased() == bundleIdentifier {
                return true
            }
            return false
        }
        guard !matching.isEmpty else { return nil }
        if let focused = stage.focusedWindowID, matching.contains(focused) {
            return focused
        }
        return matching.max { lhs, rhs in
            let lArea = stage.windowRecords[lhs]?.lastKnownFrame.map { $0.width * $0.height } ?? 0
            let rArea = stage.windowRecords[rhs]?.lastKnownFrame.map { $0.width * $0.height } ?? 0
            return lArea < rArea
        }
    }
}
