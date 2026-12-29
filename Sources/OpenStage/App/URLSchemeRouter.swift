import OpenStagePersistence
import OpenStageSystem
import Foundation

public enum SettingsPanelRoute: String, CaseIterable, Codable, Sendable {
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
    case excludeApps
    case appRouting
    case windowRules
    case monitors
    case shortcuts
    case updateSupport

    public static func parse(_ rawValue: String) -> SettingsPanelRoute? {
        let normalized = rawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")

        switch normalized {
        case "general", "core": return .general
        case "stages", "stagestrip": return .stages
        case "workspaces", "automation": return .workspaces
        case "snapwheel", "snapdeck": return .snapWheel
        case "switcher": return .switcher
        case "bentobox", "tabstack": return .bentoBox
        case "tiling", "tilegrid": return .tiling
        case "aistaging": return .aiStaging
        case "apps": return .apps
        case "dailyrhythm", "rhythm", "curfew", "sleep": return .dailyRhythm
        case "extensions", "plugins", "modules", "packs", "mcp": return .extensions
        case "excludeapps", "exceptions": return .excludeApps
        case "approuting", "routing": return .appRouting
        case "windowrules", "rules": return .windowRules
        case "monitors": return .monitors
        case "shortcuts", "controls": return .shortcuts
        case "updatesupport", "system": return .updateSupport
        default: return nil
        }
    }
}

public enum StageRouteTarget: Equatable, Sendable {
    case id(UUID)
    case name(String)
    case index(Int)
    case next
    case previous
    case last
}

public enum TileRouteAction: String, CaseIterable, Equatable, Sendable {
    case auto
    case toggle
    case retile
}

public enum SnapZoneRoute: String, CaseIterable, Codable, Sendable {
    case leftHalf
    case rightHalf
    case topHalf
    case bottomHalf
    case topLeftQuarter
    case topRightQuarter
    case bottomLeftQuarter
    case bottomRightQuarter
    case leftThird
    case centerThird
    case rightThird
    case leftTwoThirds
    case centerTwoThirds
    case rightTwoThirds
    case maximize
    case center
    case almostMaximize

    public static func parse(_ rawValue: String) -> SnapZoneRoute? {
        let normalized = rawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")

        for zone in Self.allCases {
            if zone.rawValue.lowercased() == normalized {
                return zone
            }
        }
        return nil
    }
}

public enum OpenStageRoute: Equatable, Sendable {
    case openSettings(panel: SettingsPanelRoute?)
    case switchStage(StageRouteTarget)
    case createStage(name: String?, mode: DefaultWindowMode?)
    case renameStage(id: UUID?, name: String)
    case closeStage(id: UUID?)
    case toggleStagesBar
    case restoreWorkspace(id: UUID?, name: String?)
    case saveWorkspace(name: String?)
    case snapWindow(zone: SnapZoneRoute)
    case tileAction(TileRouteAction)
    case reflowGrid
    case cycleWindowMode
    case setLayoutMode(DefaultWindowMode)
    case undoLayout
    case showSwitcher(appOnly: Bool)
    case showSnapWheel
    case openAIStaging(prompt: String?)
    case runUserAction(id: UUID?, name: String?)
    case triggerPack(query: String)
    case openOnboarding
    case openPermissions(kind: TCCPermissionKind?)
    case rescueWindows
    case exportBackup
    case importBackup(path: String)
}

public enum URLRouteError: Error, Equatable, Sendable, LocalizedError {
    case invalidURL
    case unsupportedScheme(String?)
    case unknownHost(String?)
    case unknownSubcommand(host: String, path: String)
    case missingRequiredParameter(String)
    case invalidParameterValue(name: String, value: String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Malformed URL."
        case let .unsupportedScheme(scheme):
            return "Unsupported URL scheme '\(scheme ?? "nil")'; expected 'openstage'."
        case let .unknownHost(host):
            return "Unknown openstage:// route host '\(host ?? "nil")'."
        case let .unknownSubcommand(host, path):
            return "Unknown subcommand '\(path)' for route '\(host)'."
        case let .missingRequiredParameter(param):
            return "Missing required URL query parameter '\(param)'."
        case let .invalidParameterValue(name, value):
            return "Invalid value '\(value)' for parameter '\(name)'."
        }
    }
}

@MainActor
public protocol URLRouteHandling: AnyObject {
    func handle(_ route: OpenStageRoute)
}

/// Parses and dispatches `openstage://` deep links across M0–M8 subsystems.
public struct URLSchemeRouter: Sendable {
    public static let supportedScheme = "openstage"

    public init() {}

