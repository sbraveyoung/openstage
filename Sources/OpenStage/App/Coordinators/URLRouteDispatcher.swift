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

/// Domain coordinator handling `openstage://` URL scheme dispatch (P3-5).
extension AppContainer {
    // MARK: - URL Routing (`URLRouteHandling`, all 23 `OpenStageRoute` cases)

    @discardableResult
    public func handleIncomingURL(_ url: URL) -> Bool {
        do {
            _ = try urlRouter.route(url, using: self)
            return true
        } catch {
            OpenStageLog.app.warning("Rejected incoming URL '\(url.absoluteString)': \(error.localizedDescription)")
            return false
        }
    }

    public func handle(_ route: OpenStageRoute) {
        // Update synchronously before async work (verified by T1-F20-01 & M0 lifecycle tests).
        lastHandledRoute = route

        switch route {
        case let .openSettings(panel):
            if let panel, let appsTab = Self.mapAppsSettingsTab(panel) {
                settingsViewModel.selectedAppsTab = appsTab
            }
            let mapped = panel.map(Self.mapSettingsPanelRoute)
            _ = settingsWindowController.show(panel: mapped)

        case let .switchStage(target):
            let resolvedID = resolveStageTarget(target)
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch target {
                case .next:
                    _ = try? await self.stageManager.switchToNextStage(reason: .urlScheme)
                case .previous:
                    _ = try? await self.stageManager.switchToPreviousStage(reason: .urlScheme)
                case .last:
                    _ = try? await self.stageManager.switchToLastStage(reason: .urlScheme)
                case let .index(index):
                    _ = try? await self.stageManager.switchToStage(atIndex: index, reason: .urlScheme)
                case .id, .name:
                    if let resolvedID {
                        _ = try? await self.stageManager.switchToStage(resolvedID, reason: .urlScheme)
                    }
                }
            }

        case let .createStage(name, mode):
            let resolvedName = (name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? name!.trimmingCharacters(in: .whitespacesAndNewlines)
                : "Stage \(stageManager.stages.count + 1)"
            let resolvedMode = mode ?? preferencesStore.defaultWindowMode
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.ensureLiveDesktopWindowsTracked()
                let primaryDisplayKey = self.activeMonitor(for: self.activeFocusedWindowID())?.stableKey
                    ?? self.focusedTargetStage()?.primaryDisplayKey
                _ = try? await self.stageManager.createStage(
                    name: resolvedName,
                    mode: resolvedMode,
                    primaryDisplayKey: primaryDisplayKey,
                    switchToNewStage: true
                )
            }

        case let .renameStage(id, name):
            if let targetID = id.map({ StageID($0) }) ?? focusedTargetStage()?.id ?? stageManager.activeStageID {
                try? stageManager.renameStage(id: targetID, name: name)
            }

        case let .closeStage(id):
            if let targetID = id.map({ StageID($0) }) ?? focusedTargetStage()?.id ?? stageManager.activeStageID {
                Task { @MainActor [weak self] in
                    try? await self?.stageManager.deleteStage(id: targetID)
                }
            }

        case .toggleStagesBar:
            pruneDeadStageWindows()
            stagesBarController.toggle()

        case let .restoreWorkspace(id, name):
            let setup: SavedSetupRecord? = id.flatMap { savedSetupLibrary.setup(id: $0) }
                ?? name.flatMap { savedSetupLibrary.setup(named: $0) }
            if let setup {
                Task { @MainActor [weak self] in
                    _ = await self?.restoreSavedWorkspace(id: setup.id)
                }
            }

        case let .saveWorkspace(name):
            let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = (trimmed?.isEmpty == false)
                ? trimmed!
                : "Workspace \(savedSetupLibrary.allSetups().count + 1)"
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.captureSavedWorkspace(name: resolvedName)
                self.settingsViewModel.syncFromLiveStores()
            }

        case let .snapWindow(zone):
            if let snapZone = SnapZone(rawValue: zone.rawValue) {
                actionDispatcher.dispatch(snapZone.shortcutAction)
            }

        case let .tileAction(action):
            switch action {
            case .auto:
                preferencesStore.tilingAutoBSPEnabled = true
                syncTilingAndSpringPreferences()
                Task { @MainActor [weak self] in
                    await self?.retileActiveStage(forceInNativeMode: false)
                }
            case .toggle:
                actionDispatcher.dispatch(.toggleAutoTile)
            case .retile:
                actionDispatcher.dispatch(.retileStage)
            }

