import Darwin
import Foundation
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import os

// MARK: - Shared Formal Sleep Curfew Interlock (Used by Both CLI & AppIntents)

@MainActor
public enum OpenStageCurfewInterlock {
    /// Returns `true` when formal (non-Dry-Run) Sleep Curfew enforcement is actively engaged.
    public static func isFormalSleepCurfewActive(in container: AppContainer) -> Bool {
        let manager = container.dailyRhythmManager
        guard !manager.isDryRunActive,
              manager.currentPhase == .active,
              let block = manager.activeBlock else {
            return false
        }
        return block.category == .sleep && block.enforcementLevel != .gentleReminder
    }

    /// Returns a rejection reason if switching to `targetStageID` violates formal curfew or active Stage lock.
    public static func stageSwitchBlockReason(
        targetStageID: StageID,
        in container: AppContainer
    ) -> String? {
        let manager = container.dailyRhythmManager
        if manager.isStageLocked(targetStageID) {
            let blockLabel = manager.activeBlock?.name ?? "Curfew"
            return "Curfew active: operation blocked (\(blockLabel) locks this Stage)."
        }
        if isFormalSleepCurfewActive(in: container),
           let block = manager.activeBlock,
           block.showFullScreenOverlay,
           block.fallbackRestStageID != targetStageID.rawValue {
            return "Curfew active: operation blocked (\(block.name) is active)."
        }
        return nil
    }

    /// Returns a rejection reason if applying a layout preset violates formal Sleep Curfew or Stage lock
    /// on the resolved target Stage (`focusedTargetStage() ?? stageManager.activeStage`).
    public static func presetApplyBlockReason(
        targetStageID: StageID? = nil,
        in container: AppContainer
    ) -> String? {
        if isFormalSleepCurfewActive(in: container) {
            let blockLabel = container.dailyRhythmManager.activeBlock?.name ?? "Sleep"
            return "Curfew active: operation blocked (\(blockLabel) curfew prevents preset changes)."
        }
        let resolvedID = targetStageID
            ?? container.focusedTargetStage()?.id
            ?? container.stageManager.activeStageID
        if let resolvedID, container.dailyRhythmManager.isStageLocked(resolvedID) {
            return "Curfew active: operation blocked (target Stage is locked)."
        }
        return nil
    }

    /// Returns a rejection reason if starting/stopping Deep Work violates formal Sleep Curfew.
    public static func deepWorkMutationBlockReason(in container: AppContainer) -> String? {
        if isFormalSleepCurfewActive(in: container) {
            let blockLabel = container.dailyRhythmManager.activeBlock?.name ?? "Sleep"
            return "Curfew active: operation blocked (\(blockLabel) curfew prevents Deep Work changes)."
        }
        return nil
    }

    /// Returns a rejection reason if raising display brightness violates formal Sleep Curfew dimming.
    public static func displayBrightnessBlockReason(
        requestedPercent: Int,
        displayKey: String,
        in container: AppContainer
    ) -> String? {
        guard isFormalSleepCurfewActive(in: container) else { return nil }
        let coordinator = container.displayControlCoordinator
        let state = coordinator.statesByDisplayKey[displayKey]
        let currentEffectivePercent: Int
        if let state {
            if state.ddcSupported {
                currentEffectivePercent = state.brightness
            } else {
                let ratio = 1.0 - (state.softwareDimOpacity / PerDisplayControlPreferenceRecord.maxSoftwareDimOpacity)
                currentEffectivePercent = Int((ratio * 100.0).rounded())
            }
        } else {
            currentEffectivePercent = 0
        }
        let sleepDimCap = container.dailyRhythmManager.configuration.circadianDisplay.targetBrightnessPercent
        if requestedPercent > currentEffectivePercent || requestedPercent > sleepDimCap {
            let blockLabel = container.dailyRhythmManager.activeBlock?.name ?? "Sleep"
            return "Curfew active: operation blocked (\(blockLabel) curfew blocks raising brightness to \(requestedPercent)%)."
        }
        return nil
    }

    /// Returns a rejection reason if changing the display warm preset would weaken eye-care protection
    /// or brighten software dimming during formal Sleep Curfew.
    public static func displayWarmPresetBlockReason(
        preset: DisplayWarmPreset,
        targetDisplayKeys: [String],
        in container: AppContainer
    ) -> String? {
        guard isFormalSleepCurfewActive(in: container) else { return nil }
        let blockLabel = container.dailyRhythmManager.activeBlock?.name ?? "Sleep"
        if preset == .daylight {
            return "Curfew active: operation blocked (\(blockLabel) curfew blocks switching to daylight)."
        }
        let rhythmTint = container.dailyRhythmManager.warmTintOpacity
        let prefs = targetDisplayKeys.map {
            container.displayControlCoordinator.configuration.preference(forDisplayKey: $0)
        }
        let maxCurrentTint = prefs.map(\.warmTintOpacity).max() ?? 0.0
        let requiredTint = max(rhythmTint, maxCurrentTint)
        if preset.warmTintOpacity + 0.001 < requiredTint {
            return "Curfew active: operation blocked (\(blockLabel) curfew blocks reducing warm eye-care tint)."
        }
        let maxCurrentSoftwareDim = prefs.map(\.softwareDimOpacity).max() ?? 0.0
        if preset.softwareDimOpacity + 0.001 < maxCurrentSoftwareDim {
            return "Curfew active: operation blocked (\(blockLabel) curfew blocks brightening software-dimmed display)."
        }
        return nil
    }

    /// Returns a rejection reason if triggering a non-sleep ritual pack violates formal Sleep Curfew.
    public static func ritualPackTriggerBlockReason(in container: AppContainer) -> String? {
        if isFormalSleepCurfewActive(in: container) {
            let blockLabel = container.dailyRhythmManager.activeBlock?.name ?? "Sleep"
            return "Curfew active: operation blocked (\(blockLabel) curfew blocks ritual packs)."
        }
        return nil
    }

    /// Returns a rejection reason if presenting an external UI surface violates formal Sleep Curfew.
    public static func externalUISurfaceBlockReason(in container: AppContainer) -> String? {
        if isFormalSleepCurfewActive(in: container) {
            let blockLabel = container.dailyRhythmManager.activeBlock?.name ?? "Sleep"
            return "Curfew active: operation blocked (\(blockLabel) curfew blocks external UI overlays)."
        }
        return nil
    }
}

// MARK: - CLI Wire Models & Errors

public enum OpenStageCLIExitCode: Int32, Codable, Sendable {
    case success = 0
    case runtimeError = 1
    case usageError = 2
    case curfewBlocked = 3
}

public struct OpenStageCLIRequest: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var arguments: [String]

    public init(schemaVersion: Int = 1, arguments: [String]) {
        self.schemaVersion = schemaVersion
        self.arguments = arguments
    }
}

public struct OpenStageCLIResponse: Codable, Sendable, Equatable {
    public var ok: Bool
    public var exitCode: Int32
    public var message: String
    public var errorCode: String?
    public var jsonPayload: String?

    public init(
        ok: Bool,
        exitCode: Int32,
        message: String,
        errorCode: String? = nil,
        jsonPayload: String? = nil
    ) {
        self.ok = ok
        self.exitCode = exitCode
        self.message = message
        self.errorCode = errorCode
        self.jsonPayload = jsonPayload
    }

    public static func success(message: String, jsonPayload: String? = nil) -> OpenStageCLIResponse {
        OpenStageCLIResponse(
            ok: true,
            exitCode: OpenStageCLIExitCode.success.rawValue,
            message: message,
            errorCode: nil,
            jsonPayload: jsonPayload
        )
    }

    public static func failure(
        exitCode: OpenStageCLIExitCode,
        errorCode: String,
        message: String
    ) -> OpenStageCLIResponse {
        OpenStageCLIResponse(
            ok: false,
            exitCode: exitCode.rawValue,
            message: message,
            errorCode: errorCode,
            jsonPayload: nil
        )
    }
}

public enum OpenStageCLIError: Error, Sendable, Equatable, LocalizedError {
    case socketPathExceedsMaxLength(path: String, byteCount: Int, maxBytes: Int)
    case socketBindFailed(errno: Int32)
    case socketListenFailed(errno: Int32)
    case transportUnavailable(errno: Int32)
    case insecureSocket(reason: String)
    case payloadTooLarge(maxBytes: Int)
    case invalidReply

    public var errorDescription: String? {
        switch self {
        case let .socketPathExceedsMaxLength(path, byteCount, maxBytes):
            return "CLI Unix socket path '\(path)' is \(byteCount) UTF-8 bytes, exceeding sun_path limit of \(maxBytes) bytes."
        case let .socketBindFailed(code):
            return "Failed to bind CLI Unix socket (errno \(code): \(String(cString: strerror(code))))."
        case let .socketListenFailed(code):
            return "Failed to listen on CLI Unix socket (errno \(code): \(String(cString: strerror(code))))."
        case let .transportUnavailable(code):
            return "OpenStage CLI daemon unavailable (errno \(code): \(String(cString: strerror(code))))."
        case let .insecureSocket(reason):
            return "CLI Unix socket security verification failed: \(reason)"
        case let .payloadTooLarge(maxBytes):
            return "CLI request payload exceeded maximum limit of \(maxBytes) bytes."
        case .invalidReply:
            return "Received malformed reply from OpenStage CLI daemon."
        }
    }
}

