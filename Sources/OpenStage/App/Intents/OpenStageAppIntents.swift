import AppIntents
import Foundation
import OpenStageCore
import OpenStagePersistence

// MARK: - Live AppContainer Registry & Typed Errors

@MainActor
public final class OpenStageAppIntentsRegistry {
    public static let shared = OpenStageAppIntentsRegistry()

    public private(set) weak var activeContainer: AppContainer?

    private init() {}

    public func register(_ container: AppContainer) {
        activeContainer = container
    }

    public func unregister(_ container: AppContainer) {
        if activeContainer === container {
            activeContainer = nil
        }
    }

    public func clearForTesting() {
        activeContainer = nil
    }

    public func requireStartedContainer() throws -> AppContainer {
        guard let container = activeContainer, container.isStarted, !container.isShutDown else {
            throw OpenStageIntentError.runtimeNotRunning
        }
        return container
    }
}

public enum OpenStageIntentError: Error, LocalizedError, CustomLocalizedStringResourceConvertible, Sendable, Equatable {
    case runtimeNotRunning
    case curfewBlocked(reason: String)
    case stageNotFound(query: String)
    case displayNotFound(query: String)
    case invalidParameter(reason: String)

    public var errorDescription: String? {
        switch self {
        case .runtimeNotRunning:
            return "OpenStage is not running yet. Launch OpenStage first and try again."
        case let .curfewBlocked(reason):
            return reason
        case let .stageNotFound(query):
            return "Stage not found: '\(query)'."
        case let .displayNotFound(query):
            return "Display not found: '\(query)'."
        case let .invalidParameter(reason):
            return reason
        }
    }

    public var localizedStringResource: LocalizedStringResource {
        LocalizedStringResource(stringLiteral: errorDescription ?? "OpenStage intent error.")
    }
}

// MARK: - AppEnum for Display Warm Presets

public enum DisplayWarmPresetAppEnum: String, AppEnum, Sendable, Equatable {
    case daylight
    case eveningWarm
    case nightCandle

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Display Warm Preset")

    public static let caseDisplayRepresentations: [DisplayWarmPresetAppEnum: DisplayRepresentation] = [
        .daylight: DisplayRepresentation(title: "Daylight"),
        .eveningWarm: DisplayRepresentation(title: "Evening Warm"),
        .nightCandle: DisplayRepresentation(title: "Night Candle")
    ]

    public var displayWarmPreset: DisplayWarmPreset {
        switch self {
        case .daylight: return .daylight
        case .eveningWarm: return .eveningWarm
        case .nightCandle: return .nightCandle
        }
    }
}

// MARK: - Native macOS AppIntents

public struct SwitchStageIntent: AppIntent {
    public static let title: LocalizedStringResource = "Switch Stage"
    public static let description = IntentDescription("Switch the active OpenStage Stage by name or 1-based index.")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Stage Name")
    public var stageName: String

    public init() {
        self.stageName = ""
    }

    public init(stageName: String) {
        self.stageName = stageName
    }

    @MainActor
    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let container = try OpenStageAppIntentsRegistry.shared.requireStartedContainer()
        let trimmed = stageName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw OpenStageIntentError.invalidParameter(reason: "Stage name cannot be empty.")
        }
        guard let stage = OpenStageCLIDispatcher.resolveStage(matching: trimmed, in: container) else {
            throw OpenStageIntentError.stageNotFound(query: trimmed)
        }
        if let blocked = OpenStageCurfewInterlock.stageSwitchBlockReason(targetStageID: stage.id, in: container) {
            throw OpenStageIntentError.curfewBlocked(reason: blocked)
        }
        let result = try await container.stageManager.switchToStage(stage.id, reason: .userAction)
        if case .cancelled = result {
            throw OpenStageIntentError.curfewBlocked(reason: "Curfew active: operation blocked.")
        }
        return .result(
            value: stage.name,
            dialog: IntentDialog(stringLiteral: "Switched to \(stage.name).")
        )
    }
}

public struct ToggleDeepWorkIntent: AppIntent {
    public static let title: LocalizedStringResource = "Toggle Deep Work"
    public static let description = IntentDescription("Start or stop an OpenStage Deep Work focus session.")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Enable", default: true)
    public var enable: Bool

    @Parameter(title: "Duration (Minutes)", default: 45)
    public var durationMinutes: Int

    public init() {
        self.enable = true
        self.durationMinutes = 45
    }

    public init(enable: Bool, durationMinutes: Int = 45) {
        self.enable = enable
        self.durationMinutes = durationMinutes
    }

    @MainActor
    public func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let container = try OpenStageAppIntentsRegistry.shared.requireStartedContainer()
        if let blocked = OpenStageCurfewInterlock.deepWorkMutationBlockReason(in: container) {
            throw OpenStageIntentError.curfewBlocked(reason: blocked)
        }
        let manager = container.dailyRhythmManager
        if enable {
            let clamped = min(max(15, durationMinutes), 180)
            let activeID = container.stageManager.activeStageID?.rawValue
            let shielded = manager.configuration.deepWorkDefaults.shieldedStageIDs.isEmpty
                ? container.stageManager.stages.filter { $0.id.rawValue != activeID }.map(\.id.rawValue)
                : manager.configuration.deepWorkDefaults.shieldedStageIDs
            await manager.startDeepWorkShield(durationMinutes: clamped, shieldedStageIDs: shielded)
            container.syncDailyRhythmPresentation()
            return .result(
                value: true,
                dialog: IntentDialog(stringLiteral: "Started Deep Work for \(clamped) minutes.")
            )
        } else {
            await manager.stopDeepWorkShield(completedNaturally: false)
            container.syncDailyRhythmPresentation()
            return .result(
                value: false,
                dialog: IntentDialog(stringLiteral: "Stopped Deep Work.")
            )
        }
    }
}

