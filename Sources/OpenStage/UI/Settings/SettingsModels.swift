import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import Foundation
import SwiftUI

/// Four logical Settings sidebar groups (P2-5): Core, Controls, Automation, and System.
public enum SettingsSidebarGroup: String, CaseIterable, Sendable, Identifiable {
    case core
    case controls
    case automation
    case system

    public var id: String { rawValue }

    public var panels: [SettingsPanelID] {
        switch self {
        case .core:
            return [.general, .stages, .workspaces, .bentoBox, .tiling]
        case .controls:
            return [.snapWheel, .switcher, .shortcuts]
        case .automation:
            return [.aiStaging, .apps, .dailyRhythm, .extensions]
        case .system:
            return [.monitors, .updateSupport]
        }
    }

    public func title(language: AppLanguage? = nil) -> String {
        switch self {
        case .core:
            return L10n.string("settings.group.core", language: language, fallback: "Core")
        case .controls:
            return L10n.string("settings.group.controls", language: language, fallback: "Controls")
        case .automation:
            return L10n.string("settings.group.automation", language: language, fallback: "Automation")
        case .system:
            return L10n.string("settings.group.system", language: language, fallback: "System")
        }
    }
}

/// 3 tabs inside the consolidated `Apps` Settings panel (Feature #25).
public enum AppsSettingsTab: String, CaseIterable, Codable, Sendable, Identifiable {
    case routing
    case exceptions
    case windowRules

    public var id: String { rawValue }

    public var localizationKey: String {
        switch self {
        case .routing: return "settings.apps.tab.routing"
        case .exceptions: return "settings.apps.tab.exceptions"
        case .windowRules: return "settings.apps.tab.window_rules"
        }
    }
}

/// 2 tabs inside the `Extensions & Control` Settings panel.
public enum ExtensionsSettingsTab: String, CaseIterable, Codable, Sendable, Identifiable {
    case modules
    case controlPlane

    public var id: String { rawValue }
}

/// All 14 Settings panels aligned across 4 groups (`Core`, `Controls`, `Automation`, `System`).
public enum SettingsPanelID: String, CaseIterable, Codable, Sendable, Identifiable {
    case general
    case stages
    case workspaces
    case snapWheel
    case switcher
    case bentoBox
    case tiling
    case aiStaging
    case apps
    case dailyRhythm
    case extensions
    case monitors
    case shortcuts
    case updateSupport

    public var id: String { rawValue }

    public var localizationKey: String {
        switch self {
        case .general: return "settings.nav.general"
        case .stages: return "settings.nav.stages"
        case .workspaces: return "settings.nav.workspaces"
        case .snapWheel: return "settings.nav.snap_wheel"
        case .switcher: return "settings.nav.switcher"
        case .bentoBox: return "settings.nav.bento_box"
        case .tiling: return "settings.nav.tiling"
        case .aiStaging: return "settings.nav.ai_staging"
        case .apps: return "settings.nav.apps"
        case .dailyRhythm: return "settings.nav.daily_rhythm"
        case .extensions: return "settings.nav.extensions"
        case .monitors: return "settings.nav.monitors"
        case .shortcuts: return "settings.nav.shortcuts"
        case .updateSupport: return "settings.nav.update_support"
        }
    }

    public var subtitleLocalizationKey: String {
        switch self {
        case .general: return "settings.general.subtitle"
        case .stages: return "settings.stages.subtitle"
        case .workspaces: return "settings.workspaces.subtitle"
        case .snapWheel: return "settings.snap_wheel.subtitle"
        case .switcher: return "settings.switcher.subtitle"
        case .bentoBox: return "settings.bento_box.subtitle"
        case .tiling: return "settings.tiling.subtitle"
        case .aiStaging: return "settings.ai_staging.subtitle"
        case .apps: return "settings.apps.subtitle"
        case .dailyRhythm: return "settings.daily_rhythm.subtitle"
        case .extensions: return "settings.extensions.subtitle"
        case .monitors: return "settings.monitors.subtitle"
        case .shortcuts: return "settings.shortcuts.subtitle"
        case .updateSupport: return "settings.update_support.subtitle"
        }
    }

    public var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .stages: return "square.stack.3d.up"
        case .workspaces: return "rectangle.3.group"
        case .snapWheel: return "circle.grid.cross"
        case .switcher: return "rectangle.stack"
        case .bentoBox: return "rectangle.grid.2x2"
        case .tiling: return "square.split.2x2"
        case .aiStaging: return "sparkles"
        case .apps: return "bolt.circle"
        case .dailyRhythm: return "moon.stars.fill"
        case .extensions: return "puzzlepiece.extension"
        case .monitors: return "display.2"
        case .shortcuts: return "keyboard"
        case .updateSupport: return "info.circle"
        }
    }

    public func title(language: AppLanguage? = nil, bundle: Bundle = .main, searchDirectories: [URL] = []) -> String {
        L10n.string(localizationKey, language: language, bundle: bundle, searchDirectories: searchDirectories)
    }

    public func subtitle(language: AppLanguage? = nil, bundle: Bundle = .main, searchDirectories: [URL] = []) -> String {
        L10n.string(subtitleLocalizationKey, language: language, bundle: bundle, searchDirectories: searchDirectories)
    }
}