// MARK: - Command Parser

public enum OpenStageCLICommand: Sendable, Equatable {
    case help
    case status(json: Bool)
    case stageList(json: Bool)
    case stageSwitch(target: String)
    case presetApply(target: String)
    case rhythmStatus(json: Bool)
    case rhythmDeepWorkStart(minutes: Int?)
    case rhythmDeepWorkStop
    case displayBrightness(percent: Int, displayKey: String?)
    case remoteStatus(json: Bool)
    case remoteDisconnect
    case packList(json: Bool)
    case packEnable(target: String)
    case packDisable(target: String)
    case packTrigger(target: String)
    case packImport(path: String)
    case packExport(target: String, outPath: String?)
    case uiNotify(title: String, body: String, symbol: String, durationSeconds: Int?, source: String)
    case uiRim(text: String, durationSeconds: Int, tone: RitualRimTone)
    case uiPacer(title: String, phasesSpec: String, cycles: Int, audio: Bool, placement: RitualPacerPlacement)
    case uiPill(text: String?, symbol: String?, clear: Bool)
    case uiDismiss
    case eventsWatch(prefixes: [String], maxEvents: Int?)
    case invalid(message: String)

    public static let usageText: String = """
    Usage: OpenStage --cli <command> [options]

    Commands:
      --help                                            Show this help text
      status [--json]                                   Show active Stage, Daily Rhythm, and Phone Remote status
      stage list [--json]                               List all Stages
      stage switch <name-or-1-based-index>              Switch active Stage
      preset apply <name-or-uuid>                       Apply a layout preset to the active Stage
      rhythm status [--json]                            Show Daily Rhythm phase and curfew status
      rhythm deep-work start [minutes]                  Start Deep Work shield session
      rhythm deep-work stop                             Stop active Deep Work session
      display brightness <0-100> [--display <key>]      Set display brightness (DDC/CI or software dim)
      remote status [--json]                            Show Phone Remote status
      remote disconnect                                 Revoke and disconnect active Phone Remote session
      pack list [--json]                                List built-in and custom Ritual Packs
      pack enable <id-or-slug>                          Enable a Ritual Pack
      pack disable <id-or-slug>                         Disable a Ritual Pack
      pack trigger <id-or-slug>                         Trigger a Ritual Pack immediately
      pack import <path>                                Import a .openstagepack.json file
      pack export <id-or-slug> [--out <path>]           Export a Ritual Pack to JSON
      ui notify --title <t> [--body <b>] [--symbol <s>] [--duration <sec>] [--source <src>]
      ui rim --text <t> [--duration <sec>] [--tone <accent|warm|calm|warning>]
      ui pacer --title <t> --phases <label:sec,...> [--cycles <n>] [--audio] [--placement <cursor|center>]
      ui pill --text <t> [--symbol <s>] | --clear
      ui dismiss                                        Clear active pack or external overlay
      events watch [--filter <p1,p2>] [--max <n>]       Stream live NDJSON events from events.sock

    Exit codes:
      0  Success
      1  Runtime error (daemon unavailable or target not found)
      2  Invalid command or arguments
      3  Curfew active: operation blocked
    """

