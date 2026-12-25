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

/// Domain coordinator orchestrating Native/Bento/TabStack retiling, undo, snap, and Mission Control recovery (P3-5).
extension AppContainer {
    // MARK: - Window / Layout Helpers

    func resolveStageTarget(_ target: StageRouteTarget) -> StageID? {
        switch target {
        case let .id(uuid):
            return StageID(uuid)
        case let .name(name):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return stageManager.stages.first {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(trimmed) == .orderedSame
            }?.id
        case let .index(index):
            return stageManager.stages.indices.contains(index) ? stageManager.stages[index].id : nil
        case .next, .previous, .last:
            return nil
        }
    }

    func focusedTargetStage() -> Stage? {
        if let wid = windowTracker.focusedWindowID {
            let tracked = windowTracker.window(for: wid)
            let monStage = tracked.flatMap { win in
                resolvedMonitor(for: win, in: activeNonMirroredMonitors())
                    .flatMap { stageManager.activeStage(forDisplayKey: $0.stableKey) }
            }
            if let monStage,
               stageManager.isWindowCurrentlyVisibleInStage(wid, stageID: monStage.id) {
                return monStage
            }
            if let containing = stageManager.stageContaining(windowID: wid),
               stageManager.isWindowCurrentlyVisibleInStage(wid, stageID: containing.id) {
                return containing
            }
            if let monStage {
                return monStage
            }
        }
        return stageManager.activeStage
    }

    func activeFocusedWindowID() -> WindowID? {
        if let focused = windowTracker.focusedWindowID {
            if stageManager.showInAllStagesWindowIDs.contains(focused) {
                return focused
            }
            if let containingStage = stageManager.stageContaining(windowID: focused) {
                if stageManager.isWindowCurrentlyVisibleInStage(focused, stageID: containingStage.id) {
                    return focused
                }
            } else if let tracked = windowTracker.window(for: focused),
                      !tracked.isMinimized,
                      !tracked.isHiddenByApp,
                      !WindowBehaviorRules.isHelperOrBackgroundBundleID(tracked.bundleIdentifier),
                      !WindowBehaviorRules.isExcludedSubrole(tracked.fingerprint.subrole) {
                return focused
            }
        }
        let targetStage = focusedTargetStage() ?? stageManager.activeStage
        return targetStage?.focusedWindowID ?? targetStage?.windows.last
    }

    func activeNonMirroredMonitors() -> [MonitorSnapshot] {
        let all = monitorManager.connectedMonitors()
        let eligible = all.filter { !$0.isMirrored && !$0.isExcluded }
        let nonMirrored = eligible.isEmpty ? all.filter { !$0.isMirrored } : eligible
        let base = nonMirrored.isEmpty ? all : nonMirrored
        return base.sorted { lhs, rhs in
            if lhs.isMain != rhs.isMain {
                return lhs.isMain && !rhs.isMain
            }
            return lhs.index < rhs.index
        }
    }

    func resolvedMonitor(
        for tracked: TrackedWindow,
        in monitors: [MonitorSnapshot]
    ) -> MonitorSnapshot? {
        if tabStackParkedWindowIDs.contains(tracked.windowID)
            || retainedParkedTabWindowIDs.contains(tracked.windowID) {
            if let owningSD = bentoPaneStatesByStageDisplay.first(where: {
                $0.value.values.contains { $0.windowIDs.contains(tracked.windowID) }
            })?.key,
               let matched = monitors.first(where: { $0.stableKey == owningSD.displayKey }) {
                return matched
            }
            if let recKey = stageManager.stageContaining(windowID: tracked.windowID)?
                .windowRecords[tracked.windowID]?.displayKey,
               let matched = monitors.first(where: { $0.stableKey == recKey }) {
                return matched
            }
        }
        if let did = tracked.displayID,
           let matched = monitors.first(where: { $0.displayID == did }) {
            return matched
        }
        if let key = tracked.displayStableKey,
           let matched = monitors.first(where: { $0.stableKey == key }) {
            return matched
        }
        if let containing = monitorManager.monitor(containingCGRect: tracked.frame),
           let matched = monitors.first(where: { $0.stableKey == containing.stableKey }) {
            return matched
        }
        return monitors.first(where: \.isMain) ?? monitors.first
    }

    func monitor(forDisplayKey displayKey: String) -> MonitorSnapshot? {
        let monitors = activeNonMirroredMonitors()
        return monitors.first(where: { $0.stableKey == displayKey })
    }

    func resolvedDisplayScopedStage(
        forDisplayKey displayKey: String?,
        windowID: WindowID? = nil
    ) -> Stage? {
        if let displayKey,
           let displayStage = stageManager.activeStage(forDisplayKey: displayKey) {
            if let windowID {
                if displayStage.windows.contains(windowID) {
                    return displayStage
                }
            } else {
                return displayStage
            }
        }
        if let windowID,
           let activeForWindow = stageManager.stages.first(where: {
               stageManager.isStageVisibleOnAnyDisplay($0.id) && $0.windows.contains(windowID)
           }) {
            return activeForWindow
        }
        if let windowID, let containing = stageManager.stageContaining(windowID: windowID) {
            return containing
        }
        return displayKey.flatMap { stageManager.activeStage(forDisplayKey: $0) } ?? stageManager.activeStage
    }

    func activeMonitor(for windowID: WindowID?) -> MonitorSnapshot? {
        let monitors = activeNonMirroredMonitors()
        if let windowID, let tracked = windowTracker.window(for: windowID) {
            return resolvedMonitor(for: tracked, in: monitors)
        }
        return monitors.first(where: \.isMain) ?? monitors.first
    }

    func framesSnapshot(for stage: Stage) -> [WindowID: CGRect] {
        let displayBounds = activeNonMirroredMonitors().map(\.frame)
        let stashedIDs = stashJournal.cachedStashedWindowIDs()
        var frames: [WindowID: CGRect] = [:]
        for wid in stage.windows {
            if let tracked = windowTracker.window(for: wid) {
                let isParked = !displayBounds.isEmpty && liveWindowFrameParker.isFrameCornerParked(tracked.frame, in: displayBounds)
                let isPendingSwitchRestore = stageManager.hasPendingSwitchFrameRestoration(for: wid)
                if (isParked || stashedIDs.contains(wid) || isPendingSwitchRestore),
                   let persisted = stage.windowRecords[wid]?.lastKnownFrame {
                    frames[wid] = persisted.cgRect
                } else {
                    frames[wid] = tracked.frame
                }
            } else if let persisted = stage.windowRecords[wid]?.lastKnownFrame {
                frames[wid] = persisted.cgRect
            }
        }
        return frames
    }

    func currentStageFramesSnapshot() -> [WindowID: CGRect] {
        guard let active = stageManager.activeStage else { return [:] }
        return framesSnapshot(for: active)
    }

    func allActiveDisplayFramesSnapshot() -> [WindowID: CGRect] {
        var frames = currentStageFramesSnapshot()
        var seenStages = Set<StageID>()
        if let activeID = stageManager.activeStageID {
            seenStages.insert(activeID)
        }
        for stageID in stageManager.activeStageIDByDisplay.values where seenStages.insert(stageID).inserted {
            if let stage = stageManager.stage(for: stageID) {
                for (wid, rect) in framesSnapshot(for: stage) where frames[wid] == nil {
                    frames[wid] = rect
                }
            }
        }
        return frames
    }

    func makeUndoSnapshotAndState(
        reason: String,
        for targetStage: Stage? = nil,
        stageModeOverride: DefaultWindowMode? = nil,
        bentoPresetOverride: BentoPreset? = nil
    ) -> (snapshot: LayoutSnapshot, multiState: MultiDisplayUndoState)? {
        guard let stage = targetStage ?? stageManager.activeStage else { return nil }
        let recordedMode = stageModeOverride ?? stage.mode
        let monitors = activeNonMirroredMonitors()
        let primaryMon: MonitorSnapshot? = if let anchorWID = stage.focusedWindowID ?? stage.windows.first {
            activeMonitor(for: anchorWID)
        } else {
            monitors.first(where: { stageManager.activeStageIDByDisplay[$0.stableKey] == stage.id })
                ?? monitors.first(where: \.isMain)
                ?? monitors.first
        }
        let primaryKey = primaryMon.map { StageDisplayKey(stageID: stage.id, displayKey: $0.stableKey) }
        let stageTrees = tileTreesByStageDisplay.filter { $0.key.stageID == stage.id }
        let stagePaneStates = bentoPaneStatesByStageDisplay.filter { $0.key.stageID == stage.id }
        let stageCanvasBoundsOverrides = canvasBoundsOverrideByStageDisplay.filter { $0.key.stageID == stage.id }

        let bentoPresetSnapshot = bentoPresetOverride
            ?? tabbedPresetStore.assignedPreset(for: stage.id)
            ?? tabbedPresetStore.allPresets().first
        let recordedPresetID = bentoPresetOverride?.id ?? tabbedPresetStore.assignedPresetID(for: stage.id)
        let snapshot = LayoutSnapshot(
            stageID: stage.id,
            mode: recordedMode,
            reason: reason,
            windowFrames: framesSnapshot(for: stage),
            tileTree: primaryKey.flatMap { stageTrees[$0] } ?? stageTrees.values.first,
            bentoPresetID: recordedPresetID,
            bentoPaneStates: primaryKey.flatMap { stagePaneStates[$0] } ?? stagePaneStates.values.first,
            tabGroups: nativeTabGroupController.allGroups()
        )
        let multiState = MultiDisplayUndoState(
            stageMode: recordedMode,
            trees: stageTrees,
            paneStates: stagePaneStates,
            bentoPresetSnapshot: bentoPresetSnapshot,
            runtimeWindowOverrides: windowBehaviorRules.allRuntimeWindowOverrides(),
            canvasBoundsOverrides: stageCanvasBoundsOverrides,
            displayModeOverrides: windowBehaviorRules.allDisplayModeOverrides()
        )
        return (snapshot, multiState)
    }

    func pushCapturedUndoSnapshot(_ snapshot: LayoutSnapshot, multiState: MultiDisplayUndoState) {
        multiDisplayUndoStateBySnapshotID[snapshot.id] = multiState
        multiDisplayUndoSnapshotOrder.removeAll { $0 == snapshot.id }
        multiDisplayUndoSnapshotOrder.append(snapshot.id)
        if multiDisplayUndoStateBySnapshotID.count > 64 {
            while multiDisplayUndoStateBySnapshotID.count > 64, !multiDisplayUndoSnapshotOrder.isEmpty {
                let oldestID = multiDisplayUndoSnapshotOrder.removeFirst()
                if oldestID != snapshot.id {
                    multiDisplayUndoStateBySnapshotID.removeValue(forKey: oldestID)
                }
            }
        }
        layoutUndoStack.push(snapshot)
    }

    func pushUndoSnapshot(
        reason: String,
        for targetStage: Stage? = nil,
        stageModeOverride: DefaultWindowMode? = nil,
        bentoPresetOverride: BentoPreset? = nil
    ) {
        guard let captured = makeUndoSnapshotAndState(
            reason: reason,
            for: targetStage,
            stageModeOverride: stageModeOverride,
            bentoPresetOverride: bentoPresetOverride
        ) else {
            return
        }
        pushCapturedUndoSnapshot(captured.snapshot, multiState: captured.multiState)
    }

    func moveFocusedWindow(offset: Int) async {
        guard let wid = activeFocusedWindowID(),
              let sourceStageID = stageManager.stageContaining(windowID: wid)?.id
                  ?? activeMonitor(for: wid).flatMap({ stageManager.activeStageID(forDisplayKey: $0.stableKey) })
                  ?? stageManager.activeStageID,
              let idx = stageManager.stages.firstIndex(where: { $0.id == sourceStageID }),
              stageManager.stages.count > 1 else {
            return
        }
        let count = stageManager.stages.count
        let targetIdx = ((idx + offset) % count + count) % count
        let targetStageID = stageManager.stages[targetIdx].id
        let sourceDisplayKey = activeMonitor(for: wid)?.stableKey
        await moveSingleWindow(wid, toStageID: targetStageID)
        if preferencesStore.stageSwitchOnSend,
           !stageManager.isStageVisibleOnAnyDisplay(targetStageID) {
            let scope = resolvedSendSwitchScope(
                forWindowID: wid,
                targetStageID: targetStageID,
                sourceDisplayKey: sourceDisplayKey
            )
            _ = try? await stageManager.switchToStage(targetStageID, scope: scope, reason: .shortcut)
        }
    }

    func resolvedSendSwitchScope(
        forWindowID wid: WindowID,
        targetStageID: StageID,
        sourceDisplayKey: String?
    ) -> StageSwitchScope {
        let nonPinnedMonitors = activeNonMirroredMonitors().filter { !$0.isPinned }
        let activeStageSet = Set(nonPinnedMonitors.compactMap { stageManager.activeStageID(forDisplayKey: $0.stableKey) })
        if nonPinnedMonitors.count > 1,
           activeStageSet.count > 1,
           stageManager.stage(for: targetStageID)?.primaryDisplayKey == nil,
           let sourceDisplayKey,
           nonPinnedMonitors.contains(where: { $0.stableKey == sourceDisplayKey }) {
            return .display(sourceDisplayKey)
        }
        return stageManager.recommendedWindowFocusSwitchScope(forWindowID: wid, inStageID: targetStageID)
    }

    func moveFocusedWindow(toStageIndex index: Int) async {
        guard let wid = activeFocusedWindowID(),
              stageManager.stages.indices.contains(index) else {
            return
        }
        let targetStageID = stageManager.stages[index].id
        let sourceDisplayKey = activeMonitor(for: wid)?.stableKey
        await moveSingleWindow(wid, toStageID: targetStageID)
        if preferencesStore.stageSwitchOnSend,
           !stageManager.isStageVisibleOnAnyDisplay(targetStageID) {
            let scope = resolvedSendSwitchScope(
                forWindowID: wid,
                targetStageID: targetStageID,
                sourceDisplayKey: sourceDisplayKey
            )
            _ = try? await stageManager.switchToStage(targetStageID, scope: scope, reason: .shortcut)
        }
    }

    func applySnapZone(_ zone: SnapZone) async {
        guard !desktopExposureMonitor.isExposureActive else {
            OpenStageLog.app.debug("Skipping snapZone \(zone.rawValue) while desktop exposure is active.")
            return
        }
        let wid = activeFocusedWindowID()
        let initialMonitor: MonitorSnapshot
        if let wid, let mon = activeMonitor(for: wid) {
            initialMonitor = mon
        } else if let active = stageManager.activeStage,
                  active.mode == .tabbedLayout,
                  let fallbackMon = activeNonMirroredMonitors().first {
            initialMonitor = fallbackMon
        } else {
            return
        }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let previousZoneForCycle: SnapZone?
        if let wid,
           let last = lastSnapCycleState,
           last.windowID == wid,
           (nowUptime - last.timestamp) <= 1.6 {
            previousZoneForCycle = last.zone
        } else {
            previousZoneForCycle = nil
        }
        let resolved = snapEngine.resolveRepeatedSnap(
            requestedZone: zone,
            lastZone: previousZoneForCycle,
            currentMonitor: initialMonitor,
            monitors: activeNonMirroredMonitors()
        )
        let effectiveZone = resolved.zone
        let monitor = resolved.monitor
        if let wid {
            lastSnapCycleState = (windowID: wid, zone: effectiveZone, timestamp: nowUptime)
        }
        if monitor.stableKey != initialMonitor.stableKey,
           let wid {
            let crossingDir = SnapEngine.crossingDirection(for: zone)
            let handledCross = await moveWindow(
                wid,
                toDisplayKey: monitor.stableKey,
                crossingDirection: crossingDir,
                targetSnapZone: effectiveZone
            )
            if handledCross {
                return
            }
        }
        _ = await applyVirtualAppSnap(zone: effectiveZone, monitor: monitor, targetWindowID: wid)
    }

    func handleVirtualAppSnapZone(
        _ zone: SnapZone,
        targetWindowID: WindowID?,
        monitor: MonitorSnapshot?
    ) async -> Bool {
        guard !desktopExposureMonitor.isExposureActive else { return false }
        let wid = targetWindowID ?? activeFocusedWindowID()
        guard let resolvedMonitor = monitor
            ?? wid.flatMap({ activeMonitor(for: $0) })
            ?? activeNonMirroredMonitors().first else {
            return false
        }
        return await applyVirtualAppSnap(zone: zone, monitor: resolvedMonitor, targetWindowID: wid)
    }

    private func applyVirtualAppSnap(
        zone: SnapZone,
        monitor: MonitorSnapshot,
        targetWindowID: WindowID?
    ) async -> Bool {
        let frame = snapEngine.targetFrame(
            for: zone,
            in: monitor,
            spacingOverride: effectiveSnapSpacingOverride(for: monitor)
        )
        let stageForMon = resolvedDisplayScopedStage(forDisplayKey: monitor.stableKey, windowID: targetWindowID)

        if let stageForMon {
            let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: stageForMon.mode)
            let targetIsTileEligible: Bool
            if let wid = targetWindowID, let tracked = windowTracker.window(for: wid) {
                targetIsTileEligible = windowBehaviorRules.evaluate(
                    WindowLayoutCandidate(trackedWindow: tracked),
                    stageMode: effectiveMode,
                    displayStableKey: monitor.stableKey
                ).isTileEligible
            } else {
                targetIsTileEligible = true
            }
            if effectiveMode == .tabbedLayout && targetIsTileEligible {
                let (safeArea, _) = effectiveLayoutSafeArea(for: monitor)
                let normBounds: PersistedRect
                if zone == .maximize {
                    normBounds = BentoPreset.fullScreenCanvasBounds
                } else if safeArea.width > 1, safeArea.height > 1 {
                    normBounds = BentoPreset.clampCanvasBounds(
                        PersistedRect(
                            x: Double((frame.minX - safeArea.minX) / safeArea.width),
                            y: Double((frame.minY - safeArea.minY) / safeArea.height),
                            width: Double(frame.width / safeArea.width),
                            height: Double(frame.height / safeArea.height)
                        )
                    )
                } else {
                    normBounds = BentoPreset.fullScreenCanvasBounds
                }
                pushUndoSnapshot(reason: "snap:\(zone.rawValue)", for: stageForMon)
                let sdKey = StageDisplayKey(stageID: stageForMon.id, displayKey: monitor.stableKey)
                canvasBoundsOverrideByStageDisplay[sdKey] = normBounds
                zoomedPaneIDByStageDisplay.removeValue(forKey: sdKey)
                await retileActiveStage(forceInNativeMode: false, recordUndo: false)
                showSnapToastAndHighlight(zone: zone, frame: frame, monitor: monitor)
                return true
            }
        }

        if let wid = targetWindowID, let group = nativeTabGroupController.group(containing: wid) {
            pushUndoSnapshot(reason: "snap:\(zone.rawValue)", for: stageForMon)
            if let syncResult = try? nativeTabGroupController.syncGroupFrame(
                group.id,
                to: frame,
                displayStableKey: monitor.stableKey,
                animated: preferencesStore.springAnimationEnabled
            ) {
                var groupTargets: [WindowID: CGRect] = [:]
                for mutation in syncResult.mutations {
                    groupTargets[mutation.windowID] = mutation.frame
                }
                await applyTargetFrames(groupTargets)
                refreshNativeTabGroupStrips()
                showSnapToastAndHighlight(zone: zone, frame: frame, monitor: monitor)
                return true
            }
        }

