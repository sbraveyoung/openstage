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

/// Adaptive layout, splitter rebalance, Tier-3 fallback, health probes, and close-watcher orchestration for attached subwindows.
extension AppContainer {
    // MARK: - Attached Subwindow Adaptive Layout & Close Watcher

    func clearManagedSubwindowState(forStageID stageID: StageID, displayKey: String? = nil) {
        var affectedWIDs = Set<WindowID>()
        for (wid, target) in managedPaneTargetsByWindowID
        where target.stageID == stageID && (displayKey == nil || target.displayKey == displayKey) {
            affectedWIDs.insert(wid)
        }
        for (wid, record) in attachedSubwindowFallbackByWindowID
        where record.stageID == stageID && (displayKey == nil || record.displayKey == displayKey) {
            affectedWIDs.insert(wid)
        }
        if displayKey == nil, let stageWindows = stageManager.stage(for: stageID)?.windows {
            affectedWIDs.formUnion(stageWindows)
        }
        guard !affectedWIDs.isEmpty else { return }

        managedPaneTargetsByWindowID = managedPaneTargetsByWindowID.filter { _, target in
            !(target.stageID == stageID && (displayKey == nil || target.displayKey == displayKey))
        }
        attachedSubwindowFallbackByWindowID = attachedSubwindowFallbackByWindowID.filter { _, record in
            !(record.stageID == stageID && (displayKey == nil || record.displayKey == displayKey))
        }
        for wid in affectedWIDs where managedPaneTargetsByWindowID[wid] == nil && attachedSubwindowFallbackByWindowID[wid] == nil {
            completedAttachedSubwindowRebalances = completedAttachedSubwindowRebalances.filter { $0.windowID != wid }
            rebalancedAttachedSubwindowFailureCountBySignature = rebalancedAttachedSubwindowFailureCountBySignature.filter {
                $0.key.windowID != wid
            }
            _ = postSubwindowCloseRestoreUntilByWindowID.removeValue(forKey: wid)
            _ = postSubwindowCloseRestoreAttemptsByWindowID.removeValue(forKey: wid)
            _ = provenConvergedPaneSizeByWindowID.removeValue(forKey: wid)
            _ = standaloneUnderflowSnapAttemptsByWindowID.removeValue(forKey: wid)
            _ = exhaustedStandaloneUnderflowSnapByWindowID.removeValue(forKey: wid)
            _ = exhaustedStandaloneOverflowSnapByWindowID.removeValue(forKey: wid)
            _ = activeManagedPaneTransitionTokenByWindowID.removeValue(forKey: wid)
        }
        refreshIndependentManagedWindowIDsSnapshot()
        stopAttachedSubwindowCloseWatcherIfIdle()
        if managedPaneTargetsByWindowID.isEmpty && attachedSubwindowFallbackByWindowID.isEmpty {
            managedWindowDriftConvergenceTask?.cancel()
            managedWindowDriftConvergenceTask = nil
            managedWindowFollowUpProbeTask?.cancel()
            managedWindowFollowUpProbeTask = nil
        }
    }

    func refreshIndependentManagedWindowIDsSnapshot() {
        var assignedIDs = Set<WindowID>()
        for states in bentoPaneStatesByStageDisplay.values {
            for state in states.values {
                assignedIDs.formUnion(state.windowIDs)
            }
        }
        for tree in tileTreesByStageDisplay.values {
            assignedIDs.formUnion(tree.allWindowIDs)
        }
        assignedIDs.formUnion(managedPaneTargetsByWindowID.keys)

        var ids = assignedIDs
        let allTracked = windowTracker.windows
        let stageCandidatesByStage = Dictionary(
            grouping: allTracked.compactMap { win -> (StageID, (windowID: WindowID, pid: pid_t, frame: CGRect))? in
                guard let stage = stageManager.stageContaining(windowID: win.windowID) else { return nil }
                return (stage.id, (win.windowID, win.pid, win.frame))
            },
            by: \.0
        )
        for (_, entries) in stageCandidatesByStage {
            let tuples = entries.map(\.1)
            for item in tuples where !ids.contains(item.windowID) {
                if !isRightDockedAttachedSubwindow(
                    item.windowID,
                    pid: item.pid,
                    candidateFrame: item.frame,
                    sameStageCandidates: tuples,
                    alreadyAssignedIDs: assignedIDs
                ) {
                    ids.insert(item.windowID)
                }
            }
        }
        for fallback in attachedSubwindowFallbackByWindowID.values {
            ids.remove(fallback.attachedWindowID)
        }
        for sig in completedAttachedSubwindowRebalances {
            ids.remove(sig.attachedWindowID)
        }
        let snapshot = ids
        independentManagedWindowIDsLock.withLock { $0 = snapshot }
    }

    func managedIndependentWindowIDs(excluding parentWindowID: WindowID) -> Set<WindowID> {
        var ids = Set<WindowID>()
        for states in bentoPaneStatesByStageDisplay.values {
            for state in states.values {
                ids.formUnion(state.windowIDs)
            }
        }
        for tree in tileTreesByStageDisplay.values {
            ids.formUnion(tree.allWindowIDs)
        }
        ids.formUnion(managedPaneTargetsByWindowID.keys)
        ids.remove(parentWindowID)
        for fallback in attachedSubwindowFallbackByWindowID.values {
            ids.remove(fallback.attachedWindowID)
        }
        for sig in completedAttachedSubwindowRebalances {
            ids.remove(sig.attachedWindowID)
        }
        return ids
    }

    func isRightDockedAttachedSubwindow(
        _ windowID: WindowID,
        pid: pid_t,
        candidateFrame: CGRect,
        sameStageCandidates: [(windowID: WindowID, pid: pid_t, frame: CGRect)],
        alreadyAssignedIDs: Set<WindowID>
    ) -> Bool {
        if alreadyAssignedIDs.contains(windowID) {
            return false
        }
        if attachedSubwindowFallbackByWindowID.values.contains(where: {
            $0.attachedWindowID == windowID && $0.pid == pid
        }) || completedAttachedSubwindowRebalances.contains(where: {
            $0.attachedWindowID == windowID
        }) {
            return true
        }
        let liveEntries = windowServerSubwindowsProvider()
        let liveCandidateFrame = liveEntries.first(where: { $0.windowID == windowID && $0.ownerPID == pid })?.frame ?? candidateFrame
        for parent in sameStageCandidates where parent.windowID != windowID && parent.pid == pid {
            let parentFrame = liveEntries.first(where: { $0.windowID == parent.windowID && $0.ownerPID == pid })?.frame ?? parent.frame
            guard parentFrame.width > liveCandidateFrame.width + 120 else {
                continue
            }
            let entriesToCheck: [WindowServerSubwindowEntry]
            if !liveEntries.isEmpty,
               liveEntries.contains(where: { $0.windowID == windowID && $0.ownerPID == pid }) {
                entriesToCheck = liveEntries
            } else {
                entriesToCheck = [
                    WindowServerSubwindowEntry(windowID: parent.windowID, ownerPID: pid, frame: parentFrame, layer: 0, isOnScreen: true),
                    WindowServerSubwindowEntry(windowID: windowID, ownerPID: pid, frame: liveCandidateFrame, layer: 0, isOnScreen: true)
                ]
            }
            if AttachedSubwindowGeometry.detectRightDockedSubwindow(
                parentWindowID: parent.windowID,
                parentPID: pid,
                parentFrame: parentFrame,
                entries: entriesToCheck,
                excludedTopLevelWindowIDs: [parent.windowID]
            )?.entry.windowID == windowID {
                return true
            }
        }
        return false
    }

    private func attachedSubwindowSignature(
        parentWindowID: WindowID,
        attachedWindowID: WindowID,
        targetPaneFrame: CGRect
    ) -> RebalancedAttachedSubwindowSignature {
        RebalancedAttachedSubwindowSignature(
            windowID: parentWindowID,
            attachedWindowID: attachedWindowID,
            targetPaneX: Int(round(targetPaneFrame.origin.x)),
            targetPaneY: Int(round(targetPaneFrame.origin.y)),
            targetPaneWidth: Int(round(targetPaneFrame.width)),
            targetPaneHeight: Int(round(targetPaneFrame.height))
        )
    }

    private func managedPaneFrameNeedsPostCloseRestore(liveFrame: CGRect, targetPaneFrame: CGRect) -> Bool {
        abs(liveFrame.width - targetPaneFrame.width) > 12
            || abs(liveFrame.height - targetPaneFrame.height) > 12
            || abs(liveFrame.minX - targetPaneFrame.minX) > 12
            || abs(liveFrame.minY - targetPaneFrame.minY) > 12
    }

    private func isCompletedAttachedSubwindowStillDocked(
        _ sig: RebalancedAttachedSubwindowSignature,
        in entries: [WindowServerSubwindowEntry]
    ) -> Bool {
        if isManagedPaneAnimationActive(for: sig.windowID) || stageManager.isSwitching {
            return true
        }
        guard let parentEntry = entries.first(where: { $0.windowID == sig.windowID && $0.isOnScreen }) else {
            return true
        }
        if let target = managedPaneTargetsByWindowID[sig.windowID] {
            if !isStageCurrentlyActiveOnDisplay(stageID: target.stageID, displayKey: target.displayKey) {
                return true
            }
            if !entries.contains(where: { $0.windowID == sig.attachedWindowID && $0.isOnScreen }) {
                if isStageRecentlySwitchedIn(target.stageID)
                    && (isSubwindowAliveInWindowServer(sig.attachedWindowID, target.pid)
                        || isSubwindowAliveInWindowServer(sig.attachedWindowID, 0)) {
                    return true
                }
                return false
            }
        } else if !entries.contains(where: { $0.windowID == sig.attachedWindowID && $0.isOnScreen }) {
            return false
        }
        if let match = AttachedSubwindowGeometry.detectRightDockedSubwindow(
            parentWindowID: sig.windowID,
            parentPID: parentEntry.ownerPID,
            parentFrame: parentEntry.frame,
            entries: entries,
            excludedTopLevelWindowIDs: managedIndependentWindowIDs(excluding: sig.windowID)
        ), match.entry.windowID == sig.attachedWindowID {
            return true
        }
        return false
    }