    public static func parse(_ rawArguments: [String]) -> OpenStageCLICommand {
        let args = rawArguments.filter { !$0.isEmpty }
        guard let first = args.first else {
            return .help
        }
        switch first {
        case "--help", "-h", "help":
            return .help

        case "status":
            guard let json = parseOptionalJSONFlag(Array(args.dropFirst())) else {
                return .invalid(message: "Usage: OpenStage --cli status [--json]")
            }
            return .status(json: json)

        case "stage":
            guard args.count >= 2 else {
                return .invalid(message: "Usage: OpenStage --cli stage <list [--json] | switch <name-or-index>>")
            }
            switch args[1] {
            case "list":
                guard let json = parseOptionalJSONFlag(Array(args.dropFirst(2))) else {
                    return .invalid(message: "Usage: OpenStage --cli stage list [--json]")
                }
                return .stageList(json: json)
            case "switch":
                let target = args.dropFirst(2).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !target.isEmpty else {
                    return .invalid(message: "Usage: OpenStage --cli stage switch <name-or-1-based-index>")
                }
                return .stageSwitch(target: target)
            default:
                return .invalid(message: "Unknown stage subcommand '\(args[1])'. Expected 'list' or 'switch'.")
            }

        case "preset":
            guard args.count >= 3, args[1] == "apply" else {
                return .invalid(message: "Usage: OpenStage --cli preset apply <name-or-uuid>")
            }
            let target = args.dropFirst(2).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty else {
                return .invalid(message: "Usage: OpenStage --cli preset apply <name-or-uuid>")
            }
            return .presetApply(target: target)

        case "rhythm":
            guard args.count >= 2 else {
                return .invalid(message: "Usage: OpenStage --cli rhythm <status [--json] | deep-work <start [minutes] | stop>>")
            }
            switch args[1] {
            case "status":
                guard let json = parseOptionalJSONFlag(Array(args.dropFirst(2))) else {
                    return .invalid(message: "Usage: OpenStage --cli rhythm status [--json]")
                }
                return .rhythmStatus(json: json)
            case "deep-work":
                guard args.count >= 3 else {
                    return .invalid(message: "Usage: OpenStage --cli rhythm deep-work <start [minutes] | stop>")
                }
                switch args[2] {
                case "start":
                    if args.count == 3 {
                        return .rhythmDeepWorkStart(minutes: nil)
                    }
                    guard args.count == 4, let minutes = Int(args[3]), minutes > 0 else {
                        return .invalid(message: "Usage: OpenStage --cli rhythm deep-work start [positive-minutes]")
                    }
                    return .rhythmDeepWorkStart(minutes: minutes)
                case "stop":
                    guard args.count == 3 else {
                        return .invalid(message: "Usage: OpenStage --cli rhythm deep-work stop")
                    }
                    return .rhythmDeepWorkStop
                default:
                    return .invalid(message: "Unknown deep-work subcommand '\(args[2])'. Expected 'start' or 'stop'.")
                }
            default:
                return .invalid(message: "Unknown rhythm subcommand '\(args[1])'. Expected 'status' or 'deep-work'.")
            }

        case "display":
            guard args.count >= 3, args[1] == "brightness" else {
                return .invalid(message: "Usage: OpenStage --cli display brightness <0-100> [--display <key>]")
            }
            guard let percent = Int(args[2]), (0...100).contains(percent) else {
                return .invalid(message: "Brightness must be an integer between 0 and 100.")
            }
            var displayKey: String?
            var idx = 3
            while idx < args.count {
                if args[idx] == "--display" {
                    guard idx + 1 < args.count else {
                        return .invalid(message: "Missing display key after '--display'.")
                    }
                    let candidate = args[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !candidate.isEmpty else {
                        return .invalid(message: "Display key after '--display' cannot be empty.")
                    }
                    displayKey = candidate
                    idx += 2
                } else {
                    return .invalid(message: "Unexpected argument '\(args[idx])' for display brightness.")
                }
            }
            return .displayBrightness(percent: percent, displayKey: displayKey)

        case "remote":
            guard args.count >= 2 else {
                return .invalid(message: "Usage: OpenStage --cli remote <status [--json] | disconnect>")
            }
            switch args[1] {
            case "status":
                guard let json = parseOptionalJSONFlag(Array(args.dropFirst(2))) else {
                    return .invalid(message: "Usage: OpenStage --cli remote status [--json]")
                }
                return .remoteStatus(json: json)
            case "disconnect":
                guard args.count == 2 else {
                    return .invalid(message: "Usage: OpenStage --cli remote disconnect")
                }
                return .remoteDisconnect
            default:
                return .invalid(message: "Unknown remote subcommand '\(args[1])'. Expected 'status' or 'disconnect'.")
            }

        case "pack":
            return parsePackCommand(Array(args.dropFirst()))

        case "ui":
            return parseUICommand(Array(args.dropFirst()))

        case "events":
            return parseEventsCommand(Array(args.dropFirst()))

        default:
            return .invalid(message: "Unknown command '\(first)'. Run 'OpenStage --cli --help' for usage.")
        }
    }

    private static func parsePackCommand(_ sub: [String]) -> OpenStageCLICommand {
        guard let verb = sub.first else {
            return .invalid(message: "Usage: OpenStage --cli pack <list [--json] | enable | disable | trigger | import | export>")
        }
        let rest = Array(sub.dropFirst())
        switch verb {
        case "list":
            guard let json = parseOptionalJSONFlag(rest) else {
                return .invalid(message: "Usage: OpenStage --cli pack list [--json]")
            }
            return .packList(json: json)
        case "enable":
            let target = rest.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty else { return .invalid(message: "Usage: OpenStage --cli pack enable <id-or-slug>") }
            return .packEnable(target: target)
        case "disable":
            let target = rest.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty else { return .invalid(message: "Usage: OpenStage --cli pack disable <id-or-slug>") }
            return .packDisable(target: target)
        case "trigger":
            let target = rest.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty else { return .invalid(message: "Usage: OpenStage --cli pack trigger <id-or-slug>") }
            return .packTrigger(target: target)
        case "import":
            let path = rest.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { return .invalid(message: "Usage: OpenStage --cli pack import <path>") }
            return .packImport(path: path)
        case "export":
            guard let target = rest.first, !target.hasPrefix("-") else {
                return .invalid(message: "Usage: OpenStage --cli pack export <id-or-slug> [--out <path>]")
            }
            var outPath: String?
            var idx = 1
            while idx < rest.count {
                if rest[idx] == "--out", idx + 1 < rest.count {
                    outPath = rest[idx + 1]
                    idx += 2
                } else {
                    return .invalid(message: "Unexpected argument '\(rest[idx])' in pack export.")
                }
            }
            return .packExport(target: target, outPath: outPath)
        default:
            return .invalid(message: "Unknown pack subcommand '\(verb)'.")
        }
    }

    private static func parseUICommand(_ sub: [String]) -> OpenStageCLICommand {
        guard let verb = sub.first else {
            return .invalid(message: "Usage: OpenStage --cli ui <notify | rim | pacer | pill | dismiss>")
        }
        let rest = Array(sub.dropFirst())
        switch verb {
        case "dismiss":
            return .uiDismiss
        case "notify":
            var title = ""
            var body = ""
            var symbol = "bell.badge.fill"
            var duration: Int? = 12
            var source = "cli"
            var idx = 0
            while idx < rest.count {
                switch rest[idx] {
                case "--title":
                    guard idx + 1 < rest.count else { return .invalid(message: "Missing value for --title.") }
                    title = rest[idx + 1]; idx += 2
                case "--body":
                    guard idx + 1 < rest.count else { return .invalid(message: "Missing value for --body.") }
                    body = rest[idx + 1]; idx += 2
                case "--symbol":
                    guard idx + 1 < rest.count else { return .invalid(message: "Missing value for --symbol.") }
                    symbol = rest[idx + 1]; idx += 2
                case "--duration":
                    guard idx + 1 < rest.count, let val = Int(rest[idx + 1]) else {
                        return .invalid(message: "Invalid integer for --duration.")
                    }
                    duration = val; idx += 2
                case "--source":
                    guard idx + 1 < rest.count else { return .invalid(message: "Missing value for --source.") }
                    source = rest[idx + 1]; idx += 2
                default:
                    return .invalid(message: "Unexpected flag '\(rest[idx])' for ui notify.")
                }
            }
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .invalid(message: "ui notify requires --title <text>.")
            }
            return .uiNotify(title: title, body: body, symbol: symbol, durationSeconds: duration, source: source)
        case "rim":
            var text = ""
            var duration = 8
            var tone: RitualRimTone = .accent
            var idx = 0
            while idx < rest.count {
                switch rest[idx] {
                case "--text":
                    guard idx + 1 < rest.count else { return .invalid(message: "Missing value for --text.") }
                    text = rest[idx + 1]; idx += 2
                case "--duration":
                    guard idx + 1 < rest.count, let val = Int(rest[idx + 1]) else {
                        return .invalid(message: "Invalid integer for --duration.")
                    }
                    duration = val; idx += 2
                case "--tone":
                    guard idx + 1 < rest.count, let parsed = RitualRimTone(rawValue: rest[idx + 1].lowercased()) else {
                        return .invalid(message: "Invalid tone; expected accent, warm, calm, or warning.")
                    }
                    tone = parsed; idx += 2
                default:
                    return .invalid(message: "Unexpected flag '\(rest[idx])' for ui rim.")
                }
            }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .invalid(message: "ui rim requires --text <text>.")
            }
            return .uiRim(text: text, durationSeconds: duration, tone: tone)
        case "pacer":
            var title = ""
            var phasesSpec = ""
            var cycles = 4
            var audio = false
            var placement: RitualPacerPlacement = .screenCenter
            var idx = 0
            while idx < rest.count {
                switch rest[idx] {
                case "--title":
                    guard idx + 1 < rest.count else { return .invalid(message: "Missing value for --title.") }
                    title = rest[idx + 1]; idx += 2
                case "--phases":
                    guard idx + 1 < rest.count else { return .invalid(message: "Missing value for --phases.") }
                    phasesSpec = rest[idx + 1]; idx += 2
                case "--cycles":
                    guard idx + 1 < rest.count, let val = Int(rest[idx + 1]), val > 0 else {
                        return .invalid(message: "Invalid positive integer for --cycles.")
                    }
                    cycles = val; idx += 2
                case "--audio":
                    audio = true; idx += 1
                case "--placement":
                    guard idx + 1 < rest.count else { return .invalid(message: "Missing value for --placement.") }
                    switch rest[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                    case "cursor", "followcursor", "follow-cursor", "follow_cursor":
                        placement = .followCursor
                    case "center", "screencenter", "screen-center", "screen_center":
                        placement = .screenCenter
                    default:
                        return .invalid(message: "Invalid placement '\(rest[idx + 1])'; expected cursor or center.")
                    }
                    idx += 2
                default:
                    return .invalid(message: "Unexpected flag '\(rest[idx])' for ui pacer.")
                }
            }
            guard !title.isEmpty, !phasesSpec.isEmpty else {
                return .invalid(message: "ui pacer requires --title <t> and --phases <label:sec,...>.")
            }
            return .uiPacer(title: title, phasesSpec: phasesSpec, cycles: cycles, audio: audio, placement: placement)
        case "pill":
            var text: String?
            var symbol: String?
            var clear = false
            var idx = 0
            while idx < rest.count {
                switch rest[idx] {
                case "--clear":
                    clear = true; idx += 1
                case "--text":
                    guard idx + 1 < rest.count else { return .invalid(message: "Missing value for --text.") }
                    text = rest[idx + 1]; idx += 2
                case "--symbol":
                    guard idx + 1 < rest.count else { return .invalid(message: "Missing value for --symbol.") }
                    symbol = rest[idx + 1]; idx += 2
                default:
                    return .invalid(message: "Unexpected flag '\(rest[idx])' for ui pill.")
                }
            }
            if !clear && (text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                return .invalid(message: "ui pill requires --text <text> or --clear.")
            }
            return .uiPill(text: text, symbol: symbol, clear: clear)
        default:
            return .invalid(message: "Unknown ui subcommand '\(verb)'.")
        }
    }

    private static func parseEventsCommand(_ sub: [String]) -> OpenStageCLICommand {
        guard sub.first == "watch" else {
            return .invalid(message: "Usage: OpenStage --cli events watch [--filter <p1,p2>] [--max <n>]")
        }
        var prefixes: [String] = []
        var maxEvents: Int?
        var idx = 1
        while idx < sub.count {
            switch sub[idx] {
            case "--filter":
                guard idx + 1 < sub.count else { return .invalid(message: "Missing value for --filter.") }
                prefixes = sub[idx + 1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                idx += 2
            case "--max":
                guard idx + 1 < sub.count, let val = Int(sub[idx + 1]), val > 0 else {
                    return .invalid(message: "Invalid positive integer for --max.")
                }
                maxEvents = val; idx += 2
            default:
                return .invalid(message: "Unexpected argument '\(sub[idx])' in events watch.")
            }
        }
        return .eventsWatch(prefixes: prefixes, maxEvents: maxEvents)
    }

    private static func parseOptionalJSONFlag(_ trailing: [String]) -> Bool? {
        if trailing.isEmpty { return false }
        if trailing == ["--json"] { return true }
        return nil
    }
}

// MARK: - Live MainActor Command Dispatcher

