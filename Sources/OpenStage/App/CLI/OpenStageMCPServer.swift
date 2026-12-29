import Foundation
import OpenStagePersistence

/// Zero-dependency stdio MCP (Model Context Protocol) JSON-RPC 2.0 server (`OpenStage --mcp`).
/// Bridges 15 tools and 3 resources directly onto OpenStage's existing same-UID `OpenStageCLIClient`.
public enum OpenStageMCPServer {
    public static let protocolVersion = "2024-11-05"
    public static let serverName = "openstage"
    public static let serverVersion = "0.0.1"

    public typealias CLISender = @Sendable (OpenStageCLIRequest) throws -> OpenStageCLIResponse

    public static func run(
        input: FileHandle = .standardInput,
        output: FileHandle = .standardOutput,
        sendRequest: CLISender
    ) -> Int32 {
        var buffer = Data()
        while true {
            let chunk = input.availableData
            if chunk.isEmpty {
                break
            }
            buffer.append(chunk)
            while let newlineIdx = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: 0..<newlineIdx)
                buffer.removeSubrange(0...newlineIdx)
                let trimmed = lineData.trimmingBytes()
                if trimmed.isEmpty { continue }
                if let replyData = handleLine(trimmed, sendRequest: sendRequest) {
                    var out = replyData
                    out.append(0x0A)
                    output.write(out)
                }
            }
        }
        return 0
    }

    public static func handleLine(_ data: Data, sendRequest: CLISender) -> Data? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return makeErrorResponse(id: NSNull(), code: -32700, message: "Parse error: invalid JSON.")
        }
        let idValue: Any = obj["id"] ?? NSNull()
        let isNotification = (obj["id"] == nil)
        guard let method = obj["method"] as? String, !method.isEmpty else {
            return isNotification ? nil : makeErrorResponse(id: idValue, code: -32600, message: "Invalid Request: missing method.")
        }
        let params = obj["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let result: [String: Any] = [
                "protocolVersion": protocolVersion,
                "capabilities": [
                    "tools": [:] as [String: Any],
                    "resources": [:] as [String: Any]
                ],
                "serverInfo": [
                    "name": serverName,
                    "version": serverVersion
                ]
            ]
            return makeSuccessResponse(id: idValue, result: result)

        case "notifications/initialized", "notifications/cancelled":
            return nil

        case "ping":
            return makeSuccessResponse(id: idValue, result: [:] as [String: Any])

        case "tools/list":
            return makeSuccessResponse(id: idValue, result: ["tools": toolDefinitions()])

        case "tools/call":
            guard let toolName = params["name"] as? String, !toolName.isEmpty else {
                return makeErrorResponse(id: idValue, code: -32602, message: "Missing tool name.")
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            let toolResult = executeTool(name: toolName, arguments: args, sendRequest: sendRequest)
            return makeSuccessResponse(id: idValue, result: toolResult)

        case "resources/list":
            return makeSuccessResponse(id: idValue, result: ["resources": resourceDefinitions()])

        case "resources/read":
            guard let uri = params["uri"] as? String, !uri.isEmpty else {
                return makeErrorResponse(id: idValue, code: -32602, message: "Missing resource uri.")
            }
            return readResource(id: idValue, uri: uri, sendRequest: sendRequest)

        default:
            return isNotification ? nil : makeErrorResponse(id: idValue, code: -32601, message: "Method not found: \(method)")
        }
    }

    // MARK: - Tool Catalog (15 Tools)

    public static func toolDefinitions() -> [[String: Any]] {
        [
            toolDef("openstage_status", "Return active Stage, Daily Rhythm, and Phone Remote status.", [:], required: []),
            toolDef("openstage_stage_list", "List all Stages with index, mode, window count, and lock state.", [:], required: []),
            toolDef("openstage_stage_switch", "Switch active Stage by name or 1-based index.", [
                "target": ["type": "string", "description": "Stage name or 1-based index"]
            ], required: ["target"]),
            toolDef("openstage_preset_apply", "Apply a saved layout preset by name or UUID.", [
                "target": ["type": "string", "description": "Preset name or UUID"]
            ], required: ["target"]),
            toolDef("openstage_rhythm_status", "Return Daily Rhythm phase, active block, and Sleep Curfew status.", [:], required: []),
            toolDef("openstage_deep_work", "Start or stop a Deep Work focus shield session.", [
                "action": ["type": "string", "enum": ["start", "stop"]],
                "minutes": ["type": "integer", "description": "Duration in minutes (15-180) when starting"]
            ], required: ["action"]),
            toolDef("openstage_display_brightness", "Set display brightness (0-100) via DDC/CI or software dim.", [
                "percent": ["type": "integer", "minimum": 0, "maximum": 100],
                "display": ["type": "string", "description": "Optional display key or name"]
            ], required: ["percent"]),
            toolDef("openstage_pack_list", "List all built-in and custom Ritual Packs.", [:], required: []),
            toolDef("openstage_pack_toggle", "Enable or disable a Ritual Pack by slug or UUID.", [
                "target": ["type": "string"],
                "enabled": ["type": "boolean"]
            ], required: ["target", "enabled"]),
            toolDef("openstage_pack_trigger", "Trigger a Ritual Pack immediately by slug or UUID.", [
                "target": ["type": "string"]
            ], required: ["target"]),
            toolDef("openstage_ui_notify", "Display a non-activating floating notification card.", [
                "title": ["type": "string"],
                "body": ["type": "string"],
                "symbol": ["type": "string"],
                "durationSeconds": ["type": "integer"],
                "source": ["type": "string"]
            ], required: ["title"]),
            toolDef("openstage_ui_rim", "Show a click-through multi-display rim glow signal.", [
                "text": ["type": "string"],
                "durationSeconds": ["type": "integer"],
                "tone": ["type": "string", "enum": ["accent", "warm", "calm", "warning"]]
            ], required: ["text"]),
            toolDef("openstage_ui_pacer", "Launch a floating multi-phase pacer ring.", [
                "title": ["type": "string"],
                "phases": ["type": "string", "description": "Comma-separated label:seconds pairs, e.g. 收缩:5,放松:5"],
                "cycles": ["type": "integer"],
                "audio": ["type": "boolean"],
                "placement": ["type": "string", "enum": ["cursor", "center"]]
            ], required: ["title", "phases"]),
            toolDef("openstage_ui_pill", "Set or clear the compact MenuBar external status pill.", [
                "text": ["type": "string"],
                "clear": ["type": "boolean"],
                "symbol": ["type": "string"]
            ], required: []),
            toolDef("openstage_ui_dismiss", "Dismiss any active Ritual Pack or external UI overlay.", [:], required: [])
        ]
    }

    private static func executeTool(name: String, arguments: [String: Any], sendRequest: CLISender) -> [String: Any] {
        let cliArgs: [String]
        switch name {
        case "openstage_status":
            cliArgs = ["status", "--json"]
        case "openstage_stage_list":
            cliArgs = ["stage", "list", "--json"]
        case "openstage_stage_switch":
            guard let target = stringArg(arguments, "target") else {
                return mcpError("Missing required string argument 'target'.")
            }
            cliArgs = ["stage", "switch", target]
        case "openstage_preset_apply":
            guard let target = stringArg(arguments, "target") else {
                return mcpError("Missing required string argument 'target'.")
            }
            cliArgs = ["preset", "apply", target]
        case "openstage_rhythm_status":
            cliArgs = ["rhythm", "status", "--json"]
        case "openstage_deep_work":
            guard let action = stringArg(arguments, "action"), action == "start" || action == "stop" else {
                return mcpError("Argument 'action' must be 'start' or 'stop'.")
            }
            if action == "start", let mins = intArg(arguments, "minutes") {
                cliArgs = ["rhythm", "deep-work", "start", "\(mins)"]
            } else {
                cliArgs = ["rhythm", "deep-work", action]
            }
        case "openstage_display_brightness":
            guard let percent = intArg(arguments, "percent") else {
                return mcpError("Missing required integer argument 'percent'.")
            }
            if let display = stringArg(arguments, "display") {
                cliArgs = ["display", "brightness", "\(percent)", "--display", display]
            } else {
                cliArgs = ["display", "brightness", "\(percent)"]
            }
        case "openstage_pack_list":
            cliArgs = ["pack", "list", "--json"]
        case "openstage_pack_toggle":
            guard let target = stringArg(arguments, "target"),
                  let enabled = arguments["enabled"] as? Bool else {
                return mcpError("Arguments 'target' (string) and 'enabled' (boolean) are required.")
            }
            cliArgs = ["pack", enabled ? "enable" : "disable", target]
        case "openstage_pack_trigger":
            guard let target = stringArg(arguments, "target") else {
                return mcpError("Missing required string argument 'target'.")
            }
            cliArgs = ["pack", "trigger", target]
        case "openstage_ui_notify":
            guard let title = stringArg(arguments, "title") else {
                return mcpError("Missing required string argument 'title'.")
            }
            var built = ["ui", "notify", "--title", title]
            if let body = stringArg(arguments, "body") { built.append(contentsOf: ["--body", body]) }
            if let symbol = stringArg(arguments, "symbol") { built.append(contentsOf: ["--symbol", symbol]) }
            if let dur = intArg(arguments, "durationSeconds") { built.append(contentsOf: ["--duration", "\(dur)"]) }
            if let source = stringArg(arguments, "source") { built.append(contentsOf: ["--source", source]) }
            cliArgs = built
        case "openstage_ui_rim":
            guard let text = stringArg(arguments, "text") else {
                return mcpError("Missing required string argument 'text'.")
            }
            var built = ["ui", "rim", "--text", text]
            if let dur = intArg(arguments, "durationSeconds") { built.append(contentsOf: ["--duration", "\(dur)"]) }
            if let tone = stringArg(arguments, "tone") { built.append(contentsOf: ["--tone", tone]) }
            cliArgs = built
        case "openstage_ui_pacer":
            guard let title = stringArg(arguments, "title"),
                  let phases = stringArg(arguments, "phases") else {
                return mcpError("Arguments 'title' and 'phases' are required.")
            }
            var built = ["ui", "pacer", "--title", title, "--phases", phases]
            if let cycles = intArg(arguments, "cycles") { built.append(contentsOf: ["--cycles", "\(cycles)"]) }
            if (arguments["audio"] as? Bool) == true { built.append("--audio") }
            if let rawPlacement = arguments["placement"], !(rawPlacement is NSNull) {
                guard let placement = stringArg(arguments, "placement") else {
                    return mcpError("Argument 'placement' must be 'cursor' or 'center'.")
                }
                built.append(contentsOf: ["--placement", placement])
            }
            cliArgs = built
        case "openstage_ui_pill":
            if (arguments["clear"] as? Bool) == true {
                cliArgs = ["ui", "pill", "--clear"]
            } else if let text = stringArg(arguments, "text") {
                var built = ["ui", "pill", "--text", text]
                if let symbol = stringArg(arguments, "symbol") { built.append(contentsOf: ["--symbol", symbol]) }
                cliArgs = built
            } else {
                return mcpError("Provide either 'text' or 'clear: true'.")
            }
        case "openstage_ui_dismiss":
            cliArgs = ["ui", "dismiss"]
        default:
            return mcpError("Unknown tool '\(name)'.")
        }

        do {
            let response = try sendRequest(OpenStageCLIRequest(arguments: cliArgs))
            let text = response.jsonPayload ?? response.message
            return [
                "content": [["type": "text", "text": text]],
                "isError": !response.ok
            ]
        } catch {
            return mcpError("OpenStage is unreachable: \(error.localizedDescription)")
        }
    }

    // MARK: - Resource Catalog (3 Resources)

    public static func resourceDefinitions() -> [[String: Any]] {
        [
            [
                "uri": "openstage://status",
                "name": "OpenStage Status",
                "mimeType": "application/json"
            ],
            [
                "uri": "openstage://stages",
                "name": "Stages List",
                "mimeType": "application/json"
            ],
            [
                "uri": "openstage://packs",
                "name": "Ritual Packs",
                "mimeType": "application/json"
            ]
        ]
    }

    private static func readResource(id: Any, uri: String, sendRequest: CLISender) -> Data? {
        let cliArgs: [String]
        switch uri {
        case "openstage://status":
            cliArgs = ["status", "--json"]
        case "openstage://stages":
            cliArgs = ["stage", "list", "--json"]
        case "openstage://packs":
            cliArgs = ["pack", "list", "--json"]
        default:
            return makeErrorResponse(id: id, code: -32602, message: "Unknown resource URI: \(uri)")
        }

        do {
            let response = try sendRequest(OpenStageCLIRequest(arguments: cliArgs))
            guard response.ok else {
                return makeErrorResponse(id: id, code: -32000, message: response.message)
            }
            let result: [String: Any] = [
                "contents": [
                    [
                        "uri": uri,
                        "mimeType": "application/json",
                        "text": response.jsonPayload ?? response.message
                    ]
                ]
            ]
            return makeSuccessResponse(id: id, result: result)
        } catch {
            return makeErrorResponse(id: id, code: -32000, message: "OpenStage is unreachable: \(error.localizedDescription)")
        }
    }

    // MARK: - JSON-RPC Helpers

    private static func toolDef(
        _ name: String,
        _ description: String,
        _ properties: [String: Any],
        required: [String]
    ) -> [String: Any] {
        [
            "name": name,
            "description": description,
            "inputSchema": [
                "type": "object",
                "properties": properties,
                "required": required
            ]
        ]
    }

    private static func mcpError(_ message: String) -> [String: Any] {
        [
            "content": [["type": "text", "text": message]],
            "isError": true
        ]
    }

    private static func stringArg(_ args: [String: Any], _ key: String) -> String? {
        guard let value = args[key] as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func intArg(_ args: [String: Any], _ key: String) -> Int? {
        guard let value = args[key] else { return nil }
        if value is Bool { return nil }
        if let num = value as? NSNumber {
            guard CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
            let d = num.doubleValue
            guard d.isFinite, d.rounded(.towardZero) == d else { return nil }
            return num.intValue
        }
        return nil
    }

    private static func makeSuccessResponse(id: Any, result: [String: Any]) -> Data? {
        let obj: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "result": result
        ]
        return try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    }

    private static func makeErrorResponse(id: Any, code: Int, message: String) -> Data? {
        let obj: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "error": [
                "code": code,
                "message": message
            ]
        ]
        return try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    }
}