        guard let wid = targetWindowID else { return false }
        let trackedTarget = windowTracker.window(for: wid)
        let ownerStageID = stageForMon?.id ?? stageManager.stageContaining(windowID: wid)?.id
        let resolvedPID = trackedTarget?.pid ?? stageForMon?.windowRecords[wid]?.pid ?? 0
        if resolvedPID > 0 {
            windowAccessibility.registerWindow(wid, pid: resolvedPID)
        }
        if trackedTarget?.isMinimized == true {
            await windowAccessibility.unminimizeWindow(wid, pid: resolvedPID > 0 ? resolvedPID : nil)
        }
        let resolvedEffectiveMode = stageForMon.map {
            windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: $0.mode)
        } ?? preferencesStore.defaultWindowMode
        if resolvedEffectiveMode == .native {
            driftRepairScheduler.removeExpectedFrame(for: wid)
        }

        pushUndoSnapshot(reason: "snap:\(zone.rawValue)", for: stageForMon)

        var appliedFrame = frame
        if preferencesStore.springAnimationEnabled {
            var current = allActiveDisplayFramesSnapshot()
            if current[wid] == nil {
                if let fallbackFrame = trackedTarget?.frame ?? stageForMon?.windowRecords[wid]?.lastKnownFrame?.cgRect {
                    current[wid] = fallbackFrame
                }
            }
            let bundleID = trackedTarget?.bundleIdentifier ?? stageForMon?.windowRecords[wid]?.bundleIdentifier
            let started = tileAnimator.setTargets([wid: frame], currentFrames: current, bundleIDs: [wid: bundleID], animated: true)
            if !started || (runtimeConfiguration.enableDisplayLink && !tileAnimator.isDisplayLinkRunning) {
                if let result = try? await windowAccessibility.applyFrame(frame, to: wid, animated: false),
                   let directApplied = result.appliedFrame {
                    appliedFrame = directApplied
                }
            } else if runtimeConfiguration.enableDisplayLink {
                let targetPID = resolvedPID > 0 ? resolvedPID : nil
                let targetDisplayKey = monitor.stableKey
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    for _ in 0..<11 {
                        if self.isShutDown || !self.tileAnimator.isAnimating {
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(40))
                    }
                    guard !self.isShutDown,
                          self.lastRequestedFrameByWindowID[wid] == frame else {
                        return
                    }
                    let observedFrame: CGRect? = if let liveSnapshot = try? await self.windowAccessibility.readWindowSnapshot(windowID: wid, pid: targetPID) {
                        liveSnapshot.frame
                    } else {
                        self.windowTracker.window(for: wid)?.frame
                    }
                    let needsFallback: Bool = {
                        guard let observedFrame else { return true }
                        return abs(observedFrame.origin.x - frame.origin.x) > 4.0
                            || abs(observedFrame.origin.y - frame.origin.y) > 4.0
                            || abs(observedFrame.width - frame.width) > 4.0
                            || abs(observedFrame.height - frame.height) > 4.0
                    }()
                    if needsFallback {
                        if self.tileAnimator.activeWindowIDs.contains(wid) {
                            self.tileAnimator.cancelAll()
                        }
                        if let directResult = try? await self.windowAccessibility.applyFrame(frame, to: wid, animated: false) {
                            let correctedFrame = directResult.appliedFrame ?? frame
                            self.lastRequestedFrameByWindowID[wid] = correctedFrame
                            self.windowTracker.recordAppliedFrame(correctedFrame, for: wid)
                            if let ownerStageID {
                                self.stageManager.updateWindowFrameRecord(
                                    wid,
                                    inStageID: ownerStageID,
                                    frame: PersistedRect(correctedFrame),
                                    displayKey: targetDisplayKey
                                )
                            }
                        }
                    } else if let observedFrame {
                        self.windowTracker.recordAppliedFrame(observedFrame, for: wid)
                        if let ownerStageID {
                            self.stageManager.updateWindowFrameRecord(
                                wid,
                                inStageID: ownerStageID,
                                frame: PersistedRect(observedFrame),
                                displayKey: targetDisplayKey
                            )
                        }
                    }
                }
            }
        } else {
            if let result = try? await windowAccessibility.applyFrame(frame, to: wid, animated: false),
               let directApplied = result.appliedFrame {
                appliedFrame = directApplied
            }
        }

        lastRequestedFrameByWindowID[wid] = appliedFrame
        windowTracker.recordAppliedFrame(appliedFrame, for: wid)
        if let ownerStageID {
            stageManager.updateWindowFrameRecord(
                wid,
                inStageID: ownerStageID,
                frame: PersistedRect(appliedFrame),
                displayKey: monitor.stableKey
            )
        }
        showSnapToastAndHighlight(zone: zone, frame: appliedFrame, monitor: monitor)
        return true
    }

    private func showSnapToastAndHighlight(zone: SnapZone, frame: CGRect, monitor: MonitorSnapshot) {
        if runtimeConfiguration.orderPanelsOnScreen {
            tileToastController.show(
                title: L10n.localizedTitle(for: zone, language: preferencesStore.languageOverride),
                symbolName: zone.symbolName,
                duration: 1.0,
                onScreen: monitor.appKitVisibleFrame
            )
            if preferencesStore.highlightSwitchedWindow {
                let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitorManager.connectedMonitors())
                windowHighlightOverlayController.flash(cgFrame: frame, primaryDisplayHeight: primaryHeight)
            }
        }
    }

    func handleNativeTabGroupDragEnded(groupID: UUID, translation: CGSize) async {
        guard let group = nativeTabGroupController.group(id: groupID) else { return }
        guard abs(translation.width) > 1 || abs(translation.height) > 1 else { return }
        let monitors = activeNonMirroredMonitors()
        let monitor = monitors.first(where: { $0.stableKey == group.displayStableKey }) ?? monitors.first
        let rawFrame = CGRect(
            x: group.frame.origin.x + translation.width,
            y: group.frame.origin.y + translation.height,
            width: group.frame.width,
            height: group.frame.height
        )
        let clamped = LayoutGeometry.clampRect(rawFrame, within: monitor?.visibleFrame ?? .null)
        if let syncResult = try? nativeTabGroupController.syncGroupFrame(
            groupID,
            to: clamped,
            displayStableKey: monitor?.stableKey,
            animated: false
        ) {
            var targets: [WindowID: CGRect] = [:]
            for mutation in syncResult.mutations {
                targets[mutation.windowID] = mutation.frame
            }
            await applyTargetFrames(targets)
            refreshNativeTabGroupStrips()
        }
    }

    func moveVirtualApp(containing windowID: WindowID, toStageID stageID: StageID) async {
        var windowsToMove: [WindowID] = []
        if let group = nativeTabGroupController.group(containing: windowID) {
            windowsToMove = group.windowIDs
        } else {
            let ownerStageID = stageManager.stageContaining(windowID: windowID)?.id ?? stageManager.activeStageID
            if let ownerStageID {
                for (sdKey, paneMap) in bentoPaneStatesByStageDisplay where sdKey.stageID == ownerStageID {
                    if let pane = paneMap.values.first(where: { $0.windowIDs.contains(windowID) }) {
                        windowsToMove = pane.windowIDs
                        break
                    }
                }
            }
        }

        var seen = Set<WindowID>()
        var deduplicated: [WindowID] = []
        for wid in windowsToMove where seen.insert(wid).inserted {
            deduplicated.append(wid)
        }
        if seen.insert(windowID).inserted {
            deduplicated.append(windowID)
        }

        for wid in deduplicated {
            restoreTabStackAlphaAndUnhide(wid)
        }
        isSuppressingNativeTabGroupMoveCleanup = true
        defer { isSuppressingNativeTabGroupMoveCleanup = false }
        for wid in deduplicated {
            try? await stageManager.moveWindow(wid, toStageID: stageID, atZIndex: nil)
        }
        refreshNativeTabGroupStrips()
    }

    /// Moves only a single window to `stageID`, keeping any sibling tabs in the source Tabbed pane intact.
    func moveSingleWindow(_ windowID: WindowID, toStageID stageID: StageID) async {
        let sourceStageID = stageManager.stageContaining(windowID: windowID)?.id ?? stageManager.activeStageID
        restoreTabStackAlphaAndUnhide(windowID)
        let moveGroupPartners = removeWindowFromNativeTabGroup(
            windowID,
            asClosed: false,
            applyPartnerFramesImmediately: false
        )
        if !moveGroupPartners.isEmpty {
            await applyTargetFrames(moveGroupPartners)
        }
        if let sourceStageID {
            for (sdKey, var paneMap) in bentoPaneStatesByStageDisplay where sdKey.stageID == sourceStageID {
                var modified = false
                for (paneID, var paneState) in paneMap {
                    if paneState.windowIDs.contains(windowID) {
                        paneState.removeWindowsWithMRUFallback([windowID])
                        paneMap[paneID] = paneState
                        modified = true
                    }
                }
                if modified {
                    bentoPaneStatesByStageDisplay[sdKey] = paneMap
                }
            }
        }
        try? await stageManager.moveWindow(windowID, toStageID: stageID, atZIndex: nil)
        if !stageManager.isSwitching {
            let sourceIsVisible = sourceStageID.map { stageManager.isStageVisibleOnAnyDisplay($0) } ?? false
            let targetIsVisible = stageManager.isStageVisibleOnAnyDisplay(stageID)
            if sourceIsVisible || targetIsVisible {
                await retileActiveStage(forceInNativeMode: false, recordUndo: false)
            }
        }
    }

    func solveTabbedPreset(
        _ preset: BentoPreset,
        sdKey: StageDisplayKey,
        in safeArea: CGRect,
        zoomedSafeArea: CGRect? = nil,
        gap: CGFloat,
        paneStates: [UUID: BentoPaneRuntimeState],
        tabBarHeight: CGFloat,
        reserveTabBarSpace: Bool
    ) -> (solved: BentoSolvedLayout, hiddenSiblingWindowIDs: Set<WindowID>, zoomedRealPaneID: UUID?) {
        let tbConfig = currentTabBarLayoutConfig(
            for: preset,
            reserveOverride: reserveTabBarSpace,
            heightOverride: tabBarHeight
        )
        if let zoomedID = zoomedPaneIDByStageDisplay[sdKey],
           let descriptor = preset.rootNode.allPaneDescriptors().first(where: { $0.id == zoomedID }),
           let zoomedState = paneStates[zoomedID] {
            let zoomedPreset = BentoPreset(
                id: preset.id,
                name: preset.name,
                isBuiltIn: preset.isBuiltIn,
                isLockedStructure: preset.isLockedStructure,
                rootNode: .pane(
                    id: descriptor.id,
                    title: descriptor.title,
                    pinnedBundleIDs: descriptor.pinnedBundleIDs,
                    activeTabIndex: zoomedState.activeTabIndex
                ),
                canvasBounds: BentoPreset.fullScreenCanvasBounds
            )
            var zoomedTabConfig = tbConfig
            zoomedTabConfig.panePadding = 0
            let solved = bentoSolver.solve(
                preset: zoomedPreset,
                in: zoomedSafeArea ?? safeArea,
                gap: 0,
                paneStates: [descriptor.id: zoomedState],
                tabBarConfig: zoomedTabConfig
            )
            var hiddenSiblings = Set<WindowID>()
            for (otherPaneID, state) in paneStates where otherPaneID != zoomedID {
                hiddenSiblings.formUnion(state.windowIDs)
            }
            return (solved, hiddenSiblings, zoomedID)
        }
        let solved = bentoSolver.solve(
            preset: preset,
            in: safeArea,
            gap: gap,
            paneStates: paneStates,
            tabBarConfig: tbConfig
        )
        return (solved, [], nil)
    }

    func effectiveSnapSpacingOverride(for monitor: MonitorSnapshot) -> DisplaySpacingRule? {
        if let explicitOverride = displaySpacingConfig.ruleOverride(forStableKey: monitor.stableKey) {
            return explicitOverride
        }
        if monitor.spacingRule != .zero {
            return monitor.spacingRule
        }
        let gap = preferencesStore.snapGap
        guard gap > 0 else { return nil }
        return DisplaySpacingRule(
            outerInsets: monitor.spacingRule.outerInsets,
            innerGap: CGFloat(gap)
        )
    }

    func effectiveLayoutSafeArea(for monitor: MonitorSnapshot) -> (safeArea: CGRect, gap: CGFloat) {
        let resolved = LayoutGeometry.effectiveSafeArea(
            for: monitor,
            spacingOverride: effectiveSnapSpacingOverride(for: monitor)
        )
        return (resolved.safeArea, resolved.innerGap)
    }

    func effectiveTileGridCanvasRect(
        for sdKey: StageDisplayKey,
        effectiveMode: DefaultWindowMode,
        in safeArea: CGRect
    ) -> CGRect {
        guard effectiveMode == .bentoBox,
              let overrideBounds = canvasBoundsOverrideByStageDisplay[sdKey] else {
            return safeArea
        }
        let clamped = BentoPreset.clampCanvasBounds(overrideBounds)
        return CGRect(
            x: safeArea.minX + safeArea.width * CGFloat(clamped.x),
            y: safeArea.minY + safeArea.height * CGFloat(clamped.y),
            width: safeArea.width * CGFloat(clamped.width),
            height: safeArea.height * CGFloat(clamped.height)
        ).integral
    }

    func syncDisplaySpacingRetile() async {
        _ = await monitorManager.notifyMetadataChanged()
        lastRetileStructureSignature = nil
        await retileActiveStage(forceInNativeMode: false, recordUndo: false)
    }

    func syncTilingAndSpringPreferences() {
        tileEngine = TileEngine(
            defaultResizeDelta: CGFloat(preferencesStore.tilingResizeDelta),
            minLeafSize: CGFloat(preferencesStore.tilingMinLeafSize),
            defaultDividerHitThickness: CGFloat(preferencesStore.tilingDividerThickness)
        )
        autoBSPPlanner = AutoBSPPlanner(
            engine: tileEngine,
            preferFocusedLeaf: preferencesStore.tilingPreferFocusedLeaf
        )
        bspResizeOverlayController.minHandleThickness = min(max(4, CGFloat(preferencesStore.tilingDividerThickness)), 24)
        tileAnimator.updateConfiguration(
            SpringConfiguration(
                stiffness: preferencesStore.springStiffness,
                dampingRatio: preferencesStore.springDampingRatio,
                convergenceThreshold: CGFloat(preferencesStore.springConvergenceThreshold)
            )
        )
        syncPresetTabOverlayAppearance()
        nativeTabGroupStripOverlayController.language = preferencesStore.languageOverride
        snapWheelController.syncEventTapMirror()
    }

    func currentTabBarVisualStyle() -> BentoTabBarVisualStyle {
        BentoTabBarVisualStyle(
            paneOpacity: preferencesStore.bentoPaneOpacity,
            tabBarOpacity: preferencesStore.bentoTabBarOpacity,
            tabWidthStyle: preferencesStore.bentoTabWidthStyle,
            tabTintMode: preferencesStore.bentoTabTintMode,
            activeTextColor: preferencesStore.bentoActiveTabTextColor,
            inactiveTextColor: preferencesStore.bentoInactiveTabTextColor,
            tabHeight: CGFloat(preferencesStore.bentoTabBarHeight),
            tabBarPadding: CGFloat(preferencesStore.bentoTabBarPadding),
            panePadding: CGFloat(preferencesStore.bentoPanePadding),
            verticalBarWidth: CGFloat(preferencesStore.bentoTabBarWidth),
            iconRailWidth: CGFloat(preferencesStore.bentoIconRailWidth)
        )
    }

    func currentTabBarLayoutConfig(
        for preset: BentoPreset?,
        reserveOverride: Bool? = nil,
        heightOverride: CGFloat? = nil
    ) -> BentoTabBarLayoutConfig {
        let reserve = reserveOverride ?? preferencesStore.bentoReserveTabBarSpace
        let effectivePlacement: PresetTabBarPlacement = {
            if preferencesStore.bentoSinglePaneVerticalTabs,
               preferencesStore.bentoTabBarPlacement == .top,
               preset?.rootNode.allPaneIDs.count == 1 {
                return .left
            }
            return preferencesStore.bentoTabBarPlacement
        }()
        return BentoTabBarLayoutConfig(
            placement: effectivePlacement,
            displayMode: preferencesStore.bentoTabBarDisplayMode,
            tabBarHeight: heightOverride ?? CGFloat(preferencesStore.bentoTabBarHeight),
            verticalBarWidth: CGFloat(preferencesStore.bentoTabBarWidth),
            iconRailWidth: CGFloat(preferencesStore.bentoIconRailWidth),
            reserveTabBarSpace: reserve,
            autoHideTabBar: preferencesStore.bentoAutoHideTabBar,
            panePadding: CGFloat(preferencesStore.bentoPanePadding),
            tabBarPadding: CGFloat(preferencesStore.bentoTabBarPadding)
        )
    }

    func syncPresetTabOverlayAppearance() {
        presetPaneTabOverlayController.tabBarPlacement = preferencesStore.bentoTabBarPlacement
        presetPaneTabOverlayController.tabBarDisplayMode = preferencesStore.bentoTabBarDisplayMode
        presetPaneTabOverlayController.hideSingleWindowTabBar = preferencesStore.bentoHideSingleWindowTabBar
        presetPaneTabOverlayController.autoHideTabBar = preferencesStore.bentoAutoHideTabBar
        presetPaneTabOverlayController.showEmptyPaneCloseButton = preferencesStore.bentoShowEmptyPaneCloseButton
        presetPaneTabOverlayController.language = preferencesStore.languageOverride
        presetPaneTabOverlayController.visualStyle = currentTabBarVisualStyle()
    }

    public func syncBentoPresetHotkeys() {
        let bindings: [(presetID: UUID, combo: ShortcutKeyCombo)] = tabbedPresetStore.allPresets().compactMap { preset in
            guard let combo = preset.hotkey else { return nil }
            return (preset.id, combo)
        }
        hotkeyRouter.syncBentoPresetHotkeys(bindings)
    }

    public func syncSavedWorkspaceHotkeys() {
        let bindings: [(setupID: UUID, combo: ShortcutKeyCombo)] = savedSetupLibrary.allSetups().compactMap { setup in
            guard let rec = setup.hotkey else { return nil }
            let combo = ShortcutKeyCombo(
                keyCode: rec.keyCode,
                modifiers: ShortcutModifiers(rawValue: rec.modifiersRawValue)
            )
            return (setup.id, combo)
        }
        hotkeyRouter.syncSavedWorkspaceHotkeys(bindings)
    }

    func openNativeSplitPair(inGroup groupID: UUID, left: WindowID, right: WindowID) {
        guard let group = nativeTabGroupController.group(id: groupID) else { return }
        let monitor = activeNonMirroredMonitors().first(where: { $0.frame.intersects(group.frame) })
            ?? activeNonMirroredMonitors().first
        let availableWidth = monitor?.visibleFrame.width ?? group.frame.width
        guard let outcome = try? nativeTabGroupController.openSplitPair(
            leftWindowID: left,
            rightWindowID: right,
            inGroup: groupID,
            availableWidth: availableWidth,
            minCombinedWidth: 640
        ) else {
            return
        }
        let frames = NativeTabGroupController.resolvedSplitFrames(for: outcome.pair, in: outcome.group.frame)
        Task { @MainActor [weak self] in
            await self?.applyTargetFrames([
                outcome.pair.leftWindowID: frames.left,
                outcome.pair.rightWindowID: frames.right
            ])
        }
        refreshNativeTabGroupStrips()
    }

    func performReflowAsGrid() async {
        guard !desktopExposureMonitor.isExposureActive,
              let active = stageManager.activeStage else {
            return
        }
        let monitors = activeNonMirroredMonitors()
        guard let targetMonitor = activeFocusedWindowID().flatMap({ activeMonitor(for: $0) })
            ?? monitors.first(where: \.isMain)
            ?? monitors.first else {
            return
        }
        let targetStage = stageManager.activeStage(forDisplayKey: targetMonitor.stableKey) ?? active
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: targetMonitor.stableKey, stageMode: targetStage.mode)

        if effectiveMode == .tabbedLayout {
            guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: targetMonitor.stableKey, effectiveMode: effectiveMode),
                  !config.preset.isLockedStructure,
                  config.preset.rootNode.paneCount > 1 else {
                return
            }
            let basePreset = tabbedPresetStore.assignedPreset(for: targetStage.id)
                ?? tabbedPresetStore.allPresets().first
                ?? config.preset
            var updatedPreset = isolatedEditablePreset(from: basePreset, forStageID: targetStage.id)
            guard (try? bentoSolver.reflowAsGrid(in: &updatedPreset)) != nil,
                  updatedPreset.rootNode.record != basePreset.rootNode.record else {
                return
            }
            pushUndoSnapshot(reason: "reflowAsGrid", for: targetStage)
            try? tabbedPresetStore.upsertPreset(updatedPreset, persist: true)
            try? tabbedPresetStore.assignPreset(updatedPreset.id, to: targetStage.id, persist: true)
            syncLastKnownBentoPreset(updatedPreset, primaryStageID: targetStage.id)
            await retileActiveStage(forceInNativeMode: false, recordUndo: false)
            return
        }

        // Native BSP grid reflow
        let sdKey = StageDisplayKey(stageID: targetStage.id, displayKey: targetMonitor.stableKey)
        let trackedByID = Dictionary(windowTracker.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        let windowIDs: [WindowID] = if let existingTree = tileTreesByStageDisplay[sdKey], !existingTree.allWindowIDs.isEmpty {
            existingTree.allWindowIDs
        } else {
            targetStage.windows.compactMap { wid in
                guard let tracked = trackedByID[wid],
                      resolvedMonitor(for: tracked, in: monitors)?.stableKey == targetMonitor.stableKey else {
                    return nil
                }
                let decision = windowBehaviorRules.evaluate(
                    WindowLayoutCandidate(trackedWindow: tracked),
                    stageMode: effectiveMode,
                    displayStableKey: targetMonitor.stableKey
                )
                return decision.isTileEligible ? wid : nil
            }
        }
        guard !windowIDs.isEmpty else { return }
        let gridNode = Self.balancedGridTileNode(for: windowIDs)
        let newTree = TileTreeRoot(
            stageID: targetStage.id,
            displayStableKey: targetMonitor.stableKey,
            root: gridNode,
            focusedWindowID: windowIDs.first
        )
        pushUndoSnapshot(reason: "reflowAsGrid", for: targetStage)
        tileTreesByStageDisplay[sdKey] = newTree
        let (safeArea, gap) = effectiveLayoutSafeArea(for: targetMonitor)
        let tileRect = effectiveTileGridCanvasRect(for: sdKey, effectiveMode: effectiveMode, in: safeArea)
        let targets = tileEngine.resolveFrames(tree: newTree, in: tileRect, gap: gap)
        await applyTargetFrames(targets)
        refreshActiveOverlaysFromStoredState()
    }

    private static func balancedGridTileNode(for windowIDs: [WindowID]) -> TileNode {
        precondition(!windowIDs.isEmpty)
        if windowIDs.count == 1 {
            return .leaf(WindowLeaf(windowID: windowIDs[0]))
        }
        let colCount = Int(ceil(sqrt(Double(windowIDs.count))))
        var rows: [TileNode] = []
        var idx = 0
        while idx < windowIDs.count {
            let end = min(idx + colCount, windowIDs.count)
            let rowLeaves = windowIDs[idx..<end].map { TileNode.leaf(WindowLeaf(windowID: $0)) }
            rows.append(equalSplitTileNode(rowLeaves, axis: .horizontal))
            idx = end
        }
        return equalSplitTileNode(rows, axis: .vertical)
    }

    internal static func equalSplitTileNode(_ nodes: [TileNode], axis: TileSplitAxis) -> TileNode {
        if nodes.count == 1 {
            return nodes[0]
        }
        let mid = nodes.count / 2
        let first = equalSplitTileNode(Array(nodes[..<mid]), axis: axis)
        let second = equalSplitTileNode(Array(nodes[mid...]), axis: axis)
        let ratio = CGFloat(mid) / CGFloat(nodes.count)
        return .split(SplitNode(axis: axis, ratio: ratio, first: first, second: second))
    }

    func performRaiseFloats() async {
        guard !desktopExposureMonitor.isExposureActive,
              let active = stageManager.activeStage else {
            return
        }
        struct RaiseFloatCandidate {
            let windowID: WindowID
            let pid: pid_t
            let stageID: StageID
            let displayKey: String
        }

        let trackedByID = Dictionary(windowTracker.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        let monitors = activeNonMirroredMonitors()
        let selfPID = ProcessInfo.processInfo.processIdentifier

        var seenWindowIDs = Set<WindowID>()
        var candidates: [RaiseFloatCandidate] = []

        for mon in monitors {
            let monStage = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? active
            let effMode = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: monStage.mode)
            let sdKey = StageDisplayKey(stageID: monStage.id, displayKey: mon.stableKey)

            switch effMode {
            case .tabbedLayout, .bentoBox:
                let rawAssignedWIDs: Set<WindowID>?
                if let paneMap = bentoPaneStatesByStageDisplay[sdKey],
                   !paneMap.isEmpty {
                    rawAssignedWIDs = Set(paneMap.values.flatMap(\.windowIDs))
                        .union(retainedMinimizedTabWindowIDs)
                        .union(retainedParkedTabWindowIDs)
                } else if let tree = tileTreesByStageDisplay[sdKey],
                          !tree.allWindowIDs.isEmpty {
                    rawAssignedWIDs = Set(tree.allWindowIDs)
                } else {
                    rawAssignedWIDs = nil
                }
                let assignedWIDs = rawAssignedWIDs?.filter { wid in
                    guard let tracked = trackedByID[wid] else { return true }
                    let decision = windowBehaviorRules.evaluate(
                        WindowLayoutCandidate(trackedWindow: tracked),
                        stageMode: effMode,
                        displayStableKey: mon.stableKey
                    )
                    return decision.disposition != .float
                }

                if let assignedWIDs {
                    let overviewFloats = collectOverviewFloatingWindows(
                        for: monStage,
                        on: mon,
                        monitors: monitors,
                        trackedByID: trackedByID,
                        assignedPaneWindowIDs: assignedWIDs
                    )
                    // Overview sorts most-recently-focused first; reverse so the highest-priority float lands on top.
                    for item in overviewFloats.reversed() where seenWindowIDs.insert(item.windowID).inserted {
                        candidates.append(
                            RaiseFloatCandidate(
                                windowID: item.windowID,
                                pid: item.pid,
                                stageID: monStage.id,
                                displayKey: mon.stableKey
                            )
                        )
                    }
                } else {
                    for wid in monStage.windows where !retainedMinimizedTabWindowIDs.contains(wid) && !retainedParkedTabWindowIDs.contains(wid) && seenWindowIDs.insert(wid).inserted {
                        guard let tracked = trackedByID[wid],
                              tracked.pid != selfPID,
                              !tracked.isFullscreen else {
                            continue
                        }
                        if monitors.count > 1,
                           let resolvedKey = resolvedMonitor(for: tracked, in: monitors)?.stableKey,
                           resolvedKey != mon.stableKey {
                            continue
                        }
                        let decision = windowBehaviorRules.evaluate(
                            WindowLayoutCandidate(trackedWindow: tracked),
                            stageMode: effMode,
                            displayStableKey: mon.stableKey
                        )
                        if decision.disposition == .float || decision.disposition == .ignoreTile || decision.disposition == .center {
                            candidates.append(
                                RaiseFloatCandidate(
                                    windowID: wid,
                                    pid: tracked.pid,
                                    stageID: monStage.id,
                                    displayKey: mon.stableKey
                                )
                            )
                        }
                    }
                }

            case .native:
                for wid in monStage.windows where seenWindowIDs.insert(wid).inserted {
                    guard let tracked = trackedByID[wid],
                          tracked.pid != selfPID,
                          !tracked.isFullscreen else {
                        continue
                    }
                    if monitors.count > 1,
                       let resolvedKey = resolvedMonitor(for: tracked, in: monitors)?.stableKey,
                       resolvedKey != mon.stableKey {
                        continue
                    }
                    let decision = windowBehaviorRules.evaluate(
                        WindowLayoutCandidate(trackedWindow: tracked),
                        stageMode: effMode,
                        displayStableKey: mon.stableKey
                    )
                    if decision.disposition == .float {
                        candidates.append(
                            RaiseFloatCandidate(
                                windowID: wid,
                                pid: tracked.pid,
                                stageID: monStage.id,
                                displayKey: mon.stableKey
                            )
                        )
                    }
                }
            }
        }

        guard !candidates.isEmpty else {
            OpenStageLog.layout.info("performRaiseFloats: no floating windows matched on active display stage(s).")
            return
        }

        OpenStageLog.layout.info("performRaiseFloats: raising \(candidates.count) floating window(s).")
        cancelPendingPostAnimationRaise()

        let allFloatingWIDs = Set(candidates.map(\.windowID))
        var samePIDMinimizedByPID: [pid_t: [WindowID]] = [:]

        for candidate in candidates {
            if runtimeConfiguration.orderPanelsOnScreen,
               candidate.pid == selfPID,
               let selfWindow = NSApp?.windows.first(where: {
                   $0.windowNumber == Int(candidate.windowID.rawValue) && !($0 is NSPanel)
               }) {
                selfWindow.orderFront(nil)
                continue
            }

            let prep = prepareTabStackWindowForActivation(candidate.windowID)
            let ownerPID = prep.ownerPID ?? (candidate.pid > 0 ? candidate.pid : nil)
            if prep.wasTrackedParked, let pid = ownerPID, pid > 0 {
                let targetFrame = prep.restoredParkedFrame
                    ?? unclampedTabContentFrameByWindowID[candidate.windowID].map(PersistedRect.init)
                    ?? stageManager.stageContaining(windowID: candidate.windowID)?.windowRecords[candidate.windowID]?.lastKnownFrame
                if let orig = targetFrame {
                    _ = await completeTabStackUnpark(candidate.windowID, pid: pid, originalFrame: orig, expectedEpoch: prep.epoch)
                }
            }
            let needsUnminimize = prep.wasTrackedMinimized || (trackedByID[candidate.windowID]?.isMinimized == true)
            if needsUnminimize, let pid = ownerPID, pid > 0 {
                await windowAccessibility.unminimizeWindow(candidate.windowID, pid: pid)
            }
            if prep.didUnhideApplication {
                let visibility = collectActiveMonitorTabStackVisibilitySets()
                let visibilitySync = syncTabStackInactiveVisibility(
                    activeWindows: visibility.active.union(allFloatingWIDs),
                    inactiveWindows: visibility.inactive.subtracting(allFloatingWIDs)
                )
                if let visibilityTask = visibilitySync.task {
                    await visibilityTask.value
                }
                if let pid = ownerPID, let minimized = visibilitySync.minimizedByPID[pid], !minimized.isEmpty {
                    samePIDMinimizedByPID[pid] = Array(Set((samePIDMinimizedByPID[pid] ?? []) + minimized))
                }
            }
            await stageManager.ensureWindowVisible(candidate.windowID, wasRecentlyUnhidden: prep.didUnhideApplication)
            if runtimeConfiguration.orderPanelsOnScreen,
               let pid = ownerPID ?? WindowAccessibility.liveWindowServerPIDLookup(candidate.windowID),
               pid > 0,
               let app = NSRunningApplication(processIdentifier: pid),
               !app.isTerminated {
                if app.isHidden {
                    _ = app.unhide()
                }
                NSApp?.yieldActivation(to: app)
                _ = app.activate()
                await windowAccessibility.setApplicationFrontmost(pid: pid)
            }
            try? await windowAccessibility.raiseWindow(candidate.windowID)
        }

        if let topFloat = candidates.last {
            if runtimeConfiguration.orderPanelsOnScreen,
               topFloat.pid == selfPID,
               let selfWindow = NSApp?.windows.first(where: {
                   $0.windowNumber == Int(topFloat.windowID.rawValue) && !($0 is NSPanel)
               }) {
                NSApp?.activate()
                selfWindow.makeKeyAndOrderFront(nil)
            } else {
                let topPID = (topFloat.pid > 0 ? topFloat.pid : nil)
                    ?? trackedByID[topFloat.windowID]?.pid
                    ?? (runtimeConfiguration.orderPanelsOnScreen ? WindowAccessibility.liveWindowServerPIDLookup(topFloat.windowID) : nil)
                if runtimeConfiguration.orderPanelsOnScreen,
                   let pid = topPID,
                   pid > 0,
                   let app = NSRunningApplication(processIdentifier: pid),
                   !app.isTerminated {
                    NSApp?.yieldActivation(to: app)
                    _ = app.activate()
                    await windowAccessibility.setApplicationFrontmost(pid: pid)
                }
                try? await windowAccessibility.focusWindow(topFloat.windowID)
                stageManager.recordFocusedWindow(topFloat.windowID, inStageID: topFloat.stageID, displayKey: topFloat.displayKey)
                if let pid = topPID, pid > 0, let minimized = samePIDMinimizedByPID[pid], !minimized.isEmpty {
                    schedulePostSamePIDMinimizeFocusSettle(
                        activeWindowID: topFloat.windowID,
                        pid: pid,
                        minimizedWindowIDs: minimized
                    )
                }
            }
        }

        presetPaneTabOverlayController.syncPanelZOrderRelativeToActiveWindows()
    }

    func cleanupNativeTilingAndRestoreFrames() async {
        guard !preferencesStore.tilingAutoBSPEnabled else { return }
        let monitors = activeNonMirroredMonitors()
        var stagesToRestore: [Stage] = []
        var seenStageIDs = Set<StageID>()
        var restoredDisplayKeys = Set<String>()
        for mon in monitors {
            guard let stage = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? stageManager.activeStage else {
                continue
            }
            let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: stage.mode)
            if effectiveMode == .native {
                let sdKey = StageDisplayKey(stageID: stage.id, displayKey: mon.stableKey)
                tileTreesByStageDisplay.removeValue(forKey: sdKey)
                clearManagedSubwindowState(forStageID: stage.id, displayKey: mon.stableKey)
                restoredDisplayKeys.insert(mon.stableKey)
                if seenStageIDs.insert(stage.id).inserted {
                    stagesToRestore.append(stage)
                }
            }
        }
        refreshActiveOverlaysFromStoredState()
        for stage in stagesToRestore {
            await restoreSavedNativeFramesIfNeeded(for: stage)
        }
        let restoredStageWindowIDs = Set(stagesToRestore.flatMap(\.windows))
        var groupTargets: [WindowID: CGRect] = [:]
        for group in nativeTabGroupController.allGroups() {
            let trimmedKey = group.displayStableKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let groupOnRestoredDisplay = trimmedKey.isEmpty
                || trimmedKey == "default"
                || restoredDisplayKeys.contains(trimmedKey)
            let touchesRestoredStage = group.windowIDs.contains(where: { restoredStageWindowIDs.contains($0) })
            if groupOnRestoredDisplay,
               touchesRestoredStage,
               let sync = try? nativeTabGroupController.syncGroupFrame(group.id, to: group.frame) {
                for mutation in sync.mutations where restoredStageWindowIDs.contains(mutation.windowID) {
                    groupTargets[mutation.windowID] = mutation.frame
                }
            }
        }
        if !groupTargets.isEmpty {
            await applyTargetFrames(groupTargets)
        }
    }

    func resolvedPresetAndTabConfig(
        for stage: Stage,
        displayKey: String? = nil,
        effectiveMode: DefaultWindowMode? = nil
    ) -> (preset: BentoPreset, reserveTabBarSpace: Bool, tabBarHeight: CGFloat)? {
        guard var preset = tabbedPresetStore.assignedPreset(for: stage.id) ?? tabbedPresetStore.allPresets().first else {
            return nil
        }
        if let displayKey,
           let overrideBounds = canvasBoundsOverrideByStageDisplay[StageDisplayKey(stageID: stage.id, displayKey: displayKey)] {
            preset.canvasBounds = BentoPreset.clampCanvasBounds(overrideBounds)
        } else if displayKey == nil,
                  let overrideBounds = canvasBoundsOverrideByStage[stage.id] {
            preset.canvasBounds = BentoPreset.clampCanvasBounds(overrideBounds)
        }
        let mode = effectiveMode ?? stage.mode
        let reserveTabs = mode == .tabbedLayout ? true : preferencesStore.bentoReserveTabBarSpace
        let height = mode == .tabbedLayout
            ? max(30, CGFloat(preferencesStore.bentoTabBarHeight))
            : CGFloat(preferencesStore.bentoTabBarHeight)
        return (preset, reserveTabs, height)
    }

    func captureNativeFramesIfNeeded(for stage: Stage, displayKeyFilter: String? = nil) {
        let monitors = activeNonMirroredMonitors()
        let trackedByID = Dictionary(windowTracker.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        let frames = framesSnapshot(for: stage).filter { wid, _ in
            let monitor: MonitorSnapshot?
            if let tracked = trackedByID[wid] {
                monitor = resolvedMonitor(for: tracked, in: monitors)
            } else if let key = stage.windowRecords[wid]?.displayKey {
                monitor = monitors.first(where: { $0.stableKey == key })
            } else {
                monitor = nil
            }
            if let displayKeyFilter {
                return monitor?.stableKey == displayKeyFilter
            }
            guard let monitor else { return true }
            return windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: stage.mode) != .native
        }
        guard !frames.isEmpty else { return }
        if var existing = savedNativeFramesByStage[stage.id] {
            for (wid, rect) in frames where existing[wid] == nil {
                existing[wid] = rect
            }
            savedNativeFramesByStage[stage.id] = existing
        } else {
            savedNativeFramesByStage[stage.id] = frames
        }
    }

    func clearLayoutState(forStageID stageID: StageID) {
        for key in tileTreesByStageDisplay.keys where key.stageID == stageID {
            tileTreesByStageDisplay.removeValue(forKey: key)
        }
        for key in bentoPaneStatesByStageDisplay.keys where key.stageID == stageID {
            bentoPaneStatesByStageDisplay.removeValue(forKey: key)
        }
        for key in zoomedPaneIDByStageDisplay.keys where key.stageID == stageID {
            zoomedPaneIDByStageDisplay.removeValue(forKey: key)
        }
        for key in Array(canvasBoundsOverrideByStageDisplay.keys) where key.stageID == stageID {
            canvasBoundsOverrideByStageDisplay.removeValue(forKey: key)
        }
        for key in Array(pendingSplitResizeUndoBySDKey.keys) where key.stageID == stageID {
            pendingSplitResizeUndoBySDKey.removeValue(forKey: key)
        }
        clearManagedSubwindowState(forStageID: stageID)
    }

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

    func restoreSavedNativeFramesIfNeeded(for stage: Stage) async {
        guard !desktopExposureMonitor.isExposureActive,
              var saved = savedNativeFramesByStage[stage.id],
              !saved.isEmpty else {
            return
        }
        let groupedWindowIDs = Set(nativeTabGroupController.allGroups().flatMap(\.windowIDs))
        let monitors = activeNonMirroredMonitors()
        let trackedByID = Dictionary(windowTracker.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        var toRestore: [WindowID: CGRect] = [:]
        for (wid, rect) in saved {
            if groupedWindowIDs.contains(wid) {
                saved.removeValue(forKey: wid)
                continue
            }
            let monitor: MonitorSnapshot?
            if let tracked = trackedByID[wid] {
                monitor = resolvedMonitor(for: tracked, in: monitors)
            } else if let key = stage.windowRecords[wid]?.displayKey {
                monitor = monitors.first(where: { $0.stableKey == key }) ?? monitors.first(where: \.isMain) ?? monitors.first
            } else {
                monitor = monitors.first(where: \.isMain) ?? monitors.first
            }
            if let monitor {
                let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: stage.mode)
                guard effectiveMode == .native, !preferencesStore.tilingAutoBSPEnabled else {
                    continue
                }
                if monitors.count > 1,
                   let savedMon = monitorManager.monitor(containingCGRect: rect),
                   savedMon.stableKey != monitor.stableKey,
                   monitors.contains(where: { $0.stableKey == savedMon.stableKey }),
                   !monitor.frame.intersects(rect) {
                    saved.removeValue(forKey: wid)
                    continue
                }
            }
            toRestore[wid] = rect
            saved.removeValue(forKey: wid)
        }
        if saved.isEmpty {
            savedNativeFramesByStage.removeValue(forKey: stage.id)
        } else {
            savedNativeFramesByStage[stage.id] = saved
        }
        if !toRestore.isEmpty {
            await applyTargetFrames(toRestore)
        }
    }

    func applyActiveStageMode(_ newMode: DefaultWindowMode) async {
        guard let active = focusedTargetStage() else { return }
        let oldMode = active.mode
        suppressStageModeEventRetile = true
        try? stageManager.setStageMode(id: active.id, mode: newMode)
        suppressStageModeEventRetile = false
        lastKnownStageModes[active.id] = newMode
        await handleStageModeTransition(stageID: active.id, oldMode: oldMode, newMode: newMode)
    }

    func handleActivatedStageLayout(_ switchedStage: Stage) async {
        guard !desktopExposureMonitor.isExposureActive else {
            return
        }
        let isActiveOnAnyDisplay = (switchedStage.id == stageManager.activeStageID)
            || stageManager.activeStageIDByDisplay.values.contains(switchedStage.id)
        guard isActiveOnAnyDisplay else { return }
        lastActivatedStageUptimeByID[switchedStage.id] = ProcessInfo.processInfo.systemUptime

        let initialMonitors = activeNonMirroredMonitors()
        let usesTabbedOnActiveMonitor = initialMonitors.isEmpty
            ? (switchedStage.mode == .tabbedLayout)
            : initialMonitors.contains { monitor in
                let monStage = stageManager.activeStage(forDisplayKey: monitor.stableKey) ?? switchedStage
                return windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: monStage.mode) == .tabbedLayout
            }
        let didPrePresentOverlays = (lastPreSwitchedOverlayStageID == switchedStage.id)
        lastPreSwitchedOverlayStageID = nil
        if !didPrePresentOverlays
            && usesTabbedOnActiveMonitor
            && bentoPaneStatesByStageDisplay.keys.contains(where: { $0.stageID == switchedStage.id }) {
            refreshActiveOverlaysFromStoredState()
        }

        if runtimeConfiguration.orderPanelsOnScreen && NSApp != nil {
            let inactiveTabIDs = collectTabStackVisibilitySets(forStageID: switchedStage.id).inactive
            var unminimizedAny = false
            for wid in switchedStage.windows where !inactiveTabIDs.contains(wid) {
                let tracked = windowTracker.window(for: wid)
                let record = switchedStage.windowRecords[wid]
                let isMin = tracked?.isMinimized ?? record?.isMinimized ?? false
                let isFS = tracked?.isFullscreen ?? record?.isNativeFullScreen ?? false
                if isMin && !isFS {
                    let pid = tracked?.pid ?? record?.pid
                    recordTabStackUnminimizeInitiated(for: wid)
                    await windowAccessibility.unminimizeWindow(wid, pid: pid)
                    unminimizedAny = true
                }
            }
            if unminimizedAny {
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled, !isShutDown else { return }
                await windowTracker.refreshAll()
            }
        }
        guard !Task.isCancelled, !isShutDown, stageManager.isStageVisibleOnAnyDisplay(switchedStage.id) else {
            return
        }

        let monitors = activeNonMirroredMonitors()
        var restoredStages = Set<StageID>()
        for monitor in monitors {
            let stageForMon = stageManager.activeStage(forDisplayKey: monitor.stableKey) ?? switchedStage
            let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: stageForMon.mode)
            if effectiveMode == .native && !preferencesStore.tilingAutoBSPEnabled {
                let key = StageDisplayKey(stageID: stageForMon.id, displayKey: monitor.stableKey)
                tileTreesByStageDisplay.removeValue(forKey: key)
                bentoPaneStatesByStageDisplay.removeValue(forKey: key)
                clearManagedSubwindowState(forStageID: stageForMon.id, displayKey: monitor.stableKey)
            }
            if restoredStages.insert(stageForMon.id).inserted {
                await restoreSavedNativeFramesIfNeeded(for: stageForMon)
            }
        }
        if restoredStages.isEmpty {
            if switchedStage.mode == .native && !preferencesStore.tilingAutoBSPEnabled {
                clearManagedSubwindowState(forStageID: switchedStage.id)
            }
            await restoreSavedNativeFramesIfNeeded(for: switchedStage)
        }
        if !pendingPaneTabBlueprintsBySDKey.isEmpty || !pendingStageWindowBlueprintsByStageID.isEmpty {
            _ = await claimPendingRebootBlueprintsIfNeeded(for: windowTracker.windows)
        }
        if shouldAutoRetileAnyActiveMonitor() {
            lastRetileStructureSignature = nil
            await retileActiveStage(forceInNativeMode: false, recordUndo: false, activateFocusedTab: true)
            if didPrePresentOverlays {
                scheduleActiveTabThumbnailPrewarm()
            }
            schedulePostSwitchLayoutSettleIfNeeded(stageID: switchedStage.id)
        } else {
            restoreAllTabStackHiddenWindows()
            lastRetileStructureSignature = currentLayoutSignature()
            refreshNativeTabGroupStrips()
        }
    }

    func schedulePostSwitchLayoutSettleIfNeeded(stageID: StageID) {
        postSwitchLayoutSettleTask?.cancel()
        postSwitchLayoutSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard let self,
                  !Task.isCancelled,
                  !self.isShutDown,
                  !self.stageManager.isSwitching,
                  !self.isDragInteractionActive,
                  self.stageManager.isStageVisibleOnAnyDisplay(stageID),
                  self.shouldAutoRetileAnyActiveMonitor() else {
                return
            }
            await self.windowTracker.refreshAll()
            guard !Task.isCancelled,
                  !self.isShutDown,
                  !self.stageManager.isSwitching,
                  self.stageManager.isStageVisibleOnAnyDisplay(stageID) else {
                return
            }
            if !self.pendingPaneTabBlueprintsBySDKey.isEmpty || !self.pendingStageWindowBlueprintsByStageID.isEmpty {
                _ = await self.claimPendingRebootBlueprintsIfNeeded(for: self.windowTracker.windows)
            }
            let needsResnap = (self.currentLayoutSignature() != self.lastRetileStructureSignature)
                || self.hasPostSwitchPaneFrameMismatch(for: stageID)
            if needsResnap {
                self.lastRetileStructureSignature = nil
                await self.retileActiveStage(forceInNativeMode: false, recordUndo: false, activateFocusedTab: false)
            } else if !self.suppressAttachedSubwindowRebalance && !self.isActiveWindowManagementDragInProgress() {
                let stageTargets = self.managedPaneTargetsByWindowID.values.filter {
                    $0.stageID == stageID && $0.effectiveMode != .native
                }
                if !stageTargets.isEmpty {
                    await self.healManagedTargetsWithAttachedSubwindowsIfNeeded(targets: Array(stageTargets))
                }
            }
        }
    }

    private func hasPostSwitchPaneFrameMismatch(for stageID: StageID) -> Bool {
        let monitors = activeNonMirroredMonitors()
        guard let stage = stageManager.stage(for: stageID) else { return false }
        for mon in monitors {
            let monStage = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? stage
            guard monStage.id == stageID else { continue }
            let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: monStage.mode)
            guard effectiveMode == .tabbedLayout || effectiveMode == .bentoBox,
                  let paneStates = bentoPaneStatesByStageDisplay[StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)],
                  let config = resolvedPresetAndTabConfig(for: monStage, displayKey: mon.stableKey, effectiveMode: effectiveMode) else {
                continue
            }
            let (safeArea, gap) = effectiveLayoutSafeArea(for: mon)
            let solved = bentoSolver.solve(
                preset: config.preset,
                in: safeArea,
                gap: gap,
                paneStates: paneStates,
                tabBarConfig: currentTabBarLayoutConfig(
                    for: config.preset,
                    reserveOverride: config.reserveTabBarSpace,
                    heightOverride: config.tabBarHeight
                )
            )
            for mutation in solved.windowMutations {
                guard let live = windowTracker.window(for: mutation.windowID),
                      !live.isMinimized,
                      !live.isHiddenByApp else {
                    continue
                }
                if abs(live.frame.origin.x - mutation.frame.origin.x) > 4
                    || abs(live.frame.origin.y - mutation.frame.origin.y) > 4
                    || abs(live.frame.width - mutation.frame.width) > 4
                    || abs(live.frame.height - mutation.frame.height) > 4 {
                    return true
                }
            }
        }
        return false
    }

    func handleStageModeTransition(
        stageID: StageID,
        oldMode: DefaultWindowMode,
        newMode: DefaultWindowMode
    ) async {
        let isActiveOnAnyDisplay = (stageID == stageManager.activeStageID)
            || stageManager.activeStageIDByDisplay.values.contains(stageID)
        guard !isShutDown,
              isActiveOnAnyDisplay,
              !desktopExposureMonitor.isExposureActive,
              let targetStage = stageManager.stage(for: stageID) else {
            return
        }
        if oldMode == .native && newMode != .native {
            captureNativeFramesIfNeeded(for: targetStage)
        }
        switch newMode {
        case .native:
            if !isPerformingLayoutUndo && oldMode != .native {
                pushUndoSnapshot(reason: "setMode:native", for: targetStage, stageModeOverride: oldMode)
            }
            var convertedGroupFrames: [WindowID: CGRect] = [:]
            if preferencesStore.nativeStackEnabled
                && !preferencesStore.tilingAutoBSPEnabled
                && oldMode == .tabbedLayout {
                convertedGroupFrames = convertTabStackPanesToNativeGroups(for: targetStage)
            }
            for key in zoomedPaneIDByStageDisplay.keys where key.stageID == stageID {
                zoomedPaneIDByStageDisplay.removeValue(forKey: key)
            }
            for key in Array(canvasBoundsOverrideByStageDisplay.keys) where key.stageID == stageID {
                canvasBoundsOverrideByStageDisplay.removeValue(forKey: key)
            }
            if !preferencesStore.tilingAutoBSPEnabled {
                let nativeMonitors = activeNonMirroredMonitors()
                if nativeMonitors.isEmpty {
                    clearManagedSubwindowState(forStageID: stageID)
                } else {
                    for monitor in nativeMonitors {
                        let stageForMonID = (stageManager.activeStage(forDisplayKey: monitor.stableKey) ?? targetStage).id
                        if stageForMonID == stageID,
                           windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: .native) == .native {
                            let key = StageDisplayKey(stageID: stageID, displayKey: monitor.stableKey)
                            tileTreesByStageDisplay.removeValue(forKey: key)
                            bentoPaneStatesByStageDisplay.removeValue(forKey: key)
                            clearManagedSubwindowState(forStageID: stageID, displayKey: monitor.stableKey)
                        }
                    }
                }
            }
            await restoreSavedNativeFramesIfNeeded(for: targetStage)
            if !convertedGroupFrames.isEmpty {
                await applyTargetFrames(convertedGroupFrames)
            }
            refreshNativeTabGroupStrips()
            let hasNonNativeActiveMonitor = activeNonMirroredMonitors().contains { mon in
                let monStage = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? targetStage
                return windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: monStage.mode) != .native
            }
            if hasNonNativeActiveMonitor {
                await retileActiveStage(forceInNativeMode: false, recordUndo: false)
            } else {
                restoreAllTabStackHiddenWindows()
                presetPaneTabOverlayController.dismiss()
                tabStackDropOverlayController.dismiss()
                bspResizeOverlayController.dismiss()
                bspResizeGhostOverlayController.dismiss()
                snapOverlayController.dismiss()
                tileToastController.dismiss()
                windowHighlightOverlayController.dismiss()
                menuBarHoverTooltipPresenter.dismiss()
                overlayToRealPaneID.removeAll()
                overlayToRealSplitID.removeAll()
                lastRetileStructureSignature = currentLayoutSignature()
            }
        case .bentoBox, .tabbedLayout:
            if newMode == .tabbedLayout {
                if preferencesStore.nativeStackEnabled && oldMode == .native {
                    convertNativeGroupsToTabStackPanes(for: targetStage)
                }
            } else if newMode == .bentoBox {
                dissolveNativeGroupsForBentoMode(for: targetStage)
            }
            for key in zoomedPaneIDByStageDisplay.keys where key.stageID == stageID {
                zoomedPaneIDByStageDisplay.removeValue(forKey: key)
            }
            await ensureLiveDesktopWindowsTracked()
            let shouldRecordUndo = !isPerformingLayoutUndo
            await retileActiveStage(
                forceInNativeMode: false,
                recordUndo: shouldRecordUndo,
                undoTargetStage: targetStage,
                stageModeOverrideForActive: shouldRecordUndo ? oldMode : nil,
                seedUnassignedWindows: true
            )
        }
    }

    /// Converts multi-tab TabStack panes in `stage` into NativeStack `NativeTabGroup`s losslessly (#14).
    @discardableResult
    func convertTabStackPanesToNativeGroups(
        for stage: Stage,
        displayKeyFilter: String? = nil
    ) -> [WindowID: CGRect] {
        var convertedFrames: [WindowID: CGRect] = [:]
        let normalizedFilter = displayKeyFilter?.trimmingCharacters(in: .whitespacesAndNewlines)
        let monitors = activeNonMirroredMonitors().filter { mon in
            if let normalizedFilter {
                return mon.stableKey.trimmingCharacters(in: .whitespacesAndNewlines) == normalizedFilter
            }
            return windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: stage.mode) == .native
        }
        for mon in monitors {
            let sdKey = StageDisplayKey(stageID: stage.id, displayKey: mon.stableKey)
            guard let paneStates = bentoPaneStatesByStageDisplay[sdKey] else { continue }
            let config = resolvedPresetAndTabConfig(for: stage, displayKey: mon.stableKey, effectiveMode: .tabbedLayout)
            let (safeArea, gap) = effectiveLayoutSafeArea(for: mon)
            let solved = config.map {
                bentoSolver.solve(
                    preset: $0.preset,
                    in: safeArea,
                    gap: gap,
                    paneStates: paneStates,
                    tabBarConfig: currentTabBarLayoutConfig(
                        for: $0.preset,
                        reserveOverride: $0.reserveTabBarSpace,
                        heightOverride: $0.tabBarHeight
                    )
                )
            }
            for (_, paneState) in paneStates where paneState.windowIDs.count >= 2 {
                let paneFrame = solved?.panes.first(where: { $0.id == paneState.id })?.frame ?? mon.visibleFrame
                if let group = try? nativeTabGroupController.createGroup(
                    windowIDs: paneState.windowIDs,
                    frame: paneFrame,
                    displayStableKey: mon.stableKey,
                    activeWindowID: paneState.activeWindowID
                ) {
                    for wid in group.windowIDs {
                        convertedFrames[wid] = group.frame
                        restoreTabStackAlphaAndUnhide(wid)
                    }
                }
            }
        }
        return convertedFrames
    }

    /// Converts NativeStack `NativeTabGroup`s belonging to `stage` into TabStack pane assignments losslessly (#14).
    func convertNativeGroupsToTabStackPanes(
        for stage: Stage,
        displayKeyFilter: String? = nil
    ) {
        let stageSet = Set(stage.windows)
        let normalizedFilter = displayKeyFilter?.trimmingCharacters(in: .whitespacesAndNewlines)
        let monitors = activeNonMirroredMonitors()
        let monitorsByKey = Dictionary(monitors.map { ($0.stableKey, $0) }, uniquingKeysWith: { first, _ in first })
        let groups = nativeTabGroupController.allGroups().filter { group in
            guard group.windowIDs.contains(where: { stageSet.contains($0) }) else {
                return false
            }
            if let normalizedFilter {
                return group.displayStableKey.trimmingCharacters(in: .whitespacesAndNewlines) == normalizedFilter
            }
            if let mon = monitorsByKey[group.displayStableKey] {
                return windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: stage.mode) == .tabbedLayout
            }
            return true
        }
        guard !groups.isEmpty else { return }
        guard let config = resolvedPresetAndTabConfig(for: stage, displayKey: normalizedFilter, effectiveMode: .tabbedLayout) else {
            for group in groups {
                for wid in group.windowIDs where stageSet.contains(wid) {
                    _ = try? nativeTabGroupController.removeWindow(wid)
                }
            }
            refreshNativeTabGroupStrips()
            return
        }
        let descriptors = config.preset.rootNode.allPaneDescriptors()
        guard !descriptors.isEmpty else {
            for group in groups {
                for wid in group.windowIDs where stageSet.contains(wid) {
                    _ = try? nativeTabGroupController.removeWindow(wid)
                }
            }
            refreshNativeTabGroupStrips()
            return
        }

        var touchedMonitorsBySDKey: [StageDisplayKey: MonitorSnapshot] = [:]
        for (idx, group) in groups.enumerated() {
            let targetMon = monitors.first(where: { $0.stableKey == group.displayStableKey })
                ?? monitors.first(where: { $0.frame.intersects(group.frame) })
                ?? monitors.first
            guard let targetMon else { continue }
            let sdKey = StageDisplayKey(stageID: stage.id, displayKey: targetMon.stableKey)
            touchedMonitorsBySDKey[sdKey] = targetMon
            var paneStates = bentoPaneStatesByStageDisplay[sdKey] ?? bentoSolver.initialPaneStates(for: config.preset)
            let desc = descriptors[idx % descriptors.count]
            var state = paneStates[desc.id] ?? BentoPaneRuntimeState(id: desc.id, title: desc.title, pinnedBundleIDs: desc.pinnedBundleIDs)
            for wid in group.windowIDs where !paneStates.values.contains(where: { $0.windowIDs.contains(wid) }) {
                state.windowIDs.append(wid)
            }
            if let active = group.activeWindowID, let idx = state.windowIDs.firstIndex(of: active) {
                state.activeTabIndex = idx
                state.recordMRUFocus(active)
            }
            state.syncLauncherState()
            paneStates[desc.id] = state
            bentoPaneStatesByStageDisplay[sdKey] = paneStates
            for wid in group.windowIDs {
                _ = try? nativeTabGroupController.removeWindow(wid)
            }
        }
        let trackedByID = Dictionary(windowTracker.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        for (sdKey, mon) in touchedMonitorsBySDKey {
            guard var paneStates = bentoPaneStatesByStageDisplay[sdKey] else { continue }
            var assigned = Set(paneStates.values.flatMap(\.windowIDs))
            for wid in stage.windows where !assigned.contains(wid) {
                guard let tracked = trackedByID[wid],
                      resolvedMonitor(for: tracked, in: monitors)?.stableKey == mon.stableKey,
                      !tracked.isFullscreen,
                      !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: wid) else {
                    continue
                }
                let decision = windowBehaviorRules.evaluate(
                    WindowLayoutCandidate(trackedWindow: tracked),
                    stageMode: .tabbedLayout,
                    displayStableKey: mon.stableKey
                )
                guard decision.isTileEligible else { continue }
                guard let emptyDesc = descriptors.first(where: { (paneStates[$0.id]?.windowIDs.isEmpty ?? true) }) else {
                    break
                }
                var emptyState = paneStates[emptyDesc.id]
                    ?? BentoPaneRuntimeState(id: emptyDesc.id, title: emptyDesc.title, pinnedBundleIDs: emptyDesc.pinnedBundleIDs)
                emptyState.windowIDs.append(wid)
                emptyState.activeTabIndex = 0
                emptyState.recordMRUFocus(wid)
                emptyState.syncLauncherState()
                paneStates[emptyDesc.id] = emptyState
                assigned.insert(wid)
            }
            bentoPaneStatesByStageDisplay[sdKey] = paneStates
        }
        refreshNativeTabGroupStrips()
    }

    /// Dissolves `NativeTabGroup`s belonging to `stage` on `.bentoBox` displays (or a single display) and dismisses orphaned strips (R2-C).
    func dissolveNativeGroupsForBentoMode(
        for stage: Stage,
        displayKeyFilter: String? = nil
    ) {
        let stageSet = Set(stage.windows)
        let normalizedFilter = displayKeyFilter?.trimmingCharacters(in: .whitespacesAndNewlines)
        let monitorsByKey = Dictionary(
            activeNonMirroredMonitors().map { ($0.stableKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let groups = nativeTabGroupController.allGroups().filter { group in
            guard group.windowIDs.contains(where: { stageSet.contains($0) }) else {
                return false
            }
            if let normalizedFilter {
                return group.displayStableKey.trimmingCharacters(in: .whitespacesAndNewlines) == normalizedFilter
            }
            if monitorsByKey[group.displayStableKey] != nil {
                return windowBehaviorRules.resolvedDisplayMode(
                    for: group.displayStableKey,
                    stageMode: .bentoBox
                ) != .native
            }
            return true
        }
        for group in groups {
            for wid in group.windowIDs where stageSet.contains(wid) {
                _ = try? nativeTabGroupController.removeWindow(wid)
            }
        }
        refreshNativeTabGroupStrips()
    }

    func handleDisplayModeOverrideChanged(displayKey: String) async {
        guard !desktopExposureMonitor.isExposureActive,
              let active = stageManager.activeStage else {
            return
        }
        let stageForMon = stageManager.activeStage(forDisplayKey: displayKey) ?? active
        let effMode = windowBehaviorRules.resolvedDisplayMode(for: displayKey, stageMode: stageForMon.mode)
        let key = StageDisplayKey(stageID: stageForMon.id, displayKey: displayKey)
        zoomedPaneIDByStageDisplay.removeValue(forKey: key)

        switch effMode {
        case .native:
            var convertedGroupFrames: [WindowID: CGRect] = [:]
            if preferencesStore.nativeStackEnabled
                && !preferencesStore.tilingAutoBSPEnabled
                && bentoPaneStatesByStageDisplay[key] != nil {
                convertedGroupFrames = convertTabStackPanesToNativeGroups(
                    for: stageForMon,
                    displayKeyFilter: displayKey
                )
            }
            if !preferencesStore.tilingAutoBSPEnabled {
                tileTreesByStageDisplay.removeValue(forKey: key)
                bentoPaneStatesByStageDisplay.removeValue(forKey: key)
                clearManagedSubwindowState(forStageID: stageForMon.id, displayKey: displayKey)
                await restoreSavedNativeFramesIfNeeded(for: stageForMon)
            }
            if !convertedGroupFrames.isEmpty {
                await applyTargetFrames(convertedGroupFrames)
            }
            refreshNativeTabGroupStrips()
        case .bentoBox:
            captureNativeFramesIfNeeded(for: stageForMon, displayKeyFilter: displayKey)
            dissolveNativeGroupsForBentoMode(for: stageForMon, displayKeyFilter: displayKey)
            await ensureLiveDesktopWindowsTracked()
        case .tabbedLayout:
            captureNativeFramesIfNeeded(for: stageForMon, displayKeyFilter: displayKey)
            if preferencesStore.nativeStackEnabled {
                convertNativeGroupsToTabStackPanes(for: stageForMon, displayKeyFilter: displayKey)
            } else {
                dissolveNativeGroupsForBentoMode(for: stageForMon, displayKeyFilter: displayKey)
            }
            await ensureLiveDesktopWindowsTracked()
        }

        if shouldAutoRetileAnyActiveMonitor() {
            await retileActiveStage(forceInNativeMode: false, recordUndo: false)
        } else {
            restoreAllTabStackHiddenWindows()
            presetPaneTabOverlayController.dismiss()
            tabStackDropOverlayController.dismiss()
            bspResizeOverlayController.dismiss()
            bspResizeGhostOverlayController.dismiss()
            snapOverlayController.dismiss()
            tileToastController.dismiss()
            windowHighlightOverlayController.dismiss()
            menuBarHoverTooltipPresenter.dismiss()
            overlayToRealPaneID.removeAll()
            overlayToRealSplitID.removeAll()
            lastRetileStructureSignature = currentLayoutSignature()
            refreshNativeTabGroupStrips()
        }
    }

    func shouldAutoRetileAnyActiveMonitor() -> Bool {
        guard let active = stageManager.activeStage else { return false }
        if preferencesStore.tilingAutoBSPEnabled {
            return true
        }
        let monitors = activeNonMirroredMonitors()
        if monitors.isEmpty {
            return active.mode != .native
        }
        for monitor in monitors {
            let stageForMonitor = stageManager.activeStage(forDisplayKey: monitor.stableKey) ?? active
            if windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: stageForMonitor.mode) != .native {
                return true
            }
        }
        return false
    }

    func currentLayoutSignature() -> StageLayoutSignature? {
        guard let active = stageManager.activeStage else { return nil }
        let monitors = activeNonMirroredMonitors()
        let trackedByID = Dictionary(windowTracker.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        let monitorStates: [StageLayoutSignature.MonitorState] = monitors.map { mon in
            let stageForMon = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? active
            let (safeArea, gap) = effectiveLayoutSafeArea(for: mon)
            let effMode = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: stageForMon.mode)
            return StageLayoutSignature.MonitorState(
                displayKey: mon.stableKey,
                stageID: stageForMon.id,
                stageMode: stageForMon.mode,
                effectiveMode: effMode,
                safeArea: safeArea,
                gap: gap
            )
        }
        var windowStates: [StageLayoutSignature.WindowState] = []
        var seenWindowIDs = Set<WindowID>()
        for mon in monitors {
            let stageForMon = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? active
            for wid in stageForMon.windows {
                guard let tracked = trackedByID[wid],
                      resolvedMonitor(for: tracked, in: monitors)?.stableKey == mon.stableKey,
                      seenWindowIDs.insert(wid).inserted else {
                    continue
                }
                let effMode = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: stageForMon.mode)
                let hiddenOverride: Bool? = isWindowAppHiddenByTabStack(windowID: wid, pid: tracked.pid) ? false : nil
                let minimizedOverride: Bool? = isWindowMinimizedByTabStack(wid) ? false : nil
                let decision = windowBehaviorRules.evaluate(
                    WindowLayoutCandidate(
                        trackedWindow: tracked,
                        isHiddenByAppOverride: hiddenOverride,
                        isMinimizedOverride: minimizedOverride
                    ),
                    stageMode: effMode,
                    displayStableKey: mon.stableKey
                )
                windowStates.append(
                    StageLayoutSignature.WindowState(
                        windowID: wid,
                        displayKey: mon.stableKey,
                        isMinimized: minimizedOverride ?? tracked.isMinimized,
                        isFullscreen: tracked.isFullscreen,
                        isHiddenByApp: hiddenOverride ?? tracked.isHiddenByApp,
                        disposition: decision.disposition
                    )
                )
            }
        }
        return StageLayoutSignature(
            stageID: active.id,
            stageMode: active.mode,
            autoBSPEnabled: preferencesStore.tilingAutoBSPEnabled,
            monitors: monitorStates,
            windows: windowStates
        )
    }

    func scheduleAutoRetile(delayMilliseconds: Int = 100) {
        autoRetileTask?.cancel()
        autoRetileTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            guard let self, !Task.isCancelled else { return }
            await self.executeDebouncedAutoRetile()
        }
    }

    func executeDebouncedAutoRetile() async {
        guard !Task.isCancelled else {
            return
        }
        autoRetileTask = nil
        guard !desktopExposureMonitor.isExposureActive,
              !stageManager.isSwitching,
              !isDragInteractionActive,
              bspResizeOverlayController.draggingSplitID == nil else {
            if shouldAutoRetileAnyActiveMonitor() {
                scheduleAutoRetile(delayMilliseconds: 100)
            }
            return
        }
        if tileAnimator.isAnimating || animationMailbox.metrics.hasPending {
            scheduleAutoRetile(delayMilliseconds: 100)
            return
        }
        guard shouldAutoRetileAnyActiveMonitor() else {
            return
        }
        if let signature = currentLayoutSignature(),
           signature == lastRetileStructureSignature {
            return
        }
        await retileActiveStage(forceInNativeMode: false, recordUndo: false)
    }

    static func disambiguatedOverlayUUID(
        base: UUID,
        displayKey: String,
        isPrimaryGroup: Bool,
        used: inout Set<UUID>
    ) -> UUID {
        if isPrimaryGroup && !used.contains(base) {
            used.insert(base)
            return base
        }
        var bytes = base.uuid
        var h1: UInt64 = 0xcbf29ce484222325
        for byte in displayKey.utf8 {
            h1 ^= UInt64(byte)
            h1 &*= 0x100000001b3
        }
        var h2: UInt64 = 0x84222325cbf29ce4
        for byte in displayKey.utf8.reversed() {
            h2 ^= UInt64(byte)
            h2 &*= 0x100000001b3
        }
        withUnsafeMutableBytes(of: &bytes) { raw in
            for i in 0..<8 {
                raw[i] ^= UInt8((h1 >> (i * 8)) & 0xFF)
                raw[8 + i] ^= UInt8((h2 >> (i * 8)) & 0xFF)
            }
            raw[6] = (raw[6] & 0x0F) | 0x40
            raw[8] = (raw[8] & 0x3F) | 0x80
        }
        var candidate = UUID(uuid: bytes)
        while used.contains(candidate) {
            var nextBytes = candidate.uuid
            nextBytes.15 &+= 1
            candidate = UUID(uuid: nextBytes)
        }
        used.insert(candidate)
        return candidate
    }

    private func focusedFloatingWindowID(
        in stage: Stage,
        on monitor: MonitorSnapshot,
        allMonitors: [MonitorSnapshot],
        trackedByID: [WindowID: TrackedWindow],
        managedWindowIDs: Set<WindowID>,
        inactiveTabWindowIDs: Set<WindowID>,
        requireStageMembership: Bool
    ) -> WindowID? {
        let pendingOverviewFloat = activePendingOverviewFloatingWindowID(
            forStageID: stage.id,
            displayKey: monitor.stableKey
        )
        let rawFocusedOnMonitor = stage.focusedWindowByDisplay[monitor.stableKey] ?? stage.focusedWindowID
        let candidate: WindowID?
        if let pendingOverviewFloat {
            candidate = pendingOverviewFloat
        } else if requireStageMembership {
            if let live = windowTracker.focusedWindowID, stage.windows.contains(live) {
                candidate = live
            } else {
                candidate = rawFocusedOnMonitor
            }
        } else {
            candidate = windowTracker.focusedWindowID ?? rawFocusedOnMonitor
        }
        guard let wid = candidate,
              (!requireStageMembership || stage.windows.contains(wid)),
              !managedWindowIDs.contains(wid),
              !inactiveTabWindowIDs.contains(wid),
              let tracked = trackedByID[wid],
              (wid == pendingOverviewFloat || (!tracked.isMinimized && !tracked.isHiddenByApp)) else {
            return nil
        }
        let sameStageCandidates: [(windowID: WindowID, pid: pid_t, frame: CGRect)] = stage.windows.compactMap { stageWID in
            guard let window = trackedByID[stageWID],
                  !window.isMinimized,
                  !window.isHiddenByApp else {
                return nil
            }
            return (window.windowID, window.pid, window.frame)
        }
        if isRightDockedAttachedSubwindow(
            wid,
            pid: tracked.pid,
            candidateFrame: tracked.frame,
            sameStageCandidates: sameStageCandidates,
            alreadyAssignedIDs: managedWindowIDs
        ) {
            return nil
        }
        if allMonitors.count > 1,
           let monKey = resolvedMonitor(for: tracked, in: allMonitors)?.stableKey,
           monKey != monitor.stableKey {
            return nil
        }
        return wid
    }

    func layoutCandidateForRetile(
        for tracked: TrackedWindow,
        in stage: Stage? = nil
    ) -> WindowLayoutCandidate {
        let isTabStackAppHidden = isWindowAppHiddenByTabStack(windowID: tracked.windowID, pid: tracked.pid)
        let hasUnhiddenSiblingForPID: Bool = tracked.isHiddenByApp && windowTracker.windows.contains {
            $0.pid == tracked.pid && $0.windowID != tracked.windowID && !$0.isHiddenByApp
        }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let isStageSwitchRecovering: Bool = {
            if let stage {
                if let activatedAt = lastActivatedStageUptimeByID[stage.id],
                   (nowUptime - activatedAt) <= 3.0 {
                    return true
                }
                if stage.id == stageManager.activeStageID,
                   stageManager.lastSwitchCompletedUptime > 0,
                   (nowUptime - stageManager.lastSwitchCompletedUptime) <= 3.0 {
                    return true
                }
            }
            return stageManager.wasPIDRecentlyUnhiddenByOpenStage(tracked.pid, within: 3.0)
        }()
        let hiddenOverride: Bool? = (isTabStackAppHidden || hasUnhiddenSiblingForPID || isStageSwitchRecovering)
            ? false
            : ((runtimeConfiguration.orderPanelsOnScreen && tracked.isHiddenByApp && NSApp != nil)
                ? (NSRunningApplication(processIdentifier: tracked.pid)?.isHidden == false ? false : nil)
                : nil)
        let isTabStackMinimized = isWindowMinimizedByTabStack(tracked.windowID)
        let recordExplicitlyMinimized = stage?.windowRecords[tracked.windowID]?.isMinimized == true
        let minimizedOverride: Bool? = (isTabStackMinimized
            || (tracked.isMinimized
                && (liveWindowVisibilityController.wasWindowRecentlyUnminimized(tracked.windowID, within: 1.5)
                    || wasWindowRecentlyUnminimizedByTabStack(tracked.windowID, within: 3.5)
                    || (isStageSwitchRecovering && !recordExplicitlyMinimized))))
            ? false
            : nil
        return WindowLayoutCandidate(
            trackedWindow: tracked,
            isHiddenByAppOverride: hiddenOverride,
            isMinimizedOverride: minimizedOverride
        )
    }

    func retileActiveStage(
        forceInNativeMode: Bool = false,
        recordUndo: Bool = true,
        undoTargetStage: Stage? = nil,
        stageModeOverrideForActive: DefaultWindowMode? = nil,
        activateFocusedTab: Bool = false,
        seedUnassignedWindows: Bool = false
    ) async {
        autoRetileTask?.cancel()
        autoRetileTask = nil
        if windowTracker.isPausedForPermissionLoss || isDockDesktopExposureActive {
            if windowTracker.isPausedForPermissionLoss {
                lastRetileStructureSignature = nil
            }
            presetPaneTabOverlayController.hideForStageTransition()
            bspResizeOverlayController.dismiss()
            bspResizeGhostOverlayController.dismiss()
            nativeTabGroupStripOverlayController.dismiss()
            OpenStageLog.app.debug("Skipping retileActiveStage while AX is paused for permission loss or Dock exposure is active.")
            return
        }
        if desktopExposureMonitor.activeState == .nativeFullscreenTransition {
            presetPaneTabOverlayController.prepareForNativeFullscreenSpace(
                evictPanelIDsOnFullscreenSpace: fullscreenLeakedOverlayPanelIDs()
            )
            bspResizeOverlayController.dismiss()
            bspResizeGhostOverlayController.dismiss()
            nativeTabGroupStripOverlayController.dismiss()
            OpenStageLog.app.debug("Skipping retileActiveStage during Space transition; keeping desktop tab panels warm.")
            return
        }
        let allMonitors = activeNonMirroredMonitors()
        let isAnyFullscreen = isAnyDisplayOrFocusedWindowInNativeFullscreen()
        let monitors: [MonitorSnapshot]
        if isAnyFullscreen {
            let desktopMonitors = verifiedDesktopMonitorsDuringFullscreen(from: allMonitors)
            guard !desktopMonitors.isEmpty else {
                presetPaneTabOverlayController.prepareForNativeFullscreenSpace(
                    evictPanelIDsOnFullscreenSpace: fullscreenLeakedOverlayPanelIDs()
                )
                bspResizeOverlayController.dismiss()
                bspResizeGhostOverlayController.dismiss()
                nativeTabGroupStripOverlayController.dismiss()
                OpenStageLog.app.debug("Skipping retileActiveStage while native fullscreen Space is active; keeping desktop tab panels warm.")
                return
            }
            monitors = desktopMonitors
        } else {
            monitors = allMonitors
        }
        guard let active = stageManager.activeStage else { return }
        guard let primaryMonitor = monitors.first(where: \.isMain) ?? monitors.first else {
            return
        }

        let trackedByID = Dictionary(windowTracker.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        var candidatesByDisplay: [String: [WindowLayoutCandidate]] = [:]
        var activeDisplayStageByKey: [String: Stage] = [:]
        for mon in monitors {
            let stageForMon = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? active
            activeDisplayStageByKey[mon.stableKey] = stageForMon
            for wid in stageForMon.windows {
                guard let tracked = trackedByID[wid],
                      resolvedMonitor(for: tracked, in: monitors)?.stableKey == mon.stableKey else {
                    continue
                }
                candidatesByDisplay[mon.stableKey, default: []].append(
                    layoutCandidateForRetile(for: tracked, in: stageForMon)
                )
            }
        }

        var stagesWithLayoutMonitors = Set(
            candidatesByDisplay.keys.compactMap { activeDisplayStageByKey[$0]?.id }
        )
        var orderedMonitorGroups: [(monitor: MonitorSnapshot, stage: Stage, candidates: [WindowLayoutCandidate])] = []
        for mon in monitors {
            let stageForMon = activeDisplayStageByKey[mon.stableKey] ?? active
            if let groupCandidates = candidatesByDisplay[mon.stableKey] {
                orderedMonitorGroups.append((monitor: mon, stage: stageForMon, candidates: groupCandidates))
            } else {
                let effMode = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: stageForMon.mode)
                if (effMode == .tabbedLayout || effMode == .bentoBox)
                    && (stageForMon.mode == .native || stagesWithLayoutMonitors.insert(stageForMon.id).inserted) {
                    orderedMonitorGroups.append((monitor: mon, stage: stageForMon, candidates: []))
                }
            }
        }
        if orderedMonitorGroups.isEmpty {
            let primaryStage = activeDisplayStageByKey[primaryMonitor.stableKey] ?? active
            let primaryMode = windowBehaviorRules.resolvedDisplayMode(for: primaryMonitor.stableKey, stageMode: primaryStage.mode)
            if primaryMode != .native || forceInNativeMode || preferencesStore.tilingAutoBSPEnabled {
                orderedMonitorGroups.append((monitor: primaryMonitor, stage: primaryStage, candidates: []))
            } else {
                for mon in monitors where mon.stableKey != primaryMonitor.stableKey {
                    let stageForMon = activeDisplayStageByKey[mon.stableKey] ?? active
                    let effMode = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: stageForMon.mode)
                    if effMode != .native {
                        orderedMonitorGroups.append((monitor: mon, stage: stageForMon, candidates: []))
                    }
                }
            }
        }

        let undoStage = undoTargetStage ?? active
        let willTileAnyMonitor = monitors.contains { mon in
            let monStage = activeDisplayStageByKey[mon.stableKey] ?? active
            let eff = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: monStage.mode)
            return eff != .native || forceInNativeMode || preferencesStore.tilingAutoBSPEnabled
        }
        if recordUndo && willTileAnyMonitor {
            var bentoPresetOverride: BentoPreset?
            if let currentActivePreset = tabbedPresetStore.assignedPreset(for: undoStage.id) ?? tabbedPresetStore.allPresets().first,
               let previousPresetID = lastKnownBentoPresetIDByStage[undoStage.id],
               previousPresetID != currentActivePreset.id {
                bentoPresetOverride = tabbedPresetStore.preset(id: previousPresetID)
                    ?? lastKnownBentoPresetByStage[undoStage.id]
            }
            pushUndoSnapshot(
                reason: "retile",
                for: undoStage,
                stageModeOverride: stageModeOverrideForActive,
                bentoPresetOverride: bentoPresetOverride
            )
        }

        var seenStageIDs = Set<StageID>()
        var allActiveStages: [Stage] = []
        if seenStageIDs.insert(active.id).inserted {
            allActiveStages.append(active)
        }
        for mon in monitors {
            let monStage = activeDisplayStageByKey[mon.stableKey] ?? active
            if seenStageIDs.insert(monStage.id).inserted {
                allActiveStages.append(monStage)
            }
        }
        for stage in allActiveStages {
            let hasBentoOrTabbedOnAnyMonitor = monitors.contains { mon in
                let monStage = activeDisplayStageByKey[mon.stableKey] ?? active
                guard monStage.id == stage.id else { return false }
                let eff = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: stage.mode)
                return eff == .bentoBox || eff == .tabbedLayout
            }
            if hasBentoOrTabbedOnAnyMonitor,
               let activePreset = tabbedPresetStore.assignedPreset(for: stage.id) ?? tabbedPresetStore.allPresets().first {
                let previousPresetID = lastKnownBentoPresetIDByStage[stage.id]
                if let previousPresetID, previousPresetID != activePreset.id {
                    let previousPreset = lastKnownBentoPresetByStage[stage.id]
                        ?? tabbedPresetStore.preset(id: previousPresetID)
                    for key in Array(bentoPaneStatesByStageDisplay.keys) where key.stageID == stage.id {
                        if let oldStates = bentoPaneStatesByStageDisplay[key] {
                            bentoPaneStatesByStageDisplay[key] = bentoSolver.migratePaneStates(
                                from: oldStates,
                                oldPreset: previousPreset,
                                to: activePreset
                            )
                        }
                    }
                }
                lastKnownBentoPresetIDByStage[stage.id] = activePreset.id
                lastKnownBentoPresetByStage[stage.id] = activePreset
            }
        }

        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitorManager.connectedMonitors())
        var combinedPanes: [BentoSolvedPane] = []
        var combinedPlacementByPaneID: [UUID: PresetTabBarPlacement] = [:]
        var combinedSinglePaneIDs = Set<UUID>()
        var combinedBentoHandles: [BentoSplitHandle] = []
        var combinedResizeHandles: [TileSplitHandle] = []
        var allTargets: [WindowID: CGRect] = [:]
        var retiledManagedTargets: [WindowID: ManagedWindowTarget] = [:]
        var retiledDisplayKeys = Set<String>()
        var activePaneRaiseSpecs: [(stageID: StageID, orderedActiveWindows: [WindowID], focusedWindowID: WindowID?)] = []
        var tabStackActiveWindowIDs = Set<WindowID>()
        var tabStackInactiveWindowIDs = Set<WindowID>()
        var newOverlayToRealPane: [UUID: (displayKey: String, realPaneID: UUID)] = [:]
        var newOverlayToRealSplit: [UUID: (displayKey: String, realSplitID: UUID)] = [:]
        var newUnclampedContentFrames: [WindowID: CGRect] = [:]
        var usedPaneIDs = Set<UUID>()
        var usedSplitIDs = Set<UUID>()
        var lastPresetID = tabbedPresetStore.assignedPresetID(for: active.id) ?? UUID()
        var resolvedZoomedOverlayPaneID: UUID?
        var hasAnyUnlockedBento = false
        var hasAnyTabbed = false

        for (groupIdx, group) in orderedMonitorGroups.enumerated() {
            let mon = group.monitor
            let stage = group.stage
            let isFirstGroup = (groupIdx == 0)
            let sdKey = StageDisplayKey(stageID: stage.id, displayKey: mon.stableKey)
            retiledDisplayKeys.insert(mon.stableKey)
            let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: stage.mode)
            let (safeArea, gap) = effectiveLayoutSafeArea(for: mon)

            switch effectiveMode {
            case .native, .bentoBox:
                bentoPaneStatesByStageDisplay.removeValue(forKey: sdKey)
                if effectiveMode == .native {
                    guard forceInNativeMode || preferencesStore.tilingAutoBSPEnabled else {
                        tileTreesByStageDisplay.removeValue(forKey: sdKey)
                        continue
                    }
                }
                captureNativeFramesIfNeeded(for: stage, displayKeyFilter: mon.stableKey)
                let bentoStageCandidates: [(windowID: WindowID, pid: pid_t, frame: CGRect)] = group.candidates.compactMap { c in
                    guard let tracked = trackedByID[c.windowID] else { return nil }
                    return (tracked.windowID, tracked.pid, tracked.frame)
                }
                let alreadyBentoAssigned = Set(tileTreesByStageDisplay[sdKey]?.allWindowIDs ?? [])
                let eligible = group.candidates.compactMap { candidate -> WindowID? in
                    guard windowBehaviorRules.evaluate(candidate, stageMode: effectiveMode, displayStableKey: mon.stableKey).isTileEligible else {
                        return nil
                    }
                    if let tracked = trackedByID[candidate.windowID],
                       isRightDockedAttachedSubwindow(
                           tracked.windowID,
                           pid: tracked.pid,
                           candidateFrame: tracked.frame,
                           sameStageCandidates: bentoStageCandidates,
                           alreadyAssignedIDs: alreadyBentoAssigned
                       ) {
                        return nil
                    }
                    return candidate.windowID
                }
                let focusedCandidate = preferencesStore.tilingPreferFocusedLeaf
                    ? (stage.focusedWindowByDisplay[mon.stableKey] ?? stage.focusedWindowID)
                    : nil
                let orderedEligible: [WindowID]
                if let focusedCandidate, let idx = eligible.firstIndex(of: focusedCandidate), idx != 0 {
                    var reordered = eligible
                    reordered.remove(at: idx)
                    reordered.insert(focusedCandidate, at: 0)
                    orderedEligible = reordered
                } else {
                    orderedEligible = eligible
                }
                let tileRect = effectiveTileGridCanvasRect(for: sdKey, effectiveMode: effectiveMode, in: safeArea)
                let tree: TileTreeRoot
                if !forceInNativeMode,
                   let existingTree = tileTreesByStageDisplay[sdKey],
                   existingTree.root != nil {
                    let reconcileEligible: [WindowID]
                    if !seedUnassignedWindows && preferencesStore.tabStackNewWindowPlacement == .keepFloating {
                        let existingWindowSet = Set(existingTree.allWindowIDs)
                        reconcileEligible = orderedEligible.filter { existingWindowSet.contains($0) }
                    } else {
                        reconcileEligible = orderedEligible
                    }
                    var reconciled = autoBSPPlanner.reconcile(
                        existing: existingTree,
                        eligibleWindows: reconcileEligible,
                        safeArea: tileRect,
                        gap: gap
                    )
                    if let focusedCandidate, reconciled.allWindowIDs.contains(focusedCandidate) {
                        reconciled.focusedWindowID = focusedCandidate
                    }
                    tree = reconciled
                } else {
                    tree = autoBSPPlanner.buildBalanced(
                        windowIDs: orderedEligible,
                        stageID: stage.id,
                        displayStableKey: mon.stableKey,
                        safeArea: tileRect,
                        gap: gap
                    )
                }
                tileTreesByStageDisplay[sdKey] = tree
                let solved = tileEngine.resolveFrames(tree: tree, in: tileRect, gap: gap)
                for (wid, frame) in solved {
                    allTargets[wid] = frame
                    if effectiveMode == .bentoBox, let pid = trackedByID[wid]?.pid {
                        retiledManagedTargets[wid] = ManagedWindowTarget(
                            windowID: wid,
                            pid: pid,
                            stageID: stage.id,
                            displayKey: mon.stableKey,
                            monitorSafeArea: mon.safeAreaFrame,
                            targetPaneFrame: frame,
                            effectiveMode: effectiveMode
                        )
                    }
                }
                let tiledWindows = tree.allWindowIDs
                if effectiveMode == .bentoBox, !tiledWindows.isEmpty {
                    let focusedOnMonitor = stage.focusedWindowByDisplay[mon.stableKey] ?? stage.focusedWindowID
                    if let floatingFocused = focusedFloatingWindowID(
                        in: stage,
                        on: mon,
                        allMonitors: monitors,
                        trackedByID: trackedByID,
                        managedWindowIDs: Set(tiledWindows),
                        inactiveTabWindowIDs: [],
                        requireStageMembership: activateFocusedTab
                    ) {
                        if activateFocusedTab {
                            activePaneRaiseSpecs.append((
                                stageID: stage.id,
                                orderedActiveWindows: tiledWindows + [floatingFocused],
                                focusedWindowID: floatingFocused
                            ))
                        }
                    } else {
                        activePaneRaiseSpecs.append((
                            stageID: stage.id,
                            orderedActiveWindows: tiledWindows,
                            focusedWindowID: focusedOnMonitor
                        ))
                    }
                }
                let handles = tileEngine.resolveSplits(
                    tree: tree,
                    in: tileRect,
                    gap: gap,
                    dividerThickness: CGFloat(preferencesStore.tilingDividerThickness)
                )
                for handle in handles {
                    let overlaySplitID = Self.disambiguatedOverlayUUID(
                        base: handle.splitID,
                        displayKey: mon.stableKey,
                        isPrimaryGroup: isFirstGroup,
                        used: &usedSplitIDs
                    )
                    newOverlayToRealSplit[overlaySplitID] = (mon.stableKey, handle.splitID)
                    combinedResizeHandles.append(
                        TileSplitHandle(
                            splitID: overlaySplitID,
                            axis: handle.axis,
                            ratio: handle.ratio,
                            containerFrame: handle.containerFrame,
                            dividerFrame: handle.dividerFrame,
                            firstFrame: handle.firstFrame,
                            secondFrame: handle.secondFrame
                        )
                    )
                }

            case .tabbedLayout:
                hasAnyTabbed = true
                tileTreesByStageDisplay.removeValue(forKey: sdKey)
                captureNativeFramesIfNeeded(for: stage, displayKeyFilter: mon.stableKey)
                guard let config = resolvedPresetAndTabConfig(for: stage, displayKey: mon.stableKey, effectiveMode: effectiveMode) else {
                    continue
                }
                lastPresetID = config.preset.id
                if !config.preset.isLockedStructure {
                    hasAnyUnlockedBento = true
                }

                let validPaneIDs = Set(config.preset.rootNode.allPaneIDs)
                if let zoomedID = zoomedPaneIDByStageDisplay[sdKey], !validPaneIDs.contains(zoomedID) {
                    zoomedPaneIDByStageDisplay.removeValue(forKey: sdKey)
                }
                var paneStates = bentoPaneStatesByStageDisplay[sdKey] ?? bentoSolver.initialPaneStates(for: config.preset)
                paneStates = paneStates.filter { validPaneIDs.contains($0.key) }
                if paneStates.isEmpty {
                    paneStates = bentoSolver.initialPaneStates(for: config.preset)
                } else {
                    for descriptor in config.preset.rootNode.allPaneDescriptors() {
                        if var existing = paneStates[descriptor.id] {
                            existing.title = descriptor.title
                            existing.pinnedBundleIDs = descriptor.pinnedBundleIDs
                            existing.launcherState.suggestedBundleIDs = descriptor.pinnedBundleIDs
                            paneStates[descriptor.id] = existing
                        } else {
                            paneStates[descriptor.id] = BentoPaneRuntimeState(
                                id: descriptor.id,
                                title: descriptor.title,
                                windowIDs: [],
                                activeTabIndex: descriptor.activeTabIndex,
                                pinnedBundleIDs: descriptor.pinnedBundleIDs
                            )
                        }
                    }
                }

                let tabbedStageCandidates: [(windowID: WindowID, pid: pid_t, frame: CGRect)] = group.candidates.compactMap { c in
                    guard let tracked = trackedByID[c.windowID] else { return nil }
                    return (tracked.windowID, tracked.pid, tracked.frame)
                }
                let alreadyPaneAssigned = Set(paneStates.values.flatMap(\.windowIDs))
                let eligiblePairs: [(windowID: WindowID, bundleID: String?)] = group.candidates.compactMap { candidate in
                    let decision = windowBehaviorRules.evaluate(candidate, stageMode: effectiveMode, displayStableKey: mon.stableKey)
                    guard decision.isTileEligible else { return nil }
                    if let tracked = trackedByID[candidate.windowID],
                       isRightDockedAttachedSubwindow(
                           tracked.windowID,
                           pid: tracked.pid,
                           candidateFrame: tracked.frame,
                           sameStageCandidates: tabbedStageCandidates,
                           alreadyAssignedIDs: alreadyPaneAssigned
                       ) {
                        return nil
                    }
                    return (candidate.windowID, candidate.bundleIdentifier)
                }
                if !eligiblePairs.isEmpty {
                    dismissedEmptyTabStageDisplays.remove(sdKey)
                }
                let stageNowUptime = ProcessInfo.processInfo.systemUptime
                let isStageRecentlyActivated = (lastActivatedStageUptimeByID[stage.id].map {
                    (stageNowUptime - $0) <= 3.0
                } ?? false) || (stage.id == stageManager.activeStageID
                    && stageManager.lastSwitchCompletedUptime > 0
                    && (stageNowUptime - stageManager.lastSwitchCompletedUptime) <= 3.0)
                // Preserve exact pane & tab slot when a recently unhidden app (e.g. WeChat/Qt) re-materializes
                // its main window under a new CGWindowID while its previous ID is absent from AX.
                do {
                    var assignedBeforeInPlace = Set(paneStates.values.flatMap(\.windowIDs))
                    let eligibleIDSet = Set(eligiblePairs.map(\.windowID))
                    for (newWID, rawBid) in eligiblePairs where !assignedBeforeInPlace.contains(newWID) {
                        guard let newTracked = trackedByID[newWID],
                              isStageRecentlyActivated
                                || stageManager.wasPIDRecentlyUnhiddenByOpenStage(newTracked.pid, within: 3.0) else {
                            continue
                        }
                        if preferencesStore.tabStackNewWindowPlacement == .keepFloating,
                           !isExplicitlyManagedByRuleOrOverride(newTracked, stageMode: stage.mode, displayKey: mon.stableKey),
                           pidOwnsOtherLiveManagedWindow(
                               pid: newTracked.pid,
                               excludingWindowID: newWID,
                               inStageID: nil
                           ) {
                            continue
                        }
                        let normalizedNewBundle = rawBid?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .lowercased()
                        var replaced = false
                        for paneID in paneStates.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
                            guard var state = paneStates[paneID] else { continue }
                            if let oldIdx = state.windowIDs.firstIndex(where: { oldWID in
                                guard trackedByID[oldWID] == nil, !eligibleIDSet.contains(oldWID),
                                      let oldRecord = stage.windowRecords[oldWID] else {
                                    return false
                                }
                                if oldRecord.pid > 0 && oldRecord.pid == newTracked.pid {
                                    return true
                                }
                                if let normalizedNewBundle, !normalizedNewBundle.isEmpty {
                                    let oldBundle = oldRecord.bundleIdentifier
                                        .trimmingCharacters(in: .whitespacesAndNewlines)
                                        .lowercased()
                                    return oldBundle == normalizedNewBundle
                                }
                                return false
                            }) {
                                let oldWID = state.windowIDs[oldIdx]
                                state.windowIDs[oldIdx] = newWID
                                state.mruWindowIDs = state.mruWindowIDs.map { $0 == oldWID ? newWID : $0 }
                                state.syncLauncherState()
                                paneStates[paneID] = state
                                assignedBeforeInPlace.remove(oldWID)
                                assignedBeforeInPlace.insert(newWID)
                                replaced = true
                                break
                            }
                        }
                        if replaced { continue }
                    }
                }
                let hasExistingPaneAssignments = paneStates.values.contains(where: { !$0.windowIDs.isEmpty })
                let effectiveNewWindowPlacement: TabStackNewWindowPlacement =
                    (seedUnassignedWindows && !hasExistingPaneAssignments && preferencesStore.tabStackNewWindowPlacement == .keepFloating)
                    ? .automatic
                    : preferencesStore.tabStackNewWindowPlacement
                // Restore recently quit/updated apps (within TTL) back into their exact original pane & tab index
                // even when new windows stay floating (`keepFloating`), without absorbing truly brand-new apps.
                if !recentClosedTabSlotsByBundleID.isEmpty || !historicalTabSlotByBundleStageKey.isEmpty {
                    let assignedBeforeRestore = Set(paneStates.values.flatMap(\.windowIDs))
                    for (wid, bid) in eligiblePairs where !assignedBeforeRestore.contains(wid) {
                        guard windowBehaviorRules.runtimeWindowBehaviorOverride(for: wid) != .keepFloating else {
                            continue
                        }
                        if effectiveNewWindowPlacement == .keepFloating,
                           let trackedCandidate = trackedByID[wid],
                           !isExplicitlyManagedByRuleOrOverride(trackedCandidate, stageMode: stage.mode, displayKey: mon.stableKey),
                           pidOwnsOtherLiveManagedWindow(
                               pid: trackedCandidate.pid,
                               excludingWindowID: wid,
                               inStageID: nil
                           ) {
                            continue
                        }
                        if let slot = consumeRecentClosedTabSlot(
                            forBundleID: bid,
                            title: trackedByID[wid]?.title,
                            pid: trackedByID[wid]?.pid,
                            stageID: stage.id,
                            displayKey: mon.stableKey,
                            validPaneIDs: validPaneIDs,
                            processLaunchDate: trackedByID[wid]?.processLaunchDate,
                            nowDate: stageManager.currentTime()
                        ) ?? (stageManager.consumeHistoricalRestoreFlag(for: wid)
                            ? lookupHistoricalTabSlot(
                                forBundleID: bid,
                                title: trackedByID[wid]?.title,
                                stageID: stage.id,
                                displayKey: mon.stableKey,
                                validPaneIDs: validPaneIDs,
                                nowDate: stageManager.currentTime()
                            )
                            : nil) {
                            Self.insertWindow(
                                wid,
                                into: &paneStates,
                                using: slot,
                                isWindowFocused: trackedByID[wid]?.isFocused == true
                            )
                        }
                    }
                }
                // P1-1: Pre-seed terminal window pane placement from TabbedTerminalPaneLineage before reconcile.
                if effectiveNewWindowPlacement != .keepFloating {
                    let alreadyAssigned = Set(paneStates.values.flatMap(\.windowIDs))
                    for (wid, bid) in eligiblePairs where !alreadyAssigned.contains(wid) {
                        if let preferredPane = terminalPaneLineage.preferredPaneID(
                            for: wid,
                            bundleIdentifier: bid,
                            stageID: stage.id,
                            displayKey: mon.stableKey,
                            validPaneIDs: validPaneIDs
                        ), var paneState = paneStates[preferredPane] {
                            paneState.windowIDs.append(wid)
                            paneState.syncLauncherState()
                            paneStates[preferredPane] = paneState
                        }
                    }
                }
                let stashedWindowIDs = stashJournal.cachedStashedWindowIDs()
                let currentlyAssignedPaneWIDs = Set(paneStates.values.flatMap(\.windowIDs))
                var cachedWindowServerList: [[String: Any]]?
                var cachedRunningApps: [RunningApplicationDescriptor]?
                var retainedWindowIDs = Set(eligiblePairs.map(\.windowID))
                for wid in stage.windows where !retainedWindowIDs.contains(wid) {
                    if let tracked = trackedByID[wid] {
                        guard resolvedMonitor(for: tracked, in: monitors)?.stableKey == mon.stableKey else {
                            continue
                        }
                        if tracked.isFullscreen || nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: wid) {
                            continue
                        }
                        let decision = windowBehaviorRules.evaluate(
                            layoutCandidateForRetile(for: tracked, in: stage),
                            stageMode: effectiveMode,
                            displayStableKey: mon.stableKey
                        )
                        if decision.disposition == .float || decision.disposition == .exclude || decision.disposition == .ignoreTile {
                            continue
                        }
                        retainedWindowIDs.insert(wid)
                    } else {
                        let record = stage.windowRecords[wid]
                        let isRecentlyActivatedStage = isStageRecentlyActivated
                        let recordPID = record?.pid ?? 0
                        let pidRecentlyUnhidden = recordPID > 0
                            && stageManager.wasPIDRecentlyUnhiddenByOpenStage(recordPID, within: 3.0)
                        let appStillRunning: Bool = {
                            guard isRecentlyActivatedStage, let record else { return false }
                            let running = cachedRunningApps ?? {
                                let fetched = runningAppProvider.runningApplications()
                                cachedRunningApps = fetched
                                return fetched
                            }()
                            if record.pid > 0 && running.contains(where: { $0.pid == record.pid }) {
                                return true
                            }
                            let normalizedBundle = record.bundleIdentifier
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                                .lowercased()
                            return !normalizedBundle.isEmpty && running.contains {
                                ($0.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "") == normalizedBundle
                            }
                        }()
                        // Preserve an already-tabbed window temporarily absent from AX (e.g., WeChat/Qt main
                        // window while hidden or spawning a voice/video call window) when its owning regular
                        // process is still running and WindowServer (live) or a live sibling (mock) confirms it.
                        let tabbedWindowTemporarilyAbsentFromAX: Bool = {
                            guard currentlyAssignedPaneWIDs.contains(wid),
                                  let record,
                                  record.pid > 0 else {
                                return false
                            }
                            let running = cachedRunningApps ?? {
                                let fetched = runningAppProvider.runningApplications()
                                cachedRunningApps = fetched
                                return fetched
                            }()
                            guard running.contains(where: { $0.pid == record.pid && $0.isRegularActivationPolicy }) else {
                                return false
                            }
                            if runtimeConfiguration.orderPanelsOnScreen {
                                let list = cachedWindowServerList ?? {
                                    let fetched = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
                                    cachedWindowServerList = fetched
                                    return fetched
                                }()
                                return LiveWindowCloseVerifier.isWindowPresent(
                                    windowID: wid,
                                    pid: record.pid,
                                    in: list,
                                    stashedWindowIDs: stashedWindowIDs
                                )
                            }
                            return trackedByID.values.contains { $0.pid == record.pid && $0.windowID != wid }
                        }()
                        let shouldRetainPendingUnhide = stashedWindowIDs.contains(wid)
                            || stageManager.isWindowStashedOrHidden(wid)
                            || pidRecentlyUnhidden
                            || appStillRunning
                            || tabbedWindowTemporarilyAbsentFromAX
                        if shouldRetainPendingUnhide,
                           !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: wid) {
                            if let record {
                                if let recordKey = record.displayKey, !recordKey.isEmpty, recordKey != mon.stableKey, monitors.count > 1 {
                                    continue
                                }
                                if record.isNativeFullScreen {
                                    continue
                                }
                                let candidate = WindowLayoutCandidate(
                                    windowID: wid,
                                    pid: record.pid,
                                    bundleIdentifier: record.bundleIdentifier,
                                    appName: record.appName,
                                    title: record.title ?? "",
                                    displayStableKey: record.displayKey ?? mon.stableKey,
                                    isMinimized: false,
                                    isFullscreen: record.isNativeFullScreen
                                )
                                let decision = windowBehaviorRules.evaluate(
                                    candidate,
                                    stageMode: effectiveMode,
                                    displayStableKey: record.displayKey ?? mon.stableKey
                                )
                                if decision.disposition == .float || decision.disposition == .exclude || decision.disposition == .ignoreTile {
                                    continue
                                }
                            }
                            retainedWindowIDs.insert(wid)
                        }
                    }
                }
                let preSolved = bentoSolver.solve(
                    preset: config.preset,
                    in: safeArea,
                    gap: gap,
                    paneStates: paneStates,
                    tabBarConfig: currentTabBarLayoutConfig(
                        for: config.preset,
                        reserveOverride: config.reserveTabBarSpace,
                        heightOverride: config.tabBarHeight
                    )
                )
                let solvedFrameByPaneID = Dictionary(uniqueKeysWithValues: preSolved.panes.map { ($0.id, $0.frame) })
                let activeFocusedOnMon = stage.focusedWindowByDisplay[mon.stableKey] ?? stage.focusedWindowID
                let activePaneID = activeFocusedOnMon.flatMap { focusedWID in
                    paneStates.values.first(where: { $0.windowIDs.contains(focusedWID) })?.id
                } ?? config.preset.rootNode.allPaneIDs.first
                let basePreset = tabbedPresetStore.assignedPreset(for: stage.id)
                    ?? tabbedPresetStore.allPresets().first
                    ?? config.preset
                var mutablePreset = basePreset
                bentoSolver.reconcileWindows(
                    eligiblePairs,
                    preset: &mutablePreset,
                    paneStates: &paneStates,
                    retainedWindowIDs: retainedWindowIDs,
                    activePaneID: activePaneID,
                    newWindowPlacement: effectiveNewWindowPlacement,
                    adjacentDirection: preferencesStore.tabStackAdjacentDirection,
                    solvedPaneFrames: solvedFrameByPaneID
                )
                if mutablePreset != basePreset {
                    let isolated = isolatedEditablePreset(from: mutablePreset, forStageID: stage.id)
                    try? tabbedPresetStore.upsertPreset(isolated, persist: true)
                    if isolated.id != basePreset.id {
                        try? tabbedPresetStore.assignPreset(isolated.id, to: stage.id, persist: true)
                    }
                    syncLastKnownBentoPreset(isolated, primaryStageID: stage.id)
                    mutablePreset = isolated
                }
                if let overrideBounds = canvasBoundsOverrideByStageDisplay[sdKey] {
                    mutablePreset.canvasBounds = BentoPreset.clampCanvasBounds(overrideBounds)
                }
                let bundleByWID = Dictionary(uniqueKeysWithValues: eligiblePairs)
                for (paneID, paneState) in paneStates {
                    for wid in paneState.windowIDs {
                        terminalPaneLineage.record(
                            windowID: wid,
                            bundleIdentifier: bundleByWID[wid] ?? nil,
                            stageID: stage.id,
                            displayKey: mon.stableKey,
                            paneID: paneID
                        )
                    }
                }
                bentoPaneStatesByStageDisplay[sdKey] = paneStates

                let solveResult = solveTabbedPreset(
                    mutablePreset,
                    sdKey: sdKey,
                    in: safeArea,
                    zoomedSafeArea: mon.safeAreaFrame,
                    gap: gap,
                    paneStates: paneStates,
                    tabBarHeight: config.tabBarHeight,
                    reserveTabBarSpace: config.reserveTabBarSpace
                )
                let hasAnyPaneWindows = paneStates.values.contains(where: { !$0.windowIDs.isEmpty })
                let suppressDismissedEmptyPaneOverlay = !hasAnyPaneWindows
                    && eligiblePairs.isEmpty
                    && dismissedEmptyTabStageDisplays.contains(sdKey)
                let solved = solveResult.solved
                let monPlacement = currentTabBarLayoutConfig(
                    for: config.preset,
                    reserveOverride: config.reserveTabBarSpace,
                    heightOverride: config.tabBarHeight
                ).placement
                let isSinglePaneMon = (solved.panes.count == 1)
                if !solveResult.hiddenSiblingWindowIDs.isEmpty {
                    tabStackInactiveWindowIDs.formUnion(solveResult.hiddenSiblingWindowIDs)
                }
                if !suppressDismissedEmptyPaneOverlay {
                    for pane in solved.panes {
                        if let activeWID = pane.activeWindowID {
                            tabStackActiveWindowIDs.insert(activeWID)
                        }
                        for inactiveWID in pane.inactiveWindowIDs {
                            tabStackInactiveWindowIDs.insert(inactiveWID)
                        }
                        let overlayPaneID = Self.disambiguatedOverlayUUID(
                            base: pane.id,
                            displayKey: mon.stableKey,
                            isPrimaryGroup: isFirstGroup,
                            used: &usedPaneIDs
                        )
                        combinedPlacementByPaneID[overlayPaneID] = monPlacement
                        if isSinglePaneMon {
                            combinedSinglePaneIDs.insert(overlayPaneID)
                        }
                        if pane.id == solveResult.zoomedRealPaneID,
                           resolvedZoomedOverlayPaneID == nil || stage.id == stageManager.activeStageID {
                            resolvedZoomedOverlayPaneID = overlayPaneID
                        }
                        newOverlayToRealPane[overlayPaneID] = (mon.stableKey, pane.id)
                        let remappedRuntime = BentoPaneRuntimeState(
                            id: overlayPaneID,
                            title: pane.runtime.title,
                            windowIDs: pane.runtime.windowIDs,
                            activeTabIndex: pane.runtime.activeTabIndex,
                            pinnedBundleIDs: pane.runtime.pinnedBundleIDs,
                            launcherState: pane.runtime.launcherState,
                            mruWindowIDs: pane.runtime.mruWindowIDs
                        )
                        for wid in pane.runtime.windowIDs {
                            newUnclampedContentFrames[wid] = pane.contentFrame
                        }
                        let rawOverlayPane = BentoSolvedPane(
                            id: overlayPaneID,
                            frame: pane.frame,
                            tabBarFrame: pane.tabBarFrame,
                            contentFrame: pane.contentFrame,
                            runtime: remappedRuntime,
                            activeWindowID: pane.activeWindowID,
                            inactiveWindowIDs: pane.inactiveWindowIDs
                        )
                        combinedPanes.append(rawOverlayPane)
                    }
                    if !solved.isLockedStructure {
                        for split in solved.splitHandles {
                            let overlaySplitID = Self.disambiguatedOverlayUUID(
                                base: split.splitID,
                                displayKey: mon.stableKey,
                                isPrimaryGroup: isFirstGroup,
                                used: &usedSplitIDs
                            )
                            newOverlayToRealSplit[overlaySplitID] = (mon.stableKey, split.splitID)
                            let remappedSplit = BentoSplitHandle(
                                splitID: overlaySplitID,
                                axis: split.axis,
                                ratio: split.ratio,
                                containerFrame: split.containerFrame,
                                dividerFrame: split.dividerFrame,
                                firstFrame: split.firstFrame,
                                secondFrame: split.secondFrame,
                                isLocked: split.isLocked
                            )
                            combinedBentoHandles.append(remappedSplit)
                            combinedResizeHandles.append(
                                TileSplitHandle(
                                    splitID: overlaySplitID,
                                    axis: split.axis == .horizontal ? .horizontal : .vertical,
                                    ratio: CGFloat(split.ratio),
                                    containerFrame: split.containerFrame,
                                    dividerFrame: split.dividerFrame,
                                    firstFrame: split.firstFrame,
                                    secondFrame: split.secondFrame
                                )
                            )
                        }
                    }
                }
                let eligibleSet = Set(eligiblePairs.map(\.windowID))
                for mutation in solved.windowMutations
                where eligibleSet.contains(mutation.windowID)
                    && !tabStackAppHiddenWindowIDs.contains(mutation.windowID)
                    && !isWindowMinimizedByTabStack(mutation.windowID)
                    && !isWindowParkedOrCoveredByTabStack(mutation.windowID) {
                    allTargets[mutation.windowID] = mutation.frame
                    if let pid = trackedByID[mutation.windowID]?.pid {
                        retiledManagedTargets[mutation.windowID] = ManagedWindowTarget(
                            windowID: mutation.windowID,
                            pid: pid,
                            stageID: stage.id,
                            displayKey: mon.stableKey,
                            monitorSafeArea: mon.safeAreaFrame,
                            targetPaneFrame: mutation.frame,
                            effectiveMode: effectiveMode
                        )
                    }
                }
                let activeWindows = solved.panes.compactMap(\.activeWindowID)
                let rawFocusedOnMonitor = stage.focusedWindowByDisplay[mon.stableKey] ?? stage.focusedWindowID
                if let floatingFocused = focusedFloatingWindowID(
                    in: stage,
                    on: mon,
                    allMonitors: monitors,
                    trackedByID: trackedByID,
                    managedWindowIDs: Set(activeWindows),
                    inactiveTabWindowIDs: tabStackInactiveWindowIDs,
                    requireStageMembership: activateFocusedTab
                ) {
                    let isPendingOverviewFloat = (activePendingOverviewFloatingWindowID(
                        forStageID: stage.id,
                        displayKey: mon.stableKey
                    ) == floatingFocused)
                    if activateFocusedTab || isPendingOverviewFloat {
                        activePaneRaiseSpecs.append((
                            stageID: stage.id,
                            orderedActiveWindows: activeWindows + [floatingFocused],
                            focusedWindowID: floatingFocused
                        ))
                    }
                } else {
                    let focusedOnMonitor = rawFocusedOnMonitor.flatMap { activeWindows.contains($0) ? $0 : nil } ?? activeWindows.last
                    activePaneRaiseSpecs.append((stageID: stage.id, orderedActiveWindows: activeWindows, focusedWindowID: focusedOnMonitor))
                }
            }
        }

        overlayToRealPaneID = newOverlayToRealPane
        overlayToRealSplitID = newOverlayToRealSplit
        unclampedTabContentFrameByWindowID = newUnclampedContentFrames

        if hasAnyTabbed && !combinedPanes.isEmpty {
            let combinedLayout = BentoSolvedLayout(
                presetID: lastPresetID,
                isLockedStructure: !hasAnyUnlockedBento,
                panes: combinedPanes,
                splitHandles: combinedBentoHandles,
                windowMutations: []
            )
            presentCombinedOverlays(
                bentoLayout: combinedLayout,
                resizeHandles: combinedResizeHandles,
                primaryDisplayHeight: primaryHeight,
                zoomedOverlayPaneID: resolvedZoomedOverlayPaneID,
                placementByPaneID: combinedPlacementByPaneID,
                singlePaneIDs: combinedSinglePaneIDs
            )
            syncTabStackInactiveVisibility(
                activeWindows: tabStackActiveWindowIDs,
                inactiveWindows: tabStackInactiveWindowIDs
            )
            // Exclude newly hidden/minimized inactive sibling tabs from AX frame application so switching
            // into a large TabStack stage (e.g., 10+ tabs) only moves the visible active pane windows.
            allTargets = allTargets.filter { wid, _ in
                !tabStackAppHiddenWindowIDs.contains(wid)
                    && !isWindowMinimizedByTabStack(wid)
                    && !isWindowParkedOrCoveredByTabStack(wid)
            }
            retiledManagedTargets = retiledManagedTargets.filter { wid, _ in
                !tabStackAppHiddenWindowIDs.contains(wid)
                    && !isWindowMinimizedByTabStack(wid)
                    && !isWindowParkedOrCoveredByTabStack(wid)
            }
        } else {
            restoreAllTabStackHiddenWindows()
            presetPaneTabOverlayController.zoomedPaneID = nil
            presetPaneTabOverlayController.dismiss()
            if combinedResizeHandles.isEmpty {
                bspResizeOverlayController.dismiss()
                bspResizeGhostOverlayController.dismiss()
            } else {
                bspResizeOverlayController.showHandles(combinedResizeHandles, primaryDisplayHeight: primaryHeight)
            }
            refreshNativeTabGroupStrips()
        }

        if !forceInNativeMode && !preferencesStore.tilingAutoBSPEnabled {
            var restoredStages = Set<StageID>()
            for stage in activeDisplayStageByKey.values where restoredStages.insert(stage.id).inserted {
                await restoreSavedNativeFramesIfNeeded(for: stage)
            }
        }

        let guardsPostRetileFocusBounce = hasAnyTabbed && activateFocusedTab
        if guardsPostRetileFocusBounce {
            lastTabStackHideActionUptime = ProcessInfo.processInfo.systemUptime
            tabStackSelectionInFlightCount += 1
        }
        defer {
            if guardsPostRetileFocusBounce {
                tabStackSelectionInFlightCount = max(0, tabStackSelectionInFlightCount - 1)
            }
        }

        let intendedSignature = currentLayoutSignature()
        let preservedFallbackWindowIDs = updateManagedTargetsAndApplyFallbacks(
            retiledManagedTargets: retiledManagedTargets,
            retiledDisplayKeys: retiledDisplayKeys,
            trackedByID: trackedByID,
            targetFrames: &allTargets
        )
        await applyTargetFrames(allTargets, resetDriftAttempts: preservedFallbackWindowIDs.isEmpty)
        for fallbackWID in preservedFallbackWindowIDs {
            driftRepairScheduler.exhaustAttempts(for: fallbackWID)
        }
        if !suppressAttachedSubwindowRebalance && !isActiveWindowManagementDragInProgress() {
            await healManagedTargetsWithAttachedSubwindowsIfNeeded(
                targets: Array(retiledManagedTargets.values)
            )
        }
        await reevaluateCoveredBehindTabSiblingsIfNeeded()
        if let intendedSignature, currentLayoutSignature() == intendedSignature {
            lastRetileStructureSignature = intendedSignature
        } else {
            lastRetileStructureSignature = nil
            if shouldAutoRetileAnyActiveMonitor() {
                scheduleAutoRetile(delayMilliseconds: 50)
            }
        }
        if isStarted {
            scheduleWorkspaceLayoutSave(reason: .periodic, delayMilliseconds: 400)
        }

        if !activePaneRaiseSpecs.isEmpty {
            await performOrSchedulePostAnimationRaise(
                specs: activePaneRaiseSpecs,
                activateFocusedTab: activateFocusedTab
            )
        }
    }

    func presentCombinedOverlays(
        bentoLayout: BentoSolvedLayout?,
        resizeHandles: [TileSplitHandle],
        primaryDisplayHeight: CGFloat,
        zoomedOverlayPaneID: UUID? = nil,
        placementByPaneID: [UUID: PresetTabBarPlacement] = [:],
        singlePaneIDs: Set<UUID> = []
    ) {
        if isDockDesktopExposureActive {
            presetPaneTabOverlayController.zoomedPaneID = nil
            presetPaneTabOverlayController.hideForStageTransition()
            bspResizeOverlayController.dismiss()
            bspResizeGhostOverlayController.dismiss()
            nativeTabGroupStripOverlayController.dismiss()
            return
        }
        var effectiveResizeHandles = resizeHandles
        if isAnyDisplayOrFocusedWindowInNativeFullscreen() {
            let allMonitors = activeNonMirroredMonitors()
            let desktopMonitors = verifiedDesktopMonitorsDuringFullscreen(from: allMonitors)
            if desktopMonitors.isEmpty {
                presetPaneTabOverlayController.zoomedPaneID = nil
                presetPaneTabOverlayController.prepareForNativeFullscreenSpace(
                    evictPanelIDsOnFullscreenSpace: fullscreenLeakedOverlayPanelIDs()
                )
                bspResizeOverlayController.dismiss()
                bspResizeGhostOverlayController.dismiss()
                nativeTabGroupStripOverlayController.dismiss()
                return
            }
            effectiveResizeHandles = resizeHandles.filter { handle in
                desktopMonitors.contains { $0.frame.intersects(handle.dividerFrame) }
            }
        }
        if let bentoLayout, !bentoLayout.panes.isEmpty {
            let focusedStage = focusedTargetStage() ?? stageManager.activeStage
            let activeAssignedID: UUID = {
                if let focusedStage,
                   let mon = activeNonMirroredMonitors().first(where: {
                       (stageManager.activeStage(forDisplayKey: $0.stableKey) ?? stageManager.activeStage)?.id == focusedStage.id
                   }),
                   windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: focusedStage.mode) == .tabbedLayout,
                   let assigned = tabbedPresetStore.assignedPresetID(for: focusedStage.id) {
                    return assigned
                }
                return bentoLayout.presetID
            }()
            presetPaneTabOverlayController.zoomedPaneID = zoomedOverlayPaneID
            presetPaneTabOverlayController.availablePresets = tabbedPresetStore.allPresets().map { preset in
                let displayName = L10n.localizedPresetName(
                    id: preset.id,
                    fallbackName: preset.name,
                    language: preferencesStore.languageOverride
                )
                return PresetQuickChoice(id: preset.id, name: displayName, isSelected: preset.id == activeAssignedID)
            }
            var titles: [WindowID: String] = [:]
            var bundleIDs: [WindowID: String] = [:]
            var pids: [WindowID: pid_t] = [:]
            for window in windowTracker.windows {
                let trimmedTitle = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedTitle.isEmpty {
                    titles[window.windowID] = trimmedTitle
                } else if let appName = window.appName?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !appName.isEmpty {
                    titles[window.windowID] = appName
                }
                if let bid = window.bundleIdentifier, !bid.isEmpty {
                    bundleIDs[window.windowID] = bid
                }
                if window.pid > 0 {
                    pids[window.windowID] = window.pid
                }
            }
            for pane in bentoLayout.panes {
                for wid in pane.runtime.windowIDs {
                    let record = focusedStage?.windowRecords[wid]
                        ?? stageManager.stages.first(where: { $0.windowRecords[wid] != nil })?.windowRecords[wid]
                    guard let record else { continue }
                    if titles[wid] == nil || titles[wid]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                        let recTitle = (record.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let recAppName = (record.appName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let fallbackTitle = recTitle.isEmpty ? recAppName : recTitle
                        if !fallbackTitle.isEmpty {
                            titles[wid] = fallbackTitle
                        }
                    }
                    if bundleIDs[wid] == nil, !record.bundleIdentifier.isEmpty {
                        bundleIDs[wid] = record.bundleIdentifier
                    }
                    if pids[wid] == nil, record.pid > 0 {
                        pids[wid] = record.pid
                    }
                }
            }
            var stageMembershipCounts: [WindowID: Int] = [:]
            for stage in stageManager.stages {
                for wid in stage.windows {
                    stageMembershipCounts[wid, default: 0] += 1
                }
            }
            var sharedStageCounts: [WindowID: Int] = [:]
            for pane in bentoLayout.panes {
                for wid in pane.runtime.windowIDs where sharedStageCounts[wid] == nil {
                    sharedStageCounts[wid] = stageMembershipCounts[wid] ?? 0
                }
            }
            let notificationBadges = currentWindowNotificationBadges(
                for: bentoLayout.panes.flatMap(\.runtime.windowIDs),
                bundleIDs: bundleIDs
            )
            syncPresetTabOverlayAppearance()
            presetPaneTabOverlayController.show(
                layout: bentoLayout,
                windowTitles: titles,
                windowBundleIDs: bundleIDs,
                windowPIDs: pids,
                windowSharedStageCounts: sharedStageCounts,
                windowNotificationBadges: notificationBadges,
                primaryDisplayHeight: primaryDisplayHeight,
                placementByPaneID: placementByPaneID,
                singlePaneIDs: singlePaneIDs
            )
        } else {
            presetPaneTabOverlayController.zoomedPaneID = nil
            presetPaneTabOverlayController.dismiss()
        }

        if effectiveResizeHandles.isEmpty {
            bspResizeOverlayController.dismiss()
        } else {
            bspResizeOverlayController.showHandles(effectiveResizeHandles, primaryDisplayHeight: primaryDisplayHeight)
        }
        refreshNativeTabGroupStrips()
    }

    func currentWindowNotificationBadges(
        for windowIDs: [WindowID],
        bundleIDs: [WindowID: String]
    ) -> [WindowID: String] {
        var badges: [WindowID: String] = [:]
        for wid in windowIDs where badges[wid] == nil {
            if let badge = notificationBadgeMonitor.badgeLabel(forBundleIdentifier: bundleIDs[wid]) {
                badges[wid] = badge
            }
        }
        return badges
    }

    func refreshTabOverlayNotificationBadges() {
        var bundleIDs: [WindowID: String] = [:]
        var trackedIDs: [WindowID] = []
        for win in windowTracker.windows {
            if let bid = win.bundleIdentifier, !bid.isEmpty {
                bundleIDs[win.windowID] = bid
            }
            trackedIDs.append(win.windowID)
        }
        for stage in stageManager.stages {
            for (wid, record) in stage.windowRecords {
                if bundleIDs[wid] == nil, !record.bundleIdentifier.isEmpty {
                    bundleIDs[wid] = record.bundleIdentifier
                }
                if !trackedIDs.contains(wid) {
                    trackedIDs.append(wid)
                }
            }
        }
        let badges = currentWindowNotificationBadges(for: trackedIDs, bundleIDs: bundleIDs)
        presetPaneTabOverlayController.updateNotificationBadges(badges)
        tabStackOverviewController.updateNotificationBadges(badges)
        refreshNativeTabGroupStrips()
    }

    func resolveBundleIdentifierForTabWindow(_ windowID: WindowID) -> String? {
        if let trackedBundle = windowTracker.window(for: windowID)?.bundleIdentifier?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !trackedBundle.isEmpty {
            return trackedBundle
        }
        for stage in stageManager.stages {
            if let recorded = stage.windowRecords[windowID]?.bundleIdentifier
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !recorded.isEmpty {
                return recorded
            }
        }
        if let pid = resolvePIDForTabWindow(windowID),
           let appBundle = runningAppProvider.application(for: pid)?.bundleIdentifier?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           !appBundle.isEmpty {
            return appBundle
        }
        return nil
    }

    func acknowledgeNotificationBadgeIfViewed(
        forWindowID windowID: WindowID,
        ignoreOverlayGuard: Bool = false
    ) {
        if !ignoreOverlayGuard,
           let pid = resolvePIDForTabWindow(windowID),
           pid > 0,
           stageManager.hasActiveOrRecentOverlayWindow(forPID: pid) {
            return
        }
        acknowledgeNotificationBadgeIfViewed(
            forBundleIdentifier: resolveBundleIdentifierForTabWindow(windowID)
        )
    }

    func acknowledgeNotificationBadgeIfViewed(forBundleIdentifier bundleIdentifier: String?) {
        guard let bundleID = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bundleID.isEmpty,
              notificationBadgeMonitor.rawBadgeLabel(forBundleIdentifier: bundleID) != nil else {
            return
        }
        _ = notificationBadgeMonitor.acknowledgeBadge(forBundleIdentifier: bundleID)
        notificationBadgeMonitor.scheduleFastRefreshBurst()
    }

    public func refreshNativeTabGroupStrips() {
        guard !desktopExposureMonitor.isExposureActive,
              !isAnyDisplayOrFocusedWindowInNativeFullscreen() else {
            nativeTabGroupStripOverlayController.dismiss()
            return
        }
        let monitors = activeNonMirroredMonitors()
        let connectedMonitorKeys = Set(monitors.map(\.stableKey))
        let stashedIDs = stashJournal.cachedStashedWindowIDs()
        let allManagedWindowIDs = Set(stageManager.stages.flatMap(\.windows))
        let trackedIDs = Set(windowTracker.windows.map(\.windowID))
        let groups = nativeTabGroupController.allGroups().filter { group in
            guard group.windowIDs.count >= 2 else { return false }
            let trimmedKey = group.displayStableKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedDisplayKey: String? = {
                if !trimmedKey.isEmpty && trimmedKey != "default" {
                    return trimmedKey
                }
                return (monitors.first(where: \.isMain) ?? monitors.first)?.stableKey
            }()
            guard let monStage = resolvedDisplayKey.flatMap({ stageManager.activeStage(forDisplayKey: $0) })
                ?? stageManager.activeStage else {
                return false
            }
            guard !preferencesStore.tilingAutoBSPEnabled,
                  windowBehaviorRules.resolvedDisplayMode(for: resolvedDisplayKey, stageMode: monStage.mode) == .native else {
                return false
            }
            let visibleWindowIDs = group.windowIDs.filter { wid in
                !tabStackHiddenWindowIDs.contains(wid) && !stashedIDs.contains(wid)
            }
            guard visibleWindowIDs.count >= 2 else { return false }
            let hasManagedOrTracked = group.windowIDs.contains {
                allManagedWindowIDs.contains($0) || trackedIDs.contains($0)
            }
            if hasManagedOrTracked {
                if !connectedMonitorKeys.isEmpty,
                   !trimmedKey.isEmpty,
                   trimmedKey != "default",
                   !connectedMonitorKeys.contains(trimmedKey) {
                    return false
                }
                let monStageSet = Set(monStage.windows)
                let visibleInStage = visibleWindowIDs.filter { monStageSet.contains($0) }
                guard visibleInStage.count >= 2 else { return false }
                if let activeWID = group.activeWindowID, !visibleInStage.contains(activeWID) {
                    return false
                }
            }
            return true
        }
        guard !groups.isEmpty else {
            nativeTabGroupStripOverlayController.dismiss()
            return
        }
        var titles: [WindowID: String] = [:]
        var bundleIDs: [WindowID: String] = [:]
        for window in windowTracker.windows {
            titles[window.windowID] = window.title.isEmpty ? (window.appName ?? "Window \(window.windowID.rawValue)") : window.title
            if let bid = window.bundleIdentifier, !bid.isEmpty {
                bundleIDs[window.windowID] = bid
            }
        }
        let groupBadges = currentWindowNotificationBadges(
            for: groups.flatMap(\.windowIDs),
            bundleIDs: bundleIDs
        )
        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitorManager.connectedMonitors())
        nativeTabGroupStripOverlayController.sync(
            groups: groups,
            windowTitles: titles,
            primaryDisplayHeight: primaryHeight,
            windowNotificationBadges: groupBadges
        )
    }

    /// Stacks `draggedWindowID` onto `targetWindowID` as a floating NativeTabGroup (P2-4: Option-drag tab stacking).
    @discardableResult
    public func stackNativeTabGroup(draggedWindowID: WindowID, onto targetWindowID: WindowID) async -> Bool {
        guard draggedWindowID != targetWindowID else { return false }
        let trackedByID = Dictionary(windowTracker.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        guard let targetWin = trackedByID[targetWindowID] else { return false }
        let monitor = resolvedMonitor(for: targetWin, in: activeNonMirroredMonitors())
        let displayKey = monitor?.stableKey
            ?? monitorManager.connectedMonitors().first(where: { $0.frame.intersects(targetWin.frame) })?.stableKey
            ?? monitorManager.connectedMonitors().first?.stableKey
            ?? "default"
        let transferProtectedIDs: Set<WindowID> = [draggedWindowID]
        stageManager.beginCrossDisplayTransferProtection(for: transferProtectedIDs)
        defer { stageManager.endCrossDisplayTransferProtection(for: transferProtectedIDs) }
        if let monitor,
           let targetStage = stageManager.activeStage(forDisplayKey: monitor.stableKey)
            ?? stageManager.stageContaining(windowID: targetWindowID)
            ?? stageManager.activeStage {
            await transferDroppedWindowOwnershipIfNeeded(
                draggedWindowID,
                to: targetStage,
                on: monitor,
                targetFrame: targetWin.frame
            )
        }
        if nativeTabGroupController.group(containing: draggedWindowID) != nil {
            _ = removeWindowFromNativeTabGroup(draggedWindowID, asClosed: false, applyPartnerFramesImmediately: true)
        }
        let targetFrame: CGRect
        if let existing = nativeTabGroupController.group(containing: targetWindowID) {
            guard (try? nativeTabGroupController.addWindow(draggedWindowID, toGroup: existing.id, activate: true)) != nil else {
                return false
            }
            _ = try? nativeTabGroupController.switchTab(to: draggedWindowID, inGroup: existing.id)
            targetFrame = existing.frame
        } else {
            guard let created = try? nativeTabGroupController.createGroup(
                windowIDs: [targetWindowID, draggedWindowID],
                frame: targetWin.frame,
                displayStableKey: displayKey,
                activeWindowID: draggedWindowID
            ) else {
                return false
            }
            targetFrame = created.frame
        }
        await applyTargetFrames([draggedWindowID: targetFrame])
        refreshNativeTabGroupStrips()
        return true
    }

    @discardableResult
    func removeWindowFromNativeTabGroup(
        _ windowID: WindowID,
        asClosed: Bool = false,
        applyPartnerFramesImmediately: Bool = true
    ) -> [WindowID: CGRect] {
        guard let priorGroup = nativeTabGroupController.group(containing: windowID) else {
            return [:]
        }
        let didRemove: Bool
        if asClosed {
            didRemove = nativeTabGroupController.handleWindowClosed(windowID) != nil
        } else {
            didRemove = (try? nativeTabGroupController.removeWindow(windowID)) != nil
        }
        guard didRemove else { return [:] }

        if !initialNativeSplitRatioByPairID.isEmpty {
            let activePairIDs = Set(nativeTabGroupController.allGroups().flatMap { $0.splitPairs.map(\.id) })
            initialNativeSplitRatioByPairID = initialNativeSplitRatioByPairID.filter { activePairIDs.contains($0.key) }
        }

        var partnerTargets: [WindowID: CGRect] = [:]
        if !priorGroup.splitPairs.isEmpty,
           !priorGroup.frame.isNull,
           !priorGroup.frame.isEmpty,
           priorGroup.frame.width > 0,
           priorGroup.frame.height > 0 {
            let stashedIDs = stashJournal.cachedStashedWindowIDs()
            let remainingSplitWindowIDs = Set(
                nativeTabGroupController.allGroups().flatMap { group in
                    group.splitPairs.flatMap { [$0.leftWindowID, $0.rightWindowID] }
                }
            )
            let allManagedIDs = Set(stageManager.stages.flatMap(\.windows))
            let activeStageIDs = Set(stageManager.activeStageIDByDisplay.values)
                .union(stageManager.activeStageID.map { [$0] } ?? [])
            let activeManagedIDs = Set(
                stageManager.stages
                    .filter { activeStageIDs.contains($0.id) }
                    .flatMap(\.windows)
            )
            for pair in priorGroup.splitPairs
            where pair.leftWindowID == windowID || pair.rightWindowID == windowID {
                let partnerID = pair.leftWindowID == windowID ? pair.rightWindowID : pair.leftWindowID
                let isPartnerActiveOrUnmanaged = !allManagedIDs.contains(partnerID) || activeManagedIDs.contains(partnerID)
                if partnerID != windowID,
                   isPartnerActiveOrUnmanaged,
                   !remainingSplitWindowIDs.contains(partnerID),
                   !stashedIDs.contains(partnerID) {
                    partnerTargets[partnerID] = priorGroup.frame
                }
            }
        }

        if applyPartnerFramesImmediately && !partnerTargets.isEmpty {
            Task { @MainActor [weak self] in
                await self?.applyTargetFrames(partnerTargets)
            }
        }
        refreshNativeTabGroupStrips()
        return partnerTargets
    }

    func refreshActiveOverlaysFromStoredState(scheduleThumbnailPrewarm: Bool = true) {
        guard !windowTracker.isPausedForPermissionLoss,
              !isDockDesktopExposureActive,
              let active = stageManager.activeStage else {
            presetPaneTabOverlayController.hideForStageTransition()
            bspResizeOverlayController.dismiss()
            bspResizeGhostOverlayController.dismiss()
            nativeTabGroupStripOverlayController.dismiss()
            return
        }
        let allMonitors = activeNonMirroredMonitors()
        let monitors: [MonitorSnapshot]
        if isAnyDisplayOrFocusedWindowInNativeFullscreen() {
            let desktopMonitors = verifiedDesktopMonitorsDuringFullscreen(from: allMonitors)
            guard !desktopMonitors.isEmpty else {
                presetPaneTabOverlayController.prepareForNativeFullscreenSpace(
                    evictPanelIDsOnFullscreenSpace: fullscreenLeakedOverlayPanelIDs()
                )
                bspResizeOverlayController.dismiss()
                bspResizeGhostOverlayController.dismiss()
                nativeTabGroupStripOverlayController.dismiss()
                return
            }
            monitors = desktopMonitors
        } else {
            monitors = allMonitors
        }
        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitorManager.connectedMonitors())
        let trackedByID = Dictionary(windowTracker.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        var activeDisplayStageByKey: [String: Stage] = [:]
        var monitorsWithWindows = Set<String>()
        for mon in monitors {
            let stageForMon = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? active
            activeDisplayStageByKey[mon.stableKey] = stageForMon
            for wid in stageForMon.windows {
                if let tracked = trackedByID[wid],
                   resolvedMonitor(for: tracked, in: monitors)?.stableKey == mon.stableKey {
                    monitorsWithWindows.insert(mon.stableKey)
                    break
                }
            }
        }
        var stagesWithOverlayMonitors = Set(
            monitorsWithWindows.compactMap { activeDisplayStageByKey[$0]?.id }
        )
        let orderedMonitors: [MonitorSnapshot]
        if !monitorsWithWindows.isEmpty {
            orderedMonitors = monitors.filter { mon in
                if monitorsWithWindows.contains(mon.stableKey) {
                    return true
                }
                let monStage = activeDisplayStageByKey[mon.stableKey] ?? active
                let effMode = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: monStage.mode)
                return (effMode == .tabbedLayout || effMode == .bentoBox)
                    && (monStage.mode == .native || stagesWithOverlayMonitors.insert(monStage.id).inserted)
            }
        } else {
            var emptyEligible: [MonitorSnapshot] = []
            for mon in monitors {
                let monStage = activeDisplayStageByKey[mon.stableKey] ?? active
                let monSDKey = StageDisplayKey(stageID: monStage.id, displayKey: mon.stableKey)
                let monMode = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: monStage.mode)
                if (monMode != .native
                    || tileTreesByStageDisplay[monSDKey] != nil
                    || bentoPaneStatesByStageDisplay[monSDKey] != nil)
                    && (monStage.mode == .native || stagesWithOverlayMonitors.insert(monStage.id).inserted) {
                    emptyEligible.append(mon)
                }
            }
            orderedMonitors = emptyEligible
        }

        var combinedPanes: [BentoSolvedPane] = []
        var combinedPlacementByPaneID: [UUID: PresetTabBarPlacement] = [:]
        var combinedSinglePaneIDs = Set<UUID>()
        var combinedBentoHandles: [BentoSplitHandle] = []
        var combinedResizeHandles: [TileSplitHandle] = []
        var newOverlayToRealPane: [UUID: (displayKey: String, realPaneID: UUID)] = [:]
        var newOverlayToRealSplit: [UUID: (displayKey: String, realSplitID: UUID)] = [:]
        var newUnclampedContentFrames: [WindowID: CGRect] = [:]
        var usedPaneIDs = Set<UUID>()
        var usedSplitIDs = Set<UUID>()
        var lastPresetID = tabbedPresetStore.assignedPresetID(for: active.id) ?? UUID()
        var resolvedZoomedOverlayPaneID: UUID?
        var hasAnyUnlockedBento = false

        for (groupIdx, mon) in orderedMonitors.enumerated() {
            let isFirstGroup = (groupIdx == 0)
            let stageForMon = activeDisplayStageByKey[mon.stableKey] ?? active
            let sdKey = StageDisplayKey(stageID: stageForMon.id, displayKey: mon.stableKey)
            let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: stageForMon.mode)
            let (safeArea, gap) = effectiveLayoutSafeArea(for: mon)

            if effectiveMode == .native || effectiveMode == .bentoBox {
                guard let tree = tileTreesByStageDisplay[sdKey] else { continue }
                let tileRect = effectiveTileGridCanvasRect(for: sdKey, effectiveMode: effectiveMode, in: safeArea)
                let handles = tileEngine.resolveSplits(
                    tree: tree,
                    in: tileRect,
                    gap: gap,
                    dividerThickness: CGFloat(preferencesStore.tilingDividerThickness)
                )
                for handle in handles {
                    let overlaySplitID = Self.disambiguatedOverlayUUID(
                        base: handle.splitID,
                        displayKey: mon.stableKey,
                        isPrimaryGroup: isFirstGroup,
                        used: &usedSplitIDs
                    )
                    newOverlayToRealSplit[overlaySplitID] = (mon.stableKey, handle.splitID)
                    combinedResizeHandles.append(
                        TileSplitHandle(
                            splitID: overlaySplitID,
                            axis: handle.axis,
                            ratio: handle.ratio,
                            containerFrame: handle.containerFrame,
                            dividerFrame: handle.dividerFrame,
                            firstFrame: handle.firstFrame,
                            secondFrame: handle.secondFrame
                        )
                    )
                }
            } else if let config = resolvedPresetAndTabConfig(for: stageForMon, displayKey: mon.stableKey, effectiveMode: effectiveMode),
                      let paneStates = bentoPaneStatesByStageDisplay[sdKey] {
                let hasAnyPaneWindows = paneStates.values.contains(where: { !$0.windowIDs.isEmpty })
                if !hasAnyPaneWindows && dismissedEmptyTabStageDisplays.contains(sdKey) {
                    continue
                }
                lastPresetID = config.preset.id
                if !config.preset.isLockedStructure {
                    hasAnyUnlockedBento = true
                }
                let solveResult = solveTabbedPreset(
                    config.preset,
                    sdKey: sdKey,
                    in: safeArea,
                    zoomedSafeArea: mon.safeAreaFrame,
                    gap: gap,
                    paneStates: paneStates,
                    tabBarHeight: config.tabBarHeight,
                    reserveTabBarSpace: config.reserveTabBarSpace
                )
                let solved = solveResult.solved
                let monPlacement = currentTabBarLayoutConfig(
                    for: config.preset,
                    reserveOverride: config.reserveTabBarSpace,
                    heightOverride: config.tabBarHeight
                ).placement
                let isSinglePaneMon = (solved.panes.count == 1)
                for pane in solved.panes {
                    let overlayPaneID = Self.disambiguatedOverlayUUID(
                        base: pane.id,
                        displayKey: mon.stableKey,
                        isPrimaryGroup: isFirstGroup,
                        used: &usedPaneIDs
                    )
                    combinedPlacementByPaneID[overlayPaneID] = monPlacement
                    if isSinglePaneMon {
                        combinedSinglePaneIDs.insert(overlayPaneID)
                    }
                    if pane.id == solveResult.zoomedRealPaneID,
                       resolvedZoomedOverlayPaneID == nil || stageForMon.id == stageManager.activeStageID {
                        resolvedZoomedOverlayPaneID = overlayPaneID
                    }
                    newOverlayToRealPane[overlayPaneID] = (mon.stableKey, pane.id)
                    let remappedRuntime = BentoPaneRuntimeState(
                        id: overlayPaneID,
                        title: pane.runtime.title,
                        windowIDs: pane.runtime.windowIDs,
                        activeTabIndex: pane.runtime.activeTabIndex,
                        pinnedBundleIDs: pane.runtime.pinnedBundleIDs,
                        launcherState: pane.runtime.launcherState,
                        mruWindowIDs: pane.runtime.mruWindowIDs
                    )
                    for wid in pane.runtime.windowIDs {
                        newUnclampedContentFrames[wid] = pane.contentFrame
                    }
                    let rawOverlayPane = BentoSolvedPane(
                        id: overlayPaneID,
                        frame: pane.frame,
                        tabBarFrame: pane.tabBarFrame,
                        contentFrame: pane.contentFrame,
                        runtime: remappedRuntime,
                        activeWindowID: pane.activeWindowID,
                        inactiveWindowIDs: pane.inactiveWindowIDs
                    )
                    combinedPanes.append(rawOverlayPane)
                }
                if !solved.isLockedStructure {
                    for split in solved.splitHandles {
                        let overlaySplitID = Self.disambiguatedOverlayUUID(
                            base: split.splitID,
                            displayKey: mon.stableKey,
                            isPrimaryGroup: isFirstGroup,
                            used: &usedSplitIDs
                        )
                        newOverlayToRealSplit[overlaySplitID] = (mon.stableKey, split.splitID)
                        let remappedSplit = BentoSplitHandle(
                            splitID: overlaySplitID,
                            axis: split.axis,
                            ratio: split.ratio,
                            containerFrame: split.containerFrame,
                            dividerFrame: split.dividerFrame,
                            firstFrame: split.firstFrame,
                            secondFrame: split.secondFrame,
                            isLocked: split.isLocked
                        )
                        combinedBentoHandles.append(remappedSplit)
                        combinedResizeHandles.append(
                            TileSplitHandle(
                                splitID: overlaySplitID,
                                axis: split.axis == .horizontal ? .horizontal : .vertical,
                                ratio: CGFloat(split.ratio),
                                containerFrame: split.containerFrame,
                                dividerFrame: split.dividerFrame,
                                firstFrame: split.firstFrame,
                                secondFrame: split.secondFrame
                            )
                        )
                    }
                }
            }
        }

        overlayToRealPaneID = newOverlayToRealPane
        overlayToRealSplitID = newOverlayToRealSplit
        unclampedTabContentFrameByWindowID = newUnclampedContentFrames
        let bentoLayout = combinedPanes.isEmpty ? nil : BentoSolvedLayout(
            presetID: lastPresetID,
            isLockedStructure: !hasAnyUnlockedBento,
            panes: combinedPanes,
            splitHandles: combinedBentoHandles,
            windowMutations: []
        )
        presentCombinedOverlays(
            bentoLayout: bentoLayout,
            resizeHandles: combinedResizeHandles,
            primaryDisplayHeight: primaryHeight,
            zoomedOverlayPaneID: resolvedZoomedOverlayPaneID,
            placementByPaneID: combinedPlacementByPaneID,
            singlePaneIDs: combinedSinglePaneIDs
        )
        if scheduleThumbnailPrewarm {
            scheduleActiveTabThumbnailPrewarm()
        }
    }

    var isDockDesktopExposureActive: Bool {
        desktopExposureMonitor.activeState.isDockExposure
    }

    func invalidateOnScreenWindowIDsCache() {
        cachedOnScreenWindowIDsSnapshot = nil
    }

    func cachedOnScreenWindowIDs(maxAgeSeconds: TimeInterval = 0.035) -> Set<WindowID>? {
        if let simulated = simulatedOnScreenWindowIDsForTesting {
            return simulated
        }
        guard runtimeConfiguration.orderPanelsOnScreen && NSApp != nil else {
            return nil
        }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        if let cached = cachedOnScreenWindowIDsSnapshot,
           (nowUptime - cached.uptime) <= maxAgeSeconds {
            return cached.ids
        }
        let fresh = Set(Self.captureOnScreenFrontToBackWindowIDs())
        cachedOnScreenWindowIDsSnapshot = (uptime: nowUptime, ids: fresh)
        return fresh
    }

    func fullscreenLeakedOverlayPanelIDs() -> Set<WindowID> {
        var candidateIDs: [WindowID] = []
        for panel in presetPaneTabOverlayController.activePanels.values where panel.windowNumber > 0 {
            candidateIDs.append(WindowID(UInt32(panel.windowNumber)))
        }
        for panel in presetPaneTabOverlayController.emptyPlaceholderPanels.values where panel.windowNumber > 0 {
            candidateIDs.append(WindowID(UInt32(panel.windowNumber)))
        }
        for panel in presetPaneTabOverlayController.autoHideHandlePanels.values where panel.windowNumber > 0 {
            candidateIDs.append(WindowID(UInt32(panel.windowNumber)))
        }
        guard !candidateIDs.isEmpty else { return [] }
        var leaked = Set<WindowID>()
        for wid in candidateIDs {
            let spaces = windowSpaceBridge.spacesForWindows([wid], mask: .userAndManaged)
            if spaces.contains(where: { nativeSpaceCoordinator.isNativeFullScreenSpace($0) }) {
                leaked.insert(wid)
            }
        }
        return leaked
    }

    private func activeVisibleDesktopStageWindowIDs() -> Set<WindowID> {
        let stageSets = activeStageVisibleAndInactiveOnlyWindowSets()
        let knownFullscreenIDs = nativeFullscreenQuarantine.quarantinedWindowIDs
            .union(windowTracker.windows.filter(\.isFullscreen).map(\.windowID))
        return stageSets.visible.subtracting(knownFullscreenIDs)
    }

    func verifiedDesktopMonitorsDuringFullscreen(from allMonitors: [MonitorSnapshot]) -> [MonitorSnapshot] {
        guard allMonitors.count > 1 else { return [] }
        let managedDisplays = windowSpaceBridge.managedDisplaySpaces()
        let onScreenIDs = cachedOnScreenWindowIDs()
        let knownFullscreenIDs = nativeFullscreenQuarantine.quarantinedWindowIDs
            .union(windowTracker.windows.filter(\.isFullscreen).map(\.windowID))
        return allMonitors.filter { mon in
            guard !isMonitorInNativeFullscreen(mon) else { return false }
            if let entry = managedDisplays.first(where: { $0.displayIdentifier == mon.fingerprint.displayUUID }),
               let currentSpaceID = entry.currentSpaceID,
               entry.spaces.first(where: { $0.spaceID == currentSpaceID })?.isFullscreen == false {
                return true
            }
            if let onScreenIDs,
               let stageForMon = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? stageManager.activeStage {
                let hasLiveDesktopWindowOnMonitor = stageForMon.windows.contains { wid in
                    guard onScreenIDs.contains(wid), !knownFullscreenIDs.contains(wid) else { return false }
                    if let tracked = windowTracker.window(for: wid) {
                        return resolvedMonitor(for: tracked, in: allMonitors)?.stableKey == mon.stableKey
                    }
                    return false
                }
                if hasLiveDesktopWindowOnMonitor {
                    return true
                }
            }
            return false
        }
    }

    func isMonitorInNativeFullscreen(_ monitor: MonitorSnapshot) -> Bool {
        let now = Date()
        let knownFullscreenIDs = nativeFullscreenQuarantine.quarantinedWindowIDs
            .union(windowTracker.windows.filter(\.isFullscreen).map(\.windowID))
        let onScreenIDs = cachedOnScreenWindowIDs()
        let monitors = activeNonMirroredMonitors()
        let fullscreenIDsOnMonitor: Set<WindowID> = Set(
            knownFullscreenIDs.filter { wid in
                guard let win = windowTracker.window(for: wid) else {
                    return monitors.count <= 1
                }
                return resolvedMonitor(for: win, in: monitors)?.stableKey == monitor.stableKey
                    || win.frame.intersects(monitor.frame)
            }
        )
        if let onScreenIDs {
            if !fullscreenIDsOnMonitor.isEmpty && !fullscreenIDsOnMonitor.isDisjoint(with: onScreenIDs) {
                return true
            }
            if fullscreenIDsOnMonitor.contains(where: { (nativeFullscreenTransitionGraceUntil[$0] ?? .distantPast) > now }) {
                return true
            }
            let stageForMon = stageManager.activeStage(forDisplayKey: monitor.stableKey) ?? stageManager.activeStage
            if let stageForMon {
                let desktopOnThisMonitor = stageForMon.windows.contains { wid in
                    guard onScreenIDs.contains(wid), !knownFullscreenIDs.contains(wid) else {
                        return false
                    }
                    if let tracked = windowTracker.window(for: wid) {
                        return resolvedMonitor(for: tracked, in: monitors)?.stableKey == monitor.stableKey
                    }
                    return monitors.count <= 1
                }
                if desktopOnThisMonitor {
                    return false
                }
            }
        }
        if nativeSpaceCoordinator.isDisplayInNativeFullScreen(displayIdentifier: monitor.fingerprint.displayUUID) {
            return true
        }
        return false
    }

    func isAnyDisplayOrFocusedWindowInNativeFullscreen() -> Bool {
        let result = computeIsAnyDisplayOrFocusedWindowInNativeFullscreen()
        systemChromeClickTracker.setNativeFullscreenActive(result)
        return result
    }

    private func computeIsAnyDisplayOrFocusedWindowInNativeFullscreen() -> Bool {
        let now = Date()
        if nativeFullscreenTransitionGraceUntil.values.contains(where: { $0 > now }) {
            return true
        }
        let knownFullscreenIDs = nativeFullscreenQuarantine.quarantinedWindowIDs
            .union(windowTracker.windows.filter(\.isFullscreen).map(\.windowID))
        let spaceInFullscreen = nativeSpaceCoordinator.isAnyDisplayInNativeFullScreen()
        if knownFullscreenIDs.isEmpty && !spaceInFullscreen {
            return false
        }
        let onScreenIDs = cachedOnScreenWindowIDs()
        if let onScreenIDs {
            if !knownFullscreenIDs.isEmpty && !knownFullscreenIDs.isDisjoint(with: onScreenIDs) {
                return true
            }
            // When WindowServer already shows an active Desktop Stage window on-screen (and no known
            // fullscreen window is on-screen), trust the live WindowServer list even if
            // `CGSCopyManagedDisplaySpaces` transiently lags behind a 3-finger Space swipe.
            let visibleDesktopIDs = activeVisibleDesktopStageWindowIDs()
            if !visibleDesktopIDs.isEmpty && !visibleDesktopIDs.isDisjoint(with: onScreenIDs) {
                return false
            }
            if !onScreenIDs.isEmpty && !spaceInFullscreen {
                return false
            }
        }
        if spaceInFullscreen {
            return true
        }
        if windowTracker.windows.contains(where: { $0.isFocused && $0.isFullscreen }) {
            return true
        }
        if let focusedWID = windowTracker.focusedWindowID,
           let focused = windowTracker.window(for: focusedWID),
           !focused.isFullscreen,
           stageManager.stageContaining(windowID: focusedWID) == nil {
            let pidOwnsFullscreen = windowTracker.windows.contains {
                $0.pid == focused.pid && ($0.isFullscreen || knownFullscreenIDs.contains($0.windowID))
            }
            if pidOwnsFullscreen {
                return true
            }
        }
        return false
    }

    @discardableResult
    func syncNativeFullscreenQuarantine(from windows: [TrackedWindow]) -> Set<WindowID> {
        let now = Date()
        nativeFullscreenTransitionGraceUntil = nativeFullscreenTransitionGraceUntil.filter { $0.value > now }

        var fullscreenIDs = Set(windows.filter(\.isFullscreen).map(\.windowID))
        for win in windows where !fullscreenIDs.contains(win.windowID) {
            if nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: win.windowID) {
                fullscreenIDs.insert(win.windowID)
            }
        }
        for wid in nativeFullscreenQuarantine.quarantinedWindowIDs where !fullscreenIDs.contains(wid) {
            if nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: wid) {
                fullscreenIDs.insert(wid)
            }
        }
        for wid in nativeFullscreenTransitionGraceUntil.keys {
            fullscreenIDs.insert(wid)
        }

        let delta = nativeFullscreenQuarantine.sync(fullscreenWindowIDs: fullscreenIDs)
        if !delta.entered.isEmpty {
            tileAnimator.cancelAll()
            autoRetileTask?.cancel()
            autoRetileTask = nil
            postAnimationRaiseTask?.cancel()
            postAnimationRaiseTask = nil
            postAnimationRaiseEpoch &+= 1
            hasUnfinishedPostAnimationFocusActivation = false
            for wid in delta.entered {
                driftRepairScheduler.removeExpectedFrame(for: wid)
            }
        }
        return delta.entered
    }

    func performOrSchedulePostAnimationRaise(
        specs: [(stageID: StageID, orderedActiveWindows: [WindowID], focusedWindowID: WindowID?)],
        activateFocusedTab: Bool = false
    ) async {
        let effectiveActivateFocusedTab = activateFocusedTab || hasUnfinishedPostAnimationFocusActivation
        postAnimationRaiseTask?.cancel()
        postAnimationRaiseTask = nil
        postAnimationRaiseEpoch &+= 1
        let epoch = postAnimationRaiseEpoch
        guard !isAnyDisplayOrFocusedWindowInNativeFullscreen() else {
            hasUnfinishedPostAnimationFocusActivation = false
            return
        }

        presetPaneTabOverlayController.syncPanelZOrderRelativeToActiveWindows()

        let raiseItems: [(stageID: StageID, windowID: WindowID)] = specs.flatMap { spec -> [(StageID, WindowID)] in
            var seq = spec.orderedActiveWindows.filter { $0 != spec.focusedWindowID }
            if let focused = spec.focusedWindowID, spec.orderedActiveWindows.contains(focused) {
                seq.append(focused)
            }
            return seq.map { (spec.stageID, $0) }
        }
        guard !raiseItems.isEmpty else {
            hasUnfinishedPostAnimationFocusActivation = false
            return
        }
        hasUnfinishedPostAnimationFocusActivation = effectiveActivateFocusedTab

        if !preferencesStore.springAnimationEnabled {
            await applyPostAnimationRaiseAndFocus(
                raiseItems: raiseItems,
                activateFocusedTab: effectiveActivateFocusedTab,
                expectedEpoch: epoch
            )
            if effectiveActivateFocusedTab && NSApp != nil && !isShutDown,
               let finalTarget = raiseItems.last {
                postAnimationRaiseTask = Task { @MainActor [weak self] in
                    await self?.performPostSwitchTabZOrderSettleCheck(
                        finalTarget: finalTarget,
                        epoch: epoch
                    )
                }
            }
            return
        }

        postAnimationRaiseTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let deadline = ContinuousClock.now + .milliseconds(1200)
            while !Task.isCancelled,
                  self.postAnimationRaiseEpoch == epoch,
                  ContinuousClock.now < deadline {
                let animating = self.tileAnimator.isAnimating
                let pending = self.animationMailbox.metrics.hasPending
                if !animating && !pending {
                    try? await Task.sleep(for: .milliseconds(25))
                    if !self.tileAnimator.isAnimating && !self.animationMailbox.metrics.hasPending {
                        break
                    }
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
            await self.applyPostAnimationRaiseAndFocus(
                raiseItems: raiseItems,
                activateFocusedTab: effectiveActivateFocusedTab,
                expectedEpoch: epoch
            )
            if effectiveActivateFocusedTab && NSApp != nil && !self.isShutDown,
               let finalTarget = raiseItems.last {
                await self.performPostSwitchTabZOrderSettleCheck(
                    finalTarget: finalTarget,
                    epoch: epoch
                )
            }
            if !Task.isCancelled && self.postAnimationRaiseEpoch == epoch && !self.isShutDown {
                await self.performManagedWindowDriftConvergence()
            }
        }
    }

    func hasActiveInteractiveOpenStageSurface() -> Bool {
        foregroundCommandArbiter.activeSurface != nil
            || (runtimeConfiguration.orderPanelsOnScreen && NSApp?.keyWindow?.isVisible == true)
    }

    func activateAndFocusWindow(_ windowID: WindowID) async {
        let pid = windowTracker.window(for: windowID)?.pid
            ?? WindowAccessibility.liveWindowServerPIDLookup(windowID)
        if NSApp != nil,
           let pid,
           pid > 0,
           !stageManager.selfHidingSuppressedPIDs.contains(pid),
           let app = NSRunningApplication(processIdentifier: pid),
           !app.isTerminated,
           !app.isHidden {
            NSApp?.yieldActivation(to: app)
            _ = app.activate()
            await windowAccessibility.setApplicationFrontmost(pid: pid)
        }
        try? await windowAccessibility.raiseWindow(windowID)
        try? await windowAccessibility.focusWindow(windowID)
    }

    private func applyPostAnimationRaiseAndFocus(
        raiseItems: [(stageID: StageID, windowID: WindowID)],
        activateFocusedTab: Bool,
        expectedEpoch: UInt64
    ) async {
        guard !Task.isCancelled,
              postAnimationRaiseEpoch == expectedEpoch else {
            return
        }
        guard !desktopExposureMonitor.isExposureActive,
              !isAnyDisplayOrFocusedWindowInNativeFullscreen(),
              !stageManager.isSwitching else {
            if activateFocusedTab {
                hasUnfinishedPostAnimationFocusActivation = false
            }
            return
        }
        let activeDisplayStageIDs = Set(stageManager.activeStageIDByDisplay.values)
        let eligibleRaiseItems = raiseItems.filter { item in
            !nativeFullscreenQuarantine.isQuarantined(item.windowID)
                && (stageManager.activeStageID == item.stageID || activeDisplayStageIDs.contains(item.stageID))
        }
        let shouldSkipNonActivatingRaise: Bool = {
            guard !activateFocusedTab, !eligibleRaiseItems.isEmpty else { return false }
            // FR-008 / P2-4: Never raise tiled pane windows above an active/focused or overlapping
            // unmanaged floating window on the same Stage during passive refreshes.
            let stageIDs = Set(eligibleRaiseItems.map(\.stageID))
            var assignedByStage: [StageID: Set<WindowID>] = [:]
            var liveFloatingByStage: [StageID: [TrackedWindow]] = [:]
            var inactiveByStage: [StageID: Set<WindowID>] = [:]
            let trackedByID = Dictionary(windowTracker.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
            for stageID in stageIDs {
                var assigned = Set<WindowID>()
                for (sdKey, paneMap) in bentoPaneStatesByStageDisplay where sdKey.stageID == stageID {
                    for pane in paneMap.values {
                        assigned.formUnion(pane.windowIDs)
                    }
                }
                for (sdKey, tree) in tileTreesByStageDisplay where sdKey.stageID == stageID {
                    assigned.formUnion(tree.allWindowIDs)
                }
                assignedByStage[stageID] = assigned
                inactiveByStage[stageID] = collectTabStackVisibilitySets(forStageID: stageID).inactive
                let stageWindows = stageManager.stage(for: stageID)?.windows ?? []
                liveFloatingByStage[stageID] = stageWindows.compactMap { wid -> TrackedWindow? in
                    guard !assigned.contains(wid),
                          let w = trackedByID[wid],
                          !w.isFullscreen,
                          !w.isMinimized,
                          !w.isHiddenByApp,
                          !isWindowConcealedByTabStack(wid) else {
                        return nil
                    }
                    return w
                }
            }
            let fallbackFrames = self.lastRequestedFrameByWindowID
            func itemOverlaps(_ itemWID: WindowID, floatingFrame: CGRect) -> Bool {
                guard let itemFrame = trackedByID[itemWID]?.frame ?? fallbackFrames[itemWID],
                      !itemFrame.isNull, itemFrame.width > 0, itemFrame.height > 0,
                      !floatingFrame.isNull, floatingFrame.width > 0, floatingFrame.height > 0 else {
                    return true
                }
                return itemFrame.intersects(floatingFrame)
            }
            let focusedWID = windowTracker.focusedWindowID
            for item in eligibleRaiseItems {
                if let focusedWID,
                   focusedWID != item.windowID,
                   let focusedFloat = liveFloatingByStage[item.stageID]?.first(where: { $0.windowID == focusedWID }),
                   itemOverlaps(item.windowID, floatingFrame: focusedFloat.frame) {
                    return true
                }
            }
            let entries = windowServerSubwindowsProvider()
            var indexByWID: [WindowID: Int] = [:]
            indexByWID.reserveCapacity(entries.count)
            for (idx, entry) in entries.enumerated()
            where entry.layer == 0 && entry.isOnScreen && indexByWID[entry.windowID] == nil {
                indexByWID[entry.windowID] = idx
            }
            var indicesByStage: [StageID: [Int]] = [:]
            for item in eligibleRaiseItems {
                let floats = liveFloatingByStage[item.stageID] ?? []
                let overlappingFloats = floats.filter { itemOverlaps(item.windowID, floatingFrame: $0.frame) }
                guard let itemIdx = indexByWID[item.windowID] else {
                    // Fail safe: if WindowServer snapshot is empty or missing item, do not raise over overlapping floats.
                    if !overlappingFloats.isEmpty {
                        return true
                    }
                    return false
                }
                let overlappingFloatIDs = Set(overlappingFloats.map(\.windowID))
                if entries.prefix(itemIdx).contains(where: { overlappingFloatIDs.contains($0.windowID) }) {
                    return true
                }
                let inactiveSiblings = inactiveByStage[item.stageID] ?? []
                if entries.prefix(itemIdx).contains(where: { inactiveSiblings.contains($0.windowID) }) {
                    return false
                }
                indicesByStage[item.stageID, default: []].append(itemIdx)
            }
            for indices in indicesByStage.values where indices.count > 1 {
                guard let lastIdx = indices.last else { continue }
                if indices.dropLast().contains(where: { $0 <= lastIdx }) {
                    return false
                }
            }
            return true
        }()
        if !shouldSkipNonActivatingRaise {
            for item in eligibleRaiseItems {
                guard !Task.isCancelled, postAnimationRaiseEpoch == expectedEpoch else { return }
                guard !desktopExposureMonitor.isExposureActive,
                      !isAnyDisplayOrFocusedWindowInNativeFullscreen(),
                      !stageManager.isSwitching else {
                    continue
                }
                try? await windowAccessibility.raiseWindow(item.windowID)
            }
        }
        guard !Task.isCancelled,
              !isShutDown,
              postAnimationRaiseEpoch == expectedEpoch else {
            return
        }
        guard !isAnyDisplayOrFocusedWindowInNativeFullscreen() else {
            if activateFocusedTab {
                hasUnfinishedPostAnimationFocusActivation = false
            }
            return
        }
        if activateFocusedTab {
            hasUnfinishedPostAnimationFocusActivation = false
        }
        if activateFocusedTab,
           !hasActiveInteractiveOpenStageSurface(),
           !stageManager.isSwitching,
           let finalTarget = raiseItems.last,
           !nativeFullscreenQuarantine.isQuarantined(finalTarget.windowID),
           stageManager.activeStageID == finalTarget.stageID || activeDisplayStageIDs.contains(finalTarget.stageID) {
            await activateAndFocusWindow(finalTarget.windowID)
        }
        guard !Task.isCancelled, !isShutDown, !isAnyDisplayOrFocusedWindowInNativeFullscreen() else { return }
        if preferencesStore.springAnimationEnabled {
            let nowUptime = ProcessInfo.processInfo.systemUptime
            for item in raiseItems {
                let wid = item.windowID
                guard !isManagedPaneAnimationActive(for: wid),
                      attachedSubwindowFallbackByWindowID[wid] == nil,
                      !completedAttachedSubwindowRebalances.contains(where: { $0.windowID == wid }),
                      !hasActivePostSubwindowCloseRestore(for: wid, nowUptime: nowUptime),
                      let requested = lastRequestedFrameByWindowID[wid] else {
                    continue
                }
                let tracked = windowTracker.window(for: wid)
                let observedFrame: CGRect?
                if windowAccessibility.usesLiveAXClient {
                    observedFrame = LiveWindowFrameParker.liveWindowServerFrameLookup(wid)
                        ?? tracked?.frame
                } else {
                    observedFrame = (try? await windowAccessibility.readWindowSnapshot(
                        windowID: wid,
                        pid: tracked?.pid
                    ))?.frame
                }
                if let observedFrame {
                    _ = recordObservedWindowFrameAfterResize(
                        windowID: wid,
                        requestedFrame: requested,
                        actualFrame: observedFrame,
                        bundleIdentifier: tracked?.bundleIdentifier
                    )
                }
            }
        }
        presetPaneTabOverlayController.syncPanelZOrderRelativeToActiveWindows()
    }

    private func performPostSwitchTabZOrderSettleCheck(
        finalTarget: (stageID: StageID, windowID: WindowID),
        epoch: UInt64
    ) async {
        let inactiveSiblings = collectTabStackVisibilitySets(forStageID: finalTarget.stageID).inactive
        let stepDelaysMs = [60, 120, 240]
        for (stepIndex, delayMs) in stepDelaysMs.enumerated() {
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled,
                  !isShutDown,
                  postAnimationRaiseEpoch == epoch,
                  !desktopExposureMonitor.isExposureActive,
                  !isAnyDisplayOrFocusedWindowInNativeFullscreen(),
                  !stageManager.isSwitching,
                  !hasActiveInteractiveOpenStageSurface() else {
                return
            }
            let activeDisplayStageIDs = Set(stageManager.activeStageIDByDisplay.values)
            guard stageManager.activeStageID == finalTarget.stageID
                || activeDisplayStageIDs.contains(finalTarget.stageID) else {
                return
            }
            if stepIndex == 1 && !inactiveSiblings.isEmpty {
                if let focusedWID = windowTracker.focusedWindowID,
                   focusedWID != finalTarget.windowID,
                   let stage = stageManager.stage(for: finalTarget.stageID),
                   stage.windows.contains(focusedWID) {
                    var assignedOnStage = Set<WindowID>()
                    for (sdKey, paneMap) in bentoPaneStatesByStageDisplay where sdKey.stageID == finalTarget.stageID {
                        for pane in paneMap.values {
                            assignedOnStage.formUnion(pane.windowIDs)
                        }
                    }
                    if !assignedOnStage.contains(focusedWID) {
                        return
                    }
                }
                let frontToBack = AppContainer.captureOnScreenFrontToBackWindowIDs()
                let activeIdx = frontToBack.firstIndex(of: finalTarget.windowID)
                let hasInactiveSiblingInFront: Bool = {
                    if let activeIdx {
                        return frontToBack.prefix(activeIdx).contains { inactiveSiblings.contains($0) }
                    }
                    return frontToBack.contains { inactiveSiblings.contains($0) }
                }()
                if hasInactiveSiblingInFront {
                    await activateAndFocusWindow(finalTarget.windowID)
                    guard !Task.isCancelled, !isShutDown, !isAnyDisplayOrFocusedWindowInNativeFullscreen() else { return }
                }
            }
            presetPaneTabOverlayController.syncPanelZOrderRelativeToActiveWindows()
        }
    }

    func applyTargetFrames(_ targets: [WindowID: CGRect], resetDriftAttempts: Bool = true) async {
        guard !targets.isEmpty,
              !desktopExposureMonitor.isExposureActive,
              !isAnyDisplayOrFocusedWindowInNativeFullscreen() else {
            return
        }
        var filteredTargets = targets.filter {
            !nativeFullscreenQuarantine.isQuarantined($0.key)
                && !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: $0.key)
                && !inFlightSubwindowRebalanceWindowIDs.contains($0.key)
        }
        for wid in Array(filteredTargets.keys) {
            if let activeFallback = attachedSubwindowFallbackByWindowID[wid] {
                filteredTargets[wid] = activeFallback.fallbackFrame
            }
            if activeManagedPaneTransitionTokenByWindowID[wid] != nil,
               let candidateRect = filteredTargets[wid] {
                let bundleID = windowTracker.window(for: wid)?.bundleIdentifier
                let quantizedCandidate = nativeSpaceCoordinator.quantizeIfTerminal(
                    frame: candidateRect,
                    bundleIdentifier: bundleID
                )
                let sameTargetAsInFlightTransition: Bool = {
                    guard let inFlightTarget = lastRequestedFrameByWindowID[wid] else { return false }
                    return abs(inFlightTarget.origin.x - quantizedCandidate.origin.x) <= 2.0
                        && abs(inFlightTarget.origin.y - quantizedCandidate.origin.y) <= 2.0
                        && abs(inFlightTarget.width - quantizedCandidate.width) <= 2.0
                        && abs(inFlightTarget.height - quantizedCandidate.height) <= 2.0
                }()
                if sameTargetAsInFlightTransition && !tileAnimator.activeWindowIDs.contains(wid) {
                    filteredTargets.removeValue(forKey: wid)
                } else {
                    _ = activeManagedPaneTransitionTokenByWindowID.removeValue(forKey: wid)
                }
            }
        }
        guard !filteredTargets.isEmpty else { return }

        var bundleIDs: [WindowID: String?] = [:]
        bundleIDs.reserveCapacity(filteredTargets.count)
        for wid in filteredTargets.keys {
            bundleIDs[wid] = windowTracker.window(for: wid)?.bundleIdentifier
        }

        driftRepairScheduler.recordExpectedFrames(
            filteredTargets,
            resetUnchangedAttempts: resetDriftAttempts
        )

        var preQuantizedByWID: [WindowID: CGRect] = [:]
        preQuantizedByWID.reserveCapacity(filteredTargets.count)
        for (wid, rect) in filteredTargets {
            let bundleID = bundleIDs[wid] ?? nil
            let quantized = nativeSpaceCoordinator.quantizeIfTerminal(
                frame: rect,
                bundleIdentifier: bundleID
            )
            preQuantizedByWID[wid] = quantized
            if !tileAnimator.activeWindowIDs.contains(wid),
               let mTarget = managedPaneTargetsByWindowID[wid],
               isTargetCurrentlyActiveNonNative(mTarget),
               let liveFrame = windowTracker.window(for: wid)?.frame,
               nativeSpaceCoordinator.isFrameConverged(
                   actual: liveFrame,
                   expected: quantized,
                   bundleIdentifier: bundleID,
                   windowID: wid
               ) {
                provenConvergedPaneSizeByWindowID[wid] = quantized.size
                _ = standaloneUnderflowSnapAttemptsByWindowID.removeValue(forKey: wid)
                _ = exhaustedStandaloneUnderflowSnapByWindowID.removeValue(forKey: wid)
            }
        }

        let changedTargets = filteredTargets.filter { wid, rect in
            let quantized = preQuantizedByWID[wid] ?? rect
            guard let liveFrame = windowTracker.window(for: wid)?.frame,
                  let prevRequested = lastRequestedFrameByWindowID[wid] else {
                return true
            }
            let liveMatches = abs(liveFrame.origin.x - quantized.origin.x) <= 1.0
                && abs(liveFrame.origin.y - quantized.origin.y) <= 1.0
                && abs(liveFrame.width - quantized.width) <= 1.0
                && abs(liveFrame.height - quantized.height) <= 1.0
            let prevMatches = abs(prevRequested.origin.x - quantized.origin.x) <= 1.0
                && abs(prevRequested.origin.y - quantized.origin.y) <= 1.0
                && abs(prevRequested.width - quantized.width) <= 1.0
                && abs(prevRequested.height - quantized.height) <= 1.0
            return !(liveMatches && prevMatches)
        }
        for wid in filteredTargets.keys where changedTargets[wid] == nil {
            _ = observedConstrainedFrameByWindowID.removeValue(forKey: wid)
            if let liveFrame = windowTracker.window(for: wid)?.frame {
                lastObservedWindowFrameByID[wid] = liveFrame
            }
        }
        guard !changedTargets.isEmpty else {
            return
        }

        var quantizedByWID: [WindowID: CGRect] = [:]
        quantizedByWID.reserveCapacity(changedTargets.count)
        for (wid, rect) in changedTargets {
            let quantized = nativeSpaceCoordinator.quantizeIfTerminal(
                frame: rect,
                bundleIdentifier: bundleIDs[wid] ?? nil
            )
            quantizedByWID[wid] = quantized
            lastRequestedFrameByWindowID[wid] = quantized
            lastObservedWindowFrameByID[wid] = quantized
        }

        if preferencesStore.springAnimationEnabled {
            let entries = windowServerSubwindowsProvider()
            let parkGuardDisplayBounds = monitorManager.connectedMonitors().map(\.frame)
            // Bugs 1 & 2: never spring-animate a window whose current frame is at the parked corner,
            // otherwise TileAnimator visibly flies it in from the bottom-right edge.
            let startsFromParkedCorner: (WindowID) -> Bool = { wid in
                if self.liveWindowFrameParker.isWindowTrackedAsParkedOrRolledBack(wid) {
                    return true
                }
                guard !parkGuardDisplayBounds.isEmpty else { return false }
                let candidates = [
                    entries.first(where: { $0.windowID == wid })?.frame,
                    self.windowTracker.window(for: wid)?.frame
                ].compactMap { $0 }
                return candidates.contains {
                    LiveWindowFrameParker.isFrameCornerParked($0, in: parkGuardDisplayBounds)
                }
            }
            var directTargets: [WindowID: CGRect] = [:]
            var animatedTargets: [WindowID: CGRect] = [:]
            if !entries.isEmpty {
                for (wid, rect) in changedTargets {
                    if startsFromParkedCorner(wid) {
                        directTargets[wid] = rect
                        continue
                    }
                    if let mTarget = managedPaneTargetsByWindowID[wid] {
                        let liveFrame = entries.first(where: { $0.windowID == wid && $0.ownerPID == mTarget.pid })?.frame
                            ?? windowTracker.window(for: wid)?.frame
                            ?? rect
                        let overflowsTarget = liveFrame.width > rect.width + 12
                            || abs(liveFrame.minX - rect.minX) > 12
                        let underflowsProvenTarget = hasProvenConvergedPaneSize(for: wid, matching: rect.size)
                            && (liveFrame.width < rect.width - 12 || liveFrame.height < rect.height - 12)
                        let hasRightDocked = AttachedSubwindowGeometry.detectRightDockedSubwindow(
                            parentWindowID: wid,
                            parentPID: mTarget.pid,
                            parentFrame: liveFrame,
                            entries: entries,
                            excludedTopLevelWindowIDs: managedIndependentWindowIDs(excluding: wid)
                        ) != nil
                        if overflowsTarget || underflowsProvenTarget || hasRightDocked || hasActivePostSubwindowCloseRestore(for: wid) {
                            directTargets[wid] = rect
                            continue
                        }
                    } else if hasActivePostSubwindowCloseRestore(for: wid) {
                        directTargets[wid] = rect
                        continue
                    }
                    animatedTargets[wid] = rect
                }
            } else {
                for (wid, rect) in changedTargets {
                    if hasActivePostSubwindowCloseRestore(for: wid) || startsFromParkedCorner(wid) {
                        directTargets[wid] = rect
                    } else {
                        animatedTargets[wid] = rect
                    }
                }
            }
            if !directTargets.isEmpty {
                tileAnimator.cancel(windowIDs: Set(directTargets.keys))
                await applyTargetFramesImmediately(
                    directTargets,
                    quantizedByWID: quantizedByWID,
                    bundleIDs: bundleIDs
                )
            }
            if !animatedTargets.isEmpty {
                _ = tileAnimator.setTargets(
                    animatedTargets,
                    currentFrames: allActiveDisplayFramesSnapshot(),
                    bundleIDs: bundleIDs,
                    animated: true
                )
            }
        } else {
            await applyTargetFramesImmediately(
                changedTargets,
                quantizedByWID: quantizedByWID,
                bundleIDs: bundleIDs
            )
        }
    }

    private func applyTargetFramesImmediately(
        _ targets: [WindowID: CGRect],
        quantizedByWID: [WindowID: CGRect],
        bundleIDs: [WindowID: String?]
    ) async {
        let mutations = targets.map { wid, rect -> WindowFrameMutation in
            let quantized = quantizedByWID[wid] ?? rect
            return WindowFrameMutation(windowID: wid, frame: quantized, animated: false)
        }
        let results = (try? await windowAccessibility.applyBatchFrames(mutations)) ?? []
        for result in results where result.succeeded {
            guard let applied = result.appliedFrame else { continue }
            lastObservedWindowFrameByID[result.windowID] = applied
            _ = recordObservedWindowFrameAfterResize(
                windowID: result.windowID,
                requestedFrame: result.requestedFrame,
                actualFrame: applied,
                bundleIdentifier: bundleIDs[result.windowID] ?? nil,
                fromDirectAXWrite: true
            )
            if observedConstrainedFrameByWindowID[result.windowID] != nil {
                driftRepairScheduler.recordExpectedFrames(
                    [result.windowID: applied],
                    resetUnchangedAttempts: false
                )
                driftRepairScheduler.exhaustAttempts(for: result.windowID)
            }
        }
    }

    enum ManagedPaneTransitionInterpolator {
        static func durationSeconds(
            from startFrame: CGRect,
            to targetFrame: CGRect,
            springStiffness: Double
        ) -> TimeInterval {
            let maxDelta = max(
                abs(targetFrame.origin.x - startFrame.origin.x),
                abs(targetFrame.origin.y - startFrame.origin.y),
                abs(targetFrame.width - startFrame.width),
                abs(targetFrame.height - startFrame.height)
            )
            let travelRatio = min(1.0, max(0.0, Double(maxDelta - 24.0) / 800.0))
            let baseDuration = 0.17 + 0.07 * travelRatio
            let clampedStiffness = min(max(springStiffness, 40.0), 1200.0)
            let stiffnessScale = sqrt(320.0 / clampedStiffness)
            return min(0.36, max(0.11, baseDuration * stiffnessScale))
        }

        static func easeOutCubic(_ progress: Double) -> Double {
            let u = min(max(progress, 0.0), 1.0)
            let inv = 1.0 - u
            return 1.0 - inv * inv * inv
        }

        static func interpolatedFrame(
            from startFrame: CGRect,
            to targetFrame: CGRect,
            progress: Double
        ) -> CGRect {
            if progress >= 1.0 {
                return targetFrame
            }
            let eased = CGFloat(easeOutCubic(progress))
            let raw = CGRect(
                x: startFrame.origin.x + (targetFrame.origin.x - startFrame.origin.x) * eased,
                y: startFrame.origin.y + (targetFrame.origin.y - startFrame.origin.y) * eased,
                width: startFrame.size.width + (targetFrame.size.width - startFrame.size.width) * eased,
                height: startFrame.size.height + (targetFrame.size.height - startFrame.size.height) * eased
            )
            return LayoutGeometry.pixelSnap(raw, backingScaleFactor: 1.0)
        }
    }

    struct ManagedPaneTransitionOutcome: Sendable, Equatable {
        let appliedFrame: CGRect?
        let framesEmitted: Int
        let wasPreempted: Bool
        let hitConstraintOrRejection: Bool
    }

    private func isManagedPaneTargetStillEligible(
        windowID: WindowID,
        expectedStageID: StageID?,
        expectedDisplayKey: String?,
        requireActiveNonNativeTarget: Bool
    ) -> Bool {
        if requireActiveNonNativeTarget {
            guard let target = managedPaneTargetsByWindowID[windowID],
                  isTargetCurrentlyActiveNonNative(target) else {
                return false
            }
            if let expectedStageID, target.stageID != expectedStageID {
                return false
            }
            if let expectedDisplayKey, target.displayKey != expectedDisplayKey {
                return false
            }
        } else if let expectedStageID {
            guard let stage = stageManager.stage(for: expectedStageID),
                  stage.windows.contains(windowID) else {
                return false
            }
            if let expectedDisplayKey {
                let resolvedMode = windowBehaviorRules.resolvedDisplayMode(for: expectedDisplayKey, stageMode: stage.mode)
                guard resolvedMode != .native,
                      isStageCurrentlyActiveOnDisplay(stageID: expectedStageID, displayKey: expectedDisplayKey) else {
                    return false
                }
            } else {
                guard stage.mode != .native,
                      stageManager.activeStageID == expectedStageID
                          || stageManager.activeStageIDByDisplay.values.contains(expectedStageID) else {
                    return false
                }
            }
        }
        return true
    }

    private func isManagedPaneTransitionStillValid(
        windowID: WindowID,
        token: UUID,
        expectedStageID: StageID?,
        expectedDisplayKey: String?,
        requireActiveNonNativeTarget: Bool
    ) -> Bool {
        guard !Task.isCancelled,
              !isShutDown,
              activeManagedPaneTransitionTokenByWindowID[windowID] == token,
              !desktopExposureMonitor.isExposureActive,
              !isDockDesktopExposureActive,
              !isAnyDisplayOrFocusedWindowInNativeFullscreen(),
              !nativeFullscreenQuarantine.isQuarantined(windowID),
              !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: windowID),
              !nativeSpaceCoordinator.isRelayoutPaused,
              !stageManager.isSwitching,
              !isActiveWindowManagementDragInProgress(),
              !tileAnimator.activeWindowIDs.contains(windowID),
              !OpenStageMotionPreferences.shouldReduceMotion,
              preferencesStore.springAnimationEnabled else {
            return false
        }
        return isManagedPaneTargetStillEligible(
            windowID: windowID,
            expectedStageID: expectedStageID,
            expectedDisplayKey: expectedDisplayKey,
            requireActiveNonNativeTarget: requireActiveNonNativeTarget
        )
    }

    @discardableResult
    func applyManagedPaneTransition(
        windowID: WindowID,
        pid: pid_t,
        from startFrame: CGRect,
        to targetFrame: CGRect,
        bundleIdentifier: String?,
        expectedStageID: StageID? = nil,
        expectedDisplayKey: String? = nil,
        resetDriftAttempts: Bool = true,
        manageInFlightGuard: Bool = true,
        requireActiveNonNativeTarget: Bool = true,
        recordResizeOutcome: Bool = true
    ) async -> ManagedPaneTransitionOutcome {
        guard !Task.isCancelled,
              !isShutDown,
              !desktopExposureMonitor.isExposureActive,
              !isDockDesktopExposureActive,
              !isAnyDisplayOrFocusedWindowInNativeFullscreen(),
              !nativeFullscreenQuarantine.isQuarantined(windowID),
              !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: windowID),
              !(manageInFlightGuard && isManagedPaneAnimationActive(for: windowID)) else {
            return ManagedPaneTransitionOutcome(
                appliedFrame: nil,
                framesEmitted: 0,
                wasPreempted: true,
                hitConstraintOrRejection: false
            )
        }

        let quantizedTarget = nativeSpaceCoordinator.quantizeIfTerminal(
            frame: targetFrame,
            bundleIdentifier: bundleIdentifier
        )
        driftRepairScheduler.recordExpectedFrames(
            [windowID: targetFrame],
            resetUnchangedAttempts: resetDriftAttempts
        )
        lastRequestedFrameByWindowID[windowID] = quantizedTarget
        tileAnimator.cancel(windowIDs: [windowID])

        let frameMaxDelta: (CGRect, CGRect) -> CGFloat = { a, b in
            max(
                abs(a.origin.x - b.origin.x),
                abs(a.origin.y - b.origin.y),
                abs(a.width - b.width),
                abs(a.height - b.height)
            )
        }

        let maxInitialDelta = frameMaxDelta(startFrame, quantizedTarget)
        if maxInitialDelta <= 1.0 {
            _ = observedConstrainedFrameByWindowID.removeValue(forKey: windowID)
            lastObservedWindowFrameByID[windowID] = startFrame
            return ManagedPaneTransitionOutcome(
                appliedFrame: startFrame,
                framesEmitted: 0,
                wasPreempted: false,
                hitConstraintOrRejection: false
            )
        }

        let shouldAnimate = preferencesStore.springAnimationEnabled
            && !OpenStageMotionPreferences.shouldReduceMotion
            && !nativeSpaceCoordinator.isRelayoutPaused
            && !stageManager.isSwitching
            && !isActiveWindowManagementDragInProgress()
            && maxInitialDelta > 4.0

        if !shouldAnimate {
            let mutation = WindowFrameMutation(
                windowID: windowID,
                pid: pid,
                frame: quantizedTarget,
                animated: false
            )
            let results = (try? await windowAccessibility.applyBatchFrames([mutation])) ?? []
            guard !Task.isCancelled,
                  !isShutDown,
                  isManagedPaneTargetStillEligible(
                      windowID: windowID,
                      expectedStageID: expectedStageID,
                      expectedDisplayKey: expectedDisplayKey,
                      requireActiveNonNativeTarget: requireActiveNonNativeTarget
                  ) else {
                return ManagedPaneTransitionOutcome(
                    appliedFrame: nil,
                    framesEmitted: 0,
                    wasPreempted: true,
                    hitConstraintOrRejection: false
                )
            }
            let first = results.first
            let succeeded = first?.succeeded == true
            let applied = first?.appliedFrame ?? (succeeded ? quantizedTarget : nil)
            if let applied {
                lastObservedWindowFrameByID[windowID] = applied
                if recordResizeOutcome {
                    _ = recordObservedWindowFrameAfterResize(
                        windowID: windowID,
                        requestedFrame: quantizedTarget,
                        actualFrame: applied,
                        bundleIdentifier: bundleIdentifier,
                        fromDirectAXWrite: true
                    )
                    if observedConstrainedFrameByWindowID[windowID] != nil {
                        driftRepairScheduler.recordExpectedFrames(
                            [windowID: applied],
                            resetUnchangedAttempts: false
                        )
                        driftRepairScheduler.exhaustAttempts(for: windowID)
                    }
                }
            }
            return ManagedPaneTransitionOutcome(
                appliedFrame: applied,
                framesEmitted: succeeded ? 1 : 0,
                wasPreempted: false,
                hitConstraintOrRejection: !succeeded
            )
        }

        let transitionToken = UUID()
        activeManagedPaneTransitionTokenByWindowID[windowID] = transitionToken
        defer {
            if activeManagedPaneTransitionTokenByWindowID[windowID] == transitionToken {
                activeManagedPaneTransitionTokenByWindowID.removeValue(forKey: windowID)
            }
        }

        let leasedPIDs = await windowAccessibility.acquireAnimationSessionLeases(
            for: [
                WindowFrameMutation(
                    windowID: windowID,
                    pid: pid,
                    frame: quantizedTarget,
                    animated: true
                )
            ],
            excludingPIDs: []
        )

        let springConfig = preferencesStore.currentSpringConfiguration
        let durationSeconds = ManagedPaneTransitionInterpolator.durationSeconds(
            from: startFrame,
            to: quantizedTarget,
            springStiffness: springConfig.stiffness
        )
        let maxStepDt = min(springConfig.maxDeltaTime, durationSeconds / 4.0)
        let frameIntervalNs = max(1_000_000, managedPaneTransitionFrameIntervalNanoseconds)
        let isTerminal = nativeSpaceCoordinator.quantizationPolicy.isCharacterGridApp(bundleIdentifier: bundleIdentifier)

        var previousTick = ContinuousClock.now
        var accumulatedSeconds: TimeInterval = 0
        var lastSentRect = startFrame
        var lastObservedRect = startFrame
        var lastAppliedRect: CGRect?
        var framesEmitted = 0
        var wasPreempted = false
        var hitConstraintOrRejection = false
        var axWriteFailed = false

        let maxFrames = 60
        for frameIndex in 1...maxFrames {
            guard isManagedPaneTransitionStillValid(
                windowID: windowID,
                token: transitionToken,
                expectedStageID: expectedStageID,
                expectedDisplayKey: expectedDisplayKey,
                requireActiveNonNativeTarget: requireActiveNonNativeTarget
            ) else {
                wasPreempted = true
                break
            }

            if frameIndex > 1 {
                try? await Task.sleep(nanoseconds: frameIntervalNs)
                guard isManagedPaneTransitionStillValid(
                    windowID: windowID,
                    token: transitionToken,
                    expectedStageID: expectedStageID,
                    expectedDisplayKey: expectedDisplayKey,
                    requireActiveNonNativeTarget: requireActiveNonNativeTarget
                ) else {
                    wasPreempted = true
                    break
                }
            }

            let now = ContinuousClock.now
            let elapsed = previousTick.duration(to: now)
            previousTick = now
            let rawDt = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
            let clampedDt = min(max(rawDt, 1.0 / 240.0), maxStepDt)
            accumulatedSeconds += clampedDt

            let progress = frameIndex == maxFrames ? 1.0 : min(1.0, accumulatedSeconds / durationSeconds)
            let isFinalStep = progress >= 1.0
            let rawStep = ManagedPaneTransitionInterpolator.interpolatedFrame(
                from: startFrame,
                to: quantizedTarget,
                progress: progress
            )
            let stepRect = isFinalStep
                ? quantizedTarget
                : nativeSpaceCoordinator.quantizeIfTerminal(frame: rawStep, bundleIdentifier: bundleIdentifier)

            if !isFinalStep && frameMaxDelta(stepRect, lastSentRect) < 1.0 {
                continue
            }

            let mutation = WindowFrameMutation(
                windowID: windowID,
                pid: pid,
                frame: stepRect,
                animated: !isFinalStep
            )
            let results = (try? await windowAccessibility.applyBatchFrames(
                [mutation],
                freezeCompositor: false
            )) ?? []
            guard isManagedPaneTransitionStillValid(
                windowID: windowID,
                token: transitionToken,
                expectedStageID: expectedStageID,
                expectedDisplayKey: expectedDisplayKey,
                requireActiveNonNativeTarget: requireActiveNonNativeTarget
            ) else {
                wasPreempted = true
                break
            }
            guard let first = results.first, first.succeeded else {
                axWriteFailed = true
                hitConstraintOrRejection = true
                break
            }

            let applied = first.appliedFrame ?? stepRect
            let targetAxes: [CGFloat] = [
                quantizedTarget.origin.x,
                quantizedTarget.origin.y,
                quantizedTarget.size.width,
                quantizedTarget.size.height
            ]
            let prevAxes: [CGFloat] = [
                lastObservedRect.origin.x,
                lastObservedRect.origin.y,
                lastObservedRect.size.width,
                lastObservedRect.size.height
            ]
            let stepAxes: [CGFloat] = [
                stepRect.origin.x,
                stepRect.origin.y,
                stepRect.size.width,
                stepRect.size.height
            ]
            let appliedAxes: [CGFloat] = [
                applied.origin.x,
                applied.origin.y,
                applied.size.width,
                applied.size.height
            ]

            var anyUnconvergedAxisBlocked = false
            var anyUnconvergedAxisStillMoving = false
            for axis in 0..<4 {
                let prevAxisDist = abs(targetAxes[axis] - prevAxes[axis])
                guard prevAxisDist > 0.5 else { continue }
                let threshold: CGFloat = (axis >= 2 && isTerminal) ? 20.0 : 6.0
                let reqAdvance = abs(stepAxes[axis] - prevAxes[axis])
                let stepErr = abs(appliedAxes[axis] - stepAxes[axis])
                let newAxisDist = abs(targetAxes[axis] - appliedAxes[axis])
                let madeProgress = newAxisDist < prevAxisDist - 1.5
                let isBlocked = reqAdvance >= threshold && stepErr > 4.0 && !madeProgress
                if isBlocked {
                    anyUnconvergedAxisBlocked = true
                } else {
                    anyUnconvergedAxisStillMoving = true
                }
            }

            lastSentRect = stepRect
            lastObservedRect = applied
            lastAppliedRect = applied
            lastObservedWindowFrameByID[windowID] = applied
            framesEmitted += 1

            if !isFinalStep && anyUnconvergedAxisBlocked && !anyUnconvergedAxisStillMoving {
                hitConstraintOrRejection = true
                break
            }

            if isFinalStep {
                break
            }
        }

        if activeManagedPaneTransitionTokenByWindowID[windowID] == transitionToken {
            activeManagedPaneTransitionTokenByWindowID.removeValue(forKey: windowID)
        }

        if !leasedPIDs.isEmpty {
            await windowAccessibility.releaseAnimationSessionLeases(for: leasedPIDs)
        }

        if !wasPreempted
            && !axWriteFailed
            && framesEmitted > 0
            && recordResizeOutcome,
           let finalApplied = lastAppliedRect {
            _ = recordObservedWindowFrameAfterResize(
                windowID: windowID,
                requestedFrame: quantizedTarget,
                actualFrame: finalApplied,
                bundleIdentifier: bundleIdentifier,
                fromDirectAXWrite: true
            )
            if observedConstrainedFrameByWindowID[windowID] != nil {
                driftRepairScheduler.recordExpectedFrames(
                    [windowID: finalApplied],
                    resetUnchangedAttempts: false
                )
                driftRepairScheduler.exhaustAttempts(for: windowID)
            }
        }

        drainPendingPostConvergenceRecheckIfIdle()

        return ManagedPaneTransitionOutcome(
            appliedFrame: lastAppliedRect,
            framesEmitted: framesEmitted,
            wasPreempted: wasPreempted,
            hitConstraintOrRejection: hitConstraintOrRejection
        )
    }

    private func drainPendingPostConvergenceRecheckIfIdle() {
        guard hasPendingPostConvergenceRecheck,
              !isShutDown,
              !isPerformingManagedWindowDriftConvergence,
              !suppressAttachedSubwindowRebalance,
              inFlightSubwindowRebalanceWindowIDs.isEmpty,
              activeManagedPaneTransitionTokenByWindowID.isEmpty else {
            return
        }
        hasPendingPostConvergenceRecheck = false
        scheduleManagedWindowDriftConvergenceIfNeeded(immediate: false)
    }

    func isActiveWindowManagementDragInProgress() -> Bool {
        isDragInteractionActive
            || dragCoordinator.isDragging
            || bspResizeOverlayController.draggingSplitID != nil
            || activePresetContainerDrag != nil
    }

    func isUserDragOrAnimationInProgress() -> Bool {
        if isActiveWindowManagementDragInProgress() || tileAnimator.isAnimating {
            return true
        }
        if runtimeConfiguration.orderPanelsOnScreen,
           NSApp != nil,
           (NSEvent.pressedMouseButtons & 1) != 0 {
            return true
        }
        return false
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

    private func isRightDockedAttachedSubwindow(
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

    private func isStageCurrentlyActiveOnDisplay(stageID: StageID, displayKey: String) -> Bool {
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

    func hasManagedPaneOverflow(for windows: [TrackedWindow]) -> Bool {
        guard !suppressAttachedSubwindowRebalance,
              !managedPaneTargetsByWindowID.isEmpty else {
            return false
        }
        let entries = windowServerSubwindowsProvider()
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

    private func isTrackedWindowEligibleForManagedPaneRestore(_ tracked: TrackedWindow) -> Bool {
        !tracked.isMinimized
            && !tracked.isHiddenByApp
            && !tracked.isFullscreen
            && !isWindowAlphaOffscreenStashed(tracked.windowID)
            && !tabStackAppHiddenWindowIDs.contains(tracked.windowID)
            && !isWindowMinimizedByTabStack(tracked.windowID)
            && !retainedMinimizedTabWindowIDs.contains(tracked.windowID)
            && !isWindowParkedOrCoveredByTabStack(tracked.windowID)
            && !nativeFullscreenQuarantine.isQuarantined(tracked.windowID)
            && !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: tracked.windowID)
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

    func hasManagedPaneUnderflow(for windows: [TrackedWindow]) -> Bool {
        guard !suppressAttachedSubwindowRebalance,
              !managedPaneTargetsByWindowID.isEmpty else {
            return false
        }
        let entries = windowServerSubwindowsProvider()
        guard !entries.isEmpty else {
            return false
        }
        let displayBounds = monitorManager.connectedMonitors().map(\.frame)
        for w in windows {
            let tracked = windowTracker.window(for: w.windowID) ?? w
            guard isTrackedWindowEligibleForManagedPaneRestore(tracked),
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
                if !self.hasManagedPaneOverflow(for: allTracked)
                    && !self.hasManagedPaneUnderflow(for: allTracked)
                    && !self.shouldScheduleManagedDriftConvergenceForSnapshot(allTracked) {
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
        for (wid, target) in managedPaneTargetsByWindowID {
            guard isTargetCurrentlyActiveNonNative(target),
                  activeStageIDs.contains(target.stageID),
                  !tabStackAppHiddenWindowIDs.contains(wid),
                  !isWindowMinimizedByTabStack(wid),
                  !retainedMinimizedTabWindowIDs.contains(wid),
                  !isWindowParkedOrCoveredByTabStack(wid),
                  !nativeFullscreenQuarantine.isQuarantined(wid),
                  !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: wid) else {
                continue
            }
            await windowAccessibility.healInvertedCompanionOverlaysIfNeeded(pid: target.pid, windowID: wid)
        }
        let allTracked = windowTracker.windows
        if shouldScheduleManagedDriftConvergenceForSnapshot(allTracked) {
            scheduleManagedWindowDriftConvergenceIfNeeded()
        } else if hasManagedPaneOverflow(for: allTracked) || hasManagedPaneUnderflow(for: allTracked) {
            scheduleManagedWindowFollowUpProbes()
        }
    }

    func shouldScheduleManagedDriftConvergence(forWindow window: TrackedWindow) -> Bool {
        shouldScheduleManagedDriftConvergenceForSnapshot([window])
    }

    func shouldScheduleManagedDriftConvergenceForSnapshot(_ windows: [TrackedWindow]) -> Bool {
        guard !suppressAttachedSubwindowRebalance,
              (!managedPaneTargetsByWindowID.isEmpty
                  || !attachedSubwindowFallbackByWindowID.isEmpty
                  || !postSubwindowCloseRestoreUntilByWindowID.isEmpty
                  || !completedAttachedSubwindowRebalances.isEmpty) else {
            return false
        }
        let entries = windowServerSubwindowsProvider()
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
                guard isTrackedWindowEligibleForManagedPaneRestore(tracked) else {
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

    func healManagedTargetsWithAttachedSubwindowsIfNeeded(targets: [ManagedWindowTarget]) async {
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
                initialMatch: match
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
                    recordResizeOutcome: true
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
                        recordResizeOutcome: false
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
                        recordResizeOutcome: false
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
                        recordResizeOutcome: true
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
        initialMatch: AttachedRightSubwindowMatch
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
            recordResizeOutcome: false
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

    func performBoundedDriftRepairIfNeeded() async {
        guard !desktopExposureMonitor.isExposureActive,
              !isAnyDisplayOrFocusedWindowInNativeFullscreen() else {
            return
        }
        let actualFrames = allActiveDisplayFramesSnapshot()
        var bundleIDs: [WindowID: String?] = [:]
        for w in windowTracker.windows {
            bundleIDs[w.windowID] = w.bundleIdentifier
        }
        let repairs = driftRepairScheduler.driftedTargets(actualFrames: actualFrames, bundleIDs: bundleIDs).filter {
            !nativeFullscreenQuarantine.isQuarantined($0.key)
                && !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: $0.key)
                && attachedSubwindowFallbackByWindowID[$0.key] == nil
                && !inFlightSubwindowRebalanceWindowIDs.contains($0.key)
        }
        guard !repairs.isEmpty else { return }
        await applyTargetFrames(repairs, resetDriftAttempts: false)
    }

    func installWorkspaceAppObservers() {
        if appUnhideObserver == nil {
            appUnhideObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didUnhideApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let unhiddenApp = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let unhiddenPID = unhiddenApp?.processIdentifier ?? 0
                let notificationBundleID = unhiddenApp?.bundleIdentifier?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                Task { @MainActor [weak self] in
                    guard let self, self.isStarted, !self.stageManager.isSwitching else { return }
                    let isExplicitSystemChromeClick = self.hasRecentSystemChromeActivationClick()
                    let preRefreshBundleID = notificationBundleID
                        ?? self.windowTracker.windows.first(where: { $0.pid == unhiddenPID })?.bundleIdentifier?.lowercased()
                    if unhiddenPID > 0,
                       unhiddenPID != ProcessInfo.processInfo.processIdentifier,
                       !isExplicitSystemChromeClick,
                       self.isLikelyFinderInitiatedHandoff(
                           toPID: unhiddenPID,
                           bundleID: preRefreshBundleID,
                           visibleStageIDs: self.currentVisibleStageIDSet()
                       ) {
                        self.stageManager.recordRecentUserInitiatedOpen(pid: unhiddenPID, duration: 3.5)
                        self.concealAllInactiveStageWindows(
                            forPID: unhiddenPID,
                            visibleStageIDs: self.currentVisibleStageIDSet()
                        )
                    }
                    await self.windowTracker.refreshAll()
                    if self.shouldAutoRetileAnyActiveMonitor(),
                       !self.isAnyDisplayOrFocusedWindowInNativeFullscreen() {
                        await self.performBoundedDriftRepairIfNeeded()
                    }
                    guard unhiddenPID > 0,
                          unhiddenPID != ProcessInfo.processInfo.processIdentifier else {
                        return
                    }
                    let unhiddenBundleID = preRefreshBundleID
                        ?? self.windowTracker.windows.first(where: { $0.pid == unhiddenPID })?.bundleIdentifier?.lowercased()
                    if !isExplicitSystemChromeClick,
                       !self.stageManager.hasRecentUserInitiatedOpen(forPID: unhiddenPID),
                       self.isLikelyFinderInitiatedHandoff(
                           toPID: unhiddenPID,
                           bundleID: unhiddenBundleID,
                           visibleStageIDs: self.currentVisibleStageIDSet()
                       ) {
                        self.stageManager.recordRecentUserInitiatedOpen(pid: unhiddenPID, duration: 3.5)
                        self.concealAllInactiveStageWindows(
                            forPID: unhiddenPID,
                            visibleStageIDs: self.currentVisibleStageIDSet()
                        )
                    }
                    if self.tabStackAppHiddenPIDs.contains(unhiddenPID) {
                        let isExplicitChrome = isExplicitSystemChromeClick
                            || self.hasRecentSystemChromeActivationClick()
                        let isTabStackBounce = !isExplicitChrome
                            && (self.isCommittingTabStackSelection || self.isPIDInTabStackHideBounceWindow(unhiddenPID))
                        if isExplicitChrome
                            || (!isTabStackBounce && NSWorkspace.shared.frontmostApplication?.processIdentifier == unhiddenPID) {
                            self.tabStackAppHiddenPIDs.remove(unhiddenPID)
                            self.windowTracker.markApplicationsUnhidden(pids: [unhiddenPID])
                            if isExplicitChrome {
                                try? await Task.sleep(for: .milliseconds(40))
                                guard !Task.isCancelled, self.isStarted, !self.stageManager.isSwitching else { return }
                            }
                            await self.handleApplicationActivated(pid: unhiddenPID)
                            return
                        }
                        if self.stageManager.hasRecentUserInitiatedOpen(forPID: unhiddenPID) {
                            self.tabStackAppHiddenPIDs.remove(unhiddenPID)
                            self.windowTracker.markApplicationsUnhidden(pids: [unhiddenPID])
                            try? await Task.sleep(for: .milliseconds(180))
                            guard !Task.isCancelled, self.isStarted, !self.stageManager.isSwitching else { return }
                            await self.windowTracker.refresh(pid: unhiddenPID)
                            self.stageManager.reconcileTrackedWindowsNow()
                            await self.stageManager.waitForPendingTrackerEvents()
                            return
                        }
                        if self.stageManager.hasActiveOrRecentOverlayWindow(forPID: unhiddenPID) {
                            self.tabStackAppHiddenPIDs.remove(unhiddenPID)
                            self.scheduleDeferredTabStackOverlayResync(for: unhiddenPID)
                            return
                        }
                        try? await Task.sleep(for: .milliseconds(60))
                        guard !Task.isCancelled,
                              self.isStarted,
                              !self.stageManager.isSwitching,
                              !self.desktopExposureMonitor.isExposureActive else {
                            return
                        }
                        let postSleepExplicitChrome = self.hasRecentSystemChromeActivationClick()
                        let postSleepTabStackBounce = !postSleepExplicitChrome
                            && (self.isCommittingTabStackSelection || self.isPIDInTabStackHideBounceWindow(unhiddenPID))
                        if postSleepExplicitChrome
                            || (!postSleepTabStackBounce && NSWorkspace.shared.frontmostApplication?.processIdentifier == unhiddenPID) {
                            self.tabStackAppHiddenPIDs.remove(unhiddenPID)
                            await self.handleApplicationActivated(pid: unhiddenPID)
                            return
                        }
                        if self.stageManager.hasRecentUserInitiatedOpen(forPID: unhiddenPID) {
                            self.tabStackAppHiddenPIDs.remove(unhiddenPID)
                            return
                        }
                        if self.stageManager.hasActiveOrRecentOverlayWindow(forPID: unhiddenPID) {
                            self.tabStackAppHiddenPIDs.remove(unhiddenPID)
                            self.scheduleDeferredTabStackOverlayResync(for: unhiddenPID)
                            return
                        }
                        let vis = self.collectActiveMonitorTabStackVisibilitySets()
                        let ownsActive = vis.active.contains { self.resolvePIDForTabWindow($0) == unhiddenPID }
                        if !ownsActive, vis.inactive.contains(where: { self.resolvePIDForTabWindow($0) == unhiddenPID }) {
                            self.syncTabStackInactiveVisibility(activeWindows: vis.active, inactiveWindows: vis.inactive)
                        } else {
                            self.pruneOrphanedTabStackAppHiddenPIDs(unhideEligible: false)
                        }
                        return
                    }
                    if isExplicitSystemChromeClick || self.hasRecentSystemChromeActivationClick() {
                        try? await Task.sleep(for: .milliseconds(40))
                        guard !Task.isCancelled, self.isStarted, !self.stageManager.isSwitching else { return }
                        let ownsVisibleActiveWindow = self.stageManager.stages.contains { stage in
                            self.stageManager.isStageVisibleOnAnyDisplay(stage.id)
                                && stage.windows.contains { wid in
                                    self.stageManager.isWindowCurrentlyVisibleInStage(wid, stageID: stage.id)
                                        && (self.windowTracker.window(for: wid)?.pid == unhiddenPID
                                            || stage.windowRecords[wid]?.pid == unhiddenPID)
                                }
                        }
                        if !ownsVisibleActiveWindow {
                            await self.handleApplicationActivated(pid: unhiddenPID)
                        }
                        return
                    }
                    if self.stageManager.hasRecentUserInitiatedOpen(forPID: unhiddenPID) {
                        self.concealAllInactiveStageWindows(
                            forPID: unhiddenPID,
                            visibleStageIDs: self.currentVisibleStageIDSet()
                        )
                        try? await Task.sleep(for: .milliseconds(180))
                        guard !Task.isCancelled, self.isStarted, !self.stageManager.isSwitching else { return }
                        await self.windowTracker.refresh(pid: unhiddenPID)
                        self.stageManager.reconcileTrackedWindowsNow()
                        await self.stageManager.waitForPendingTrackerEvents()
                        self.scheduleDeferredInactivePIDReisolation(for: unhiddenPID)
                        return
                    }
                    let isScreenshotCapableApp = unhiddenBundleID.map { Self.screenshotCapableBundleIDs.contains($0) } ?? false
                    let overlayVisibleIDs = self.currentVisibleStageIDSet()
                    if self.stageManager.hasActiveOrRecentOverlayWindow(forPID: unhiddenPID) {
                        self.concealAllNonActiveWindowsForOverlaySession(
                            forPID: unhiddenPID,
                            visibleStageIDs: overlayVisibleIDs
                        )
                        self.scheduleOverlayCleanupTasksIfNeeded(forPID: unhiddenPID, visibleStageIDs: overlayVisibleIDs)
                    } else if isScreenshotCapableApp && !isExplicitSystemChromeClick {
                        try? await Task.sleep(for: .milliseconds(180))
                        guard !Task.isCancelled, self.isStarted, !self.stageManager.isSwitching else { return }
                        let postSleepVisibleIDs = self.currentVisibleStageIDSet()
                        if self.stageManager.hasActiveOrRecentOverlayWindow(forPID: unhiddenPID) {
                            self.concealAllNonActiveWindowsForOverlaySession(
                                forPID: unhiddenPID,
                                visibleStageIDs: postSleepVisibleIDs
                            )
                            self.scheduleOverlayCleanupTasksIfNeeded(forPID: unhiddenPID, visibleStageIDs: postSleepVisibleIDs)
                        } else if !self.stageManager.wasPIDRecentlyUnhiddenByOpenStage(unhiddenPID, within: 1.5),
                                  (!self.preferencesStore.followActivatedWindowStage
                                    || NSWorkspace.shared.frontmostApplication?.processIdentifier != unhiddenPID) {
                            self.stageManager.reisolateUninvitedInactivePIDIfNeeded(unhiddenPID)
                        }
                    } else if self.stageManager.wasPIDRecentlyHiddenBySwitch(unhiddenPID, within: 1.5) {
                        self.stageManager.reisolateUninvitedInactivePIDIfNeeded(unhiddenPID)
                    } else if !self.preferencesStore.followActivatedWindowStage {
                        if !self.stageManager.wasPIDRecentlyUnhiddenByOpenStage(unhiddenPID, within: 1.5) {
                            self.stageManager.reisolateUninvitedInactivePIDIfNeeded(unhiddenPID)
                        }
                    } else {
                        try? await Task.sleep(for: .milliseconds(50))
                        guard !Task.isCancelled, self.isStarted, !self.stageManager.isSwitching else { return }
                        let fallbackVisibleIDs = self.currentVisibleStageIDSet()
                        if self.stageManager.hasActiveOrRecentOverlayWindow(forPID: unhiddenPID) {
                            self.concealAllNonActiveWindowsForOverlaySession(
                                forPID: unhiddenPID,
                                visibleStageIDs: fallbackVisibleIDs
                            )
                            self.scheduleOverlayCleanupTasksIfNeeded(forPID: unhiddenPID, visibleStageIDs: fallbackVisibleIDs)
                        } else if NSWorkspace.shared.frontmostApplication?.processIdentifier != unhiddenPID {
                            self.stageManager.reisolateUninvitedInactivePIDIfNeeded(unhiddenPID)
                        }
                    }
                }
            }
        }
        if appHideObserver == nil {
            appHideObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didHideApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                    return
                }
                let hiddenPID = app.processIdentifier
                Task { @MainActor [weak self] in
                    guard let self,
                          self.isStarted,
                          !self.stageManager.isSwitching,
                          !self.isCommittingTabStackSelection,
                          !self.stageManager.wasPIDRecentlyHiddenBySwitch(hiddenPID, within: 2.5),
                          !self.liveWindowVisibilityController.isPIDHiddenByOpenStage(hiddenPID),
                          !self.isPIDRecentlyHiddenByTabStack(hiddenPID, within: 2.5) else {
                        return
                    }
                    self.stageManager.recordApplicationSelfHidden(pid: hiddenPID)
                }
            }
        }
        if appActivationObserver == nil {
            appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                    return
                }
                let activatedPID = app.processIdentifier
                if activatedPID > 0 && activatedPID != ProcessInfo.processInfo.processIdentifier {
                    FocusedElementRoleCache.shared.noteFrontmostApplicationActivated(pid: activatedPID)
                    if let registry = self?.axThreadRegistry {
                        Task.detached(priority: .userInitiated) {
                            _ = try? await registry.schedule(for: activatedPID) {
                                FocusedElementRoleCache.shared.refreshOnCurrentAXThread(
                                    pid: activatedPID,
                                    markAsFrontmost: true
                                )
                            }
                        }
                    }
                } else {
                    FocusedElementRoleCache.shared.reset()
                }
                Task { @MainActor [weak self] in
                    await self?.handleApplicationActivated(pid: activatedPID)
                }
            }
        }
        // Consolidate didWake / screensDidWake / screenUnlocked through PreSleepTransitionGate
        // instead of duplicating NSWorkspace & DistributedNotificationCenter wake observers.
        stageSleepWakeGate.setOnWakeSettled { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleSystemWakeOrUnlockMultitouchRefresh()
            }
        }
        if workspaceSystemWakeObservers.isEmpty {
            let observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.sessionDidBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleSystemWakeOrUnlockMultitouchRefresh()
                }
            }
            workspaceSystemWakeObservers.append(observer)
        }
        if symbolicHotKeyCacheObservers.isEmpty {
            let cacheInvalidationNames: [Notification.Name] = [
                NSApplication.didBecomeActiveNotification,
                NSTextInputContext.keyboardSelectionDidChangeNotification
            ]
            for name in cacheInvalidationNames {
                let observer = NotificationCenter.default.addObserver(
                    forName: name,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.symbolicHotKeyGuard.invalidateBindingCache()
                        LiveUCKeyTranslator.invalidateKeyboardLayoutCache()
                        LiveUCKeyTranslator.warmKeyboardLayoutCache()
                    }
                }
                symbolicHotKeyCacheObservers.append(observer)
            }
        }
        if activeSpaceObserver == nil {
            activeSpaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleActiveSpaceChangedForOverlays()
                }
            }
        }
        if willPowerOffObserver == nil {
            willPowerOffObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willPowerOffNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.handleSystemWillPowerOff(reason: "workspaceWillPowerOff")
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.handleSystemWillPowerOff(reason: "workspaceWillPowerOff")
                    }
                }
            }
        }
    }

    func handleActiveSpaceChangedForOverlays() {
        guard isStarted else { return }
        invalidateOnScreenWindowIDsCache()
        _ = syncNativeFullscreenQuarantine(from: windowTracker.windows)
        if isAnyDisplayOrFocusedWindowInNativeFullscreen() {
            autoRetileTask?.cancel()
            autoRetileTask = nil
            postAnimationRaiseTask?.cancel()
            postAnimationRaiseTask = nil
            postAnimationRaiseEpoch &+= 1
            hasUnfinishedPostAnimationFocusActivation = false
            tileAnimator.cancelAll()
            CompactHoverTooltipController.shared.dismiss()
            if !stagesBarController.visibilityState.isPinned {
                stagesBarController.hide()
            }
            windowHighlightOverlayController.dismiss()
            tileToastController.dismiss()
            menuBarHoverTooltipPresenter.dismiss()
            bspResizeOverlayController.dismiss()
            bspResizeGhostOverlayController.dismiss()
            presetPaneTabOverlayController.prepareForNativeFullscreenSpace(
                evictPanelIDsOnFullscreenSpace: fullscreenLeakedOverlayPanelIDs()
            )
            nativeTabGroupStripOverlayController.dismiss()
            snapOverlayController.dismiss()
            return
        }
        menuBarManager.refreshIfNeededAfterFullscreen()
        if !isDockDesktopExposureActive {
            refreshActiveOverlaysFromStoredState(scheduleThumbnailPrewarm: false)
            presetPaneTabOverlayController.syncPanelZOrderRelativeToActiveWindows()
        }
        exposureRecoveryTask?.cancel()
        exposureRecoveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard let self,
                  !Task.isCancelled,
                  self.isStarted,
                  !self.isDockDesktopExposureActive,
                  !self.isAnyDisplayOrFocusedWindowInNativeFullscreen() else {
                return
            }
            let attachedPIDs = self.axObserverAuthority.attachedPIDs()
            let selfPID = ProcessInfo.processInfo.processIdentifier
            let hasUnattachedRegularApp = self.runningAppProvider.runningApplications().contains { app in
                app.isRegularActivationPolicy
                    && app.pid != selfPID
                    && app.bundleIdentifier?.lowercased() != "com.openstage.macos"
                    && !attachedPIDs.contains(app.pid)
            }
            if hasUnattachedRegularApp {
                await self.windowTracker.reconcileUnattachedRegularApplications()
            }
            guard !Task.isCancelled,
                  self.isStarted,
                  !self.isDockDesktopExposureActive,
                  !self.isAnyDisplayOrFocusedWindowInNativeFullscreen() else {
                return
            }
            self.stageManager.reconcileTrackedWindowsNow()
            self.refreshActiveOverlaysFromStoredState(scheduleThumbnailPrewarm: false)
            await self.performBoundedDriftRepairIfNeeded()
        }
    }

    func handleSystemWakeOrUnlockMultitouchRefresh() {
        rawTrackpadGestureMonitor.resetTransientState()
        (multitouchWatcher as? MultitouchDeviceWatcher)?.scheduleRefresh()
        if runtimeConfiguration.enableLiveInputHooks, preferencesStore.trackpadGesturesEnabled {
            rawTrackpadGestureMonitor.stop()
            try? rawTrackpadGestureMonitor.start()
        }
        LiveUCKeyTranslator.warmKeyboardLayoutCache()
        if isStarted, !isShutDown {
            wakeUnlockWindowReconcileTask?.cancel()
            wakeUnlockWindowReconcileTask = Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.isDockDesktopExposureActive && !self.isAnyDisplayOrFocusedWindowInNativeFullscreen() {
                    await self.windowTracker.reconcileUnattachedRegularApplications()
                    guard !Task.isCancelled, self.isStarted, !self.isShutDown else { return }
                    self.stageManager.reconcileTrackedWindowsNow()
                    _ = self.claimRecentClosedTabSlotsIfNeeded(for: self.windowTracker.windows)
                }
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled,
                      self.isStarted,
                      !self.isShutDown,
                      !self.isDockDesktopExposureActive,
                      !self.isAnyDisplayOrFocusedWindowInNativeFullscreen() else {
                    return
                }
                await self.windowTracker.reconcileUnattachedRegularApplications()
                guard !Task.isCancelled, self.isStarted, !self.isShutDown else { return }
                self.stageManager.reconcileTrackedWindowsNow()
                _ = self.claimRecentClosedTabSlotsIfNeeded(for: self.windowTracker.windows)
            }
        }
    }

    private static let screenshotCapableBundleIDs: Set<String> = [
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

    private func currentVisibleStageIDSet() -> Set<StageID> {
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

    private func concealAllInactiveStageWindows(forPID pid: pid_t, visibleStageIDs: Set<StageID>) {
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

    private func concealAllNonActiveWindowsForOverlaySession(forPID pid: pid_t, visibleStageIDs: Set<StageID>) {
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

    private func scheduleOverlayCleanupTasksIfNeeded(forPID pid: pid_t, visibleStageIDs: Set<StageID>) {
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

    private func isLikelyFinderInitiatedHandoff(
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

    /// Shared single-source BSP tiling eligibility filter used by both `retileActiveStage`
    /// and `ensuredTileTree(for:monitor:)`, excluding minimized/fullscreen/app-hidden windows,
    /// native fullscreen quarantine entries, and `.keepFloating`/`.ignoreTile`/`.exclude` rules.
    func tileEligibleWindowIDs(for stage: Stage, on monitor: MonitorSnapshot) -> [WindowID] {
        let monitors = activeNonMirroredMonitors()
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: stage.mode)
        let evalMode: DefaultWindowMode = (effectiveMode == .native) ? .bentoBox : effectiveMode
        return stage.windows.filter { wid in
            if nativeFullscreenQuarantine.isQuarantined(wid) {
                return false
            }
            guard let tracked = windowTracker.window(for: wid) else {
                if let rec = stage.windowRecords[wid] {
                    guard !rec.isNativeFullScreen, !rec.isMinimized else { return false }
                    let onMonitor = rec.displayKey == monitor.stableKey || monitors.count <= 1
                    return onMonitor
                }
                return monitors.count <= 1
            }
            guard !tracked.isMinimized,
                  !tracked.isFullscreen,
                  !tracked.isHiddenByApp else {
                return false
            }
            guard resolvedMonitor(for: tracked, in: monitors)?.stableKey == monitor.stableKey else {
                return false
            }
            let decision = windowBehaviorRules.evaluate(
                WindowLayoutCandidate(trackedWindow: tracked),
                stageMode: evalMode,
                displayStableKey: monitor.stableKey
            )
            return decision.isTileEligible
        }
    }

    func ensuredTileTree(for stage: Stage, monitor: MonitorSnapshot) -> TileTreeRoot {
        let sdKey = StageDisplayKey(stageID: stage.id, displayKey: monitor.stableKey)
        if let existing = tileTreesByStageDisplay[sdKey] {
            return existing
        }
        let monitorWindowIDs = tileEligibleWindowIDs(for: stage, on: monitor)
        let (safeArea, gap) = effectiveLayoutSafeArea(for: monitor)
        let tree = autoBSPPlanner.buildBalanced(
            windowIDs: monitorWindowIDs,
            stageID: stage.id,
            displayStableKey: monitor.stableKey,
            safeArea: safeArea,
            gap: gap
        )
        tileTreesByStageDisplay[sdKey] = tree
        return tree
    }

    private func focusedTileContext() -> (stage: Stage, monitor: MonitorSnapshot, sdKey: StageDisplayKey, focusedWindowID: WindowID?)? {
        guard !desktopExposureMonitor.isExposureActive,
              let targetStage = focusedTargetStage() ?? stageManager.activeStage else {
            return nil
        }
        let focusedWID = activeFocusedWindowID()
        let fallbackWID = focusedWID
            ?? targetStage.focusedWindowID
            ?? targetStage.windows.first
        guard let monitor = activeMonitor(for: fallbackWID) else {
            return nil
        }
        let resolvedStage = stageManager.activeStage(forDisplayKey: monitor.stableKey) ?? targetStage
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: resolvedStage.mode)
        guard effectiveMode != .tabbedLayout else {
            return nil
        }
        let sdKey = StageDisplayKey(stageID: resolvedStage.id, displayKey: monitor.stableKey)
        return (resolvedStage, monitor, sdKey, focusedWID)
    }

    func focusTile(direction: TileNavigationDirection) async {
        guard let ctx = focusedTileContext() else {
            return
        }
        var tree = ensuredTileTree(for: ctx.stage, monitor: ctx.monitor)
        if let wid = ctx.focusedWindowID, tree.allWindowIDs.contains(wid) {
            tree.focusedWindowID = wid
        }
        let (safeArea, gap) = effectiveLayoutSafeArea(for: ctx.monitor)
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: ctx.monitor.stableKey, stageMode: ctx.stage.mode)
        let tileRect = effectiveTileGridCanvasRect(for: ctx.sdKey, effectiveMode: effectiveMode, in: safeArea)
        guard let target = tileEngine.focus(direction: direction, in: &tree, safeArea: tileRect, gap: gap) else {
            return
        }
        tileTreesByStageDisplay[ctx.sdKey] = tree
        try? await windowAccessibility.raiseWindow(target)
        try? await windowAccessibility.focusWindow(target)
    }

    func swapTile(direction: TileNavigationDirection) async {
        guard let ctx = focusedTileContext() else {
            return
        }
        var tree = ensuredTileTree(for: ctx.stage, monitor: ctx.monitor)
        if let wid = ctx.focusedWindowID, tree.allWindowIDs.contains(wid) {
            tree.focusedWindowID = wid
        }
        let (safeArea, gap) = effectiveLayoutSafeArea(for: ctx.monitor)
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: ctx.monitor.stableKey, stageMode: ctx.stage.mode)
        let tileRect = effectiveTileGridCanvasRect(for: ctx.sdKey, effectiveMode: effectiveMode, in: safeArea)
        guard tileEngine.swap(direction: direction, in: &tree, safeArea: tileRect, gap: gap) != nil else {
            return
        }
        pushUndoSnapshot(reason: "swapTile", for: ctx.stage)
        tileTreesByStageDisplay[ctx.sdKey] = tree
        await applyTargetFrames(tileEngine.resolveFrames(tree: tree, in: tileRect, gap: gap))
    }

    func adjustFocusedTile(grow: Bool) async {
        guard let ctx = focusedTileContext() else {
            return
        }
        var tree = ensuredTileTree(for: ctx.stage, monitor: ctx.monitor)
        if let wid = ctx.focusedWindowID, tree.allWindowIDs.contains(wid) {
            tree.focusedWindowID = wid
        }
        let previousTree = tree
        let (safeArea, gap) = effectiveLayoutSafeArea(for: ctx.monitor)
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: ctx.monitor.stableKey, stageMode: ctx.stage.mode)
        let tileRect = effectiveTileGridCanvasRect(for: ctx.sdKey, effectiveMode: effectiveMode, in: safeArea)
        let delta = CGFloat(preferencesStore.tilingResizeDelta)
        let updated: CGFloat?
        if grow {
            updated = tileEngine.growFocusedTile(delta: delta, in: &tree, safeArea: tileRect, gap: gap)
        } else {
            updated = tileEngine.shrinkFocusedTile(delta: delta, in: &tree, safeArea: tileRect, gap: gap)
        }
        guard updated != nil, tree != previousTree else { return }
        pushUndoSnapshot(reason: grow ? "growTile" : "shrinkTile", for: ctx.stage)
        tileTreesByStageDisplay[ctx.sdKey] = tree
        await applyTargetFrames(tileEngine.resolveFrames(tree: tree, in: tileRect, gap: gap))
    }


    func syncLastKnownBentoPreset(_ preset: BentoPreset, primaryStageID: StageID?) {
        if let primaryStageID {
            lastKnownBentoPresetIDByStage[primaryStageID] = preset.id
            lastKnownBentoPresetByStage[primaryStageID] = preset
        }
        let defaultFallbackID = tabbedPresetStore.allPresets().first?.id
        for stage in stageManager.stages {
            let assignedID = tabbedPresetStore.assignedPresetID(for: stage.id)
            let matchesKnownID = lastKnownBentoPresetIDByStage[stage.id] == preset.id
                || lastKnownBentoPresetByStage[stage.id]?.id == preset.id
            let matchesAssignment = assignedID == preset.id
                || (assignedID == nil && defaultFallbackID == preset.id)
            if matchesKnownID || matchesAssignment {
                lastKnownBentoPresetIDByStage[stage.id] = preset.id
                lastKnownBentoPresetByStage[stage.id] = preset
            }
        }
    }

    func undoWindowMonitor(
        for windowID: WindowID,
        stage: Stage,
        monitors: [MonitorSnapshot],
        trackedByID: [WindowID: TrackedWindow]
    ) -> MonitorSnapshot? {
        if let tracked = trackedByID[windowID] {
            return resolvedMonitor(for: tracked, in: monitors)
        }
        if let key = stage.windowRecords[windowID]?.displayKey,
           let matched = monitors.first(where: { $0.stableKey == key }) {
            return matched
        }
        if let primaryKey = stage.primaryDisplayKey,
           let matched = monitors.first(where: { $0.stableKey == primaryKey }) {
            return matched
        }
        return monitors.first(where: \.isMain) ?? monitors.first
    }

    @discardableResult
    func deleteStageWithUndo(id: StageID, confirmIfNeeded: Bool) async -> Bool {
        guard stageManager.stages.count > 1,
              let stageIndex = stageManager.stages.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let stage = stageManager.stages[stageIndex]
        if confirmIfNeeded && preferencesStore.confirmCloseStageShortcut && !stage.windows.isEmpty {
            if let handler = closeStageShortcutConfirmationHandler {
                guard handler(stage) else { return false }
            } else if runtimeConfiguration.orderPanelsOnScreen && NSApp != nil {
                let language = preferencesStore.languageOverride
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = String(
                    format: L10n.string("stage.close_shortcut.confirm.title", language: language),
                    stage.name
                )
                alert.informativeText = String(
                    format: L10n.string("stage.close_shortcut.confirm.message", language: language),
                    stage.windows.count
                )
                alert.addButton(withTitle: L10n.string("stage.close_shortcut.confirm.delete", language: language))
                alert.addButton(withTitle: L10n.string("common.cancel", language: language))
                if let deleteButton = alert.buttons.first {
                    deleteButton.hasDestructiveAction = true
                }
                NSApp?.activate()
                guard alert.runModal() == .alertFirstButtonReturn else {
                    return false
                }
            }
        }

        let orderedWindows = stage.restorationZOrderBackToFront(forActiveDisplayKey: nil).ordered
        let activeDisplayKeys = stageManager.activeStageIDByDisplay
            .filter { $0.value == id }
            .map(\.key)
            .sorted()
        let assignedPresetID = tabbedPresetStore.assignedPresetID(for: id)
        var savedPaneStates: [String: [UUID: BentoPaneRuntimeState]] = [:]
        for (sdKey, paneStates) in bentoPaneStatesByStageDisplay where sdKey.stageID == id {
            savedPaneStates[sdKey.displayKey] = paneStates
        }
        var savedTileTrees: [String: TileTreeRoot] = [:]
        for (sdKey, tree) in tileTreesByStageDisplay where sdKey.stageID == id {
            savedTileTrees[sdKey.displayKey] = tree
        }
        var savedCanvasBounds: [String: PersistedRect] = [:]
        for (sdKey, rect) in canvasBoundsOverrideByStageDisplay where sdKey.stageID == id {
            savedCanvasBounds[sdKey.displayKey] = rect
        }

        let snapshot = DeletedStageUndoSnapshot(
            name: stage.name,
            mode: stage.mode,
            primaryDisplayKey: stage.primaryDisplayKey,
            isPinned: stage.isPinned,
            originalIndex: stageIndex,
            wasActive: stageManager.activeStageID == id,
            activeDisplayKeys: activeDisplayKeys,
            windowIDs: orderedWindows,
            focusedWindowID: stage.focusedWindowID,
            assignedPresetID: assignedPresetID,
            bentoPaneStatesByDisplayKey: savedPaneStates,
            tileTreesByDisplayKey: savedTileTrees,
            canvasBoundsOverrideByDisplayKey: savedCanvasBounds
        )

        do {
            try await stageManager.deleteStage(id: id)
        } catch {
            return false
        }

        deletedStageUndoStack.append(snapshot)
        if deletedStageUndoStack.count > 12 {
            deletedStageUndoStack.removeFirst(deletedStageUndoStack.count - 12)
        }
        scheduleWorkspaceLayoutSave(reason: .manual)
        return true
    }

    private func restoreDeletedStageSnapshot(_ deleted: DeletedStageUndoSnapshot) async {
        isPerformingLayoutUndo = true
        defer { isPerformingLayoutUndo = false }

        guard let restored = try? await stageManager.createStage(
            name: deleted.name,
            mode: deleted.mode,
            primaryDisplayKey: deleted.primaryDisplayKey,
            isPinned: deleted.isPinned,
            switchToNewStage: false
        ) else {
            return
        }

        var orderedIDs = stageManager.stages.map(\.id).filter { $0 != restored.id }
        let insertIndex = max(0, min(deleted.originalIndex, orderedIDs.count))
        orderedIDs.insert(restored.id, at: insertIndex)
        try? stageManager.reorderStages(orderedIDs)

        if let presetID = deleted.assignedPresetID {
            try? tabbedPresetStore.assignPreset(presetID, to: restored.id, persist: true)
            lastKnownBentoPresetIDByStage[restored.id] = presetID
            if let preset = tabbedPresetStore.preset(id: presetID) {
                lastKnownBentoPresetByStage[restored.id] = preset
            }
        }

        do {
            isSuppressingAssignmentLayoutSync = true
            defer { isSuppressingAssignmentLayoutSync = false }

            let trackedIDs = Set(windowTracker.windows.map(\.windowID))
            let stageKnownIDs = Set(stageManager.stages.flatMap(\.windows))
            for wid in deleted.windowIDs where trackedIDs.contains(wid) || stageKnownIDs.contains(wid) {
                try? await stageManager.moveWindow(
                    wid,
                    toStageID: restored.id,
                    atZIndex: nil,
                    performVisibilityTransition: false
                )
            }

            for (displayKey, paneStates) in deleted.bentoPaneStatesByDisplayKey {
                bentoPaneStatesByStageDisplay[StageDisplayKey(stageID: restored.id, displayKey: displayKey)] = paneStates
            }
            for (displayKey, tree) in deleted.tileTreesByDisplayKey {
                tileTreesByStageDisplay[StageDisplayKey(stageID: restored.id, displayKey: displayKey)] = tree
            }
            for (displayKey, bounds) in deleted.canvasBoundsOverrideByDisplayKey {
                canvasBoundsOverrideByStageDisplay[StageDisplayKey(stageID: restored.id, displayKey: displayKey)] = bounds
            }
        }

        if deleted.wasActive {
            _ = try? await stageManager.switchToStage(restored.id, reason: .userAction)
        } else if !deleted.activeDisplayKeys.isEmpty {
            for displayKey in deleted.activeDisplayKeys {
                _ = try? await stageManager.switchToStage(
                    restored.id,
                    scope: .display(displayKey),
                    reason: .userAction
                )
            }
        }

        lastRetileStructureSignature = nil
        await retileActiveStage(forceInNativeMode: false, recordUndo: false)
        scheduleWorkspaceLayoutSave(reason: .manual)
    }

    func performLayoutUndo() async {
        if let deleted = deletedStageUndoStack.popLast() {
            await restoreDeletedStageSnapshot(deleted)
            return
        }
        guard let active = stageManager.activeStage else { return }
        isPerformingLayoutUndo = true
        defer { isPerformingLayoutUndo = false }

        let monitors = activeNonMirroredMonitors()
        let undoTargetStage: Stage
        if let peeked = layoutUndoStack.peekUndo(),
           let resolved = stageManager.stage(for: peeked.stageID) {
            undoTargetStage = resolved
        } else {
            undoTargetStage = active
        }
        let targetMon: MonitorSnapshot? = if let anchorWID = undoTargetStage.focusedWindowID ?? undoTargetStage.windows.first {
            activeMonitor(for: anchorWID)
        } else {
            monitors.first(where: { stageManager.activeStageIDByDisplay[$0.stableKey] == undoTargetStage.id })
                ?? monitors.first(where: \.isMain)
                ?? monitors.first
        }
        let targetKey = targetMon.map { StageDisplayKey(stageID: undoTargetStage.id, displayKey: $0.stableKey) }
        let current = LayoutSnapshot(
            stageID: undoTargetStage.id,
            mode: undoTargetStage.mode,
            reason: "redoBaseline",
            windowFrames: framesSnapshot(for: undoTargetStage),
            tileTree: targetKey.flatMap { tileTreesByStageDisplay[$0] },
            bentoPresetID: tabbedPresetStore.assignedPresetID(for: undoTargetStage.id),
            bentoPaneStates: targetKey.flatMap { bentoPaneStatesByStageDisplay[$0] },
            tabGroups: nativeTabGroupController.allGroups()
        )
        guard let previous = layoutUndoStack.popUndo(current: current) else { return }
        lastRequestedFrameByWindowID.removeAll()
        let multiState = multiDisplayUndoStateBySnapshotID.removeValue(forKey: previous.id)
        let targetMode = multiState?.stageMode ?? previous.mode
        let trackedByID = Dictionary(windowTracker.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        let activeDisplayStageByKey: [String: Stage] = Dictionary(
            uniqueKeysWithValues: monitors.map { mon in
                (mon.stableKey, stageManager.activeStage(forDisplayKey: mon.stableKey) ?? active)
            }
        )
        let activeTargetMonitorKeys = Set(
            monitors.compactMap { mon in
                activeDisplayStageByKey[mon.stableKey]?.id == previous.stageID ? mon.stableKey : nil
            }
        )

        if undoTargetStage.id == previous.stageID,
           undoTargetStage.mode == .native,
           targetMode != .native,
           savedNativeFramesByStage[previous.stageID] == nil,
           !activeTargetMonitorKeys.isEmpty {
            var activeNativeFrames: [WindowID: CGRect] = [:]
            for (wid, rect) in current.windowFrames {
                if let mon = undoWindowMonitor(for: wid, stage: undoTargetStage, monitors: monitors, trackedByID: trackedByID),
                   activeTargetMonitorKeys.contains(mon.stableKey) {
                    activeNativeFrames[wid] = rect
                }
            }
            if !activeNativeFrames.isEmpty {
                savedNativeFramesByStage[previous.stageID] = activeNativeFrames
            }
        }

        if let stage = stageManager.stage(for: previous.stageID), stage.mode != targetMode {
            suppressStageModeEventRetile = true
            try? stageManager.setStageMode(id: previous.stageID, mode: targetMode)
            suppressStageModeEventRetile = false
            lastKnownStageModes[previous.stageID] = targetMode
        }

        if previous.reason == "selectPreset", let savedDisplayOverrides = multiState?.displayModeOverrides {
            let currentOverrides = windowBehaviorRules.allDisplayModeOverrides()
            for key in Set(currentOverrides.keys).union(savedDisplayOverrides.keys) {
                windowBehaviorRules.setDisplayModeOverride(savedDisplayOverrides[key], forDisplayStableKey: key)
            }
            preferencesStore.displayModeOverrides = windowBehaviorRules.allDisplayModeOverrides()
        }

        let stageUsedBentoAtSnapshot: Bool = targetMode != .native
            || !(multiState?.paneStates.isEmpty ?? true)
            || previous.reason == "bentoResizeSplit"
            || previous.reason == "tearOffTab"
            || previous.reason == "mergeTab"
            || previous.reason == "splitDrop"
            || previous.reason == "optionSwap"
            || monitors.contains { mon in
                guard activeTargetMonitorKeys.contains(mon.stableKey) else { return false }
                let eff = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: targetMode)
                return eff == .bentoBox || eff == .tabbedLayout
            }
            || (stageManager.stage(for: previous.stageID)?.windowRecords.values.contains { record in
                guard let dk = record.displayKey else { return false }
                let eff = windowBehaviorRules.resolvedDisplayMode(for: dk, stageMode: targetMode)
                return eff == .bentoBox || eff == .tabbedLayout
            } ?? false)

        for key in Array(pendingSplitResizeUndoBySDKey.keys) where key.stageID == previous.stageID {
            pendingSplitResizeUndoBySDKey.removeValue(forKey: key)
        }
        var savedPresetRestored = false
        var restoredPresetIDForStage: UUID?
        if let multiState {
            if previous.reason == "tearOffTab" || previous.reason == "mergeTab" || previous.reason == "splitDrop" {
                var scopedWindowIDs = Set(previous.windowFrames.keys)
                if let stage = stageManager.stage(for: previous.stageID) {
                    scopedWindowIDs.formUnion(stage.windows)
                }
                for paneMap in multiState.paneStates.values {
                    for pane in paneMap.values {
                        scopedWindowIDs.formUnion(pane.windowIDs)
                    }
                }
                for wid in scopedWindowIDs {
                    switch multiState.runtimeWindowOverrides[wid] {
                    case .keepFloating:
                        windowBehaviorRules.setWindowBehaviorOverride(.keepFloating, for: wid)
                    case .manageInLayout:
                        windowBehaviorRules.setWindowBehaviorOverride(.manageInLayout, for: wid)
                    case nil:
                        windowBehaviorRules.setWindowBehaviorOverride(.automatic, for: wid)
                    }
                }
            }
            for key in tileTreesByStageDisplay.keys where key.stageID == previous.stageID {
                tileTreesByStageDisplay.removeValue(forKey: key)
            }
            for (k, v) in multiState.trees {
                tileTreesByStageDisplay[k] = v
            }
            for key in bentoPaneStatesByStageDisplay.keys where key.stageID == previous.stageID {
                bentoPaneStatesByStageDisplay.removeValue(forKey: key)
            }
            for (k, v) in multiState.paneStates {
                bentoPaneStatesByStageDisplay[k] = v
            }
            for key in Array(canvasBoundsOverrideByStageDisplay.keys) where key.stageID == previous.stageID {
                canvasBoundsOverrideByStageDisplay.removeValue(forKey: key)
            }
            for (k, v) in multiState.canvasBoundsOverrides {
                canvasBoundsOverrideByStageDisplay[k] = v
            }
            if let savedPreset = multiState.bentoPresetSnapshot {
                let hasTabMonitorAtSnapshot = monitors.contains { mon in
                    activeTargetMonitorKeys.contains(mon.stableKey)
                        && windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: targetMode) == .tabbedLayout
                } || !multiState.paneStates.isEmpty
                let shouldRestorePresetAssignment = (previous.bentoPresetID != nil || targetMode == .tabbedLayout || hasTabMonitorAtSnapshot)
                if stageUsedBentoAtSnapshot && shouldRestorePresetAssignment {
                    let existingPreset = tabbedPresetStore.preset(id: savedPreset.id)
                    let defaultFallbackID = tabbedPresetStore.allPresets().first?.id
                    let isUsedByOtherStage = stageManager.stages.contains { otherStage in
                        guard otherStage.id != previous.stageID else { return false }
                        let otherAssignedID = tabbedPresetStore.assignedPresetID(for: otherStage.id)
                        return otherAssignedID == savedPreset.id
                            || (otherAssignedID == nil && defaultFallbackID == savedPreset.id)
                    }
                    let currentAssignedID = tabbedPresetStore.assignedPresetID(for: previous.stageID)
                    let stageLeftSavedPreset = (currentAssignedID != savedPreset.id)
                    let shouldForkOnUndo: Bool
                    if let existingPreset, existingPreset != savedPreset {
                        shouldForkOnUndo = existingPreset.isBuiltIn
                            || savedPreset.isBuiltIn
                            || (stageLeftSavedPreset && isUsedByOtherStage)
                    } else {
                        shouldForkOnUndo = false
                    }

                    if shouldForkOnUndo {
                        let forkedName = String(
                            format: L10n.string("settings.bento_box.copy_name_format", language: preferencesStore.languageOverride),
                            savedPreset.name
                        )
                        let forkedPreset = BentoPreset(
                            id: UUID(),
                            name: forkedName,
                            isBuiltIn: false,
                            isLockedStructure: savedPreset.isLockedStructure,
                            rootNode: savedPreset.rootNode,
                            canvasBounds: savedPreset.canvasBounds,
                            hotkey: savedPreset.hotkey,
                            preferredMode: savedPreset.preferredMode
                        )
                        try? tabbedPresetStore.upsertPreset(forkedPreset, persist: true)
                        try? tabbedPresetStore.assignPreset(forkedPreset.id, to: previous.stageID, persist: true)
                        syncLastKnownBentoPreset(forkedPreset, primaryStageID: previous.stageID)
                        restoredPresetIDForStage = forkedPreset.id
                        savedPresetRestored = true
                    } else {
                        try? tabbedPresetStore.upsertPreset(savedPreset, persist: true)
                        syncLastKnownBentoPreset(savedPreset, primaryStageID: previous.stageID)
                        let savedAssignedID = previous.bentoPresetID ?? savedPreset.id
                        try? tabbedPresetStore.assignPreset(savedAssignedID, to: previous.stageID, persist: true)
                        lastKnownBentoPresetIDByStage[previous.stageID] = savedAssignedID
                        lastKnownBentoPresetByStage[previous.stageID] = tabbedPresetStore.preset(id: savedAssignedID) ?? savedPreset
                        restoredPresetIDForStage = savedAssignedID
                        savedPresetRestored = true
                    }
                } else {
                    if let savedAssignedID = previous.bentoPresetID {
                        try? tabbedPresetStore.assignPreset(savedAssignedID, to: previous.stageID, persist: true)
                        lastKnownBentoPresetIDByStage[previous.stageID] = savedAssignedID
                        lastKnownBentoPresetByStage[previous.stageID] = tabbedPresetStore.preset(id: savedAssignedID) ?? savedPreset
                    } else {
                        try? tabbedPresetStore.clearAssignment(for: previous.stageID, persist: true)
                        lastKnownBentoPresetIDByStage.removeValue(forKey: previous.stageID)
                        lastKnownBentoPresetByStage.removeValue(forKey: previous.stageID)
                    }
                }
            } else if let savedAssignedID = previous.bentoPresetID {
                try? tabbedPresetStore.assignPreset(savedAssignedID, to: previous.stageID, persist: true)
                lastKnownBentoPresetIDByStage[previous.stageID] = savedAssignedID
                if let preset = tabbedPresetStore.preset(id: savedAssignedID) {
                    lastKnownBentoPresetByStage[previous.stageID] = preset
                }
            }
        } else {
            for key in Array(canvasBoundsOverrideByStageDisplay.keys) where key.stageID == previous.stageID {
                canvasBoundsOverrideByStageDisplay.removeValue(forKey: key)
            }
            let fallbackMon = activeMonitor(for: previous.windowFrames.keys.first)
            if let fallbackMon {
                let sdKey = StageDisplayKey(stageID: previous.stageID, displayKey: fallbackMon.stableKey)
                if let tree = previous.tileTree {
                    tileTreesByStageDisplay[sdKey] = tree
                }
                if let paneStates = previous.bentoPaneStates {
                    bentoPaneStatesByStageDisplay[sdKey] = paneStates
                }
            }
        }

        let restoredPresetID: UUID? = (stageUsedBentoAtSnapshot && savedPresetRestored)
            ? (restoredPresetIDForStage ?? multiState?.bentoPresetSnapshot?.id ?? previous.bentoPresetID)
            : nil

        for key in Array(zoomedPaneIDByStageDisplay.keys) where key.stageID == previous.stageID {
            zoomedPaneIDByStageDisplay.removeValue(forKey: key)
        }
        if let stage = stageManager.stage(for: previous.stageID),
           targetMode == .native,
           let savedGroups = previous.tabGroups {
            let scopedWindowIDs = Set(stage.windows).union(previous.windowFrames.keys)
            nativeTabGroupController.restoreGroups(scopedToWindowIDs: scopedWindowIDs, from: savedGroups)
        }

        var targetFrames: [WindowID: CGRect] = [:]
        var activePaneRaiseSpecs: [(stageID: StageID, orderedActiveWindows: [WindowID], focusedWindowID: WindowID?)] = []
        if let stage = stageManager.stage(for: previous.stageID) {
            for (wid, rect) in previous.windowFrames {
                guard stage.windows.contains(wid),
                      let windowMon = undoWindowMonitor(for: wid, stage: stage, monitors: monitors, trackedByID: trackedByID),
                      activeTargetMonitorKeys.contains(windowMon.stableKey) else {
                    continue
                }
                targetFrames[wid] = rect
            }

            if !preferencesStore.tilingAutoBSPEnabled,
               var saved = savedNativeFramesByStage[previous.stageID] {
                for wid in targetFrames.keys {
                    if let windowMon = undoWindowMonitor(for: wid, stage: stage, monitors: monitors, trackedByID: trackedByID),
                       windowBehaviorRules.resolvedDisplayMode(for: windowMon.stableKey, stageMode: targetMode) == .native {
                        saved.removeValue(forKey: wid)
                    }
                }
                if saved.isEmpty {
                    savedNativeFramesByStage.removeValue(forKey: previous.stageID)
                } else {
                    savedNativeFramesByStage[previous.stageID] = saved
                }
            }

            for mon in monitors {
                let monStage = activeDisplayStageByKey[mon.stableKey] ?? active
                let isTargetStage = (monStage.id == stage.id)
                let sdKey = StageDisplayKey(stageID: monStage.id, displayKey: mon.stableKey)
                let effectiveMode = windowBehaviorRules.resolvedDisplayMode(
                    for: mon.stableKey,
                    stageMode: isTargetStage ? targetMode : monStage.mode
                )
                let (safeArea, gap) = effectiveLayoutSafeArea(for: mon)

                if isTargetStage {
                    if effectiveMode == .native && !preferencesStore.tilingAutoBSPEnabled {
                        clearManagedSubwindowState(forStageID: monStage.id, displayKey: mon.stableKey)
                    }
                    if effectiveMode == .bentoBox || effectiveMode == .tabbedLayout,
                       let monConfig = resolvedPresetAndTabConfig(for: stage, displayKey: mon.stableKey, effectiveMode: effectiveMode),
                       let monPaneStates = bentoPaneStatesByStageDisplay[sdKey] {
                        let solved = bentoSolver.solve(
                            preset: monConfig.preset,
                            in: safeArea,
                            gap: gap,
                            paneStates: monPaneStates,
                            tabBarConfig: currentTabBarLayoutConfig(
                                for: monConfig.preset,
                                reserveOverride: monConfig.reserveTabBarSpace,
                                heightOverride: monConfig.tabBarHeight
                            )
                        )
                        for mutation in solved.windowMutations {
                            targetFrames[mutation.windowID] = mutation.frame
                        }
                        let activeWindows = monConfig.preset.rootNode.allPaneIDs.compactMap { monPaneStates[$0]?.activeWindowID }
                        let focusedOnMonitor = stage.focusedWindowByDisplay[mon.stableKey] ?? stage.focusedWindowID
                        activePaneRaiseSpecs.append((stageID: stage.id, orderedActiveWindows: activeWindows, focusedWindowID: focusedOnMonitor))
                    } else if (effectiveMode == .native || effectiveMode == .bentoBox),
                              let tree = tileTreesByStageDisplay[sdKey] {
                        let tileRect = effectiveTileGridCanvasRect(for: sdKey, effectiveMode: effectiveMode, in: safeArea)
                        for (wid, rect) in tileEngine.resolveFrames(tree: tree, in: tileRect, gap: gap) {
                            targetFrames[wid] = rect
                        }
                    }
                } else if let restoredPresetID,
                          effectiveMode == .bentoBox || effectiveMode == .tabbedLayout,
                          let monConfig = resolvedPresetAndTabConfig(for: monStage, displayKey: mon.stableKey, effectiveMode: effectiveMode),
                          monConfig.preset.id == restoredPresetID {
                    let eligiblePairs: [(windowID: WindowID, bundleID: String?)] = monStage.windows.compactMap { wid in
                        guard let tracked = trackedByID[wid],
                              resolvedMonitor(for: tracked, in: monitors)?.stableKey == mon.stableKey else {
                            return nil
                        }
                        let candidate = WindowLayoutCandidate(trackedWindow: tracked)
                        let decision = windowBehaviorRules.evaluate(candidate, stageMode: effectiveMode, displayStableKey: mon.stableKey)
                        return decision.isTileEligible ? (candidate.windowID, candidate.bundleIdentifier) : nil
                    }
                    let existingPaneStates = bentoPaneStatesByStageDisplay[sdKey]
                    guard !eligiblePairs.isEmpty || existingPaneStates != nil else { continue }

                    var monPaneStates = existingPaneStates ?? bentoSolver.initialPaneStates(for: monConfig.preset)
                    if existingPaneStates == nil {
                        bentoSolver.reconcileWindows(eligiblePairs, preset: monConfig.preset, paneStates: &monPaneStates)
                        bentoPaneStatesByStageDisplay[sdKey] = monPaneStates
                    }
                    lastKnownBentoPresetIDByStage[monStage.id] = monConfig.preset.id
                    lastKnownBentoPresetByStage[monStage.id] = monConfig.preset

                    let solved = bentoSolver.solve(
                        preset: monConfig.preset,
                        in: safeArea,
                        gap: gap,
                        paneStates: monPaneStates,
                        tabBarConfig: currentTabBarLayoutConfig(
                            for: monConfig.preset,
                            reserveOverride: monConfig.reserveTabBarSpace,
                            heightOverride: monConfig.tabBarHeight
                        )
                    )
                    for mutation in solved.windowMutations {
                        targetFrames[mutation.windowID] = mutation.frame
                    }
                    let activeWindows = monConfig.preset.rootNode.allPaneIDs.compactMap { monPaneStates[$0]?.activeWindowID }
                    let focusedOnMonitor = monStage.focusedWindowByDisplay[mon.stableKey] ?? monStage.focusedWindowID
                    activePaneRaiseSpecs.append((stageID: monStage.id, orderedActiveWindows: activeWindows, focusedWindowID: focusedOnMonitor))
                }
            }
        }
        if shouldAutoRetileAnyActiveMonitor() {
            let vis = collectActiveMonitorTabStackVisibilitySets()
            syncTabStackInactiveVisibility(activeWindows: vis.active, inactiveWindows: vis.inactive)
        } else {
            restoreAllTabStackHiddenWindows()
        }
        refreshNativeTabGroupStrips()
        refreshActiveOverlaysFromStoredState()
        let preservedFallbacks = preserveActiveAttachedSubwindowFallbacks(in: &targetFrames)
        await applyTargetFrames(targetFrames, resetDriftAttempts: preservedFallbacks.isEmpty)
        for fallbackWID in preservedFallbacks {
            driftRepairScheduler.exhaustAttempts(for: fallbackWID)
        }
        lastRetileStructureSignature = currentLayoutSignature()
        if !activePaneRaiseSpecs.isEmpty {
            await performOrSchedulePostAnimationRaise(specs: activePaneRaiseSpecs)
        }
    }

    func moveFocusedWindowToAdjacentDisplay(delta: Int, direction: SnapEdgeDirection? = nil) async {
        guard !desktopExposureMonitor.isExposureActive else { return }
        let monitors = activeNonMirroredMonitors()
        guard monitors.count > 1,
              let wid = activeFocusedWindowID(),
              let tracked = windowTracker.window(for: wid),
              let currentMonitor = activeMonitor(for: wid) ?? monitors.first(where: { $0.displayID == tracked.displayID || $0.stableKey == tracked.displayStableKey }) ?? monitors.first else {
            return
        }
        let resolvedDirection = direction ?? (delta < 0 ? .left : .right)
        guard let dest = SnapEngine.adjacentMonitor(
            from: currentMonitor,
            direction: resolvedDirection,
            in: monitors,
            allowWrap: true
        ) else {
            return
        }
        _ = await moveWindow(wid, toDisplayKey: dest.stableKey, crossingDirection: resolvedDirection)
    }

    func cyclePaneTab(next: Bool) async {
        guard let active = stageManager.activeStage,
              let wid = activeFocusedWindowID() else {
            return
        }
        if let group = nativeTabGroupController.group(containing: wid),
           let updated = try? nativeTabGroupController.cycleTab(next: next, inGroup: group.id),
           let nextActive = updated.activeWindowID {
            refreshNativeTabGroupStrips()
            if let pair = updated.splitPairs.first(where: { $0.leftWindowID == nextActive || $0.rightWindowID == nextActive }) {
                let partnerID = pair.leftWindowID == nextActive ? pair.rightWindowID : pair.leftWindowID
                try? await windowAccessibility.raiseWindow(partnerID)
            }
            try? await windowAccessibility.raiseWindow(nextActive)
            try? await windowAccessibility.focusWindow(nextActive)
            return
        }

        if let monitor = activeMonitor(for: wid) {
            let targetStage = stageManager.activeStage(forDisplayKey: monitor.stableKey) ?? active
            let sdKey = StageDisplayKey(stageID: targetStage.id, displayKey: monitor.stableKey)
            if var paneStates = bentoPaneStatesByStageDisplay[sdKey],
               let paneID = paneStates.values.first(where: { $0.windowIDs.contains(wid) })?.id,
               let nextActive = try? bentoSolver.cycleTab(next: next, inPane: paneID, paneStates: &paneStates) {
                await commitTabStackSelection(sdKey: sdKey, paneStates: paneStates, activeWindowID: nextActive)
                return
            }
        }
        let activeStageIDs = Set(
            activeNonMirroredMonitors().compactMap { stageManager.activeStage(forDisplayKey: $0.stableKey)?.id }
        ).union([active.id])
        for sdKey in bentoPaneStatesByStageDisplay.keys where activeStageIDs.contains(sdKey.stageID) {
            if var paneStates = bentoPaneStatesByStageDisplay[sdKey],
               let paneID = paneStates.values.first(where: { $0.windowIDs.contains(wid) })?.id,
               let nextActive = try? bentoSolver.cycleTab(next: next, inPane: paneID, paneStates: &paneStates) {
                await commitTabStackSelection(sdKey: sdKey, paneStates: paneStates, activeWindowID: nextActive)
                return
            }
        }
    }

    func minimizeWindowViaAXThread(_ windowID: WindowID) async {
        guard let pid = windowTracker.window(for: windowID)?.pid else { return }
        let targetRawID = windowID.rawValue
        _ = try? await axThreadRegistry.schedule(for: pid) {
            let appElement = AXUIElementCreateApplication(pid)
            var windowsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
                  let windows = windowsRef as? [AXUIElement] else {
                return false
            }
            if let focused = Self.matchingAXWindow(in: windows, windowID: targetRawID) {
                AXUIElementSetAttributeValue(focused, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
                return true
            }
            return false
        }
    }

    /// Cleanly transitions the target window into or out of macOS Native Full Screen (`AXFullScreen`) (#8, #9):
    /// dismisses auxiliary overlays/tooltips and stops background layout timers/animations so the system
    /// menu bar and window title bar do not jitter or drop down spuriously.
    @discardableResult
    public func toggleWindowNativeFullscreen(_ requestedWindowID: WindowID? = nil) async -> Bool {
        CompactHoverTooltipController.shared.dismiss()
        if !stagesBarController.visibilityState.isPinned {
            stagesBarController.hide()
        }
        presetPaneTabOverlayController.dismissZoomMenu()
        snapOverlayController.dismiss()
        windowHighlightOverlayController.dismiss()
        tileToastController.dismiss()
        menuBarHoverTooltipPresenter.dismiss()
        snapWheelController.dismiss()

        autoRetileTask?.cancel()
        autoRetileTask = nil
        stageActivationLayoutTask?.cancel()
        stageActivationLayoutTask = nil
        postAnimationRaiseTask?.cancel()
        postAnimationRaiseTask = nil
        postAnimationRaiseEpoch &+= 1
        hasUnfinishedPostAnimationFocusActivation = false
        tileAnimator.cancelAll()

        guard let targetID = requestedWindowID ?? activeFocusedWindowID() else {
            return false
        }

        driftRepairScheduler.removeExpectedFrame(for: targetID)
        if runtimeConfiguration.orderPanelsOnScreen,
           let pid = windowTracker.window(for: targetID)?.pid ?? WindowAccessibility.liveWindowServerPIDLookup(targetID),
           pid > 0,
           let app = NSRunningApplication(processIdentifier: pid),
           !app.isTerminated {
            if app.isHidden {
                _ = app.unhide()
            }
            _ = app.activate()
        }
        try? await windowAccessibility.focusWindow(targetID)

        do {
            let nextFullscreenState = try await windowAccessibility.toggleWindowFullscreen(targetID)
            if nextFullscreenState {
                nativeFullscreenTransitionGraceUntil[targetID] = Date().addingTimeInterval(1.8)
                var fullscreenIDs = Set(windowTracker.windows.filter(\.isFullscreen).map(\.windowID))
                fullscreenIDs.insert(targetID)
                _ = nativeFullscreenQuarantine.sync(fullscreenWindowIDs: fullscreenIDs)
                presetPaneTabOverlayController.prepareForNativeFullscreenSpace(
                    evictPanelIDsOnFullscreenSpace: fullscreenLeakedOverlayPanelIDs()
                )
                bspResizeOverlayController.dismiss()
                bspResizeGhostOverlayController.dismiss()
                nativeTabGroupStripOverlayController.dismiss()
            } else {
                // Protect the ~0.6s macOS exit-fullscreen zoom animation with a 0.75s transition grace
                // in live desktop runtime before releasing quarantine and triggering a single settle retile.
                let exitGrace = nativeFullscreenExitGraceDurationOverride
                    ?? (runtimeConfiguration.orderPanelsOnScreen ? 0.75 : 0.0)
                if exitGrace > 0 {
                    let graceDeadline = Date().addingTimeInterval(exitGrace)
                    nativeFullscreenTransitionGraceUntil[targetID] = graceDeadline
                    let sleepMs = max(1, Int((exitGrace * 1000).rounded()))
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(sleepMs))
                        guard let self else { return }
                        if let currentDeadline = self.nativeFullscreenTransitionGraceUntil[targetID],
                           currentDeadline <= graceDeadline {
                            self.nativeFullscreenTransitionGraceUntil.removeValue(forKey: targetID)
                        }
                        self.nativeFullscreenQuarantine.release(targetID)
                        guard !self.nativeSpaceCoordinator.isSpaceTransitionActive,
                              !self.desktopExposureMonitor.isExposureActive else {
                            return
                        }
                        await self.retileActiveStage(forceInNativeMode: false, recordUndo: false)
                    }
                } else {
                    nativeFullscreenTransitionGraceUntil.removeValue(forKey: targetID)
                    nativeFullscreenQuarantine.release(targetID)
                }
            }
            return true
        } catch {
            return false
        }
    }

    private nonisolated static func matchingAXWindow(in windows: [AXUIElement], windowID: UInt32) -> AXUIElement? {
        for element in windows {
            if AXPrivateWindowBridge.windowID(for: element) == windowID {
                return element
            }
        }
        return nil
    }

    public static func mapSettingsPanelRoute(_ route: SettingsPanelRoute) -> SettingsPanelID {
        switch route {
        case .general: return .general
        case .stages: return .stages
        case .workspaces: return .workspaces
        case .snapWheel: return .snapWheel
        case .switcher: return .switcher
        case .bentoBox: return .bentoBox
        case .tiling: return .tiling
        case .aiStaging: return .aiStaging
        case .apps, .excludeApps, .appRouting, .windowRules: return .apps
        case .dailyRhythm: return .dailyRhythm
        case .monitors: return .monitors
        case .shortcuts: return .shortcuts
        case .updateSupport: return .updateSupport
        }
    }

    public static func mapAppsSettingsTab(_ route: SettingsPanelRoute) -> AppsSettingsTab? {
        switch route {
        case .apps, .appRouting: return .routing
        case .excludeApps: return .exceptions
        case .windowRules: return .windowRules
        default: return nil
        }
    }

    public func applyAppAppearanceOverride(_ override: AppAppearanceOverride) {
        guard runtimeConfiguration.orderPanelsOnScreen else { return }
        switch override {
        case .system:
            NSApp?.appearance = nil
        case .light:
            NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp?.appearance = NSAppearance(named: .darkAqua)
        }
    }

    // MARK: - M2 Features #16-#18: SnapWheel TabStack / Multi-Display & Window Behavior Transitions

    func windowBehaviorCandidate(
        for windowID: WindowID
    ) -> (candidate: WindowLayoutCandidate, stage: Stage?, monitor: MonitorSnapshot?, effectiveMode: DefaultWindowMode)? {
        guard let tracked = windowTracker.window(for: windowID) else {
            return nil
        }
        let monitors = activeNonMirroredMonitors()
        let monitor = resolvedMonitor(for: tracked, in: monitors)
        let stage = stageManager.stageContaining(windowID: windowID)
            ?? monitor.flatMap { stageManager.activeStage(forDisplayKey: $0.stableKey) }
            ?? stageManager.activeStage
        let stageMode = stage?.mode ?? preferencesStore.defaultWindowMode
        let effectiveMode: DefaultWindowMode
        if let monitor {
            effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: stageMode)
        } else {
            effectiveMode = stageMode
        }
        return (WindowLayoutCandidate(trackedWindow: tracked), stage, monitor, effectiveMode)
    }

    func windowBehaviorDecision(for windowID: WindowID) -> WindowLayoutDecision? {
        guard let info = windowBehaviorCandidate(for: windowID) else {
            return nil
        }
        return windowBehaviorRules.evaluate(
            info.candidate,
            stageMode: info.effectiveMode,
            displayStableKey: info.monitor?.stableKey
        )
    }

    func tabStackPreviewFrame(
        for action: SnapWheelActionTarget,
        targetWindowID: WindowID?,
        monitor: MonitorSnapshot
    ) -> CGRect? {
        let stage = targetWindowID.flatMap { stageManager.stageContaining(windowID: $0) }
            ?? stageManager.activeStage(forDisplayKey: monitor.stableKey)
            ?? stageManager.activeStage
        guard let stage else { return nil }
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: stage.mode)
        guard effectiveMode == .tabbedLayout,
              let config = resolvedPresetAndTabConfig(for: stage, displayKey: monitor.stableKey, effectiveMode: effectiveMode) else {
            return nil
        }
        let sdKey = StageDisplayKey(stageID: stage.id, displayKey: monitor.stableKey)
        let paneStates = bentoPaneStatesByStageDisplay[sdKey] ?? bentoSolver.initialPaneStates(for: config.preset)
        let (safeArea, gap) = effectiveLayoutSafeArea(for: monitor)
        let solved = bentoSolver.solve(
            preset: config.preset,
            in: safeArea,
            gap: gap,
            paneStates: paneStates,
            tabBarConfig: currentTabBarLayoutConfig(
                for: config.preset,
                reserveOverride: config.reserveTabBarSpace,
                heightOverride: config.tabBarHeight
            )
        )
        switch action {
        case .togglePaneZoom:
            if let zoomedID = zoomedPaneIDByStageDisplay[sdKey] {
                return solved.panes.first(where: { $0.id == zoomedID })?.frame ?? safeArea
            }
            return safeArea
        case let .moveToPane(direction):
            let resolvedWID = targetWindowID
                ?? stage.focusedWindowByDisplay[monitor.stableKey]
                ?? stage.focusedWindowID
            guard let wid = resolvedWID else { return nil }
            if let tracked = windowTracker.window(for: wid) {
                let decision = windowBehaviorRules.evaluate(
                    WindowLayoutCandidate(trackedWindow: tracked),
                    stageMode: effectiveMode,
                    displayStableKey: monitor.stableKey
                )
                guard decision.isTileEligible else { return nil }
            }
            guard let sourcePaneID = paneStates.values.first(where: { $0.windowIDs.contains(wid) })?.id else {
                return nil
            }
            let paneFrames = Dictionary(uniqueKeysWithValues: solved.panes.map { ($0.id, $0.frame) })
            guard let targetPaneID = BentoLayoutSolver.findAdjacentPane(
                from: sourcePaneID,
                direction: direction,
                paneFrames: paneFrames
            ) else {
                return nil
            }
            return paneFrames[targetPaneID]
        default:
            return nil
        }
    }

    func moveWindowInTabStack(
        _ windowID: WindowID,
        direction: TabStackDirection,
        on monitor: MonitorSnapshot
    ) async -> Bool {
        guard !desktopExposureMonitor.isExposureActive else { return false }
        let stage = stageManager.stageContaining(windowID: windowID)
            ?? stageManager.activeStage(forDisplayKey: monitor.stableKey)
            ?? stageManager.activeStage
        guard let stage else { return false }
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: stage.mode)
        guard effectiveMode == .tabbedLayout,
              let config = resolvedPresetAndTabConfig(for: stage, displayKey: monitor.stableKey, effectiveMode: effectiveMode) else {
            return false
        }
        if let tracked = windowTracker.window(for: windowID) {
            let decision = windowBehaviorRules.evaluate(
                WindowLayoutCandidate(trackedWindow: tracked),
                stageMode: effectiveMode,
                displayStableKey: monitor.stableKey
            )
            guard decision.isTileEligible else { return false }
        }
        let sdKey = StageDisplayKey(stageID: stage.id, displayKey: monitor.stableKey)
        var paneStates = bentoPaneStatesByStageDisplay[sdKey] ?? bentoSolver.initialPaneStates(for: config.preset)
        let (safeArea, gap) = effectiveLayoutSafeArea(for: monitor)
        let preSolved = bentoSolver.solve(
            preset: config.preset,
            in: safeArea,
            gap: gap,
            paneStates: paneStates,
            tabBarConfig: currentTabBarLayoutConfig(
                for: config.preset,
                reserveOverride: config.reserveTabBarSpace,
                heightOverride: config.tabBarHeight
            )
        )
        let paneFrames = Dictionary(uniqueKeysWithValues: preSolved.panes.map { ($0.id, $0.frame) })
        guard let sourcePaneID = paneStates.values.first(where: { $0.windowIDs.contains(windowID) })?.id,
              let targetPaneID = BentoLayoutSolver.findAdjacentPane(
                from: sourcePaneID,
                direction: direction,
                paneFrames: paneFrames
              ) else {
            return false
        }
        pushUndoSnapshot(reason: "moveToPane:\(direction.rawValue)", for: stage)
        if zoomedPaneIDByStageDisplay[sdKey] != nil {
            zoomedPaneIDByStageDisplay.removeValue(forKey: sdKey)
        }
        restoreTabStackAlphaAndUnhide(windowID)
        guard (try? bentoSolver.mergeTab(
            windowID,
            fromPane: sourcePaneID,
            intoPane: targetPaneID,
            activate: true,
            preset: config.preset,
            paneStates: &paneStates
        )) != nil else {
            return false
        }
        bentoPaneStatesByStageDisplay[sdKey] = paneStates
        let solveResult = solveTabbedPreset(
            config.preset,
            sdKey: sdKey,
            in: safeArea,
            zoomedSafeArea: monitor.safeAreaFrame,
            gap: gap,
            paneStates: paneStates,
            tabBarHeight: config.tabBarHeight,
            reserveTabBarSpace: config.reserveTabBarSpace
        )
        let visibility = collectActiveMonitorTabStackVisibilitySets()
        syncTabStackInactiveVisibility(activeWindows: visibility.active, inactiveWindows: visibility.inactive)
        refreshActiveOverlaysFromStoredState()
        var targets: [WindowID: CGRect] = [:]
        for mutation in solveResult.solved.windowMutations {
            targets[mutation.windowID] = mutation.frame
        }
        await applyTargetFrames(targets)
        lastRetileStructureSignature = currentLayoutSignature()
        let activeWindows = config.preset.rootNode.allPaneIDs.compactMap { paneStates[$0]?.activeWindowID }
        await performOrSchedulePostAnimationRaise(
            specs: [(stageID: stage.id, orderedActiveWindows: activeWindows, focusedWindowID: windowID)]
        )
        scheduleWorkspaceLayoutSave(reason: .manual)
        return true
    }

    func togglePaneZoomForSnapWheel(
        windowID: WindowID?,
        on monitor: MonitorSnapshot
    ) async -> Bool {
        guard !desktopExposureMonitor.isExposureActive else { return false }
        let stage = windowID.flatMap { stageManager.stageContaining(windowID: $0) }
            ?? stageManager.activeStage(forDisplayKey: monitor.stableKey)
            ?? stageManager.activeStage
        guard let stage else { return false }
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: stage.mode)
        guard effectiveMode == .tabbedLayout,
              let config = resolvedPresetAndTabConfig(for: stage, displayKey: monitor.stableKey, effectiveMode: effectiveMode) else {
            return false
        }
        let sdKey = StageDisplayKey(stageID: stage.id, displayKey: monitor.stableKey)
        let paneStates = bentoPaneStatesByStageDisplay[sdKey] ?? bentoSolver.initialPaneStates(for: config.preset)
        if zoomedPaneIDByStageDisplay[sdKey] != nil {
            zoomedPaneIDByStageDisplay.removeValue(forKey: sdKey)
        } else {
            let targetWID = windowID
                ?? stage.focusedWindowByDisplay[monitor.stableKey]
                ?? stage.focusedWindowID
            let resolvedPaneID = targetWID.flatMap { wid in
                paneStates.values.first(where: { $0.windowIDs.contains(wid) })?.id
            } ?? config.preset.rootNode.allPaneIDs.first(where: { !(paneStates[$0]?.windowIDs.isEmpty ?? true) })
              ?? config.preset.rootNode.allPaneIDs.first
            guard let resolvedPaneID else { return false }
            zoomedPaneIDByStageDisplay[sdKey] = resolvedPaneID
        }
        lastRetileStructureSignature = nil
        await retileActiveStage(forceInNativeMode: false, recordUndo: false)
        return true
    }

    func moveWindow(
        _ windowID: WindowID,
        toDisplayKey displayKey: String,
        crossingDirection: SnapEdgeDirection? = nil,
        targetSnapZone: SnapZone? = nil
    ) async -> Bool {
        guard !desktopExposureMonitor.isExposureActive else { return false }
        let monitors = activeNonMirroredMonitors()
        guard let destMonitor = monitors.first(where: { $0.stableKey == displayKey }) else {
            return false
        }
        let tracked = windowTracker.window(for: windowID)
        let sourceMonitor = activeMonitor(for: windowID)
        let sourceFrame = tracked?.frame ?? CGRect(x: 0, y: 0, width: 900, height: 640)
        let sourceStage = stageManager.stageContaining(windowID: windowID)
            ?? sourceMonitor.flatMap { stageManager.activeStage(forDisplayKey: $0.stableKey) }
            ?? stageManager.activeStage
        let sourceStageID = sourceStage?.id
        let targetStage = stageManager.activeStage(forDisplayKey: destMonitor.stableKey) ?? stageManager.activeStage

        let sourceMode: DefaultWindowMode = {
            guard let sourceStage, let sourceMonitor else { return preferencesStore.defaultWindowMode }
            return windowBehaviorRules.resolvedDisplayMode(for: sourceMonitor.stableKey, stageMode: sourceStage.mode)
        }()
        let destMode = targetStage.map {
            windowBehaviorRules.resolvedDisplayMode(for: destMonitor.stableKey, stageMode: $0.mode)
        } ?? preferencesStore.defaultWindowMode

        pushUndoSnapshot(reason: "moveDisplay", for: sourceStage ?? targetStage)
        restoreTabStackAlphaAndUnhide(windowID)
        let moveGroupPartners = removeWindowFromNativeTabGroup(
            windowID,
            asClosed: false,
            applyPartnerFramesImmediately: false
        )
        if !moveGroupPartners.isEmpty {
            await applyTargetFrames(moveGroupPartners)
        }
        if let sourceStageID {
            for (sdKey, var paneMap) in bentoPaneStatesByStageDisplay where sdKey.stageID == sourceStageID {
                var modified = false
                for (paneID, var paneState) in paneMap where paneState.windowIDs.contains(windowID) {
                    paneState.removeWindowsWithMRUFallback([windowID])
                    paneMap[paneID] = paneState
                    modified = true
                }
                if modified {
                    bentoPaneStatesByStageDisplay[sdKey] = paneMap
                }
            }
            for (sdKey, var tree) in tileTreesByStageDisplay where sdKey.stageID == sourceStageID {
                if tileEngine.removeWindow(windowID, from: &tree) {
                    tileTreesByStageDisplay[sdKey] = tree
                }
            }
        }
        if let targetStage, targetStage.id != sourceStageID {
            if !targetStage.windows.contains(windowID) {
                try? await stageManager.moveWindow(windowID, toStageID: targetStage.id, atZIndex: nil)
            }
        }
        if sourceMonitor?.stableKey != destMonitor.stableKey {
            for stageID in Set([sourceStageID, targetStage?.id].compactMap { $0 }) {
                if var stageFrames = savedNativeFramesByStage[stageID],
                   stageFrames.removeValue(forKey: windowID) != nil {
                    if stageFrames.isEmpty {
                        savedNativeFramesByStage.removeValue(forKey: stageID)
                    } else {
                        savedNativeFramesByStage[stageID] = stageFrames
                    }
                }
            }
        }

        let (safeArea, gap) = effectiveLayoutSafeArea(for: destMonitor)
        if crossingDirection != nil {
            if let targetStage {
                canvasBoundsOverrideByStageDisplay.removeValue(
                    forKey: StageDisplayKey(stageID: targetStage.id, displayKey: destMonitor.stableKey)
                )
            }
            if let sourceStageID,
               let sourceMonitor,
               sourceMonitor.stableKey != destMonitor.stableKey,
               let updatedSourceStage = stageManager.stage(for: sourceStageID) {
                let remainingOnSource = updatedSourceStage.windows.contains { wid in
                    guard wid != windowID else { return false }
                    if let trackedWin = windowTracker.window(for: wid) {
                        return resolvedMonitor(for: trackedWin, in: monitors)?.stableKey == sourceMonitor.stableKey
                    }
                    return updatedSourceStage.windowRecords[wid]?.displayKey == sourceMonitor.stableKey
                }
                if !remainingOnSource {
                    canvasBoundsOverrideByStageDisplay.removeValue(
                        forKey: StageDisplayKey(stageID: sourceStageID, displayKey: sourceMonitor.stableKey)
                    )
                }
            }
        }
        var targetFrame: CGRect

        if destMode == .tabbedLayout,
           let targetStage,
           let resolvedConfig = resolvedPresetAndTabConfig(for: targetStage, displayKey: destMonitor.stableKey, effectiveMode: destMode) {
            let destSDKey = StageDisplayKey(stageID: targetStage.id, displayKey: destMonitor.stableKey)
            zoomedPaneIDByStageDisplay.removeValue(forKey: destSDKey)
            var destPaneStates = bentoPaneStatesByStageDisplay[destSDKey] ?? bentoSolver.initialPaneStates(for: resolvedConfig.preset)
            let facingPaneID = crossingDirection.flatMap {
                bentoSolver.facingPaneID(in: resolvedConfig.preset, crossingDirection: $0)
            } ?? resolvedConfig.preset.rootNode.allPaneIDs.first
            if let facingPaneID {
                try? bentoSolver.mergeTab(
                    windowID,
                    fromPane: nil,
                    intoPane: facingPaneID,
                    activate: true,
                    preset: resolvedConfig.preset,
                    paneStates: &destPaneStates
                )
                bentoPaneStatesByStageDisplay[destSDKey] = destPaneStates
                let solved = bentoSolver.solve(
                    preset: resolvedConfig.preset,
                    in: safeArea,
                    gap: gap,
                    paneStates: destPaneStates,
                    tabBarConfig: currentTabBarLayoutConfig(
                        for: resolvedConfig.preset,
                        reserveOverride: resolvedConfig.reserveTabBarSpace,
                        heightOverride: resolvedConfig.tabBarHeight
                    )
                )
                targetFrame = solved.pane(id: facingPaneID)?.contentFrame
                    ?? solved.windowMutations.first(where: { $0.windowID == windowID })?.frame
                    ?? safeArea
            } else {
                targetFrame = safeArea
            }
        } else if (destMode == .bentoBox || (destMode == .native && preferencesStore.tilingAutoBSPEnabled)),
                  let targetStage,
                  let crossingDirection {
            let destSDKey = StageDisplayKey(stageID: targetStage.id, displayKey: destMonitor.stableKey)
            let existingDestEligible: [WindowID] = targetStage.windows.compactMap { wid in
                guard wid != windowID else { return nil }
                let onDestMonitor: Bool
                let candidate: WindowLayoutCandidate
                if let trackedWin = windowTracker.window(for: wid) {
                    onDestMonitor = (resolvedMonitor(for: trackedWin, in: monitors)?.stableKey == destMonitor.stableKey)
                        || (monitors.count <= 1)
                    candidate = WindowLayoutCandidate(trackedWindow: trackedWin)
                } else if let rec = targetStage.windowRecords[wid] {
                    onDestMonitor = rec.displayKey == destMonitor.stableKey
                    candidate = WindowLayoutCandidate(
                        windowID: wid,
                        pid: rec.pid,
                        bundleIdentifier: rec.bundleIdentifier,
                        appName: rec.appName,
                        title: rec.title ?? "",
                        displayStableKey: rec.displayKey ?? destMonitor.stableKey,
                        isMinimized: false,
                        isFullscreen: rec.isNativeFullScreen
                    )
                } else {
                    return nil
                }
                guard onDestMonitor else { return nil }
                return windowBehaviorRules.evaluate(
                    candidate,
                    stageMode: destMode,
                    displayStableKey: destMonitor.stableKey
                ).isTileEligible ? wid : nil
            }
            let (axis, slot): (TileSplitAxis, TileChildSlot) = switch crossingDirection {
            case .left: (.horizontal, .second)
            case .right: (.horizontal, .first)
            case .top: (.vertical, .second)
            case .bottom: (.vertical, .first)
            }
            let destTileRect = effectiveTileGridCanvasRect(for: destSDKey, effectiveMode: destMode, in: safeArea)
            let destTree = autoBSPPlanner.insertFacingWindow(
                windowID,
                into: tileTreesByStageDisplay[destSDKey],
                existingWindowIDs: existingDestEligible,
                axis: axis,
                slot: slot,
                stageID: targetStage.id,
                displayStableKey: destMonitor.stableKey,
                safeArea: destTileRect,
                gap: gap
            )
            tileTreesByStageDisplay[destSDKey] = destTree
            targetFrame = tileEngine.resolveFrames(tree: destTree, in: destTileRect, gap: gap)[windowID]
                ?? snapEngine.targetFrame(
                    for: crossingDirection.facingHalfZone,
                    in: destMonitor,
                    spacingOverride: effectiveSnapSpacingOverride(for: destMonitor)
                )
        } else if let effectiveZone = targetSnapZone ?? crossingDirection?.facingHalfZone {
            targetFrame = snapEngine.targetFrame(
                for: effectiveZone,
                in: destMonitor,
                spacingOverride: effectiveSnapSpacingOverride(for: destMonitor)
            )
        } else {
            let newWidth = min(max(120, sourceFrame.width), safeArea.width)
            let newHeight = min(max(120, sourceFrame.height), safeArea.height)
            targetFrame = CGRect(
                x: safeArea.midX - newWidth / 2.0,
                y: safeArea.midY - newHeight / 2.0,
                width: newWidth,
                height: newHeight
            )
        }

        if let targetStage {
            stageManager.updateWindowFrameRecord(
                windowID,
                inStageID: targetStage.id,
                frame: PersistedRect(targetFrame),
                displayKey: destMonitor.stableKey
            )
            stageManager.recordFocusedWindow(
                windowID,
                inStageID: targetStage.id,
                displayKey: destMonitor.stableKey
            )
        }
        _ = try? await windowAccessibility.applyFrame(targetFrame, to: windowID, animated: true)
        await windowTracker.refreshNow()

        if sourceMode != .native || destMode != .native || shouldAutoRetileAnyActiveMonitor() {
            lastRetileStructureSignature = nil
            await retileActiveStage(forceInNativeMode: false, recordUndo: false)
        } else {
            refreshActiveOverlaysFromStoredState()
        }
        try? await windowAccessibility.raiseWindow(windowID)
        try? await windowAccessibility.focusWindow(windowID)
        return true
    }

    func pruneStageLayoutState(forWindowID windowID: WindowID, inStageID stageID: StageID) {
        for (sdKey, var paneMap) in bentoPaneStatesByStageDisplay where sdKey.stageID == stageID {
            var modified = false
            for (paneID, var paneState) in paneMap where paneState.windowIDs.contains(windowID) {
                paneState.removeWindowsWithMRUFallback([windowID])
                paneMap[paneID] = paneState
                modified = true
            }
            if modified {
                bentoPaneStatesByStageDisplay[sdKey] = paneMap
            }
        }
        for (sdKey, var tree) in tileTreesByStageDisplay where sdKey.stageID == stageID {
            if tileEngine.removeWindow(windowID, from: &tree) {
                tileTreesByStageDisplay[sdKey] = tree
            }
        }
    }

    func handleWindowStageAssignmentsChanged(
        windowID: WindowID,
        removedFromStageIDs: [StageID],
        addedToStageIDs: [StageID]
    ) async {
        for stageID in removedFromStageIDs {
            pruneStageLayoutState(forWindowID: windowID, inStageID: stageID)
        }
        if !removedFromStageIDs.isEmpty,
           let group = nativeTabGroupController.group(containing: windowID) {
            let siblings = Set(group.windowIDs.filter { $0 != windowID })
            let removedStageHasSibling = removedFromStageIDs.contains { sid in
                guard let stageWins = stageManager.stage(for: sid)?.windows else { return false }
                return siblings.contains(where: { stageWins.contains($0) })
            }
            if removedStageHasSibling {
                let activeGroupStage = stageManager.activeStage(forDisplayKey: group.displayStableKey)
                    ?? stageManager.activeStage
                let activeStageRemoved = activeGroupStage.map { removedFromStageIDs.contains($0.id) } ?? false
                let sharesRemainingStageWithAllSiblings = stageManager.stages.contains { stage in
                    stage.windows.contains(windowID) && siblings.isSubset(of: stage.windows)
                }
                if activeStageRemoved || !sharesRemainingStageWithAllSiblings {
                    let partnerTargets = removeWindowFromNativeTabGroup(
                        windowID,
                        asClosed: true,
                        applyPartnerFramesImmediately: false
                    )
                    if !partnerTargets.isEmpty {
                        await applyTargetFrames(partnerTargets)
                    }
                }
            }
        }
        guard !isSuppressingAssignmentLayoutSync else { return }
        let touchedIDs = Set(removedFromStageIDs).union(addedToStageIDs)
        let activeIDs = Set(stageManager.activeStageIDByDisplay.values)
        let touchesActiveStage = touchedIDs.contains { sid in
            sid == stageManager.activeStageID || activeIDs.contains(sid)
        }
        if touchesActiveStage && shouldAutoRetileAnyActiveMonitor() {
            lastRetileStructureSignature = nil
            await retileActiveStage(forceInNativeMode: false, recordUndo: false)
        } else {
            if (tabStackHiddenWindowIDs.contains(windowID)
                || retainedAlphaZeroTabWindowIDs.contains(windowID)
                || tabStackAppHiddenWindowIDs.contains(windowID)
                || tabStackMinimizedWindowIDs.contains(windowID)
                || retainedMinimizedTabWindowIDs.contains(windowID)
                || tabStackParkedWindowIDs.contains(windowID)
                || retainedParkedTabWindowIDs.contains(windowID)
                || tabStackCoveredBehindWindowIDs.contains(windowID)),
               !collectActiveMonitorTabStackVisibilitySets().inactive.contains(windowID) {
                restoreTabStackAlphaAndUnhide(windowID, respectAlphaStash: true)
            }
            refreshNativeTabGroupStrips()
        }
        stagesBarController.rebuildCards()
        menuBarManager.refresh()
    }

    func cleanupStageLayoutState(forWindowID windowID: WindowID, inStageID stageID: StageID) async {
        pruneStageLayoutState(forWindowID: windowID, inStageID: stageID)
        let activeIDs = Set(stageManager.activeStageIDByDisplay.values)
        if stageID == stageManager.activeStageID || activeIDs.contains(stageID) {
            lastRetileStructureSignature = nil
            await retileActiveStage(forceInNativeMode: false, recordUndo: false)
        }
    }

    @MainActor
    func cleanupWindowStateAfterMove(
        _ windowID: WindowID,
        fromStageID: StageID?,
        toStageID: StageID
    ) {
        let didChangeStage = fromStageID != toStageID
        if didChangeStage {
            if tabStackHiddenWindowIDs.contains(windowID)
                || retainedAlphaZeroTabWindowIDs.contains(windowID)
                || tabStackAppHiddenWindowIDs.contains(windowID)
                || tabStackMinimizedWindowIDs.contains(windowID)
                || retainedMinimizedTabWindowIDs.contains(windowID)
                || tabStackParkedWindowIDs.contains(windowID)
                || retainedParkedTabWindowIDs.contains(windowID)
                || tabStackCoveredBehindWindowIDs.contains(windowID) {
                restoreTabStackAlphaAndUnhide(windowID, respectAlphaStash: true)
            }
            if !isSuppressingNativeTabGroupMoveCleanup && nativeTabGroupController.group(containing: windowID) != nil {
                _ = removeWindowFromNativeTabGroup(windowID, asClosed: false, applyPartnerFramesImmediately: true)
            }
        }

        var stagesToPrune = Set<StageID>()
        if didChangeStage, let fromStageID {
            stagesToPrune.insert(fromStageID)
        }
        for sdKey in bentoPaneStatesByStageDisplay.keys
        where sdKey.stageID != toStageID && stageManager.stage(for: sdKey.stageID)?.windows.contains(windowID) != true {
            stagesToPrune.insert(sdKey.stageID)
        }
        for sdKey in tileTreesByStageDisplay.keys
        where sdKey.stageID != toStageID && stageManager.stage(for: sdKey.stageID)?.windows.contains(windowID) != true {
            stagesToPrune.insert(sdKey.stageID)
        }
        for stageID in stagesToPrune {
            pruneStageLayoutState(forWindowID: windowID, inStageID: stageID)
        }
        for stageID in Array(savedNativeFramesByStage.keys)
        where stageID != toStageID && stageManager.stage(for: stageID)?.windows.contains(windowID) != true {
            if var stageFrames = savedNativeFramesByStage[stageID],
               stageFrames.removeValue(forKey: windowID) != nil {
                if stageFrames.isEmpty {
                    savedNativeFramesByStage.removeValue(forKey: stageID)
                } else {
                    savedNativeFramesByStage[stageID] = stageFrames
                }
            }
        }

        let displayActiveIDs = Set(stageManager.activeStageIDByDisplay.values)
        let touchesActiveStage = fromStageID == stageManager.activeStageID
            || toStageID == stageManager.activeStageID
            || (fromStageID.map { displayActiveIDs.contains($0) } ?? false)
            || displayActiveIDs.contains(toStageID)
        if touchesActiveStage,
           !isSuppressingAssignmentLayoutSync,
           shouldAutoRetileAnyActiveMonitor() {
            lastRetileStructureSignature = nil
            scheduleAutoRetile(delayMilliseconds: 100)
        } else {
            refreshNativeTabGroupStrips()
        }
    }

    func applyWindowBehaviorTransition(
        for windowID: WindowID,
        beforeDecision: WindowLayoutDecision?
    ) async {
        let afterDecision = windowBehaviorDecision(for: windowID)
        if beforeDecision?.isTileEligible == true,
           afterDecision?.isTileEligible == true {
            // No eligibility change, still invalidate signature & reconcile if needed
        } else if let tracked = windowTracker.window(for: windowID),
                  beforeDecision?.isTileEligible == false,
                  afterDecision?.isTileEligible == true {
            lastFloatingFrameByWindowID[windowID] = tracked.frame
        } else if afterDecision?.isTileEligible == false,
                  beforeDecision?.isTileEligible != false {
            // Transitioning from managed/tiled into floating or excluded
            if tabStackHiddenWindowIDs.remove(windowID) != nil,
               !isWindowAlphaOffscreenStashed(windowID) {
                _ = windowSpaceBridge.setWindowAlpha(1.0, for: windowID)
            }
            if !isSuppressingNativeTabGroupMoveCleanup && nativeTabGroupController.group(containing: windowID) != nil {
                _ = removeWindowFromNativeTabGroup(windowID, asClosed: false, applyPartnerFramesImmediately: true)
            }
            for (sdKey, var paneMap) in bentoPaneStatesByStageDisplay {
                var modified = false
                for (paneID, var paneState) in paneMap where paneState.windowIDs.contains(windowID) {
                    paneState.removeWindowsWithMRUFallback([windowID])
                    paneMap[paneID] = paneState
                    if zoomedPaneIDByStageDisplay[sdKey] == paneID && paneState.windowIDs.isEmpty {
                        zoomedPaneIDByStageDisplay.removeValue(forKey: sdKey)
                    }
                    modified = true
                }
                if modified {
                    bentoPaneStatesByStageDisplay[sdKey] = paneMap
                }
            }
            if afterDecision?.disposition == .float {
                let candidateInfo = windowBehaviorCandidate(for: windowID)
                let fallbackNativeFrame: CGRect? = {
                    let stageID = candidateInfo?.stage?.id ?? stageManager.activeStageID
                    let rawSaved = stageID.flatMap { savedNativeFramesByStage[$0]?[windowID] }
                        ?? savedNativeFramesByStage.values.compactMap { $0[windowID] }.first
                    guard let rawSaved else { return nil }
                    if let safeArea = candidateInfo?.monitor?.safeAreaFrame,
                       !safeArea.isNull, !safeArea.isEmpty {
                        return LayoutGeometry.clampRect(rawSaved, within: safeArea)
                    }
                    return rawSaved
                }()
                if let restoredFrame = lastFloatingFrameByWindowID[windowID] ?? fallbackNativeFrame {
                    _ = try? await windowAccessibility.applyFrame(restoredFrame, to: windowID, animated: true)
                }
            }
        } else if afterDecision?.isTileEligible == false {
            // Already ineligible (e.g., hidden tab or unremoved pane), ensure clean unpark if parked
            if tabStackHiddenWindowIDs.remove(windowID) != nil,
               !isWindowAlphaOffscreenStashed(windowID) {
                _ = windowSpaceBridge.setWindowAlpha(1.0, for: windowID)
            }
        }

        lastRetileStructureSignature = nil
        if shouldAutoRetileAnyActiveMonitor() {
            await retileActiveStage(forceInNativeMode: false, recordUndo: false)
        } else {
            restoreAllTabStackHiddenWindows()
            refreshActiveOverlaysFromStoredState()
        }
    }

}