@MainActor
public enum OpenStageCLIDispatcher {
    public static func dispatch(
        _ request: OpenStageCLIRequest,
        container: AppContainer
    ) async -> OpenStageCLIResponse {
        let command = OpenStageCLICommand.parse(request.arguments)
        switch command {
        case .help:
            return .success(message: OpenStageCLICommand.usageText)

        case let .invalid(message):
            return .failure(exitCode: .usageError, errorCode: "usage_error", message: message)

        case let .status(asJSON):
            return handleStatus(container: container, asJSON: asJSON)

        case let .stageList(asJSON):
            return handleStageList(container: container, asJSON: asJSON)

        case let .stageSwitch(target):
            return await handleStageSwitch(target: target, container: container)

        case let .presetApply(target):
            return await handlePresetApply(target: target, container: container)

        case let .rhythmStatus(asJSON):
            return handleRhythmStatus(container: container, asJSON: asJSON)

        case let .rhythmDeepWorkStart(minutes):
            return await handleDeepWorkStart(minutes: minutes, container: container)

        case .rhythmDeepWorkStop:
            return await handleDeepWorkStop(container: container)

        case let .displayBrightness(percent, displayKey):
            return handleDisplayBrightness(percent: percent, requestedDisplayKey: displayKey, container: container)

        case let .remoteStatus(asJSON):
            return handleRemoteStatus(container: container, asJSON: asJSON)

        case .remoteDisconnect:
            return await handleRemoteDisconnect(container: container)

        case let .packList(asJSON):
            return handlePackList(container: container, asJSON: asJSON)

        case let .packEnable(target):
            return handlePackSetEnabled(target: target, enabled: true, container: container)

        case let .packDisable(target):
            return handlePackSetEnabled(target: target, enabled: false, container: container)

        case let .packTrigger(target):
            return handlePackTrigger(target: target, container: container)

        case let .packImport(path):
            return handlePackImport(path: path, container: container)

        case let .packExport(target, outPath):
            return handlePackExport(target: target, outPath: outPath, container: container)

        case let .uiNotify(title, body, symbol, durationSeconds, source):
            return handleUINotify(title: title, body: body, symbol: symbol, durationSeconds: durationSeconds, source: source, container: container)

        case let .uiRim(text, durationSeconds, tone):
            return handleUIRim(text: text, durationSeconds: durationSeconds, tone: tone, container: container)

        case let .uiPacer(title, phasesSpec, cycles, audio, placement):
            return handleUIPacer(title: title, phasesSpec: phasesSpec, cycles: cycles, audio: audio, placement: placement, container: container)

        case let .uiPill(text, symbol, clear):
            return handleUIPill(text: text, symbol: symbol, clear: clear, container: container)

        case .uiDismiss:
            if let blocked = requireControlPlaneEnabled(in: container) {
                return blocked
            }
            guard container.extensionsCoordinator.engine.externalUISurfacesEnabled else {
                return .failure(exitCode: .runtimeError, errorCode: "external_surfaces_disabled", message: "External UI surfaces are disabled in Settings.")
            }
            container.extensionsCoordinator.engine.dismissActiveSurface(source: "cli")
            return .success(message: "Cleared active overlay.")

        case .eventsWatch:
            return .failure(
                exitCode: .usageError,
                errorCode: "stream_direct_only",
                message: "events watch connects directly to events.sock via OpenStage --cli events watch."
            )
        }
    }

    private static func requireControlPlaneEnabled(in container: AppContainer) -> OpenStageCLIResponse? {
        guard container.extensionsCoordinator.engine.controlPlaneEnabled else {
            return .failure(
                exitCode: .runtimeError,
                errorCode: "control_plane_disabled",
                message: "External control plane is disabled in Settings."
            )
        }
        return nil
    }

    private struct PackListItemJSONPayload: Encodable {
        let id: String
        let slug: String
        let name: String
        let category: String
        let presentation: String
        let enabled: Bool
        let isBuiltIn: Bool
        let todayCount: Int
    }

    private static func handlePackList(container: AppContainer, asJSON: Bool) -> OpenStageCLIResponse {
        let engine = container.extensionsCoordinator.engine
        let lines = engine.packs.map { pack in
            let state = pack.enabled ? "on" : "off"
            let count = engine.todayCompletionCount(for: pack.id)
            return "\(pack.enabled ? "*" : " ") \(pack.slug) — \(pack.name) [\(state), \(pack.presentation.rawValue), today:\(count)]"
        }
        let summary = lines.joined(separator: "\n")
        guard asJSON else {
            return .success(message: summary)
        }
        let items = engine.packs.map { pack in
            PackListItemJSONPayload(
                id: pack.id.uuidString,
                slug: pack.slug,
                name: pack.name,
                category: pack.category.rawValue,
                presentation: pack.presentation.rawValue,
                enabled: pack.enabled,
                isBuiltIn: pack.isBuiltIn,
                todayCount: engine.todayCompletionCount(for: pack.id)
            )
        }
        return .success(message: summary, jsonPayload: encodeJSON(items))
    }