/// Narrow `@MainActor` protocol bridging `App/LaunchAtLoginManager` into `OpenStageUI`
/// without creating a circular dependency on the executable target.
@MainActor
public protocol LaunchAtLoginControlling: AnyObject {
    var isEnabled: Bool { get }
    var statusDescription: String { get }
    func refresh()
    func setEnabled(_ enabled: Bool) throws
    func openSystemSettings()
}

/// Default no-op fallback used in headless UI previews or isolated unit tests when no Login Item manager is supplied.
@MainActor
public final class NoOpLaunchAtLoginController: LaunchAtLoginControlling {
    public private(set) var isEnabled: Bool
    public var statusDescription: String { isEnabled ? "enabled" : "notRegistered" }

    public init(isEnabled: Bool = false) {
        self.isEnabled = isEnabled
    }

    public func refresh() {}

    public func setEnabled(_ enabled: Bool) throws {
        isEnabled = enabled
    }

    public func openSystemSettings() {}
}

/// Switcher default scope setting persisted in `SettingsPreferencesStore`.
public enum SwitcherDefaultScope: String, CaseIterable, Codable, Sendable {
    case allWindows
    case activeApp
}

/// Read-only runtime diagnostics snapshot displayed in the Update & Support panel.
public struct RuntimeDiagnosticsSnapshot: Codable, Sendable, Equatable {
    public var appVersion: String
    public var buildNumber: String
    public var macOSVersion: String
    public var skyLightAvailable: Bool
    public var skyLightSpacesAvailable: Bool
    public var stashMethod: String
    public var degradationReason: String?
    public var accessibilityStatus: String
    public var screenRecordingStatus: String
    public var automationStatus: String
    public var accessibilityRecoveryDescription: String
    public var trackpadDeviceCount: Int
    public var isEventTapRunning: Bool
    public var suppressedSymbolicHotKeys: [Int32]
    public var generatedAt: Date

    public init(
        appVersion: String = "0.0.1",
        buildNumber: String = "1",
        macOSVersion: String = ProcessInfo.processInfo.operatingSystemVersionString,
        skyLightAvailable: Bool = false,
        skyLightSpacesAvailable: Bool = false,
        stashMethod: String = StashMethod.privateSpace.rawValue,
        degradationReason: String? = nil,
        accessibilityStatus: String = TCCPermissionStatus.notDetermined.rawValue,
        screenRecordingStatus: String = TCCPermissionStatus.notDetermined.rawValue,
        automationStatus: String = TCCPermissionStatus.notDetermined.rawValue,
        accessibilityRecoveryDescription: String = "healthy",
        trackpadDeviceCount: Int = 0,
        isEventTapRunning: Bool = false,
        suppressedSymbolicHotKeys: [Int32] = [],
        generatedAt: Date = Date()
    ) {
        self.appVersion = appVersion
        self.buildNumber = buildNumber
        self.macOSVersion = macOSVersion
        self.skyLightAvailable = skyLightAvailable
        self.skyLightSpacesAvailable = skyLightSpacesAvailable
        self.stashMethod = stashMethod
        self.degradationReason = degradationReason
        self.accessibilityStatus = accessibilityStatus
        self.screenRecordingStatus = screenRecordingStatus
        self.automationStatus = automationStatus
        self.accessibilityRecoveryDescription = accessibilityRecoveryDescription
        self.trackpadDeviceCount = trackpadDeviceCount
        self.isEventTapRunning = isEventTapRunning
        self.suppressedSymbolicHotKeys = suppressedSymbolicHotKeys
        self.generatedAt = generatedAt
    }
}

/// Snapshot driving Update & Support UI status rows without leaking Core internals into Views.
public struct UpdateCheckStatusSnapshot: Sendable, Equatable {
    public var state: UpdateCheckState
    public var isManualCheckResult: Bool
    public var lastCheckedAt: Date?
    public var skippedUpdateIdentifier: String?
    public var embeddedCommitSHA: String?

    public init(
        state: UpdateCheckState = .idle,
        isManualCheckResult: Bool = false,
        lastCheckedAt: Date? = nil,
        skippedUpdateIdentifier: String? = nil,
        embeddedCommitSHA: String? = nil
    ) {
        self.state = state
        self.isManualCheckResult = isManualCheckResult
        self.lastCheckedAt = lastCheckedAt
        self.skippedUpdateIdentifier = skippedUpdateIdentifier
        self.embeddedCommitSHA = embeddedCommitSHA
    }
}