    private func pruneCompletedAttachedSubwindowRebalances(using entries: [WindowServerSubwindowEntry]) {
        guard !entries.isEmpty, !completedAttachedSubwindowRebalances.isEmpty else { return }
        var kept: Set<RebalancedAttachedSubwindowSignature> = []
        var removedParentIDs: [WindowID] = []
        for sig in completedAttachedSubwindowRebalances {
            if isCompletedAttachedSubwindowStillDocked(sig, in: entries) {
                kept.insert(sig)
            } else {
                removedParentIDs.append(sig.windowID)
            }
        }
        guard !removedParentIDs.isEmpty else { return }
        completedAttachedSubwindowRebalances = kept
        OpenStageLog.layout.info(
            "Detected attached subwindow close/undock for parent window(s) \(removedParentIDs.map(\.rawValue)); scheduling post-close restore."
        )
        for parentWID in removedParentIDs {
            markPostSubwindowCloseRestoreNeeded(for: parentWID)
        }
        refreshIndependentManagedWindowIDsSnapshot()
        stopAttachedSubwindowCloseWatcherIfIdle()
    }

    func isStageCurrentlyActiveOnDisplay(stageID: StageID, displayKey: String) -> Bool {
        if let activeOnDisplay = stageManager.activeStageIDByDisplay[displayKey] {
            return activeOnDisplay == stageID
        }
        return stageManager.activeStageID == stageID
    }

    private func isStageRecentlySwitchedIn(_ stageID: StageID, within seconds: TimeInterval = 1.5) -> Bool {
        let nowUptime = ProcessInfo.processInfo.systemUptime
        if let activatedAt = lastActivatedStageUptimeByID[stageID],
           (nowUptime - activatedAt) <= seconds {
            return true
        }
        return stageID == stageManager.activeStageID
            && stageManager.lastSwitchCompletedUptime > 0
            && (nowUptime - stageManager.lastSwitchCompletedUptime) <= seconds
    }

    private func isFallbackAttachedSubwindowStillOpen(
        _ record: AttachedSubwindowFallbackRecord,
        in entries: [WindowServerSubwindowEntry]
    ) -> Bool {
        if entries.contains(where: {
            $0.windowID == record.attachedWindowID
                && ($0.ownerPID == record.pid || $0.ownerPID == record.attachedOwnerPID)
                && $0.isOnScreen
        }) {
            return true
        }
        let parentIsOnScreen = entries.contains(where: {
            $0.windowID == record.windowID && $0.ownerPID == record.pid && $0.isOnScreen
        })
        if !parentIsOnScreen || stageManager.isSwitching || isStageRecentlySwitchedIn(record.stageID) {
            return isSubwindowAliveInWindowServer(record.attachedWindowID, record.attachedOwnerPID)
                || isSubwindowAliveInWindowServer(record.attachedWindowID, 0)
        }
        return false
    }

    private func matchesExhaustedOverflowTarget(_ rectA: CGRect, _ rectB: CGRect) -> Bool {
        abs(rectA.origin.x - rectB.origin.x) <= 2
            && abs(rectA.origin.y - rectB.origin.y) <= 2
            && abs(rectA.width - rectB.width) <= 2
            && abs(rectA.height - rectB.height) <= 2
    }

    private func waitForMouseReleaseIfNeeded() async -> Bool {
        guard runtimeConfiguration.orderPanelsOnScreen,
              NSApp != nil,
              (NSEvent.pressedMouseButtons & 1) != 0 else {
            return true
        }
        for _ in 0..<16 {
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled, !isShutDown, !isActiveWindowManagementDragInProgress() else {
                return false
            }
            if (NSEvent.pressedMouseButtons & 1) == 0 {
                return true
            }
        }
        return (NSEvent.pressedMouseButtons & 1) == 0
    }