    private static func handlePackSetEnabled(target: String, enabled: Bool, container: AppContainer) -> OpenStageCLIResponse {
        let engine = container.extensionsCoordinator.engine
        guard engine.controlPlaneEnabled else {
            return .failure(exitCode: .runtimeError, errorCode: "control_plane_disabled", message: "External control plane is disabled in Settings.")
        }
        if let blocked = OpenStageCurfewInterlock.ritualPackTriggerBlockReason(in: container) {
            return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: blocked)
        }
        do {
            let updated = try engine.setPackEnabled(enabled, matching: target)
            return .success(message: "\(updated.slug) \(enabled ? "enabled" : "disabled").")
        } catch {
            return .failure(exitCode: .runtimeError, errorCode: "pack_error", message: error.localizedDescription)
        }
    }

    private static func handlePackTrigger(target: String, container: AppContainer) -> OpenStageCLIResponse {
        let engine = container.extensionsCoordinator.engine
        guard engine.controlPlaneEnabled else {
            return .failure(exitCode: .runtimeError, errorCode: "control_plane_disabled", message: "External control plane is disabled in Settings.")
        }
        if let blocked = OpenStageCurfewInterlock.ritualPackTriggerBlockReason(in: container) {
            return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: blocked)
        }
        do {
            let triggered = try engine.triggerPack(
                matching: target,
                context: container.extensionsCoordinator.currentContext(),
                source: "cli"
            )
            return .success(message: "Triggered '\(triggered.name)'.")
        } catch let error as RitualPackEngineError {
            if case let .curfewBlocked(reason) = error {
                return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: reason)
            }
            return .failure(exitCode: .runtimeError, errorCode: "pack_error", message: error.localizedDescription)
        } catch {
            return .failure(exitCode: .runtimeError, errorCode: "pack_error", message: error.localizedDescription)
        }
    }

    private static func handlePackImport(path: String, container: AppContainer) -> OpenStageCLIResponse {
        let engine = container.extensionsCoordinator.engine
        guard engine.controlPlaneEnabled else {
            return .failure(exitCode: .runtimeError, errorCode: "control_plane_disabled", message: "External control plane is disabled in Settings.")
        }
        if let blocked = OpenStageCurfewInterlock.ritualPackTriggerBlockReason(in: container) {
            return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: blocked)
        }
        do {
            let expanded = NSString(string: path).expandingTildeInPath
            let data = try Data(contentsOf: URL(fileURLWithPath: expanded))
            let imported = try engine.importPacksJSON(data)
            return .success(message: "Imported \(imported.count) module(s): \(imported.map(\.slug).joined(separator: ", ")).")
        } catch {
            return .failure(exitCode: .runtimeError, errorCode: "pack_import_failed", message: error.localizedDescription)
        }
    }

    private static func handlePackExport(target: String, outPath: String?, container: AppContainer) -> OpenStageCLIResponse {
        if outPath != nil, let blocked = requireControlPlaneEnabled(in: container) {
            return blocked
        }
        let engine = container.extensionsCoordinator.engine
        guard let matched = engine.pack(matching: target) else {
            return .failure(exitCode: .runtimeError, errorCode: "pack_not_found", message: "Ritual pack not found: '\(target)'.")
        }
        do {
            let data = try engine.exportPacksJSON(packID: matched.id)
            if let outPath {
                let expanded = NSString(string: outPath).expandingTildeInPath
                try data.write(to: URL(fileURLWithPath: expanded), options: .atomic)
                return .success(message: "Exported '\(matched.slug)' to \(expanded).")
            }
            let text = String(data: data, encoding: .utf8) ?? "{}"
            return .success(message: text, jsonPayload: text)
        } catch {
            return .failure(exitCode: .runtimeError, errorCode: "pack_export_failed", message: error.localizedDescription)
        }
    }

    private static func handleUINotify(
        title: String,
        body: String,
        symbol: String,
        durationSeconds: Int?,
        source: String,
        container: AppContainer
    ) -> OpenStageCLIResponse {
        if let blocked = OpenStageCurfewInterlock.externalUISurfaceBlockReason(in: container) {
            return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: blocked)
        }
        do {
            try container.extensionsCoordinator.engine.presentExternalCard(
                title: title,
                body: body,
                symbolName: symbol,
                durationSeconds: durationSeconds,
                source: source,
                context: container.extensionsCoordinator.currentContext()
            )
            return .success(message: "Displayed notification card '\(title)'.")
        } catch let error as RitualPackEngineError {
            if case let .curfewBlocked(reason) = error {
                return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: reason)
            }
            return .failure(exitCode: .runtimeError, errorCode: "ui_error", message: error.localizedDescription)
        } catch {
            return .failure(exitCode: .runtimeError, errorCode: "ui_error", message: error.localizedDescription)
        }
    }

    private static func handleUIRim(
        text: String,
        durationSeconds: Int,
        tone: RitualRimTone,
        container: AppContainer
    ) -> OpenStageCLIResponse {
        if let blocked = OpenStageCurfewInterlock.externalUISurfaceBlockReason(in: container) {
            return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: blocked)
        }
        do {
            try container.extensionsCoordinator.engine.presentExternalRim(
                text: text,
                tone: tone,
                durationSeconds: durationSeconds,
                source: "cli",
                context: container.extensionsCoordinator.currentContext()
            )
            return .success(message: "Displayed rim glow '\(text)'.")
        } catch let error as RitualPackEngineError {
            if case let .curfewBlocked(reason) = error {
                return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: reason)
            }
            return .failure(exitCode: .runtimeError, errorCode: "ui_error", message: error.localizedDescription)
        } catch {
            return .failure(exitCode: .runtimeError, errorCode: "ui_error", message: error.localizedDescription)
        }
    }

    private static func handleUIPacer(
        title: String,
        phasesSpec: String,
        cycles: Int,
        audio: Bool,
        placement: RitualPacerPlacement,
        container: AppContainer
    ) -> OpenStageCLIResponse {
        if let blocked = OpenStageCurfewInterlock.externalUISurfaceBlockReason(in: container) {
            return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: blocked)
        }
        let phases: [PacerPhaseStepRecord] = phasesSpec
            .split(separator: ",")
            .compactMap { part -> PacerPhaseStepRecord? in
                let pieces = part.split(separator: ":", maxSplits: 1)
                guard pieces.count == 2,
                      let sec = Int(pieces[1].trimmingCharacters(in: .whitespacesAndNewlines)),
                      sec > 0 else {
                    return nil
                }
                let label = String(pieces[0]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !label.isEmpty else { return nil }
                let lower = label.lowercased()
                let kind: PacerPhaseKind
                if label.contains("收") || lower.contains("contract") || lower.contains("squeeze") {
                    kind = .contract
                } else if label.contains("屏") || lower.contains("hold") {
                    kind = .hold
                } else if label.contains("吸") || lower.contains("inhale") {
                    kind = .inhale
                } else if label.contains("呼") || lower.contains("exhale") {
                    kind = .exhale
                } else if label.contains("伸") || label.contains("动") || lower.contains("move") || lower.contains("stretch") {
                    kind = .move
                } else {
                    kind = .relax
                }
                return PacerPhaseStepRecord(label: label, kind: kind, durationSeconds: sec)
            }
        guard !phases.isEmpty else {
            return .failure(
                exitCode: .usageError,
                errorCode: "invalid_phases",
                message: "Expected --phases formatted like '收缩:5,放松:5'."
            )
        }
        do {
            try container.extensionsCoordinator.engine.presentExternalPacer(
                title: title,
                phases: phases,
                cycles: cycles,
                enableAudioCue: audio,
                placement: placement,
                source: "cli",
                context: container.extensionsCoordinator.currentContext()
            )
            return .success(message: "Started pacer '\(title)'.")
        } catch let error as RitualPackEngineError {
            if case let .curfewBlocked(reason) = error {
                return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: reason)
            }
            return .failure(exitCode: .runtimeError, errorCode: "ui_error", message: error.localizedDescription)
        } catch {
            return .failure(exitCode: .runtimeError, errorCode: "ui_error", message: error.localizedDescription)
        }
    }

    private static func handleUIPill(
        text: String?,
        symbol: String?,
        clear: Bool,
        container: AppContainer
    ) -> OpenStageCLIResponse {
        if let blocked = requireControlPlaneEnabled(in: container) {
            return blocked
        }
        guard container.extensionsCoordinator.engine.externalUISurfacesEnabled else {
            return .failure(exitCode: .runtimeError, errorCode: "external_surfaces_disabled", message: "External UI surfaces are disabled in Settings.")
        }
        if clear {
            container.extensionsCoordinator.engine.clearExternalPill()
            return .success(message: "Cleared MenuBar status pill.")
        }
        if let blocked = OpenStageCurfewInterlock.externalUISurfaceBlockReason(in: container) {
            return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: blocked)
        }
        do {
            try container.extensionsCoordinator.engine.setExternalPill(
                text: text ?? "",
                symbolName: symbol,
                source: "cli",
                context: container.extensionsCoordinator.currentContext()
            )
            return .success(message: "Updated MenuBar status pill.")
        } catch let error as RitualPackEngineError {
            if case let .curfewBlocked(reason) = error {
                return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: reason)
            }
            return .failure(exitCode: .runtimeError, errorCode: "ui_error", message: error.localizedDescription)
        } catch {
            return .failure(exitCode: .runtimeError, errorCode: "ui_error", message: error.localizedDescription)
        }
    }

    // MARK: - Subcommand Handlers

    private struct StatusJSONPayload: Encodable {
        struct RhythmPayload: Encodable {
            let phase: String
            let activeBlockName: String?
            let dryRun: Bool
            let deepWorkActive: Bool
            let deepWorkEndsAt: String?
            let formalSleepCurfewActive: Bool
        }
        struct RemotePayload: Encodable {
            let enabled: Bool
            let connected: Bool
            let phase: String
            let activeAppName: String?
            let listeningPort: UInt16?
        }
        let activeStageID: String?
        let activeStageName: String?
        let activeStageIndex: Int?
        let activeStageMode: String?
        let stageCount: Int
        let eventsSocketPath: String
        let rhythm: RhythmPayload
        let remote: RemotePayload
    }

    private struct StageListItemJSONPayload: Encodable {
        let index: Int
        let id: String
        let name: String
        let mode: String
        let windowCount: Int
        let isActive: Bool
        let isLocked: Bool
    }

    private struct RhythmStatusJSONPayload: Encodable {
        let masterEnabled: Bool
        let dryRun: Bool
        let phase: String
        let activeBlockName: String?
        let activeBlockCategory: String?
        let endsAtISO8601: String?
        let deepWorkActive: Bool
        let deepWorkEndsAtISO8601: String?
        let formalSleepCurfewActive: Bool
        let lockedStageIDs: [String]
    }

    private struct RemoteStatusJSONPayload: Encodable {
        let enabled: Bool
        let phase: String
        let connected: Bool
        let listeningPort: UInt16?
        let localURL: String?
        let privateURL: String?
        let activeAppName: String?
        let isInteractive: Bool
        let curfewLocked: Bool
    }

    private static func handleStatus(container: AppContainer, asJSON: Bool) -> OpenStageCLIResponse {
        let stages = container.stageManager.stages
        let activeStage = container.stageManager.activeStage
        let activeIndex = activeStage.flatMap { active in
            stages.firstIndex(where: { $0.id == active.id }).map { $0 + 1 }
        }
        let rhythm = container.dailyRhythmManager
        let remote = container.singleWindowRemoteManager
        let remoteConnected = (remote.status.phase == .streaming || remote.status.phase == .viewOnly)
        let iso = ISO8601DateFormatter()

        let summary = [
            "Stage: \(activeStage?.name ?? "None") (\(activeIndex.map(String.init) ?? "-")/\(stages.count), mode: \(activeStage?.mode.rawValue ?? "none"))",
            "Rhythm: \(rhythm.currentPhase.rawValue) (dryRun: \(rhythm.isDryRunActive), deepWork: \(rhythm.isDeepWorkActive))",
            "Remote: enabled=\(remote.configuration.enabled), connected=\(remoteConnected)"
        ].joined(separator: "\n")

        guard asJSON else {
            return .success(message: summary)
        }

        let payload = StatusJSONPayload(
            activeStageID: activeStage?.id.rawValue.uuidString,
            activeStageName: activeStage?.name,
            activeStageIndex: activeIndex,
            activeStageMode: activeStage?.mode.rawValue,
            stageCount: stages.count,
            eventsSocketPath: container.extensionsCoordinator.eventBus.socketURL.path,
            rhythm: .init(
                phase: rhythm.currentPhase.rawValue,
                activeBlockName: rhythm.activeBlock?.name,
                dryRun: rhythm.isDryRunActive,
                deepWorkActive: rhythm.isDeepWorkActive,
                deepWorkEndsAt: rhythm.deepWorkEndsAt.map { iso.string(from: $0) },
                formalSleepCurfewActive: OpenStageCurfewInterlock.isFormalSleepCurfewActive(in: container)
            ),
            remote: .init(
                enabled: remote.configuration.enabled,
                connected: remoteConnected,
                phase: remotePhaseLabel(remote.status.phase),
                activeAppName: remote.status.activeAppName,
                listeningPort: remote.status.listeningPort
            )
        )
        return .success(message: summary, jsonPayload: encodeJSON(payload))
    }

    private static func handleStageList(container: AppContainer, asJSON: Bool) -> OpenStageCLIResponse {
        let stages = container.stageManager.stages
        let activeID = container.stageManager.activeStageID
        let lines = stages.enumerated().map { idx, stage in
            let marker = (stage.id == activeID) ? "*" : " "
            let lockedTag = container.dailyRhythmManager.isStageLocked(stage.id) ? " [locked]" : ""
            return "\(marker) \(idx + 1). \(stage.name) [\(stage.mode.rawValue), \(stage.windows.count) win]\(lockedTag)"
        }
        let summary = lines.isEmpty ? "No stages." : lines.joined(separator: "\n")
        guard asJSON else {
            return .success(message: summary)
        }
        let items: [StageListItemJSONPayload] = stages.enumerated().map { idx, stage in
            StageListItemJSONPayload(
                index: idx + 1,
                id: stage.id.rawValue.uuidString,
                name: stage.name,
                mode: stage.mode.rawValue,
                windowCount: stage.windows.count,
                isActive: stage.id == activeID,
                isLocked: container.dailyRhythmManager.isStageLocked(stage.id)
            )
        }
        return .success(message: summary, jsonPayload: encodeJSON(items))
    }

    private static func handleStageSwitch(target: String, container: AppContainer) async -> OpenStageCLIResponse {
        if let blocked = requireControlPlaneEnabled(in: container) {
            return blocked
        }
        guard let stage = resolveStage(matching: target, in: container) else {
            return .failure(
                exitCode: .runtimeError,
                errorCode: "stage_not_found",
                message: "Stage not found: '\(target)'."
            )
        }
        if let blocked = OpenStageCurfewInterlock.stageSwitchBlockReason(targetStageID: stage.id, in: container) {
            return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: blocked)
        }
        do {
            let result = try await container.stageManager.switchToStage(stage.id, reason: .userAction)
            if case .cancelled = result {
                return .failure(
                    exitCode: .curfewBlocked,
                    errorCode: "curfew_active",
                    message: "Curfew active: operation blocked."
                )
            }
            return .success(message: "Switched to Stage '\(stage.name)'.")
        } catch {
            return .failure(
                exitCode: .runtimeError,
                errorCode: "stage_switch_failed",
                message: "Failed to switch stage: \(error.localizedDescription)"
            )
        }
    }

    public static func resolvePresetTargetStage(in container: AppContainer) -> Stage? {
        container.focusedTargetStage() ?? container.stageManager.activeStage
    }

    private static func handlePresetApply(target: String, container: AppContainer) async -> OpenStageCLIResponse {
        if let blocked = requireControlPlaneEnabled(in: container) {
            return blocked
        }
        let targetStage = resolvePresetTargetStage(in: container)
        if let blocked = OpenStageCurfewInterlock.presetApplyBlockReason(
            targetStageID: targetStage?.id,
            in: container
        ) {
            return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: blocked)
        }
        let allPresets = container.tabbedPresetStore.allPresets()
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched: BentoPreset? = {
            if let uuid = UUID(uuidString: trimmed),
               let byID = allPresets.first(where: { $0.id == uuid }) {
                return byID
            }
            return allPresets.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame })
        }()
        guard let preset = matched else {
            return .failure(
                exitCode: .runtimeError,
                errorCode: "preset_not_found",
                message: "Preset not found: '\(trimmed)'."
            )
        }
        await container.handlePresetSelectPreset(preset.id)
        if let targetStageID = targetStage?.id,
           container.tabbedPresetStore.assignedPresetID(for: targetStageID) != preset.id {
            try? container.tabbedPresetStore.assignPreset(preset.id, to: targetStageID, persist: true)
        }
        return .success(message: "Applied preset '\(preset.name)'.")
    }

    private static func handleRhythmStatus(container: AppContainer, asJSON: Bool) -> OpenStageCLIResponse {
        let manager = container.dailyRhythmManager
        let iso = ISO8601DateFormatter()
        let formalSleepCurfew = OpenStageCurfewInterlock.isFormalSleepCurfewActive(in: container)
        let summary = "Phase: \(manager.currentPhase.rawValue) · Block: \(manager.activeBlock?.name ?? "None") · Dry-Run: \(manager.isDryRunActive ? "on" : "off") · Deep Work: \(manager.isDeepWorkActive ? "active" : "off")"
        guard asJSON else {
            return .success(message: summary)
        }
        let lockedIDs = container.stageManager.stages
            .filter { manager.isStageLocked($0.id) }
            .map { $0.id.rawValue.uuidString }
        let payload = RhythmStatusJSONPayload(
            masterEnabled: manager.configuration.masterEnabled,
            dryRun: manager.isDryRunActive,
            phase: manager.currentPhase.rawValue,
            activeBlockName: manager.activeBlock?.name,
            activeBlockCategory: manager.activeBlock?.category.rawValue,
            endsAtISO8601: manager.currentPhaseEndsAt.map { iso.string(from: $0) },
            deepWorkActive: manager.isDeepWorkActive,
            deepWorkEndsAtISO8601: manager.deepWorkEndsAt.map { iso.string(from: $0) },
            formalSleepCurfewActive: formalSleepCurfew,
            lockedStageIDs: lockedIDs
        )
        return .success(message: summary, jsonPayload: encodeJSON(payload))
    }

    private static func handleDeepWorkStart(minutes: Int?, container: AppContainer) async -> OpenStageCLIResponse {
        if let blocked = requireControlPlaneEnabled(in: container) {
            return blocked
        }
        if let blocked = OpenStageCurfewInterlock.deepWorkMutationBlockReason(in: container) {
            return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: blocked)
        }
        let manager = container.dailyRhythmManager
        let resolvedMinutes = minutes ?? manager.configuration.deepWorkDefaults.defaultDurationMinutes
        let clampedMinutes = min(max(15, resolvedMinutes), 180)
        let activeID = container.stageManager.activeStageID?.rawValue
        let shielded = manager.configuration.deepWorkDefaults.shieldedStageIDs.isEmpty
            ? container.stageManager.stages.filter { $0.id.rawValue != activeID }.map(\.id.rawValue)
            : manager.configuration.deepWorkDefaults.shieldedStageIDs
        await manager.startDeepWorkShield(durationMinutes: clampedMinutes, shieldedStageIDs: shielded)
        container.syncDailyRhythmPresentation()
        return .success(message: "Deep Work started for \(clampedMinutes) minutes.")
    }

    private static func handleDeepWorkStop(container: AppContainer) async -> OpenStageCLIResponse {
        if let blocked = requireControlPlaneEnabled(in: container) {
            return blocked
        }
        if let blocked = OpenStageCurfewInterlock.deepWorkMutationBlockReason(in: container) {
            return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: blocked)
        }
        await container.dailyRhythmManager.stopDeepWorkShield(completedNaturally: false)
        container.syncDailyRhythmPresentation()
        return .success(message: "Deep Work stopped.")
    }

    private static func handleDisplayBrightness(
        percent: Int,
        requestedDisplayKey: String?,
        container: AppContainer
    ) -> OpenStageCLIResponse {
        if let blocked = requireControlPlaneEnabled(in: container) {
            return blocked
        }
        let monitors = container.monitorManager.connectedMonitors()
        let resolvedKey: String?
        if let query = requestedDisplayKey {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if let monitor = Self.resolveMonitor(matching: trimmed, from: monitors, in: container) {
                resolvedKey = monitor.stableKey
            } else {
                return .failure(
                    exitCode: .runtimeError,
                    errorCode: "display_not_found",
                    message: "Display not found: '\(trimmed)'."
                )
            }
        } else {
            let fallbackMonitor = monitors.first(where: { !$0.isBuiltIn && !$0.isMirrored })
                ?? monitors.first(where: { !$0.isMirrored })
                ?? monitors.first
            resolvedKey = fallbackMonitor?.stableKey
        }

        guard let targetKey = resolvedKey else {
            return .failure(
                exitCode: .runtimeError,
                errorCode: "display_not_found",
                message: "No connected display available."
            )
        }

        if let blocked = OpenStageCurfewInterlock.displayBrightnessBlockReason(
            requestedPercent: percent,
            displayKey: targetKey,
            in: container
        ) {
            return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: blocked)
        }

        container.displayControlCoordinator.setBrightness(percent, forDisplayKey: targetKey, showHUD: false)
        return .success(message: "Set display '\(targetKey)' brightness to \(percent)%.")
    }

    private static func handleRemoteStatus(container: AppContainer, asJSON: Bool) -> OpenStageCLIResponse {
        let remote = container.singleWindowRemoteManager
        let status = remote.status
        let connected = (status.phase == .streaming || status.phase == .viewOnly)
        let phaseText = remotePhaseLabel(status.phase)
        let summary = "Remote: enabled=\(remote.configuration.enabled), phase=\(phaseText), connected=\(connected)"
        guard asJSON else {
            return .success(message: summary)
        }
        let payload = RemoteStatusJSONPayload(
            enabled: remote.configuration.enabled,
            phase: phaseText,
            connected: connected,
            listeningPort: status.listeningPort,
            localURL: status.localURL?.absoluteString,
            privateURL: status.privateURL?.absoluteString,
            activeAppName: status.activeAppName,
            isInteractive: status.isInteractive,
            curfewLocked: remote.curfewState.isLocked
        )
        return .success(message: summary, jsonPayload: encodeJSON(payload))
    }

    private static func handleRemoteDisconnect(container: AppContainer) async -> OpenStageCLIResponse {
        if let blocked = requireControlPlaneEnabled(in: container) {
            return blocked
        }
        container.menuBarManager.remoteWindowActiveAppName = nil
        await container.singleWindowRemoteManager.disconnectAndRevoke()
        return .success(message: "Disconnected and revoked active phone remote session.")
    }

    // MARK: - Helpers

    public static func resolveStage(matching query: String, in container: AppContainer) -> Stage? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let stages = container.stageManager.stages
        if let byName = stages.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return byName
        }
        if let oneBased = Int(trimmed), oneBased >= 1, oneBased <= stages.count {
            return stages[oneBased - 1]
        }
        if let uuid = UUID(uuidString: trimmed),
           let byUUID = stages.first(where: { $0.id.rawValue == uuid }) {
            return byUUID
        }
        return nil
    }

    public static func resolveMonitor(
        matching query: String,
        from monitors: [MonitorSnapshot],
        in container: AppContainer
    ) -> MonitorSnapshot? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for mon in monitors {
            if mon.stableKey.caseInsensitiveCompare(trimmed) == .orderedSame {
                return mon
            }
            if mon.fingerprint.displayUUID.caseInsensitiveCompare(trimmed) == .orderedSame {
                return mon
            }
            if mon.localizedName.caseInsensitiveCompare(trimmed) == .orderedSame {
                return mon
            }
            if let nick = container.monitorNicknameStore.nickname(forStableKey: mon.stableKey),
               nick.caseInsensitiveCompare(trimmed) == .orderedSame {
                return mon
            }
        }
        return nil
    }

    private static func remotePhaseLabel(_ phase: RemoteSessionPhase) -> String {
        switch phase {
        case .disabled: return "disabled"
        case .ready: return "ready"
        case .streaming: return "streaming"
        case .viewOnly: return "viewOnly"
        case let .paused(reason): return "paused:\(reason)"
        case .curfewLocked: return "curfewLocked"
        case let .failed(reason): return "failed:\(reason)"
        }
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
    }
}

