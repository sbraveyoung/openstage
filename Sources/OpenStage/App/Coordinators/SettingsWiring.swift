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

/// Domain coordinator wiring Settings, Onboarding, MenuBar, and live store callbacks (P3-5).
extension AppContainer {
    // MARK: - Private Setup & Wiring Helpers

    func loadPersistedStoresFailSoft() {
        do { try monitorNicknameStore.load() } catch {
            OpenStageLog.display.warning("MonitorNicknameStore load failed: \(error.localizedDescription)")
        }
        do { try displaySpacingConfig.load() } catch {
            OpenStageLog.display.warning("DisplaySpacingConfiguration load failed: \(error.localizedDescription)")
        }
        do { _ = try tabbedPresetStore.load() } catch {
            OpenStageLog.layout.warning("TabbedLayoutPresetStore load failed: \(error.localizedDescription)")
        }
        do { _ = try snapWheelConfigStore.load() } catch {
            OpenStageLog.ui.warning("SnapWheelConfigStore load failed: \(error.localizedDescription)")
        }
        do { _ = try appRoutingRuleStore.load() } catch {
            OpenStageLog.app.warning("AppRoutingRuleStore load failed: \(error.localizedDescription)")
        }
        appRoutingRuleStore.syncBehaviorRules(windowBehaviorRules)
        do { _ = try userActionLibrary.load() } catch {
            OpenStageLog.actions.warning("UserActionLibrary load failed: \(error.localizedDescription)")
        }
        do { _ = try aiPromptLibrary.load() } catch {
            OpenStageLog.ai.warning("AIPromptLibrary load failed: \(error.localizedDescription)")
        }
        do { _ = try savedSetupLibrary.loadAll() } catch {
            OpenStageLog.continuity.warning("SavedSetupLibrary load failed: \(error.localizedDescription)")
        }
        do { try knownDisplayHistoryStore.load() } catch {
            OpenStageLog.display.warning("KnownDisplayHistoryStore load failed: \(error.localizedDescription)")
        }
    }

    func installPermissionRecoveryHooksIfNeeded() {
        guard !permissionHooksInstalled else { return }
        permissionHooksInstalled = true

        let handleAccessibilityAvailable: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.accessibilityPermissionFlowController.dismiss()
            self.notificationBadgeMonitor.refreshNow()
            guard self.isStarted else { return }
            if self.runtimeConfiguration.enableLiveInputHooks {
                self.startHotkeyRouterFailSoft()
                self.syncTrackpadGestureMonitorState()
            }
            Task { @MainActor [weak self] in
                await self?.windowTracker.waitForPendingRecovery()
                guard let self, self.isStarted, self.shouldAutoRetileAnyActiveMonitor() else { return }
                self.lastRetileStructureSignature = nil
                self.scheduleAutoRetile(delayMilliseconds: 150)
            }
        }

        let previousInitiallyGranted = permissionsManager.onAccessibilityInitiallyGranted
        permissionsManager.onAccessibilityInitiallyGranted = {
            previousInitiallyGranted?()
            handleAccessibilityAvailable()
        }

        let previousLost = permissionsManager.onAccessibilityLost
        permissionsManager.onAccessibilityLost = { [weak self] in
            previousLost?()
            guard let self else { return }
            self.hotkeyRouter.stop()
            self.rawTrackpadGestureMonitor.stop()
            self.systemTrackpadGestureMonitor.stop()
            self.tileAnimator.cancelAll()
            self.autoRetileTask?.cancel()
            self.autoRetileTask = nil
            self.lastRetileStructureSignature = nil
            self.presetPaneTabOverlayController.dismiss()
            self.tabStackOverviewController.dismiss()
            self.bspResizeOverlayController.dismiss()
            self.bspResizeGhostOverlayController.dismiss()
            self.nativeTabGroupStripOverlayController.dismiss()
        }