public struct SetDisplayWarmPresetIntent: AppIntent {
    public static let title: LocalizedStringResource = "Set Display Warm Preset"
    public static let description = IntentDescription("Apply an eye-care warm tone preset to connected displays.")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Warm Preset", default: .eveningWarm)
    public var preset: DisplayWarmPresetAppEnum

    @Parameter(title: "Display Key")
    public var displayKey: String?

    public init() {
        self.preset = .eveningWarm
        self.displayKey = nil
    }

    public init(preset: DisplayWarmPresetAppEnum, displayKey: String? = nil) {
        self.preset = preset
        self.displayKey = displayKey
    }

    public init?(presetRawValue: String, displayKey: String? = nil) {
        guard let resolved = DisplayWarmPresetAppEnum(rawValue: presetRawValue) else {
            return nil
        }
        self.preset = resolved
        self.displayKey = displayKey
    }

    @MainActor
    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let container = try OpenStageAppIntentsRegistry.shared.requireStartedContainer()
        let monitors = container.monitorManager.connectedMonitors().filter { !$0.isMirrored }
        let targetKeys: [String]
        if let rawKey = displayKey?.trimmingCharacters(in: .whitespacesAndNewlines), !rawKey.isEmpty {
            if let matched = OpenStageCLIDispatcher.resolveMonitor(matching: rawKey, from: monitors, in: container) {
                targetKeys = [matched.stableKey]
            } else {
                throw OpenStageIntentError.displayNotFound(query: rawKey)
            }
        } else {
            targetKeys = monitors.map(\.stableKey)
        }
        guard !targetKeys.isEmpty else {
            throw OpenStageIntentError.displayNotFound(query: "connected displays")
        }

        let warmPreset = preset.displayWarmPreset
        if let blocked = OpenStageCurfewInterlock.displayWarmPresetBlockReason(
            preset: warmPreset,
            targetDisplayKeys: targetKeys,
            in: container
        ) {
            throw OpenStageIntentError.curfewBlocked(reason: blocked)
        }

        for key in targetKeys {
            container.displayControlCoordinator.setWarmPreset(warmPreset, forDisplayKey: key)
        }
        return .result(
            value: warmPreset.rawValue,
            dialog: IntentDialog(stringLiteral: "Applied \(warmPreset.rawValue) warm preset.")
        )
    }
}

public struct GetDailyRhythmStatusIntent: AppIntent {
    public static let title: LocalizedStringResource = "Get Daily Rhythm Status"
    public static let description = IntentDescription("Return the current OpenStage Daily Rhythm phase and status summary.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let container = try OpenStageAppIntentsRegistry.shared.requireStartedContainer()
        let manager = container.dailyRhythmManager
        let blockPart = manager.activeBlock.map { " (\($0.name))" } ?? ""
        let dryRunPart = manager.isDryRunActive ? "on" : "off"
        let deepWorkPart = manager.isDeepWorkActive ? "active" : "off"
        let summary = "Phase: \(manager.currentPhase.rawValue)\(blockPart) · Dry-Run: \(dryRunPart) · Deep Work: \(deepWorkPart)"
        return .result(
            value: summary,
            dialog: IntentDialog(stringLiteral: summary)
        )
    }
}

public struct DisconnectPhoneRemoteIntent: AppIntent {
    public static let title: LocalizedStringResource = "Disconnect Phone Remote"
    public static let description = IntentDescription("Disconnect and revoke the active phone remote session.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let container = try OpenStageAppIntentsRegistry.shared.requireStartedContainer()
        container.menuBarManager.remoteWindowActiveAppName = nil
        await container.singleWindowRemoteManager.disconnectAndRevoke()
        let summary = "Phone remote session disconnected."
        return .result(
            value: summary,
            dialog: IntentDialog(stringLiteral: summary)
        )
    }
}

// MARK: - AppShortcutsProvider

public struct OpenStageShortcutsProvider: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SwitchStageIntent(),
            phrases: [
                "Switch Stage in \(.applicationName)",
                "Change workspace Stage in \(.applicationName)"
            ],
            shortTitle: "Switch Stage",
            systemImageName: "square.stack.3d.up"
        )
        AppShortcut(
            intent: ToggleDeepWorkIntent(enable: true, durationMinutes: 45),
            phrases: [
                "Start Deep Work in \(.applicationName)",
                "Enable Deep Work in \(.applicationName)"
            ],
            shortTitle: "Start Deep Work",
            systemImageName: "brain.head.profile"
        )
        AppShortcut(
            intent: SetDisplayWarmPresetIntent(preset: .eveningWarm),
            phrases: [
                "Set display warmth in \(.applicationName)",
                "Set \(\.$preset) display preset in \(.applicationName)"
            ],
            shortTitle: "Display Warmth",
            systemImageName: "sun.max.trianglebadge.exclamationmark"
        )
        AppShortcut(
            intent: GetDailyRhythmStatusIntent(),
            phrases: [
                "Get Daily Rhythm status in \(.applicationName)",
                "Check rhythm status in \(.applicationName)"
            ],
            shortTitle: "Rhythm Status",
            systemImageName: "moon.stars"
        )
        AppShortcut(
            intent: DisconnectPhoneRemoteIntent(),
            phrases: [
                "Disconnect phone remote in \(.applicationName)",
                "Revoke phone remote in \(.applicationName)"
            ],
            shortTitle: "Disconnect Remote",
            systemImageName: "iphone.slash"
        )
    }
}