public enum OpenStageMCPEntryHandler {
    public static func run(
        arguments: [String],
        defaultPaths: AppSupportPaths = .live(),
        stderr: (String) -> Void = { text in
            if let data = (text + "\n").data(using: .utf8) {
                FileHandle.standardError.write(data)
            }
        }
    ) -> Int32 {
        var socketURL = defaultPaths.cliSocketURL
        var idx = 1
        while idx < arguments.count {
            let arg = arguments[idx]
            if arg == "--socket" {
                guard idx + 1 < arguments.count else {
                    stderr("Missing path after '--socket'.")
                    return 2
                }
                let candidate = arguments[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !candidate.isEmpty, !candidate.hasPrefix("-") else {
                    stderr("Invalid or empty socket path after '--socket'.")
                    return 2
                }
                socketURL = URL(fileURLWithPath: candidate, isDirectory: false)
                idx += 2
            } else if arg.hasPrefix("--socket=") {
                let candidate = String(arg.dropFirst("--socket=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !candidate.isEmpty, !candidate.hasPrefix("-") else {
                    stderr("Invalid or empty socket path in '\(arg)'.")
                    return 2
                }
                socketURL = URL(fileURLWithPath: candidate, isDirectory: false)
                idx += 1
            } else {
                idx += 1
            }
        }
        let client = OpenStageCLIClient(socketURL: socketURL)
        return OpenStageMCPServer.run { request in
            try client.send(request)
        }
    }
}

private extension Data {
    func trimmingBytes() -> Data {
        let ws: Set<UInt8> = [0x20, 0x09, 0x0D, 0x0A]
        var start = startIndex
        var end = endIndex
        while start < end, ws.contains(self[start]) { start += 1 }
        while end > start, ws.contains(self[end - 1]) { end -= 1 }
        return subdata(in: start..<end)
    }
}