    /// Bug 3: registers managed pane targets for the newly-active tab(s) after a TabStack selection that did
    /// NOT run `retileActiveStage`, so attached-subwindow close-restore / underflow restore keep working.
    func syncManagedPaneTargetsAfterTabStackSelection(activeWindowID: WindowID) {
        guard let entry = bentoPaneStatesByStageDisplay.first(where: { key, paneMap in
            isStageCurrentlyActiveOnDisplay(stageID: key.stageID, displayKey: key.displayKey)
                && paneMap.values.contains(where: { $0.activeWindowID == activeWindowID })
        }) else {
            return
        }
        let sdKey = entry.key
        guard let stage = stageManager.stage(for: sdKey.stageID),
              let monitor = activeNonMirroredMonitors().first(where: { $0.stableKey == sdKey.displayKey }) else {
            return
        }
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: sdKey.displayKey, stageMode: stage.mode)
        guard effectiveMode != .native else { return }
        var didChange = false
        for pane in entry.value.values {
            guard let wid = pane.activeWindowID,
                  let pid = resolvePIDForTabWindow(wid), pid > 0,
                  let paneFrame = unclampedTabContentFrameByWindowID[wid]
                      ?? presetPaneTabOverlayController.contentFrame(forWindowID: wid),
                  paneFrame.width >= 1,
                  paneFrame.height >= 1 else {
                continue
            }
            managedPaneTargetsByWindowID[wid] = ManagedWindowTarget(
                windowID: wid,
                pid: pid,
                stageID: sdKey.stageID,
                displayKey: sdKey.displayKey,
                monitorSafeArea: monitor.safeAreaFrame,
                targetPaneFrame: paneFrame,
                effectiveMode: effectiveMode
            )
            didChange = true
        }
        if didChange {
            refreshIndependentManagedWindowIDsSnapshot()
        }
    }

    func syncManagedPaneTargetsAfterSplitResize(
        targets: [WindowID: CGRect],
        stageID: StageID,
        displayKey: String,
        monitorSafeArea: CGRect,
        effectiveMode: DefaultWindowMode
    ) {
        var didChange = false
        for (wid, frame) in targets where frame.width >= 1 && frame.height >= 1 {
            _ = attachedSubwindowFallbackByWindowID.removeValue(forKey: wid)
            completedAttachedSubwindowRebalances = completedAttachedSubwindowRebalances.filter { $0.windowID != wid }
            rebalancedAttachedSubwindowFailureCountBySignature = rebalancedAttachedSubwindowFailureCountBySignature.filter {
                $0.key.windowID != wid
            }
            _ = postSubwindowCloseRestoreUntilByWindowID.removeValue(forKey: wid)
            _ = postSubwindowCloseRestoreAttemptsByWindowID.removeValue(forKey: wid)
            _ = standaloneUnderflowSnapAttemptsByWindowID.removeValue(forKey: wid)
            _ = exhaustedStandaloneUnderflowSnapByWindowID.removeValue(forKey: wid)
            _ = exhaustedStandaloneOverflowSnapByWindowID.removeValue(forKey: wid)
            _ = provenConvergedPaneSizeByWindowID.removeValue(forKey: wid)
            _ = observedConstrainedFrameByWindowID.removeValue(forKey: wid)
            _ = activeManagedPaneTransitionTokenByWindowID.removeValue(forKey: wid)

            if effectiveMode == .tabbedLayout {
                unclampedTabContentFrameByWindowID[wid] = frame
            }
            if effectiveMode != .native {
                let pid = managedPaneTargetsByWindowID[wid]?.pid
                    ?? resolvePIDForTabWindow(wid)
                    ?? windowTracker.window(for: wid)?.pid
                    ?? 0
                if pid > 0 {
                    managedPaneTargetsByWindowID[wid] = ManagedWindowTarget(
                        windowID: wid,
                        pid: pid,
                        stageID: stageID,
                        displayKey: displayKey,
                        monitorSafeArea: monitorSafeArea,
                        targetPaneFrame: frame,
                        effectiveMode: effectiveMode
                    )
                }
            }
            didChange = true
        }
        if didChange {
            refreshIndependentManagedWindowIDsSnapshot()
            stopAttachedSubwindowCloseWatcherIfIdle()
        }
    }

    func isTargetCurrentlyActiveNonNative(_ target: ManagedWindowTarget) -> Bool {
        guard target.effectiveMode != .native,
              isStageCurrentlyActiveOnDisplay(stageID: target.stageID, displayKey: target.displayKey) else {
            return false
        }
        if preferencesStore.tilingAutoBSPEnabled {
            return true
        }
        let currentStageMode = stageManager.stage(for: target.stageID)?.mode
            ?? stageManager.activeStage?.mode
            ?? .native
        return windowBehaviorRules.resolvedDisplayMode(
            for: target.displayKey,
            stageMode: currentStageMode
        ) != .native
    }

    private func isFallbackRecordCurrentlyActiveNonNative(_ record: AttachedSubwindowFallbackRecord) -> Bool {
        guard isStageCurrentlyActiveOnDisplay(stageID: record.stageID, displayKey: record.displayKey) else {
            return false
        }
        if preferencesStore.tilingAutoBSPEnabled {
            return true
        }
        let currentStageMode = stageManager.stage(for: record.stageID)?.mode
            ?? stageManager.activeStage?.mode
            ?? .native
        return windowBehaviorRules.resolvedDisplayMode(
            for: record.displayKey,
            stageMode: currentStageMode
        ) != .native
    }

    func hasManagedPaneOverflow(
        for windows: [TrackedWindow],
        precomputedEntries: [WindowServerSubwindowEntry]? = nil
    ) -> Bool {
        guard !suppressAttachedSubwindowRebalance,
              !managedPaneTargetsByWindowID.isEmpty else {
            return false
        }
        let entries = precomputedEntries ?? windowServerSubwindowsProvider()
        guard !entries.isEmpty else {
            return false
        }
        for w in windows {
            guard !isManagedPaneAnimationActive(for: w.windowID),
                  !isWindowParkedOrCoveredByTabStack(w.windowID),
                  !tabStackAppHiddenWindowIDs.contains(w.windowID),
                  !isWindowMinimizedByTabStack(w.windowID),
                  let target = managedPaneTargetsByWindowID[w.windowID],
                  isTargetCurrentlyActiveNonNative(target),
                  attachedSubwindowFallbackByWindowID[w.windowID] == nil else {
                continue
            }
            let liveFrame = entries.first(where: { $0.windowID == w.windowID && $0.ownerPID == target.pid })?.frame ?? w.frame
            let overflowsTarget = liveFrame.width > target.targetPaneFrame.width + 12
                || abs(liveFrame.minX - target.targetPaneFrame.minX) > 12
            guard overflowsTarget else {
                _ = exhaustedStandaloneOverflowSnapByWindowID.removeValue(forKey: w.windowID)
                continue
            }
            if let exhaustedRect = exhaustedStandaloneOverflowSnapByWindowID[w.windowID] {
                if matchesExhaustedOverflowTarget(exhaustedRect, target.targetPaneFrame) {
                    let hasDockedSubwindow = AttachedSubwindowGeometry.detectRightDockedSubwindow(
                        parentWindowID: w.windowID,
                        parentPID: target.pid,
                        parentFrame: liveFrame,
                        entries: entries,
                        excludedTopLevelWindowIDs: managedIndependentWindowIDs(excluding: w.windowID)
                    ) != nil
                    if !hasDockedSubwindow {
                        continue
                    }
                }
                _ = exhaustedStandaloneOverflowSnapByWindowID.removeValue(forKey: w.windowID)
            }
            return true
        }
        return false
    }

    private func isTrackedWindowEligibleForManagedPaneRestore(
        _ tracked: TrackedWindow,
        precomputedNativeFullscreenIDs: Set<WindowID>? = nil
    ) -> Bool {
        guard !tracked.isMinimized
            && !tracked.isHiddenByApp
            && !tracked.isFullscreen
            && !isWindowAlphaOffscreenStashed(tracked.windowID)
            && !tabStackAppHiddenWindowIDs.contains(tracked.windowID)
            && !isWindowMinimizedByTabStack(tracked.windowID)
            && !retainedMinimizedTabWindowIDs.contains(tracked.windowID)
            && !isWindowParkedOrCoveredByTabStack(tracked.windowID)
            && !nativeFullscreenQuarantine.isQuarantined(tracked.windowID) else {
            return false
        }
        if let precomputedNativeFullscreenIDs {
            return !precomputedNativeFullscreenIDs.contains(tracked.windowID)
        }
        return !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: tracked.windowID)
    }

    private func managedPaneNeedsProvenUnderflowRestore(
        target: ManagedWindowTarget,
        liveFrame: CGRect,
        entries: [WindowServerSubwindowEntry],
        displayBounds: [CGRect],
        excludedTopLevelWindowIDs: Set<WindowID>
    ) -> Bool {
        let wid = target.windowID
        guard isTargetCurrentlyActiveNonNative(target),
              !isManagedPaneAnimationActive(for: wid),
              !tileAnimator.activeWindowIDs.contains(wid),
              attachedSubwindowFallbackByWindowID[wid] == nil,
              hasProvenConvergedPaneSize(for: wid, matching: target.targetPaneFrame.size),
              liveFrame.width >= 60,
              liveFrame.height >= 40,
              displayBounds.isEmpty || !liveWindowFrameParker.isWindowCornerParked(windowID: wid, frame: liveFrame, in: displayBounds),
              liveFrame.width < target.targetPaneFrame.width - 12
                  || liveFrame.height < target.targetPaneFrame.height - 12 else {
            return false
        }
        if let exhaustedRect = exhaustedStandaloneUnderflowSnapByWindowID[wid],
           matchesExhaustedOverflowTarget(exhaustedRect, target.targetPaneFrame) {
            return false
        }
        return AttachedSubwindowGeometry.detectRightDockedSubwindow(
            parentWindowID: wid,
            parentPID: target.pid,
            parentFrame: liveFrame,
            entries: entries,
            excludedTopLevelWindowIDs: excludedTopLevelWindowIDs
        ) == nil
    }

    func hasManagedPaneUnderflow(
        for windows: [TrackedWindow],
        precomputedEntries: [WindowServerSubwindowEntry]? = nil,
        precomputedNativeFullscreenIDs: Set<WindowID>? = nil
    ) -> Bool {
        guard !suppressAttachedSubwindowRebalance,
              !managedPaneTargetsByWindowID.isEmpty else {
            return false
        }
        let entries = precomputedEntries ?? windowServerSubwindowsProvider()
        guard !entries.isEmpty else {
            return false
        }
        let displayBounds = monitorManager.connectedMonitors().map(\.frame)
        for w in windows {
            let tracked = windowTracker.window(for: w.windowID) ?? w
            guard isTrackedWindowEligibleForManagedPaneRestore(
                tracked,
                precomputedNativeFullscreenIDs: precomputedNativeFullscreenIDs
            ),
                  let target = managedPaneTargetsByWindowID[w.windowID] else {
                continue
            }
            let excludedIDs = managedIndependentWindowIDs(excluding: w.windowID)
            let entryFrame = entries.first(where: { $0.windowID == w.windowID && $0.ownerPID == target.pid })?.frame
            if let entryFrame,
               managedPaneNeedsProvenUnderflowRestore(
                   target: target,
                   liveFrame: entryFrame,
                   entries: entries,
                   displayBounds: displayBounds,
                   excludedTopLevelWindowIDs: excludedIDs
               ) {
                return true
            }
            if entryFrame != w.frame,
               managedPaneNeedsProvenUnderflowRestore(
                   target: target,
                   liveFrame: w.frame,
                   entries: entries,
                   displayBounds: displayBounds,
                   excludedTopLevelWindowIDs: excludedIDs
               ) {
                return true
            }
        }
        return false
    }

    func evaluateManagedPaneHealthSnapshot(
        for windows: [TrackedWindow]
    ) -> (needsDriftConvergence: Bool, needsFollowUpProbes: Bool) {
        guard !suppressAttachedSubwindowRebalance,
              (!managedPaneTargetsByWindowID.isEmpty
                  || !attachedSubwindowFallbackByWindowID.isEmpty
                  || !postSubwindowCloseRestoreUntilByWindowID.isEmpty
                  || !completedAttachedSubwindowRebalances.isEmpty) else {
            return (false, false)
        }
        let entries = windowServerSubwindowsProvider()
        var candidateIDs: [WindowID] = []
        if !managedPaneTargetsByWindowID.isEmpty {
            candidateIDs.reserveCapacity(min(windows.count, managedPaneTargetsByWindowID.count))
            for w in windows where managedPaneTargetsByWindowID[w.windowID] != nil {
                let tracked = windowTracker.window(for: w.windowID) ?? w
                if !tracked.isFullscreen {
                    candidateIDs.append(w.windowID)
                }
            }
        }
        let nativeFSIDs = candidateIDs.isEmpty
            ? Set<WindowID>()
            : nativeSpaceCoordinator.nativeFullScreenWindowIDs(in: candidateIDs)
        if shouldScheduleManagedDriftConvergenceForSnapshot(
            windows,
            precomputedEntries: entries,
            precomputedNativeFullscreenIDs: nativeFSIDs
        ) {
            return (true, false)
        }
        let needsFollowUp = hasManagedPaneOverflow(for: windows, precomputedEntries: entries)
            || hasManagedPaneUnderflow(
                for: windows,
                precomputedEntries: entries,
                precomputedNativeFullscreenIDs: nativeFSIDs
            )
        return (false, needsFollowUp)
    }

    func scheduleManagedWindowFollowUpProbes(restartIfRunning: Bool = false) {
        guard !isShutDown,
              !suppressAttachedSubwindowRebalance,
              inFlightSubwindowRebalanceWindowIDs.isEmpty,
              activeManagedPaneTransitionTokenByWindowID.isEmpty,
              !windowTracker.isPausedForPermissionLoss,
              !desktopExposureMonitor.isExposureActive,
              !isDockDesktopExposureActive,
              !isActiveWindowManagementDragInProgress() else {
            return
        }
        if !restartIfRunning && managedWindowFollowUpProbeTask != nil {
            return
        }
        managedWindowFollowUpProbeTask?.cancel()
        managedWindowFollowUpProbeTask = Task { @MainActor [weak self] in
            defer {
                if let self, !Task.isCancelled {
                    self.managedWindowFollowUpProbeTask = nil
                }
            }
            let stepDelaysMs: [UInt64] = [70, 150, 260]
            for (passIndex, delayMs) in stepDelaysMs.enumerated() {
                try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
                guard let self,
                      !Task.isCancelled,
                      !self.isShutDown,
                      !self.windowTracker.isPausedForPermissionLoss,
                      !self.desktopExposureMonitor.isExposureActive,
                      !self.isDockDesktopExposureActive,
                      !self.stageManager.isSwitching,
                      !self.isAnyDisplayOrFocusedWindowInNativeFullscreen(),
                      !self.isActiveWindowManagementDragInProgress() else {
                    return
                }
                await self.performManagedWindowDriftConvergence(
                    snapOverflowWithoutSubwindowOnFinalPass: passIndex == stepDelaysMs.count - 1
                )
                guard !Task.isCancelled, !self.isShutDown else { return }
                let allTracked = self.windowTracker.windows
                let health = self.evaluateManagedPaneHealthSnapshot(for: allTracked)
                if !health.needsDriftConvergence && !health.needsFollowUpProbes {
                    break
                }
            }
        }
    }

    func checkActiveManagedWindowsForAttachedSubwindowHealth() async {
        guard !isShutDown,
              !windowTracker.isPausedForPermissionLoss,
              !desktopExposureMonitor.isExposureActive,
              !isDockDesktopExposureActive,
              !stageManager.isSwitching,
              !isAnyDisplayOrFocusedWindowInNativeFullscreen(),
              !isActiveWindowManagementDragInProgress() else {
            return
        }
        var activeStageIDs = Set(stageManager.activeStageIDByDisplay.values)
        if let activeID = stageManager.activeStageID {
            activeStageIDs.insert(activeID)
        }
        let nativeFSIDs = managedPaneTargetsByWindowID.isEmpty
            ? Set<WindowID>()
            : nativeSpaceCoordinator.nativeFullScreenWindowIDs(in: Array(managedPaneTargetsByWindowID.keys))
        for (wid, target) in managedPaneTargetsByWindowID {
            guard isTargetCurrentlyActiveNonNative(target),
                  activeStageIDs.contains(target.stageID),
                  !tabStackAppHiddenWindowIDs.contains(wid),
                  !isWindowMinimizedByTabStack(wid),
                  !retainedMinimizedTabWindowIDs.contains(wid),
                  !isWindowParkedOrCoveredByTabStack(wid),
                  !nativeFullscreenQuarantine.isQuarantined(wid),
                  !nativeFSIDs.contains(wid) else {
                continue
            }
            await windowAccessibility.healInvertedCompanionOverlaysIfNeeded(pid: target.pid, windowID: wid)
        }
        let allTracked = windowTracker.windows
        let health = evaluateManagedPaneHealthSnapshot(for: allTracked)
        if health.needsDriftConvergence {
            scheduleManagedWindowDriftConvergenceIfNeeded()
        } else if health.needsFollowUpProbes {
            scheduleManagedWindowFollowUpProbes()
        }
    }

    func shouldScheduleManagedDriftConvergence(
        forWindow window: TrackedWindow,
        precomputedEntries: [WindowServerSubwindowEntry]? = nil,
        precomputedNativeFullscreenIDs: Set<WindowID>? = nil
    ) -> Bool {
        shouldScheduleManagedDriftConvergenceForSnapshot(
            [window],
            precomputedEntries: precomputedEntries,
            precomputedNativeFullscreenIDs: precomputedNativeFullscreenIDs
        )
    }

    func shouldScheduleManagedDriftConvergenceForSnapshot(
        _ windows: [TrackedWindow],
        precomputedEntries: [WindowServerSubwindowEntry]? = nil,
        precomputedNativeFullscreenIDs: Set<WindowID>? = nil
    ) -> Bool {
        guard !suppressAttachedSubwindowRebalance,
              (!managedPaneTargetsByWindowID.isEmpty
                  || !attachedSubwindowFallbackByWindowID.isEmpty
                  || !postSubwindowCloseRestoreUntilByWindowID.isEmpty
                  || !completedAttachedSubwindowRebalances.isEmpty) else {
            return false
        }
        let entries = precomputedEntries ?? windowServerSubwindowsProvider()
        pruneCompletedAttachedSubwindowRebalances(using: entries)
        if !stageManager.isSwitching {
            for record in attachedSubwindowFallbackByWindowID.values {
                guard isFallbackRecordCurrentlyActiveNonNative(record) else {
                    continue
                }
                if !isFallbackAttachedSubwindowStillOpen(record, in: entries) {
                    return true
                }
            }
            for wid in Array(postSubwindowCloseRestoreUntilByWindowID.keys) {
                guard hasActivePostSubwindowCloseRestore(for: wid),
                      !isManagedPaneAnimationActive(for: wid),
                      let target = managedPaneTargetsByWindowID[wid],
                      isTargetCurrentlyActiveNonNative(target) else {
                    continue
                }
                let liveFrame = entries.first(where: { $0.windowID == wid && $0.ownerPID == target.pid })?.frame
                    ?? windows.first(where: { $0.windowID == wid })?.frame
                    ?? windowTracker.window(for: wid)?.frame
                guard let liveFrame else { continue }
                let hasDockedSubwindow = AttachedSubwindowGeometry.detectRightDockedSubwindow(
                    parentWindowID: wid,
                    parentPID: target.pid,
                    parentFrame: liveFrame,
                    entries: entries,
                    excludedTopLevelWindowIDs: managedIndependentWindowIDs(excluding: wid)
                ) != nil
                if !hasDockedSubwindow && managedPaneFrameNeedsPostCloseRestore(
                    liveFrame: liveFrame,
                    targetPaneFrame: target.targetPaneFrame
                ) {
                    return true
                }
            }
        }
        guard !entries.isEmpty, !managedPaneTargetsByWindowID.isEmpty else {
            return false
        }
        let displayBounds = monitorManager.connectedMonitors().map(\.frame)
        for w in windows {
            guard !isManagedPaneAnimationActive(for: w.windowID),
                  let target = managedPaneTargetsByWindowID[w.windowID],
                  isTargetCurrentlyActiveNonNative(target) else {
                continue
            }
            let excludedIDs = managedIndependentWindowIDs(excluding: w.windowID)
            let entryFrame = entries.first(where: { $0.windowID == w.windowID && $0.ownerPID == target.pid })?.frame
            let liveFrame = entryFrame ?? w.frame
            if let match = AttachedSubwindowGeometry.detectRightDockedSubwindow(
                parentWindowID: w.windowID,
                parentPID: target.pid,
                parentFrame: liveFrame,
                entries: entries,
                excludedTopLevelWindowIDs: excludedIDs
            ) {
                let sig = attachedSubwindowSignature(
                    parentWindowID: w.windowID,
                    attachedWindowID: match.entry.windowID,
                    targetPaneFrame: target.targetPaneFrame
                )
                let parentOverflowsTarget = liveFrame.width > target.targetPaneFrame.width + 12
                    || abs(liveFrame.minX - target.targetPaneFrame.minX) > 12
                if !(!parentOverflowsTarget && completedAttachedSubwindowRebalances.contains(sig)),
                   AttachedSubwindowGeometry.needsRebalanceOrFallback(
                       parentFrame: liveFrame,
                       targetPaneFrame: target.targetPaneFrame,
                       match: match
                   ) {
                    return true
                }
            } else if !stageManager.isSwitching {
                let tracked = windowTracker.window(for: w.windowID) ?? w
                guard isTrackedWindowEligibleForManagedPaneRestore(
                    tracked,
                    precomputedNativeFullscreenIDs: precomputedNativeFullscreenIDs
                ) else {
                    continue
                }
                if let entryFrame,
                   managedPaneNeedsProvenUnderflowRestore(
                       target: target,
                       liveFrame: entryFrame,
                       entries: entries,
                       displayBounds: displayBounds,
                       excludedTopLevelWindowIDs: excludedIDs
                   ) {
                    return true
                }
                if entryFrame != w.frame,
                   managedPaneNeedsProvenUnderflowRestore(
                       target: target,
                       liveFrame: w.frame,
                       entries: entries,
                       displayBounds: displayBounds,
                       excludedTopLevelWindowIDs: excludedIDs
                   ) {
                    return true
                }
            }
        }
        return false
    }

    func updateManagedTargetsAndApplyFallbacks(
        retiledManagedTargets: [WindowID: ManagedWindowTarget],
        retiledDisplayKeys: Set<String>,
        trackedByID: [WindowID: TrackedWindow],
        targetFrames: inout [WindowID: CGRect]
    ) -> [WindowID] {
        managedPaneTargetsByWindowID = managedPaneTargetsByWindowID.filter { wid, existing in
            guard trackedByID[wid] != nil else { return false }
            if retiledManagedTargets[wid] != nil {
                return false
            }
            guard retiledDisplayKeys.contains(existing.displayKey) else {
                return true
            }
            if isStageCurrentlyActiveOnDisplay(stageID: existing.stageID, displayKey: existing.displayKey) {
                return false
            }
            guard let stage = stageManager.stage(for: existing.stageID),
                  stage.windows.contains(wid) else {
                return false
            }
            return windowBehaviorRules.resolvedDisplayMode(for: existing.displayKey, stageMode: stage.mode) != .native
        }
        for (wid, target) in retiledManagedTargets {
            managedPaneTargetsByWindowID[wid] = target
        }

        for wid in Array(attachedSubwindowFallbackByWindowID.keys) where trackedByID[wid] == nil {
            _ = attachedSubwindowFallbackByWindowID.removeValue(forKey: wid)
        }

        defer { refreshIndependentManagedWindowIDsSnapshot() }

        guard !attachedSubwindowFallbackByWindowID.isEmpty else {
            stopAttachedSubwindowCloseWatcherIfIdle()
            return []
        }

        let entries = windowServerSubwindowsProvider()
        var preservedIDs: [WindowID] = []
        for (wid, record) in attachedSubwindowFallbackByWindowID {
            if !isStageCurrentlyActiveOnDisplay(stageID: record.stageID, displayKey: record.displayKey),
               let stage = stageManager.stage(for: record.stageID),
               stage.windows.contains(wid),
               windowBehaviorRules.resolvedDisplayMode(for: record.displayKey, stageMode: stage.mode) != .native,
               retiledManagedTargets[wid] == nil {
                continue
            }
            guard let currentTarget = retiledManagedTargets[wid],
                  currentTarget.stageID == record.stageID,
                  currentTarget.displayKey == record.displayKey,
                  abs(currentTarget.targetPaneFrame.origin.x - record.targetPaneFrame.origin.x) <= 2.0,
                  abs(currentTarget.targetPaneFrame.origin.y - record.targetPaneFrame.origin.y) <= 2.0,
                  abs(currentTarget.targetPaneFrame.width - record.targetPaneFrame.width) <= 2.0,
                  abs(currentTarget.targetPaneFrame.height - record.targetPaneFrame.height) <= 2.0,
                  isFallbackAttachedSubwindowStillOpen(record, in: entries) else {
                _ = attachedSubwindowFallbackByWindowID.removeValue(forKey: wid)
                continue
            }
            targetFrames[wid] = record.fallbackFrame
            preservedIDs.append(wid)
        }
        stopAttachedSubwindowCloseWatcherIfIdle()
        return preservedIDs
    }

    func preserveActiveAttachedSubwindowFallbacks(in targetFrames: inout [WindowID: CGRect]) -> [WindowID] {
        guard !attachedSubwindowFallbackByWindowID.isEmpty else { return [] }
        let entries = windowServerSubwindowsProvider()
        var preservedIDs: [WindowID] = []
        for (wid, record) in attachedSubwindowFallbackByWindowID where targetFrames[wid] != nil {
            guard isFallbackAttachedSubwindowStillOpen(record, in: entries) else {
                _ = attachedSubwindowFallbackByWindowID.removeValue(forKey: wid)
                continue
            }
            targetFrames[wid] = record.fallbackFrame
            preservedIDs.append(wid)
        }
        return preservedIDs
    }

    func scheduleManagedWindowDriftConvergenceIfNeeded(immediate: Bool = false) {
        guard !isShutDown,
              !windowTracker.isPausedForPermissionLoss,
              !desktopExposureMonitor.isExposureActive,
              !isDockDesktopExposureActive,
              !isActiveWindowManagementDragInProgress() else {
            return
        }
        if suppressAttachedSubwindowRebalance
            || !inFlightSubwindowRebalanceWindowIDs.isEmpty
            || !activeManagedPaneTransitionTokenByWindowID.isEmpty
            || isPerformingManagedWindowDriftConvergence {
            hasPendingPostConvergenceRecheck = true
            return
        }
        managedWindowDriftConvergenceTask?.cancel()
        let debounceNs = immediate ? 0 : driftConvergenceDebounceNanoseconds
        managedWindowDriftConvergenceTask = Task { @MainActor [weak self] in
            defer {
                if let self, !Task.isCancelled {
                    self.managedWindowDriftConvergenceTask = nil
                }
            }
            guard let self else { return }
            if debounceNs > 0 {
                try? await Task.sleep(nanoseconds: debounceNs)
            }
            guard !Task.isCancelled, !self.isShutDown else { return }
            await self.performManagedWindowDriftConvergence()
        }
    }

    func healManagedTargetsWithAttachedSubwindowsIfNeeded(
        targets: [ManagedWindowTarget],
        suppressAnimation: Bool = false
    ) async {
        guard !targets.isEmpty,
              !isShutDown,
              !suppressAttachedSubwindowRebalance,
              !windowTracker.isPausedForPermissionLoss,
              !desktopExposureMonitor.isExposureActive,
              !isDockDesktopExposureActive,
              !isAnyDisplayOrFocusedWindowInNativeFullscreen(),
              !isActiveWindowManagementDragInProgress() else {
            return
        }
        let entries = windowServerSubwindowsProvider()
        guard !entries.isEmpty else { return }
        pruneCompletedAttachedSubwindowRebalances(using: entries)
        for target in targets {
            let wid = target.windowID
            guard !isManagedPaneAnimationActive(for: wid),
                  !nativeFullscreenQuarantine.isQuarantined(wid),
                  !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: wid) else {
                continue
            }
            let liveFrame = entries.first(where: { $0.windowID == wid && $0.ownerPID == target.pid })?.frame
                ?? windowTracker.window(for: wid)?.frame
                ?? target.targetPaneFrame
            if let existingFallback = attachedSubwindowFallbackByWindowID[wid] {
                if isFallbackAttachedSubwindowStillOpen(existingFallback, in: entries) {
                    if abs(liveFrame.width - existingFallback.fallbackFrame.width) > 8
                        || abs(liveFrame.minX - existingFallback.fallbackFrame.minX) > 8 {
                        guard await waitForMouseReleaseIfNeeded() else { return }
                        _ = try? await windowAccessibility.applyFrame(
                            existingFallback.fallbackFrame,
                            to: wid,
                            pid: target.pid,
                            animated: false
                        )
                        lastRequestedFrameByWindowID[wid] = existingFallback.fallbackFrame
                        lastObservedWindowFrameByID[wid] = existingFallback.fallbackFrame
                    }
                    continue
                }
                _ = attachedSubwindowFallbackByWindowID.removeValue(forKey: wid)
            }
            guard let match = AttachedSubwindowGeometry.detectRightDockedSubwindow(
                parentWindowID: wid,
                parentPID: target.pid,
                parentFrame: liveFrame,
                entries: entries,
                excludedTopLevelWindowIDs: managedIndependentWindowIDs(excluding: wid)
            ) else {
                continue
            }
            let sig = attachedSubwindowSignature(
                parentWindowID: wid,
                attachedWindowID: match.entry.windowID,
                targetPaneFrame: target.targetPaneFrame
            )
            let parentOverflowsTarget = liveFrame.width > target.targetPaneFrame.width + 12
                || abs(liveFrame.minX - target.targetPaneFrame.minX) > 12
            if !parentOverflowsTarget && completedAttachedSubwindowRebalances.contains(sig) {
                continue
            }
            guard AttachedSubwindowGeometry.needsRebalanceOrFallback(
                parentFrame: liveFrame,
                targetPaneFrame: target.targetPaneFrame,
                match: match
            ) else {
                rebalancedAttachedSubwindowFailureCountBySignature.removeValue(forKey: sig)
                if !parentOverflowsTarget {
                    recordBalancedAttachedSubwindowConvergenceIfNeeded(
                        windowID: wid,
                        liveFrame: liveFrame,
                        targetPaneFrame: target.targetPaneFrame
                    )
                    if completedAttachedSubwindowRebalances.insert(sig).inserted {
                        refreshIndependentManagedWindowIDsSnapshot()
                    }
                    ensureAttachedSubwindowCloseWatcherRunning()
                }
                continue
            }
            guard await waitForMouseReleaseIfNeeded() else { return }
            await executeAttachedSubwindowRebalanceOrFallback(
                target: target,
                currentParentFrame: liveFrame,
                initialMatch: match,
                suppressAnimation: suppressAnimation
            )
        }
    }

    /// Bug 3: an attached subwindow that opened already balanced inside the pane proves the parent fills
    /// the pane, so record it to enable underflow restore when WeChat shrinks the parent on close.
    private func recordBalancedAttachedSubwindowConvergenceIfNeeded(
        windowID: WindowID,
        liveFrame: CGRect,
        targetPaneFrame: CGRect
    ) {
        guard abs(liveFrame.width - targetPaneFrame.width) <= 12,
              abs(liveFrame.height - targetPaneFrame.height) <= 12 else {
            return
        }
        provenConvergedPaneSizeByWindowID[windowID] = targetPaneFrame.size
    }

    private func readPostConvergenceFrame(
        windowID: WindowID,
        pid: pid_t,
        entries: [WindowServerSubwindowEntry],
        fallbackFrame: CGRect
    ) async -> CGRect {
        if let axFrame = (try? await windowAccessibility.readWindowSnapshot(windowID: windowID, pid: pid))?.frame {
            return axFrame
        }
        if let entryFrame = entries.first(where: { $0.windowID == windowID && $0.ownerPID == pid })?.frame {
            return entryFrame
        }
        return windowTracker.window(for: windowID)?.frame ?? fallbackFrame
    }

    func performManagedWindowDriftConvergence(snapOverflowWithoutSubwindowOnFinalPass: Bool = false) async {
        guard !isShutDown,
              !isPerformingManagedWindowDriftConvergence,
              !suppressAttachedSubwindowRebalance,
              !windowTracker.isPausedForPermissionLoss,
              !desktopExposureMonitor.isExposureActive,
              !isDockDesktopExposureActive,
              !stageManager.isSwitching,
              !isAnyDisplayOrFocusedWindowInNativeFullscreen(),
              !isActiveWindowManagementDragInProgress() else {
            return
        }
        isPerformingManagedWindowDriftConvergence = true
        hasPendingPostConvergenceRecheck = false
        defer {
            isPerformingManagedWindowDriftConvergence = false
            if hasPendingPostConvergenceRecheck && !isShutDown {
                hasPendingPostConvergenceRecheck = false
                scheduleManagedWindowDriftConvergenceIfNeeded(immediate: false)
            }
        }

        let monitors = activeNonMirroredMonitors()
        guard !monitors.isEmpty, let activeStage = stageManager.activeStage else { return }
        let trackedByID = Dictionary(
            windowTracker.windows.map { ($0.windowID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let activeDisplayModes = Dictionary(
            monitors.map { mon -> (String, (stageID: StageID, mode: DefaultWindowMode)) in
                let st = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? activeStage
                let eff = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: st.mode)
                return (mon.stableKey, (st.id, eff))
            },
            uniquingKeysWith: { first, _ in first }
        )

        var entries = windowServerSubwindowsProvider()
        pruneCompletedAttachedSubwindowRebalances(using: entries)

        // 1. Check active fallback records for close auto-restore or invalidation.
        var didRestoreAnyFallback = false
        for (wid, record) in attachedSubwindowFallbackByWindowID {
            guard let tracked = trackedByID[wid],
                  !tracked.isMinimized,
                  !tracked.isFullscreen,
                  let monState = activeDisplayModes[record.displayKey],
                  monState.stageID == record.stageID,
                  monState.mode != .native else {
                if trackedByID[wid] == nil || activeDisplayModes[record.displayKey]?.mode == .native {
                    _ = attachedSubwindowFallbackByWindowID.removeValue(forKey: wid)
                }
                continue
            }
            let stillOpen = isFallbackAttachedSubwindowStillOpen(record, in: entries)
            if !stillOpen {
                guard await waitForMouseReleaseIfNeeded() else { return }
                let startFrame = entries.first(where: { $0.windowID == wid && $0.ownerPID == record.pid })?.frame ?? tracked.frame
                _ = attachedSubwindowFallbackByWindowID.removeValue(forKey: wid)
                rebalancedAttachedSubwindowFailureCountBySignature = rebalancedAttachedSubwindowFailureCountBySignature.filter {
                    $0.key.windowID != wid || $0.key.attachedWindowID != record.attachedWindowID
                }
                let fallbackRestoreOutcome = await applyManagedPaneTransition(
                    windowID: wid,
                    pid: record.pid,
                    from: startFrame,
                    to: record.targetPaneFrame,
                    bundleIdentifier: tracked.bundleIdentifier,
                    expectedStageID: record.stageID,
                    expectedDisplayKey: record.displayKey,
                    resetDriftAttempts: true,
                    manageInFlightGuard: true,
                    requireActiveNonNativeTarget: false,
                    recordResizeOutcome: true,
                    suppressAnimation: isInStageSwitchSettleWindow
                )
                if fallbackRestoreOutcome.wasPreempted {
                    return
                }
                didRestoreAnyFallback = true
            }
        }
        stopAttachedSubwindowCloseWatcherIfIdle()
        if didRestoreAnyFallback {
            await windowTracker.refreshAll()
            entries = windowServerSubwindowsProvider()
            pruneCompletedAttachedSubwindowRebalances(using: entries)
        }

        // 2. Collect visible, non-native, active-pane targets and check attached subwindows.
        var visibleTargets: [ManagedWindowTarget] = []
        for (wid, target) in managedPaneTargetsByWindowID {
            guard target.effectiveMode != .native,
                  let monState = activeDisplayModes[target.displayKey],
                  monState.stageID == target.stageID,
                  monState.mode != .native,
                  let tracked = trackedByID[wid],
                  !tracked.isMinimized,
                  !tracked.isHiddenByApp,
                  !tracked.isFullscreen,
                  !tabStackAppHiddenWindowIDs.contains(wid),
                  !isWindowMinimizedByTabStack(wid),
                  !retainedMinimizedTabWindowIDs.contains(wid),
                  !isWindowParkedOrCoveredByTabStack(wid),
                  !nativeFullscreenQuarantine.isQuarantined(wid),
                  !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: wid),
                  attachedSubwindowFallbackByWindowID[wid] == nil,
                  !isManagedPaneAnimationActive(for: wid) else {
                continue
            }
            visibleTargets.append(target)
        }

        let displayBounds = monitors.map(\.frame)
        if !entries.isEmpty {
            for target in visibleTargets {
                let wid = target.windowID
                guard !isActiveWindowManagementDragInProgress(),
                      let tracked = windowTracker.window(for: wid) ?? trackedByID[wid] else {
                    return
                }
                let trackedFrame = tracked.frame
                let entryFrame = entries.first(where: { $0.windowID == wid && $0.ownerPID == target.pid })?.frame
                let liveFrame: CGRect
                if let entryFrame {
                    let entryNearTarget = abs(entryFrame.width - target.targetPaneFrame.width) <= 4
                        && abs(entryFrame.height - target.targetPaneFrame.height) <= 4
                        && abs(entryFrame.minX - target.targetPaneFrame.minX) <= 4
                    let trackedDiffersFromTarget = abs(trackedFrame.width - target.targetPaneFrame.width) > 12
                        || abs(trackedFrame.height - target.targetPaneFrame.height) > 12
                        || abs(trackedFrame.minX - target.targetPaneFrame.minX) > 12
                    if entryNearTarget && trackedDiffersFromTarget,
                       let axFrame = (try? await windowAccessibility.readWindowSnapshot(windowID: wid, pid: target.pid))?.frame,
                       (abs(axFrame.width - target.targetPaneFrame.width) > 12
                           || abs(axFrame.height - target.targetPaneFrame.height) > 12
                           || abs(axFrame.minX - target.targetPaneFrame.minX) > 12) {
                        liveFrame = axFrame
                    } else {
                        liveFrame = entryFrame
                    }
                } else if let axFrame = (try? await windowAccessibility.readWindowSnapshot(windowID: wid, pid: target.pid))?.frame {
                    liveFrame = axFrame
                } else {
                    liveFrame = trackedFrame
                }
                let excludedIDs = managedIndependentWindowIDs(excluding: wid)
                if let match = AttachedSubwindowGeometry.detectRightDockedSubwindow(
                    parentWindowID: wid,
                    parentPID: target.pid,
                    parentFrame: liveFrame,
                    entries: entries,
                    excludedTopLevelWindowIDs: excludedIDs
                ) {
                    _ = exhaustedStandaloneOverflowSnapByWindowID.removeValue(forKey: wid)
                    _ = standaloneUnderflowSnapAttemptsByWindowID.removeValue(forKey: wid)
                    _ = exhaustedStandaloneUnderflowSnapByWindowID.removeValue(forKey: wid)
                    _ = postSubwindowCloseRestoreUntilByWindowID.removeValue(forKey: wid)
                    _ = postSubwindowCloseRestoreAttemptsByWindowID.removeValue(forKey: wid)
                    let sig = attachedSubwindowSignature(
                        parentWindowID: wid,
                        attachedWindowID: match.entry.windowID,
                        targetPaneFrame: target.targetPaneFrame
                    )
                    let parentOverflowsTarget = liveFrame.width > target.targetPaneFrame.width + 12
                        || abs(liveFrame.minX - target.targetPaneFrame.minX) > 12
                    if !parentOverflowsTarget && completedAttachedSubwindowRebalances.contains(sig) {
                        continue
                    }
                    guard AttachedSubwindowGeometry.needsRebalanceOrFallback(
                        parentFrame: liveFrame,
                        targetPaneFrame: target.targetPaneFrame,
                        match: match
                    ) else {
                        rebalancedAttachedSubwindowFailureCountBySignature.removeValue(forKey: sig)
                        if !parentOverflowsTarget {
                            recordBalancedAttachedSubwindowConvergenceIfNeeded(
                                windowID: wid,
                                liveFrame: liveFrame,
                                targetPaneFrame: target.targetPaneFrame
                            )
                            if completedAttachedSubwindowRebalances.insert(sig).inserted {
                                refreshIndependentManagedWindowIDsSnapshot()
                            }
                            ensureAttachedSubwindowCloseWatcherRunning()
                        }
                        continue
                    }
                    guard await waitForMouseReleaseIfNeeded() else { return }
                    await executeAttachedSubwindowRebalanceOrFallback(
                        target: target,
                        currentParentFrame: liveFrame,
                        initialMatch: match
                    )
                    entries = windowServerSubwindowsProvider()
                    pruneCompletedAttachedSubwindowRebalances(using: entries)
                } else if hasActivePostSubwindowCloseRestore(for: wid) {
                    guard managedPaneFrameNeedsPostCloseRestore(
                        liveFrame: liveFrame,
                        targetPaneFrame: target.targetPaneFrame
                    ) else {
                        continue
                    }
                    if !(await waitForMouseReleaseIfNeeded()) {
                        if !isShutDown && postSubwindowCloseRestoreUntilByWindowID[wid] != nil {
                            postSubwindowCloseRestoreUntilByWindowID[wid] = ProcessInfo.processInfo.systemUptime + 1.5
                            scheduleManagedWindowFollowUpProbes(restartIfRunning: true)
                        }
                        return
                    }
                    _ = lastRequestedFrameByWindowID.removeValue(forKey: wid)
                    _ = observedConstrainedFrameByWindowID.removeValue(forKey: wid)
                    let closeRestoreOutcome = await applyManagedPaneTransition(
                        windowID: wid,
                        pid: target.pid,
                        from: liveFrame,
                        to: target.targetPaneFrame,
                        bundleIdentifier: tracked.bundleIdentifier,
                        expectedStageID: target.stageID,
                        expectedDisplayKey: target.displayKey,
                        resetDriftAttempts: true,
                        manageInFlightGuard: true,
                        requireActiveNonNativeTarget: true,
                        recordResizeOutcome: false,
                        suppressAnimation: isInStageSwitchSettleWindow
                    )
                    if closeRestoreOutcome.wasPreempted {
                        return
                    }
                    await windowTracker.refresh(pid: target.pid)
                    entries = windowServerSubwindowsProvider()
                    let postFrame = await readPostConvergenceFrame(
                        windowID: wid,
                        pid: target.pid,
                        entries: entries,
                        fallbackFrame: target.targetPaneFrame
                    )
                    if managedPaneFrameNeedsPostCloseRestore(
                        liveFrame: postFrame,
                        targetPaneFrame: target.targetPaneFrame
                    ) {
                        let attempts = (postSubwindowCloseRestoreAttemptsByWindowID[wid] ?? 0) + 1
                        postSubwindowCloseRestoreAttemptsByWindowID[wid] = attempts
                        if attempts >= 3 {
                            _ = postSubwindowCloseRestoreUntilByWindowID.removeValue(forKey: wid)
                            _ = postSubwindowCloseRestoreAttemptsByWindowID.removeValue(forKey: wid)
                            if postFrame.width > target.targetPaneFrame.width + 12
                                || abs(postFrame.minX - target.targetPaneFrame.minX) > 12 {
                                exhaustedStandaloneOverflowSnapByWindowID[wid] = target.targetPaneFrame
                            } else if postFrame.width < target.targetPaneFrame.width - 12
                                || postFrame.height < target.targetPaneFrame.height - 12 {
                                _ = provenConvergedPaneSizeByWindowID.removeValue(forKey: wid)
                                exhaustedStandaloneUnderflowSnapByWindowID[wid] = target.targetPaneFrame
                                _ = recordObservedWindowFrameAfterResize(
                                    windowID: wid,
                                    requestedFrame: target.targetPaneFrame,
                                    actualFrame: postFrame,
                                    bundleIdentifier: tracked.bundleIdentifier,
                                    fromDirectAXWrite: true
                                )
                            }
                            driftRepairScheduler.recordExpectedFrames([wid: postFrame], resetUnchangedAttempts: false)
                            driftRepairScheduler.exhaustAttempts(for: wid)
                        } else {
                            scheduleManagedWindowFollowUpProbes()
                        }
                    } else {
                        _ = postSubwindowCloseRestoreAttemptsByWindowID.removeValue(forKey: wid)
                        provenConvergedPaneSizeByWindowID[wid] = target.targetPaneFrame.size
                        _ = standaloneUnderflowSnapAttemptsByWindowID.removeValue(forKey: wid)
                        _ = exhaustedStandaloneUnderflowSnapByWindowID.removeValue(forKey: wid)
                        OpenStageLog.layout.info(
                            "Restored managed pane window \(wid.rawValue) after attached subwindow close to \(Int(target.targetPaneFrame.width))x\(Int(target.targetPaneFrame.height))."
                        )
                    }
                } else if managedPaneNeedsProvenUnderflowRestore(
                    target: target,
                    liveFrame: liveFrame,
                    entries: entries,
                    displayBounds: displayBounds,
                    excludedTopLevelWindowIDs: excludedIDs
                ) {
                    guard await waitForMouseReleaseIfNeeded() else {
                        scheduleManagedWindowFollowUpProbes(restartIfRunning: true)
                        return
                    }
                    _ = lastRequestedFrameByWindowID.removeValue(forKey: wid)
                    _ = observedConstrainedFrameByWindowID.removeValue(forKey: wid)
                    let underflowOutcome = await applyManagedPaneTransition(
                        windowID: wid,
                        pid: target.pid,
                        from: liveFrame,
                        to: target.targetPaneFrame,
                        bundleIdentifier: tracked.bundleIdentifier,
                        expectedStageID: target.stageID,
                        expectedDisplayKey: target.displayKey,
                        resetDriftAttempts: true,
                        manageInFlightGuard: true,
                        requireActiveNonNativeTarget: true,
                        recordResizeOutcome: false,
                        suppressAnimation: isInStageSwitchSettleWindow
                    )
                    if underflowOutcome.wasPreempted {
                        return
                    }
                    await windowTracker.refresh(pid: target.pid)
                    entries = windowServerSubwindowsProvider()
                    let postFrame = await readPostConvergenceFrame(
                        windowID: wid,
                        pid: target.pid,
                        entries: entries,
                        fallbackFrame: target.targetPaneFrame
                    )
                    if postFrame.width < target.targetPaneFrame.width - 12
                        || postFrame.height < target.targetPaneFrame.height - 12 {
                        let attempts = (standaloneUnderflowSnapAttemptsByWindowID[wid] ?? 0) + 1
                        standaloneUnderflowSnapAttemptsByWindowID[wid] = attempts
                        if attempts >= 2 {
                            _ = provenConvergedPaneSizeByWindowID.removeValue(forKey: wid)
                            _ = standaloneUnderflowSnapAttemptsByWindowID.removeValue(forKey: wid)
                            exhaustedStandaloneUnderflowSnapByWindowID[wid] = target.targetPaneFrame
                            _ = recordObservedWindowFrameAfterResize(
                                windowID: wid,
                                requestedFrame: target.targetPaneFrame,
                                actualFrame: postFrame,
                                bundleIdentifier: tracked.bundleIdentifier,
                                fromDirectAXWrite: true
                            )
                            driftRepairScheduler.recordExpectedFrames([wid: postFrame], resetUnchangedAttempts: false)
                            driftRepairScheduler.exhaustAttempts(for: wid)
                        } else {
                            scheduleManagedWindowFollowUpProbes()
                        }
                    } else {
                        provenConvergedPaneSizeByWindowID[wid] = target.targetPaneFrame.size
                        _ = standaloneUnderflowSnapAttemptsByWindowID.removeValue(forKey: wid)
                        _ = exhaustedStandaloneUnderflowSnapByWindowID.removeValue(forKey: wid)
                        OpenStageLog.layout.info(
                            "Restored shrunk managed pane window \(wid.rawValue) from \(Int(liveFrame.width))x\(Int(liveFrame.height)) to \(Int(target.targetPaneFrame.width))x\(Int(target.targetPaneFrame.height))."
                        )
                    }
                } else if snapOverflowWithoutSubwindowOnFinalPass {
                    let parentOverflowsTarget = liveFrame.width > target.targetPaneFrame.width + 12
                        || abs(liveFrame.minX - target.targetPaneFrame.minX) > 12
                    guard parentOverflowsTarget else {
                        _ = exhaustedStandaloneOverflowSnapByWindowID.removeValue(forKey: wid)
                        continue
                    }
                    if let exhaustedRect = exhaustedStandaloneOverflowSnapByWindowID[wid],
                       matchesExhaustedOverflowTarget(exhaustedRect, target.targetPaneFrame) {
                        continue
                    }
                    guard await waitForMouseReleaseIfNeeded() else { return }
                    _ = lastRequestedFrameByWindowID.removeValue(forKey: wid)
                    let overflowOutcome = await applyManagedPaneTransition(
                        windowID: wid,
                        pid: target.pid,
                        from: liveFrame,
                        to: target.targetPaneFrame,
                        bundleIdentifier: tracked.bundleIdentifier,
                        expectedStageID: target.stageID,
                        expectedDisplayKey: target.displayKey,
                        resetDriftAttempts: false,
                        manageInFlightGuard: true,
                        requireActiveNonNativeTarget: true,
                        recordResizeOutcome: true,
                        suppressAnimation: isInStageSwitchSettleWindow
                    )
                    if overflowOutcome.wasPreempted {
                        return
                    }
                    await windowTracker.refresh(pid: target.pid)
                    entries = windowServerSubwindowsProvider()
                    let postFrame = await readPostConvergenceFrame(
                        windowID: wid,
                        pid: target.pid,
                        entries: entries,
                        fallbackFrame: target.targetPaneFrame
                    )
                    if postFrame.width > target.targetPaneFrame.width + 12
                        || abs(postFrame.minX - target.targetPaneFrame.minX) > 12 {
                        exhaustedStandaloneOverflowSnapByWindowID[wid] = target.targetPaneFrame
                        driftRepairScheduler.recordExpectedFrames([wid: postFrame], resetUnchangedAttempts: false)
                        driftRepairScheduler.exhaustAttempts(for: wid)
                    } else {
                        _ = exhaustedStandaloneOverflowSnapByWindowID.removeValue(forKey: wid)
                    }
                }
            }
        }
    }

    private func dragSplitterHandleIfEffective(
        targetPID: pid_t,
        parentWindowID: WindowID,
        parentFrame: CGRect,
        initialMatch: AttachedRightSubwindowMatch,
        desiredLeadingWidth: CGFloat,
        excludedTopLevelIDs: Set<WindowID>
    ) async -> AttachedRightSubwindowMatch? {
        let probeOffsets: [CGFloat] = [-2, -4, -1]
        for offset in probeOffsets {
            guard !Task.isCancelled, !isShutDown, !isActiveWindowManagementDragInProgress() else {
                return nil
            }
            let candidateFromX = initialMatch.leadingWidth + offset
            let sent = await targetedSplitterDragHandler(
                targetPID,
                parentWindowID,
                parentFrame,
                candidateFromX,
                desiredLeadingWidth
            )
            guard sent else { continue }
            if attachedSubwindowStepDelayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: min(attachedSubwindowStepDelayNanoseconds, 25_000_000))
            }
            let entriesAfterDrag = windowServerSubwindowsProvider()
            if let draggedMatch = AttachedSubwindowGeometry.detectRightDockedSubwindow(
                parentWindowID: parentWindowID,
                parentPID: targetPID,
                parentFrame: parentFrame,
                entries: entriesAfterDrag,
                excludedTopLevelWindowIDs: excludedTopLevelIDs
            ), abs(draggedMatch.leadingWidth - initialMatch.leadingWidth) > 16 {
                return draggedMatch
            }
        }
        return nil
    }

    private func recordSuccessfulAttachedSubwindowRebalance(
        windowID: WindowID,
        targetPID: pid_t,
        appliedParentFrame: CGRect,
        targetPaneFrame: CGRect,
        signature: RebalancedAttachedSubwindowSignature
    ) async {
        lastRequestedFrameByWindowID[windowID] = targetPaneFrame
        lastObservedWindowFrameByID[windowID] = appliedParentFrame
        _ = observedConstrainedFrameByWindowID.removeValue(forKey: windowID)
        _ = exhaustedStandaloneOverflowSnapByWindowID.removeValue(forKey: windowID)
        _ = standaloneUnderflowSnapAttemptsByWindowID.removeValue(forKey: windowID)
        _ = exhaustedStandaloneUnderflowSnapByWindowID.removeValue(forKey: windowID)
        if abs(appliedParentFrame.width - targetPaneFrame.width) <= 12
            && abs(appliedParentFrame.height - targetPaneFrame.height) <= 12 {
            provenConvergedPaneSizeByWindowID[windowID] = targetPaneFrame.size
        }
        _ = postSubwindowCloseRestoreUntilByWindowID.removeValue(forKey: windowID)
        _ = postSubwindowCloseRestoreAttemptsByWindowID.removeValue(forKey: windowID)
        rebalancedAttachedSubwindowFailureCountBySignature.removeValue(forKey: signature)
        completedAttachedSubwindowRebalances.insert(signature)
        OpenStageLog.layout.info(
            "Rebalanced attached subwindow \(signature.attachedWindowID.rawValue) inside parent \(windowID.rawValue) at \(Int(targetPaneFrame.width))x\(Int(targetPaneFrame.height))."
        )
        refreshIndependentManagedWindowIDsSnapshot()
        ensureAttachedSubwindowCloseWatcherRunning()
        driftRepairScheduler.recordExpectedFrames([windowID: targetPaneFrame], resetUnchangedAttempts: true)
        await windowAccessibility.healInvertedCompanionOverlaysIfNeeded(pid: targetPID, windowID: windowID)
        await windowTracker.refreshAll()
    }

    private func executeAttachedSubwindowRebalanceOrFallback(
        target: ManagedWindowTarget,
        currentParentFrame: CGRect,
        initialMatch: AttachedRightSubwindowMatch,
        suppressAnimation: Bool = false
    ) async {
        let wid = target.windowID
        let signature = attachedSubwindowSignature(
            parentWindowID: wid,
            attachedWindowID: initialMatch.entry.windowID,
            targetPaneFrame: target.targetPaneFrame
        )
        let failureCount = rebalancedAttachedSubwindowFailureCountBySignature[signature, default: 0]

        inFlightSubwindowRebalanceWindowIDs.insert(wid)
        suppressAttachedSubwindowRebalance = true
        _ = exhaustedStandaloneOverflowSnapByWindowID.removeValue(forKey: wid)
        defer {
            inFlightSubwindowRebalanceWindowIDs.remove(wid)
            suppressAttachedSubwindowRebalance = false
            drainPendingPostConvergenceRecheckIfIdle()
        }

        let plan = AttachedSubwindowGeometry.makeRebalancePlan(
            targetPaneFrame: target.targetPaneFrame,
            match: initialMatch
        )
        let excludedTopLevelIDs = managedIndependentWindowIDs(excluding: wid)
        var postParent = currentParentFrame
        var postMatch: AttachedRightSubwindowMatch? = initialMatch

        if failureCount < 2 {
            // Step 0: On wide panes, clamp an overflowing parent frame directly before probing splitters.
            if target.targetPaneFrame.width >= AttachedSubwindowGeometry.minimumCombinedPaneWidthForInPlaceSplit
                && (currentParentFrame.width > target.targetPaneFrame.width + 12
                    || abs(currentParentFrame.minX - target.targetPaneFrame.minX) > 12) {
                let snapRes = try? await windowAccessibility.applyFrame(
                    target.targetPaneFrame,
                    to: wid,
                    pid: target.pid,
                    animated: false
                )
                if attachedSubwindowStepDelayNanoseconds > 0 {
                    try? await Task.sleep(nanoseconds: min(attachedSubwindowStepDelayNanoseconds, 35_000_000))
                }
                guard !Task.isCancelled, !isShutDown, !isActiveWindowManagementDragInProgress() else { return }
                postParent = snapRes?.appliedFrame
                    ?? (runtimeConfiguration.orderPanelsOnScreen ? AppContainer.captureLiveWindowFrame(windowID: wid.rawValue) : nil)
                    ?? target.targetPaneFrame
                let entriesAfterSnap = windowServerSubwindowsProvider()
                postMatch = AttachedSubwindowGeometry.detectRightDockedSubwindow(
                    parentWindowID: wid,
                    parentPID: target.pid,
                    parentFrame: postParent,
                    entries: entriesAfterSnap,
                    excludedTopLevelWindowIDs: excludedTopLevelIDs
                )
                if let snapMatch = postMatch,
                   !AttachedSubwindowGeometry.needsRebalanceOrFallback(
                       parentFrame: postParent,
                       targetPaneFrame: target.targetPaneFrame,
                       match: snapMatch
                   ) {
                    await recordSuccessfulAttachedSubwindowRebalance(
                        windowID: wid,
                        targetPID: target.pid,
                        appliedParentFrame: postParent,
                        targetPaneFrame: target.targetPaneFrame,
                        signature: signature
                    )
                    return
                }
            }

            // Tier 1: Direct AXSplitter manipulation (zero flicker for native AppKit NSSplitView).
            if await windowAccessibility.adjustHorizontalSplitterIfAvailable(
                for: wid,
                targetLeadingWidth: plan.desiredLeadingWidth
            ) {
                let res = try? await windowAccessibility.applyFrame(plan.restoreFrame, to: wid, pid: target.pid, animated: false)
                postParent = res?.appliedFrame
                    ?? (runtimeConfiguration.orderPanelsOnScreen ? AppContainer.captureLiveWindowFrame(windowID: wid.rawValue) : nil)
                    ?? plan.restoreFrame
                let entriesAfter = windowServerSubwindowsProvider()
                postMatch = AttachedSubwindowGeometry.detectRightDockedSubwindow(
                    parentWindowID: wid,
                    parentPID: target.pid,
                    parentFrame: postParent,
                    entries: entriesAfter,
                    excludedTopLevelWindowIDs: excludedTopLevelIDs
                )
                let tier1Resolved = postMatch.map {
                    !AttachedSubwindowGeometry.needsRebalanceOrFallback(
                        parentFrame: postParent,
                        targetPaneFrame: target.targetPaneFrame,
                        match: $0
                    )
                } ?? (abs(postParent.width - target.targetPaneFrame.width) <= 12)
                if tier1Resolved {
                    await recordSuccessfulAttachedSubwindowRebalance(
                        windowID: wid,
                        targetPID: target.pid,
                        appliedParentFrame: postParent,
                        targetPaneFrame: target.targetPaneFrame,
                        signature: signature
                    )
                    return
                }
            }

            guard !isActiveWindowManagementDragInProgress(), !isShutDown else { return }

            // Tier 2A: Targeted QSplitter handle drag on wide panes for left-stretch (1, 0) Qt splitters.
            if target.targetPaneFrame.width >= AttachedSubwindowGeometry.minimumCombinedPaneWidthForInPlaceSplit {
                let activeMatch = postMatch ?? initialMatch
                let dragPlan = AttachedSubwindowGeometry.makeRebalancePlan(
                    targetPaneFrame: postParent,
                    match: activeMatch
                )
                if let draggedMatch = await dragSplitterHandleIfEffective(
                    targetPID: target.pid,
                    parentWindowID: wid,
                    parentFrame: postParent,
                    initialMatch: activeMatch,
                    desiredLeadingWidth: dragPlan.desiredLeadingWidth,
                    excludedTopLevelIDs: excludedTopLevelIDs
                ) {
                    postMatch = draggedMatch
                    if !AttachedSubwindowGeometry.needsRebalanceOrFallback(
                        parentFrame: postParent,
                        targetPaneFrame: target.targetPaneFrame,
                        match: draggedMatch
                    ) {
                        await recordSuccessfulAttachedSubwindowRebalance(
                            windowID: wid,
                            targetPID: target.pid,
                            appliedParentFrame: postParent,
                            targetPaneFrame: target.targetPaneFrame,
                            signature: signature
                        )
                        return
                    }
                }
            }

            guard !isActiveWindowManagementDragInProgress(), !isShutDown else { return }

            // Tier 2B: 2-step Qt QSplitter Compress-then-Expand.
            _ = try? await windowAccessibility.applyFrame(plan.compressFrame, to: wid, pid: target.pid, animated: false)
            if attachedSubwindowStepDelayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: attachedSubwindowStepDelayNanoseconds)
            }
            guard !Task.isCancelled, !isShutDown, !isActiveWindowManagementDragInProgress() else { return }

            let expandResult = try? await windowAccessibility.applyFrame(plan.restoreFrame, to: wid, pid: target.pid, animated: false)
            postParent = expandResult?.appliedFrame
                ?? (runtimeConfiguration.orderPanelsOnScreen ? AppContainer.captureLiveWindowFrame(windowID: wid.rawValue) : nil)
                ?? plan.restoreFrame
            let entriesAfterTier2 = windowServerSubwindowsProvider()
            postMatch = AttachedSubwindowGeometry.detectRightDockedSubwindow(
                parentWindowID: wid,
                parentPID: target.pid,
                parentFrame: postParent,
                entries: entriesAfterTier2,
                excludedTopLevelWindowIDs: excludedTopLevelIDs
            )
            let tier2Resolved = postMatch.map {
                !AttachedSubwindowGeometry.needsRebalanceOrFallback(
                    parentFrame: postParent,
                    targetPaneFrame: target.targetPaneFrame,
                    match: $0
                )
            } ?? (abs(postParent.width - target.targetPaneFrame.width) <= 12)

            if tier2Resolved {
                await recordSuccessfulAttachedSubwindowRebalance(
                    windowID: wid,
                    targetPID: target.pid,
                    appliedParentFrame: postParent,
                    targetPaneFrame: target.targetPaneFrame,
                    signature: signature
                )
                return
            }
        }

        guard !isActiveWindowManagementDragInProgress(), !isShutDown else { return }

        // Tier 3: Narrow pane or unyielding splitter -> horizontally symmetric centered fallback without looping.
        // Re-applying Tier 3 directly on 3rd+ return skips Tier 1/2 probing (zero flicker) while keeping fallback active.
        let fallbackRect = AttachedSubwindowGeometry.symmetricCenteredFallbackFrame(
            targetPaneFrame: target.targetPaneFrame,
            currentParentFrame: postParent,
            postAttemptMatch: postMatch ?? initialMatch,
            safeArea: target.monitorSafeArea
        )
        let trackedBundleID = windowTracker.window(for: wid)?.bundleIdentifier
        let fbOutcome = await applyManagedPaneTransition(
            windowID: wid,
            pid: target.pid,
            from: postParent,
            to: fallbackRect,
            bundleIdentifier: trackedBundleID,
            expectedStageID: target.stageID,
            expectedDisplayKey: target.displayKey,
            resetDriftAttempts: false,
            manageInFlightGuard: false,
            requireActiveNonNativeTarget: false,
            recordResizeOutcome: false,
            suppressAnimation: suppressAnimation || isInStageSwitchSettleWindow
        )
        if fbOutcome.wasPreempted {
            return
        }
        if attachedSubwindowStepDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: min(attachedSubwindowStepDelayNanoseconds, 35_000_000))
        }
        guard !Task.isCancelled, !isShutDown, !isActiveWindowManagementDragInProgress() else { return }
        let appliedFallback = (runtimeConfiguration.orderPanelsOnScreen ? AppContainer.captureLiveWindowFrame(windowID: wid.rawValue) : nil)
            ?? fbOutcome.appliedFrame
            ?? fallbackRect
        let entriesAfterFallback = windowServerSubwindowsProvider()
        let fbMatch = AttachedSubwindowGeometry.detectRightDockedSubwindow(
            parentWindowID: wid,
            parentPID: target.pid,
            parentFrame: appliedFallback,
            entries: entriesAfterFallback,
            excludedTopLevelWindowIDs: excludedTopLevelIDs
        )
        if let fbm = fbMatch,
           fbm.attachedWidth < AttachedSubwindowGeometry.minimumUnoccludedAttachedWidth,
           appliedFallback.width >= AttachedSubwindowGeometry.minimumCombinedPaneWidthForInPlaceSplit {
            let fbPlan = AttachedSubwindowGeometry.makeRebalancePlan(
                targetPaneFrame: appliedFallback,
                match: fbm
            )
            _ = await dragSplitterHandleIfEffective(
                targetPID: target.pid,
                parentWindowID: wid,
                parentFrame: appliedFallback,
                initialMatch: fbm,
                desiredLeadingWidth: fbPlan.desiredLeadingWidth,
                excludedTopLevelIDs: excludedTopLevelIDs
            )
        }
        let attachedEntry = (fbMatch ?? postMatch ?? initialMatch).entry
        let attachedWID = attachedEntry.windowID
        attachedSubwindowFallbackByWindowID[wid] = AttachedSubwindowFallbackRecord(
            windowID: wid,
            pid: target.pid,
            attachedOwnerPID: attachedEntry.ownerPID,
            stageID: target.stageID,
            displayKey: target.displayKey,
            targetPaneFrame: target.targetPaneFrame,
            fallbackFrame: appliedFallback,
            attachedWindowID: attachedWID
        )
        OpenStageLog.layout.info(
            "Applied Tier 3 symmetric fallback for parent \(wid.rawValue) with attached subwindow \(attachedWID.rawValue) (pid \(attachedEntry.ownerPID))."
        )
        refreshIndependentManagedWindowIDsSnapshot()
        _ = postSubwindowCloseRestoreUntilByWindowID.removeValue(forKey: wid)
        _ = postSubwindowCloseRestoreAttemptsByWindowID.removeValue(forKey: wid)
        rebalancedAttachedSubwindowFailureCountBySignature[signature] = min(failureCount + 1, 2)
        lastRequestedFrameByWindowID[wid] = appliedFallback
        lastObservedWindowFrameByID[wid] = appliedFallback
        _ = observedConstrainedFrameByWindowID.removeValue(forKey: wid)
        driftRepairScheduler.recordExpectedFrames([wid: appliedFallback], resetUnchangedAttempts: false)
        driftRepairScheduler.exhaustAttempts(for: wid)
        ensureAttachedSubwindowCloseWatcherRunning()
        await windowAccessibility.healInvertedCompanionOverlaysIfNeeded(pid: target.pid, windowID: wid)
        await windowTracker.refreshAll()
    }

    func stopAttachedSubwindowCloseWatcherIfIdle() {
        if attachedSubwindowFallbackByWindowID.isEmpty && completedAttachedSubwindowRebalances.isEmpty {
            stopAttachedSubwindowCloseWatcher()
        }
    }

    func stopAttachedSubwindowCloseWatcher() {
        attachedSubwindowCloseWatcherToken = UUID()
        attachedSubwindowCloseWatcherTask?.cancel()
        attachedSubwindowCloseWatcherTask = nil
    }

    private func ensureAttachedSubwindowCloseWatcherRunning() {
        guard attachedSubwindowCloseWatcherTask == nil,
              (!attachedSubwindowFallbackByWindowID.isEmpty || !completedAttachedSubwindowRebalances.isEmpty),
              !isShutDown else {
            return
        }
        let watcherToken = UUID()
        attachedSubwindowCloseWatcherToken = watcherToken
        attachedSubwindowCloseWatcherTask = Task { @MainActor [weak self] in
            while let self,
                  !Task.isCancelled,
                  !self.isShutDown,
                  self.attachedSubwindowCloseWatcherToken == watcherToken {
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled,
                      !self.isShutDown,
                      self.attachedSubwindowCloseWatcherToken == watcherToken else {
                    break
                }
                if self.attachedSubwindowFallbackByWindowID.isEmpty && self.completedAttachedSubwindowRebalances.isEmpty {
                    break
                }
                guard !self.stageManager.isSwitching,
                      !self.suppressAttachedSubwindowRebalance else {
                    continue
                }
                let entries = self.windowServerSubwindowsProvider()
                let anyFallbackClosed = self.attachedSubwindowFallbackByWindowID.values.contains { record in
                    guard self.isFallbackRecordCurrentlyActiveNonNative(record) else {
                        return false
                    }
                    return !self.isFallbackAttachedSubwindowStillOpen(record, in: entries)
                }
                let anyRebalancedClosed = self.completedAttachedSubwindowRebalances.contains { sig in
                    guard let target = self.managedPaneTargetsByWindowID[sig.windowID],
                          self.isTargetCurrentlyActiveNonNative(target) else {
                        return false
                    }
                    return !self.isCompletedAttachedSubwindowStillDocked(sig, in: entries)
                }
                if anyFallbackClosed || anyRebalancedClosed {
                    self.scheduleManagedWindowDriftConvergenceIfNeeded(immediate: true)
                    if anyRebalancedClosed {
                        self.scheduleManagedWindowFollowUpProbes(restartIfRunning: true)
                    }
                }
            }
            if let self, self.attachedSubwindowCloseWatcherToken == watcherToken {
                self.attachedSubwindowCloseWatcherTask = nil
            }
        }
    }
}