// MARK: - AF_UNIX Socket Server (0600 + getpeereid UID Verification + 16KB Cap + 2s Timeout)

public final class OpenStageCLISocketServer: @unchecked Sendable {
    public static let maxSunPathBytes = UnixSocketSingleInstanceTransport.maxSunPathBytes
    public static let maxRequestBytes = 16_384
    public static let socketTimeoutSeconds = 2

    public let socketURL: URL
    private let acceptQueue = DispatchQueue(label: "com.openstage.cli.accept", qos: .userInitiated)
    private let clientConcurrencyLimit = DispatchSemaphore(value: 16)
    private let stateLock = OSAllocatedUnfairLock<ListenerState>(initialState: ListenerState())

    private struct ListenerState {
        var listeningFD: Int32 = -1
        var readSource: DispatchSourceRead?
        var didBindSocket: Bool = false
    }

    public init(socketURL: URL) {
        self.socketURL = UnixSocketSingleInstanceTransport.resolvedSocketURL(preferred: socketURL)
    }

    deinit {
        stopListening()
    }

    public var isListening: Bool {
        stateLock.withLock { $0.readSource != nil && $0.listeningFD >= 0 }
    }

    public func startListening(
        onRequest: @escaping @Sendable (OpenStageCLIRequest) async -> OpenStageCLIResponse
    ) throws {
        try Self.validateSocketPath(socketURL)
        stopListening()

        let parentDir = socketURL.deletingLastPathComponent()
        let perUserFallbackName = "os-\(Darwin.geteuid())"
        try FileManager.default.createDirectory(
            at: parentDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        var dirStat = Darwin.stat()
        if Darwin.lstat(parentDir.path, &dirStat) == 0,
           (dirStat.st_mode & S_IFMT) == S_IFDIR,
           dirStat.st_uid == Darwin.geteuid() {
            _ = Darwin.chmod(parentDir.path, 0o700)
        } else if parentDir.lastPathComponent == perUserFallbackName {
            throw OpenStageCLIError.socketBindFailed(errno: EACCES)
        }
        _ = Darwin.unlink(socketURL.path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 {
            throw OpenStageCLIError.socketBindFailed(errno: Darwin.errno)
        }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = try Self.makeSockAddr(path: socketURL.path)
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if bindResult != 0 {
            let code = Darwin.errno
            _ = Darwin.close(fd)
            throw OpenStageCLIError.socketBindFailed(errno: code)
        }
        _ = Darwin.chmod(socketURL.path, 0o600)

        if Darwin.listen(fd, 16) != 0 {
            let code = Darwin.errno
            _ = Darwin.close(fd)
            _ = Darwin.unlink(socketURL.path)
            throw OpenStageCLIError.socketListenFailed(errno: code)
        }

        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections(listeningFD: fd, onRequest: onRequest)
        }
        source.setCancelHandler {
            _ = Darwin.close(fd)
        }

        stateLock.withLock { state in
            state.listeningFD = fd
            state.readSource = source
            state.didBindSocket = true
        }
        source.resume()
    }

    public func stopListening() {
        let (source, shouldUnlink) = stateLock.withLock { state -> (DispatchSourceRead?, Bool) in
            let existing = state.readSource
            let ownedSocket = state.didBindSocket || state.listeningFD >= 0 || existing != nil
            state.readSource = nil
            state.listeningFD = -1
            state.didBindSocket = false
            return (existing, ownedSocket)
        }
        source?.cancel()
        if shouldUnlink {
            _ = Darwin.unlink(socketURL.path)
        }
    }

    private func acceptPendingConnections(
        listeningFD: Int32,
        onRequest: @escaping @Sendable (OpenStageCLIRequest) async -> OpenStageCLIResponse
    ) {
        while true {
            var clientAddr = sockaddr_un()
            var addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(listeningFD, sockPtr, &addrLen)
                }
            }
            if clientFD < 0 {
                break
            }

            guard clientConcurrencyLimit.wait(timeout: .now()) == .success else {
                _ = Darwin.close(clientFD)
                continue
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else {
                    _ = Darwin.close(clientFD)
                    return
                }
                defer { self.clientConcurrencyLimit.signal() }
                self.handleClient(clientFD, onRequest: onRequest)
            }
        }
    }

    private func handleClient(
        _ clientFD: Int32,
        onRequest: @escaping @Sendable (OpenStageCLIRequest) async -> OpenStageCLIResponse
    ) {
        defer { _ = Darwin.close(clientFD) }

        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard Darwin.getpeereid(clientFD, &peerUID, &peerGID) == 0,
              peerUID == Darwin.geteuid() else {
            OpenStageLog.app.warning("Rejected CLI socket connection from unauthorized peer UID \(peerUID).")
            return
        }

        let flags = Darwin.fcntl(clientFD, F_GETFL, 0)
        if flags >= 0, (flags & O_NONBLOCK) != 0 {
            _ = Darwin.fcntl(clientFD, F_SETFL, flags & ~O_NONBLOCK)
        }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var timeout = timeval(tv_sec: Self.socketTimeoutSeconds, tv_usec: 0)
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        let requestData: Data
        do {
            requestData = try Self.readLine(from: clientFD, maxBytes: Self.maxRequestBytes)
        } catch OpenStageCLIError.payloadTooLarge {
            let reply = OpenStageCLIResponse.failure(
                exitCode: .usageError,
                errorCode: "payload_too_large",
                message: "CLI request exceeded \(Self.maxRequestBytes) bytes."
            )
            Self.writeResponseBestEffort(reply, to: clientFD)
            return
        } catch {
            return
        }

        guard let request = try? JSONDecoder().decode(OpenStageCLIRequest.self, from: requestData) else {
            let reply = OpenStageCLIResponse.failure(
                exitCode: .usageError,
                errorCode: "malformed_request",
                message: "Malformed CLI JSON request."
            )
            Self.writeResponseBestEffort(reply, to: clientFD)
            return
        }

        final class ResponseBox: @unchecked Sendable {
            var value: OpenStageCLIResponse?
        }
        let box = ResponseBox()
        let sem = DispatchSemaphore(value: 0)
        let requestTask = Task {
            box.value = await onRequest(request)
            sem.signal()
        }

        let response: OpenStageCLIResponse
        if sem.wait(timeout: .now() + 1.8) == .success, let resolved = box.value {
            response = resolved
        } else {
            requestTask.cancel()
            response = OpenStageCLIResponse.failure(
                exitCode: .runtimeError,
                errorCode: "timeout",
                message: "OpenStage timed out handling CLI request."
            )
        }
        Self.writeResponseBestEffort(response, to: clientFD)
    }

    private static func writeResponseBestEffort(_ response: OpenStageCLIResponse, to fd: Int32) {
        if var encoded = try? JSONEncoder().encode(response) {
            encoded.append(0x0A)
            try? writeAll(encoded, to: fd)
        }
    }

    internal static func validateSocketPath(_ url: URL) throws {
        let byteCount = url.path.utf8.count
        if byteCount > maxSunPathBytes {
            throw OpenStageCLIError.socketPathExceedsMaxLength(
                path: url.path,
                byteCount: byteCount,
                maxBytes: maxSunPathBytes
            )
        }
    }

    internal static func makeSockAddr(path: String) throws -> sockaddr_un {
        let utf8 = Array(path.utf8)
        guard utf8.count <= maxSunPathBytes else {
            throw OpenStageCLIError.socketPathExceedsMaxLength(
                path: path,
                byteCount: utf8.count,
                maxBytes: maxSunPathBytes
            )
        }
        var addr = sockaddr_un()
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in utf8.enumerated() {
                rawBuffer[index] = byte
            }
        }
        return addr
    }

    internal static func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var total = 0
            while total < rawBuffer.count {
                let written = Darwin.write(fd, baseAddress.advanced(by: total), rawBuffer.count - total)
                if written < 0 {
                    if Darwin.errno == EINTR { continue }
                    throw OpenStageCLIError.transportUnavailable(errno: Darwin.errno)
                }
                total += written
            }
        }
    }

    internal static func readLine(from fd: Int32, maxBytes: Int) throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 {
                if Darwin.errno == EINTR { continue }
                throw OpenStageCLIError.transportUnavailable(errno: Darwin.errno)
            }
            if count == 0 {
                break
            }
            if let newlineIndex = buffer[0..<count].firstIndex(of: 0x0A) {
                if result.count + newlineIndex > maxBytes {
                    throw OpenStageCLIError.payloadTooLarge(maxBytes: maxBytes)
                }
                result.append(contentsOf: buffer[0..<newlineIndex])
                break
            }
            if result.count + count > maxBytes {
                throw OpenStageCLIError.payloadTooLarge(maxBytes: maxBytes)
            }
            result.append(contentsOf: buffer[0..<count])
        }
        return result
    }
}