        case .reflowGrid:
            actionDispatcher.dispatch(.reflowAsGrid)

        case .cycleWindowMode:
            actionDispatcher.dispatch(.cycleWindowMode)

        case let .setLayoutMode(mode):
            Task { @MainActor [weak self] in
                await self?.applyActiveStageMode(mode)
            }

        case .undoLayout:
            actionDispatcher.dispatch(.undoLayout)

        case let .showSwitcher(appOnly):
            pruneDeadStageWindows()
            if appOnly {
                let focused = windowTracker.focusedWindowID.flatMap { windowTracker.window(for: $0) }
                    ?? windowTracker.windows.first(where: \.isFocused)
                    ?? windowTracker.windows.first
                _ = switcherController.show(
                    scope: .appWindows(bundleIdentifier: focused?.bundleIdentifier, pid: focused?.pid),
                    interactive: true
                )
            } else {
                _ = switcherController.show(scope: .allWindows, interactive: true)
            }

        case .showSnapWheel:
            _ = snapWheelController.toggle()

        case let .openAIStaging(prompt):
            _ = aiStagingPanelController.show(initialPrompt: prompt)

        case let .runUserAction(id, name):
            guard shouldProceedWithSensitiveRoute(route) else {
                OpenStageLog.app.warning("User declined external URL execution of user action.")
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let id {
                    _ = try? await self.userActionRunner.run(id: id)
                } else if let name {
                    _ = try? await self.userActionRunner.run(named: name)
                }
            }

        case let .triggerPack(query):
            guard extensionsCoordinator.engine.controlPlaneEnabled else {
                OpenStageLog.app.warning("Ignored openstage://pack/trigger because control plane is disabled.")
                return
            }
            _ = try? extensionsCoordinator.engine.triggerPack(
                matching: query,
                context: extensionsCoordinator.currentContext(),
                source: "url_scheme"
            )

        case .openOnboarding:
            _ = onboardingWindowController.show()

        case let .openPermissions(kind):
            if let kind {
                if kind == .screenRecording {
                    _ = permissionsManager.requestScreenRecording()
                }
                permissionsManager.openSystemSettings(for: kind)
            } else {
                _ = onboardingWindowController.show(step: .accessibility)
            }

        case .rescueWindows:
            _ = rescueAllWindows()

        case .exportBackup:
            let defaultURL = paths.rootURL.appendingPathComponent("OpenStage-Backup.json", isDirectory: false)
            _ = try? settingsBackupCoordinator.exportBackup(to: defaultURL)

        case let .importBackup(path):
            guard shouldProceedWithSensitiveRoute(route) else {
                OpenStageLog.app.warning("User declined external URL backup import from '\(path)'.")
                return
            }
            let importURL = URL(fileURLWithPath: path)
            if (try? settingsBackupCoordinator.importBackup(from: importURL)) != nil {
                applyAppAppearanceOverride(preferencesStore.appearanceOverride)
                monitorManager.setExcludedAndPinnedKeys(
                    excluded: preferencesStore.excludedDisplayKeys,
                    pinned: preferencesStore.pinnedDisplayKeys
                )
                settingsViewModel.syncFromLiveStores()
            }
        }
    }

    private func shouldProceedWithSensitiveRoute(_ route: OpenStageRoute) -> Bool {
        if let confirmSensitiveURLRoute {
            return confirmSensitiveURLRoute(route)
        }
        guard runtimeConfiguration.orderPanelsOnScreen else {
            return true
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        let language = preferencesStore.languageOverride
        switch route {
        case let .runUserAction(id, name):
            let resolvedLabel: String = {
                if let name, !name.isEmpty { return name }
                if let id, let action = userActionLibrary.action(id: id) {
                    return action.name
                }
                return id?.uuidString ?? "action"
            }()
            alert.messageText = L10n.string("url_route.confirm.run_action.title", language: language)
            alert.informativeText = String(
                format: L10n.string("url_route.confirm.run_action.message_format", language: language),
                resolvedLabel
            )
        case let .importBackup(path):
            alert.messageText = L10n.string("url_route.confirm.import_backup.title", language: language)
            alert.informativeText = String(
                format: L10n.string("url_route.confirm.import_backup.message_format", language: language),
                path
            )
        default:
            return true
        }
        alert.addButton(withTitle: L10n.string("common.cancel", language: language))
        alert.addButton(withTitle: L10n.string("url_route.confirm.allow", language: language))
        NSApp?.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

}
