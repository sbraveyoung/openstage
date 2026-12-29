import AppKit
import CoreGraphics
import Foundation
import OpenStagePersistence
import OpenStageSystem
import os

/// Window stash leak recapture, stranded offscreen/parked window rescue, `ensureWindowVisible`, and post-switch verification sweeps.
extension StageManager {
    // MARK: - Window Stash Rescue & Post-Switch Verification Sweep

    /// Ensures a specific window (e.g., chosen via Switcher) is un-stashed, un-hidden, activated,
    /// and rescued from offscreen corner parking or Dock minimization if needed.
    public func ensureWindowVisible(
        _ windowID: WindowID,
        wasRecentlyUnhidden: Bool = false
    ) async {
        let pendingEntries = (try? stashJournal?.pendingRescueEntries()) ?? []
        var wasHidden = wasRecentlyUnhidden
        if let pendingEntry = pendingEntries.first(where: { $0.windowID == windowID }) {
            wasHidden = true
            let ownerStage = pendingEntry.stageID.flatMap { stage(for: $0) } ?? stageContaining(windowID: windowID)
            var activeIDs = activeVisibleWindowIDsAcrossDisplays()
            activeIDs.insert(windowID)
            syncVisibilityContext(incomingWindowIDs: activeIDs)
            let targetDisplayUUID = resolveDisplayUUID(
                for: windowTracker.window(for: windowID),
                fallbackDisplayKey: ownerStage?.primaryDisplayKey ?? primaryDisplayStableKey()
            )
            let targetSpaceID = spaceBridge.activeUserSpaceID(forDisplayUUID: targetDisplayUUID)
            _ = try? windowStash.restoreWindows([windowID], fallbackTargetSpaceID: targetSpaceID)
        }

        let owningStage = stageContaining(windowID: windowID)
        let pid = windowTracker.window(for: windowID)?.pid
            ?? owningStage?.windowRecords[windowID]?.pid
            ?? WindowAccessibility.liveWindowServerPIDLookup(windowID)
        if spaceBridge.capabilities.windowAlpha {
            _ = spaceBridge.setWindowAlpha(1.0, for: windowID)
        }
        let liveAccessibility = windowAccessibility as? WindowAccessibility
        let hasLiveWindowServerCheck = (isWindowOnScreenInWindowServerOverride != nil)
            || (liveAccessibility?.usesLiveAXClient == true && NSApp != nil)
        let isOnScreenNow: () -> Bool = {
            if let override = self.isWindowOnScreenInWindowServerOverride {
                return override(windowID)
            }
            return Self.isWindowVisibleOnScreenInWindowServer(windowID)
        }

        if let pid, pid > 0 {
            clearSelfHidingSuppression(pid: pid)
            let liveApp: NSRunningApplication? = (NSApp != nil) ? NSRunningApplication(processIdentifier: pid) : nil
            if let app = liveApp, !app.isTerminated {
                if app.isHidden {
                    wasHidden = true
                    _ = app.unhide()
                }
                await liveAccessibility?.setApplicationHidden(false, pid: pid)
                NSApp?.yieldActivation(to: app)
                _ = app.activate()
                await liveAccessibility?.setApplicationFrontmost(pid: pid)
            }
            (windowTracker as? WindowTracker)?.markApplicationsUnhidden(pids: [pid])
            if let liveAccessibility {
                await liveAccessibility.unminimizeWindow(windowID, pid: pid)
                let needsVisibilityWait = wasHidden || (hasLiveWindowServerCheck && !isOnScreenNow())
                if needsVisibilityWait && (liveAccessibility.usesLiveAXClient || isWindowOnScreenInWindowServerOverride != nil) {
                    for _ in 0..<8 {
                        let appStillHidden = liveApp?.isHidden ?? false
                        let wins = (try? await liveAccessibility.enumerateWindows(pid: pid)) ?? []
                        let hasTargetAXWindow = wins.contains(where: { $0.windowID == windowID })
                        let onScreen = !hasLiveWindowServerCheck || isOnScreenNow()
                        if !appStillHidden && hasTargetAXWindow && onScreen {
                            break
                        }
                        if appStillHidden {
                            _ = liveApp?.unhide()
                        }
                        try? await Task.sleep(for: .milliseconds(25))
                    }
                }
            }

            if hasLiveWindowServerCheck,
               !selfHidingSuppressedPIDs.contains(pid),
               windowTracker.window(for: windowID)?.isMinimized != true {
                try? await windowAccessibility.raiseWindow(windowID)
                try? await windowAccessibility.focusWindow(windowID)
                let appStillHidden = liveApp?.isHidden ?? false
                var stillOffscreen = !isOnScreenNow()
                if !appStillHidden && stillOffscreen {
                    try? await Task.sleep(for: .milliseconds(45))
                    stillOffscreen = !isOnScreenNow()
                }
                let needsReopen = appStillHidden || stillOffscreen
                if needsReopen {
                    var didReopen = false
                    if let reopenOverride = openApplicationReopenOverride {
                        await reopenOverride(windowID, pid)
                        didReopen = true
                    } else if let app = liveApp, !app.isTerminated, let bundleURL = app.bundleURL {
                        OpenStageLog.stage.info(
                            "Reopening offscreen/hidden window \(windowID.rawValue) (pid=\(pid), hidden=\(appStillHidden), offscreen=\(stillOffscreen)) via NSWorkspace.openApplication."
                        )
                        let config = NSWorkspace.OpenConfiguration()
                        config.activates = true
                        _ = try? await NSWorkspace.shared.openApplication(at: bundleURL, configuration: config)
                        didReopen = true
                        try? await Task.sleep(for: .milliseconds(90))
                        if app.isHidden {
                            _ = app.unhide()
                        }
                        NSApp?.yieldActivation(to: app)
                        _ = app.activate()
                        await liveAccessibility?.setApplicationFrontmost(pid: pid)
                    }
                    try? await windowAccessibility.raiseWindow(windowID)
                    try? await windowAccessibility.focusWindow(windowID)
                    if isOnScreenNow() {
                        pendingPostStashMaterializationByWindowID.removeValue(forKey: windowID)
                    } else if var pendingMat = pendingPostStashMaterializationByWindowID[windowID] {
                        let nowUptime = uptimeProvider()
                        pendingMat.restoreStartedAtUptime = pendingMat.restoreStartedAtUptime ?? nowUptime
                        if didReopen {
                            pendingMat.reopenAttemptCount += 1
                            pendingMat.lastReopenAttemptUptime = nowUptime
                        }
                        if pendingMat.reopenAttemptCount >= Self.maxPostStashReopenAttempts {
                            pendingPostStashMaterializationByWindowID.removeValue(forKey: windowID)
                        } else {
                            pendingPostStashMaterializationByWindowID[windowID] = pendingMat
                        }
                    }
                } else {
                    pendingPostStashMaterializationByWindowID.removeValue(forKey: windowID)
                }
            } else if !hasLiveWindowServerCheck || isOnScreenNow() {
                pendingPostStashMaterializationByWindowID.removeValue(forKey: windowID)
            }
        } else if !hasLiveWindowServerCheck || isOnScreenNow() {
            pendingPostStashMaterializationByWindowID.removeValue(forKey: windowID)
        }

        let parker = (windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker
        let savedFrame = owningStage?.windowRecords[windowID]?.lastKnownFrame?.cgRect
        let liveFrame = ((liveAccessibility?.usesLiveAXClient == true)
            ? LiveWindowFrameParker.liveWindowServerFrameLookup(windowID)
            : nil)
            ?? windowTracker.window(for: windowID)?.frame
        let monitors = topologyProvider.connectedMonitors()
        let monitorBounds = monitors.map(\.frame)
        if let liveFrame,
           isFrameParkedOrClamped(liveFrame, savedFrame: savedFrame ?? liveFrame, parker: parker, monitorBounds: monitorBounds),
           let rescue = resolveOnscreenRescueTarget(
               liveFrame: liveFrame,
               savedFrame: savedFrame,
               parker: parker,
               monitors: monitors
           ) {
            let result = try? await windowAccessibility.applyFrame(rescue.frame, to: windowID, animated: false)
            let applied = result?.appliedFrame ?? rescue.frame
            let applySucceeded = result?.succeeded ?? false
            if applySucceeded {
                (windowTracker as? WindowTracker)?.recordAppliedFrame(applied, for: windowID, emitSnapshotEvent: false)
                let boundsOrNil: [CGRect]? = monitorBounds.isEmpty ? nil : monitorBounds
                let appliedStillParked = parker?.isFrameCornerParked(applied, in: boundsOrNil)
                    ?? LiveWindowFrameParker.isFrameCornerParked(applied, in: monitorBounds)
                if rescue.healSavedRecord, !appliedStillParked, let owningStage {
                    updateWindowFrameRecord(windowID, inStageID: owningStage.id, frame: PersistedRect(applied))
                }
            }
        } else if let liveFrame,
                  !liveFrame.isNull,
                  liveFrame.width >= 1,
                  liveFrame.height >= 1,
                  let savedFrame,
                  let owningStage {
            let boundsOrNil: [CGRect]? = monitorBounds.isEmpty ? nil : monitorBounds
            let liveIsParked = parker?.isFrameCornerParked(liveFrame, in: boundsOrNil)
                ?? LiveWindowFrameParker.isFrameCornerParked(liveFrame, in: monitorBounds)
            let savedIsParked = parker?.isFrameCornerParked(savedFrame, in: boundsOrNil)
                ?? LiveWindowFrameParker.isFrameCornerParked(savedFrame, in: monitorBounds)
            if !liveIsParked && savedIsParked {
                updateWindowFrameRecord(windowID, inStageID: owningStage.id, frame: PersistedRect(liveFrame))
            }
        }
    }

    func stashLeakedInactiveWindowIfNeeded(
        _ tracked: TrackedWindow,
        owningStage: Stage,
        stashedEntry: StashedWindowRecord?,
        forceAllowFocused: Bool = false,
        bypassSwitchGrace: Bool = false,
        wsSnapshot: [WindowID: WindowServerSnapshotEntry]? = nil,
        precomputedElevatedEntries: [ElevatedWindowServerEntry]? = nil,
        precomputedHasOverlay: Bool? = nil,
        precomputedMonitors: [MonitorSnapshot]? = nil,
        precomputedActiveVisible: Set<WindowID>? = nil,
        knownNotNativeFullscreen: Bool = false
    ) {
        let uptime = ProcessInfo.processInfo.systemUptime
        if !bypassSwitchGrace,
           lastSwitchCompletedUptime > 0,
           (uptime - lastSwitchCompletedUptime) < inactiveLeakGuardGraceSeconds {
            let remaining = inactiveLeakGuardGraceSeconds - (uptime - lastSwitchCompletedUptime)
            let delayMs = max(40, Int((remaining * 1000).rounded(.up)) + 30)
            schedulePostSwitchVerificationSweep(delay: .milliseconds(delayMs))
            return
        }
        let forceRecaptureFocusedLeak = forceAllowFocused || shouldForceRecaptureFocusedLeak(
            tracked: tracked,
            stashedEntry: stashedEntry,
            precomputedActiveVisible: precomputedActiveVisible
        )
        guard isBootstrapped,
              !isReStashingLeakedWindows,
              !isSwitching,
              !desktopExposure.isExposureActive,
              !isWindowProtectedByCrossDisplayTransfer(tracked.windowID, nowUptime: uptime),
              !policy.isWindowSharedAcrossStages(tracked) else {
            return
        }
        let monitors = precomputedMonitors ?? topologyProvider.connectedMonitors()
        let cachedRecord = owningStage.windowRecords[tracked.windowID]
        guard !isWindowOnPinnedDisplay(tracked: tracked, record: cachedRecord, monitors: monitors) else {
            return
        }
        let activeVisible = precomputedActiveVisible ?? activeVisibleWindowIDsAcrossDisplays(monitors: monitors)
        guard !activeVisible.contains(tracked.windowID) else {
            return
        }
        let hasOverlay = precomputedHasOverlay ?? hasActiveOrRecentOverlayWindow(
            forPID: tracked.pid,
            precomputedElevatedEntries: precomputedElevatedEntries
        )
        if hasOverlay
            || (hasRecentUserInitiatedOpen(forPID: tracked.pid) && !pidOwnsAnyActiveVisibleWindow(tracked.pid, precomputedActiveVisible: activeVisible)) {
            // Never call app.hide() or steal focus during a cross-stage screenshot / overlay or
            // user-initiated cross-stage document open handoff; conceal only the inactive Stage's
            // layer-0 window per-window and let deferred re-isolation clean up once settled.
            onConcealInactiveWindowDuringOverlaySession?(tracked.windowID, tracked.pid)
            onScheduleDeferredOverlayReisolation?(tracked.pid)
            return
        }
        guard (!tracked.isFocused || forceRecaptureFocusedLeak),
              isInactiveTrackedWindowLeakedOnScreen(
                  tracked,
                  pendingEntry: stashedEntry,
                  wsSnapshot: wsSnapshot,
                  precomputedMonitors: precomputedMonitors,
                  knownNotNativeFullscreen: knownNotNativeFullscreen
              ) else {
            return
        }

        isReStashingLeakedWindows = true
        defer { isReStashingLeakedWindows = false }

        var incomingVisible = activeVisible
        incomingVisible.remove(tracked.windowID)
        syncVisibilityContext(incomingWindowIDs: incomingVisible)

        let displayUUID = resolveDisplayUUID(
            for: tracked,
            fallbackDisplayKey: cachedRecord?.displayKey ?? owningStage.primaryDisplayKey
        )
        let originalFrame = nonParkedPersistedFrame(stashedEntry?.originalFrame)
            ?? nonParkedPersistedFrame(cachedRecord?.lastKnownFrame)
            ?? nonParkedPersistedFrame(PersistedRect(tracked.frame))
        let req = StashWindowRequest(
            windowID: tracked.windowID,
            pid: tracked.pid,
            bundleIdentifier: tracked.bundleIdentifier ?? cachedRecord?.bundleIdentifier ?? "",
            stageID: owningStage.id,
            displayUUID: displayUUID,
            originalFrame: originalFrame
        )
        let preExistingUserHiddenPIDs = computePreExistingUserHiddenPIDs(for: [req])
        if let stashResult = try? windowStash.stashWindows([req]) {
            recordPostStashMaterializations(from: stashResult.records, preExistingUserHiddenPIDs: preExistingUserHiddenPIDs)
        }

        let leakedAppWasActive = (NSApp != nil && NSRunningApplication(processIdentifier: tracked.pid)?.isActive == true)
            || windowTracker.windows.contains(where: { $0.pid == tracked.pid && $0.isFocused })
        let didLeakHaveFocus = tracked.isFocused
            || windowTracker.focusedWindowID == tracked.windowID
            || leakedAppWasActive
        if didLeakHaveFocus {
            refocusActiveStagePrimaryWindowAfterLeakStash(excludingWindowID: tracked.windowID)
        }
    }

    public func restoreActiveStageFocusAfterBackgroundInterruption(
        excludingWindowID excludedWID: WindowID? = nil,
        excludingPID excludedPID: pid_t? = nil
    ) async {
        guard let target = resolveActiveStageFocusTarget(
            excludingWindowID: excludedWID,
            excludingPID: excludedPID
        ) else { return }
        await applyActiveStageFocusRestoration(windowID: target.windowID, pid: target.pid)
    }

    private func resolveActiveStageFocusTarget(
        excludingWindowID excludedWID: WindowID?,
        excludingPID excludedPID: pid_t? = nil
    ) -> (windowID: WindowID, pid: pid_t?)? {
        let inactiveTabs = tabStackInactiveWindowIDsProvider?() ?? []
        let activeVisible = activeVisibleWindowIDsAcrossDisplays().subtracting(inactiveTabs)
        func resolvePID(_ wid: WindowID) -> pid_t? {
            windowTracker.window(for: wid)?.pid ?? activeStage?.windowRecords[wid]?.pid
        }
        func isEligible(_ wid: WindowID) -> Bool {
            guard wid != excludedWID, activeVisible.contains(wid) else { return false }
            if let excludedPID, excludedPID > 0, resolvePID(wid) == excludedPID {
                return false
            }
            return true
        }
        let targetFocusWID: WindowID? = {
            if let focused = activeStage?.focusedWindowID, isEligible(focused) {
                return focused
            }
            if let activeStage,
               let preferredTab = tabStackPreferredFocusWindowIDProvider?(activeStage.id, activeStage.primaryDisplayKey),
               isEligible(preferredTab) {
                return preferredTab
            }
            if let activeStage {
                for wid in activeStage.zOrderWindowIDs + activeStage.windows where isEligible(wid) {
                    return wid
                }
            }
            return activeVisible.sorted(by: { $0.rawValue < $1.rawValue }).first(where: isEligible)
        }()
        guard let targetFocusWID else {
            return nil
        }
        return (targetFocusWID, resolvePID(targetFocusWID))
    }

    private func applyActiveStageFocusRestoration(windowID targetFocusWID: WindowID, pid targetPID: pid_t?) async {
        guard !(isNativeFullscreenActiveProvider?() ?? false) else {
            return
        }
        let accessibility = windowAccessibility
        let liveAcc = accessibility as? WindowAccessibility
        if NSApp != nil,
           let targetPID, targetPID > 0,
           let app = NSRunningApplication(processIdentifier: targetPID),
           !app.isTerminated {
            NSApp?.yieldActivation(to: app)
            _ = app.activate()
            await liveAcc?.setApplicationFrontmost(pid: targetPID)
        }
        try? await accessibility.raiseWindow(targetFocusWID)
        try? await accessibility.focusWindow(targetFocusWID)
    }

    private func refocusActiveStagePrimaryWindowAfterLeakStash(excludingWindowID excludedWID: WindowID?) {
        guard !(isNativeFullscreenActiveProvider?() ?? false),
              let target = resolveActiveStageFocusTarget(excludingWindowID: excludedWID) else {
            return
        }
        Task { @MainActor [weak self] in
            await self?.applyActiveStageFocusRestoration(windowID: target.windowID, pid: target.pid)
        }
    }

    var hasLiveWindowServerVisibilityCheck: Bool {
        (isWindowOnScreenInWindowServerOverride != nil)
            || (NSApp != nil && (windowAccessibility as? WindowAccessibility)?.usesLiveAXClient == true)
    }

    func isWindowConfirmedOnScreen(_ windowID: WindowID) -> Bool {
        if let override = isWindowOnScreenInWindowServerOverride {
            return override(windowID)
        }
        return Self.isWindowVisibleOnScreenInWindowServer(windowID)
    }

    func reopenApplicationForOffscreenWindow(_ windowID: WindowID, pid: pid_t) async -> Bool {
        if let reopenOverride = openApplicationReopenOverride {
            await reopenOverride(windowID, pid)
            return true
        }
        guard NSApp != nil,
              pid > 0,
              let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated,
              let bundleURL = app.bundleURL else {
            return false
        }
        OpenStageLog.stage.info(
            "Reopening offscreen/hidden window \(windowID.rawValue) (pid=\(pid), hidden=\(app.isHidden)) via NSWorkspace.openApplication."
        )
        let openConfig = NSWorkspace.OpenConfiguration()
        openConfig.activates = true
        _ = try? await NSWorkspace.shared.openApplication(at: bundleURL, configuration: openConfig)
        return true
    }

    func computePreExistingUserHiddenPIDs(for requests: [StashWindowRequest]) -> Set<pid_t> {
        let pendingIDs = stashJournal?.cachedStashedWindowIDs() ?? []
        let liveVisibilityController = (windowStash as? WindowSpaceStash)?.visibilityContextUpdater as? LiveWindowVisibilityController
        var preExisting = Set<pid_t>()
        for req in requests where req.pid > 0 {
            let isManagedHidden = pendingIDs.contains(req.windowID)
                || pendingPostStashMaterializationByWindowID[req.windowID] != nil
                || (liveVisibilityController?.isPIDHiddenByOpenStage(req.pid) == true)
                || (isPIDHiddenByOpenStageOverride?(req.pid) == true)
            guard !isManagedHidden else { continue }
            let isHiddenNow = (windowTracker.window(for: req.windowID)?.isHiddenByApp == true)
                || (NSApp != nil && NSRunningApplication(processIdentifier: req.pid)?.isHidden == true)
            if isHiddenNow {
                preExisting.insert(req.pid)
            }
        }
        return preExisting
    }

    func recordPostStashMaterializations(
        from records: [StashedWindowRecord],
        preExistingUserHiddenPIDs: Set<pid_t>
    ) {
        let nowUptime = uptimeProvider()
        let allowNonMiniaturizeForTestOverrides = (isWindowOnScreenInWindowServerOverride != nil)
            || (openApplicationReopenOverride != nil)
        for record in records where record.pid > 0 {
            guard record.stashMethod == .miniaturizeHide || allowNonMiniaturizeForTestOverrides else {
                continue
            }
            guard !preExistingUserHiddenPIDs.contains(record.pid),
                  !selfHidingSuppressedPIDs.contains(record.pid) else {
                continue
            }
            pendingPostStashMaterializationByWindowID[record.windowID] = PendingPostStashMaterialization(
                pid: record.pid,
                stageID: record.stageID,
                stashedAtUptime: nowUptime,
                restoreStartedAtUptime: nil,
                lastReopenAttemptUptime: 0,
                reopenAttemptCount: 0
            )
        }
    }

    func handleDirectWindowRestorePostStashMaterialization(_ windowID: WindowID) {
        guard var pendingMat = pendingPostStashMaterializationByWindowID[windowID] else {
            return
        }
        let appHidden = NSApp != nil && NSRunningApplication(processIdentifier: pendingMat.pid)?.isHidden == true
        if !hasLiveWindowServerVisibilityCheck || (!appHidden && isWindowConfirmedOnScreen(windowID)) {
            pendingPostStashMaterializationByWindowID.removeValue(forKey: windowID)
            return
        }
        if pendingMat.reopenAttemptCount >= Self.maxPostStashReopenAttempts
            || selfHidingSuppressedPIDs.contains(pendingMat.pid) {
            pendingPostStashMaterializationByWindowID.removeValue(forKey: windowID)
            return
        }
        pendingMat.restoreStartedAtUptime = uptimeProvider()
        pendingPostStashMaterializationByWindowID[windowID] = pendingMat
        schedulePostSwitchVerificationSweep(delay: postSwitchVerificationDelay ?? .milliseconds(120))
    }

    private func validateOrPrunePendingPostStashWindow(
        _ windowID: WindowID,
        stampRestoreStart: Bool,
        nowUptime: TimeInterval
    ) -> PendingPostStashMaterialization? {
        guard var pendingMat = pendingPostStashMaterializationByWindowID[windowID] else {
            return nil
        }
        guard hasLiveWindowServerVisibilityCheck else {
            pendingPostStashMaterializationByWindowID.removeValue(forKey: windowID)
            return nil
        }
        let isMinimizedOrFS = (windowTracker.window(for: windowID)?.isMinimized == true)
            || (windowTracker.window(for: windowID)?.isFullscreen == true)
        if selfHidingSuppressedPIDs.contains(pendingMat.pid)
            || isMinimizedOrFS
            || pendingMat.reopenAttemptCount >= Self.maxPostStashReopenAttempts {
            pendingPostStashMaterializationByWindowID.removeValue(forKey: windowID)
            return nil
        }
        if stampRestoreStart && pendingMat.restoreStartedAtUptime == nil {
            pendingMat.restoreStartedAtUptime = nowUptime
            pendingPostStashMaterializationByWindowID[windowID] = pendingMat
        }
        if let restoreStarted = pendingMat.restoreStartedAtUptime,
           (nowUptime - restoreStarted) > Self.postStashRestoreTTLSeconds {
            pendingPostStashMaterializationByWindowID.removeValue(forKey: windowID)
            return nil
        }
        let liveApp = (NSApp != nil) ? NSRunningApplication(processIdentifier: pendingMat.pid) : nil
        if liveApp?.isTerminated == true {
            pendingPostStashMaterializationByWindowID.removeValue(forKey: windowID)
            return nil
        }
        let appHidden = liveApp?.isHidden ?? false
        if !appHidden && isWindowConfirmedOnScreen(windowID) {
            pendingPostStashMaterializationByWindowID.removeValue(forKey: windowID)
            return nil
        }
        return pendingMat
    }

    func reassertPrimaryWindowFocusAfterNonPrimaryReopen(
        primaryWindowID: WindowID?,
        in stage: Stage,
        eligibleWindowIDs: Set<WindowID>,
        wsSnapshot: [WindowID: WindowServerSnapshotEntry]
    ) async {
        guard let primaryWID = primaryWindowID,
              eligibleWindowIDs.contains(primaryWID),
              windowTracker.window(for: primaryWID)?.isMinimized != true,
              windowTracker.window(for: primaryWID)?.isFullscreen != true else {
            return
        }
        let primaryPID = resolvedWindowPID(for: primaryWID, in: stage, wsSnapshot: wsSnapshot)
        if let primaryPID, selfHidingSuppressedPIDs.contains(primaryPID) {
            return
        }
        if NSApp != nil,
           let primaryPID,
           primaryPID > 0,
           let app = NSRunningApplication(processIdentifier: primaryPID),
           !app.isTerminated,
           !app.isHidden {
            NSApp?.yieldActivation(to: app)
            _ = app.activate()
            await (windowAccessibility as? WindowAccessibility)?.setApplicationFrontmost(pid: primaryPID)
        }
        try? await windowAccessibility.raiseWindow(primaryWID)
        try? await windowAccessibility.focusWindow(primaryWID)
    }

    private func rescuePendingPostStashWindows(
        in stage: Stage,
        candidateWindowIDs: [WindowID],
        eligibleFocusWindowIDs: Set<WindowID>,
        wsSnapshot: [WindowID: WindowServerSnapshotEntry],
        expectedSeq: UInt64,
        minReopenCooldown: TimeInterval = 0
    ) async -> Bool {
        guard hasLiveWindowServerVisibilityCheck, !candidateWindowIDs.isEmpty else {
            return false
        }
        let nowUptime = uptimeProvider()
        var hasCooldownDeferredCandidate = false
        var validCandidates: [(windowID: WindowID, pid: pid_t, liveApp: NSRunningApplication?)] = []
        for wid in candidateWindowIDs {
            guard let pendingMat = validateOrPrunePendingPostStashWindow(
                wid,
                stampRestoreStart: true,
                nowUptime: nowUptime
            ) else {
                continue
            }
            if minReopenCooldown > 0,
               pendingMat.lastReopenAttemptUptime > 0,
               (nowUptime - pendingMat.lastReopenAttemptUptime) < minReopenCooldown {
                hasCooldownDeferredCandidate = true
                continue
            }
            let liveApp = (NSApp != nil) ? NSRunningApplication(processIdentifier: pendingMat.pid) : nil
            validCandidates.append((windowID: wid, pid: pendingMat.pid, liveApp: liveApp))
        }
        guard !validCandidates.isEmpty else {
            return hasCooldownDeferredCandidate
        }

        var unhiddenPIDs = Set<pid_t>()
        var reopenSentByPID: [pid_t: Bool] = [:]
        for candidate in validCandidates {
            guard switchRequestSequence == expectedSeq else { return false }
            if let liveApp = candidate.liveApp,
               liveApp.isHidden,
               unhiddenPIDs.insert(candidate.pid).inserted {
                _ = liveApp.unhide()
            }
            let reopenSent: Bool
            if let alreadySent = reopenSentByPID[candidate.pid] {
                reopenSent = alreadySent
            } else {
                let sent = await reopenApplicationForOffscreenWindow(candidate.windowID, pid: candidate.pid)
                reopenSentByPID[candidate.pid] = sent
                reopenSent = sent
            }
            if reopenSent, var pendingMat = pendingPostStashMaterializationByWindowID[candidate.windowID] {
                pendingMat.reopenAttemptCount += 1
                pendingMat.lastReopenAttemptUptime = uptimeProvider()
                pendingPostStashMaterializationByWindowID[candidate.windowID] = pendingMat
            }
        }

        try? await Task.sleep(for: .milliseconds(60))
        guard switchRequestSequence == expectedSeq else { return false }

        let primaryFocusWID = stage.focusedWindowID
        let shouldFocusSingleWindow = (stage.windows.count == 1)
        let liveAccessibility = windowAccessibility as? WindowAccessibility
        var needsFollowUp = false
        var refreshedPIDs = Set<pid_t>()
        var didReopenNonPrimary = false
        var focusedPrimaryLast = false

        for candidate in validCandidates {
            guard switchRequestSequence == expectedSeq else { return false }
            let wid = candidate.windowID
            try? await windowAccessibility.raiseWindow(wid)
            let isPrimaryTarget = (wid == primaryFocusWID) || shouldFocusSingleWindow
            if isPrimaryTarget {
                if let liveApp = candidate.liveApp {
                    NSApp?.yieldActivation(to: liveApp)
                    _ = liveApp.activate()
                    await liveAccessibility?.setApplicationFrontmost(pid: candidate.pid)
                }
                try? await windowAccessibility.focusWindow(wid)
                focusedPrimaryLast = true
            } else {
                didReopenNonPrimary = true
                focusedPrimaryLast = false
            }

            if isWindowConfirmedOnScreen(wid) {
                pendingPostStashMaterializationByWindowID.removeValue(forKey: wid)
                if refreshedPIDs.insert(candidate.pid).inserted {
                    await (windowTracker as? WindowTracker)?.refresh(pid: candidate.pid)
                }
                onDidMaterializeRescuedStageWindow?(stage.id, wid)
            } else if let pendingMat = pendingPostStashMaterializationByWindowID[wid],
                      pendingMat.reopenAttemptCount < Self.maxPostStashReopenAttempts {
                needsFollowUp = true
            } else {
                pendingPostStashMaterializationByWindowID.removeValue(forKey: wid)
            }
        }

        if switchRequestSequence == expectedSeq,
           didReopenNonPrimary,
           !focusedPrimaryLast {
            await reassertPrimaryWindowFocusAfterNonPrimaryReopen(
                primaryWindowID: primaryFocusWID,
                in: stage,
                eligibleWindowIDs: eligibleFocusWindowIDs,
                wsSnapshot: wsSnapshot
            )
        }
        return needsFollowUp || hasCooldownDeferredCandidate
    }

    func removePendingPostStashMaterializations(forPID pid: pid_t) {
        guard pid > 0 else { return }
        pendingPostStashMaterializationByWindowID = pendingPostStashMaterializationByWindowID.filter {
            $0.value.pid != pid
        }
    }

    func isTargetAlreadySatisfiedWithoutDeferredRestore(
        _ targetID: StageID,
        scope: StageSwitchScope
    ) -> Bool {
        let scopedDisplayKey: String?
        switch scope {
        case .global:
            scopedDisplayKey = nil
        case let .display(displayKey):
            scopedDisplayKey = displayKey
        }
        let connectedMonitors = topologyProvider.connectedMonitors()
        let activeMonitors = activeNonMirroredMonitors()
        let pinnedDisplayKeys = Set(connectedMonitors.filter(\.isPinned).map(\.stableKey))
        let activeMonitorKeys = Set(activeMonitors.map(\.stableKey))
        let outgoingID: StageID? = scopedDisplayKey.map { activeStageID(forDisplayKey: $0) } ?? activeStageID
        let needsDeferredRestore: Bool
        if let scopedDisplayKey {
            needsDeferredRestore = stagesNeedingDeferredRestore.contains(targetID)
                || (deferredRestoreDisplaysByStage[targetID]?.contains(scopedDisplayKey) == true)
        } else {
            needsDeferredRestore = stagesNeedingDeferredRestore.contains(targetID)
                || !(deferredRestoreDisplaysByStage[targetID]?.isEmpty ?? true)
        }
        let allNonPinnedDisplaysMatchTarget: Bool
        if scopedDisplayKey != nil {
            allNonPinnedDisplaysMatchTarget = true
        } else {
            allNonPinnedDisplaysMatchTarget = activeStageIDByDisplay.allSatisfy { key, sid in
                if pinnedDisplayKeys.contains(key) { return true }
                if !activeMonitorKeys.isEmpty && !activeMonitorKeys.contains(key) { return true }
                return sid == targetID
            }
        }
        return outgoingID == targetID && allNonPinnedDisplaysMatchTarget && !needsDeferredRestore
    }

    func hasUnmaterializedPostStashWindows(
        forStageID stageID: StageID,
        scope: StageSwitchScope
    ) -> Bool {
        guard hasLiveWindowServerVisibilityCheck,
              !pendingPostStashMaterializationByWindowID.isEmpty,
              let targetStage = stage(for: stageID) else {
            return false
        }
        let scopedDisplayKey: String?
        switch scope {
        case .global:
            scopedDisplayKey = nil
        case let .display(displayKey):
            scopedDisplayKey = displayKey
        }
        var inactiveTabs = tabStackInactiveWindowIDsProvider?() ?? []
        if let stageInactive = tabStackInactiveWindowIDsForStageProvider?(stageID) {
            inactiveTabs.formUnion(stageInactive)
        }
        let nowUptime = uptimeProvider()
        return targetStage.windows.contains { wid in
            guard !inactiveTabs.contains(wid) else {
                return false
            }
            if let scopedDisplayKey,
               resolvedWindowDisplayKey(
                   tracked: windowTracker.window(for: wid),
                   record: targetStage.windowRecords[wid],
                   stage: targetStage
               ) != scopedDisplayKey {
                return false
            }
            return validateOrPrunePendingPostStashWindow(
                wid,
                stampRestoreStart: false,
                nowUptime: nowUptime
            ) != nil
        }
    }

    func rescueUnmaterializedActiveStageWindows(
        forStageID stageID: StageID,
        scope: StageSwitchScope
    ) async {
        guard hasLiveWindowServerVisibilityCheck,
              let targetStage = stage(for: stageID) else {
            return
        }
        let expectedSeq = switchRequestSequence
        let scopedDisplayKey: String?
        switch scope {
        case .global:
            scopedDisplayKey = nil
        case let .display(displayKey):
            scopedDisplayKey = displayKey
        }
        var inactiveTabs = tabStackInactiveWindowIDsProvider?() ?? []
        if let stageInactive = tabStackInactiveWindowIDsForStageProvider?(stageID) {
            inactiveTabs.formUnion(stageInactive)
        }
        let eligibleFocusIDs = Set(targetStage.windows.filter { wid in
            guard !inactiveTabs.contains(wid) else { return false }
            if let scopedDisplayKey,
               resolvedWindowDisplayKey(
                   tracked: windowTracker.window(for: wid),
                   record: targetStage.windowRecords[wid],
                   stage: targetStage
               ) != scopedDisplayKey {
                return false
            }
            return true
        })
        let candidates = targetStage.windows.filter {
            eligibleFocusIDs.contains($0) && pendingPostStashMaterializationByWindowID[$0] != nil
        }
        let wsSnapshot: [WindowID: WindowServerSnapshotEntry] = (NSApp != nil && (windowAccessibility as? WindowAccessibility)?.usesLiveAXClient == true)
            ? Self.captureWindowServerSnapshot(forWindowIDs: candidates)
            : [:]
        let needsFollowUp = await rescuePendingPostStashWindows(
            in: targetStage,
            candidateWindowIDs: candidates,
            eligibleFocusWindowIDs: eligibleFocusIDs,
            wsSnapshot: wsSnapshot,
            expectedSeq: expectedSeq
        )
        if needsFollowUp && switchRequestSequence == expectedSeq {
            schedulePostSwitchVerificationSweep(delay: postSwitchVerificationDelay ?? .milliseconds(180))
        }
    }

    func schedulePostSwitchVerificationSweep(delay: Duration?, remainingFollowUps: Int = 4) {
        guard let delay else { return }
        let expectedSeq = switchRequestSequence
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self,
                  !Task.isCancelled,
                  self.switchRequestSequence == expectedSeq else {
                return
            }
            await self.performPostSwitchVerificationSweep(remainingFollowUps: remainingFollowUps)
        }
        resources.setPostSwitchVerificationTask(task)
    }

