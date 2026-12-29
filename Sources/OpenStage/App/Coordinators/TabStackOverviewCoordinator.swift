import AppKit
import CoreGraphics
import Foundation
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI

// MARK: - Full-Screen TabStack Overview Orchestration

extension AppContainer {
    /// Builds per-display TabStack Overview snapshots preserving exact proportional BSP pane frames,
    /// active/hidden window statuses, and live notification badges.
    @MainActor
    public func buildTabStackOverviewSnapshots() -> [TabStackOverviewDisplaySnapshot] {
        let monitors = activeNonMirroredMonitors()
        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitors)
        let language = preferencesStore.languageOverride
        let trackedByID = Dictionary(
            windowTracker.windows.map { ($0.windowID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let fallbackActiveStage = stageManager.activeStage

        var snapshots: [TabStackOverviewDisplaySnapshot] = []
        snapshots.reserveCapacity(monitors.count)

        for mon in monitors {
            guard let stage = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? fallbackActiveStage else {
                continue
            }
            let monCGFrame = CGRect(
                x: mon.appKitFrame.minX,
                y: primaryHeight - mon.appKitFrame.maxY,
                width: mon.appKitFrame.width,
                height: mon.appKitFrame.height
            )
            let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: stage.mode)
            let isTabbed = (effectiveMode == .tabbedLayout)

            if isTabbed,
               let solved = solveOverviewPanes(
                   for: stage,
                   on: mon,
                   primaryHeight: primaryHeight,
                   trackedByID: trackedByID,
                   language: language
               ) {
                let assignedPaneWIDs = Set(solved.panes.flatMap(\.tabs).map(\.windowID))
                let floatingWindows = collectOverviewFloatingWindows(
                    for: stage,
                    on: mon,
                    monitors: monitors,
                    trackedByID: trackedByID,
                    assignedPaneWindowIDs: assignedPaneWIDs
                )
                snapshots.append(
                    TabStackOverviewDisplaySnapshot(
                        displayKey: mon.stableKey,
                        displayID: mon.displayID,
                        displayName: mon.localizedName,
                        appKitFrame: mon.appKitFrame,
                        cgFrame: monCGFrame,
                        stageID: stage.id,
                        stageName: stage.name,
                        presetName: solved.presetName,
                        isTabbedMode: true,
                        panes: solved.panes,
                        floatingWindows: floatingWindows
                    )
                )
            } else {
                let floatingWindows = collectOverviewFloatingWindows(
                    for: stage,
                    on: mon,
                    monitors: monitors,
                    trackedByID: trackedByID,
                    assignedPaneWindowIDs: []
                )
                snapshots.append(
                    TabStackOverviewDisplaySnapshot(
                        displayKey: mon.stableKey,
                        displayID: mon.displayID,
                        displayName: mon.localizedName,
                        appKitFrame: mon.appKitFrame,
                        cgFrame: monCGFrame,
                        stageID: stage.id,
                        stageName: stage.name,
                        presetName: "",
                        isTabbedMode: isTabbed,
                        panes: [],
                        floatingWindows: floatingWindows
                    )
                )
            }
        }
        return snapshots
    }

    /// Presents the full-screen TabStack Overview overlay.
    @MainActor
    public func presentTabStackOverview(openedByMissionControl: Bool = false) {
        let snapshots = buildTabStackOverviewSnapshots()
        let hasTakeoverContent: Bool = {
            if preferencesStore.stageWindowHideStrategy == .edgePark {
                return snapshots.contains { $0.totalWindowCount > 0 }
            }
            return snapshots.contains { $0.isTabbedMode && $0.totalWindowCount > 0 }
        }()
        if openedByMissionControl && !hasTakeoverContent {
            return
        }
        let preferredDisplayKey = resolvedFocusedOrMainMonitor()?.stableKey
        if let activeSnap = snapshots.first(where: { $0.displayKey == preferredDisplayKey }) ?? snapshots.first {
            let paneTabCount = activeSnap.panes.reduce(0) { $0 + $1.tabs.count }
            OpenStageLog.app.info(
                "Presenting TabStack Overview for stage '\(activeSnap.stageName)' (panes=\(activeSnap.panes.count), tabbed=\(paneTabCount), floating=\(activeSnap.floatingWindows.count), missionControl=\(openedByMissionControl))."
            )
        }
        tabStackOverviewController.viewModel.language = preferencesStore.languageOverride
        tabStackOverviewController.show(
            snapshots: snapshots,
            preferredDisplayKey: preferredDisplayKey,
            preferThumbnails: preferencesStore.tabStackOverviewPreferThumbnails,
            openedByMissionControl: openedByMissionControl
        )
    }

    /// Toggles the full-screen TabStack Overview from the custom hotkey or MenuBar action.
    @MainActor
    public func toggleTabStackOverview() {
        if tabStackOverviewController.isShowing {
            dismissTabStackOverview(exitMissionControlIfNeeded: false)
            return
        }
        pruneDeadStageWindows()
        let isMC = desktopExposureMonitor.activeState == .missionControl
        presentTabStackOverview(openedByMissionControl: isMC)
    }

    @MainActor
    func handleMissionControlEnteredForTabStackOverview() {
        guard desktopExposureMonitor.activeState == .missionControl,
              preferencesStore.tabStackOverviewAutoShowOnMissionControl else {
            return
        }
        presentTabStackOverview(openedByMissionControl: true)
    }

    @MainActor
    func handleMissionControlExitedForTabStackOverview() {
        if tabStackOverviewController.isShowing && tabStackOverviewController.openedByMissionControl {
            tabStackOverviewController.dismiss()
        }
    }

    @MainActor
    public func dismissTabStackOverview(exitMissionControlIfNeeded: Bool) {
        let shouldExitMC = exitMissionControlIfNeeded && (
            tabStackOverviewController.openedByMissionControl
                || desktopExposureMonitor.activeState == .missionControl
        )
        tabStackOverviewController.dismiss()

        if shouldExitMC,
           runtimeConfiguration.orderPanelsOnScreen,
           runtimeConfiguration.enableLiveInputHooks {
            postSyntheticEscapeKeyPress()
            desktopExposureMonitor.requestOnDemandPoll()
        }
    }

    /// Selects a window (visible or hidden) from TabStack Overview, clears its unread notification badge,
    /// exits Mission Control if needed without losing pane selection, and activates the target tab.
    @MainActor
    public func selectWindowFromTabStackOverview(
        windowID: WindowID,
        paneID: UUID,
        stageID: StageID,
        displayKey: String,
        wasMissionControlActive: Bool
    ) async {
        tabStackOverviewController.dismiss()
        hasPendingOverviewDockedTabFocus = false
        clearRecentSystemChromeActivationClick()
        acknowledgeNotificationBadgeIfViewed(forWindowID: windowID, ignoreOverlayGuard: true)

        let isFloatingSelection = (paneID == TabStackOverviewDefaults.floatingPaneID)
        OpenStageLog.app.info(
            "Selecting \(isFloatingSelection ? "floating" : "tabbed") window \(windowID.rawValue) from TabStack Overview (stage=\(stageID.rawValue.uuidString.prefix(8)), missionControl=\(wasMissionControlActive))."
        )
        let sdKey = StageDisplayKey(stageID: stageID, displayKey: displayKey)
        if !isFloatingSelection, let zoomedID = zoomedPaneIDByStageDisplay[sdKey], zoomedID != paneID {
            zoomedPaneIDByStageDisplay.removeValue(forKey: sdKey)
        }

        // Update pane tab selection (or floating focus guard) synchronously BEFORE any await so
        // Mission Control exit recovery (`exposureRecoveryTask`) never re-enforces the previous tab
        // or buries the selected floating window. Floating windows stay floating and are never
        // inserted into a pane tab stack.
        var updatedStates = bentoPaneStatesByStageDisplay[sdKey] ?? [:]
        if isFloatingSelection {
            pendingOverviewFloatingSelection = PendingOverviewFloatingSelection(
                windowID: windowID,
                stageID: stageID,
                displayKey: displayKey,
                expiresAtUptime: ProcessInfo.processInfo.systemUptime + 3.0
            )
            stageManager.recordFocusedWindow(windowID, inStageID: stageID, displayKey: displayKey)
        } else {
            pendingOverviewFloatingSelection = nil
            if updatedStates.isEmpty,
               let targetStage = stageManager.stage(for: stageID),
               let config = resolvedPresetAndTabConfig(
                   for: targetStage,
                   displayKey: displayKey,
                   effectiveMode: .tabbedLayout
               ) {
                updatedStates = bentoSolver.initialPaneStates(for: config.preset)
            }
            if var paneState = updatedStates[paneID] {
                if let idx = paneState.windowIDs.firstIndex(of: windowID) {
                    paneState.activeTabIndex = idx
                } else {
                    paneState.windowIDs.append(windowID)
                    paneState.activeTabIndex = max(0, paneState.windowIDs.count - 1)
                }
                paneState.mruWindowIDs.removeAll { $0 == windowID }
                paneState.mruWindowIDs.insert(windowID, at: 0)
                updatedStates[paneID] = paneState
                bentoPaneStatesByStageDisplay[sdKey] = updatedStates
            }
        }

        if wasMissionControlActive,
           runtimeConfiguration.orderPanelsOnScreen,
           runtimeConfiguration.enableLiveInputHooks {
            postSyntheticEscapeKeyPress()
            desktopExposureMonitor.requestOnDemandPoll()
            for step in 0..<18 {
                if desktopExposureMonitor.activeState == .none {
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
                if step % 2 == 1 {
                    desktopExposureMonitor.requestOnDemandPoll()
                }
            }
            try? await Task.sleep(for: .milliseconds(60))
            desktopExposureMonitor.requestOnDemandPoll()
        }

        let currentDisplayStage = stageManager.activeStage(forDisplayKey: displayKey) ?? stageManager.activeStage
        if currentDisplayStage?.id != stageID, stageManager.stage(for: stageID) != nil {
            _ = try? await stageManager.switchToStage(stageID, reason: .userAction)
        }

        if isFloatingSelection {
            cancelPendingPostAnimationRaise()
            if runtimeConfiguration.orderPanelsOnScreen,
               let selfWindow = NSApp?.windows.first(where: {
                   $0.windowNumber == Int(windowID.rawValue) && !($0 is NSPanel)
               }) {
                NSApp?.activate()
                selfWindow.makeKeyAndOrderFront(nil)
            } else {
                let prep = prepareTabStackWindowForActivation(windowID)
                if prep.wasTrackedParked, let ownerPID = prep.ownerPID, ownerPID > 0 {
                    let targetFrame = prep.restoredParkedFrame
                        ?? unclampedTabContentFrameByWindowID[windowID].map(PersistedRect.init)
                        ?? stageManager.stageContaining(windowID: windowID)?.windowRecords[windowID]?.lastKnownFrame
                    if let targetFrame {
                        _ = await completeTabStackUnpark(windowID, pid: ownerPID, originalFrame: targetFrame, expectedEpoch: prep.epoch)
                    }
                }
                if prep.wasTrackedMinimized, let ownerPID = prep.ownerPID, ownerPID > 0 {
                    await completeTabStackUnminimize(windowID, pid: ownerPID, expectedEpoch: prep.epoch)
                }
                var samePIDMinimized: [WindowID] = []
                if prep.didUnhideApplication {
                    let visibility = collectActiveMonitorTabStackVisibilitySets()
                    let visibilitySync = syncTabStackInactiveVisibility(
                        activeWindows: visibility.active.union([windowID]),
                        inactiveWindows: visibility.inactive.subtracting([windowID])
                    )
                    if let visibilityTask = visibilitySync.task {
                        await visibilityTask.value
                    }
                    if let ownerPID = prep.ownerPID,
                       let minimized = visibilitySync.minimizedByPID[ownerPID] {
                        samePIDMinimized = minimized
                    }
                }
                await stageManager.ensureWindowVisible(windowID, wasRecentlyUnhidden: prep.didUnhideApplication)
                if runtimeConfiguration.orderPanelsOnScreen,
                   let pid = prep.ownerPID ?? WindowAccessibility.liveWindowServerPIDLookup(windowID),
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
                try? await windowAccessibility.raiseWindow(windowID)
                try? await windowAccessibility.focusWindow(windowID)
                stageManager.recordFocusedWindow(windowID, inStageID: stageID, displayKey: displayKey)
                presetPaneTabOverlayController.syncPanelZOrderRelativeToActiveWindows()
                if let ownerPID = prep.ownerPID, ownerPID > 0, !samePIDMinimized.isEmpty {
                    schedulePostSamePIDMinimizeFocusSettle(
                        activeWindowID: windowID,
                        pid: ownerPID,
                        minimizedWindowIDs: samePIDMinimized
                    )
                }
            }
        } else {
            let latestStates = bentoPaneStatesByStageDisplay[sdKey] ?? updatedStates
            if !latestStates.isEmpty {
                await commitTabStackSelection(
                    sdKey: sdKey,
                    paneStates: latestStates,
                    activeWindowID: windowID
                )
            }
        }
        stagesBarController.rebuildCards()
        refreshTabOverlayNotificationBadges()
    }

    /// Docks a floating window dragged from the bottom overview tray into a target pane's tab bar
    /// while keeping the overview open for multi-window organization.
    @MainActor
    public func dockFloatingWindowFromTabStackOverview(
        windowID: WindowID,
        targetPaneID: UUID,
        insertionIndex: Int?,
        stageID: StageID,
        displayKey: String,
        wasMissionControlActive: Bool
    ) async {
        await dockFloatingWindowsFromTabStackOverview(
            windowIDs: [windowID],
            targetPaneID: targetPaneID,
            insertionIndex: insertionIndex,
            stageID: stageID,
            displayKey: displayKey,
            wasMissionControlActive: wasMissionControlActive
        )
    }

    /// Docks one or more floating windows dragged from the bottom overview tray into a target pane's
    /// tab bar in order, keeping the overview open for continuous multi-window organization.
    @MainActor
    public func dockFloatingWindowsFromTabStackOverview(
        windowIDs: [WindowID],
        targetPaneID: UUID,
        insertionIndex: Int?,
        stageID: StageID,
        displayKey: String,
        wasMissionControlActive: Bool
    ) async {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let selfWindowNumbers: Set<Int> = runtimeConfiguration.orderPanelsOnScreen
            ? Set((NSApp?.windows ?? []).map(\.windowNumber))
            : []
        var seenIDs = Set<WindowID>()
        let validWindowIDs: [WindowID] = windowIDs.filter { wid in
            guard wid.rawValue != 0, seenIDs.insert(wid).inserted else { return false }
            if let tracked = windowTracker.window(for: wid), tracked.pid == selfPID {
                return false
            }
            if !selfWindowNumbers.isEmpty && selfWindowNumbers.contains(Int(wid.rawValue)) {
                return false
            }
            return true
        }
        guard !validWindowIDs.isEmpty else { return }

        guard let targetStage = stageManager.stage(for: stageID) else { return }
        let monitors = activeNonMirroredMonitors()
        guard let targetMonitor = monitors.first(where: { $0.stableKey == displayKey })
            ?? monitors.first(where: \.isMain)
            ?? monitors.first else {
            return
        }
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(
            for: targetMonitor.stableKey,
            stageMode: targetStage.mode
        )
        guard effectiveMode == .tabbedLayout,
              let config = resolvedPresetAndTabConfig(
                  for: targetStage,
                  displayKey: targetMonitor.stableKey,
                  effectiveMode: .tabbedLayout
              ),
              config.preset.rootNode.allPaneIDs.contains(targetPaneID) else {
            return
        }

        let sdKey = StageDisplayKey(stageID: targetStage.id, displayKey: targetMonitor.stableKey)
        clearRecentSystemChromeActivationClick()
        pushUndoSnapshot(reason: "overviewDockFloatingTab", for: targetStage)
        for wid in validWindowIDs {
            windowBehaviorRules.setWindowBehaviorOverride(.manageInLayout, for: wid)
            if let pending = pendingOverviewFloatingSelection, pending.windowID == wid {
                pendingOverviewFloatingSelection = nil
            }
        }
        if let zoomedID = zoomedPaneIDByStageDisplay[sdKey], zoomedID != targetPaneID {
            zoomedPaneIDByStageDisplay.removeValue(forKey: sdKey)
        }
        dismissedEmptyTabStageDisplays.remove(sdKey)

        var paneStates = bentoPaneStatesByStageDisplay[sdKey] ?? bentoSolver.initialPaneStates(for: config.preset)
        for descriptor in config.preset.rootNode.allPaneDescriptors() where paneStates[descriptor.id] == nil {
            paneStates[descriptor.id] = BentoPaneRuntimeState(
                id: descriptor.id,
                title: descriptor.title,
                windowIDs: [],
                activeTabIndex: descriptor.activeTabIndex,
                pinnedBundleIDs: descriptor.pinnedBundleIDs
            )
        }

        let validSet = Set(validWindowIDs)
        for paneKey in Array(paneStates.keys) {
            guard var state = paneStates[paneKey],
                  state.windowIDs.contains(where: { validSet.contains($0) }) else {
                continue
            }
            state.removeWindowsWithMRUFallback(validSet)
            paneStates[paneKey] = state
        }

        guard var targetPane = paneStates[targetPaneID] else { return }
        let clampedIndex = min(max(0, insertionIndex ?? targetPane.windowIDs.count), targetPane.windowIDs.count)
        for (offset, wid) in validWindowIDs.enumerated() {
            targetPane.windowIDs.insert(wid, at: clampedIndex + offset)
            targetPane.recordMRUFocus(wid)
        }
        let lastDockedID = validWindowIDs[validWindowIDs.count - 1]
        targetPane.activeTabIndex = clampedIndex + validWindowIDs.count - 1
        targetPane.syncLauncherState()
        paneStates[targetPaneID] = targetPane
        bentoPaneStatesByStageDisplay[sdKey] = paneStates
        resetImplicitTabActivationOscillation(forPaneIDs: paneStates.keys)
        lastTabStackHideActionUptime = ProcessInfo.processInfo.systemUptime

        for wid in validWindowIDs {
            if let tracked = windowTracker.window(for: wid) {
                terminalPaneLineage.record(
                    windowID: wid,
                    bundleIdentifier: tracked.bundleIdentifier,
                    stageID: targetStage.id,
                    displayKey: targetMonitor.stableKey,
                    paneID: targetPaneID
                )
            }
        }

        let idListSummary = validWindowIDs.map { String($0.rawValue) }.joined(separator: ",")
        OpenStageLog.app.info(
            "Docked \(validWindowIDs.count) floating window(s) [\(idListSummary)] into TabStack Overview pane \(targetPaneID.uuidString.prefix(8)) at index \(clampedIndex) (stage=\(targetStage.id.rawValue.uuidString.prefix(8)), missionControl=\(wasMissionControlActive))."
        )

        // Immediately refresh the overview UI in-place so the docked window(s) move from Floating Windows
        // into the target pane's tab bar with 0ms visual lag.
        if tabStackOverviewController.isShowing {
            tabStackOverviewController.refreshSnapshots(
                buildTabStackOverviewSnapshots(),
                focusWindowID: lastDockedID
            )
        }

        let (safeArea, gap) = effectiveLayoutSafeArea(for: targetMonitor)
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
        let fallbackFrame = solved.pane(id: targetPaneID)?.contentFrame ?? safeArea
        let isMissionControlSession = wasMissionControlActive || desktopExposureMonitor.isExposureActive
        for wid in validWindowIDs {
            let targetFrame = solved.windowMutations.first(where: { $0.windowID == wid })?.frame
                ?? fallbackFrame
            await transferDroppedWindowOwnershipIfNeeded(
                wid,
                to: targetStage,
                on: targetMonitor,
                targetFrame: targetFrame
            )
            let prep = prepareTabStackWindowForActivation(
                wid,
                activateApplication: !isMissionControlSession && wid == lastDockedID
            )
            if prep.wasTrackedParked, let ownerPID = prep.ownerPID, ownerPID > 0 {
                let targetFrame = prep.restoredParkedFrame
                    ?? unclampedTabContentFrameByWindowID[wid].map(PersistedRect.init)
                    ?? stageManager.stageContaining(windowID: wid)?.windowRecords[wid]?.lastKnownFrame
                if let targetFrame {
                    _ = await completeTabStackUnpark(wid, pid: ownerPID, originalFrame: targetFrame, expectedEpoch: prep.epoch)
                }
            }
            if prep.wasTrackedMinimized, let ownerPID = prep.ownerPID, ownerPID > 0 {
                await completeTabStackUnminimize(wid, pid: ownerPID, expectedEpoch: prep.epoch)
            }
        }

        if isMissionControlSession {
            hasPendingOverviewDockedTabFocus = true
        } else {
            let latestStates = bentoPaneStatesByStageDisplay[sdKey] ?? paneStates
            await commitTabStackSelection(
                sdKey: sdKey,
                paneStates: latestStates,
                activeWindowID: lastDockedID
            )
            await retileActiveStage(forceInNativeMode: false, recordUndo: false, activateFocusedTab: false)
        }

        if tabStackOverviewController.isShowing {
            let updatedSnapshots = buildTabStackOverviewSnapshots()
            if updatedSnapshots != tabStackOverviewController.viewModel.snapshots {
                tabStackOverviewController.refreshSnapshots(
                    updatedSnapshots,
                    focusWindowID: lastDockedID
                )
            }
        }
        stagesBarController.rebuildCards()
        refreshTabOverlayNotificationBadges()
        scheduleWorkspaceLayoutSave(reason: .manual)
    }

    /// Pre-warms live thumbnails of currently visible active TabStack windows before any later hide
    /// so TabStack Overview has sharp previews even for windows later moved offscreen/hidden.
    @MainActor
    func scheduleActiveTabThumbnailPrewarm() {
        tabStackThumbnailPrewarmTask?.cancel()
        tabStackThumbnailPrewarmTask = nil
        guard !isShutDown,
              runtimeConfiguration.orderPanelsOnScreen,
              permissionsManager.snapshot.screenRecording == .granted,
              !desktopExposureMonitor.isExposureActive else {
            return
        }
        tabStackThumbnailPrewarmTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self,
                  !Task.isCancelled,
                  !self.isShutDown,
                  self.runtimeConfiguration.orderPanelsOnScreen,
                  !self.desktopExposureMonitor.isExposureActive else {
                return
            }
            let visibility = self.collectActiveMonitorTabStackVisibilitySets()
            var candidateIDs = Array(visibility.active.prefix(8))
            let tabbedSet = visibility.active.union(visibility.inactive)
            if let activeStage = self.stageManager.activeStage {
                let floatingIDs = activeStage.windows.filter { wid in
                    guard !tabbedSet.contains(wid),
                          let tracked = self.windowTracker.window(for: wid),
                          !tracked.isMinimized,
                          !tracked.isHiddenByApp,
                          !tracked.isFullscreen else {
                        return false
                    }
                    return self.stageWindowPolicy.shouldManageWindow(tracked)
                }
                for wid in floatingIDs.prefix(4) where candidateIDs.count < 10 {
                    candidateIDs.append(wid)
                }
            }
            let targetSize = TabStackOverviewDefaults.defaultThumbnailMaxPixelSize
            for wid in candidateIDs {
                guard !Task.isCancelled,
                      !self.isShutDown,
                      !self.desktopExposureMonitor.isExposureActive else {
                    break
                }
                if let image = await self.windowThumbnailProvider.captureThumbnail(windowID: wid, maxSize: targetSize) {
                    self.tabStackOverviewController.thumbnailCache.store(image, for: wid)
                    await self.windowThumbnailProvider.seedPreStashThumbnail(image, windowID: wid, maxSize: targetSize)
                }
            }
        }
    }

    // MARK: - Private Helpers

    @MainActor
    private func solveOverviewPanes(
        for stage: Stage,
        on monitor: MonitorSnapshot,
        primaryHeight: CGFloat,
        trackedByID: [WindowID: TrackedWindow],
        language: AppLanguage
    ) -> (presetName: String, panes: [TabStackOverviewPaneItem])? {
        guard let config = resolvedPresetAndTabConfig(
            for: stage,
            displayKey: monitor.stableKey,
            effectiveMode: .tabbedLayout
        ) else {
            return nil
        }
        let sdKey = StageDisplayKey(stageID: stage.id, displayKey: monitor.stableKey)
        let paneStates = bentoPaneStatesByStageDisplay[sdKey]
            ?? bentoSolver.initialPaneStates(for: config.preset)
        let safe = effectiveLayoutSafeArea(for: monitor)
        let tabConfig = currentTabBarLayoutConfig(
            for: config.preset,
            reserveOverride: config.reserveTabBarSpace,
            heightOverride: config.tabBarHeight
        )
        let solved = bentoSolver.solve(
            preset: config.preset,
            in: safe.safeArea,
            gap: safe.gap,
            paneStates: paneStates,
            tabBarConfig: tabConfig
        )
        let descriptorTitleByID = Dictionary(
            config.preset.rootNode.allPaneDescriptors().map { ($0.id, $0.title) },
            uniquingKeysWith: { first, _ in first }
        )
        let containerBounds = TabStackOverviewGeometry.containerBounds(
            for: solved.panes.map(\.frame),
            fallback: safe.safeArea
        )

        var panes: [TabStackOverviewPaneItem] = []
        panes.reserveCapacity(solved.panes.count)

        for (index, pane) in solved.panes.enumerated() {
            let norm = TabStackOverviewGeometry.normalizedRect(for: pane.frame, in: containerBounds)
            let explicitTitle = descriptorTitleByID[pane.id] ?? nil
            let paneTitle = TabStackOverviewGeometry.resolvedPaneTitle(
                explicitTitle: explicitTitle,
                normalizedRect: norm,
                index: index,
                totalCount: solved.panes.count,
                language: language
            )
            let appKitFrame = CGRect(
                x: pane.frame.minX,
                y: primaryHeight - pane.frame.maxY,
                width: pane.frame.width,
                height: pane.frame.height
            )
            let tabs: [TabStackOverviewTabItem] = pane.runtime.windowIDs.map { wid in
                let tracked = trackedByID[wid]
                let record = stage.windowRecords[wid]
                let bundleID = tracked?.bundleIdentifier ?? record?.bundleIdentifier
                let appName = firstNonEmpty(
                    tracked?.appName,
                    record?.appName,
                    bundleID
                ) ?? "App"
                let title = firstNonEmpty(
                    tracked?.title,
                    record?.title
                ) ?? appName
                let pid = tracked?.pid ?? record?.pid ?? 0
                let isActiveInPane = (pane.activeWindowID == wid)
                let isFocused = (tracked?.isFocused == true)
                let isHidden = !isActiveInPane
                    || tabStackHiddenWindowIDs.contains(wid)
                    || tabStackAppHiddenWindowIDs.contains(wid)
                    || tabStackMinimizedWindowIDs.contains(wid)
                    || tabStackParkedWindowIDs.contains(wid)
                    || tabStackCoveredBehindWindowIDs.contains(wid)
                let badge = notificationBadgeMonitor.badgeLabel(forBundleIdentifier: bundleID)

                return TabStackOverviewTabItem(
                    windowID: wid,
                    paneID: pane.id,
                    appName: appName,
                    title: title,
                    bundleIdentifier: bundleID,
                    pid: pid,
                    isActiveInPane: isActiveInPane,
                    isFocused: isFocused,
                    isHidden: isHidden,
                    notificationBadgeLabel: badge
                )
            }

            panes.append(
                TabStackOverviewPaneItem(
                    paneID: pane.id,
                    title: paneTitle,
                    normalizedRect: norm,
                    cgFrame: pane.frame,
                    appKitFrame: appKitFrame,
                    activeWindowID: pane.activeWindowID,
                    tabs: tabs,
                    tabBarPlacement: tabConfig.placement
                )
            )
        }

        let localizedPresetName = L10n.localizedPresetName(
            id: config.preset.id,
            fallbackName: config.preset.name,
            language: language
        )
        return (localizedPresetName, panes)
    }

    struct OnScreenFloatingWindowCandidate: Sendable, Equatable {
        let windowID: WindowID
        let pid: pid_t
        let ownerName: String
        let title: String
        let bundleIdentifier: String?
        let bounds: CGRect
    }

    nonisolated private static let overviewExcludedSystemBundleIDs: Set<String> = [
        "com.apple.dock",
        "com.apple.windowmanager",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.systemuiserver",
        "com.apple.wallpaper.agent",
        "com.apple.spotlight",
        "com.apple.loginwindow",
        "com.apple.screensaver.engine"
    ]

    nonisolated private static let overviewExcludedSystemOwnerNames: Set<String> = [
        "dock", "程序坞",
        "window server", "windowmanager", "窗口管理器",
        "wallpaper", "墙纸",
        "control center", "控制中心",
        "notification center", "通知中心",
        "spotlight", "聚焦",
        "systemuiserver", "loginwindow"
    ]

    nonisolated static func isFinderDesktopWindow(
        bundleIdentifier: String?,
        ownerName: String?,
        title: String,
        subrole: String?,
        frame: CGRect,
        monitorFrame: CGRect
    ) -> Bool {
        let normalizedBundle = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let normalizedOwner = ownerName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let isFinder = normalizedBundle == "com.apple.finder" || normalizedOwner == "finder" || normalizedOwner == "访达"
        guard isFinder else { return false }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let subrole, subrole != "AXStandardWindow", trimmedTitle.isEmpty {
            return true
        }
        return trimmedTitle.isEmpty
            && frame.width >= monitorFrame.width * 0.98
            && frame.height >= monitorFrame.height * 0.98
    }

    nonisolated static func filterOnScreenFloatingWindowInfos(
        _ windowInfoList: [[String: Any]],
        excludedWindowIDs: Set<WindowID>,
        selfPID: pid_t,
        targetMonitorKey: String,
        monitors: [MonitorSnapshot],
        bundleIdentifierLookup: (pid_t) -> String?,
        isEligibleActivationPolicy: (pid_t) -> Bool,
        isNativeFullscreen: (WindowID) -> Bool = { _ in false }
    ) -> [OnScreenFloatingWindowCandidate] {
        guard let targetMonitor = monitors.first(where: { $0.stableKey == targetMonitorKey }) else {
            return []
        }
        var results: [OnScreenFloatingWindowCandidate] = []
        var seen = excludedWindowIDs
        for info in windowInfoList {
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            guard layer == 0 else { continue }
            if let isOnScreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue, !isOnScreen {
                continue
            }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha >= 0.05 else { continue }
            guard let rawWID = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  rawWID != 0 else {
                continue
            }
            let wid = WindowID(rawWID)
            guard !seen.contains(wid), !isNativeFullscreen(wid) else { continue }
            guard let rawPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  rawPID > 0 else {
                continue
            }
            let pid = pid_t(rawPID)
            guard pid != selfPID, isEligibleActivationPolicy(pid) else { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width.isFinite, bounds.height.isFinite,
                  bounds.width >= 120, bounds.height >= 80 else {
                continue
            }
            let ownerName = (info[kCGWindowOwnerName as String] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (info[kCGWindowName as String] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let bundleID = bundleIdentifierLookup(pid)
            let normalizedBundle = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            if overviewExcludedSystemBundleIDs.contains(normalizedBundle)
                || WindowBehaviorRules.isHelperOrBackgroundBundleID(bundleID) {
                continue
            }
            if overviewExcludedSystemOwnerNames.contains(ownerName.lowercased()) {
                continue
            }
            guard !ownerName.isEmpty || !title.isEmpty || !normalizedBundle.isEmpty else {
                continue
            }
            if monitors.count > 1 {
                let bestMonitor = monitors.max { lhs, rhs in
                    let li = lhs.frame.intersection(bounds)
                    let ri = rhs.frame.intersection(bounds)
                    let la = li.isNull ? 0 : (li.width * li.height)
                    let ra = ri.isNull ? 0 : (ri.width * ri.height)
                    return la < ra
                }
                if let bestMonitor, bestMonitor.stableKey != targetMonitorKey {
                    continue
                }
            }
            if isFinderDesktopWindow(
                bundleIdentifier: bundleID,
                ownerName: ownerName,
                title: title,
                subrole: nil,
                frame: bounds,
                monitorFrame: targetMonitor.frame
            ) {
                continue
            }
            seen.insert(wid)
            results.append(
                OnScreenFloatingWindowCandidate(
                    windowID: wid,
                    pid: pid,
                    ownerName: ownerName,
                    title: title,
                    bundleIdentifier: bundleID,
                    bounds: bounds
                )
            )
        }
        return results
    }

    @MainActor
    func collectOverviewFloatingWindows(
        for stage: Stage,
        on monitor: MonitorSnapshot,
        monitors: [MonitorSnapshot],
        trackedByID: [WindowID: TrackedWindow],
        assignedPaneWindowIDs: Set<WindowID>
    ) -> [TabStackOverviewTabItem] {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let zRank: [WindowID: Int] = Dictionary(
            stage.zOrderWindowIDs.enumerated().map { ($0.element, $0.offset) },
            uniquingKeysWith: { _, latest in latest }
        )
        let runningApps = runningAppProvider.runningApplications()
        let runningPIDs = Set(runningApps.map(\.pid))
        let runningHiddenPIDs = Set(runningApps.filter(\.isHidden).map(\.pid))
        let onScreenWSList: [[String: Any]] = runtimeConfiguration.orderPanelsOnScreen
            ? ((CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? [])
            : []
        let onScreenWIDs = Set(
            onScreenWSList.compactMap { info -> WindowID? in
                guard let num = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                      num != 0 else {
                    return nil
                }
                return WindowID(num)
            }
        )
        var cachedAllWSList: [[String: Any]]?
        let stashedIDs = stashJournal.cachedStashedWindowIDs()

        let stageWindowSet = Set(stage.windows)
        var inactiveOnlyWindowIDs = Set<WindowID>()
        for otherStage in stageManager.stages where otherStage.id != stage.id {
            for wid in otherStage.windows where !stageWindowSet.contains(wid) {
                inactiveOnlyWindowIDs.insert(wid)
            }
        }

        var seenWIDs = assignedPaneWindowIDs
        var rawItems: [(index: Int, rank: Int, isFocused: Bool, item: TabStackOverviewTabItem)] = []
        var nextOrderIndex = 0

        // Source 1 & 2: Unassigned windows recorded on the active Stage (including non-resizable AXDialogs,
        // popup/excluded floating apps already placed on the stage, and hidden/on-screen records temporarily absent from AX).
        for wid in stage.windows where !seenWIDs.contains(wid) {
            let tracked = trackedByID[wid]
            let record = stage.windowRecords[wid]
            if let tracked {
                guard tracked.pid != selfPID,
                      tracked.bundleIdentifier?.lowercased() != "com.openstage.macos",
                      !tracked.isFullscreen,
                      !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: wid),
                      !WindowBehaviorRules.isExcludedSubrole(tracked.fingerprint.subrole),
                      !WindowBehaviorRules.isHelperOrBackgroundBundleID(tracked.bundleIdentifier),
                      !Self.isFinderDesktopWindow(
                          bundleIdentifier: tracked.bundleIdentifier,
                          ownerName: tracked.appName,
                          title: tracked.title,
                          subrole: tracked.fingerprint.subrole,
                          frame: tracked.frame,
                          monitorFrame: monitor.frame
                      ) else {
                    continue
                }
                if !tracked.isMinimized && (tracked.frame.width < 80 || tracked.frame.height < 60) {
                    continue
                }
                if monitors.count > 1,
                   let monKey = resolvedMonitor(for: tracked, in: monitors)?.stableKey,
                   monKey != monitor.stableKey {
                    continue
                }
            } else if let record {
                guard !record.isNativeFullScreen,
                      !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: wid) else {
                    continue
                }
                let isKnownHiddenOrStashed = stageManager.isWindowStashedOrHidden(wid)
                    || isWindowMinimizedByTabStack(wid)
                    || tabStackHiddenWindowIDs.contains(wid)
                let isLiveInWindowServer: Bool = {
                    guard runtimeConfiguration.orderPanelsOnScreen,
                          record.pid > 0,
                          runningPIDs.contains(record.pid) else {
                        return false
                    }
                    if onScreenWIDs.contains(wid) {
                        return true
                    }
                    guard runningHiddenPIDs.contains(record.pid) else {
                        return false
                    }
                    let allList = cachedAllWSList ?? {
                        let fetched = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
                        cachedAllWSList = fetched
                        return fetched
                    }()
                    return LiveWindowCloseVerifier.isWindowPresent(
                        windowID: wid,
                        pid: record.pid,
                        in: allList,
                        stashedWindowIDs: stashedIDs
                    )
                }()
                guard isKnownHiddenOrStashed || isLiveInWindowServer else {
                    continue
                }
                if monitors.count > 1,
                   let recKey = record.displayKey, !recKey.isEmpty,
                   recKey != monitor.stableKey {
                    continue
                }
            } else {
                continue
            }

            let bundleID = tracked?.bundleIdentifier ?? record?.bundleIdentifier
            let appName = firstNonEmpty(tracked?.appName, record?.appName, bundleID) ?? "App"
            let title = firstNonEmpty(tracked?.title, record?.title) ?? appName
            let pid = tracked?.pid ?? record?.pid ?? 0
            let isFocused = (tracked?.isFocused == true)
            let isHidden = (tracked?.isHiddenByApp == true)
                || (tracked?.isMinimized == true)
                || (tracked == nil && !onScreenWIDs.contains(wid))
            let badge = notificationBadgeMonitor.badgeLabel(forBundleIdentifier: bundleID)

            seenWIDs.insert(wid)
            rawItems.append((
                nextOrderIndex,
                zRank[wid] ?? -1,
                isFocused,
                TabStackOverviewTabItem(
                    windowID: wid,
                    paneID: TabStackOverviewDefaults.floatingPaneID,
                    appName: appName,
                    title: title,
                    bundleIdentifier: bundleID,
                    pid: pid,
                    isActiveInPane: !isHidden,
                    isFocused: isFocused,
                    isHidden: isHidden,
                    isFloating: true,
                    notificationBadgeLabel: badge
                )
            ))
            nextOrderIndex += 1
        }

        // Source 3: Live visible unassigned windows in `WindowTracker` not owned by any inactive Stage
        // (covers popup/stage-excluded floating apps and newly opened windows before async Stage ingestion).
        for tracked in windowTracker.windows {
            let wid = tracked.windowID
            guard !seenWIDs.contains(wid),
                  !inactiveOnlyWindowIDs.contains(wid),
                  tracked.pid != selfPID,
                  tracked.bundleIdentifier?.lowercased() != "com.openstage.macos",
                  !tracked.isFullscreen,
                  !tracked.isHiddenByApp,
                  !tracked.isMinimized,
                  !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: wid),
                  tracked.frame.width >= 100,
                  tracked.frame.height >= 70,
                  !WindowBehaviorRules.isExcludedSubrole(tracked.fingerprint.subrole),
                  !WindowBehaviorRules.isHelperOrBackgroundBundleID(tracked.bundleIdentifier),
                  !Self.isFinderDesktopWindow(
                      bundleIdentifier: tracked.bundleIdentifier,
                      ownerName: tracked.appName,
                      title: tracked.title,
                      subrole: tracked.fingerprint.subrole,
                      frame: tracked.frame,
                      monitorFrame: monitor.frame
                  ) else {
                continue
            }
            if monitors.count > 1,
               let monKey = resolvedMonitor(for: tracked, in: monitors)?.stableKey,
               monKey != monitor.stableKey {
                continue
            }
            let appName = firstNonEmpty(tracked.appName, tracked.bundleIdentifier) ?? "App"
            let title = firstNonEmpty(tracked.title) ?? appName
            let badge = notificationBadgeMonitor.badgeLabel(forBundleIdentifier: tracked.bundleIdentifier)
            seenWIDs.insert(wid)
            rawItems.append((
                nextOrderIndex,
                zRank[wid] ?? -1,
                tracked.isFocused,
                TabStackOverviewTabItem(
                    windowID: wid,
                    paneID: TabStackOverviewDefaults.floatingPaneID,
                    appName: appName,
                    title: title,
                    bundleIdentifier: tracked.bundleIdentifier,
                    pid: tracked.pid,
                    isActiveInPane: true,
                    isFocused: tracked.isFocused,
                    isHidden: false,
                    isFloating: true,
                    notificationBadgeLabel: badge
                )
            ))
            nextOrderIndex += 1
        }

        // Source 4 (live desktop only): On-screen layer-0 windows from WindowServer (catches apps in AX cooldown
        // and visible `.accessory` menu-bar utility windows) plus OpenStage's own non-panel standard windows (e.g. Settings).
        if runtimeConfiguration.orderPanelsOnScreen {
            let wsExcluded = seenWIDs.union(inactiveOnlyWindowIDs)
            let wsCandidates = Self.filterOnScreenFloatingWindowInfos(
                onScreenWSList,
                excludedWindowIDs: wsExcluded,
                selfPID: selfPID,
                targetMonitorKey: monitor.stableKey,
                monitors: monitors,
                bundleIdentifierLookup: { pid in
                    NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                },
                isEligibleActivationPolicy: { pid in
                    guard let app = NSRunningApplication(processIdentifier: pid),
                          !app.isTerminated,
                          !app.isHidden else {
                        return false
                    }
                    return app.activationPolicy == .regular || app.activationPolicy == .accessory
                },
                isNativeFullscreen: { wid in
                    nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: wid)
                }
            )
            for candidate in wsCandidates {
                let appName = firstNonEmpty(candidate.ownerName, candidate.bundleIdentifier) ?? "App"
                let title = firstNonEmpty(candidate.title) ?? appName
                let badge = notificationBadgeMonitor.badgeLabel(forBundleIdentifier: candidate.bundleIdentifier)
                let isFocused = (NSRunningApplication(processIdentifier: candidate.pid)?.isActive == true)
                seenWIDs.insert(candidate.windowID)
                rawItems.append((
                    nextOrderIndex,
                    -1,
                    isFocused,
                    TabStackOverviewTabItem(
                        windowID: candidate.windowID,
                        paneID: TabStackOverviewDefaults.floatingPaneID,
                        appName: appName,
                        title: title,
                        bundleIdentifier: candidate.bundleIdentifier,
                        pid: candidate.pid,
                        isActiveInPane: true,
                        isFocused: isFocused,
                        isHidden: false,
                        isFloating: true,
                        notificationBadgeLabel: badge
                    )
                ))
                nextOrderIndex += 1
            }

            let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitors)
            for ownWindow in NSApp?.windows ?? [] {
                guard !(ownWindow is NSPanel),
                      ownWindow.isVisible,
                      !ownWindow.isMiniaturized,
                      ownWindow.windowNumber > 0,
                      ownWindow.frame.width >= 200,
                      ownWindow.frame.height >= 160 else {
                    continue
                }
                let wid = WindowID(UInt32(ownWindow.windowNumber))
                guard !seenWIDs.contains(wid) else { continue }
                if monitors.count > 1 {
                    let cgBounds = CGRect(
                        x: ownWindow.frame.minX,
                        y: primaryHeight - ownWindow.frame.maxY,
                        width: ownWindow.frame.width,
                        height: ownWindow.frame.height
                    )
                    let bestMonitor = monitors.max { lhs, rhs in
                        let li = lhs.frame.intersection(cgBounds)
                        let ri = rhs.frame.intersection(cgBounds)
                        return (li.isNull ? 0 : li.width * li.height) < (ri.isNull ? 0 : ri.width * ri.height)
                    }
                    if let bestMonitor, bestMonitor.stableKey != monitor.stableKey {
                        continue
                    }
                }
                let title = firstNonEmpty(ownWindow.title) ?? "OpenStage"
                seenWIDs.insert(wid)
                rawItems.append((
                    nextOrderIndex,
                    -1,
                    ownWindow.isKeyWindow,
                    TabStackOverviewTabItem(
                        windowID: wid,
                        paneID: TabStackOverviewDefaults.floatingPaneID,
                        appName: title,
                        title: title,
                        bundleIdentifier: Bundle.main.bundleIdentifier ?? "com.openstage.macos",
                        pid: selfPID,
                        isActiveInPane: true,
                        isFocused: ownWindow.isKeyWindow,
                        isHidden: false,
                        isFloating: true,
                        notificationBadgeLabel: nil
                    )
                ))
                nextOrderIndex += 1
            }
        }

        rawItems.sort { lhs, rhs in
            if lhs.isFocused != rhs.isFocused { return lhs.isFocused && !rhs.isFocused }
            if lhs.rank != rhs.rank { return lhs.rank > rhs.rank }
            return lhs.index < rhs.index
        }
        return rawItems.map(\.item)
    }

    @MainActor
    private func resolvedFocusedOrMainMonitor() -> MonitorSnapshot? {
        let monitors = activeNonMirroredMonitors()
        guard !monitors.isEmpty else {
            return monitorManager.connectedMonitors().first(where: \.isMain)
                ?? monitorManager.connectedMonitors().first
        }
        if let fid = windowTracker.focusedWindowID,
           let focused = windowTracker.window(for: fid),
           let matched = resolvedMonitor(for: focused, in: monitors) {
            return matched
        }
        return monitors.first(where: \.isMain) ?? monitors.first
    }

    private func firstNonEmpty(_ candidates: String?...) -> String? {
        for candidate in candidates {
            guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else {
                continue
            }
            return trimmed
        }
        return nil
    }

    internal func shouldPostSyntheticEscapeForMissionControlExit() -> Bool {
        _ = desktopExposureMonitor.evaluateNow()
        return desktopExposureMonitor.activeState == .missionControl
    }

    private func postSyntheticEscapeKeyPress() {
        // Real-time Dock exposure verification: never inject a physical Escape key press
        // into the frontmost app if Mission Control has already exited in the polling window.
        guard shouldPostSyntheticEscapeForMissionControlExit() else {
            return
        }
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: false) else {
            return
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}