        let previousRecovered = permissionsManager.onAccessibilityRecovered
        permissionsManager.onAccessibilityRecovered = {
            previousRecovered?()
            handleAccessibilityAvailable()
        }
    }

    func syncTrackpadGestureMonitorState() {
        let isAXLostAwaitingRecovery: Bool
        if case .lostAwaitingRecovery = permissionsManager.accessibilityRecoveryState {
            isAXLostAwaitingRecovery = true
        } else {
            isAXLostAwaitingRecovery = false
        }
        if preferencesStore.trackpadGesturesEnabled,
           runtimeConfiguration.enableLiveInputHooks,
           !isAXLostAwaitingRecovery {
            do {
                try rawTrackpadGestureMonitor.start()
                systemTrackpadGestureMonitor.stop()
            } catch {
                OpenStageLog.input.warning("Raw trackpad gesture monitor unavailable; starting AppKit fallback: \(error.localizedDescription)")
                systemTrackpadGestureMonitor.start()
            }
        } else {
            rawTrackpadGestureMonitor.stop()
            systemTrackpadGestureMonitor.stop()
        }
    }

    func startHotkeyRouterFailSoft() {
        let canUseEventTap = permissionsManager.snapshot.accessibility == .granted
        do {
            try hotkeyRouter.start(
                enableEventTap: canUseEventTap,
                interceptSwitcherHotKeys: canUseEventTap && preferencesStore.switcherInterceptionEnabled
            )
        } catch {
            OpenStageLog.input.warning("EventTap start failed (\(error.localizedDescription)); falling back to Carbon-only hotkeys.")
            try? hotkeyRouter.start(enableEventTap: false, interceptSwitcherHotKeys: false)
        }
    }

    func wireCallbacks(settingsCallbacks: SettingsCallbacks, onboardingVM: OnboardingViewModel) {
        menuBarManager.onToggleStagesBar = { [weak self] in
            self?.pruneDeadStageWindows()
            self?.stagesBarController.toggle()
        }
        menuBarManager.onOpenTabStackOverview = { [weak self] in
            self?.pruneDeadStageWindows()
            self?.presentTabStackOverview(
                openedByMissionControl: self?.desktopExposureMonitor.activeState == .missionControl
            )
        }
        menuBarManager.onOpenSwitcher = { [weak self] in
            self?.pruneDeadStageWindows()
            _ = self?.switcherController.show(scope: .allWindows, interactive: true)
        }
        menuBarManager.onOpenSnapWheel = { [weak self] in
            _ = self?.snapWheelController.toggle()
        }
        menuBarManager.onOpenAIStaging = { [weak self] in
            _ = self?.aiStagingPanelController.show()
        }
        switcherController.onRequestScreenRecordingPermission = { [weak self] in
            guard let self else { return }
            _ = self.permissionsManager.requestScreenRecording()
            self.permissionsManager.openSystemSettings(for: .screenRecording)
        }
        switcherController.browserTabsLoader = { bundleIdentifier in
            guard let browser = SupportedBrowser.match(bundleIdentifier: bundleIdentifier) else {
                return .unsupported
            }
            if browser.dialect == .gecko {
                return .unsupported
            }
            let scripting = BrowserTabScripting()
            let captured = await scripting.captureRunningBrowserTabs(bundleIdentifiers: [bundleIdentifier])
            if captured.deniedBundleIDs.contains(where: { $0.caseInsensitiveCompare(bundleIdentifier) == .orderedSame }) {
                return .permissionDenied
            }
            let browserDisplay = await WorkspaceRestoreHUDController.browserDisplayName(forBundleID: bundleIdentifier)
            let items = captured.tabsByBrowser.flatMap(\.tabs).map { entry in
                SwitcherBrowserTabItem(
                    id: entry.id,
                    browserName: browserDisplay,
                    bundleIdentifier: entry.bundleIdentifier,
                    windowIndex: entry.windowIndex,
                    tabIndex: entry.tabIndex,
                    title: entry.title,
                    urlString: entry.urlString,
                    isActive: entry.isActive
                )
            }
            return .loaded(items)
        }
        switcherController.onActivateBrowserTab = { tab in
            let scripting = BrowserTabScripting()
            return await scripting.activateTab(
                bundleIdentifier: tab.bundleIdentifier,
                windowIndex: tab.windowIndex,
                tabIndex: tab.tabIndex,
                tabURL: tab.urlString
            )
        }
        switcherController.onOpenAutomationSettings = { [weak self] in
            self?.switcherController.dismiss()
            self?.permissionsManager.openSystemSettings(for: .automation)
        }
        menuBarManager.onOpenSettings = { [weak self] in
            _ = self?.settingsWindowController.show(panel: nil)
        }
        menuBarManager.onOpenWindowBehavior = { [weak self] windowID in
            self?.presentWindowBehaviorPopover(for: windowID, anchorPoint: nil, monitor: nil)
        }
        menuBarManager.onOpenWindowStagesPicker = { [weak self] windowID in
            self?.presentWindowStagesPicker(for: windowID, anchorAppKitPoint: nil)
        }
        menuBarManager.onRescueWindows = { [weak self] in
            _ = self?.rescueAllWindows()
        }
        menuBarManager.onRevealDiagnosticLog = { [weak self] in
            self?.revealDiagnosticLog()
        }
        menuBarManager.onRestart = { [weak self] in
            self?.restartApplication()
        }
        menuBarManager.onQuit = { [weak self] in
            guard let self else {
                NSApp?.terminate(nil)
                return
            }
            if self.dailyRhythmManager.shouldInterceptQuit() {
                self.presentDailyRhythmQuitGuardUI()
                return
            }
            NSApp?.terminate(nil)
        }
        menuBarManager.onOpenDailyRhythmSettings = { [weak self] in
            _ = self?.settingsWindowController.show(panel: .dailyRhythm)
        }
        menuBarManager.onOpenDailyRhythmWindDown = { [weak self] in
            self?.presentDailyRhythmWindDownUI()
        }
        menuBarManager.onOpenDailyRhythmEmergencyPass = { [weak self] in
            self?.presentDailyRhythmEmergencyPassUI()
        }
        singleWindowRemoteManager.onStatusChanged = { [weak self] status in
            guard let self else { return }
            let isLive = (status.phase == .streaming || status.phase == .viewOnly)
            self.menuBarManager.remoteWindowActiveAppName = isLive ? status.activeAppName : nil
        }
        menuBarManager.onOpenRemoteWindowSettings = { [weak self] in
            _ = self?.settingsWindowController.show(panel: .dailyRhythm)
        }
        menuBarManager.onDisconnectRemoteWindow = { [weak self] in
            guard let self else { return }
            self.menuBarManager.remoteWindowActiveAppName = nil
            Task { @MainActor [weak self] in
                await self?.singleWindowRemoteManager.disconnectAndRevoke()
            }
        }
        dailyRhythmManager.onPresentationStateChanged = { [weak self] in
            self?.syncDailyRhythmPresentation()
        }
        dailyRhythmManager.onRequestQuitGuardUI = { [weak self] in
            self?.presentDailyRhythmQuitGuardUI()
        }
        dailyRhythmOverlayController.onSubmitBrainDump = { [weak self] text in
            try? self?.dailyRhythmManager.appendNightBrainDump(text)
        }
        dailyRhythmOverlayController.onConfirmEmergencyPass = { [weak self] elapsed, typed, expected, reason, kind in
            guard let self else { return .noActiveBlock }
            return (try? self.dailyRhythmManager.confirmEmergencyPass(
                elapsedSeconds: elapsed,
                typedPhrase: typed,
                expectedPhrase: expected,
                reason: reason,
                kind: kind
            )) ?? .noActiveBlock
        }
        dailyRhythmOverlayController.onOpenSafeRecovery = { [weak self] in
            Task { @MainActor [weak self] in
                self?.smartContextTriggerCoordinator.performSafeRecovery()
                self?.extensionsCoordinator.performSafeRecovery()
                await self?.dailyRhythmManager.performSafeRecovery()
                await self?.singleWindowRemoteManager.performSafeRecovery()
                self?.displayControlCoordinator.performSafeRecovery()
                self?.focusIntelligenceCoordinator.performSafeRecovery()
            }
        }
        dailyRhythmOverlayController.onDismissEarly = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.dailyRhythmManager.dismissActiveBlockEarly()
            }
        }
        dailyRhythmOverlayController.onSnooze = { [weak self] minutes in
            Task { @MainActor [weak self] in
                await self?.dailyRhythmManager.snoozeActiveBlock(minutes: minutes)
            }
        }
        dailyRhythmOverlayController.onCloseDryRunPreview = { [weak self] in
            self?.dailyRhythmManager.closeAllPreviews()
        }
        dailyRhythmOverlayController.onPreviewPassModalDismissed = { [weak self] in
            self?.dailyRhythmManager.downgradePreviewPassModalToSleepCurtain()
        }
        dailyRhythmOverlayController.onUserInteraction = { [weak self] in
            self?.dailyRhythmManager.notifyCurtainUserInteraction()
        }
        dailyRhythmOverlayController.onPassModalVisibilityChanged = { [weak self] isOpen in
            self?.dailyRhythmManager.setCurtainPassModalOpen(isOpen)
        }
        dailyRhythmManager.onForceReCoverCurtain = { [weak self] in
            guard let self else { return }
            self.syncDailyRhythmPresentation()
            let frames = self.monitorManager.connectedMonitors().map(\.frame)
            self.dailyRhythmOverlayController.reAssertOverlayWindows(
                displayFrames: frames.isEmpty ? NSScreen.screens.map(\.frame) : frames
            )
        }
        dailyRhythmOverlayController.onCompleteExerciseSnack = { [weak self] snack in
            try? self?.dailyRhythmManager.completeExerciseSnack(snack)
        }
        dailyRhythmOverlayController.onShuffleExerciseSnack = { [weak self] in
            self?.dailyRhythmManager.shuffleExerciseSnack()
        }
        windDownCardController.onSaveNote = { [weak self] stopped, step, win, stray, phoneParked, lampDimmed in
            try? self?.dailyRhythmManager.saveShutdownNote(
                stoppedAt: stopped,
                tomorrowFirstStep: step,
                todayOneWin: win,
                strayThoughts: stray,
                phoneParkedConfirmed: phoneParked,
                manualLampDimmedConfirmed: lampDimmed
            )
        }
        windDownCardController.onDismissedByUser = { [weak self] in
            self?.dailyRhythmManager.dismissWindDownCardForCurrentCycle()
        }
        morningHandoffController.onDismissNote = { [weak self] in
            try? self?.dailyRhythmManager.dismissMorningShutdownNote()
        }
        morningHandoffController.onSubmitCheckIn = { [weak self] onset, energy, phoneFree, priority, sunlight, hydration in
            try? self?.dailyRhythmManager.submitMorningCheckIn(
                sleepOnsetEase: onset,
                morningEnergy: energy,
                phoneFreeInBed: phoneFree,
                todayTopPriority: priority,
                morningSunlightDone: sunlight,
                morningHydrationDone: hydration
            )
        }
        morningHandoffController.onDismissCheckIn = { [weak self] in
            self?.dailyRhythmManager.dismissMorningCheckIn()
        }
        morningHandoffController.onDismissNudge = { [weak self] in
            self?.dailyRhythmManager.dismissActiveCircadianNudge()
        }
        morningHandoffController.onRevealJournals = { [weak self] in
            guard let self else { return }
            NSWorkspace.shared.activateFileViewerSelecting([self.paths.dailyRhythmDirectory])
        }
        morningHandoffController.onDismissEarly = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.dailyRhythmManager.dismissActiveBlockEarly()
            }
        }
        morningHandoffController.onSnooze = { [weak self] minutes in
            Task { @MainActor [weak self] in
                await self?.dailyRhythmManager.snoozeActiveBlock(minutes: minutes)
            }
        }
        morningHandoffController.onClosePreview = { [weak self] in
            self?.dailyRhythmManager.closeAllPreviews()
        }
        morningHandoffController.onDismissUpcomingBreak = { [weak self] in
            self?.dailyRhythmManager.dismissWindDownCardForCurrentCycle()
        }
        morningHandoffController.onDismissDeepWorkBreak = { [weak self] in
            self?.dailyRhythmManager.dismissDeepWorkCompletionPrompt()
        }
        morningHandoffController.onCompleteExerciseSnack = { [weak self] snack in
            try? self?.dailyRhythmManager.completeExerciseSnack(snack)
        }
        morningHandoffController.onShuffleExerciseSnack = { [weak self] in
            self?.dailyRhythmManager.shuffleExerciseSnack()
        }
        focusIntelligenceCoordinator.wire(to: self)
        smartContextTriggerCoordinator.wire(to: self)
        extensionsCoordinator.wire(to: self)
        menuBarManager.onToggleDeepWorkShield = { [weak self] in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.dailyRhythmManager.isDeepWorkActive {
                    await self.dailyRhythmManager.stopDeepWorkShield(completedNaturally: false)
                } else {
                    let activeID = self.stageManager.activeStageID?.rawValue
                    let shielded = self.dailyRhythmManager.configuration.deepWorkDefaults.shieldedStageIDs.isEmpty
                        ? self.stageManager.stages.filter { $0.id.rawValue != activeID }.map(\.id.rawValue)
                        : self.dailyRhythmManager.configuration.deepWorkDefaults.shieldedStageIDs
                    let duration = self.dailyRhythmManager.configuration.deepWorkDefaults.defaultDurationMinutes
                    await self.dailyRhythmManager.startDeepWorkShield(
                        durationMinutes: duration,
                        shieldedStageIDs: shielded
                    )
                }
            }
        }
        menuBarManager.onCheckForUpdates = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let result = await self.releaseUpdateCoordinator.checkForUpdates(trigger: .manual)
                if case .updateAvailable = result {
                    return
                }
                if self.runtimeConfiguration.orderPanelsOnScreen {
                    _ = self.settingsWindowController.show(panel: .updateSupport)
                }
            }
        }
        menuBarManager.onOpenAvailableUpdate = { [weak self] candidate in
            guard let self else { return }
            self.updateReminderController.present(
                candidate: candidate,
                language: self.preferencesStore.languageOverride
            )
        }

        let previousSettingsOnLanguageChanged = settingsViewModel.onLanguageChanged
        settingsViewModel.onLanguageChanged = { [weak self] language in
            previousSettingsOnLanguageChanged?(language)
            guard let self else { return }
            self.syncPresetTabOverlayAppearance()
            self.tabStackOverviewController.viewModel.language = language
            self.nativeTabGroupStripOverlayController.language = language
            self.refreshNativeTabGroupStrips()
            self.stagesBarController.rebuildCards()
            self.updateReminderController.refreshLanguage(language)
            self.syncDailyRhythmPresentation()
            self.menuBarManager.refresh()
        }
        let previousOnboardingOnLanguageChanged = onboardingVM.onLanguageChanged
        onboardingVM.onLanguageChanged = { [weak self] language in
            previousOnboardingOnLanguageChanged?(language)
            guard let self else { return }
            self.syncPresetTabOverlayAppearance()
            self.tabStackOverviewController.viewModel.language = language
            self.nativeTabGroupStripOverlayController.language = language
            self.refreshNativeTabGroupStrips()
            self.stagesBarController.rebuildCards()
            self.updateReminderController.refreshLanguage(language)
            self.menuBarManager.refresh()
        }

        onboardingVM.onStagesBarEdgeChanged = { [weak self] edge in
            guard let self else { return }
            var config = self.stagesBarController.configuration
            config.edge = edge
            self.stagesBarController.configuration = config
        }
        onboardingVM.onCompleted = { [weak self] in
            self?.settingsViewModel.syncFromLiveStores()
        }

        settingsCallbacks.onOpenOnboarding = { [weak self] in
            _ = self?.onboardingWindowController.show()
        }
        settingsCallbacks.onShowSnapWheelPreview = { [weak self] in
            _ = self?.snapWheelController.show()
        }
        settingsCallbacks.onShowSwitcherPreview = { [weak self] in
            guard let self else { return }
            let presentPreview: @MainActor () -> Void = { [weak self] in
                guard let self else { return }
                let scope: SwitcherScope
                if self.preferencesStore.switcherDefaultScope == .activeApp {
                    let focused = self.windowTracker.focusedWindowID.flatMap { self.windowTracker.window(for: $0) }
                        ?? self.windowTracker.windows.first(where: \.isFocused)
                        ?? self.windowTracker.windows.first
                    scope = .appWindows(
                        bundleIdentifier: focused?.bundleIdentifier,
                        pid: focused?.pid
                    )
                } else {
                    scope = .allWindows
                }
                _ = self.switcherController.show(scope: scope, interactive: true)
            }
            self.pruneDeadStageWindows()
            if self.runtimeConfiguration.orderPanelsOnScreen && self.windowTracker.windows.isEmpty {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.ensureLiveDesktopWindowsTracked()
                    presentPreview()
                }
            } else {
                presentPreview()
            }
        }
        settingsCallbacks.onShowAIStagingPanel = { [weak self] in
            _ = self?.aiStagingPanelController.show()
        }
        onboardingVM.onTryStagesBar = { [weak self] in
            self?.pruneDeadStageWindows()
            _ = self?.stagesBarController.show()
        }
        onboardingVM.onTrySnapWheel = { [weak self] in
            _ = self?.snapWheelController.show()
        }
        onboardingVM.onTrySwitcher = {
            settingsCallbacks.onShowSwitcherPreview?()
        }
        settingsCallbacks.onIdentifyDisplays = { [weak self] in
            self?.displayIdentifyOverlayController.show()
        }
        wireDisplayControlCallbacks()
        settingsCallbacks.onMenuBarVisibilityChanged = { [weak self] visible in
            self?.menuBarManager.statusItem.isVisible = visible
        }
        settingsCallbacks.onMenuBarConfigurationChanged = { [weak self] config in
            self?.menuBarManager.displayConfiguration = config
        }
        settingsCallbacks.onAIEndpointRegionChanged = { [weak self] region in
            self?.aiStagingPanelController.viewModel.endpointRegion = region
        }
        settingsCallbacks.onStagesBarConfigurationChanged = { [weak self] config in
            self?.stagesBarController.configuration = config
        }
        settingsCallbacks.onStagesBarPreviewStyleChanged = { [weak self] _ in
            // Option B: keep unified horizontal height regardless of legacy previewStyle preference.
            self?.stagesBarController.setPreviewStyle(.thumbnails)
        }
        settingsCallbacks.onStagesBarFlashOnSwitchChanged = { [weak self] enabled in
            if !enabled {
                self?.resources.setStagesBarFlashTask(nil)
            }
        }
        settingsCallbacks.onStageWindowHideStrategyChanged = { [weak self] strategy in
            self?.liveWindowVisibilityController.setPreferEdgeParkOverAppHide(strategy == .edgePark)
        }
        settingsCallbacks.onStageSwitchTransitionCurtainChanged = { [weak self] enabled in
            if !enabled {
                self?.stageTransitionCurtainController.dismissImmediately()
            }
        }
        settingsCallbacks.onTabStackOverviewPreferencesChanged = { [weak self] in
            guard let self else { return }
            self.tabStackOverviewController.setPreferThumbnails(
                self.preferencesStore.tabStackOverviewPreferThumbnails
            )
            if self.tabStackOverviewController.isShowing {
                let snapshots = self.buildTabStackOverviewSnapshots()
                self.tabStackOverviewController.show(
                    snapshots: snapshots,
                    preferredDisplayKey: self.tabStackOverviewController.viewModel.selectedDisplayKey,
                    preferThumbnails: self.preferencesStore.tabStackOverviewPreferThumbnails,
                    openedByMissionControl: self.tabStackOverviewController.openedByMissionControl
                )
            }
        }
        settingsCallbacks.onTabStackOverviewHotkeyChanged = { [weak self] combo in
            self?.hotkeyRouter.syncTabStackOverviewHotkey(combo)
        }
        settingsCallbacks.onOpenTabStackOverview = { [weak self] in
            self?.pruneDeadStageWindows()
            self?.presentTabStackOverview(
                openedByMissionControl: self?.desktopExposureMonitor.activeState == .missionControl
            )
        }

        hotkeyRouter.setTabStackOverviewHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.toggleTabStackOverview()
            }
        }
        hotkeyRouter.syncTabStackOverviewHotkey(preferencesStore.tabStackOverviewHotkey)

        tabStackOverviewController.onSelectWindow = { [weak self] windowID, paneID, stageID, displayKey, wasMissionControl in
            Task { @MainActor [weak self] in
                await self?.selectWindowFromTabStackOverview(
                    windowID: windowID,
                    paneID: paneID,
                    stageID: stageID,
                    displayKey: displayKey,
                    wasMissionControlActive: wasMissionControl
                )
            }
        }
        tabStackOverviewController.onDockFloatingWindow = { [weak self] windowID, targetPaneID, insertionIndex, stageID, displayKey, wasMissionControl in
            guard let self else { return }
            let previousTask = self.overviewFloatingDockTask
            self.overviewFloatingDockTask = Task { @MainActor [weak self] in
                await previousTask?.value
                guard let self, !Task.isCancelled, !self.isShutDown else { return }
                await self.dockFloatingWindowsFromTabStackOverview(
                    windowIDs: [windowID],
                    targetPaneID: targetPaneID,
                    insertionIndex: insertionIndex,
                    stageID: stageID,
                    displayKey: displayKey,
                    wasMissionControlActive: wasMissionControl
                )
            }
        }
        tabStackOverviewController.onDockFloatingWindows = { [weak self] windowIDs, targetPaneID, insertionIndex, stageID, displayKey, wasMissionControl in
            guard let self else { return }
            let previousTask = self.overviewFloatingDockTask
            self.overviewFloatingDockTask = Task { @MainActor [weak self] in
                await previousTask?.value
                guard let self, !Task.isCancelled, !self.isShutDown else { return }
                await self.dockFloatingWindowsFromTabStackOverview(
                    windowIDs: windowIDs,
                    targetPaneID: targetPaneID,
                    insertionIndex: insertionIndex,
                    stageID: stageID,
                    displayKey: displayKey,
                    wasMissionControlActive: wasMissionControl
                )
            }
        }
        tabStackOverviewController.onTogglePreferThumbnails = { [weak self] prefer in
            self?.preferencesStore.tabStackOverviewPreferThumbnails = prefer
            self?.settingsViewModel.syncFromLiveStores()
        }
        tabStackOverviewController.onRequestScreenRecordingPermission = { [weak self] in
            guard let self else { return }
            self.dismissTabStackOverview(exitMissionControlIfNeeded: false)
            _ = self.permissionsManager.requestScreenRecording()
            self.permissionsManager.openSystemSettings(for: .screenRecording)
        }
        tabStackOverviewController.onSwitchCurrentStageToTabStack = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.applyActiveStageMode(.tabbedLayout)
                self.presentTabStackOverview(
                    openedByMissionControl: self.desktopExposureMonitor.activeState == .missionControl
                )
            }
        }
        tabStackOverviewController.onDismissRequested = { [weak self] exitMissionControl in
            self?.dismissTabStackOverview(exitMissionControlIfNeeded: exitMissionControl)
        }
        settingsCallbacks.onSwitcherPreferencesChanged = { [weak self] in
            guard let self else { return }
            self.switcherController.preferActiveAppDefaultScope = (self.preferencesStore.switcherDefaultScope == .activeApp)
            self.switcherController.keepOpenAfterRelease = self.preferencesStore.switcherKeepOpenAfterRelease
            self.switcherController.setLayoutMode(self.preferencesStore.switcherLayoutMode)
            self.switcherController.setGroupingMode(self.preferencesStore.switcherGroupingMode)
            self.switcherController.setSortOrder(self.preferencesStore.switcherSortOrder)
            self.switcherController.setGridColumns(self.preferencesStore.switcherGridColumns)
            self.switcherController.setIncludeMinimizedWindows(self.preferencesStore.switcherIncludeMinimized)
            self.switcherController.setCurrentDisplayOnly(self.preferencesStore.switcherCurrentDisplayOnly)
            self.switcherController.setVisibleSpacesOnly(self.preferencesStore.switcherVisibleSpacesOnly)
            self.switcherController.setBackgroundTint(self.preferencesStore.switcherBackgroundTint)
            self.switcherController.setEnableLiveThumbnails(self.preferencesStore.switcherEnableLiveThumbnails)
            if !self.preferencesStore.switcherEnableLiveThumbnails {
                self.resources.setThumbnailPrewarmTask(nil)
            }
            let canInterceptSwitcher = self.preferencesStore.switcherInterceptionEnabled
                && self.permissionsManager.snapshot.accessibility == .granted
                && (!self.hotkeyRouter.isStarted || self.eventTapManager.isRunning)
            self.hotkeyRouter.setSwitcherInterceptionEnabled(canInterceptSwitcher)
            self.settingsViewModel.syncFromLiveStores()
        }
        settingsCallbacks.onTilingPreferencesChanged = { [weak self] in
            guard let self else { return }
            self.syncTilingAndSpringPreferences()
            if self.shouldAutoRetileAnyActiveMonitor() {
                Task { @MainActor [weak self] in
                    await self?.retileActiveStage()
                }
            } else {
                Task { @MainActor [weak self] in
                    await self?.cleanupNativeTilingAndRestoreFrames()
                }
            }
        }
        settingsCallbacks.onBentoCanvasBoundsChanged = { [weak self] presetID in
            guard let self else { return }
            let defaultFallbackID = self.tabbedPresetStore.allPresets().first?.id
            for stage in self.stageManager.stages {
                let effectiveAssignedID = self.tabbedPresetStore.assignedPresetID(for: stage.id) ?? defaultFallbackID
                if effectiveAssignedID == presetID {
                    for key in Array(self.canvasBoundsOverrideByStageDisplay.keys) where key.stageID == stage.id {
                        self.canvasBoundsOverrideByStageDisplay.removeValue(forKey: key)
                    }
                }
            }
        }
        settingsCallbacks.onAssignBentoPresetRequested = { [weak self] presetID in
            self?.requestPresetAssignmentFromSettings(presetID: presetID, targetMode: nil)
        }
        settingsCallbacks.onAssignBentoPresetWithModeRequested = { [weak self] presetID, targetMode in
            self?.requestPresetAssignmentFromSettings(presetID: presetID, targetMode: targetMode)
        }
        settingsCallbacks.onBentoPresetHotkeysChanged = { [weak self] in
            self?.syncBentoPresetHotkeys()
        }
        settingsCallbacks.onSavedWorkspaceHotkeysChanged = { [weak self] in
            self?.syncSavedWorkspaceHotkeys()
        }
        settingsCallbacks.onRestoreWorkspaceRequested = { [weak self] setupID in
            await self?.restoreSavedWorkspace(id: setupID)
        }
        settingsCallbacks.onCaptureWorkspaceRequested = { [weak self] name in
            await self?.captureSavedWorkspace(name: name)
        }
        settingsCallbacks.onDisplaySpacingChanged = { [weak self] _ in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.syncDisplaySpacingRetile()
            }
        }
        settingsCallbacks.onOpenAutomationSettings = { [weak self] in
            self?.permissionsManager.openSystemSettings(for: .automation)
        }
        hotkeyRouter.setSavedWorkspaceHandler { [weak self] setupID in
            Task { @MainActor [weak self] in
                _ = await self?.restoreSavedWorkspace(id: setupID)
            }
        }
        let enableLiveHooks = runtimeConfiguration.enableLiveInputHooks
        let orderPanelsOnScreen = runtimeConfiguration.orderPanelsOnScreen
        let permissionChecker = permissionsManager.checker
        if orderPanelsOnScreen || enableLiveHooks {
            InProcessTextInputTracker.shared.installIfNeeded()
        }
        hotkeyRouter.setSingleKeyTextInputSuppressionCheck {
            if InProcessTextInputTracker.shared.isTextInputOrIMEActive() {
                return true
            }
            guard enableLiveHooks,
                  orderPanelsOnScreen,
                  permissionChecker.checkAccessibility(prompt: false) else {
                return false
            }
            // Lock-free cache read updated asynchronously by AppAXThread on
            // kAXFocusedUIElementChangedNotification / kAXApplicationActivatedNotification.
            // Zero cross-process AX IPC on EventTapThread.
            return FocusedElementRoleCache.shared.isFocusedElementTextInput()
        }
        workspaceRestoreHUDController.onUndo = { [weak self] in
            await self?.undoLastSavedWorkspaceRestore()
        }
        workspaceRestoreHUDController.onOpenAutomationSettings = { [weak self] in
            self?.permissionsManager.openSystemSettings(for: .automation)
        }
        workspaceRestoreHUDController.onRetryBrowserTabs = { [weak self] bundleIDs in
            await self?.retryLastWorkspaceBrowserTabs(bundleIDs: bundleIDs) ?? []
        }
        disconnectedDisplayReminderController.onForgetDisplay = { [weak self] displayKey in
            guard let self else { return }
            self.settingsViewModel.forgetDisconnectedDisplay(displayKey: displayKey)
            self.present7DayDisconnectedReminderIfNeeded()
        }
        disconnectedDisplayReminderController.onOpenDisplaysSettings = { [weak self] in
            _ = self?.settingsWindowController.show(panel: .monitors)
        }
        disconnectedDisplayReminderController.onKeep = { [weak self] displayKeys in
            self?.settingsViewModel.keepDisconnectedDisplayReminder(displayKeys: displayKeys)
        }
        settingsCallbacks.onDisplayModeOverrideChanged = { [weak self] displayKey, _ in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handleDisplayModeOverrideChanged(displayKey: displayKey)
            }
        }
        settingsCallbacks.onWindowBehaviorRulesChanged = { [weak self] in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.reconcileAfterWindowBehaviorRuleChange()
            }
        }
        settingsCallbacks.onExcludedAppsChanged = { [weak self] in
            self?.syncExcludedDiagnosticLogTitles()
        }
        windowBehaviorPopoverController.onApplySessionBehavior = { [weak self] windowID, mode in
            guard let self else { return }
            let beforeDecision = self.windowBehaviorDecision(for: windowID)
            self.windowBehaviorRules.setWindowBehaviorOverride(mode, for: windowID)
            self.settingsViewModel.syncFromLiveStores()
            Task { @MainActor [weak self] in
                await self?.applyWindowBehaviorTransition(for: windowID, beforeDecision: beforeDecision)
            }
        }
        windowBehaviorPopoverController.onSavePersistentRule = { [weak self] rule, targetWindowID in
            guard let self else { return }
            let beforeDecision = targetWindowID.flatMap { self.windowBehaviorDecision(for: $0) }
            try? self.appRoutingRuleStore.upsertWindowBehaviorRule(rule)
            if let targetWindowID {
                self.windowBehaviorRules.setWindowBehaviorOverride(.automatic, for: targetWindowID)
            }
            self.appRoutingRuleStore.syncBehaviorRules(self.windowBehaviorRules)
            self.settingsViewModel.syncFromLiveStores()
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let targetWindowID {
                    await self.applyWindowBehaviorTransition(for: targetWindowID, beforeDecision: beforeDecision)
                } else {
                    await self.reconcileAfterWindowBehaviorRuleChange()
                }
            }
        }
        windowBehaviorPopoverController.onDeletePersistentRule = { [weak self] ruleID, targetWindowID in
            guard let self else { return }
            let beforeDecision = targetWindowID.flatMap { self.windowBehaviorDecision(for: $0) }
            _ = try? self.appRoutingRuleStore.deleteWindowBehaviorRule(id: ruleID)
            self.appRoutingRuleStore.syncBehaviorRules(self.windowBehaviorRules)
            self.settingsViewModel.syncFromLiveStores()
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let targetWindowID {
                    await self.applyWindowBehaviorTransition(for: targetWindowID, beforeDecision: beforeDecision)
                } else {
                    await self.reconcileAfterWindowBehaviorRuleChange()
                }
            }
        }
        windowBehaviorPopoverController.onManageAllRules = { [weak self] in
            self?.settingsViewModel.selectedAppsTab = .windowRules
            _ = self?.settingsWindowController.show(panel: .apps)
        }
        settingsCallbacks.onMagicKeyConfigurationChanged = { [weak self] config in
            self?.magicKeyManager.configuration = config
        }
        settingsCallbacks.onTrackpadGesturesEnabledChanged = { [weak self] _ in
            self?.syncTrackpadGestureMonitorState()
        }
        settingsCallbacks.onWorkspaceRestoreConfigurationChanged = { [weak self] config in
            self?.workspaceRestoreEngine.configuration = config
        }
        settingsCallbacks.onDiagnosticsRequested = { [weak self] in
            guard let self else { return RuntimeDiagnosticsSnapshot() }
            let info = Bundle.main.infoDictionary ?? [:]
            let version = SettingsBackupCoordinator.currentAppVersion()
            let build = (info["CFBundleVersion"] as? String) ?? "1"
            let snap = self.permissionsManager.snapshot
            let recovery: String
            switch self.permissionsManager.accessibilityRecoveryState {
            case .awaitingInitialGrant: recovery = "awaitingInitialGrant"
            case .healthy: recovery = "healthy"
            case .lostAwaitingRecovery: recovery = "lostAwaitingRecovery"
            case .recovered: recovery = "recovered"
            }
            return RuntimeDiagnosticsSnapshot(
                appVersion: version,
                buildNumber: build,
                macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                skyLightAvailable: self.windowSpaceBridge.capabilities.frameworkLoaded,
                skyLightSpacesAvailable: self.windowSpaceBridge.capabilities.privateSpaceLifecycle,
                stashMethod: self.windowSpaceStash.activeDegradationMode.rawValue,
                degradationReason: self.windowSpaceStash.lastDegradationReason?.rawValue,
                accessibilityStatus: snap.accessibility.rawValue,
                screenRecordingStatus: snap.screenRecording.rawValue,
                automationStatus: snap.automation.rawValue,
                accessibilityRecoveryDescription: recovery,
                trackpadDeviceCount: self.multitouchWatcher.connectedDeviceCount,
                isEventTapRunning: self.eventTapManager.isRunning,
                suppressedSymbolicHotKeys: self.symbolicHotKeyGuard.suppressedIDs.map(\.rawValue).sorted()
            )
        }
        settingsCallbacks.onReleaseNotesRequested = { [weak self] in
            guard let self, self.runtimeConfiguration.orderPanelsOnScreen else { return }
            let alert = NSAlert()
            alert.messageText = "OpenStage \(SettingsBackupCoordinator.currentAppVersion())"
            alert.informativeText = L10n.string(
                "settings.update_support.release_notes_body",
                language: self.preferencesStore.languageOverride
            )
            alert.runModal()
        }
        settingsCallbacks.onAutoCheckUpdatesChanged = { [weak self] enabled in
            self?.releaseUpdateCoordinator.handleAutoCheckSettingChanged(enabled)
        }
        settingsCallbacks.onUpdateChannelChanged = { [weak self] channel in
            self?.releaseUpdateCoordinator.handleChannelChanged(channel)
        }
        settingsCallbacks.onCheckForUpdatesRequested = { [weak self] in
            guard let self else { return }
            _ = await self.releaseUpdateCoordinator.checkForUpdates(trigger: .manual)
        }
        settingsCallbacks.onOpenAvailableUpdateRequested = { [weak self] candidate in
            guard let self else { return }
            self.updateReminderController.present(
                candidate: candidate,
                language: self.preferencesStore.languageOverride
            )
        }
        settingsCallbacks.onClearSkippedUpdateRequested = { [weak self] in
            self?.releaseUpdateCoordinator.clearSkippedVersion()
        }
        settingsCallbacks.onUpdateStatusSnapshotRequested = { [weak self] in
            self?.makeUpdateStatusSnapshot() ?? UpdateCheckStatusSnapshot()
        }
        settingsCallbacks.onUpdatePreferencesImported = { [weak self] in
            self?.releaseUpdateCoordinator.syncPreferencesFromStore()
        }
        releaseUpdateCoordinator.onStateChanged = { [weak self] _ in
            self?.syncUpdateStateToUI()
        }
        releaseUpdateCoordinator.onPresentReminder = { [weak self] candidate in
            guard let self else { return }
            self.updateReminderController.present(
                candidate: candidate,
                language: self.preferencesStore.languageOverride
            )
        }
        releaseUpdateCoordinator.onDismissReminder = { [weak self] in
            self?.updateReminderController.dismiss()
        }
        updateReminderController.onDownload = { [weak self] candidate in
            _ = self?.releaseUpdateCoordinator.openDownload(for: candidate)
        }
        updateReminderController.onRemindLater = { [weak self] _ in
            self?.releaseUpdateCoordinator.remindMeLater()
        }
        updateReminderController.onSkipVersion = { [weak self] candidate in
            self?.releaseUpdateCoordinator.skipVersion(candidate.id)
        }
        syncUpdateStateToUI()
    }

    func currentVisibleWindowRoutingContext() -> (zOrder: [WindowID], excludedWindowIDs: Set<WindowID>) {
        let connectedKeys = Set(activeNonMirroredMonitors().map(\.stableKey))
        var activeStageIDs = Set<StageID>()
        for (displayKey, stageID) in stageManager.activeStageIDByDisplay where connectedKeys.contains(displayKey) {
            activeStageIDs.insert(stageID)
        }
        if let primaryActiveID = stageManager.activeStageID {
            activeStageIDs.insert(primaryActiveID)
        }

        var zOrder: [WindowID] = []
        var seenZ = Set<WindowID>()
        if let primaryActive = stageManager.activeStage {
            for wid in primaryActive.zOrderWindowIDs where seenZ.insert(wid).inserted {
                zOrder.append(wid)
            }
        }
        var activeStageWindowIDs = Set<WindowID>()
        var inactiveStageWindowIDs = Set<WindowID>()
        for stage in stageManager.stages {
            if activeStageIDs.contains(stage.id) {
                activeStageWindowIDs.formUnion(stage.windows)
                for wid in stage.zOrderWindowIDs where seenZ.insert(wid).inserted {
                    zOrder.append(wid)
                }
            } else {
                inactiveStageWindowIDs.formUnion(stage.windows)
            }
        }

        let stashedIDs = stashJournal.cachedStashedWindowIDs()
        let excluded = stashedIDs
            .union(inactiveStageWindowIDs.subtracting(activeStageWindowIDs))
            .union(tabStackHiddenWindowIDs)
        return (zOrder, excluded)
    }

    func refreshHitTesterAndTitleBarMirrors() {
        let windows = windowTracker.windows
        let routing = currentVisibleWindowRoutingContext()
        let excludedBundles = Set(popupApps.allBundleIDs()).union(stageExcludedApps.allBundleIDs())
        windowHitTester.update(
            windows: windows,
            activeStageZOrder: routing.zOrder,
            excludedWindowIDs: routing.excludedWindowIDs,
            excludedBundleIDs: excludedBundles
        )
        snapWheelController.updateMirroredWindowTitleBars(
            windows: windows,
            activeStageZOrder: routing.zOrder,
            excludedWindowIDs: routing.excludedWindowIDs
        )
    }

    func installHitTesterSubscriptions() {
        let hitTester = self.windowHitTester
        let accessibility = self.windowAccessibility
        let windowsCancellable = windowTracker.windowsPublisher.sink { [weak self] windows in
            var pidMap: [WindowID: pid_t] = [:]
            for window in windows {
                accessibility.registerWindow(window.windowID, pid: window.pid)
                if window.pid > 0 {
                    pidMap[window.windowID] = window.pid
                }
            }
            self?.liveWindowVisibilityController.registerWindows(pidMap)
            if let self {
                _ = self.syncNativeFullscreenQuarantine(from: windows)
            }
            let routing = self?.currentVisibleWindowRoutingContext() ?? (zOrder: [], excludedWindowIDs: [])
            let excludedBundles: Set<String> = self.map {
                Set($0.popupApps.allBundleIDs()).union($0.stageExcludedApps.allBundleIDs())
            } ?? []
            OpenStageLog.updateExcludedWindowTitles(
                Set(windows.filter { win in
                    guard let bid = win.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                          !bid.isEmpty else { return false }
                    return excludedBundles.contains(bid)
                }.map(\.title))
            )
            hitTester.update(
                windows: windows,
                activeStageZOrder: routing.zOrder,
                excludedWindowIDs: routing.excludedWindowIDs,
                excludedBundleIDs: excludedBundles
            )
            self?.snapWheelController.updateMirroredWindowTitleBars(
                windows: windows,
                activeStageZOrder: routing.zOrder,
                excludedWindowIDs: routing.excludedWindowIDs
            )
        }
        let trackerEventsCancellable = Self.subscribeTrackerEvents(
            publisher: windowTracker.eventsPublisher,
            container: self
        )
        let topologyCancellable = Self.subscribeTopology(
            publisher: monitorManager.topologyPublisher,
            container: self
        )
        let stagesCancellable = stageManager.eventsPublisher.sink { [weak self] event in
            guard let self else { return }
            let routing = self.currentVisibleWindowRoutingContext()
            let excludedBundles = Set(self.popupApps.allBundleIDs()).union(self.stageExcludedApps.allBundleIDs())
            self.windowHitTester.update(
                windows: self.windowTracker.windows,
                activeStageZOrder: routing.zOrder,
                excludedWindowIDs: routing.excludedWindowIDs,
                excludedBundleIDs: excludedBundles
            )
            self.snapWheelController.updateMirroredWindowTitleBars(
                windows: self.windowTracker.windows,
                activeStageZOrder: routing.zOrder,
                excludedWindowIDs: routing.excludedWindowIDs
            )
            switch event {
            case let .stagesUpdated(stages):
                let validIDs = Set(stages.map(\.id))
                for stage in stages {
                    self.lastKnownStageModes[stage.id] = stage.mode
                }
                self.lastKnownStageModes = self.lastKnownStageModes.filter { validIDs.contains($0.key) }
                self.lastKnownBentoPresetIDByStage = self.lastKnownBentoPresetIDByStage.filter { validIDs.contains($0.key) }
                self.lastKnownBentoPresetByStage = self.lastKnownBentoPresetByStage.filter { validIDs.contains($0.key) }
                self.savedNativeFramesByStage = self.savedNativeFramesByStage.filter { validIDs.contains($0.key) }
                self.tileTreesByStageDisplay = self.tileTreesByStageDisplay.filter { validIDs.contains($0.key.stageID) }
                self.bentoPaneStatesByStageDisplay = self.bentoPaneStatesByStageDisplay.filter { validIDs.contains($0.key.stageID) }
                self.canvasBoundsOverrideByStageDisplay = self.canvasBoundsOverrideByStageDisplay.filter { validIDs.contains($0.key.stageID) }
                self.zoomedPaneIDByStageDisplay = self.zoomedPaneIDByStageDisplay.filter { validIDs.contains($0.key.stageID) }
                let allManagedWindowIDs = Set(stages.flatMap(\.windows))
                if !self.isSuppressingNativeTabGroupMoveCleanup {
                for group in self.nativeTabGroupController.allGroups() {
                    let hasAnyManagedMember = group.windowIDs.contains { allManagedWindowIDs.contains($0) }
                    guard hasAnyManagedMember else { continue }

                    // Step A (T5-BUG-48): Evict departed/unmanaged windows first so surviving
                    // partners restore to group.frame regardless of .stagesUpdated vs .windowClosed order.
                    for wid in group.windowIDs where !allManagedWindowIDs.contains(wid) {
                        _ = self.removeWindowFromNativeTabGroup(
                            wid,
                            asClosed: true,
                            applyPartnerFramesImmediately: true
                        )
                    }

                    // Step B (T5-BUG-51): Partition remaining managed members into stage-connected
                    // components (a ~ b iff some stage contains both a and b).
                    guard let currentGroup = self.nativeTabGroupController.group(id: group.id),
                          currentGroup.windowIDs.count >= 2 else {
                        continue
                    }

                    let remainingIDs = currentGroup.windowIDs
                    var components: [[WindowID]] = []
                    var visited = Set<WindowID>()
                    for startID in remainingIDs where visited.insert(startID).inserted {
                        var componentSet = Set<WindowID>()
                        var queue = [startID]
                        var head = 0
                        while head < queue.count {
                            let current = queue[head]
                            head += 1
                            componentSet.insert(current)
                            for candidate in remainingIDs where !visited.contains(candidate) {
                                let sharesStage = stages.contains { stage in
                                    stage.windows.contains(current) && stage.windows.contains(candidate)
                                }
                                if sharesStage {
                                    visited.insert(candidate)
                                    queue.append(candidate)
                                }
                            }
                        }
                        components.append(remainingIDs.filter { componentSet.contains($0) })
                    }

                    guard components.count >= 2 else { continue }

                    let activeDisplayStage = self.stageManager.activeStage(forDisplayKey: currentGroup.displayStableKey)
                        ?? self.stageManager.activeStage
                    let activeDisplayWindowSet = Set(activeDisplayStage?.windows ?? [])
                    let keptIndex = components.firstIndex(where: { comp in
                        comp.contains(where: { activeDisplayWindowSet.contains($0) })
                    })
                        ?? currentGroup.activeWindowID.flatMap { activeWID in
                            components.firstIndex(where: { $0.contains(activeWID) })
                        }
                        ?? 0

                    let savedFrame = currentGroup.frame
                    let savedDisplayKey = currentGroup.displayStableKey
                    let savedActiveWindowID = currentGroup.activeWindowID
                    let savedSplitPairs = currentGroup.splitPairs
                    let savedInitialRatios = self.initialNativeSplitRatioByPairID

                    var crossComponentPartnerTargets: [WindowID: CGRect] = [:]
                    var detachedComponentsToRecreate: [[WindowID]] = []
                    for (idx, component) in components.enumerated() where idx != keptIndex {
                        let componentSet = Set(component)
                        if component.count >= 2 {
                            detachedComponentsToRecreate.append(component)
                        }
                        for wid in component {
                            let partners = self.removeWindowFromNativeTabGroup(
                                wid,
                                asClosed: true,
                                applyPartnerFramesImmediately: false
                            )
                            for (partnerID, rect) in partners {
                                let isInternalRecreatedSplit = component.count >= 2
                                    && componentSet.contains(partnerID)
                                    && savedSplitPairs.contains { pair in
                                        (pair.leftWindowID == wid && pair.rightWindowID == partnerID)
                                            || (pair.rightWindowID == wid && pair.leftWindowID == partnerID)
                                    }
                                if !isInternalRecreatedSplit {
                                    crossComponentPartnerTargets[partnerID] = rect
                                }
                            }
                        }
                    }

                    if !crossComponentPartnerTargets.isEmpty {
                        let targetsToApply = crossComponentPartnerTargets
                        Task { @MainActor [weak self] in
                            await self?.applyTargetFrames(targetsToApply)
                        }
                    }

                    for component in detachedComponentsToRecreate {
                        let componentSet = Set(component)
                        let preferredActive = savedActiveWindowID.flatMap { componentSet.contains($0) ? $0 : nil }
                            ?? component.first
                        if let recreated = try? self.nativeTabGroupController.createGroup(
                            windowIDs: component,
                            frame: savedFrame,
                            displayStableKey: savedDisplayKey,
                            activeWindowID: preferredActive
                        ) {
                            for pair in savedSplitPairs
                            where componentSet.contains(pair.leftWindowID) && componentSet.contains(pair.rightWindowID) {
                                if let (_, newPair) = try? self.nativeTabGroupController.openSplitPair(
                                    leftWindowID: pair.leftWindowID,
                                    rightWindowID: pair.rightWindowID,
                                    inGroup: recreated.id,
                                    ratio: pair.ratio
                                ),
                                   let baseRatio = savedInitialRatios[pair.id] {
                                    self.initialNativeSplitRatioByPairID[newPair.id] = baseRatio
                                }
                            }
                            if let preferredActive,
                               self.nativeTabGroupController.group(id: recreated.id)?.activeWindowID != preferredActive {
                                _ = try? self.nativeTabGroupController.switchTab(to: preferredActive, inGroup: recreated.id)
                            }
                        }
                    }
                    self.refreshNativeTabGroupStrips()
                }
                }

            case let .stageSwitched(summary):
                self.armStageSwitchSettleWindow()
                self.hasPendingOverviewDockedTabFocus = false
                self.autoRetileTask?.cancel()
                self.autoRetileTask = nil
                self.exposureRecoveryTask?.cancel()
                self.exposureRecoveryTask = nil
                self.postAnimationRaiseTask?.cancel()
                self.postAnimationRaiseTask = nil
                self.postAnimationRaiseEpoch &+= 1
                self.hasUnfinishedPostAnimationFocusActivation = false
                self.snapOverlayController.dismiss()
                self.bspInsertionOverlayController.dismiss()
                self.bspResizeGhostOverlayController.dismiss()
                self.bspResizeOverlayController.dismiss()
                let switchedStage = self.stageManager.stage(for: summary.toStageID) ?? self.stageManager.activeStage
                let activeMonitors = self.activeNonMirroredMonitors()
                let keepsTabbedOverlays: Bool = {
                    guard let switchedStage else { return false }
                    if activeMonitors.isEmpty {
                        return switchedStage.mode == .tabbedLayout
                    }
                    return activeMonitors.contains { monitor in
                        self.windowBehaviorRules.resolvedDisplayMode(
                            for: monitor.stableKey,
                            stageMode: switchedStage.mode
                        ) == .tabbedLayout
                    }
                }()
                if !keepsTabbedOverlays {
                    self.presetPaneTabOverlayController.hideForStageTransition()
                }
                self.tabStackDropOverlayController.dismiss()
                self.nativeTabGroupStripOverlayController.dismiss()
                if let switchedStage {
                    self.stageActivationLayoutTask?.cancel()
                    self.stageActivationLayoutTask = Task { @MainActor [weak self] in
                        guard let self, !Task.isCancelled else { return }
                        await self.handleActivatedStageLayout(switchedStage)
                    }
                }
                if self.preferencesStore.stagesBarFlashOnSwitch,
                   !self.desktopExposureMonitor.isExposureActive,
                   !self.isAnyDisplayOrFocusedWindowInNativeFullscreen(),
                   summary.reason != .stagesBar,
                   summary.reason != .bootstrapRecovery,
                   summary.reason != .continuity,
                   !self.stagesBarController.visibilityState.isVisible {
                    self.stagesBarController.show(onDisplayID: nil, pinned: false)
                    let hideDelay = max(
                        Duration.milliseconds(450),
                        self.preferencesStore.stagesBarConfiguration.autoHideDelay
                    )
                    let task = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: hideDelay)
                        guard let self, !Task.isCancelled else { return }
                        let state = self.stagesBarController.visibilityState
                        guard state.isVisible,
                              !state.isPinned,
                              !self.stagesBarController.isInlineRenameActive,
                              !self.stagesBarController.isDraggingWindow else {
                            return
                        }
                        self.stagesBarController.hide()
                    }
                    self.resources.setStagesBarFlashTask(task)
                }

            case let .stageModeChanged(stageID, newMode):
                self.dismissedEmptyTabStageDisplays = self.dismissedEmptyTabStageDisplays.filter { $0.stageID != stageID }
                let oldMode = self.lastKnownStageModes[stageID] ?? .native
                self.lastKnownStageModes[stageID] = newMode
                let isActiveOnAnyDisplay = (stageID == self.stageManager.activeStageID)
                    || self.stageManager.activeStageIDByDisplay.values.contains(stageID)
                if !isActiveOnAnyDisplay {
                    if let inactiveStage = self.stageManager.stage(for: stageID) {
                        if oldMode == .native && newMode != .native {
                            self.captureNativeFramesIfNeeded(for: inactiveStage)
                        } else if newMode == .native && !self.preferencesStore.tilingAutoBSPEnabled {
                            self.clearLayoutState(forStageID: stageID)
                        }
                    }
                } else if !self.suppressStageModeEventRetile, !self.isShutDown {
                    self.stageModeTransitionTask?.cancel()
                    self.stageModeTransitionTask = Task { @MainActor [weak self] in
                        guard let self, !Task.isCancelled, !self.isShutDown else { return }
                        await self.handleStageModeTransition(
                            stageID: stageID,
                            oldMode: oldMode,
                            newMode: newMode
                        )
                    }
                }

            case let .windowMoved(windowID, from, to):
                self.cleanupWindowStateAfterMove(windowID, fromStageID: from, toStageID: to)

            case .switchDeferred:
                break

            case let .windowStageAssignmentsChanged(windowID, removedFromStageIDs, addedToStageIDs):
                guard !self.isShutDown else { break }
                let previousTask = self.windowStageAssignmentsTask
                self.windowStageAssignmentsTask = Task { @MainActor [weak self] in
                    await previousTask?.value
                    guard let self, !Task.isCancelled, !self.isShutDown else { return }
                    await self.handleWindowStageAssignmentsChanged(
                        windowID: windowID,
                        removedFromStageIDs: removedFromStageIDs,
                        addedToStageIDs: addedToStageIDs
                    )
                }
            }
        }
        resources.setCancellables([windowsCancellable, trackerEventsCancellable, topologyCancellable, stagesCancellable])
    }

    private nonisolated static func subscribeTrackerEvents(
        publisher: AnyPublisher<WindowInventoryEvent, Never>,
        container: AppContainer
    ) -> AnyCancellable {
        publisher.sink { [weak container] event in
            Task { @MainActor [weak container] in
                container?.handleTrackerEventForAutoRetile(event)
            }
        }
    }

    private nonisolated static func subscribeTopology(
        publisher: AnyPublisher<DisplayTopologyChange, Never>,
        container: AppContainer
    ) -> AnyCancellable {
        publisher
            .dropFirst()
            .sink { [weak container] _ in
                Task { @MainActor [weak container] in
                    guard let container else { return }
                    container.systemChromeClickTracker.updateMonitors(container.monitorManager.connectedMonitors())
                    container.syncCachedDisplayBoundsForFrameParker()
                    container.displayControlCoordinator.handleTopologyChange()
                    container.syncDailyRhythmPresentation()
                    container.present7DayDisconnectedReminderIfNeeded()
                    guard container.shouldAutoRetileAnyActiveMonitor() else { return }
                    container.scheduleAutoRetile(delayMilliseconds: 120)
                }
            }
    }

    func refreshTabOverlaysIfTitlesChanged(for windows: [TrackedWindow]) {
        guard !windows.isEmpty else { return }
        var resolvedTitleByID: [WindowID: String] = [:]
        for window in windows {
            let trimmedTitle = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTitle.isEmpty {
                resolvedTitleByID[window.windowID] = trimmedTitle
            } else if let appName = window.appName?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !appName.isEmpty {
                resolvedTitleByID[window.windowID] = appName
            }
        }
        guard !resolvedTitleByID.isEmpty else { return }

        var presetTitleChanged = false
        for model in presetPaneTabOverlayController.activeModels.values {
            for tab in model.tabs {
                if let latestTitle = resolvedTitleByID[tab.windowID], latestTitle != tab.title {
                    presetTitleChanged = true
                    break
                }
            }
            if presetTitleChanged { break }
        }
        if presetTitleChanged {
            refreshActiveOverlaysFromStoredState()
        }

        var nativeTitleChanged = false
        for model in nativeTabGroupStripOverlayController.activeModels.values {
            for (wid, displayedTitle) in model.titlesByWindowID {
                if let latestTitle = resolvedTitleByID[wid], latestTitle != displayedTitle {
                    nativeTitleChanged = true
                    break
                }
            }
            if nativeTitleChanged { break }
        }
        if nativeTitleChanged {
            refreshNativeTabGroupStrips()
        }
    }

    private func windowTouchesVisibleOrUnassignedStage(_ windowID: WindowID) -> Bool {
        if preferencesStore.tilingAutoBSPEnabled
            || stageManager.isWindowShownInAllStages(windowID) {
            return true
        }
        var activeIDs = Set(stageManager.activeStageIDByDisplay.values)
        if let activeID = stageManager.activeStageID {
            activeIDs.insert(activeID)
        }
        let owningStages = stageManager.stagesContaining(windowID: windowID)
        if !owningStages.isEmpty {
            return owningStages.contains { activeIDs.contains($0.id) }
        }
        return true
    }

    func handleTrackerEventForAutoRetile(_ event: WindowInventoryEvent) {
        switch event {
        case let .windowAdded(window):
            if !window.isFullscreen,
               !window.isMinimized,
               window.pid > 0,
               window.frame.width > 0,
               window.frame.height > 0,
               !stashJournal.cachedStashedWindowIDs().contains(window.windowID),
               !tabStackParkedWindowIDs.contains(window.windowID),
               !retainedParkedTabWindowIDs.contains(window.windowID),
               !liveWindowFrameParker.isWindowTrackedAsParkedOrRolledBack(window.windowID) {
                let normalizedBundleID = window.bundleIdentifier?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                let selfBundleID = Bundle.main.bundleIdentifier?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                let excludedBundles = Set(popupApps.allBundleIDs()).union(stageExcludedApps.allBundleIDs())
                let isExcludedApp = normalizedBundleID.map { !$0.isEmpty && (excludedBundles.contains($0) || $0 == selfBundleID) } ?? false
                let monitors = activeNonMirroredMonitors()
                let displayBounds = monitors.map(\.frame)
                let pidHasParkedParent = tabStackParkedWindowIDs.contains(where: { resolvePIDForTabWindow($0) == window.pid })
                    || retainedParkedTabWindowIDs.contains(where: { resolvePIDForTabWindow($0) == window.pid })
                    || liveWindowVisibilityController.hasAnyParkedWindow(forPID: window.pid)
                let maxPositiveOffset: CGFloat = pidHasParkedParent ? 256 : 64
                let maxPositiveYOffset: CGFloat = pidHasParkedParent ? 256 : 80
                let isNearParkedCorner = displayBounds.contains { display in
                    window.frame.origin.x >= display.maxX - 64
                        && window.frame.origin.y >= display.maxY - 80
                        && window.frame.origin.x <= display.maxX + maxPositiveOffset
                        && window.frame.origin.y <= display.maxY + maxPositiveYOffset
                }
                let focusedTargetMonitor: MonitorSnapshot? = {
                    let candidates = [windowTracker.focusedWindowID, stageManager.activeStage?.focusedWindowID]
                    for case let candidateID? in candidates where candidateID != window.windowID {
                        guard let focusedWin = windowTracker.window(for: candidateID),
                              !liveWindowFrameParker.isFrameCornerParked(focusedWin.frame, in: displayBounds) else {
                            continue
                        }
                        if let mon = resolvedMonitor(for: focusedWin, in: monitors) {
                            return mon
                        }
                    }
                    return nil
                }()
                if !isExcludedApp,
                   !displayBounds.isEmpty,
                   isNearParkedCorner,
                   liveWindowFrameParker.isFrameCornerParked(window.frame, in: displayBounds),
                   let targetMonitor = focusedTargetMonitor ?? monitors.first(where: \.isMain) ?? monitors.first {
                    // FR-006 / P3-1: Rescue brand-new child window spawned at a parked off-screen coordinate
                    // onto the active/focused monitor's safe area; only commit frame caches after restore succeeds.
                    let safe = targetMonitor.safeAreaFrame
                    let naturalWidth = min(window.frame.width, max(1.0, safe.width))
                    let naturalHeight = min(window.frame.height, max(1.0, safe.height))
                    let centered = CGRect(
                        x: safe.midX - naturalWidth / 2.0,
                        y: safe.midY - naturalHeight / 2.0,
                        width: naturalWidth,
                        height: naturalHeight
                    )
                    let wid = window.windowID
                    let pid = window.pid
                    Task { @MainActor [weak self] in
                        guard let self, !self.isShutDown else { return }
                        if await self.liveWindowFrameParker.restoreFrameAsync(
                            windowID: wid,
                            pid: pid,
                            originalFrame: PersistedRect(centered)
                        ) {
                            self.lastObservedWindowFrameByID[wid] = centered
                            self.windowTracker.recordAppliedFrame(centered, for: wid, emitSnapshotEvent: false)
                        }
                    }
                }
            }
            if lastObservedWindowFrameByID[window.windowID] == nil {
                lastObservedWindowFrameByID[window.windowID] = window.frame
            }
            if !isActiveWindowManagementDragInProgress() {
                let candidatePool = windowTracker.windows.isEmpty ? [window] : windowTracker.windows
                let health = evaluateManagedPaneHealthSnapshot(for: candidatePool)
                if health.needsDriftConvergence {
                    scheduleManagedWindowDriftConvergenceIfNeeded()
                } else if health.needsFollowUpProbes {
                    scheduleManagedWindowFollowUpProbes()
                }
            }
            let claimedRecentSlot = claimRecentClosedTabSlotsIfNeeded(for: [window])
            let initialTouchedVisibleStage = windowTouchesVisibleOrUnassignedStage(window.windowID)
            if claimedRecentSlot || initialTouchedVisibleStage {
                lastRetileStructureSignature = nil
            }
            let needsDeferredClaim = !claimedRecentSlot && stageManager.stageContaining(windowID: window.windowID) == nil
            if !pendingPaneTabBlueprintsBySDKey.isEmpty || !pendingStageWindowBlueprintsByStageID.isEmpty || needsDeferredClaim {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if needsDeferredClaim {
                        await self.stageManager.waitForPendingTrackerEvents()
                    }
                    let postSlot = needsDeferredClaim ? self.claimRecentClosedTabSlotsIfNeeded(for: [window]) : false
                    let claimed = (!self.pendingPaneTabBlueprintsBySDKey.isEmpty || !self.pendingStageWindowBlueprintsByStageID.isEmpty)
                        ? await self.claimPendingRebootBlueprintsIfNeeded(for: [window])
                        : false
                    let touchedVisibleStage = claimed || claimedRecentSlot || postSlot
                        || self.windowTouchesVisibleOrUnassignedStage(window.windowID)
                    if touchedVisibleStage {
                        self.lastRetileStructureSignature = nil
                    }
                    if touchedVisibleStage && self.shouldAutoRetileAnyActiveMonitor() && !self.isShutDown {
                        self.scheduleAutoRetile(delayMilliseconds: 100)
                    }
                }
            } else if (claimedRecentSlot || initialTouchedVisibleStage) && shouldAutoRetileAnyActiveMonitor() {
                scheduleAutoRetile(delayMilliseconds: 100)
            }
        case let .windowClosed(window):
            guard !isSystemPoweringOff else { return }
            let wasActiveManaged = managedPaneTargetsByWindowID[window.windowID] != nil
            let closedTrackedFallbackAttached = attachedSubwindowFallbackByWindowID.values.contains {
                $0.attachedWindowID == window.windowID
            }
            let closedCompletedRebalanceParentIDs = Set(
                completedAttachedSubwindowRebalances
                    .filter { $0.attachedWindowID == window.windowID && $0.windowID != window.windowID }
                    .map(\.windowID)
            )
            let owningStages = stageManager.stagesContaining(windowID: window.windowID)
            let touchedVisibleStage = wasActiveManaged || (
                owningStages.isEmpty
                    ? (lastRetileStructureSignature == nil || currentLayoutSignature() != lastRetileStructureSignature)
                    : windowTouchesVisibleOrUnassignedStage(window.windowID)
            )
            updatePreShutdownLayoutBaselineIfHealthy()
            recordRecentClosedTabSlotIfNeeded(for: window)
            _ = lastRequestedFrameByWindowID.removeValue(forKey: window.windowID)
            _ = observedConstrainedFrameByWindowID.removeValue(forKey: window.windowID)
            _ = lastDirectConstrainedWriteUptimeByWindowID.removeValue(forKey: window.windowID)
            _ = unclampedTabContentFrameByWindowID.removeValue(forKey: window.windowID)
            _ = lastObservedWindowFrameByID.removeValue(forKey: window.windowID)
            _ = attachedSubwindowFallbackByWindowID.removeValue(forKey: window.windowID)
            _ = managedPaneTargetsByWindowID.removeValue(forKey: window.windowID)
            _ = exhaustedStandaloneOverflowSnapByWindowID.removeValue(forKey: window.windowID)
            _ = provenConvergedPaneSizeByWindowID.removeValue(forKey: window.windowID)
            _ = standaloneUnderflowSnapAttemptsByWindowID.removeValue(forKey: window.windowID)
            _ = exhaustedStandaloneUnderflowSnapByWindowID.removeValue(forKey: window.windowID)
            _ = postSubwindowCloseRestoreUntilByWindowID.removeValue(forKey: window.windowID)
            _ = postSubwindowCloseRestoreAttemptsByWindowID.removeValue(forKey: window.windowID)
            _ = inFlightSubwindowRebalanceWindowIDs.remove(window.windowID)
            _ = activeManagedPaneTransitionTokenByWindowID.removeValue(forKey: window.windowID)
            rebalancedAttachedSubwindowFailureCountBySignature = rebalancedAttachedSubwindowFailureCountBySignature.filter {
                $0.key.windowID != window.windowID && $0.key.attachedWindowID != window.windowID
            }
            completedAttachedSubwindowRebalances = completedAttachedSubwindowRebalances.filter {
                $0.windowID != window.windowID && $0.attachedWindowID != window.windowID
            }
            for parentWID in closedCompletedRebalanceParentIDs {
                markPostSubwindowCloseRestoreNeeded(for: parentWID)
            }
            if !closedCompletedRebalanceParentIDs.isEmpty {
                refreshIndependentManagedWindowIDsSnapshot()
            }
            driftRepairScheduler.removeExpectedFrame(for: window.windowID)
            stopAttachedSubwindowCloseWatcherIfIdle()
            liveWindowFrameParker.clearTrackedParkState(for: window.windowID)
            liveWindowVisibilityController.pruneTrackedWindows([window.windowID])
            nativeSpaceCoordinator.clearConvergenceCache(for: window.windowID)
            _ = tabStackHiddenWindowIDs.remove(window.windowID)
            _ = retainedAlphaZeroTabWindowIDs.remove(window.windowID)
            _ = tabStackAppHiddenWindowIDs.remove(window.windowID)
            _ = tabStackMinimizedWindowIDs.remove(window.windowID)
            _ = retainedMinimizedTabWindowIDs.remove(window.windowID)
            let wasParkedClosed = (tabStackParkedWindowIDs.remove(window.windowID) != nil)
                || (retainedParkedTabWindowIDs.remove(window.windowID) != nil)
            _ = tabStackParkedOriginalFramesByWindowID.removeValue(forKey: window.windowID)
            _ = tabStackCoveredBehindWindowIDs.remove(window.windowID)
            if wasParkedClosed {
                try? stashJournal.removeRestoredParkedTabWindows([window.windowID])
            }
            _ = lastTabStackMinimizeUptimeByWindowID.removeValue(forKey: window.windowID)
            _ = lastTabStackUnminimizeUptimeByWindowID.removeValue(forKey: window.windowID)
            _ = tabStackVisibilityEpochByWindowID.removeValue(forKey: window.windowID)
            pruneOrphanedTabStackAppHiddenPIDs(unhideEligible: true)
            _ = removeWindowFromNativeTabGroup(
                window.windowID,
                asClosed: true,
                applyPartnerFramesImmediately: true
            )
            if closedTrackedFallbackAttached {
                scheduleManagedWindowDriftConvergenceIfNeeded(immediate: true)
            }
            if !closedCompletedRebalanceParentIDs.isEmpty {
                scheduleManagedWindowDriftConvergenceIfNeeded(immediate: true)
                scheduleManagedWindowFollowUpProbes(restartIfRunning: true)
            }
            if touchedVisibleStage && shouldAutoRetileAnyActiveMonitor() {
                scheduleAutoRetile(delayMilliseconds: 100)
            }
        case let .windowUpdated(window):
            if NSApp != nil,
               !desktopExposureMonitor.isExposureActive,
               (NSEvent.pressedMouseButtons & 1) != 0,
               !tileAnimator.isAnimating,
               !isManagedPaneAnimationActive(for: window.windowID),
               stageWindowPolicy.shouldManageWindow(window) {
                let monitors = monitorManager.connectedMonitors()
                let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitors)
                let mousePt = NSEvent.mouseLocation
                let cgPoint = CGPoint(x: mousePt.x, y: primaryHeight - mousePt.y)
                let isNearPointerOrActiveDrag = (dragCoordinator.activeDraggedWindowID == window.windowID.rawValue)
                    || window.frame.insetBy(dx: -64, dy: -64).contains(cgPoint)
                if isNearPointerOrActiveDrag, let prevFrame = lastObservedWindowFrameByID[window.windowID] {
                    let mods = ShortcutModifiers(nsEventFlags: NSEvent.modifierFlags)
                    if let dragEvent = dragCoordinator.processObservedWindowMove(
                        window: DraggedWindowCandidate(windowID: window.windowID.rawValue, frame: window.frame),
                        previousFrame: prevFrame,
                        currentFrame: window.frame,
                        location: cgPoint,
                        modifiers: mods
                    ), dragEvent.kind == .began || dragEvent.kind == .moved {
                        lastObservedWindowFrameByID[window.windowID] = window.frame
                    }
                } else {
                    lastObservedWindowFrameByID[window.windowID] = window.frame
                }
            } else {
                lastObservedWindowFrameByID[window.windowID] = window.frame
            }
            refreshTabOverlaysIfTitlesChanged(for: [window])
            reconcileObservedConstrainedFramesIfNeeded(for: [window])
            handleTabStackDockUnminimizeIfNeeded(for: [window])
            if !isActiveWindowManagementDragInProgress() && !isInStageSwitchSettleWindow {
                let health = evaluateManagedPaneHealthSnapshot(for: [window])
                if health.needsDriftConvergence {
                    scheduleManagedWindowDriftConvergenceIfNeeded()
                } else if health.needsFollowUpProbes {
                    scheduleManagedWindowFollowUpProbes()
                }
            }
            if !pendingPaneTabBlueprintsBySDKey.isEmpty || !pendingStageWindowBlueprintsByStageID.isEmpty {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let claimed = await self.claimPendingRebootBlueprintsIfNeeded(for: [window])
                    guard !self.isShutDown, self.shouldAutoRetileAnyActiveMonitor() else { return }
                    if claimed || self.currentLayoutSignature() != self.lastRetileStructureSignature {
                        self.scheduleAutoRetile(delayMilliseconds: 100)
                    }
                }
            } else if shouldAutoRetileAnyActiveMonitor(),
                      let signature = currentLayoutSignature(),
                      signature != lastRetileStructureSignature {
                scheduleAutoRetile(delayMilliseconds: 100)
            }
        case let .snapshotUpdated(windows):
            if (NSApp == nil || (NSEvent.pressedMouseButtons & 1) == 0), !tileAnimator.isAnimating {
                let nowUptime = ProcessInfo.processInfo.systemUptime
                for w in windows where !isManagedPaneAnimationActive(for: w.windowID) {
                    if let directAt = lastDirectConstrainedWriteUptimeByWindowID[w.windowID],
                       (nowUptime - directAt) < 0.5,
                       let requested = lastRequestedFrameByWindowID[w.windowID],
                       (abs(w.frame.origin.x - requested.origin.x) > 1.0
                           || abs(w.frame.origin.y - requested.origin.y) > 1.0
                           || abs(w.frame.width - requested.width) > 1.0
                           || abs(w.frame.height - requested.height) > 1.0) {
                        continue
                    }
                    lastObservedWindowFrameByID[w.windowID] = w.frame
                }
            }
            refreshTabOverlaysIfTitlesChanged(for: windows)
            reconcileObservedConstrainedFramesIfNeeded(for: windows)
            handleTabStackDockUnminimizeIfNeeded(for: windows)
            if !isActiveWindowManagementDragInProgress(), !isInStageSwitchSettleWindow {
                let health = evaluateManagedPaneHealthSnapshot(for: windows)
                if health.needsDriftConvergence {
                    scheduleManagedWindowDriftConvergenceIfNeeded()
                } else if health.needsFollowUpProbes {
                    scheduleManagedWindowFollowUpProbes()
                }
            }
            let claimedSnapshotSlots = claimRecentClosedTabSlotsIfNeeded(for: windows)
            let hasUnassignedSnapshotWindow = windows.contains { stageManager.stageContaining(windowID: $0.windowID) == nil }
            if !pendingPaneTabBlueprintsBySDKey.isEmpty || !pendingStageWindowBlueprintsByStageID.isEmpty || hasUnassignedSnapshotWindow {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if hasUnassignedSnapshotWindow {
                        await self.stageManager.waitForPendingTrackerEvents()
                    }
                    let postSnapshotSlots = hasUnassignedSnapshotWindow ? self.claimRecentClosedTabSlotsIfNeeded(for: windows) : false
                    let claimed = (!self.pendingPaneTabBlueprintsBySDKey.isEmpty || !self.pendingStageWindowBlueprintsByStageID.isEmpty)
                        ? await self.claimPendingRebootBlueprintsIfNeeded(for: windows)
                        : false
                    guard !self.isShutDown, self.shouldAutoRetileAnyActiveMonitor() else { return }
                    if claimed || claimedSnapshotSlots || postSnapshotSlots || self.currentLayoutSignature() != self.lastRetileStructureSignature {
                        self.scheduleAutoRetile(delayMilliseconds: 100)
                    }
                }
            } else if shouldAutoRetileAnyActiveMonitor(),
                      (claimedSnapshotSlots || currentLayoutSignature() != lastRetileStructureSignature) {
                scheduleAutoRetile(delayMilliseconds: 100)
            }
        case let .focusedWindowChanged(windowID):
            if let windowID,
               !stageManager.isSwitching,
               !desktopExposureMonitor.isExposureActive,
               !isAnyDisplayOrFocusedWindowInNativeFullscreen(),
               !isCommittingTabStackSelection {
                let isExplicitChrome = hasRecentSystemChromeActivationClick()
                if isExplicitChrome,
                   let tracked = windowTracker.window(for: windowID),
                   let owningStage = stageManager.stageContaining(windowID: windowID),
                   !stageManager.isWindowCurrentlyVisibleInStage(windowID, stageID: owningStage.id) {
                    Task { @MainActor [weak self] in
                        await self?.handleApplicationActivated(pid: tracked.pid)
                    }
                } else if !shouldSuppressTabStackFocusedWindowBounce(windowID, isExplicitSystemChromeClick: isExplicitChrome) {
                    let isParkedSelection = tabStackParkedWindowIDs.contains(windowID)
                    activateTabbedPaneForWindowIfNeeded(
                        windowID: windowID,
                        stageID: nil,
                        isExplicitSelection: isExplicitChrome || isParkedSelection
                    )
                }
            }
        }
    }

    private func handleTabStackDockUnminimizeIfNeeded(for windows: [TrackedWindow]) {
        guard isTabStackSIPFallbackEnabled, !isCommittingTabStackSelection, !windows.isEmpty else { return }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        var activatedWindowIDs: [WindowID] = []
        for win in windows where !win.isMinimized && !win.isHiddenByApp {
            let wid = win.windowID
            guard tabStackMinimizedWindowIDs.contains(wid)
                    || retainedMinimizedTabWindowIDs.contains(wid) else {
                continue
            }
            if tabStackInFlightMinimizeWindowIDs.contains(wid)
                || tabStackPendingUnminimizeWindowIDs.contains(wid) {
                continue
            }
            if let lastStamp = lastTabStackMinimizeUptimeByWindowID[wid]
                ?? lastTabStackHideUptimeByPID[win.pid],
               (nowUptime - lastStamp) < tabStackDockUnminimizeCooldownSeconds {
                continue
            }
            tabStackMinimizedWindowIDs.remove(wid)
            retainedMinimizedTabWindowIDs.remove(wid)
            tabStackHiddenWindowIDs.remove(wid)
            lastTabStackMinimizeUptimeByWindowID.removeValue(forKey: wid)
            _ = nextTabStackVisibilityEpoch(for: wid)
            activatedWindowIDs.append(wid)
        }
        guard !activatedWindowIDs.isEmpty,
              !stageManager.isSwitching,
              !desktopExposureMonitor.isExposureActive else {
            return
        }
        let isExplicitDockClick = hasRecentSystemChromeActivationClick()
        for wid in activatedWindowIDs {
            activateTabbedPaneForWindowIfNeeded(
                windowID: wid,
                stageID: nil,
                isExplicitSelection: isExplicitDockClick
            )
        }
    }

    func installDragCoordinatorListener() {
        let token = dragCoordinator.addListener { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleDragEvent(event)
            }
        }
        resources.setDragListener(token: token, coordinator: dragCoordinator)
    }

    func wireOverlayControllers() {
        hotkeyRouter.setOptionStageDigitHandler { [weak self] stageIndex, moveFocusedWindow in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if moveFocusedWindow {
                    await self.moveFocusedWindow(toStageIndex: stageIndex)
                } else {
                    _ = try? await self.stageManager.switchToStage(atIndex: stageIndex, reason: .shortcut)
                }
            }
        }

        let handleSwipeExposurePoll: @Sendable (TrackpadGesture) -> Void = { [weak self] gesture in
            switch gesture {
            case .threeFingerSwipeUp, .fourFingerSwipeUp:
                Task { @MainActor [weak self] in
                    guard let self, !self.isShutDown, self.isStarted else { return }
                    self.desktopExposureMonitor.requestOnDemandPoll()
                    for delayMs in [60, 100, 180] {
                        try? await Task.sleep(for: .milliseconds(delayMs))
                        guard !Task.isCancelled, !self.isShutDown, self.isStarted else { return }
                        self.desktopExposureMonitor.requestOnDemandPoll()
                    }
                }
            case .threeFingerSwipeDown, .fourFingerSwipeDown:
                Task { @MainActor [weak self] in
                    guard let self, !self.isShutDown, self.isStarted else { return }
                    if self.tabStackOverviewController.isShowing && self.tabStackOverviewController.openedByMissionControl {
                        self.tabStackOverviewController.dismiss()
                    }
                    self.desktopExposureMonitor.requestOnDemandPoll()
                    for delayMs in [60, 100, 180] {
                        try? await Task.sleep(for: .milliseconds(delayMs))
                        guard !Task.isCancelled, !self.isShutDown, self.isStarted else { return }
                        self.desktopExposureMonitor.requestOnDemandPoll()
                    }
                }
            default:
                break
            }
        }
        rawTrackpadGestureMonitor.setGestureObserver(handleSwipeExposurePoll)
        systemTrackpadGestureMonitor.setGestureObserver(handleSwipeExposurePoll)
        let liveTap = (eventTapManager as? EventTapThread)
            ?? (eventTapManager as? DragForwardingEventTapManager)?.wrapped as? EventTapThread
        if let liveTap {
            let monitorManagerRef = self.monitorManager
            liveTap.setExposureTriggerHintHandler(
                displayBoundsProvider: {
                    monitorManagerRef.connectedMonitors().map(\.frame)
                }
            ) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, !self.isShutDown, self.isStarted else { return }
                    self.desktopExposureMonitor.requestOnDemandPoll()
                    for delayMs in [60, 80] {
                        try? await Task.sleep(for: .milliseconds(delayMs))
                        guard !Task.isCancelled, !self.isShutDown, self.isStarted else { return }
                        self.desktopExposureMonitor.requestOnDemandPoll()
                    }
                }
            }
        }

        let exposureToken = desktopExposureMonitor.addStateObserver { [weak self] exposureState in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.rawTrackpadGestureMonitor.resetTransientState()
                if exposureState.isDockExposure {
                    self.wasDesktopExposureActive = true
                    self.exposureRecoveryTask?.cancel()
                    self.autoRetileTask?.cancel()
                    self.postAnimationRaiseTask?.cancel()
                    self.postAnimationRaiseTask = nil
                    self.postAnimationRaiseEpoch &+= 1
                    self.hasUnfinishedPostAnimationFocusActivation = false
                    self.tileAnimator.cancelAll()
                    self.stageTransitionCurtainController.dismissImmediately()
                    self.snapOverlayController.dismiss()
                    self.bspInsertionOverlayController.dismiss()
                    self.bspResizeGhostOverlayController.dismiss()
                    self.bspResizeOverlayController.dismiss()
                    self.presetPaneTabOverlayController.hideForStageTransition()
                    self.tabStackDropOverlayController.dismiss()
                    self.nativeTabGroupStripOverlayController.dismiss()
                    if exposureState == .missionControl {
                        self.handleMissionControlEnteredForTabStackOverview()
                    } else if self.tabStackOverviewController.isShowing
                                && self.tabStackOverviewController.openedByMissionControl {
                        self.handleMissionControlExitedForTabStackOverview()
                    }
                } else if exposureState == .nativeFullscreenTransition {
                    // Space / native fullscreen swipe: cancel in-flight layout animations and dismiss
                    // cross-Space transient overlays, while keeping Desktop-Space-scoped tab panels warm
                    // in place so WindowServer composites them at 0ms / 120Hz on 3-finger swipe back.
                    self.autoRetileTask?.cancel()
                    self.postAnimationRaiseTask?.cancel()
                    self.postAnimationRaiseTask = nil
                    self.postAnimationRaiseEpoch &+= 1
                    self.hasUnfinishedPostAnimationFocusActivation = false
                    self.tileAnimator.cancelAll()
                    self.stageTransitionCurtainController.dismissImmediately()
                    self.snapOverlayController.dismiss()
                    self.bspInsertionOverlayController.dismiss()
                    self.bspResizeGhostOverlayController.dismiss()
                    self.bspResizeOverlayController.dismiss()
                    self.tabStackDropOverlayController.dismiss()
                    self.nativeTabGroupStripOverlayController.dismiss()
                    self.presetPaneTabOverlayController.prepareForNativeFullscreenSpace(
                        evictPanelIDsOnFullscreenSpace: self.fullscreenLeakedOverlayPanelIDs()
                    )
                    if self.tabStackOverviewController.isShowing
                        && self.tabStackOverviewController.openedByMissionControl {
                        self.handleMissionControlExitedForTabStackOverview()
                    }
                } else if self.wasDesktopExposureActive {
                    self.wasDesktopExposureActive = false
                    self.handleMissionControlExitedForTabStackOverview()
                    self.exposureRecoveryTask?.cancel()
                    self.exposureRecoveryTask = Task { @MainActor [weak self] in
                        // Wait for macOS Mission Control / Spaces exit animation to settle,
                        // re-read live AX geometry without discarding Bento/TabStack pane state,
                        // then re-enforce frames and bounded drift repair.
                        try? await Task.sleep(for: .milliseconds(160))
                        guard let self,
                              !Task.isCancelled,
                              !self.isDockDesktopExposureActive else {
                            return
                        }
                        await self.windowTracker.refreshAll()
                        _ = self.syncNativeFullscreenQuarantine(from: self.windowTracker.windows)
                        guard !self.isAnyDisplayOrFocusedWindowInNativeFullscreen() else {
                            return
                        }
                        guard self.shouldAutoRetileAnyActiveMonitor() else {
                            self.refreshNativeTabGroupStrips()
                            return
                        }
                        self.lastRequestedFrameByWindowID.removeAll()
                        let shouldActivateDockedTab = self.consumePendingOverviewDockedTabFocus()
                        await self.retileActiveStage(
                            forceInNativeMode: false,
                            recordUndo: false,
                            activateFocusedTab: shouldActivateDockedTab
                        )
                        await self.performBoundedDriftRepairIfNeeded()
                        if let pendingFloat = self.consumePendingOverviewFloatingSelection() {
                            await self.activateAndFocusWindow(pendingFloat.windowID)
                            self.stageManager.recordFocusedWindow(
                                pendingFloat.windowID,
                                inStageID: pendingFloat.stageID,
                                displayKey: pendingFloat.displayKey
                            )
                            self.presetPaneTabOverlayController.syncPanelZOrderRelativeToActiveWindows()
                        }
                    }
                } else {
                    // Settled out of `.nativeFullscreenTransition` without Mission Control / Dock exposure:
                    // keep Desktop tab bars live with zero extra sleep and zero full-app AX refresh.
                    if self.isStarted, !self.isAnyDisplayOrFocusedWindowInNativeFullscreen() {
                        self.presetPaneTabOverlayController.syncPanelZOrderRelativeToActiveWindows()
                        self.refreshNativeTabGroupStrips()
                        Task { @MainActor [weak self] in
                            await self?.performBoundedDriftRepairIfNeeded()
                        }
                    }
                }
            }
        }
        resources.setExposureObserver(token: exposureToken, provider: desktopExposureMonitor)

        bspResizeOverlayController.onDragBegan = { [weak self] splitID, _, _ in
            guard let self else { return }
            self.snapOverlayController.dismiss()
            self.bspInsertionOverlayController.dismiss()
            self.clearPendingSplitResizeSession(splitID: splitID)
            if !self.preferencesStore.ghostFramePreviewEnabled {
                self.beginLiveSplitResizeSessionIfNeeded(splitID: splitID, forceReset: true)
            }
        }

        bspResizeOverlayController.onDragChanged = { [weak self] splitID, newRatio in
            guard let self else { return }
            self.previewSplitResizeGhost(splitID: splitID, ratio: newRatio)
        }

        bspResizeOverlayController.onDragEnded = { [weak self] splitID, finalRatio in
            guard let self else { return }
            self.bspResizeGhostOverlayController.dismiss()
            Task { @MainActor [weak self] in
                await self?.commitSplitResize(splitID: splitID, ratio: finalRatio)
            }
        }

        presetPaneTabOverlayController.onSelectTab = { [weak self] paneID, index in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetSelectTab(paneID: paneID, index: index)
            }
        }

        presetPaneTabOverlayController.onTearOffTab = { [weak self] paneID, windowID in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetTearOffTab(paneID: paneID, windowID: windowID)
            }
        }

        presetPaneTabOverlayController.onTearOffTabs = { [weak self] paneID, windowIDs in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetTearOffTabs(paneID: paneID, windowIDs: windowIDs)
            }
        }

        presetPaneTabOverlayController.onLaunchAppInEmptyPane = { [weak self] paneID, bundleID in
            guard let self else { return }
            self.handlePresetLaunchApp(paneID: paneID, bundleID: bundleID)
        }

        presetPaneTabOverlayController.onMergeDrop = { [weak self] windowID, sourcePaneID, targetPaneID in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetMergeDrop(windowID: windowID, sourcePaneID: sourcePaneID, targetPaneID: targetPaneID)
            }
        }

        presetPaneTabOverlayController.onMergeTabsDrop = { [weak self] windowIDs, leadWindowID, sourcePaneID, targetPaneID in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetMergeDrop(
                    windowIDs: windowIDs,
                    leadWindowID: leadWindowID,
                    sourcePaneID: sourcePaneID,
                    targetPaneID: targetPaneID
                )
            }
        }

        presetPaneTabOverlayController.onOptionSwap = { [weak self] sourcePaneID, targetPaneID in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetOptionSwap(sourcePaneID: sourcePaneID, targetPaneID: targetPaneID)
            }
        }

        presetPaneTabOverlayController.onReorderTab = { [weak self] paneID, windowID, toIndex in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetReorderTab(paneID: paneID, windowID: windowID, toIndex: toIndex)
            }
        }

        presetPaneTabOverlayController.onReorderTabs = { [weak self] paneID, windowIDs, leadWindowID, toIndex in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetReorderTabs(
                    paneID: paneID,
                    windowIDs: windowIDs,
                    leadWindowID: leadWindowID,
                    toIndex: toIndex
                )
            }
        }

        presetPaneTabOverlayController.onSplitPane = { [weak self] paneID, axis in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetSplitPane(paneID: paneID, axis: axis)
            }
        }

        presetPaneTabOverlayController.onRemovePane = { [weak self] paneID in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetRemovePane(paneID: paneID)
            }
        }

        presetPaneTabOverlayController.onSelectPreset = { [weak self] presetID in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetSelectPreset(presetID)
            }
        }

        presetPaneTabOverlayController.onSelectCanvasBounds = { [weak self] paneID, canvasBounds in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetSelectCanvasBounds(paneID: paneID, canvasBounds: canvasBounds)
            }
        }

        presetPaneTabOverlayController.onToggleZoomPane = { [weak self] paneID in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetToggleZoomPane(paneID: paneID)
            }
        }

        presetPaneTabOverlayController.onContainerDragChanged = { [weak self] paneID, translation in
            self?.handlePresetContainerDragChanged(paneID: paneID, translation: translation)
        }

        presetPaneTabOverlayController.onContainerDragEnded = { [weak self] paneID, translation in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetContainerDragEnded(paneID: paneID, translation: translation)
            }
        }

        presetPaneTabOverlayController.onContainerDragAtPointChanged = { [weak self] paneID, translation, globalPoint, optionPressed in
            self?.handlePresetContainerDragChanged(
                paneID: paneID,
                translation: translation,
                globalAppKitPoint: globalPoint,
                optionPressed: optionPressed
            )
        }

        presetPaneTabOverlayController.onContainerDragAtPointEnded = { [weak self] paneID, translation, globalPoint, optionPressed in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetContainerDragEnded(
                    paneID: paneID,
                    translation: translation,
                    globalAppKitPoint: globalPoint,
                    optionPressed: optionPressed
                )
            }
        }

        presetPaneTabOverlayController.onContainerDoubleClick = { [weak self] paneID in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetContainerDoubleClick(paneID: paneID)
            }
        }

        presetPaneTabOverlayController.onCloseWindow = { [weak self] windowID in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                CompactHoverTooltipController.shared.dismiss()
                self.restoreTabStackAlphaAndUnhide(windowID)
                try? await self.windowAccessibility.closeWindow(windowID)
            }
        }

        presetPaneTabOverlayController.onClosePaneAllWindows = { [weak self] paneID, windowIDs in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                CompactHoverTooltipController.shared.dismiss()
                let resolvedContext = self.stageManager.activeStage.flatMap {
                    self.resolveOverlayPaneContext(overlayPaneID: paneID, active: $0)
                }
                for wid in windowIDs {
                    self.restoreTabStackAlphaAndUnhide(wid)
                    try? await self.windowAccessibility.closeWindow(wid)
                }
                await self.windowTracker.refreshNow()
                if let resolved = resolvedContext {
                    let effectiveMode = self.windowBehaviorRules.resolvedDisplayMode(
                        for: resolved.monitor.stableKey,
                        stageMode: resolved.stage.mode
                    )
                    if let config = self.resolvedPresetAndTabConfig(
                        for: resolved.stage,
                        displayKey: resolved.monitor.stableKey,
                        effectiveMode: effectiveMode
                    ), !config.preset.isLockedStructure, config.preset.rootNode.paneCount > 1 {
                        await self.handlePresetRemovePane(paneID: paneID)
                        return
                    }
                    self.dismissedEmptyTabStageDisplays.insert(resolved.sdKey)
                    if var paneMap = self.bentoPaneStatesByStageDisplay[resolved.sdKey],
                       var paneState = paneMap[resolved.realPaneID] {
                        paneState.windowIDs.removeAll { windowIDs.contains($0) }
                        paneState.mruWindowIDs.removeAll { windowIDs.contains($0) }
                        paneState.activeTabIndex = 0
                        paneState.syncLauncherState()
                        paneMap[resolved.realPaneID] = paneState
                        self.bentoPaneStatesByStageDisplay[resolved.sdKey] = paneMap
                    }
                }
                await self.retileActiveStage(forceInNativeMode: false, recordUndo: false)
            }
        }

        presetPaneTabOverlayController.onMinimizeWindow = { [weak self] windowID in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                CompactHoverTooltipController.shared.dismiss()
                self.clearTabStackTrackingForUserMinimize(windowID)
                // Immediately advance active tab in any Bento/Tabbed pane containing this window
                // so the pane switches to the next MRU tab without a blank gap before AX notifications arrive.
                for (sdKey, var paneMap) in self.bentoPaneStatesByStageDisplay {
                    var mutated = false
                    for (paneID, var paneState) in paneMap {
                        if paneState.removeWindowsWithMRUFallback([windowID]) {
                            paneMap[paneID] = paneState
                            mutated = true
                        }
                    }
                    if mutated {
                        self.bentoPaneStatesByStageDisplay[sdKey] = paneMap
                    }
                }
                await self.minimizeWindowViaAXThread(windowID)
                await self.windowTracker.refreshNow()
                await self.retileActiveStage(forceInNativeMode: false, recordUndo: false)
            }
        }

        presetPaneTabOverlayController.onMinimizePaneAllWindows = { [weak self] _, windowIDs in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                CompactHoverTooltipController.shared.dismiss()
                for wid in windowIDs {
                    self.restoreTabStackAlphaAndUnhide(wid)
                    await self.minimizeWindowViaAXThread(wid)
                }
                await self.windowTracker.refreshNow()
                await self.retileActiveStage(forceInNativeMode: false, recordUndo: false)
            }
        }

        presetPaneTabOverlayController.onSelectSnapZone = { [weak self] paneID, zone in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetSnapZone(paneID: paneID, zone: zone)
            }
        }

        presetPaneTabOverlayController.onToggleNativeFullscreen = { [weak self] windowID in
            guard let self else { return }
            Task { @MainActor [weak self] in
                _ = await self?.toggleWindowNativeFullscreen(windowID)
            }
        }

        presetPaneTabOverlayController.onQuitApp = { [weak self] windowID, relaunch in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handlePresetQuitApp(windowID: windowID, relaunch: relaunch)
            }
        }

        presetPaneTabOverlayController.onReflowAsGrid = { [weak self] in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.performReflowAsGrid()
            }
        }

        presetPaneTabOverlayController.onRaiseFloats = { [weak self] in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.performRaiseFloats()
            }
        }

        presetPaneTabOverlayController.onTabDualDragChanged = { [weak self] sourcePaneID, windowID, globalPoint, optionPressed in
            self?.handleTabDualDragChanged(
                sourcePaneID: sourcePaneID,
                windowID: windowID,
                globalAppKitPoint: globalPoint,
                optionPressed: optionPressed
            )
        }

        presetPaneTabOverlayController.onTabDualDragEnded = { [weak self] sourcePaneID, windowID, sourceIndex, translation, globalPoint, optionPressed in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handleTabDualDragEnded(
                    sourcePaneID: sourcePaneID,
                    windowID: windowID,
                    sourceIndex: sourceIndex,
                    translation: translation,
                    globalAppKitPoint: globalPoint,
                    optionPressed: optionPressed
                )
            }
        }

        presetPaneTabOverlayController.onTabsDualDragChanged = { [weak self] sourcePaneID, windowIDs, leadWindowID, globalPoint, optionPressed in
            self?.handleTabDualDragChanged(
                sourcePaneID: sourcePaneID,
                windowIDs: windowIDs,
                leadWindowID: leadWindowID,
                globalAppKitPoint: globalPoint,
                optionPressed: optionPressed
            )
        }

        presetPaneTabOverlayController.onTabsDualDragEnded = { [weak self] sourcePaneID, windowIDs, leadWindowID, sourceIndex, translation, globalPoint, optionPressed in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handleTabDualDragEnded(
                    sourcePaneID: sourcePaneID,
                    windowIDs: windowIDs,
                    leadWindowID: leadWindowID,
                    sourceIndex: sourceIndex,
                    translation: translation,
                    globalAppKitPoint: globalPoint,
                    optionPressed: optionPressed
                )
            }
        }

        presetPaneTabOverlayController.onTabDualDragCancel = { [weak self] in
            self?.stagesBarController.setExternalDropTarget(stageID: nil, optionShare: false)
            self?.presetPaneTabOverlayController.clearAllDropHighlights()
            self?.tabStackDropOverlayController.dismiss()
        }

        snapWheelController.configurationTransform = { [weak self] baseConfig in
            guard let self else { return baseConfig }
            return self.injectedLiveStagesConfiguration(from: baseConfig, monitor: nil, targetWindowID: nil)
        }
        snapWheelController.contextConfigurationTransform = { [weak self] baseConfig, monitor, targetWindowID in
            guard let self else { return baseConfig }
            return self.injectedLiveStagesConfiguration(from: baseConfig, monitor: monitor, targetWindowID: targetWindowID)
        }
        snapWheelController.tabStackPreviewFrameProvider = { [weak self] action, targetWindowID, monitor in
            guard let self, let monitor else { return nil }
            return self.tabStackPreviewFrame(for: action, targetWindowID: targetWindowID, monitor: monitor)
        }
        snapWheelController.viewModel.shortcutLookup = { [weak self] target in
            self?.shortcutCombo(for: target)
        }
        presetPaneTabOverlayController.onWindowBehavior = { [weak self] windowID in
            self?.presentWindowBehaviorPopover(for: windowID, anchorPoint: nil, monitor: nil)
        }
        presetPaneTabOverlayController.onShowInStages = { [weak self] windowID in
            self?.presentWindowStagesPicker(for: windowID, anchorAppKitPoint: nil)
        }
        presetPaneTabOverlayController.onRemoveFromCurrentStage = { [weak self] windowID in
            guard let self else { return }
            let tracked = self.windowTracker.window(for: windowID)
            let displayKey: String? = tracked?.displayStableKey
                ?? tracked.flatMap { self.resolvedMonitor(for: $0, in: self.activeNonMirroredMonitors())?.stableKey }
                ?? self.stageManager.stageContaining(windowID: windowID)?.windowRecords[windowID]?.displayKey
            let displayCandidateID = displayKey.flatMap { self.stageManager.activeStageID(forDisplayKey: $0) }
            let currentStageID: StageID? = {
                if let displayCandidateID,
                   let stage = self.stageManager.stage(for: displayCandidateID),
                   stage.windows.contains(windowID) {
                    return displayCandidateID
                }
                for stageID in self.stageManager.activeStageIDByDisplay.values {
                    if let stage = self.stageManager.stage(for: stageID),
                       stage.windows.contains(windowID) {
                        return stageID
                    }
                }
                return displayCandidateID ?? self.stageManager.activeStageID
            }()
            guard let currentStageID else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await self.stageManager.removeWindow(windowID, fromStageID: currentStageID)
                } catch {
                    OpenStageLog.stage.debug(
                        "Cannot remove window \(windowID.rawValue) from stage \(currentStageID.rawValue): \(error.localizedDescription)"
                    )
                }
            }
        }
        presetPaneTabOverlayController.onToggleVerticalTabs = { [weak self] paneID in
            guard let self else { return }
            let currentPlacement = self.presetPaneTabOverlayController.activeModels[paneID]?.placement
                ?? self.preferencesStore.bentoTabBarPlacement
            if currentPlacement == .left || currentPlacement == .right {
                self.preferencesStore.bentoTabBarPlacement = .top
                self.preferencesStore.bentoSinglePaneVerticalTabs = false
            } else {
                self.preferencesStore.bentoTabBarPlacement = .left
            }
            self.syncPresetTabOverlayAppearance()
            self.lastRetileStructureSignature = nil
            Task { @MainActor [weak self] in
                await self?.retileActiveStage(forceInNativeMode: false, recordUndo: false)
            }
        }
        presetPaneTabOverlayController.onSetTabBarPlacement = { [weak self] placement in
            guard let self else { return }
            self.preferencesStore.bentoTabBarPlacement = placement
            if placement == .top || placement == .bottom {
                self.preferencesStore.bentoSinglePaneVerticalTabs = false
            }
            self.syncPresetTabOverlayAppearance()
            self.lastRetileStructureSignature = nil
            Task { @MainActor [weak self] in
                await self?.retileActiveStage(forceInNativeMode: false, recordUndo: false)
            }
        }
        presetPaneTabOverlayController.onToggleVerticalRailCompact = { [weak self] _ in
            guard let self else { return }
            self.preferencesStore.bentoTabBarDisplayMode =
                (self.preferencesStore.bentoTabBarDisplayMode == .iconsOnly) ? .iconAndTitle : .iconsOnly
            self.syncPresetTabOverlayAppearance()
            self.lastRetileStructureSignature = nil
            Task { @MainActor [weak self] in
                await self?.retileActiveStage(forceInNativeMode: false, recordUndo: false)
            }
        }
        nativeTabGroupStripOverlayController.onWindowBehavior = { [weak self] windowID in
            self?.presentWindowBehaviorPopover(for: windowID, anchorPoint: nil, monitor: nil)
        }
        stagesBarController.onWindowBehavior = { [weak self] windowID in
            self?.presentWindowBehaviorPopover(for: windowID, anchorPoint: nil, monitor: nil)
        }
        stagesBarController.isNativeFullscreenActiveProvider = { [weak self] in
            self?.isAnyDisplayOrFocusedWindowInNativeFullscreen() ?? false
        }
        menuBarManager.isNativeFullscreenActiveProvider = { [weak self] in
            self?.isAnyDisplayOrFocusedWindowInNativeFullscreen() ?? false
        }
    }

    private static let twoRingMaximizeSectorID = UUID(uuidString: "51000000-0000-4000-8000-000000000101")!
    private static let twoRingWindowControlSectorID = UUID(uuidString: "51000000-0000-4000-8000-000000000103")!
    private static let twoRingWindowModesSectorID = UUID(uuidString: "51000000-0000-4000-8000-000000000108")!

    func shortcutCombo(for target: SnapWheelActionTarget) -> ShortcutKeyCombo? {
        let action: ShortcutAction?
        switch target {
        case let .snapZone(zone):
            action = zone.shortcutAction
        case let .shortcut(shortcutAction):
            action = shortcutAction
        case .bentoPreset:
            action = .setModeBentoBox
        case .togglePaneZoom, .toggleNativeFullscreen:
            action = nil
        case .moveToStage, .switchStage, .userAction, .moveToPane, .moveToDisplay, .openWindowBehaviorPopover, .openWindowStagesPicker, .submenuOnly:
            action = nil
        }
        guard let action else { return nil }
        let preset = shortcutPresetStore.loadActivePreset()
        return preset.bindings.first(where: { $0.action == action && $0.isEnabled })?.combo
    }

    func presentWindowBehaviorPopover(
        for windowID: WindowID,
        anchorPoint: CGPoint?,
        monitor: MonitorSnapshot?
    ) {
        let info = windowBehaviorCandidate(for: windowID)
        let tracked = windowTracker.window(for: windowID)
        let resolvedMon = monitor ?? info?.monitor ?? activeMonitor(for: windowID)
        let stage = resolvedDisplayScopedStage(forDisplayKey: resolvedMon?.stableKey, windowID: windowID) ?? info?.stage
        let record = stage?.windowRecords[windowID]
            ?? stageManager.stageContaining(windowID: windowID)?.windowRecords[windowID]
            ?? stageManager.activeStage?.windowRecords[windowID]
        let fallbackBundleID: String? = tracked?.bundleIdentifier ?? record?.bundleIdentifier
        let fallbackTitle: String = tracked?.title ?? record?.title ?? ""
        let fallbackDisplayKey: String? = tracked?.displayStableKey ?? record?.displayKey
        let candidate: WindowLayoutCandidate
        if let existingCandidate = info?.candidate {
            candidate = existingCandidate
        } else {
            candidate = WindowLayoutCandidate(
                windowID: windowID,
                pid: tracked?.pid ?? record?.pid ?? 0,
                bundleIdentifier: fallbackBundleID,
                appName: tracked?.appName ?? record?.appName,
                title: fallbackTitle,
                displayStableKey: fallbackDisplayKey,
                isMinimized: tracked?.isMinimized ?? false,
                isFullscreen: tracked?.isFullscreen ?? false,
                isHiddenByApp: tracked?.isHiddenByApp ?? false
            )
        }
        let stageMode = stage?.mode ?? preferencesStore.defaultWindowMode
        let effectiveMode = resolvedMon.map {
            windowBehaviorRules.resolvedDisplayMode(for: $0.stableKey, stageMode: stageMode)
        } ?? stageMode
        let inspection = windowBehaviorRules.inspectBehavior(
            for: candidate,
            stageMode: effectiveMode,
            displayStableKey: resolvedMon?.stableKey
        )
        let context = WindowBehaviorTargetContext(
            windowID: windowID,
            title: fallbackTitle,
            bundleIdentifier: fallbackBundleID,
            appName: tracked?.appName ?? record?.appName,
            inspection: inspection
        )
        let fallbackAnchor: CGPoint = {
            if runtimeConfiguration.orderPanelsOnScreen {
                let mouse = NSEvent.mouseLocation
                if mouse.x.isFinite, mouse.y.isFinite {
                    return mouse
                }
            }
            if let vf = resolvedMon?.appKitVisibleFrame {
                return CGPoint(x: vf.midX, y: vf.midY)
            }
            return CGPoint(x: 400, y: 400)
        }()
        windowBehaviorPopoverController.show(
            context: context,
            anchorAppKitPoint: anchorPoint ?? fallbackAnchor,
            monitor: resolvedMon,
            language: preferencesStore.languageOverride
        )
    }

    func reconcileAfterWindowBehaviorRuleChange() async {
        for tracked in windowTracker.windows {
            let decision = windowBehaviorDecision(for: tracked.windowID)
            if decision?.isTileEligible == false {
                restoreTabStackAlphaAndUnhide(tracked.windowID, respectAlphaStash: true)
                let ruleGroupPartners = removeWindowFromNativeTabGroup(
                    tracked.windowID,
                    asClosed: false,
                    applyPartnerFramesImmediately: false
                )
                if !ruleGroupPartners.isEmpty {
                    await applyTargetFrames(ruleGroupPartners)
                }
                for (sdKey, var paneMap) in bentoPaneStatesByStageDisplay {
                    var modified = false
                    for (paneID, var paneState) in paneMap where paneState.windowIDs.contains(tracked.windowID) {
                        paneState.removeWindowsWithMRUFallback([tracked.windowID])
                        paneMap[paneID] = paneState
                        modified = true
                    }
                    if modified {
                        bentoPaneStatesByStageDisplay[sdKey] = paneMap
                    }
                }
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

    func injectedLiveStagesConfiguration(
        from base: SnapWheelConfiguration,
        monitor: MonitorSnapshot? = nil,
        targetWindowID: WindowID? = nil
    ) -> SnapWheelConfiguration {
        let stages = stageManager.stages
        var updated = base
        let lang = preferencesStore.languageOverride
        let activeStageID = stageManager.activeStageID
        let resolvedWID = targetWindowID ?? activeFocusedWindowID()
        let monitors = activeNonMirroredMonitors()
        let resolvedMon = monitor
            ?? resolvedWID.flatMap { activeMonitor(for: $0) }
            ?? monitors.first
        let stageForMon = resolvedDisplayScopedStage(forDisplayKey: resolvedMon?.stableKey, windowID: resolvedWID)
        let effectiveMode: DefaultWindowMode = resolvedMon.map { mon in
            windowBehaviorRules.resolvedDisplayMode(
                for: mon.stableKey,
                stageMode: stageForMon?.mode ?? preferencesStore.defaultWindowMode
            )
        } ?? stageForMon?.mode ?? preferencesStore.defaultWindowMode

        // Feature #17: Merged `Send to…` (Stages + Multi-display targets)
        if let moveIdx = updated.outerSectors.firstIndex(where: { $0.id == SnapWheelConfiguration.moveToStageSubmenuSectorID }) {
            let sendToTitle = L10n.string("snapwheel.sector.send_to", language: lang, fallback: "Send to…")
            updated.outerSectors[moveIdx].label = sendToTitle
            updated.outerSectors[moveIdx].localizationKeyOverride = "snapwheel.sector.send_to"

            var subItems: [SnapWheelSector] = []
            let includeDisplays = monitors.count > 1
            let displayBudget = includeDisplays ? min(monitors.count, 4) : 0

            if !stages.isEmpty {
                subItems.append(
                    SnapWheelSector(
                        id: UUID(uuidString: "52000000-0000-4000-8000-000000000001")!,
                        orderIndex: subItems.count,
                        label: L10n.string("snapwheel.sector.next_stage", language: lang, fallback: "Next Stage"),
                        iconName: "arrow.right.circle",
                        action: .shortcut(.moveFocusedWindowToNextStage),
                        localizationKeyOverride: "snapwheel.sector.next_stage"
                    )
                )
                subItems.append(
                    SnapWheelSector(
                        id: UUID(uuidString: "52000000-0000-4000-8000-000000000002")!,
                        orderIndex: subItems.count,
                        label: L10n.string("snapwheel.sector.prev_stage", language: lang, fallback: "Previous Stage"),
                        iconName: "arrow.left.circle",
                        action: .shortcut(.moveFocusedWindowToPreviousStage),
                        localizationKeyOverride: "snapwheel.sector.prev_stage"
                    )
                )

                let showInStagesBudget = stages.count > 1 ? 1 : 0
                let maxStageItems = max(1, SnapWheelConfiguration.maxSubItemCount - 3 - displayBudget - showInStagesBudget)
                for (offset, stage) in stages.prefix(maxStageItems).enumerated() {
                    subItems.append(
                        SnapWheelSector(
                            id: stage.id.rawValue,
                            orderIndex: subItems.count,
                            label: stage.name,
                            iconName: offset < 9 ? "\(offset + 1).circle" : "arrow.right.square",
                            action: .moveToStage(stageID: stage.id, label: stage.name)
                        )
                    )
                }
            }
            subItems.append(
                SnapWheelSector(
                    id: UUID(uuidString: "52000000-0000-4000-8000-000000000003")!,
                    orderIndex: subItems.count,
                    label: "New Stage",
                    iconName: "plus.circle",
                    action: .shortcut(.moveFocusedWindowToNewStage),
                    localizationKeyOverride: "snapwheel.sector.new_stage"
                )
            )
            if stages.count > 1 {
                subItems.append(
                    SnapWheelSector(
                        id: UUID(uuidString: "52000000-0000-4000-8000-000000000007")!,
                        orderIndex: subItems.count,
                        label: L10n.string("window_stages.menu_item", language: lang),
                        iconName: "square.on.square",
                        action: .openWindowStagesPicker,
                        localizationKeyOverride: "window_stages.menu_item"
                    )
                )
            }
            if includeDisplays {
                let currentDisplayKey = resolvedWID.flatMap { activeMonitor(for: $0)?.stableKey } ?? resolvedMon?.stableKey
                for (dispOffset, mon) in monitors.prefix(displayBudget).enumerated() {
                    let displayTitle = (mon.nickname?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                        ? mon.nickname!
                        : mon.localizedName
                    let isSameDisplay = (currentDisplayKey != nil && mon.stableKey == currentDisplayKey)
                    let displayItemUUID = UUID(
                        uuidString: String(format: "52000000-0000-4000-8000-0000000003%02d", dispOffset + 1)
                    ) ?? UUID()
                    subItems.append(
                        SnapWheelSector(
                            id: displayItemUUID,
                            orderIndex: subItems.count,
                            label: displayTitle,
                            iconName: mon.isMain ? "display" : "rectangle.on.rectangle",
                            action: .moveToDisplay(displayKey: mon.stableKey, label: displayTitle),
                            isEnabled: !isSameDisplay,
                            disabledReason: isSameDisplay
                                ? L10n.string("snapwheel.disabled.same_display", language: lang, fallback: "Already on this display")
                                : nil
                        )
                    )
                }
            }
            updated.outerSectors[moveIdx].subItems = Array(subItems.prefix(SnapWheelConfiguration.maxSubItemCount))
        }

        // Ensure `Window Behavior…` is available inside `Window…` even on empty or upgraded configs.
        if let windowIdx = updated.outerSectors.firstIndex(where: { $0.id == Self.twoRingWindowControlSectorID }) {
            var windowSubItems = updated.outerSectors[windowIdx].subItems
            let windowBehaviorActionID = UUID(uuidString: "51000000-0000-4000-8000-000000001034")!
            if !windowSubItems.contains(where: { $0.action == .openWindowBehaviorPopover }),
               windowSubItems.count < SnapWheelConfiguration.maxSubItemCount {
                let behaviorTitle = L10n.string("window_behavior.menu_item", language: lang, fallback: "Window Behavior…")
                windowSubItems.append(
                    SnapWheelSector(
                        id: windowBehaviorActionID,
                        orderIndex: windowSubItems.count,
                        label: behaviorTitle,
                        iconName: "slider.horizontal.3",
                        action: .openWindowBehaviorPopover,
                        localizationKeyOverride: "window_behavior.menu_item"
                    )
                )
            }
            updated.outerSectors[windowIdx].subItems = windowSubItems
        }

        // Feature #16: TabStack Context Adaptation (only unmodified default twoRingPreset sectors; user-customized slots untouched)
        if effectiveMode == .tabbedLayout {
            let defaultInnerSectors = SnapWheelConfiguration.twoRingPreset.sectors
            if updated.sectors.count == defaultInnerSectors.count {
                let directions: [(dir: TabStackDirection, icon: String, key: String, fallback: String)] = [
                    (.north, "arrow.up", "snapwheel.direction.north", "Move Up"),
                    (.northEast, "arrow.up.right", "snapwheel.direction.north_east", "Move Up-Right"),
                    (.east, "arrow.right", "snapwheel.direction.east", "Move Right"),
                    (.southEast, "arrow.down.right", "snapwheel.direction.south_east", "Move Down-Right"),
                    (.south, "arrow.down", "snapwheel.direction.south", "Move Down"),
                    (.southWest, "arrow.down.left", "snapwheel.direction.south_west", "Move Down-Left"),
                    (.west, "arrow.left", "snapwheel.direction.west", "Move Left"),
                    (.northWest, "arrow.up.left", "snapwheel.direction.north_west", "Move Up-Left")
                ]
                let isTargetFloating: Bool = {
                    guard let wid = resolvedWID, let tracked = windowTracker.window(for: wid) else {
                        return false
                    }
                    let decision = windowBehaviorRules.evaluate(
                        WindowLayoutCandidate(trackedWindow: tracked),
                        stageMode: effectiveMode,
                        displayStableKey: resolvedMon?.stableKey
                    )
                    return !decision.isTileEligible
                }()
                let floatReason = L10n.string(
                    "snapwheel.disabled.window_floating",
                    language: lang,
                    fallback: "Window is floating"
                )
                let noNeighborReason = L10n.string(
                    "snapwheel.disabled.no_adjacent_pane",
                    language: lang,
                    fallback: "No pane in that direction"
                )

                for idx in 0..<defaultInnerSectors.count {
                    var sector = updated.sectors[idx]
                    let baseline = defaultInnerSectors[idx]
                    let isUnmodifiedTwoRingSlot = sector.id == baseline.id
                        && sector.action == baseline.action
                        && sector.label == baseline.label
                        && sector.effectiveSymbolName == baseline.effectiveSymbolName
                        && sector.subItems.isEmpty
                    guard isUnmodifiedTwoRingSlot else {
                        continue
                    }

                    let spec = directions[idx]
                    sector.action = .moveToPane(direction: spec.dir)
                    sector.iconName = spec.icon
                    sector.label = L10n.string(spec.key, language: lang, fallback: spec.fallback)
                    sector.localizationKeyOverride = spec.key
                    if isTargetFloating {
                        sector.isEnabled = false
                        sector.disabledReason = floatReason
                    } else if let mon = resolvedMon {
                        let hasNeighbor = tabStackPreviewFrame(
                            for: .moveToPane(direction: spec.dir),
                            targetWindowID: resolvedWID,
                            monitor: mon
                        ) != nil
                        sector.isEnabled = hasNeighbor
                        sector.disabledReason = hasNeighbor ? nil : noNeighborReason
                    } else {
                        sector.isEnabled = false
                        sector.disabledReason = noNeighborReason
                    }
                    updated.sectors[idx] = sector
                }
            }

            let defaultMaximizeSector = SnapWheelConfiguration.twoRingPreset.outerSectors.first
            if let defaultMax = defaultMaximizeSector,
               let zoomIdx = updated.outerSectors.firstIndex(where: {
                   $0.id == Self.twoRingMaximizeSectorID
                       && $0.action == defaultMax.action
                       && $0.label == defaultMax.label
                       && $0.effectiveSymbolName == defaultMax.effectiveSymbolName
               }) {
                let isZoomed: Bool = {
                    guard let stageID = stageForMon?.id ?? activeStageID,
                          let monKey = resolvedMon?.stableKey else {
                        return false
                    }
                    return zoomedPaneIDByStageDisplay[StageDisplayKey(stageID: stageID, displayKey: monKey)] != nil
                }()
                let zoomKey = isZoomed ? "snapwheel.action.restore_pane" : "snapwheel.action.zoom_pane"
                let zoomTitle = L10n.string(zoomKey, language: lang, fallback: isZoomed ? "Restore Pane" : "Zoom Pane")
                var zoomSector = updated.outerSectors[zoomIdx]
                zoomSector.action = .togglePaneZoom
                zoomSector.iconName = isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
                zoomSector.label = zoomTitle
                zoomSector.localizationKeyOverride = zoomKey
                updated.outerSectors[zoomIdx] = zoomSector
            }
        }

        // Orthogonal Maximize / Full Screen / Stretch / Center submenu on tile 0 (zero overlap with other tiles).
        let defaultMaximizeSector = SnapWheelConfiguration.twoRingPreset.outerSectors.first
        if let defaultMax = defaultMaximizeSector,
           let maxIdx = updated.outerSectors.firstIndex(where: { $0.id == Self.twoRingMaximizeSectorID }),
           updated.outerSectors[maxIdx].subItems.isEmpty
               || updated.outerSectors[maxIdx].subItems.contains(where: { $0.action == .toggleNativeFullscreen }) {
            let primarySubItem: SnapWheelSector
            if effectiveMode == .tabbedLayout {
                primarySubItem = SnapWheelSector(
                    id: UUID(uuidString: "52000000-0000-4000-8000-000000000111")!,
                    orderIndex: 0,
                    label: updated.outerSectors[maxIdx].label,
                    iconName: updated.outerSectors[maxIdx].effectiveSymbolName,
                    action: .togglePaneZoom,
                    localizationKeyOverride: updated.outerSectors[maxIdx].localizationKeyOverride
                )
            } else {
                primarySubItem = SnapWheelSector(
                    id: UUID(uuidString: "52000000-0000-4000-8000-000000000111")!,
                    orderIndex: 0,
                    label: L10n.string("snapwheel.action.fill_desktop", language: lang, fallback: "Fill Desktop"),
                    iconName: defaultMax.effectiveSymbolName,
                    action: .snapZone(.maximize),
                    localizationKeyOverride: "snapwheel.action.fill_desktop"
                )
            }
            let almostMaxItem = SnapWheelSector(
                id: UUID(uuidString: "52000000-0000-4000-8000-000000000113")!,
                orderIndex: 1,
                label: L10n.string("snapwheel.sector.almost_max", language: lang, fallback: "Almost Max"),
                iconName: SnapZone.almostMaximize.symbolName,
                action: .snapZone(.almostMaximize),
                localizationKeyOverride: "snapwheel.sector.almost_max"
            )
            let centerItem = SnapWheelSector(
                id: UUID(uuidString: "52000000-0000-4000-8000-000000000114")!,
                orderIndex: 2,
                label: L10n.string("snap_zone.center", language: lang, fallback: "Center"),
                iconName: SnapZone.center.symbolName,
                action: .snapZone(.center),
                localizationKeyOverride: "snap_zone.center"
            )
            let nativeFullscreenItem = SnapWheelSector(
                id: UUID(uuidString: "52000000-0000-4000-8000-000000000112")!,
                orderIndex: 3,
                label: L10n.string("snapwheel.action.native_fullscreen", language: lang, fallback: "macOS Full Screen"),
                iconName: "macwindow.on.rectangle",
                action: .toggleNativeFullscreen,
                localizationKeyOverride: "snapwheel.action.native_fullscreen"
            )
            updated.outerSectors[maxIdx].subItems = [primarySubItem, almostMaxItem, centerItem, nativeFullscreenItem]
        }

        let maxStageSwitchItems = max(1, SnapWheelConfiguration.maxSubItemCount - 3)
        let currentStageIDForMon = resolvedMon.flatMap { stageManager.activeStage(forDisplayKey: $0.stableKey)?.id }
            ?? stageForMon?.id
            ?? activeStageID
        if let switchIdx = updated.outerSectors.firstIndex(where: { $0.id == SnapWheelConfiguration.switchStageSubmenuSectorID }) {
            var subItems: [SnapWheelSector] = []
            if !stages.isEmpty {
                for (offset, stage) in stages.prefix(maxStageSwitchItems).enumerated() {
                    let isCurrent = stage.id == currentStageIDForMon
                    subItems.append(
                        SnapWheelSector(
                            id: stage.id.rawValue,
                            orderIndex: subItems.count,
                            label: isCurrent ? "• \(stage.name)" : stage.name,
                            iconName: isCurrent ? "checkmark.circle.fill" : (offset < 9 ? "\(offset + 1).circle" : "square.stack.3d.up"),
                            action: .switchStage(stageID: stage.id, label: stage.name)
                        )
                    )
                }
                subItems.append(
                    SnapWheelSector(
                        id: UUID(uuidString: "52000000-0000-4000-8000-000000000004")!,
                        orderIndex: subItems.count,
                        label: L10n.string("snapwheel.sector.next_stage", language: lang, fallback: "Next Stage"),
                        iconName: "arrow.right.circle",
                        action: .shortcut(.nextStage),
                        localizationKeyOverride: "snapwheel.sector.next_stage"
                    )
                )
                subItems.append(
                    SnapWheelSector(
                        id: UUID(uuidString: "52000000-0000-4000-8000-000000000005")!,
                        orderIndex: subItems.count,
                        label: L10n.string("snapwheel.sector.prev_stage", language: lang, fallback: "Previous Stage"),
                        iconName: "arrow.left.circle",
                        action: .shortcut(.previousStage),
                        localizationKeyOverride: "snapwheel.sector.prev_stage"
                    )
                )
            }
            subItems.append(
                SnapWheelSector(
                    id: UUID(uuidString: "52000000-0000-4000-8000-000000000006")!,
                    orderIndex: subItems.count,
                    label: L10n.string("snapwheel.sector.new_stage", language: lang, fallback: "New Stage"),
                    iconName: "plus.circle",
                    action: .shortcut(.createStage),
                    localizationKeyOverride: "snapwheel.sector.new_stage"
                )
            )
            updated.outerSectors[switchIdx].subItems = subItems
        }

        let windowModesSectorID = Self.twoRingWindowModesSectorID
        if let modeIdx = updated.outerSectors.firstIndex(where: { $0.id == windowModesSectorID }) {
            let activeMode = effectiveMode
            let assignedPresetID = (stageForMon?.id ?? activeStageID).flatMap { tabbedPresetStore.assignedPresetID(for: $0) }
                ?? tabbedPresetStore.allPresets().first?.id
            let modeKey: String = switch effectiveMode {
            case .native: "mode.native"
            case .bentoBox: "mode.bento_box"
            case .tabbedLayout: "mode.tabstack"
            }
            let modeDisplayName = L10n.string(modeKey, language: lang)
            let baseModesTitle = L10n.string("snapwheel.sector.layout_presets_menu", language: lang, fallback: "Layout & Presets…")
            updated.outerSectors[modeIdx].label = "\(baseModesTitle) (\(modeDisplayName))"
            updated.outerSectors[modeIdx].localizationKeyOverride = "compound:snapwheel.sector.layout_presets_menu|\(modeKey)"

            var subItems: [SnapWheelSector] = [
                SnapWheelSector(
                    id: UUID(uuidString: "51000000-0000-4000-8000-000000001081")!,
                    orderIndex: 0,
                    label: L10n.string("mode.native", language: lang, fallback: "macOS Native"),
                    iconName: activeMode == .native ? "checkmark.circle.fill" : "macwindow",
                    action: .shortcut(.setModeNative),
                    localizationKeyOverride: "mode.native"
                ),
                SnapWheelSector(
                    id: UUID(uuidString: "51000000-0000-4000-8000-000000001082")!,
                    orderIndex: 1,
                    label: L10n.string("mode.bento_box", language: lang, fallback: "TileGrid"),
                    iconName: activeMode == .bentoBox ? "checkmark.circle.fill" : "rectangle.grid.2x2",
                    action: .shortcut(.setModeBentoBox),
                    localizationKeyOverride: "mode.bento_box"
                ),
                SnapWheelSector(
                    id: UUID(uuidString: "51000000-0000-4000-8000-000000001083")!,
                    orderIndex: 2,
                    label: L10n.string("mode.tabstack", language: lang, fallback: "TabStack"),
                    iconName: activeMode == .tabbedLayout ? "checkmark.circle.fill" : "rectangle.topthird.inset.filled",
                    action: .shortcut(.setModeTabbedLayout),
                    localizationKeyOverride: "mode.tabstack"
                ),
                SnapWheelSector(
                    id: UUID(uuidString: "51000000-0000-4000-8000-000000001085")!,
                    orderIndex: 3,
                    label: L10n.string("snapwheel.sector.retile", language: lang, fallback: "Retile"),
                    iconName: "arrow.triangle.2.circlepath",
                    action: .shortcut(.retileStage),
                    localizationKeyOverride: "snapwheel.sector.retile"
                )
            ]

            let remainingSlots = max(0, SnapWheelConfiguration.maxSubItemCount - subItems.count)
            for preset in tabbedPresetStore.allPresets().prefix(remainingSlots) {
                let isAssigned = preset.id == assignedPresetID
                let displayName = L10n.localizedPresetName(id: preset.id, fallbackName: preset.name, language: lang)
                subItems.append(
                    SnapWheelSector(
                        id: preset.id,
                        orderIndex: subItems.count,
                        label: isAssigned ? "• \(displayName)" : displayName,
                        iconName: isAssigned ? "checkmark.circle.fill" : "rectangle.grid.2x2",
                        action: .bentoPreset(presetID: preset.id, label: displayName)
                    )
                )
            }
            updated.outerSectors[modeIdx].subItems = subItems
        }

        return updated
    }

    // MARK: - M4 Feature #22 / #23 / #24 Coordinators

    @discardableResult
    public func presentWindowStagesPicker(
        for windowID: WindowID,
        anchorAppKitPoint: CGPoint?
    ) -> Bool {
        let stages = stageManager.stages
        guard !stages.isEmpty else { return false }
        let tracked = windowTracker.window(for: windowID)
        let resolvedMon = activeMonitor(for: windowID)
        let stage = resolvedDisplayScopedStage(forDisplayKey: resolvedMon?.stableKey, windowID: windowID)
        let record = stage?.windowRecords[windowID]
            ?? stageManager.stageContaining(windowID: windowID)?.windowRecords[windowID]
            ?? stageManager.activeStage?.windowRecords[windowID]
        let rawTitle = tracked?.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle: String = {
            if let rawTitle, !rawTitle.isEmpty { return rawTitle }
            if let appName = tracked?.appName ?? record?.appName, !appName.isEmpty { return appName }
            return String(
                format: L10n.string("common.window_number", language: preferencesStore.languageOverride),
                windowID.rawValue
            )
        }()
        let assignedIDs = Set(stageManager.stagesContaining(windowID: windowID).map(\.id))
        let showInAll = stageManager.isWindowShownInAllStages(windowID)
        let ineligibility = stageManager.stageSharingIneligibility(for: windowID)

        windowStagesPickerController.show(
            windowID: windowID,
            windowTitle: resolvedTitle,
            stages: stages,
            assignedStageIDs: assignedIDs,
            showInAllStages: showInAll,
            ineligibility: ineligibility,
            anchorAppKitPoint: anchorAppKitPoint,
            language: preferencesStore.languageOverride,
            onApply: { [weak self] selectedIDs, applyAllStages in
                guard let self else { return }
                let orderedIDs = self.stageManager.stages
                    .map(\.id)
                    .filter { selectedIDs.contains($0) }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        try await self.stageManager.setWindowStages(
                            windowID,
                            stageIDs: orderedIDs,
                            showInAllStages: applyAllStages
                        )
                    } catch {
                        OpenStageLog.stage.debug(
                            "Cannot update stages for window \(windowID.rawValue): \(error.localizedDescription)"
                        )
                    }
                    self.stagesBarController.rebuildCards()
                    self.menuBarManager.refresh()
                }
            }
        )
        return windowStagesPickerController.isShowing
    }

    @discardableResult
    public func captureSavedWorkspace(name: String) async -> SavedSetupRecord? {
        let monitors = activeNonMirroredMonitors()
        var capturedDenied: [String] = []
        do {
            let record = try await savedSetupLibrary.captureCurrentSetup(
                name: name,
                stageCoordinator: stageManager,
                topologyProvider: monitorManager,
                windowTracker: windowTracker,
                browserScripting: browserTabScripting,
                missingDisplayPolicy: preferencesStore.workspaceDefaultMissingDisplayPolicy,
                includeBrowserTabs: preferencesStore.workspaceRestoreBrowserTabs,
                paneLayoutProvider: { [weak self] stageID in
                    self?.capturedPaneRecords(forStageID: stageID, monitors: monitors) ?? []
                },
                onCaptureBrowserOutcomes: { outcomes in
                    capturedDenied = WorkspaceRestoreEngine.deniedAutomationBundleIDs(from: outcomes)
                }
            )
            settingsViewModel.setDeniedBrowserAutomationBundleIDs(
                capturedDenied,
                setupID: capturedDenied.isEmpty ? nil : record.id
            )
            syncSavedWorkspaceHotkeys()
            return record
        } catch {
            OpenStageLog.continuity.warning("Capture workspace failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func capturedPaneRecords(
        forStageID stageID: StageID,
        monitors: [MonitorSnapshot]
    ) -> [SavedSetupPaneRecord] {
        guard let stage = stageManager.stage(for: stageID),
              let presetID = tabbedPresetStore.assignedPresetID(for: stageID)
                ?? lastKnownBentoPresetIDByStage[stageID]
                ?? tabbedPresetStore.allPresets().first?.id,
              let preset = tabbedPresetStore.preset(id: presetID) else {
            return []
        }
        var indexByWindowID: [WindowID: Int] = [:]
        var nextIndex = 0
        for wid in stage.windows {
            let bundleID = windowTracker.window(for: wid)?.bundleIdentifier
                ?? stage.windowRecords[wid]?.bundleIdentifier
                ?? ""
            guard !bundleID.isEmpty else { continue }
            indexByWindowID[wid] = nextIndex
            nextIndex += 1
        }
        let targetMonitors = monitors.filter { mon in
            let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: stage.mode)
            return effectiveMode == .tabbedLayout || effectiveMode == .bentoBox
        }
        guard !targetMonitors.isEmpty else { return [] }
        var result: [SavedSetupPaneRecord] = []
        for monitor in targetMonitors {
            let sdKey = StageDisplayKey(stageID: stageID, displayKey: monitor.stableKey)
            let paneStates = bentoPaneStatesByStageDisplay[sdKey] ?? bentoSolver.initialPaneStates(for: preset)
            let (safeArea, gap) = effectiveLayoutSafeArea(for: monitor)
            let solved = bentoSolver.solve(
                preset: preset,
                in: safeArea,
                gap: gap,
                paneStates: paneStates
            )
            for pane in solved.panes {
                let indices = pane.runtime.windowIDs.compactMap { indexByWindowID[$0] }
                result.append(
                    SavedSetupPaneRecord(
                        id: pane.id,
                        title: pane.runtime.title,
                        displayKey: monitor.stableKey,
                        windowIndices: indices,
                        activeTabIndex: pane.runtime.activeTabIndex
                    )
                )
            }
        }
        return result
    }

    @discardableResult
    public func restoreSavedWorkspace(id: UUID) async -> WorkspaceRestoreResult? {
        guard let setup = savedSetupLibrary.setup(id: id) else { return nil }
        let lang = preferencesStore.languageOverride
        workspaceRestoreEngine.onProgress = { [weak self] progress in
            self?.workspaceRestoreHUDController.updateProgress(progress, language: lang)
        }
        do {
            let result = try await workspaceRestoreEngine.restore(
                setup,
                missingDisplayPolicyOverride: setup.missingDisplayPolicy
            )
            lastRestoredWorkspaceSetupID = setup.id
            let denied = WorkspaceRestoreEngine.deniedAutomationBundleIDs(from: result.browserRestoreOutcomes)
            settingsViewModel.setDeniedBrowserAutomationBundleIDs(
                denied,
                setupID: denied.isEmpty ? nil : setup.id
            )
            workspaceRestoreHUDController.showResult(
                result,
                canUndo: workspaceRestoreEngine.lastUndoTransaction != nil,
                language: lang
            )
            stagesBarController.rebuildCards()
            menuBarManager.refresh()
            return result
        } catch {
            OpenStageLog.continuity.warning("Restore workspace failed: \(error.localizedDescription)")
            workspaceRestoreHUDController.dismiss()
            return nil
        }
    }

    public func undoLastSavedWorkspaceRestore() async {
        _ = try? await workspaceRestoreEngine.undoLastRestore()
        settingsViewModel.dismissDeniedAutomationBanner()
        stagesBarController.rebuildCards()
        menuBarManager.refresh()
        if shouldAutoRetileAnyActiveMonitor() {
            lastRetileStructureSignature = nil
            await retileActiveStage(forceInNativeMode: false, recordUndo: false)
        }
    }

    public func retryLastWorkspaceBrowserTabs(bundleIDs: [String]) async -> [BrowserRestoreOutcome] {
        guard let setupID = lastRestoredWorkspaceSetupID,
              let setup = savedSetupLibrary.setup(id: setupID) else {
            return []
        }
        let outcomes = await workspaceRestoreEngine.retryBrowserTabs(for: setup, bundleIDs: bundleIDs)
        let stillDenied = WorkspaceRestoreEngine.deniedAutomationBundleIDs(from: outcomes)
        settingsViewModel.setDeniedBrowserAutomationBundleIDs(
            stillDenied,
            setupID: stillDenied.isEmpty ? nil : setupID
        )
        return outcomes
    }

    public func present7DayDisconnectedReminderIfNeeded() {
        let stale = continuityCoordinator.evaluate7DayDisconnectedReminders()
        if stale.isEmpty {
            disconnectedDisplayReminderController.dismiss()
            return
        }
        var countsByKey: [String: Int] = [:]
        for record in stale {
            countsByKey[record.displayKey] = continuityCoordinator.heldWindowCount(forDisplayKey: record.displayKey)
        }
        disconnectedDisplayReminderController.present(
            records: stale,
            heldCountsByKey: countsByKey,
            language: preferencesStore.languageOverride
        )
    }

    public func makeUpdateStatusSnapshot() -> UpdateCheckStatusSnapshot {
        UpdateCheckStatusSnapshot(
            state: releaseUpdateCoordinator.state,
            isManualCheckResult: releaseUpdateCoordinator.lastTrigger == .manual,
            lastCheckedAt: preferencesStore.lastUpdateCheckDate,
            skippedUpdateIdentifier: preferencesStore.skippedUpdateIdentifier,
            embeddedCommitSHA: releaseUpdateCoordinator.buildStamp.shortCommitSHA
        )
    }

    public func syncUpdateStateToUI() {
        menuBarManager.isCheckingForUpdates = releaseUpdateCoordinator.isChecking
        menuBarManager.availableUpdateCandidate = releaseUpdateCoordinator.visibleAvailableCandidate
        settingsViewModel.applyUpdateStatusSnapshot(makeUpdateStatusSnapshot())
    }

    private nonisolated static func isSystemFocusedElementTextInputSync() -> Bool {
        FocusedElementRoleCache.shared.isFocusedElementTextInput()
    }
}

/// Thread-safe tracker detecting active in-process AppKit text fields or CJK/IME marked composition
/// without blocking `EventTapThread` on `DispatchQueue.main.sync`.
internal final class InProcessTextInputTracker: @unchecked Sendable {
    static let shared = InProcessTextInputTracker()

    private let state = OSAllocatedUnfairLock(initialState: false)
    private let installed = OSAllocatedUnfairLock(initialState: false)

    private init() {}

    @MainActor
    func installIfNeeded() {
        let shouldInstall = installed.withLock { flag -> Bool in
            if flag { return false }
            flag = true
            return true
        }
        guard shouldInstall else { return }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSText.didBeginEditingNotification,
            NSText.didEndEditingNotification,
            NSText.didChangeNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSApplication.didBecomeActiveNotification,
            NSApplication.didResignActiveNotification
        ]
        for name in names {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshOnMainThread()
                }
            }
        }
        refreshOnMainThread()
    }

    @MainActor
    func refreshOnMainThread() {
        let active = Self.evaluateMainThreadResponder()
        state.withLock { $0 = active }
    }

    func isTextInputOrIMEActive() -> Bool {
        if Thread.isMainThread {
            let live = MainActor.assumeIsolated {
                Self.evaluateMainThreadResponder()
            }
            state.withLock { $0 = live }
            return live
        }
        return state.withLock { $0 }
    }

    @MainActor
    private static func evaluateMainThreadResponder() -> Bool {
        guard let app = NSApp else { return false }
        let keyWindow = app.keyWindow ?? app.windows.first(where: \.isKeyWindow)
        guard let keyWindow, keyWindow.isKeyWindow, let responder = keyWindow.firstResponder else {
            return false
        }
        if let textView = responder as? NSTextView {
            return textView.hasMarkedText() || textView.isEditable
        }
        return responder is NSText
    }
}