/// Action hooks connecting Settings UI actions back to `AppContainer` live runtime controllers.
@MainActor
public final class SettingsCallbacks {
    public var onOpenOnboarding: (() -> Void)?
    public var onShowSnapWheelPreview: (() -> Void)?
    public var onShowSwitcherPreview: (() -> Void)?
    public var onShowAIStagingPanel: (() -> Void)?
    public var onIdentifyDisplays: (() -> Void)?
    public var onMenuBarVisibilityChanged: ((Bool) -> Void)?
    public var onMenuBarConfigurationChanged: ((MenuBarDisplayConfiguration) -> Void)?
    public var onAIEndpointRegionChanged: ((AIEndpointRegionPreset) -> Void)?
    public var onStagesBarConfigurationChanged: ((StagesBarConfiguration) -> Void)?
    public var onStagesBarPreviewStyleChanged: ((StagesBarPreviewStyle) -> Void)?
    public var onStagesBarFlashOnSwitchChanged: ((Bool) -> Void)?
    public var onStageWindowHideStrategyChanged: ((StageWindowHideStrategy) -> Void)?
    public var onStageSwitchTransitionCurtainChanged: ((Bool) -> Void)?
    public var onTabStackOverviewPreferencesChanged: (() -> Void)?
    public var onTabStackOverviewHotkeyChanged: ((ShortcutKeyCombo?) -> Void)?
    public var onOpenTabStackOverview: (() -> Void)?
    public var onSwitcherPreferencesChanged: (() -> Void)?
    public var onTilingPreferencesChanged: (() -> Void)?
    public var onAssignBentoPresetRequested: ((UUID) -> Void)?
    public var onAssignBentoPresetWithModeRequested: ((UUID, DefaultWindowMode?) -> Void)?
    public var onBentoCanvasBoundsChanged: ((UUID) -> Void)?
    public var onBentoPresetHotkeysChanged: (() -> Void)?
    public var onSavedWorkspaceHotkeysChanged: (() -> Void)?
    public var onRestoreWorkspaceRequested: ((UUID) async -> WorkspaceRestoreResult?)?
    public var onCaptureWorkspaceRequested: ((String) async -> SavedSetupRecord?)?
    public var onDisplaySpacingChanged: ((String?) -> Void)?
    public var onOpenAutomationSettings: (() -> Void)?
    public var onDisplayModeOverrideChanged: ((String, DefaultWindowMode?) -> Void)?
    public var onWindowBehaviorRulesChanged: (() -> Void)?
    public var onExcludedAppsChanged: (() -> Void)?
    public var onMagicKeyConfigurationChanged: ((MagicKeyConfiguration) -> Void)?
    public var onTrackpadGesturesEnabledChanged: ((Bool) -> Void)?
    public var onWorkspaceRestoreConfigurationChanged: ((WorkspaceRestoreConfiguration) -> Void)?
    public var onDiagnosticsRequested: (() -> RuntimeDiagnosticsSnapshot)?
    public var onReleaseNotesRequested: (() -> Void)?
    public var onAutoCheckUpdatesChanged: ((Bool) -> Void)?
    public var onUpdateChannelChanged: ((UpdateChannel) -> Void)?
    public var onCheckForUpdatesRequested: (() async -> Void)?
    public var onOpenAvailableUpdateRequested: ((ReleaseCandidate) -> Void)?
    public var onClearSkippedUpdateRequested: (() -> Void)?
    public var onUpdateStatusSnapshotRequested: (() -> UpdateCheckStatusSnapshot)?
    public var onUpdatePreferencesImported: (() -> Void)?

    public init(
        onOpenOnboarding: (() -> Void)? = nil,
        onShowSnapWheelPreview: (() -> Void)? = nil,
        onShowSwitcherPreview: (() -> Void)? = nil,
        onShowAIStagingPanel: (() -> Void)? = nil,
        onIdentifyDisplays: (() -> Void)? = nil,
        onMenuBarVisibilityChanged: ((Bool) -> Void)? = nil,
        onStagesBarConfigurationChanged: ((StagesBarConfiguration) -> Void)? = nil,
        onSwitcherPreferencesChanged: (() -> Void)? = nil,
        onTilingPreferencesChanged: (() -> Void)? = nil,
        onTrackpadGesturesEnabledChanged: ((Bool) -> Void)? = nil,
        onWorkspaceRestoreConfigurationChanged: ((WorkspaceRestoreConfiguration) -> Void)? = nil,
        onDiagnosticsRequested: (() -> RuntimeDiagnosticsSnapshot)? = nil,
        onReleaseNotesRequested: (() -> Void)? = nil
    ) {
        self.onOpenOnboarding = onOpenOnboarding
        self.onShowSnapWheelPreview = onShowSnapWheelPreview
        self.onShowSwitcherPreview = onShowSwitcherPreview
        self.onShowAIStagingPanel = onShowAIStagingPanel
        self.onIdentifyDisplays = onIdentifyDisplays
        self.onMenuBarVisibilityChanged = onMenuBarVisibilityChanged
        self.onStagesBarConfigurationChanged = onStagesBarConfigurationChanged
        self.onSwitcherPreferencesChanged = onSwitcherPreferencesChanged
        self.onTilingPreferencesChanged = onTilingPreferencesChanged
        self.onTrackpadGesturesEnabledChanged = onTrackpadGesturesEnabledChanged
        self.onWorkspaceRestoreConfigurationChanged = onWorkspaceRestoreConfigurationChanged
        self.onDiagnosticsRequested = onDiagnosticsRequested
        self.onReleaseNotesRequested = onReleaseNotesRequested
    }
}