    public func parse(_ url: URL) throws -> OpenStageRoute {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw URLRouteError.invalidURL
        }
        guard let scheme = components.scheme?.lowercased(), scheme == Self.supportedScheme else {
            throw URLRouteError.unsupportedScheme(components.scheme)
        }
        guard let rawHost = components.host?.lowercased(), !rawHost.isEmpty else {
            throw URLRouteError.unknownHost(components.host)
        }

        let pathSegments = components.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0) }
        let query = Self.queryDictionary(from: components.queryItems)

        switch rawHost {
        case "settings":
            return try parseSettings(pathSegments: pathSegments, query: query)
        case "stage":
            return try parseStage(pathSegments: pathSegments, query: query)
        case "stages-bar", "stagesbar", "stage-strip", "stagestrip":
            return try parseStagesBar(pathSegments: pathSegments)
        case "workspace":
            return try parseWorkspace(pathSegments: pathSegments, query: query)
        case "snap":
            return try parseSnap(pathSegments: pathSegments, query: query)
        case "tile":
            return try parseTile(pathSegments: pathSegments)
        case "tiling", "tile-grid", "tilegrid":
            return try parseTiling(pathSegments: pathSegments)
        case "layout":
            return try parseLayout(pathSegments: pathSegments, query: query)
        case "switcher":
            return try parseSwitcher(pathSegments: pathSegments, query: query)
        case "snap-wheel", "snapwheel", "snap-deck", "snapdeck":
            return try parseSnapWheel(pathSegments: pathSegments)
        case "ai-staging", "aistaging":
            return try parseAIStaging(pathSegments: pathSegments, query: query)
        case "action":
            return try parseUserAction(pathSegments: pathSegments, query: query)
        case "pack":
            guard pathSegments.count == 1, pathSegments[0].lowercased() == "trigger" else {
                throw URLRouteError.unknownSubcommand(host: rawHost, path: components.path)
            }
            guard let target = query["slug"] ?? query["id"] ?? query["name"], !target.isEmpty else {
                throw URLRouteError.missingRequiredParameter("slug|id|name")
            }
            return .triggerPack(query: target)
        case "onboarding":
            guard pathSegments.isEmpty else {
                throw URLRouteError.unknownSubcommand(host: rawHost, path: components.path)
            }
            return .openOnboarding
        case "permissions":
            return try parsePermissions(pathSegments: pathSegments, query: query)
        case "diagnostics":
            return try parseDiagnostics(pathSegments: pathSegments)
        case "backup":
            return try parseBackup(pathSegments: pathSegments, query: query)
        default:
            throw URLRouteError.unknownHost(rawHost)
        }
    }

    @MainActor
    @discardableResult
    public func route(_ url: URL, using handler: any URLRouteHandling) throws -> OpenStageRoute {
        let parsed = try parse(url)
        handler.handle(parsed)
        return parsed
    }

    private func parseSettings(pathSegments: [String], query: [String: String]) throws -> OpenStageRoute {
        if let rawPanel = pathSegments.first ?? query["panel"] {
            guard pathSegments.count <= 1 else {
                throw URLRouteError.unknownSubcommand(host: "settings", path: pathSegments.joined(separator: "/"))
            }
            guard let panel = SettingsPanelRoute.parse(rawPanel) else {
                throw URLRouteError.invalidParameterValue(name: "panel", value: rawPanel)
            }
            if panel == .apps, let rawTab = query["tab"], let tabRoute = SettingsPanelRoute.parse(rawTab) {
                switch tabRoute {
                case .appRouting, .excludeApps, .windowRules, .apps:
                    return .openSettings(panel: tabRoute)
                default:
                    break
                }
            }
            return .openSettings(panel: panel)
        }
        return .openSettings(panel: nil)
    }

    private func parseStage(pathSegments: [String], query: [String: String]) throws -> OpenStageRoute {
        guard pathSegments.count == 1, let command = pathSegments.first?.lowercased() else {
            throw URLRouteError.unknownSubcommand(host: "stage", path: pathSegments.joined(separator: "/"))
        }

        switch command {
        case "switch":
            if let rawID = query["id"] {
                guard let uuid = UUID(uuidString: rawID) else {
                    throw URLRouteError.invalidParameterValue(name: "id", value: rawID)
                }
                return .switchStage(.id(uuid))
            }
            if let name = query["name"], !name.isEmpty {
                return .switchStage(.name(name))
            }
            if let rawIndex = query["index"] {
                guard let index = Int(rawIndex), index >= 0 else {
                    throw URLRouteError.invalidParameterValue(name: "index", value: rawIndex)
                }
                return .switchStage(.index(index))
            }
            throw URLRouteError.missingRequiredParameter("id|name|index")
        case "next":
            return .switchStage(.next)
        case "previous", "prev":
            return .switchStage(.previous)
        case "last":
            return .switchStage(.last)
        case "create":
            let mode = try parseOptionalWindowMode(query["mode"])
            return .createStage(name: query["name"], mode: mode)
        case "rename":
            guard let name = query["name"], !name.isEmpty else {
                throw URLRouteError.missingRequiredParameter("name")
            }
            let id = try parseOptionalUUID(query["id"], parameterName: "id")
            return .renameStage(id: id, name: name)
        case "close":
            let id = try parseOptionalUUID(query["id"], parameterName: "id")
            return .closeStage(id: id)
        case "bar":
            return .toggleStagesBar
        default:
            throw URLRouteError.unknownSubcommand(host: "stage", path: command)
        }
    }

    private func parseStagesBar(pathSegments: [String]) throws -> OpenStageRoute {
        guard pathSegments.isEmpty || (pathSegments.count == 1 && pathSegments[0].lowercased() == "toggle") else {
            throw URLRouteError.unknownSubcommand(host: "stages-bar", path: pathSegments.joined(separator: "/"))
        }
        return .toggleStagesBar
    }

    private func parseWorkspace(pathSegments: [String], query: [String: String]) throws -> OpenStageRoute {
        guard pathSegments.count == 1, let command = pathSegments.first?.lowercased() else {
            throw URLRouteError.unknownSubcommand(host: "workspace", path: pathSegments.joined(separator: "/"))
        }
        switch command {
        case "restore":
            let id = try parseOptionalUUID(query["id"], parameterName: "id")
            let name = query["name"]
            if id == nil && (name == nil || name?.isEmpty == true) {
                throw URLRouteError.missingRequiredParameter("id|name")
            }
            return .restoreWorkspace(id: id, name: name)
        case "save":
            return .saveWorkspace(name: query["name"])
        default:
            throw URLRouteError.unknownSubcommand(host: "workspace", path: command)
        }
    }

    private func parseSnap(pathSegments: [String], query: [String: String]) throws -> OpenStageRoute {
        guard pathSegments.count <= 1 else {
            throw URLRouteError.unknownSubcommand(host: "snap", path: pathSegments.joined(separator: "/"))
        }
        guard let rawZone = pathSegments.first ?? query["zone"], !rawZone.isEmpty else {
            throw URLRouteError.missingRequiredParameter("zone")
        }
        guard let zone = SnapZoneRoute.parse(rawZone) else {
            throw URLRouteError.invalidParameterValue(name: "zone", value: rawZone)
        }
        return .snapWindow(zone: zone)
    }

    private func parseTile(pathSegments: [String]) throws -> OpenStageRoute {
        guard pathSegments.count == 1,
              let command = pathSegments.first?.lowercased(),
              let action = TileRouteAction(rawValue: command) else {
            throw URLRouteError.unknownSubcommand(host: "tile", path: pathSegments.joined(separator: "/"))
        }
        return .tileAction(action)
    }

    private func parseTiling(pathSegments: [String]) throws -> OpenStageRoute {
        guard pathSegments.count == 1, let rawCommand = pathSegments.first else {
            throw URLRouteError.unknownSubcommand(host: "tiling", path: pathSegments.joined(separator: "/"))
        }
        let normalized = rawCommand
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
        switch normalized {
        case "reflowgrid":
            return .reflowGrid
        case "cyclemode":
            return .cycleWindowMode
        case "auto":
            return .tileAction(.auto)
        case "toggle":
            return .tileAction(.toggle)
        case "retile":
            return .tileAction(.retile)
        default:
            throw URLRouteError.unknownSubcommand(host: "tiling", path: rawCommand)
        }
    }

    private func parseLayout(pathSegments: [String], query: [String: String]) throws -> OpenStageRoute {
        guard pathSegments.count == 1, let command = pathSegments.first?.lowercased() else {
            throw URLRouteError.unknownSubcommand(host: "layout", path: pathSegments.joined(separator: "/"))
        }
        switch command {
        case "mode":
            guard let rawMode = query["mode"] ?? query["value"], !rawMode.isEmpty else {
                throw URLRouteError.missingRequiredParameter("mode")
            }
            guard let mode = parseWindowModeValue(rawMode) else {
                throw URLRouteError.invalidParameterValue(name: "mode", value: rawMode)
            }
            return .setLayoutMode(mode)
        case "undo":
            return .undoLayout
        default:
            throw URLRouteError.unknownSubcommand(host: "layout", path: command)
        }
    }

    private func parseSwitcher(pathSegments: [String], query: [String: String]) throws -> OpenStageRoute {
        guard pathSegments.isEmpty || (pathSegments.count == 1 && pathSegments[0].lowercased() == "show") else {
            throw URLRouteError.unknownSubcommand(host: "switcher", path: pathSegments.joined(separator: "/"))
        }
        let appOnly = query["scope"]?.lowercased() == "app"
        return .showSwitcher(appOnly: appOnly)
    }

    private func parseSnapWheel(pathSegments: [String]) throws -> OpenStageRoute {
        guard pathSegments.isEmpty || (pathSegments.count == 1 && pathSegments[0].lowercased() == "show") else {
            throw URLRouteError.unknownSubcommand(host: "snap-wheel", path: pathSegments.joined(separator: "/"))
        }
        return .showSnapWheel
    }

    private func parseAIStaging(pathSegments: [String], query: [String: String]) throws -> OpenStageRoute {
        guard pathSegments.isEmpty || (pathSegments.count == 1 && pathSegments[0].lowercased() == "open") else {
            throw URLRouteError.unknownSubcommand(host: "ai-staging", path: pathSegments.joined(separator: "/"))
        }
        return .openAIStaging(prompt: query["prompt"])
    }

    private func parseUserAction(pathSegments: [String], query: [String: String]) throws -> OpenStageRoute {
        guard pathSegments.count == 1, pathSegments[0].lowercased() == "run" else {
            throw URLRouteError.unknownSubcommand(host: "action", path: pathSegments.joined(separator: "/"))
        }
        let id = try parseOptionalUUID(query["id"], parameterName: "id")
        let name = query["name"]
        if id == nil && (name == nil || name?.isEmpty == true) {
            throw URLRouteError.missingRequiredParameter("id|name")
        }
        return .runUserAction(id: id, name: name)
    }

    private func parsePermissions(pathSegments: [String], query: [String: String]) throws -> OpenStageRoute {
        guard pathSegments.count <= 1 else {
            throw URLRouteError.unknownSubcommand(host: "permissions", path: pathSegments.joined(separator: "/"))
        }
        if let rawKind = pathSegments.first ?? query["kind"] {
            let normalized = rawKind.lowercased()
                .replacingOccurrences(of: "-", with: "")
                .replacingOccurrences(of: "_", with: "")
            let kind: TCCPermissionKind
            switch normalized {
            case "accessibility":
                kind = .accessibility
            case "screenrecording":
                kind = .screenRecording
            case "automation":
                kind = .automation
            default:
                throw URLRouteError.invalidParameterValue(name: "kind", value: rawKind)
            }
            return .openPermissions(kind: kind)
        }
        return .openPermissions(kind: nil)
    }

    private func parseDiagnostics(pathSegments: [String]) throws -> OpenStageRoute {
        guard pathSegments.count == 1, let rawCommand = pathSegments.first else {
            throw URLRouteError.unknownSubcommand(host: "diagnostics", path: pathSegments.joined(separator: "/"))
        }
        let normalized = rawCommand
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
        switch normalized {
        case "rescuewindows":
            return .rescueWindows
        default:
            throw URLRouteError.unknownSubcommand(host: "diagnostics", path: rawCommand)
        }
    }

    private func parseBackup(pathSegments: [String], query: [String: String]) throws -> OpenStageRoute {
        guard pathSegments.count == 1, let command = pathSegments.first?.lowercased() else {
            throw URLRouteError.unknownSubcommand(host: "backup", path: pathSegments.joined(separator: "/"))
        }
        switch command {
        case "export":
            return .exportBackup
        case "import":
            guard let path = query["path"], !path.isEmpty else {
                throw URLRouteError.missingRequiredParameter("path")
            }
            return .importBackup(path: path)
        default:
            throw URLRouteError.unknownSubcommand(host: "backup", path: command)
        }
    }

    private func parseOptionalUUID(_ raw: String?, parameterName: String) throws -> UUID? {
        guard let raw, !raw.isEmpty else { return nil }
        guard let uuid = UUID(uuidString: raw) else {
            throw URLRouteError.invalidParameterValue(name: parameterName, value: raw)
        }
        return uuid
    }

    private func parseOptionalWindowMode(_ raw: String?) throws -> DefaultWindowMode? {
        guard let raw, !raw.isEmpty else { return nil }
        guard let mode = parseWindowModeValue(raw) else {
            throw URLRouteError.invalidParameterValue(name: "mode", value: raw)
        }
        return mode
    }

    private func parseWindowModeValue(_ raw: String) -> DefaultWindowMode? {
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
        switch normalized {
        case "native":
            return .native
        case "bentobox", "bento", "tilegrid":
            return .bentoBox
        case "tabbedlayout", "tabbed", "tabstack":
            return .tabbedLayout
        default:
            return nil
        }
    }

    private static func queryDictionary(from items: [URLQueryItem]?) -> [String: String] {
        guard let items else { return [:] }
        var dict: [String: String] = [:]
        for item in items {
            if let value = item.value {
                dict[item.name.lowercased()] = value
            }
        }
        return dict
    }
}