// MARK: - Synchronous & Async Unix Socket CLI Client

public struct OpenStageCLIClient: Sendable {
    public static let maxResponseBytes = 262_144

    public let socketURL: URL

    public init(socketURL: URL) {
        self.socketURL = UnixSocketSingleInstanceTransport.resolvedSocketURL(preferred: socketURL)
    }

    public func send(_ request: OpenStageCLIRequest) throws -> OpenStageCLIResponse {
        try OpenStageCLISocketServer.validateSocketPath(socketURL)

        var payload = try JSONEncoder().encode(request)
        guard payload.count <= OpenStageCLISocketServer.maxRequestBytes else {
            throw OpenStageCLIError.payloadTooLarge(maxBytes: OpenStageCLISocketServer.maxRequestBytes)
        }
        payload.append(0x0A)

        // Pre-connect lstat verification: reject missing, symlink/non-socket, foreign-UID, or group/world-accessible sockets.
        var socketStat = Darwin.stat()
        guard Darwin.lstat(socketURL.path, &socketStat) == 0 else {
            throw OpenStageCLIError.transportUnavailable(errno: Darwin.errno)
        }
        guard (socketStat.st_mode & S_IFMT) == S_IFSOCK else {
            throw OpenStageCLIError.insecureSocket(
                reason: "Path '\(socketURL.path)' is not a Unix domain socket."
            )
        }
        guard socketStat.st_uid == Darwin.geteuid() else {
            throw OpenStageCLIError.insecureSocket(
                reason: "Socket '\(socketURL.path)' is not owned by the current user."
            )
        }
        guard (socketStat.st_mode & 0o077) == 0 else {
            throw OpenStageCLIError.insecureSocket(
                reason: "Socket '\(socketURL.path)' must have 0600 permissions."
            )
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 {
            throw OpenStageCLIError.transportUnavailable(errno: Darwin.errno)
        }
        defer { _ = Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var timeout = timeval(tv_sec: OpenStageCLISocketServer.socketTimeoutSeconds, tv_usec: 0)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = try OpenStageCLISocketServer.makeSockAddr(path: socketURL.path)
        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connectResult != 0 {
            throw OpenStageCLIError.transportUnavailable(errno: Darwin.errno)
        }

        // Post-connect peer UID verification (closes TOCTOU before transmitting any payload).
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard Darwin.getpeereid(fd, &peerUID, &peerGID) == 0,
              peerUID == Darwin.geteuid() else {
            throw OpenStageCLIError.insecureSocket(
                reason: "Connected peer UID (\(peerUID)) does not match current user."
            )
        }

        try OpenStageCLISocketServer.writeAll(payload, to: fd)
        let replyData = try OpenStageCLISocketServer.readLine(from: fd, maxBytes: Self.maxResponseBytes)
        guard let response = try? JSONDecoder().decode(OpenStageCLIResponse.self, from: replyData) else {
            throw OpenStageCLIError.invalidReply
        }
        return response
    }

    public func sendAsync(_ request: OpenStageCLIRequest) async throws -> OpenStageCLIResponse {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let response = try self.send(request)
                    continuation.resume(returning: response)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

// MARK: - Fast Zero-GUI Entry Handler (`OpenStage --cli ...`)

public enum OpenStageCLIEntryHandler {
    public static func run(
        arguments: [String],
        defaultPaths: AppSupportPaths = .live(),
        stdout: (String) -> Void = { text in
            if let data = (text + "\n").data(using: .utf8) {
                FileHandle.standardOutput.write(data)
            }
        },
        stderr: (String) -> Void = { text in
            if let data = (text + "\n").data(using: .utf8) {
                FileHandle.standardError.write(data)
            }
        }
    ) -> Int32 {
        let extracted = extractCLIArgumentsAndSocketOverride(from: arguments, defaultPaths: defaultPaths)
        if let parseError = extracted.parseError {
            stderr(parseError)
            return OpenStageCLIExitCode.usageError.rawValue
        }

        let command = OpenStageCLICommand.parse(extracted.commandArguments)
        switch command {
        case .help:
            stdout(OpenStageCLICommand.usageText)
            return OpenStageCLIExitCode.success.rawValue
        case let .invalid(message):
            stderr(message)
            return OpenStageCLIExitCode.usageError.rawValue
        case let .eventsWatch(prefixes, maxEvents):
            let eventsURL: URL = {
                if let explicit = extracted.eventsSocketURL {
                    return explicit
                }
                if !extracted.didOverrideCLISocket {
                    return defaultPaths.eventsSocketURL
                }
                let cliClient = OpenStageCLIClient(socketURL: extracted.socketURL)
                if let statusResp = try? cliClient.send(OpenStageCLIRequest(arguments: ["status", "--json"])),
                   statusResp.ok,
                   let payload = statusResp.jsonPayload,
                   let data = payload.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let resolved = obj["eventsSocketPath"] as? String,
                   !resolved.isEmpty {
                    return URL(fileURLWithPath: resolved, isDirectory: false)
                }
                return extracted.socketURL
                    .deletingLastPathComponent()
                    .appendingPathComponent("events.sock", isDirectory: false)
            }()
            let streamClient = OpenStageEventStreamClient(socketURL: eventsURL)
            do {
                try streamClient.stream(prefixes: prefixes, maxEvents: maxEvents, onLine: stdout)
                return OpenStageCLIExitCode.success.rawValue
            } catch {
                stderr("OpenStage events socket is unreachable (\(error.localizedDescription)).")
                return OpenStageCLIExitCode.runtimeError.rawValue
            }
        default:
            break
        }

        let client = OpenStageCLIClient(socketURL: extracted.socketURL)
        do {
            let response = try client.send(OpenStageCLIRequest(arguments: extracted.commandArguments))
            if response.ok {
                if let jsonPayload = response.jsonPayload {
                    stdout(jsonPayload)
                } else if !response.message.isEmpty {
                    stdout(response.message)
                }
            } else {
                stderr(response.message)
            }
            return response.exitCode
        } catch {
            stderr("OpenStage is not running or CLI socket is unreachable (\(error.localizedDescription)).")
            return OpenStageCLIExitCode.runtimeError.rawValue
        }
    }

    internal static func extractCLIArgumentsAndSocketOverride(
        from rawArguments: [String],
        defaultPaths: AppSupportPaths
    ) -> (commandArguments: [String], socketURL: URL, eventsSocketURL: URL?, didOverrideCLISocket: Bool, parseError: String?) {
        var tokens: [String]
        if let cliIndex = rawArguments.firstIndex(of: "--cli") {
            tokens = Array(rawArguments.dropFirst(cliIndex + 1))
        } else {
            tokens = Array(rawArguments.dropFirst())
        }

        var socketURL = defaultPaths.cliSocketURL
        var eventsSocketURL: URL?
        var didOverrideCLISocket = false
        var commandTokens: [String] = []
        var idx = 0
        while idx < tokens.count {
            let token = tokens[idx]
            if token == "--socket" {
                guard idx + 1 < tokens.count else {
                    return ([], socketURL, nil, false, "Missing path after '--socket'.")
                }
                let candidate = tokens[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !candidate.isEmpty, !candidate.hasPrefix("-") else {
                    return ([], socketURL, nil, false, "Invalid or empty socket path after '--socket'.")
                }
                socketURL = URL(fileURLWithPath: candidate, isDirectory: false)
                didOverrideCLISocket = true
                idx += 2
            } else if token.hasPrefix("--socket=") {
                let rawValue = String(token.dropFirst("--socket=".count))
                let candidate = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !candidate.isEmpty, !candidate.hasPrefix("-") else {
                    return ([], socketURL, nil, false, "Invalid or empty socket path in '\(token)'.")
                }
                socketURL = URL(fileURLWithPath: candidate, isDirectory: false)
                didOverrideCLISocket = true
                idx += 1
            } else if token == "--events-socket" {
                guard idx + 1 < tokens.count else {
                    return ([], socketURL, nil, didOverrideCLISocket, "Missing path after '--events-socket'.")
                }
                let candidate = tokens[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !candidate.isEmpty, !candidate.hasPrefix("-") else {
                    return ([], socketURL, nil, didOverrideCLISocket, "Invalid or empty socket path after '--events-socket'.")
                }
                eventsSocketURL = URL(fileURLWithPath: candidate, isDirectory: false)
                idx += 2
            } else if token.hasPrefix("--events-socket=") {
                let rawValue = String(token.dropFirst("--events-socket=".count))
                let candidate = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !candidate.isEmpty, !candidate.hasPrefix("-") else {
                    return ([], socketURL, nil, didOverrideCLISocket, "Invalid or empty socket path in '\(token)'.")
                }
                eventsSocketURL = URL(fileURLWithPath: candidate, isDirectory: false)
                idx += 1
            } else {
                commandTokens.append(token)
                idx += 1
            }
        }
        return (commandTokens, socketURL, eventsSocketURL, didOverrideCLISocket, nil)
    }
}