    /// Sweeps inactive-stage escaped windows (including late self-unhides or grace-skipped events)
    /// and rescues any `.native` active-stage window stuck corner-parked, bottom-right clamped,
    /// waiting on a pending switch-in frame restoration, or still unmaterialized after SIP stash restore.
    public func performPostSwitchVerificationSweep() async {
        await performPostSwitchVerificationSweep(remainingFollowUps: 4)
    }

    private func performPostSwitchVerificationSweep(remainingFollowUps: Int) async {
        guard isBootstrapped,
              !isSwitching,
              !isReStashingLeakedWindows,
              !desktopExposure.isExposureActive else {
            return
        }
        let expectedSeq = switchRequestSequence
        let liveAccessibility = windowAccessibility as? WindowAccessibility
        let wsSnapshot: [WindowID: WindowServerSnapshotEntry] = (NSApp != nil && liveAccessibility?.usesLiveAXClient == true)
            ? Self.captureWindowServerSnapshot()
            : [:]
        let didStashLeaks = stashLeakedInactiveWindows(matchingPID: nil, wsSnapshot: wsSnapshot)

        let activeVisible = activeVisibleWindowIDsAcrossDisplays()
        let monitors = topologyProvider.connectedMonitors()
        let monitorBounds = monitors.map(\.frame)
        let boundsOrNil: [CGRect]? = monitorBounds.isEmpty ? nil : monitorBounds
        let parker = (windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker
        var needsFollowUpSweep = didStashLeaks
        let hasMaterializationWork = hasLiveWindowServerVisibilityCheck && !pendingPostStashMaterializationByWindowID.isEmpty
        if !hasMaterializationWork && parker == nil && pendingSwitchFrameRestorationByWindowID.isEmpty && monitorBounds.isEmpty {
            if remainingFollowUps > 0 && needsFollowUpSweep && switchRequestSequence == expectedSeq {
                schedulePostSwitchVerificationSweep(delay: .milliseconds(550), remainingFollowUps: remainingFollowUps - 1)
            }
            return
        }

        var activeStagesToCheck: [Stage] = []
        var seenStageIDs = Set<StageID>()
        if let primary = activeStage, seenStageIDs.insert(primary.id).inserted {
            activeStagesToCheck.append(primary)
        }
        for sid in activeStageIDByDisplay.values where seenStageIDs.insert(sid).inserted {
            if let s = stage(for: sid) {
                activeStagesToCheck.append(s)
            }
        }

        let globalInactiveTabs = tabStackInactiveWindowIDsProvider?() ?? []
        var materializedFollowUpDelay: Duration?

        for stage in activeStagesToCheck {
            if switchRequestSequence != expectedSeq {
                return
            }
            let stageInactiveTabs = globalInactiveTabs.union(tabStackInactiveWindowIDsForStageProvider?(stage.id) ?? [])
            if hasLiveWindowServerVisibilityCheck {
                let stageEligibleIDs = Set(stage.windows.filter {
                    activeVisible.contains($0) && !stageInactiveTabs.contains($0)
                })
                let stageMaterializationCandidates = stage.windows.filter {
                    stageEligibleIDs.contains($0) && pendingPostStashMaterializationByWindowID[$0] != nil
                }
                if !stageMaterializationCandidates.isEmpty {
                    if isPostSwitchReopenInFlightForCurrentSwitch {
                        needsFollowUpSweep = true
                        materializedFollowUpDelay = postSwitchVerificationDelay ?? .milliseconds(250)
                    } else {
                        let sweepCooldown = effectivePostStashSweepReopenCooldownSeconds
                        let stageNeedsFollowUp = await rescuePendingPostStashWindows(
                            in: stage,
                            candidateWindowIDs: stageMaterializationCandidates,
                            eligibleFocusWindowIDs: stageEligibleIDs,
                            wsSnapshot: wsSnapshot,
                            expectedSeq: expectedSeq,
                            minReopenCooldown: sweepCooldown
                        )
                        if stageNeedsFollowUp {
                            needsFollowUpSweep = true
                            materializedFollowUpDelay = postSwitchVerificationDelay ?? .milliseconds(180)
                        }
                    }
                }
            }
            for wid in stage.windows where activeVisible.contains(wid) {
                if switchRequestSequence != expectedSeq {
                    return
                }
                let pending = activePendingSwitchFrameRestoration(for: wid).flatMap {
                    $0.stageID == stage.id ? $0 : nil
                }
                let shouldRestore = shouldRestoreFrameOnSwitch?(stage, wid) ?? (stage.mode == .native)
                let rawSavedFrame = stage.windowRecords[wid]?.lastKnownFrame?.cgRect ?? pending?.expectedFrame
                let liveFrame: CGRect? = wsSnapshot[wid]?.frame
                    ?? (liveAccessibility?.usesLiveAXClient == true ? LiveWindowFrameParker.liveWindowServerFrameLookup(wid) : nil)
                    ?? windowTracker.window(for: wid)?.frame
                let savedIsInvalidOrParked: Bool = {
                    guard let rawSavedFrame, rawSavedFrame.width >= 1, rawSavedFrame.height >= 1 else {
                        return true
                    }
                    return parker?.isFrameCornerParked(rawSavedFrame, in: boundsOrNil)
                        ?? LiveWindowFrameParker.isFrameCornerParked(rawSavedFrame, in: monitorBounds)
                }()
                if savedIsInvalidOrParked {
                    if let liveFrame,
                       (parker?.isFrameCornerParked(liveFrame, in: boundsOrNil)
                           ?? LiveWindowFrameParker.isFrameCornerParked(liveFrame, in: monitorBounds)),
                       let rescue = resolveOnscreenRescueTarget(
                           liveFrame: liveFrame,
                           savedFrame: rawSavedFrame,
                           parker: parker,
                           monitors: topologyProvider.connectedMonitors()
                       ),
                       let result = try? await windowAccessibility.applyFrame(rescue.frame, to: wid, animated: false),
                       result.succeeded {
                        let applied = result.appliedFrame ?? rescue.frame
                        (windowTracker as? WindowTracker)?.recordAppliedFrame(applied, for: wid, emitSnapshotEvent: false)
                        if rescue.healSavedRecord,
                           !(parker?.isFrameCornerParked(applied, in: boundsOrNil)
                               ?? LiveWindowFrameParker.isFrameCornerParked(applied, in: monitorBounds)) {
                            updateWindowFrameRecord(wid, inStageID: stage.id, frame: PersistedRect(applied))
                        }
                    }
                    if pending != nil {
                        pendingSwitchFrameRestorationByWindowID.removeValue(forKey: wid)
                    }
                    continue
                }
                guard shouldRestore, let savedFrame = rawSavedFrame else {
                    if pending != nil {
                        pendingSwitchFrameRestorationByWindowID.removeValue(forKey: wid)
                    }
                    continue
                }
                let targetFrame = pending?.expectedFrame ?? savedFrame
                guard let liveFrame else {
                    if pending != nil {
                        needsFollowUpSweep = true
                    }
                    continue
                }
                let stuckParkedOrClamped = isFrameParkedOrClamped(
                    liveFrame,
                    savedFrame: targetFrame,
                    parker: parker,
                    monitorBounds: monitorBounds
                )
                let offTargetForPending = (pending != nil)
                    && !Self.framesWithinTolerance(liveFrame, targetFrame, tolerance: 4.0)
                if stuckParkedOrClamped || offTargetForPending {
                    if let result = try? await windowAccessibility.applyFrame(targetFrame, to: wid, animated: false),
                       result.succeeded {
                        let applied = result.appliedFrame ?? targetFrame
                        (windowTracker as? WindowTracker)?.recordAppliedFrame(
                            applied,
                            for: wid,
                            emitSnapshotEvent: false
                        )
                        if Self.framesWithinTolerance(applied, targetFrame, tolerance: 4.0),
                           !isFrameParkedOrClamped(applied, savedFrame: targetFrame, parker: parker, monitorBounds: monitorBounds) {
                            if pending != nil {
                                pendingSwitchFrameRestorationByWindowID.removeValue(forKey: wid)
                            }
                        } else if pending != nil {
                            needsFollowUpSweep = true
                        }
                    } else if pending != nil {
                        needsFollowUpSweep = true
                    }
                } else if pending != nil {
                    pendingSwitchFrameRestorationByWindowID.removeValue(forKey: wid)
                }
            }
        }
        if remainingFollowUps > 0 && needsFollowUpSweep && switchRequestSequence == expectedSeq {
            schedulePostSwitchVerificationSweep(
                delay: materializedFollowUpDelay ?? .milliseconds(550),
                remainingFollowUps: remainingFollowUps - 1
            )
        }
    }

    @discardableResult
    func stashLeakedInactiveWindows(
        matchingPID targetPID: pid_t?,
        wsSnapshot: [WindowID: WindowServerSnapshotEntry]
    ) -> Bool {
        guard isBootstrapped,
              !isReStashingLeakedWindows,
              !isSwitching,
              !desktopExposure.isExposureActive else {
            return false
        }
        let activeVisible = activeVisibleWindowIDsAcrossDisplays()
        let pendingEntries = (try? stashJournal?.pendingRescueEntries()) ?? []
        let pendingByID = Dictionary(
            pendingEntries.map { ($0.windowID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let monitors = topologyProvider.connectedMonitors()
        let monitorBounds = monitors.map(\.frame)
        let parker = (windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker

        let pidOwnsActiveVisibleWindow: Bool = {
            guard let targetPID else { return false }
            return activeVisible.contains { wid in
                windowTracker.window(for: wid)?.pid == targetPID
                    || stages.contains { $0.windowRecords[wid]?.pid == targetPID }
            }
        }()

        var requests: [StashWindowRequest] = []
        var seenWIDs = Set<WindowID>()
        var focusedLeakWID: WindowID?
        var overlayPauseByPID: [pid_t: Bool] = [:]

        for stage in stages {
            for wid in stage.windows where !activeVisible.contains(wid) && seenWIDs.insert(wid).inserted {
                let tracked = windowTracker.window(for: wid)
                let record = stage.windowRecords[wid]
                let identity = buildIdentityRecord(windowID: wid, tracked: tracked, cached: record, stage: stage)
                if let targetPID, identity.pid != targetPID {
                    continue
                }
                let isPausedForOverlay: Bool
                if let cached = overlayPauseByPID[identity.pid] {
                    isPausedForOverlay = cached
                } else {
                    let active = hasActiveOrRecentOverlayWindow(forPID: identity.pid)
                        || (hasRecentUserInitiatedOpen(forPID: identity.pid) && !pidOwnsAnyActiveVisibleWindow(identity.pid))
                    overlayPauseByPID[identity.pid] = active
                    isPausedForOverlay = active
                }
                if isPausedForOverlay {
                    onConcealInactiveWindowDuringOverlaySession?(wid, identity.pid)
                    onScheduleDeferredOverlayReisolation?(identity.pid)
                    continue
                }
                if isWindowOnPinnedDisplay(tracked: tracked, record: record, monitors: monitors) {
                    continue
                }
                if let tracked, policy.isWindowSharedAcrossStages(tracked) {
                    continue
                }
                let resolvedKey = resolvedWindowDisplayKey(tracked: tracked, record: record, stage: stage)
                let activeOnDisplay = resolvedKey.flatMap { activeStageIDByDisplay[$0] } ?? activeStageID
                if stage.id == activeOnDisplay {
                    continue
                }
                guard isEligibleForVisibilityTransition(tracked: tracked, record: identity) else {
                    continue
                }

                let pendingEntry = pendingByID[wid]
                let isLeakedViaTracker = tracked.map {
                    isInactiveTrackedWindowLeakedOnScreen($0, pendingEntry: pendingEntry, wsSnapshot: wsSnapshot)
                } ?? false
                let isLeakedViaWS: Bool = {
                    guard let wsEntry = wsSnapshot[wid],
                          wsEntry.isOnscreen,
                          wsEntry.alpha >= 0.05,
                          wsEntry.frame.width >= 80,
                          wsEntry.frame.height >= 60 else {
                        return false
                    }
                    if let parker, !monitorBounds.isEmpty, parker.isFrameCornerParked(wsEntry.frame, in: monitorBounds) {
                        return false
                    }
                    return monitorBounds.isEmpty || monitorBounds.contains { $0.intersects(wsEntry.frame) }
                }()
                let isUninvitedVisiblePID: Bool = {
                    guard targetPID != nil, !pidOwnsActiveVisibleWindow else { return false }
                    if NSApp != nil,
                       identity.pid > 0,
                       let app = NSRunningApplication(processIdentifier: identity.pid),
                       !app.isTerminated {
                        return !app.isHidden
                    }
                    return tracked?.isHiddenByApp == false || pendingEntry != nil
                }()

                guard isLeakedViaTracker || isLeakedViaWS || isUninvitedVisiblePID else {
                    continue
                }
                if tracked?.isFocused == true || windowTracker.focusedWindowID == wid {
                    focusedLeakWID = wid
                }
                let displayUUID = resolveDisplayUUID(
                    for: tracked,
                    fallbackDisplayKey: resolvedKey ?? identity.displayKey ?? stage.primaryDisplayKey
                )
                let originalFrame = nonParkedPersistedFrame(pendingEntry?.originalFrame)
                    ?? nonParkedPersistedFrame(record?.lastKnownFrame)
                    ?? tracked.flatMap { nonParkedPersistedFrame(PersistedRect($0.frame)) }
                    ?? record?.lastKnownFrame
                    ?? identity.lastKnownFrame
                requests.append(
                    StashWindowRequest(
                        windowID: wid,
                        pid: identity.pid,
                        bundleIdentifier: identity.bundleIdentifier,
                        stageID: stage.id,
                        displayUUID: displayUUID,
                        originalFrame: originalFrame
                    )
                )
            }
        }

        guard !requests.isEmpty else { return false }

        isReStashingLeakedWindows = true
        defer { isReStashingLeakedWindows = false }

        var incomingVisible = activeVisible
        for req in requests {
            incomingVisible.remove(req.windowID)
        }
        syncVisibilityContext(incomingWindowIDs: incomingVisible)
        let leakStashUptime = ProcessInfo.processInfo.systemUptime
        for req in requests where req.pid > 0 {
            recentlyHiddenUptimeByPID[req.pid] = leakStashUptime
            lastOpenStageUnhideUptimeByPID.removeValue(forKey: req.pid)
        }
        let preExistingUserHiddenPIDs = computePreExistingUserHiddenPIDs(for: requests)
        if let stashResult = try? windowStash.stashWindows(requests) {
            recordPostStashMaterializations(from: stashResult.records, preExistingUserHiddenPIDs: preExistingUserHiddenPIDs)
        }

        if let focusedLeakWID {
            refocusActiveStagePrimaryWindowAfterLeakStash(excludingWindowID: focusedLeakWID)
        } else if let targetPID,
                  !pidOwnsActiveVisibleWindow,
                  let focusWID = activeStage?.focusedWindowID,
                  let focusPID = windowTracker.window(for: focusWID)?.pid ?? activeStage?.windowRecords[focusWID]?.pid,
                  focusPID != targetPID,
                  focusedLeakWID == nil {
            refocusActiveStagePrimaryWindowAfterLeakStash(excludingWindowID: nil)
        }
        return true
    }

    static func framesWithinTolerance(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= tolerance
            && abs(lhs.origin.y - rhs.origin.y) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }

    func resolveOnscreenRescueTarget(
        liveFrame: CGRect,
        savedFrame: CGRect?,
        parker: LiveWindowFrameParker?,
        monitors: [MonitorSnapshot]
    ) -> (frame: CGRect, healSavedRecord: Bool)? {
        let monitorBounds = monitors.map(\.frame)
        let boundsOrNil: [CGRect]? = monitorBounds.isEmpty ? nil : monitorBounds
        if let savedFrame, savedFrame.width >= 1, savedFrame.height >= 1 {
            let savedParked = parker?.isFrameCornerParked(savedFrame, in: boundsOrNil)
                ?? LiveWindowFrameParker.isFrameCornerParked(savedFrame, in: monitorBounds)
            if !savedParked {
                return (savedFrame, false)
            }
        }
        guard let rescued = LiveWindowFrameParker.rescuedOnscreenFrame(
            for: liveFrame,
            in: monitors.map(\.safeAreaFrame)
        ) else {
            return nil
        }
        return (rescued, true)
    }

    func isFrameParkedOrClamped(
        _ liveFrame: CGRect,
        savedFrame: CGRect,
        parker: LiveWindowFrameParker?,
        monitorBounds: [CGRect]
    ) -> Bool {
        let boundsOrNil: [CGRect]? = monitorBounds.isEmpty ? nil : monitorBounds
        let isParked = parker?.isFrameCornerParked(liveFrame, in: boundsOrNil)
            ?? LiveWindowFrameParker.isFrameCornerParked(liveFrame, in: monitorBounds)
        if isParked {
            return true
        }
        guard !monitorBounds.isEmpty else {
            return false
        }
        let isLiveClamped = parker?.isFrameClampedToBottomRightCorner(liveFrame, in: monitorBounds)
            ?? LiveWindowFrameParker.isFrameClampedToBottomRightCorner(liveFrame, in: monitorBounds)
        let isSavedClamped = parker?.isFrameClampedToBottomRightCorner(savedFrame, in: monitorBounds)
            ?? LiveWindowFrameParker.isFrameClampedToBottomRightCorner(savedFrame, in: monitorBounds)
        return isLiveClamped && !isSavedClamped
    }

    private func selectSafeOriginalFrame(_ candidates: [PersistedRect?]) -> PersistedRect? {
        let nonParked = candidates.compactMap { nonParkedPersistedFrame($0) }
        guard !nonParked.isEmpty else {
            return nil
        }
        let monitorBounds = activeNonMirroredMonitors().map(\.frame)
        if !monitorBounds.isEmpty,
           let nonClamped = nonParked.first(where: {
               !LiveWindowFrameParker.isFrameClampedToBottomRightCorner($0.cgRect, in: monitorBounds)
           }) {
            return nonClamped
        }
        return nonParked.first
    }

    func safeStashOriginalFrame(tracked: TrackedWindow?, fallback: PersistedRect?) -> PersistedRect? {
        selectSafeOriginalFrame([tracked.map { PersistedRect($0.frame) }, fallback])
    }

    func safePendingOrTrackedOriginalFrame(
        pendingOriginal: PersistedRect?,
        savedRecord: PersistedRect?,
        tracked: TrackedWindow?,
        alternateFrame: PersistedRect? = nil,
        identityFallback: PersistedRect?
    ) -> PersistedRect? {
        selectSafeOriginalFrame([
            pendingOriginal,
            savedRecord,
            tracked.map { PersistedRect($0.frame) },
            alternateFrame,
            identityFallback,
        ])
    }

    func isStageWithinPostSwitchSettle(_ stageID: StageID, window: TimeInterval = 2.5) -> Bool {
        guard let switchedAt = lastSwitchCompletedUptimeByStageID[stageID], switchedAt > 0 else {
            return false
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - switchedAt
        return elapsed >= 0 && elapsed <= window
    }

    func handleActiveOwnerFrameSettlementIfNeeded(
        tracked: TrackedWindow,
        owningStage: Stage
    ) {
        guard isBootstrapped,
              !isSwitching,
              !desktopExposure.isExposureActive,
              !tracked.isMinimized,
              !tracked.isFullscreen,
              !tracked.isHiddenByApp else {
            return
        }
        let shouldRestore = shouldRestoreFrameOnSwitch?(owningStage, tracked.windowID)
            ?? (owningStage.mode == .native)
        guard shouldRestore else { return }

        let wid = tracked.windowID
        let monitorBounds = activeNonMirroredMonitors().map(\.frame)
        let parker = (windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker
        let nowUptime = ProcessInfo.processInfo.systemUptime

        let targetExpectedFrame: CGRect?
        if let pending = activePendingSwitchFrameRestoration(for: wid),
           pending.stageID == owningStage.id {
            if Self.framesWithinTolerance(tracked.frame, pending.expectedFrame, tolerance: 4.0)
                && !isFrameParkedOrClamped(tracked.frame, savedFrame: pending.expectedFrame, parker: parker, monitorBounds: monitorBounds) {
                pendingSwitchFrameRestorationByWindowID.removeValue(forKey: wid)
                return
            }
            guard pending.repairAttemptedCount < 3 else { return }
            var updated = pending
            updated.repairAttemptedCount += 1
            pendingSwitchFrameRestorationByWindowID[wid] = updated
            targetExpectedFrame = pending.expectedFrame
        } else if isStageWithinPostSwitchSettle(owningStage.id, window: 2.5),
                  let savedFrame = owningStage.windowRecords[wid]?.lastKnownFrame?.cgRect,
                  savedFrame.width >= 1,
                  savedFrame.height >= 1,
                  !monitorBounds.isEmpty,
                  LiveWindowFrameParker.isFrameClampedToBottomRightCorner(tracked.frame, in: monitorBounds),
                  !LiveWindowFrameParker.isFrameClampedToBottomRightCorner(savedFrame, in: monitorBounds) {
            let switchedAt = lastSwitchCompletedUptimeByStageID[owningStage.id] ?? lastSwitchCompletedUptime
            pendingSwitchFrameRestorationByWindowID[wid] = PendingSwitchFrameRestoration(
                stageID: owningStage.id,
                expectedFrame: savedFrame,
                switchSequence: switchRequestSequence,
                expiresAtUptime: max(switchedAt + 4.0, nowUptime + 2.0),
                repairAttemptedCount: 1
            )
            targetExpectedFrame = savedFrame
        } else {
            return
        }

        guard let expectedFrame = targetExpectedFrame,
              expectedFrame.width >= 1,
              expectedFrame.height >= 1 else {
            return
        }
        let expectedParked = parker?.isFrameCornerParked(expectedFrame, in: monitorBounds.isEmpty ? nil : monitorBounds)
            ?? LiveWindowFrameParker.isFrameCornerParked(expectedFrame, in: monitorBounds)
        guard !expectedParked else { return }

        let expectedSeq = switchRequestSequence
        let accessibility = windowAccessibility
        let tracker = windowTracker as? WindowTracker
        let expectedStageID = owningStage.id
        Task { @MainActor [weak self] in
            guard let self,
                  self.switchRequestSequence == expectedSeq,
                  !self.isSwitching,
                  self.activeVisibleWindowIDsAcrossDisplays().contains(wid) else {
                return
            }
            guard let result = try? await accessibility.applyFrame(expectedFrame, to: wid, animated: false),
                  result.succeeded else {
                return
            }
            let applied = result.appliedFrame ?? expectedFrame
            tracker?.recordAppliedFrame(applied, for: wid, emitSnapshotEvent: false)
            let currentMonitors = self.activeNonMirroredMonitors().map(\.frame)
            let currentParker = (self.windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker
            if Self.framesWithinTolerance(applied, expectedFrame, tolerance: 4.0),
               !self.isFrameParkedOrClamped(applied, savedFrame: expectedFrame, parker: currentParker, monitorBounds: currentMonitors),
               self.pendingSwitchFrameRestorationByWindowID[wid]?.stageID == expectedStageID {
                self.pendingSwitchFrameRestorationByWindowID.removeValue(forKey: wid)
            }
        }
    }

    struct WindowServerSnapshotEntry: Sendable {
        let windowID: WindowID
        let pid: pid_t
        let frame: CGRect
        let isOnscreen: Bool
        let alpha: Double
    }

    private static func parseWindowServerSnapshotEntry(_ info: [String: Any]) -> WindowServerSnapshotEntry? {
        guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
              let number = info[kCGWindowNumber as String] as? UInt32 else {
            return nil
        }
        let pid = (info[kCGWindowOwnerPID as String] as? pid_t) ?? 0
        var rect = CGRect.zero
        if let boundsDict = info[kCGWindowBounds as String] as? NSDictionary {
            _ = CGRectMakeWithDictionaryRepresentation(boundsDict, &rect)
        }
        let isOnscreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? false
        let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
        return WindowServerSnapshotEntry(
            windowID: WindowID(number),
            pid: pid,
            frame: rect,
            isOnscreen: isOnscreen,
            alpha: alpha
        )
    }

    static func isWindowOnScreenInWindowServer(_ windowID: WindowID) -> Bool {
        guard let info = WindowServerWindowQuery.windowInfo(for: windowID) else {
            return false
        }
        return info.layer == 0
            && info.isOnscreen
            && info.alpha >= 0.05
            && info.frame.width >= 80
            && info.frame.height >= 60
    }

    nonisolated static func onscreenWindowIDs(
        from snapshot: [WindowID: WindowServerSnapshotEntry]
    ) -> Set<WindowID> {
        Set(snapshot.values.filter { $0.isOnscreen && $0.alpha >= 0.05 }.map(\.windowID))
    }

    static func captureWindowServerSnapshot(
        forWindowIDs windowIDs: some Collection<WindowID>
    ) -> [WindowID: WindowServerSnapshotEntry] {
        guard !windowIDs.isEmpty else {
            return [:]
        }
        let infos = WindowServerWindowQuery.windowInfos(for: Array(windowIDs))
        guard !infos.isEmpty else {
            return [:]
        }
        var result: [WindowID: WindowServerSnapshotEntry] = [:]
        result.reserveCapacity(infos.count)
        for (wid, info) in infos where info.layer == 0 {
            result[wid] = WindowServerSnapshotEntry(
                windowID: info.windowID,
                pid: info.pid,
                frame: info.frame,
                isOnscreen: info.isOnscreen,
                alpha: info.alpha
            )
        }
        return result
    }

    static func captureWindowServerSnapshot() -> [WindowID: WindowServerSnapshotEntry] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return [:]
        }
        var result: [WindowID: WindowServerSnapshotEntry] = [:]
        result.reserveCapacity(list.count)
        for info in list {
            guard let entry = parseWindowServerSnapshotEntry(info) else { continue }
            result[entry.windowID] = entry
        }
        return result
    }
}
