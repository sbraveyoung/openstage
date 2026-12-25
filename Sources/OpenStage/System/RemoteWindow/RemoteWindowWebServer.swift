import CryptoKit
import Foundation
import Network
import OpenStagePersistence
import os

// MARK: - Binary 12-Byte Video Frame Envelope

public enum RemoteBinaryFrameType: UInt8, Sendable, Equatable {
    case h264Keyframe = 0x01
    case h264Delta = 0x02
    case jpegFrame = 0x03
}

public struct RemoteBinaryFrame: Sendable, Equatable {
    public let type: RemoteBinaryFrameType
    public let flags: UInt8
    public let timestampUs: UInt64
    public let payload: Data

    public init(type: RemoteBinaryFrameType, flags: UInt8 = 0, timestampUs: UInt64, payload: Data) {
        self.type = type
        self.flags = flags
        self.timestampUs = timestampUs
        self.payload = payload
    }
}

public enum RemoteBinaryFrameCodec: Sendable {
    public static let headerSize: Int = 12

    public static func encode(_ frame: RemoteBinaryFrame) -> Data {
        var out = Data(capacity: headerSize + frame.payload.count)
        out.append(frame.type.rawValue)
        out.append(frame.flags)
        out.append(0x00)
        out.append(0x00)
        var beTimestamp = frame.timestampUs.bigEndian
        withUnsafeBytes(of: &beTimestamp) { out.append(contentsOf: $0) }
        out.append(frame.payload)
        return out
    }

    public static func decode(_ data: Data) -> RemoteBinaryFrame? {
        guard data.count >= headerSize else { return nil }
        let start = data.startIndex
        guard let type = RemoteBinaryFrameType(rawValue: data[start]) else { return nil }
        let flags = data[start + 1]
        var ts: UInt64 = 0
        for idx in 0..<8 {
            ts = (ts << 8) | UInt64(data[start + 4 + idx])
        }
        let payload = data.subdata(in: (start + headerSize)..<data.endIndex)
        return RemoteBinaryFrame(type: type, flags: flags, timestampUs: ts, payload: payload)
    }
}

// MARK: - RFC 6455 WebSocket Codec

public enum RemoteWebSocketCloseCode: UInt16, Sendable, Equatable {
    case normal = 1000
    case protocolError = 1002
    case messageTooBig = 1009
    case unauthorized = 4401
    case curfewLocked = 4403
    case replaced = 4409
}

public enum RemoteWebSocketOpcode: UInt8, Sendable, Equatable {
    case continuation = 0x0
    case text = 0x1
    case binary = 0x2
    case close = 0x8
    case ping = 0x9
    case pong = 0xA
}

public struct RemoteWebSocketFrame: Sendable, Equatable {
    public let fin: Bool
    public let opcode: RemoteWebSocketOpcode
    public let masked: Bool
    public let payload: Data

    public init(fin: Bool = true, opcode: RemoteWebSocketOpcode, masked: Bool = false, payload: Data) {
        self.fin = fin
        self.opcode = opcode
        self.masked = masked
        self.payload = payload
    }
}

public enum RemoteWebSocketDecodeResult: Sendable, Equatable {
    case frame(RemoteWebSocketFrame, consumed: Int)
    case needMoreData
    case error(RemoteWebSocketCloseCode, String)
}

public enum RemoteWebSocketCodec: Sendable {
    public static let maxClientMessageBytes: Int = 8192
    public static let rfc6455GUID: String = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    public static func computeAcceptKey(for clientKey: String) -> String {
        let trimmed = clientKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let digest = Insecure.SHA1.hash(data: Data((trimmed + rfc6455GUID).utf8))
        return Data(digest).base64EncodedString()
    }

    public static func encodeServerFrame(opcode: RemoteWebSocketOpcode, payload: Data) -> Data {
        var out = Data(capacity: 10 + payload.count)
        out.append(0x80 | opcode.rawValue)
        let length = payload.count
        if length < 126 {
            out.append(UInt8(length))
        } else if length <= 65_535 {
            out.append(126)
            out.append(UInt8((length >> 8) & 0xFF))
            out.append(UInt8(length & 0xFF))
        } else {
            out.append(127)
            var beLen = UInt64(length).bigEndian
            withUnsafeBytes(of: &beLen) { out.append(contentsOf: $0) }
        }
        out.append(payload)
        return out
    }

    public static func encodeCloseFrame(code: UInt16, reason: String) -> Data {
        var payload = Data(capacity: 2 + reason.utf8.count)
        payload.append(UInt8((code >> 8) & 0xFF))
        payload.append(UInt8(code & 0xFF))
        let reasonBytes = Data(reason.utf8.prefix(120))
        payload.append(reasonBytes)
        return encodeServerFrame(opcode: .close, payload: payload)
    }

    public static func encodeClientMaskedFrame(opcode: RemoteWebSocketOpcode, payload: Data, mask: [UInt8]) -> Data {
        precondition(mask.count == 4)
        var out = Data(capacity: 14 + payload.count)
        out.append(0x80 | opcode.rawValue)
        let length = payload.count
        if length < 126 {
            out.append(0x80 | UInt8(length))
        } else if length <= 65_535 {
            out.append(0x80 | 126)
            out.append(UInt8((length >> 8) & 0xFF))
            out.append(UInt8(length & 0xFF))
        } else {
            out.append(0x80 | 127)
            var beLen = UInt64(length).bigEndian
            withUnsafeBytes(of: &beLen) { out.append(contentsOf: $0) }
        }
        out.append(contentsOf: mask)
        for (idx, byte) in payload.enumerated() {
            out.append(byte ^ mask[idx & 3])
        }
        return out
    }

    public static func decodeClientFrame(
        from buffer: Data,
        maxPayloadBytes: Int = maxClientMessageBytes
    ) -> RemoteWebSocketDecodeResult {
        let bytes = [UInt8](buffer)
        guard bytes.count >= 2 else { return .needMoreData }

        let first = bytes[0]
        let second = bytes[1]
        let fin = (first & 0x80) != 0
        let rsv = first & 0x70
        guard rsv == 0 else {
            return .error(.protocolError, "Reserved bits set")
        }
        guard let opcode = RemoteWebSocketOpcode(rawValue: first & 0x0F) else {
            return .error(.protocolError, "Invalid opcode")
        }
        let isControlFrame = opcode.rawValue >= 0x8
        if isControlFrame && !fin {
            return .error(.protocolError, "Fragmented control frame")
        }
        if !fin || opcode == .continuation {
            return .error(.protocolError, "Fragmented frames unsupported")
        }
        let masked = (second & 0x80) != 0
        guard masked else {
            return .error(.protocolError, "Client frames must be masked")
        }

        var cursor = 2
        var payloadLength: UInt64 = UInt64(second & 0x7F)
        if isControlFrame && payloadLength > 125 {
            return .error(.protocolError, "Control frame payload too large")
        }
        if payloadLength == 126 {
            guard bytes.count >= cursor + 2 else { return .needMoreData }
            payloadLength = (UInt64(bytes[cursor]) << 8) | UInt64(bytes[cursor + 1])
            cursor += 2
        } else if payloadLength == 127 {
            guard bytes.count >= cursor + 8 else { return .needMoreData }
            payloadLength = 0
            for i in 0..<8 {
                payloadLength = (payloadLength << 8) | UInt64(bytes[cursor + i])
            }
            cursor += 8
        }

        guard payloadLength <= UInt64(maxPayloadBytes) else {
            return .error(.messageTooBig, "Payload exceeds limit")
        }
        let length = Int(payloadLength)
        guard bytes.count >= cursor + 4 + length else { return .needMoreData }

        let mask = Array(bytes[cursor..<(cursor + 4)])
        cursor += 4

        var unmasked = Data(capacity: length)
        for i in 0..<length {
            unmasked.append(bytes[cursor + i] ^ mask[i & 3])
        }
        cursor += length

        return .frame(RemoteWebSocketFrame(fin: fin, opcode: opcode, masked: true, payload: unmasked), consumed: cursor)
    }
}

// MARK: - HTTP/1.1 Codec & Bilingual Zero-CDN WebCodecs+JPEG PWA

public struct RemoteHTTPRequest: Sendable, Equatable {
    public let method: String
    public let path: String
    public let query: String?
    public let headers: [String: String]
    public let body: Data

    public init(method: String, path: String, query: String?, headers: [String: String], body: Data) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }

    public var isHTTPSForwarded: Bool {
        if let proto = headers["x-forwarded-proto"]?.lowercased(), proto == "https" {
            return true
        }
        if let host = headers["host"]?.lowercased(), host.hasSuffix(".ts.net") {
            return true
        }
        return false
    }

    public func cookieValue(named name: String) -> String? {
        guard let raw = headers["cookie"] else { return nil }
        for part in raw.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            if key == name {
                return String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }
}

public struct RemoteHTTPResponse: Sendable, Equatable {
    public let statusCode: Int
    public let reasonPhrase: String
    public let headers: [String: String]
    public let body: Data

    public init(statusCode: Int, reasonPhrase: String, headers: [String: String], body: Data) {
        self.statusCode = statusCode
        self.reasonPhrase = reasonPhrase
        self.headers = headers
        self.body = body
    }

    public func serialized() -> Data {
        var lines: [String] = ["HTTP/1.1 \(statusCode) \(reasonPhrase)"]
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
            lines.append("\(key): \(value)")
        }
        var data = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        data.append(body)
        return data
    }
}

public enum RemoteWindowAuthOutcome: Sendable, Equatable {
    case paired(sessionToken: String)
    case invalidPIN(cooldownSeconds: Int)
    case rateLimited(retryAfterSeconds: Int)
    case curfewLocked(RemoteCurfewLockState)
}

public struct RemoteWindowHTTPContext: Sendable {
    public let curfewState: RemoteCurfewLockState
    public let isAuthenticated: Bool
    public let cooldownSeconds: Int
    public let isHTTPSForwarded: Bool
    public let cookiePath: String
    public let onPair: @Sendable (String) -> RemoteWindowAuthOutcome
    public let onLogout: @Sendable () -> Void
    public let onListWindows: @Sendable () -> (windows: [EligibleWindowDescriptor], interactive: Bool)
    public let rhythmSnapshot: @Sendable () -> PhoneStatusSnapshot
    public let onPushClipboardImage: @Sendable (Data) -> RemoteClipboardImagePushOutcome

    public init(
        curfewState: RemoteCurfewLockState,
        isAuthenticated: Bool,
        cooldownSeconds: Int,
        isHTTPSForwarded: Bool,
        cookiePath: String = "/",
        onPair: @escaping @Sendable (String) -> RemoteWindowAuthOutcome,
        onLogout: @escaping @Sendable () -> Void,
        onListWindows: @escaping @Sendable () -> (windows: [EligibleWindowDescriptor], interactive: Bool),
        rhythmSnapshot: @escaping @Sendable () -> PhoneStatusSnapshot = { .idle },
        onPushClipboardImage: @escaping @Sendable (Data) -> RemoteClipboardImagePushOutcome = { _ in .forbidden(reason: "unimplemented") }
    ) {
        self.curfewState = curfewState
        self.isAuthenticated = isAuthenticated
        self.cooldownSeconds = cooldownSeconds
        self.isHTTPSForwarded = isHTTPSForwarded
        self.cookiePath = RemoteWindowHTTPCodec.sanitizeCookiePath(cookiePath)
        self.onPair = onPair
        self.onLogout = onLogout
        self.onListWindows = onListWindows
        self.rhythmSnapshot = rhythmSnapshot
        self.onPushClipboardImage = onPushClipboardImage
    }
}

public enum RemoteHTTPParseResult: Sendable, Equatable {
    case request(RemoteHTTPRequest)
    case error(RemoteHTTPResponse)
}

public enum RemoteWindowHTTPCodec: Sendable {
    public static let sessionCookieName = "os_wr_sess"
    public static let maxHeaderBytes: Int = 8192
    public static let maxPairingBodyBytes: Int = 256
    public static let maxClipboardImageBodyBytes: Int = 2_097_152
    public static let maxClipboardImageBase64Bytes: Int = 1_500_000
    public static let contentSecurityPolicy =
        "default-src 'none'; connect-src 'self' wss: ws:; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src 'self' blob: data:; manifest-src 'self'; base-uri 'none'; form-action 'none'"

    public static func sanitizeCookiePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/"),
              !trimmed.contains(".."),
              trimmed.allSatisfy({ ch in
                  (ch >= "a" && ch <= "z")
                      || (ch >= "A" && ch <= "Z")
                      || (ch >= "0" && ch <= "9")
                      || ch == "/" || ch == "-" || ch == "_"
              }) else {
            return "/"
        }
        return trimmed.hasSuffix("/") ? trimmed : "\(trimmed)/"
    }

    public static func makeErrorResponse(status: Int, reason: String, errorCode: String) -> RemoteHTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: ["error": errorCode], options: [.sortedKeys]))
            ?? Data(#"{"error":"request_error"}"#.utf8)
        return makeResponse(
            status: status,
            reason: reason,
            contentType: "application/json; charset=utf-8",
            body: data
        )
    }

    public static func containsHeaderTerminator(_ data: Data) -> Bool {
        data.range(of: Data([0x0D, 0x0A, 0x0D, 0x0A])) != nil
    }

    public static func headerTerminatorEndIndex(_ data: Data) -> Data.Index? {
        guard let range = data.range(of: Data([0x0D, 0x0A, 0x0D, 0x0A])) else { return nil }
        return range.upperBound
    }

    public static func parseRequest(rawData: Data) -> RemoteHTTPParseResult {
        guard let headerEnd = headerTerminatorEndIndex(rawData) else {
            return .error(makeJSONResponse(status: 400, reason: "Bad Request", json: #"{"error":"malformed_headers"}"#))
        }
        let headerBytes = rawData.subdata(in: rawData.startIndex..<headerEnd)
        guard headerBytes.count <= maxHeaderBytes,
              let headerText = String(data: headerBytes, encoding: .utf8) else {
            return .error(makeJSONResponse(status: 431, reason: "Request Header Fields Too Large", json: #"{"error":"headers_too_large"}"#))
        }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return .error(makeJSONResponse(status: 400, reason: "Bad Request", json: #"{"error":"empty_request"}"#))
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            return .error(makeJSONResponse(status: 400, reason: "Bad Request", json: #"{"error":"invalid_request_line"}"#))
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let targetParts = rawTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(targetParts[0])
        let query = targetParts.count > 1 ? String(targetParts[1]) : nil

        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            let val = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }

        let body = rawData.subdata(in: headerEnd..<rawData.endIndex)
        return .request(RemoteHTTPRequest(method: method, path: path, query: query, headers: headers, body: body))
    }

    public static func handle(request: RemoteHTTPRequest, context: RemoteWindowHTTPContext) -> RemoteHTTPResponse {
        switch (request.method, request.path) {
        case ("GET", "/"), ("GET", "/index.html"), ("HEAD", "/"), ("HEAD", "/index.html"):
            let html = Data(mobilePWAHTML.utf8)
            return makeResponse(
                status: 200,
                reason: "OK",
                contentType: "text/html; charset=utf-8",
                body: request.method == "HEAD" ? Data() : html,
                contentLength: html.count
            )

        case ("GET", "/manifest.json"), ("HEAD", "/manifest.json"):
            let manifest = Data(webAppManifestJSON.utf8)
            return makeResponse(
                status: 200,
                reason: "OK",
                contentType: "application/manifest+json; charset=utf-8",
                body: request.method == "HEAD" ? Data() : manifest,
                contentLength: manifest.count
            )

        case ("GET", "/api/rhythm"), ("HEAD", "/api/rhythm"):
            let snapshot = context.rhythmSnapshot()
            let jsonData = (try? JSONEncoder().encode(snapshot)) ?? Data("{}".utf8)
            return makeResponse(
                status: 200,
                reason: "OK",
                contentType: "application/json; charset=utf-8",
                body: request.method == "HEAD" ? Data() : jsonData,
                contentLength: jsonData.count
            )

        case ("POST", "/api/clipboard-image"):
            if context.curfewState.isLocked {
                return makeJSONObjectResponse(status: 403, reason: "Forbidden", object: lockedPayload(context.curfewState))
            }
            guard context.isAuthenticated else {
                return makeJSONResponse(status: 401, reason: "Unauthorized", json: #"{"error":"unauthorized"}"#)
            }
            if request.body.count > maxClipboardImageBodyBytes {
                return makeJSONResponse(status: 413, reason: "Payload Too Large", json: #"{"error":"body_too_large"}"#)
            }
            guard let json = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any],
                  let rawBase64 = json["imageBase64"] as? String else {
                return makeJSONResponse(status: 400, reason: "Bad Request", json: #"{"error":"invalid_image_payload"}"#)
            }
            let strippedBase64: String = {
                let trimmed = rawBase64.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.lowercased().hasPrefix("data:image/"),
                   let comma = trimmed.firstIndex(of: ",") {
                    return String(trimmed[trimmed.index(after: comma)...])
                }
                return trimmed
            }()
            guard !strippedBase64.isEmpty else {
                return makeJSONResponse(status: 400, reason: "Bad Request", json: #"{"error":"empty_image"}"#)
            }
            if strippedBase64.utf8.count > maxClipboardImageBase64Bytes {
                return makeJSONResponse(status: 413, reason: "Payload Too Large", json: #"{"error":"image_too_large"}"#)
            }
            guard let decodedBytes = Data(base64Encoded: strippedBase64, options: [.ignoreUnknownCharacters]),
                  !decodedBytes.isEmpty else {
                return makeJSONResponse(status: 400, reason: "Bad Request", json: #"{"error":"invalid_base64"}"#)
            }
            guard let normalizedPNG = RemoteClipboardImageValidator.normalizeToPNGData(decodedBytes) else {
                return makeJSONResponse(status: 400, reason: "Bad Request", json: #"{"error":"invalid_image_data"}"#)
            }
            switch context.onPushClipboardImage(normalizedPNG) {
            case .accepted:
                return makeJSONResponse(status: 200, reason: "OK", json: #"{"ok":true}"#)
            case let .curfewLocked(state):
                return makeJSONObjectResponse(status: 403, reason: "Forbidden", object: lockedPayload(state))
            case let .forbidden(reason):
                return makeJSONObjectResponse(status: 403, reason: "Forbidden", object: ["error": reason])
            case .invalidImage:
                return makeJSONResponse(status: 400, reason: "Bad Request", json: #"{"error":"invalid_image_data"}"#)
            case .payloadTooLarge:
                return makeJSONResponse(status: 413, reason: "Payload Too Large", json: #"{"error":"image_too_large"}"#)
            }

        case ("GET", "/api/state"):
            if context.curfewState.isLocked {
                return makeJSONObjectResponse(status: 200, reason: "OK", object: lockedPayload(context.curfewState))
            }
            let payload: [String: Any] = [
                "locked": false,
                "authenticated": context.isAuthenticated,
                "cooldownSeconds": context.cooldownSeconds
            ]
            return makeJSONObjectResponse(status: 200, reason: "OK", object: payload)

        case ("POST", "/api/pair"):
            if context.curfewState.isLocked {
                return makeJSONObjectResponse(status: 403, reason: "Forbidden", object: lockedPayload(context.curfewState))
            }
            if request.body.count > maxPairingBodyBytes {
                return makeJSONResponse(status: 413, reason: "Payload Too Large", json: #"{"error":"body_too_large"}"#)
            }
            guard let json = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any],
                  let pin = json["pin"] as? String else {
                return makeJSONResponse(status: 400, reason: "Bad Request", json: #"{"error":"invalid_pin_payload"}"#)
            }
            switch context.onPair(pin) {
            case let .paired(sessionToken):
                let secureAttr = context.isHTTPSForwarded ? "; Secure" : ""
                let cookie = "\(sessionCookieName)=\(sessionToken); HttpOnly\(secureAttr); SameSite=Strict; Path=\(context.cookiePath); Max-Age=86400"
                return makeJSONResponse(
                    status: 200,
                    reason: "OK",
                    json: #"{"ok":true}"#,
                    extraHeaders: ["Set-Cookie": cookie]
                )
            case let .invalidPIN(cooldown):
                return makeJSONObjectResponse(
                    status: 401,
                    reason: "Unauthorized",
                    object: ["error": "invalid_pin", "cooldownSeconds": cooldown]
                )
            case let .rateLimited(retryAfter):
                return makeJSONObjectResponse(
                    status: 429,
                    reason: "Too Many Requests",
                    object: ["error": "rate_limited", "retryAfterSeconds": retryAfter],
                    extraHeaders: ["Retry-After": String(max(1, retryAfter))]
                )
            case let .curfewLocked(state):
                return makeJSONObjectResponse(status: 403, reason: "Forbidden", object: lockedPayload(state))
            }

        case ("POST", "/api/logout"):
            if context.isAuthenticated {
                context.onLogout()
            }
            let secureAttr = context.isHTTPSForwarded ? "; Secure" : ""
            let clearCookie = "\(sessionCookieName)=; HttpOnly\(secureAttr); SameSite=Strict; Path=\(context.cookiePath); Max-Age=0"
            return makeJSONResponse(
                status: 200,
                reason: "OK",
                json: #"{"ok":true}"#,
                extraHeaders: ["Set-Cookie": clearCookie]
            )

        case ("GET", "/api/windows"):
            if context.curfewState.isLocked {
                return makeJSONObjectResponse(status: 403, reason: "Forbidden", object: lockedPayload(context.curfewState))
            }
            guard context.isAuthenticated else {
                return makeJSONResponse(status: 401, reason: "Unauthorized", json: #"{"error":"unauthorized"}"#)
            }
            let listing = context.onListWindows()
            let encoder = JSONEncoder()
            struct WindowsResponse: Encodable {
                let windows: [EligibleWindowDescriptor]
                let interactive: Bool
            }
            let body = (try? encoder.encode(WindowsResponse(windows: listing.windows, interactive: listing.interactive)))
                ?? Data(#"{"windows":[],"interactive":false}"#.utf8)
            return makeResponse(
                status: 200,
                reason: "OK",
                contentType: "application/json; charset=utf-8",
                body: body
            )

        case ("GET", "/ws"):
            if context.curfewState.isLocked {
                return makeJSONObjectResponse(status: 403, reason: "Forbidden", object: lockedPayload(context.curfewState))
            }
            guard context.isAuthenticated else {
                return makeJSONResponse(status: 401, reason: "Unauthorized", json: #"{"error":"unauthorized"}"#)
            }
            guard let upgrade = request.headers["upgrade"]?.lowercased(), upgrade == "websocket",
                  let wsKey = request.headers["sec-websocket-key"], !wsKey.isEmpty else {
                return makeJSONResponse(status: 400, reason: "Bad Request", json: #"{"error":"missing_ws_upgrade"}"#)
            }
            let acceptKey = RemoteWebSocketCodec.computeAcceptKey(for: wsKey)
            return RemoteHTTPResponse(
                statusCode: 101,
                reasonPhrase: "Switching Protocols",
                headers: [
                    "Upgrade": "websocket",
                    "Connection": "Upgrade",
                    "Sec-WebSocket-Accept": acceptKey,
                    "Cache-Control": "no-store",
                    "X-Content-Type-Options": "nosniff",
                    "Referrer-Policy": "no-referrer",
                    "Content-Security-Policy": contentSecurityPolicy
                ],
                body: Data()
            )

        default:
            return makeJSONResponse(status: 404, reason: "Not Found", json: #"{"error":"not_found"}"#)
        }
    }

    private static func lockedPayload(_ state: RemoteCurfewLockState) -> [String: Any] {
        var obj: [String: Any] = [
            "locked": true,
            "phaseLabelZH": state.phaseLabelZH,
            "phaseLabelEN": state.phaseLabelEN
        ]
        if let endsAt = state.endsAtISO8601 {
            obj["endsAtISO8601"] = endsAt
        }
        return obj
    }

    private static func makeJSONObjectResponse(
        status: Int,
        reason: String,
        object: [String: Any],
        extraHeaders: [String: String] = [:]
    ) -> RemoteHTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return makeResponse(
            status: status,
            reason: reason,
            contentType: "application/json; charset=utf-8",
            body: data,
            extraHeaders: extraHeaders
        )
    }

    private static func makeJSONResponse(
        status: Int,
        reason: String,
        json: String,
        extraHeaders: [String: String] = [:]
    ) -> RemoteHTTPResponse {
        makeResponse(
            status: status,
            reason: reason,
            contentType: "application/json; charset=utf-8",
            body: Data(json.utf8),
            extraHeaders: extraHeaders
        )
    }

    private static func makeResponse(
        status: Int,
        reason: String,
        contentType: String,
        body: Data,
        contentLength: Int? = nil,
        extraHeaders: [String: String] = [:]
    ) -> RemoteHTTPResponse {
        var headers: [String: String] = [
            "Content-Type": contentType,
            "Content-Length": String(contentLength ?? body.count),
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
            "Referrer-Policy": "no-referrer",
            "Content-Security-Policy": contentSecurityPolicy,
            "Connection": "close"
        ]
        for (k, v) in extraHeaders { headers[k] = v }
        return RemoteHTTPResponse(statusCode: status, reasonPhrase: reason, headers: headers, body: body)
    }

    public static let webAppManifestJSON = """
    {"name":"OpenStage Window","short_name":"Window","start_url":"./","display":"standalone","background_color":"#0A0B0F","theme_color":"#0A0B0F"}
    """

    /// Self-contained zero-CDN bilingual PWA (Wave A + Wave B: Pairing, Window Picker, WebCodecs H.264 + JPEG Viewer,
    /// Quick Window Switcher, Direct Touch/Drag/Long-Press/Scroll/Pinch-Zoom, IME-safe CJK Text Bar, Utility Keys, Curfew Lock).
    /// Strictly uses `textContent` DOM updates (zero XSS sinks) and relative `./` paths for `/svc/winremote/`.
    public static let mobilePWAHTML = """
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no,viewport-fit=cover">
      <meta name="apple-mobile-web-app-capable" content="yes">
      <link rel="manifest" href="./manifest.json">
      <title>OpenStage Window</title>
      <style>
        :root {
          --bg: #0A0B0F; --surface: #14161D; --border: rgba(255,255,255,0.14);
          --text: #F2F4F8; --muted: #A4AABB; --accent: #5FA8FF; --on-accent: #071222;
          --danger: #FF6B6B; --warn: #F4C465; --ok: #5FD38D;
        }
        @media (prefers-color-scheme: light) {
          :root {
            --bg: #F5F6FA; --surface: #FFFFFF; --border: rgba(15,23,42,0.14);
            --text: #111827; --muted: #4B5563; --accent: #1D4ED8; --on-accent: #FFFFFF;
            --danger: #B91C1C; --warn: #B45309; --ok: #15803D;
          }
        }
        * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
        html, body { margin: 0; padding: 0; height: 100%; background: var(--bg); color: var(--text);
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif; }
        @media (prefers-reduced-motion: reduce) { * { transition: none !important; animation: none !important; } }
        .screen { display: none; min-height: 100%; height: 100%; padding: max(16px, env(safe-area-inset-top)) 16px max(20px, env(safe-area-inset-bottom)); }
        .screen.active { display: flex; flex-direction: column; }
        .card { background: var(--surface); border: 1px solid var(--border); border-radius: 14px; padding: 18px; max-width: 460px; width: 100%; margin: auto; }
        h1 { font-size: 20px; margin: 0 0 6px; }
        .muted { color: var(--muted); font-size: 14px; line-height: 1.45; margin: 0 0 14px; }
        .pin-input { width: 100%; min-height: 52px; font-size: 28px; letter-spacing: 0.35em; text-align: center;
          border-radius: 10px; border: 1px solid var(--border); background: var(--bg); color: var(--text); margin-bottom: 12px; }
        .btn { min-height: 44px; min-width: 44px; padding: 0 12px; border-radius: 10px; border: 1px solid var(--border);
          background: var(--surface); color: var(--text); font-size: 14px; font-weight: 600; cursor: pointer; flex-shrink: 0; }
        .btn.active-toggle { background: var(--accent); color: var(--on-accent); border-color: var(--accent); }
        .btn.primary { background: var(--accent); color: var(--on-accent); border-color: var(--accent); width: 100%; }
        .error { color: var(--danger); font-size: 13px; min-height: 20px; margin-top: 8px; }
        .topbar { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; padding: 8px 0 12px; width: 100%; flex-shrink: 0; }
        #pickerScreen .topbar { max-width: 640px; margin: 0 auto; }
        .topbar-title { flex: 1 1 140px; min-width: 120px; font-size: 16px; font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
        .topbar-actions { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; flex: 0 1 auto; min-width: 0; max-width: 100%; }
        .list { display: flex; flex-direction: column; gap: 10px; max-width: 640px; width: 100%; margin: 0 auto; overflow-y: auto; }
        .win-item { display: flex; align-items: center; justify-content: space-between; text-align: left; width: 100%;
          min-height: 60px; padding: 12px 14px; border-radius: 12px; border: 1px solid var(--border);
          background: var(--surface); color: var(--text); cursor: pointer; }
        .win-meta { min-width: 0; flex: 1; }
        .win-app { font-size: 15px; font-weight: 600; }
        .win-title { font-size: 13px; color: var(--muted); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; margin-top: 2px; }
        .pill { font-size: 12px; font-weight: 600; padding: 4px 9px; border-radius: 999px; border: 1px solid var(--border); color: var(--muted); white-space: nowrap; flex-shrink: 0; }
        .pill.ok { color: var(--ok); }
        .pill.warn { color: var(--warn); }
        .link-pill { min-height: 44px; min-width: 44px; max-width: 100%; display: inline-flex; align-items: center; justify-content: center; text-decoration: none; color: var(--text); background: var(--surface); padding: 0 12px; overflow: hidden; text-overflow: ellipsis; }
        #viewerScreen { padding: env(safe-area-inset-top) 0 env(safe-area-inset-bottom); overflow: hidden; }
        #viewerBar { display: flex; align-items: center; gap: 6px; padding: 6px 8px; background: var(--surface); border-bottom: 1px solid var(--border); flex-shrink: 0; }
        #windowSwitchBtn { flex: 1; min-width: 0; text-align: left; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
        #zoomResetBtn { display: none; }
        #phoneFitBtn { display: none; }
        #stage { flex: 1; min-height: 0; display: flex; align-items: center; justify-content: center; overflow: hidden;
          background: #000000; position: relative; touch-action: none; user-select: none; -webkit-user-select: none; }
        #videoCanvas { display: block; transform-origin: 0 0; position: absolute; left: 0; top: 0; touch-action: none; }
        #virtualCursor { position: absolute; width: 22px; height: 22px; border-radius: 50%; border: 2px solid #FFFFFF;
          background: rgba(95,168,255,0.32); box-shadow: 0 0 0 1.5px rgba(10,11,15,0.88);
          transform: translate(-50%, -50%); pointer-events: none; display: none; z-index: 3; }
        #virtualCursor::after { content: ""; position: absolute; left: 50%; top: 50%; width: 4px; height: 4px;
          border-radius: 50%; background: #FFFFFF; transform: translate(-50%, -50%); }
        #viewerBanner { position: absolute; bottom: 12px; left: 12px; right: 12px; text-align: center;
          background: rgba(10,11,15,0.9); color: #F2F4F8; padding: 10px 14px; border-radius: 10px; font-size: 13px; display: none; z-index: 4; }
        #controlsWrap { background: var(--surface); border-top: 1px solid var(--border); flex-shrink: 0; display: none; flex-direction: column; }
        #controlsWrap.visible { display: flex; }
        #inputDock { display: flex; align-items: center; gap: 6px; padding: 6px 8px 4px; }
        #textInput { flex: 1; min-width: 0; min-height: 44px; padding: 0 12px; border-radius: 10px; border: 1px solid var(--border);
          background: var(--bg); color: var(--text); font-size: 16px; }
        #keyStrip { display: flex; align-items: center; gap: 6px; padding: 4px 8px 6px; overflow-x: auto; -webkit-overflow-scrolling: touch; }
        .key-btn { min-height: 44px; min-width: 44px; padding: 0 10px; border-radius: 9px; border: 1px solid var(--border);
          background: var(--bg); color: var(--text); font-size: 13px; font-weight: 600; cursor: pointer; white-space: nowrap; flex-shrink: 0; }
        #switcherSheet { position: fixed; inset: 0; background: rgba(0,0,0,0.62); display: none; align-items: flex-end; justify-content: center; z-index: 20;
          padding: 16px 12px max(16px, env(safe-area-inset-bottom)); }
        #switcherSheet.open { display: flex; }
        #switcherCard { background: var(--surface); border: 1px solid var(--border); border-radius: 16px; padding: 14px; width: 100%; max-width: 560px; max-height: 70vh; display: flex; flex-direction: column; gap: 10px; }
        #switcherList { display: flex; flex-direction: column; gap: 8px; overflow-y: auto; }
        .countdown { font-size: 40px; font-weight: 700; font-variant-numeric: tabular-nums; margin: 12px 0; }
      </style>
    </head>
    <body>
      <section id="lockScreen" class="screen">
        <div class="card">
          <h1 id="lockTitle"></h1>
          <p id="lockSub" class="muted"></p>
          <div id="lockCountdown" class="countdown">--:--</div>
        </div>
      </section>

      <section id="pairScreen" class="screen">
        <div class="card">
          <h1 id="pairTitle"></h1>
          <p id="pairSub" class="muted"></p>
          <form id="pairForm">
            <input id="pinInput" class="pin-input" type="password" inputmode="numeric" maxlength="6" autocomplete="one-time-code" placeholder="••••••">
            <button id="pairBtn" class="btn primary" type="submit"></button>
          </form>
          <div id="pairError" class="error"></div>
        </div>
      </section>

      <section id="pickerScreen" class="screen">
        <div class="topbar">
          <div id="pickerTitle" class="topbar-title"></div>
          <div class="topbar-actions">
            <a id="rhythmPill" class="pill link-pill" href="../rhythm/">—</a>
            <button id="refreshBtn" class="btn" type="button"></button>
            <button id="logoutBtn" class="btn" type="button"></button>
          </div>
        </div>
        <div id="windowList" class="list"></div>
        <p id="emptyMsg" class="muted" style="text-align:center;margin-top:24px;display:none;"></p>
      </section>

      <section id="viewerScreen" class="screen">
        <div id="viewerBar">
          <button id="backBtn" class="btn" type="button"></button>
          <button id="windowSwitchBtn" class="btn" type="button">Window</button>
          <button id="phoneFitBtn" class="btn" type="button"></button>
          <button id="zoomResetBtn" class="btn" type="button">1×</button>
          <span id="modePill" class="pill">—</span>
        </div>
        <div id="stage">
          <canvas id="videoCanvas"></canvas>
          <div id="virtualCursor"></div>
          <div id="viewerBanner"></div>
        </div>
        <div id="controlsWrap">
          <form id="inputDock">
            <input id="textInput" type="text" enterkeyhint="send" autocomplete="off" autocapitalize="sentences">
            <button id="sendTextBtn" class="btn" type="submit"></button>
          </form>
          <div id="keyStrip">
            <button id="scrollModeBtn" class="btn" type="button"></button>
            <button id="sendImageBtn" class="key-btn" type="button"></button>
            <input id="imageUploadInput" type="file" accept="image/png,image/jpeg,image/webp" style="display:none;">
            <button class="key-btn" type="button" data-key="escape">Esc</button>
            <button class="key-btn" type="button" data-key="return">↩</button>
            <button class="key-btn" type="button" data-key="tab">Tab</button>
            <button class="key-btn" type="button" data-key="backspace">⌫</button>
            <button class="key-btn" type="button" data-key="arrowUp">↑</button>
            <button class="key-btn" type="button" data-key="arrowDown">↓</button>
            <button class="key-btn" type="button" data-key="arrowLeft">←</button>
            <button class="key-btn" type="button" data-key="arrowRight">→</button>
            <button id="keyCopyBtn" class="key-btn" type="button" data-key="copy"></button>
            <button id="keyPasteBtn" class="key-btn" type="button" data-key="paste"></button>
            <button id="keyUndoBtn" class="key-btn" type="button" data-key="undo"></button>
          </div>
        </div>
      </section>

      <div id="switcherSheet">
        <div id="switcherCard">
          <div class="topbar" style="padding:0;">
            <div id="switcherTitle" class="topbar-title"></div>
            <div class="topbar-actions">
              <a id="switcherRhythmPill" class="pill link-pill" href="../rhythm/">—</a>
              <button id="switcherCloseBtn" class="btn" type="button"></button>
            </div>
          </div>
          <div id="switcherList"></div>
        </div>
      </div>

      <script>
        (function () {
          const isZH = (navigator.language || '').toLowerCase().startsWith('zh');
          const T = isZH ? {
            lockTitle: '睡眠门禁锁定中',
            lockSub: '门禁结束后自动恢复连接。',
            pairTitle: '单窗手机远控配对',
            pairSub: '请输入 Mac 端 OpenStage 设置中显示的 6 位配对码。',
            pairBtn: '配对并进入窗口列表',
            pairInvalid: '配对码错误，请核对后重试。',
            pairRate: (s) => `尝试次数过多，请 ${s} 秒后重试。`,
            pickerTitle: '选择单个 Mac 窗口',
            refresh: '刷新',
            logout: '退出',
            empty: '当前没有可投射的窗口。',
            back: '返回',
            connecting: '正在连接画面…',
            windowClosed: '目标窗口已关闭，请返回重新选择。',
            paused: (r) => `会话已暂停：${r}`,
            permMissing: 'Mac 端缺少屏幕录制权限，请在系统设置中授权。',
            replaced: '已在其他设备或标签页打开，当前会话已断开。',
            disconnected: '连接已断开，请重新配对或刷新。',
            reconnecting: '正在重连…',
            front: '当前前置',
            active: '当前',
            networkError: '网络异常，请稍后重试。',
            send: '发送',
            inputPlaceholder: '输入中文或英文…',
            modeTouch: '触控',
            modeTrackpad: '触控板',
            modeScroll: '滚动',
            sendImage: '传图',
            imageUploading: '正在发送图片…',
            imageSent: '图片已粘贴到窗口',
            imageFailed: '图片发送失败，请重试。',
            phoneFit: '竖屏',
            rhythmIdle: '空闲',
            copy: '复制',
            paste: '粘贴',
            undo: '撤销',
            switcherTitle: '切换窗口',
            close: '关闭',
            viewOnly: '仅观看',
            lowQuality: '低'
          } : {
            lockTitle: 'Sleep Curfew Active',
            lockSub: 'Remote access resumes when curfew ends.',
            pairTitle: 'Pair Single-Window Remote',
            pairSub: 'Enter the 6-digit PIN shown in OpenStage Settings on your Mac.',
            pairBtn: 'Pair & View Windows',
            pairInvalid: 'Invalid pairing PIN. Please try again.',
            pairRate: (s) => `Too many attempts. Retry in ${s}s.`,
            pickerTitle: 'Choose a Mac Window',
            refresh: 'Refresh',
            logout: 'Sign Out',
            empty: 'No eligible windows available right now.',
            back: 'Back',
            connecting: 'Connecting live view…',
            windowClosed: 'Target window closed. Choose another window.',
            paused: (r) => `Session paused: ${r}`,
            permMissing: 'Screen Recording permission is missing on your Mac.',
            replaced: 'Replaced by another session.',
            disconnected: 'Disconnected. Re-pair or refresh to reconnect.',
            reconnecting: 'Reconnecting…',
            front: 'Front',
            active: 'Active',
            networkError: 'Network error. Please try again.',
            send: 'Send',
            inputPlaceholder: 'Type text…',
            modeTouch: 'Touch',
            modeTrackpad: 'Trackpad',
            modeScroll: 'Scroll',
            sendImage: 'Image',
            imageUploading: 'Sending image…',
            imageSent: 'Image pasted to window',
            imageFailed: 'Image upload failed. Try again.',
            phoneFit: 'Fit',
            rhythmIdle: 'Idle',
            copy: 'Copy',
            paste: 'Paste',
            undo: 'Undo',
            switcherTitle: 'Switch Window',
            close: 'Close',
            viewOnly: 'View',
            lowQuality: 'Low'
          };

          const el = (id) => document.getElementById(id);
          const screens = ['lockScreen', 'pairScreen', 'pickerScreen', 'viewerScreen'];
          function show(id) {
            screens.forEach((s) => el(s).classList.toggle('active', s === id));
            if (id === 'viewerScreen') layoutCanvas();
          }

          el('lockTitle').textContent = T.lockTitle;
          el('lockSub').textContent = T.lockSub;
          el('pairTitle').textContent = T.pairTitle;
          el('pairSub').textContent = T.pairSub;
          el('pairBtn').textContent = T.pairBtn;
          el('pickerTitle').textContent = T.pickerTitle;
          el('refreshBtn').textContent = T.refresh;
          el('logoutBtn').textContent = T.logout;
          el('emptyMsg').textContent = T.empty;
          el('backBtn').textContent = T.back;
          el('sendTextBtn').textContent = T.send;
          el('textInput').placeholder = T.inputPlaceholder;
          el('scrollModeBtn').textContent = T.modeTouch;
          el('sendImageBtn').textContent = T.sendImage;
          el('phoneFitBtn').textContent = T.phoneFit;
          el('rhythmPill').textContent = T.rhythmIdle;
          el('switcherRhythmPill').textContent = T.rhythmIdle;
          el('keyCopyBtn').textContent = T.copy;
          el('keyPasteBtn').textContent = T.paste;
          el('keyUndoBtn').textContent = T.undo;
          el('switcherTitle').textContent = T.switcherTitle;
          el('switcherCloseBtn').textContent = T.close;

          let ws = null;
          let heartbeatTimer = null;
          let reconnectTimer = null;
          let reconnectAttempts = 0;
          const maxReconnectAttempts = 6;
          let intentionalWSClose = false;
          let decoder = null;
          let decoderReady = false;
          let useJPEG = (typeof VideoDecoder === 'undefined');
          let lockEndsAtMs = null;
          let rhythmPhaseText = T.rhythmIdle;
          let rhythmEndsAtMs = null;
          let activeWindowID = null;
          let isInteractive = false;
          let phoneFitEnabled = false;
          let qualityTier = 'high';
          let pointerMode = 'touch';
          const trackpadGain = 1.35;
          let cursorNX = 0.5;
          let cursorNY = 0.5;
          let lastTrackpadTapAt = 0;
          let isComposing = false;
          let naturalW = 16;
          let naturalH = 10;
          let baseW = 0;
          let baseH = 0;
          let baseLeft = 0;
          let baseTop = 0;
          let viewScale = 1.0;
          let viewTX = 0;
          let viewTY = 0;

          const utf8Encoder = new TextEncoder();

          function clamp01(v) { return Math.max(0, Math.min(1, v)); }

          function updateModePill() {
            const pill = el('modePill');
            if (!isInteractive) {
              pill.textContent = T.viewOnly;
              pill.className = 'pill warn';
              return;
            }
            const base = useJPEG ? 'JPEG' : 'H.264';
            pill.textContent = (qualityTier === 'low' && !useJPEG) ? `${base} · ${T.lowQuality}` : base;
            pill.className = 'pill ok';
          }

          function updatePhoneFitBtn() {
            const btn = el('phoneFitBtn');
            btn.style.display = isInteractive ? 'inline-flex' : 'none';
            btn.classList.toggle('active-toggle', isInteractive && phoneFitEnabled);
          }

          function updateVirtualCursor() {
            const vc = el('virtualCursor');
            if (!isInteractive || pointerMode !== 'trackpad' || baseW < 1 || baseH < 1) {
              vc.style.display = 'none';
              return;
            }
            const x = baseLeft + viewTX + cursorNX * baseW * viewScale;
            const y = baseTop + viewTY + cursorNY * baseH * viewScale;
            vc.style.left = `${x}px`;
            vc.style.top = `${y}px`;
            vc.style.display = 'block';
          }

          function applyControlsVisibility() {
            el('controlsWrap').classList.toggle('visible', isInteractive);
            updatePhoneFitBtn();
            updateModePill();
            layoutCanvas();
            updateVirtualCursor();
          }

          function resetZoom() {
            viewScale = 1.0;
            viewTX = 0;
            viewTY = 0;
            applyCanvasTransform();
          }

          function clampPan() {
            const stage = el('stage');
            const sw = stage.clientWidth;
            const sh = stage.clientHeight;
            const scaledW = baseW * viewScale;
            const scaledH = baseH * viewScale;
            const minX = Math.min(0, sw - scaledW - baseLeft);
            const maxX = Math.max(0, -baseLeft);
            const minY = Math.min(0, sh - scaledH - baseTop);
            const maxY = Math.max(0, -baseTop);
            viewTX = Math.max(minX, Math.min(maxX, viewTX));
            viewTY = Math.max(minY, Math.min(maxY, viewTY));
            if (viewScale <= 1.01) { viewTX = 0; viewTY = 0; }
          }

          function applyCanvasTransform() {
            clampPan();
            const canvas = el('videoCanvas');
            canvas.style.left = `${baseLeft}px`;
            canvas.style.top = `${baseTop}px`;
            canvas.style.width = `${baseW}px`;
            canvas.style.height = `${baseH}px`;
            canvas.style.transform = `translate(${viewTX}px, ${viewTY}px) scale(${viewScale})`;
            el('zoomResetBtn').style.display = viewScale > 1.05 ? 'inline-flex' : 'none';
            updateVirtualCursor();
          }

          function layoutCanvas() {
            const stage = el('stage');
            const sw = stage.clientWidth;
            const sh = stage.clientHeight;
            if (sw < 1 || sh < 1) return;
            const ratio = Math.max(0.1, naturalW / Math.max(1, naturalH));
            if (sw / sh > ratio) {
              baseH = sh;
              baseW = Math.round(sh * ratio);
            } else {
              baseW = sw;
              baseH = Math.round(sw / ratio);
            }
            baseLeft = Math.round((sw - baseW) / 2);
            baseTop = Math.round((sh - baseH) / 2);
            applyCanvasTransform();
          }

          window.addEventListener('resize', () => layoutCanvas());
          window.addEventListener('orientationchange', () => setTimeout(layoutCanvas, 80));

          function sendJSON(obj) {
            if (ws && ws.readyState === WebSocket.OPEN) {
              ws.send(JSON.stringify(obj));
              return true;
            }
            return false;
          }

          function normalizedCanvasPoint(clientX, clientY) {
            const rect = el('videoCanvas').getBoundingClientRect();
            if (rect.width < 1 || rect.height < 1) return null;
            return {
              nx: clamp01((clientX - rect.left) / rect.width),
              ny: clamp01((clientY - rect.top) / rect.height)
            };
          }

          function fmtCountdown(ms) {
            if (!Number.isFinite(ms) || ms <= 0) return '00:00';
            const total = Math.ceil(ms / 1000);
            const h = Math.floor(total / 3600);
            const m = Math.floor((total % 3600) / 60);
            const s = total % 60;
            const pad = (n) => String(n).padStart(2, '0');
            return h > 0 ? `${pad(h)}:${pad(m)}:${pad(s)}` : `${pad(m)}:${pad(s)}`;
          }

          function renderRhythmPills() {
            const text = rhythmEndsAtMs !== null
              ? `${rhythmPhaseText} ${fmtCountdown(rhythmEndsAtMs - Date.now())}`
              : rhythmPhaseText;
            el('rhythmPill').textContent = text;
            el('switcherRhythmPill').textContent = text;
          }

          async function refreshRhythm() {
            try {
              const res = await fetch('./api/rhythm', { cache: 'no-store' });
              if (!res.ok) return;
              const data = await res.json();
              rhythmPhaseText = (isZH ? (data.phaseLabelZH || data.phaseLabelEN) : (data.phaseLabelEN || data.phaseLabelZH)) || T.rhythmIdle;
              if (data.endsAtISO8601) {
                const parsed = new Date(data.endsAtISO8601).getTime();
                rhythmEndsAtMs = Number.isNaN(parsed) ? null : parsed;
              } else if (Number.isFinite(data.remainingSeconds) && data.remainingSeconds > 0) {
                rhythmEndsAtMs = Date.now() + data.remainingSeconds * 1000;
              } else {
                rhythmEndsAtMs = null;
              }
              renderRhythmPills();
            } catch (_) {}
          }

          setInterval(() => {
            if (lockEndsAtMs !== null) {
              el('lockCountdown').textContent = fmtCountdown(lockEndsAtMs - Date.now());
            }
            if (rhythmEndsAtMs !== null) {
              renderRhythmPills();
            }
          }, 1000);

          setInterval(() => {
            if (document.visibilityState === 'visible') {
              refreshRhythm();
            }
          }, 5000);

          function clearReconnectTimer() {
            if (reconnectTimer !== null) {
              clearTimeout(reconnectTimer);
              reconnectTimer = null;
            }
          }

          function cancelReconnect() {
            clearReconnectTimer();
            reconnectAttempts = 0;
          }

          function enterLocked(data) {
            closeWS();
            el('switcherSheet').classList.remove('open');
            const safeData = data || {};
            lockEndsAtMs = safeData.endsAtISO8601 ? new Date(safeData.endsAtISO8601).getTime() : null;
            el('lockTitle').textContent = (isZH ? safeData.phaseLabelZH : safeData.phaseLabelEN) || T.lockTitle;
            el('lockCountdown').textContent = lockEndsAtMs ? fmtCountdown(lockEndsAtMs - Date.now()) : '--:--';
            show('lockScreen');
          }

          function showBanner(msg) {
            const b = el('viewerBanner');
            if (!msg) { b.style.display = 'none'; b.textContent = ''; return; }
            b.textContent = msg;
            b.style.display = 'block';
          }

          function closeDecoder() {
            decoderReady = false;
            if (decoder) {
              try { decoder.close(); } catch (_) {}
              decoder = null;
            }
          }

          function closeWS() {
            intentionalWSClose = true;
            cancelReconnect();
            phoneFitEnabled = false;
            updatePhoneFitBtn();
            cancelActiveGesture();
            if (heartbeatTimer !== null) {
              clearInterval(heartbeatTimer);
              heartbeatTimer = null;
            }
            closeDecoder();
            if (ws) {
              const closing = ws;
              ws = null;
              closing.onclose = null;
              try { closing.close(1000, 'client_close'); } catch (_) {}
            }
          }

          async function loadState() {
            try {
              const res = await fetch('./api/state', { cache: 'no-store' });
              const data = await res.json();
              if (data.locked) { enterLocked(data); return; }
              if (data.authenticated) {
                await loadWindows();
              } else {
                show('pairScreen');
                if (data.cooldownSeconds > 0) {
                  el('pairError').textContent = T.pairRate(data.cooldownSeconds);
                }
              }
            } catch (_) {
              show('pairScreen');
              el('pairError').textContent = T.networkError;
            }
          }

          function renderWindowItems(container, items, onPick) {
            container.textContent = '';
            items.forEach((w) => {
              const btn = document.createElement('button');
              btn.type = 'button';
              btn.className = 'win-item';
              const meta = document.createElement('div');
              meta.className = 'win-meta';
              const app = document.createElement('div');
              app.className = 'win-app';
              app.textContent = w.appName || 'App';
              const title = document.createElement('div');
              title.className = 'win-title';
              title.textContent = `${w.title || ''} (${w.width}×${w.height})`;
              meta.appendChild(app);
              meta.appendChild(title);
              btn.appendChild(meta);
              if (w.windowID === activeWindowID) {
                const badge = document.createElement('span');
                badge.className = 'pill ok';
                badge.textContent = T.active;
                btn.appendChild(badge);
              } else if (w.isFrontmost) {
                const badge = document.createElement('span');
                badge.className = 'pill ok';
                badge.textContent = T.front;
                btn.appendChild(badge);
              }
              btn.addEventListener('click', () => onPick(w));
              container.appendChild(btn);
            });
          }

          async function loadWindows() {
            try {
              const res = await fetch('./api/windows', { cache: 'no-store' });
              if (res.status === 403) { enterLocked(await res.json()); return; }
              if (res.status === 401) { closeWS(); show('pairScreen'); return; }
              const data = await res.json();
              isInteractive = !!data.interactive;
              const items = Array.isArray(data.windows) ? data.windows : [];
              el('emptyMsg').style.display = items.length === 0 ? 'block' : 'none';
              renderWindowItems(el('windowList'), items, (w) => openWindow(w));
              show('pickerScreen');
            } catch (_) {
              showBanner(T.networkError);
            }
          }

          async function openSwitcherSheet() {
            refreshRhythm();
            try {
              const res = await fetch('./api/windows', { cache: 'no-store' });
              if (res.status === 403) { enterLocked(await res.json()); return; }
              if (res.status === 401) { el('switcherSheet').classList.remove('open'); closeWS(); show('pairScreen'); return; }
              const data = await res.json();
              const items = Array.isArray(data.windows) ? data.windows : [];
              renderWindowItems(el('switcherList'), items, (w) => {
                cancelActiveGesture();
                el('switcherSheet').classList.remove('open');
                activeWindowID = w.windowID;
                phoneFitEnabled = false;
                updatePhoneFitBtn();
                naturalW = Math.max(1, w.width || naturalW);
                naturalH = Math.max(1, w.height || naturalH);
                el('windowSwitchBtn').textContent = w.appName || 'Window';
                resetZoom();
                layoutCanvas();
                showBanner(T.connecting);
                if (ws && ws.readyState === WebSocket.OPEN) {
                  sendJSON({ type: 'selectWindow', windowID: activeWindowID });
                } else {
                  openWindow(w);
                }
              });
              el('switcherSheet').classList.add('open');
            } catch (_) {
              showBanner(T.networkError);
            }
          }

          function wsURL() {
            const url = new URL('./ws', window.location.href);
            url.protocol = window.location.protocol === 'https:' ? 'wss:' : 'ws:';
            return url.toString();
          }

          function base64ToBytes(b64) {
            const bin = atob(b64);
            const arr = new Uint8Array(bin.length);
            for (let i = 0; i < bin.length; i++) arr[i] = bin.charCodeAt(i);
            return arr;
          }

          function drawFrameToCanvas(source, width, height) {
            const canvas = el('videoCanvas');
            if (canvas.width !== width || canvas.height !== height) {
              canvas.width = width;
              canvas.height = height;
            }
            if (width > 0 && height > 0 && (naturalW !== width || naturalH !== height)) {
              naturalW = width;
              naturalH = height;
              layoutCanvas();
            }
            const ctx = canvas.getContext('2d');
            if (ctx) ctx.drawImage(source, 0, 0, width, height);
          }

          function switchToJPEGMode() {
            useJPEG = true;
            closeDecoder();
            updateModePill();
            sendJSON({ type: 'setMode', mode: 'jpeg' });
          }

          function configureDecoder(msg) {
            if (useJPEG || typeof VideoDecoder === 'undefined') {
              switchToJPEGMode();
              return;
            }
            closeDecoder();
            try {
              decoder = new VideoDecoder({
                output: (frame) => {
                  try { drawFrameToCanvas(frame, frame.displayWidth, frame.displayHeight); }
                  finally { frame.close(); }
                },
                error: () => { switchToJPEGMode(); }
              });
              decoder.configure({
                codec: msg.codec,
                description: base64ToBytes(msg.avcCBase64),
                hardwareAcceleration: 'prefer-hardware',
                optimizeForLatency: true
              });
              decoderReady = true;
              updateModePill();
            } catch (_) {
              switchToJPEGMode();
            }
          }

          function scheduleReconnect() {
            clearReconnectTimer();
            if (intentionalWSClose || activeWindowID === null || !document.getElementById('viewerScreen').classList.contains('active')) {
              return;
            }
            if (reconnectAttempts >= maxReconnectAttempts) {
              showBanner(T.disconnected);
              return;
            }
            showBanner(T.reconnecting);
            if (document.visibilityState !== 'visible') {
              return;
            }
            const delayMs = Math.min(15000, 1000 * Math.pow(2, reconnectAttempts));
            reconnectAttempts += 1;
            reconnectTimer = setTimeout(() => {
              reconnectTimer = null;
              if (!intentionalWSClose
                  && document.visibilityState === 'visible'
                  && activeWindowID !== null
                  && document.getElementById('viewerScreen').classList.contains('active')) {
                connectViewerWS();
              }
            }, delayMs);
          }

          function connectViewerWS() {
            clearReconnectTimer();
            if (heartbeatTimer !== null) {
              clearInterval(heartbeatTimer);
              heartbeatTimer = null;
            }
            closeDecoder();
            if (ws) {
              const prev = ws;
              ws = null;
              prev.onclose = null;
              try { prev.close(1000, 'reconnect'); } catch (_) {}
            }
            intentionalWSClose = false;
            const sock = new WebSocket(wsURL());
            sock.binaryType = 'arraybuffer';
            ws = sock;
            sock.onopen = () => {
              if (ws !== sock) return;
              reconnectAttempts = 0;
              clearReconnectTimer();
              if (useJPEG) sendJSON({ type: 'setMode', mode: 'jpeg' });
              if (activeWindowID !== null) {
                sendJSON({ type: 'selectWindow', windowID: activeWindowID });
              }
              heartbeatTimer = setInterval(() => {
                if (document.visibilityState === 'visible') {
                  sendJSON({ type: 'ping', ts: Date.now() });
                }
              }, 25000);
            };
            sock.onmessage = async (ev) => {
              if (ws !== sock) return;
              if (typeof ev.data === 'string') {
                let msg;
                try { msg = JSON.parse(ev.data); } catch (_) { return; }
                if (msg.type === 'codecConfig') {
                  if (msg.width > 0 && msg.height > 0) {
                    naturalW = msg.width;
                    naturalH = msg.height;
                    layoutCanvas();
                  }
                  configureDecoder(msg);
                } else if (msg.type === 'windowMeta') {
                  isInteractive = !!msg.interactive;
                  if (!isInteractive) phoneFitEnabled = false;
                  if (msg.appName) el('windowSwitchBtn').textContent = msg.appName;
                  if (msg.width > 0 && msg.height > 0) {
                    naturalW = msg.width;
                    naturalH = msg.height;
                  }
                  applyControlsVisibility();
                } else if (msg.type === 'phoneFit') {
                  phoneFitEnabled = !!msg.enabled;
                  if (msg.width > 0 && msg.height > 0) {
                    naturalW = msg.width;
                    naturalH = msg.height;
                    layoutCanvas();
                  }
                  updatePhoneFitBtn();
                } else if (msg.type === 'status') {
                  if (msg.qualityTier) {
                    qualityTier = msg.qualityTier;
                    updateModePill();
                  }
                  if (msg.state === 'streaming') showBanner('');
                  else if (msg.state === 'ready') showBanner('');
                  else if (msg.state === 'windowClosed') { phoneFitEnabled = false; updatePhoneFitBtn(); showBanner(T.windowClosed); }
                  else if (msg.state === 'permissionMissing') showBanner(T.permMissing);
                  else if (msg.state === 'paused') { phoneFitEnabled = false; updatePhoneFitBtn(); showBanner(T.paused(msg.reason || '')); }
                  else if (msg.state === 'curfewLocked') enterLocked(msg);
                }
                return;
              }
              const buf = new Uint8Array(ev.data);
              if (buf.length <= 12) return;
              const type = buf[0];
              const dv = new DataView(buf.buffer, buf.byteOffset, buf.byteLength);
              const tsUs = Number(dv.getBigUint64(4, false));
              const payload = buf.subarray(12);
              if (type === 0x03) {
                try {
                  const blob = new Blob([payload], { type: 'image/jpeg' });
                  const bmp = await createImageBitmap(blob);
                  try { drawFrameToCanvas(bmp, bmp.width, bmp.height); }
                  finally { bmp.close(); }
                  updateModePill();
                  showBanner('');
                } catch (_) {}
              } else if ((type === 0x01 || type === 0x02) && decoderReady && decoder) {
                try {
                  decoder.decode(new EncodedVideoChunk({
                    type: type === 0x01 ? 'key' : 'delta',
                    timestamp: tsUs,
                    data: payload
                  }));
                  showBanner('');
                } catch (_) {
                  sendJSON({ type: 'requestKeyframe' });
                }
              }
            };
            sock.onclose = (ev) => {
              if (ws !== null && ws !== sock) return;
              if (ws === sock) ws = null;
              if (heartbeatTimer !== null) {
                clearInterval(heartbeatTimer);
                heartbeatTimer = null;
              }
              cancelActiveGesture();
              closeDecoder();
              phoneFitEnabled = false;
              updatePhoneFitBtn();
              if (ev.code === 4401 || ev.code === 4403 || ev.code === 4409) {
                intentionalWSClose = true;
                cancelReconnect();
                if (ev.code === 4403) { loadState(); return; }
                if (ev.code === 4401) { show('pairScreen'); return; }
                showBanner(T.replaced);
                return;
              }
              if (intentionalWSClose) return;
              scheduleReconnect();
            };
          }

          function openWindow(w) {
            closeWS();
            activeWindowID = w.windowID;
            naturalW = Math.max(1, w.width || 16);
            naturalH = Math.max(1, w.height || 10);
            qualityTier = 'high';
            phoneFitEnabled = false;
            cursorNX = 0.5;
            cursorNY = 0.5;
            lastTrackpadTapAt = 0;
            el('windowSwitchBtn').textContent = w.appName || 'Window';
            resetZoom();
            applyControlsVisibility();
            showBanner(T.connecting);
            show('viewerScreen');
            connectViewerWS();
          }

          // Touch / Drag / Long-Press / Scroll / Pinch-Zoom gestures
          const stage = el('stage');
          let gState = null;
          let longPressTimer = null;
          let lastTapAt = 0;
          let lastTapX = 0;
          let lastTapY = 0;
          let lastMoveSentAt = 0;

          function clearLongPress() {
            if (longPressTimer !== null) {
              clearTimeout(longPressTimer);
              longPressTimer = null;
            }
          }

          function cancelActiveGesture() {
            clearLongPress();
            lastTrackpadTapAt = 0;
            if (gState && gState.dragging) {
              const rx = pointerMode === 'trackpad' ? cursorNX : gState.lastNX;
              const ry = pointerMode === 'trackpad' ? cursorNY : gState.lastNY;
              sendJSON({ type: 'pointerUp', nx: rx, ny: ry, button: 'left', clickCount: 1 });
            }
            gState = null;
          }

          function advanceTrackpad(dx, dy) {
            const cw = Math.max(1, baseW * viewScale);
            const ch = Math.max(1, baseH * viewScale);
            cursorNX = clamp01(cursorNX + (dx * trackpadGain) / cw);
            cursorNY = clamp01(cursorNY + (dy * trackpadGain) / ch);
            updateVirtualCursor();
          }

          function touchDist(a, b) {
            return Math.hypot(b.clientX - a.clientX, b.clientY - a.clientY);
          }

          stage.addEventListener('touchstart', (ev) => {
            if (ev.target.id === 'viewerBanner') return;
            ev.preventDefault();
            clearLongPress();
            if (ev.touches.length === 2) {
              if (gState && gState.dragging) {
                const rx = pointerMode === 'trackpad' ? cursorNX : gState.lastNX;
                const ry = pointerMode === 'trackpad' ? cursorNY : gState.lastNY;
                sendJSON({ type: 'pointerUp', nx: rx, ny: ry, button: 'left', clickCount: 1 });
              }
              const a = ev.touches[0];
              const b = ev.touches[1];
              gState = {
                mode: 'two',
                startAt: Date.now(),
                startDist: Math.max(1, touchDist(a, b)),
                startScale: viewScale,
                startMidX: (a.clientX + b.clientX) / 2,
                startMidY: (a.clientY + b.clientY) / 2,
                startTX: viewTX,
                startTY: viewTY,
                lastMidX: (a.clientX + b.clientX) / 2,
                lastMidY: (a.clientY + b.clientY) / 2,
                scrolledOrZoomed: false
              };
              return;
            }
            if (ev.touches.length === 1) {
              const t = ev.touches[0];
              const nowMs = Date.now();
              const pt = normalizedCanvasPoint(t.clientX, t.clientY);
              gState = {
                mode: 'one',
                startAt: nowMs,
                startX: t.clientX,
                startY: t.clientY,
                lastX: t.clientX,
                lastY: t.clientY,
                movedMax: 0,
                lastNX: pt ? pt.nx : cursorNX,
                lastNY: pt ? pt.ny : cursorNY,
                dragging: false,
                trackpadMoved: false,
                trackpadMovePending: false,
                longPressed: false,
                doubleTapHold: (pointerMode === 'trackpad' && (nowMs - lastTrackpadTapAt <= 320))
              };
              if (isInteractive && pointerMode === 'trackpad') {
                longPressTimer = setTimeout(() => {
                  if (!gState || gState.mode !== 'one' || gState.dragging || gState.movedMax >= 10) return;
                  gState.longPressed = true;
                  sendJSON({ type: 'pointerDown', nx: cursorNX, ny: cursorNY, button: 'right', clickCount: 1 });
                  sendJSON({ type: 'pointerUp', nx: cursorNX, ny: cursorNY, button: 'right', clickCount: 1 });
                }, 480);
              } else if (isInteractive && pointerMode === 'touch' && pt) {
                longPressTimer = setTimeout(() => {
                  if (!gState || gState.mode !== 'one' || gState.dragging) return;
                  gState.longPressed = true;
                  sendJSON({ type: 'pointerDown', nx: pt.nx, ny: pt.ny, button: 'right', clickCount: 1 });
                  sendJSON({ type: 'pointerUp', nx: pt.nx, ny: pt.ny, button: 'right', clickCount: 1 });
                }, 480);
              }
            }
          }, { passive: false });

          stage.addEventListener('touchmove', (ev) => {
            if (!gState) return;
            ev.preventDefault();
            if (ev.touches.length === 2 && gState.mode === 'two') {
              const a = ev.touches[0];
              const b = ev.touches[1];
              const dist = Math.max(1, touchDist(a, b));
              const midX = (a.clientX + b.clientX) / 2;
              const midY = (a.clientY + b.clientY) / 2;
              const scaleDelta = Math.abs(dist / gState.startDist - 1.0);
              const midShift = Math.hypot(midX - gState.startMidX, midY - gState.startMidY);
              if (scaleDelta > 0.06 || (pointerMode !== 'trackpad' && viewScale > 1.05) || !isInteractive) {
                gState.scrolledOrZoomed = true;
                const nextScale = Math.max(1.0, Math.min(4.0, gState.startScale * (dist / gState.startDist)));
                const ratio = nextScale / gState.startScale;
                const sRect = stage.getBoundingClientRect();
                const anchorX = gState.startMidX - sRect.left - baseLeft;
                const anchorY = gState.startMidY - sRect.top - baseTop;
                viewScale = nextScale;
                viewTX = anchorX - (anchorX - gState.startTX) * ratio + (midX - gState.startMidX);
                viewTY = anchorY - (anchorY - gState.startTY) * ratio + (midY - gState.startMidY);
                applyCanvasTransform();
              } else if (isInteractive && midShift >= 6) {
                gState.scrolledOrZoomed = true;
                const anchor = pointerMode === 'trackpad'
                  ? { nx: cursorNX, ny: cursorNY }
                  : normalizedCanvasPoint(midX, midY);
                if (anchor) {
                  const dx = Math.round((midX - gState.lastMidX) * 2.2);
                  const dy = Math.round((midY - gState.lastMidY) * 2.2);
                  if (dx !== 0 || dy !== 0) {
                    sendJSON({ type: 'scroll', nx: anchor.nx, ny: anchor.ny, dx, dy });
                  }
                }
              }
              gState.lastMidX = midX;
              gState.lastMidY = midY;
              return;
            }
            if (ev.touches.length === 1 && gState.mode === 'one') {
              const t = ev.touches[0];
              const moved = Math.hypot(t.clientX - gState.startX, t.clientY - gState.startY);
              if (moved > gState.movedMax) gState.movedMax = moved;
              if (moved >= 10) clearLongPress();
              const dxStep = t.clientX - gState.lastX;
              const dyStep = t.clientY - gState.lastY;

              if (pointerMode === 'trackpad' && isInteractive) {
                if (!gState.longPressed && (moved >= 3 || gState.dragging)) {
                  if (gState.doubleTapHold && !gState.dragging && moved >= 6) {
                    gState.dragging = true;
                    lastTrackpadTapAt = 0;
                    sendJSON({ type: 'pointerDown', nx: cursorNX, ny: cursorNY, button: 'left', clickCount: 1 });
                  }
                  advanceTrackpad(dxStep, dyStep);
                  gState.trackpadMoved = true;
                  const nowMs = Date.now();
                  if (nowMs - lastMoveSentAt >= 16) {
                    lastMoveSentAt = nowMs;
                    gState.trackpadMovePending = false;
                    sendJSON({ type: 'pointerMove', nx: cursorNX, ny: cursorNY });
                  } else {
                    gState.trackpadMovePending = true;
                  }
                }
              } else {
                const pt = normalizedCanvasPoint(t.clientX, t.clientY);
                if (pt) { gState.lastNX = pt.nx; gState.lastNY = pt.ny; }
                if (pointerMode === 'scroll' && isInteractive && pt) {
                  const dx = Math.round(dxStep * 2.2);
                  const dy = Math.round(dyStep * 2.2);
                  if (dx !== 0 || dy !== 0) {
                    sendJSON({ type: 'scroll', nx: pt.nx, ny: pt.ny, dx, dy });
                  }
                } else if (pointerMode === 'touch' && isInteractive && !gState.longPressed && moved >= 10 && pt) {
                  if (!gState.dragging) {
                    gState.dragging = true;
                    const sp = normalizedCanvasPoint(gState.startX, gState.startY) || pt;
                    sendJSON({ type: 'pointerDown', nx: sp.nx, ny: sp.ny, button: 'left', clickCount: 1 });
                  }
                  const nowMs = Date.now();
                  if (nowMs - lastMoveSentAt >= 16) {
                    lastMoveSentAt = nowMs;
                    sendJSON({ type: 'pointerMove', nx: pt.nx, ny: pt.ny });
                  }
                } else if (!isInteractive && viewScale > 1.05) {
                  viewTX += dxStep;
                  viewTY += dyStep;
                  applyCanvasTransform();
                }
              }
              gState.lastX = t.clientX;
              gState.lastY = t.clientY;
            }
          }, { passive: false });

          stage.addEventListener('touchend', (ev) => {
            clearLongPress();
            if (!gState) return;
            const nowMs = Date.now();
            if (gState.mode === 'two' && ev.touches.length === 0 && isInteractive && pointerMode === 'trackpad') {
              if (!gState.scrolledOrZoomed && (nowMs - gState.startAt) < 300) {
                sendJSON({ type: 'pointerDown', nx: cursorNX, ny: cursorNY, button: 'right', clickCount: 1 });
                sendJSON({ type: 'pointerUp', nx: cursorNX, ny: cursorNY, button: 'right', clickCount: 1 });
              }
              gState = null;
              return;
            }
            if (gState.mode === 'one' && ev.touches.length === 0 && isInteractive && !gState.longPressed) {
              if (pointerMode === 'trackpad') {
                if (gState.dragging) {
                  if (gState.trackpadMovePending) {
                    lastMoveSentAt = nowMs;
                    gState.trackpadMovePending = false;
                    sendJSON({ type: 'pointerMove', nx: cursorNX, ny: cursorNY });
                  }
                  sendJSON({ type: 'pointerUp', nx: cursorNX, ny: cursorNY, button: 'left', clickCount: 1 });
                } else if (gState.movedMax < 10 && (nowMs - gState.startAt) < 280) {
                  const isDouble = (nowMs - lastTrackpadTapAt <= 320);
                  const clicks = isDouble ? 2 : 1;
                  lastTrackpadTapAt = isDouble ? 0 : nowMs;
                  sendJSON({ type: 'pointerDown', nx: cursorNX, ny: cursorNY, button: 'left', clickCount: clicks });
                  sendJSON({ type: 'pointerUp', nx: cursorNX, ny: cursorNY, button: 'left', clickCount: clicks });
                } else if (gState.trackpadMoved && !gState.dragging) {
                  if (gState.trackpadMovePending) {
                    lastMoveSentAt = nowMs;
                    gState.trackpadMovePending = false;
                    sendJSON({ type: 'pointerMove', nx: cursorNX, ny: cursorNY });
                  }
                }
              } else if (pointerMode === 'touch') {
                if (gState.dragging) {
                  sendJSON({ type: 'pointerUp', nx: gState.lastNX, ny: gState.lastNY, button: 'left', clickCount: 1 });
                } else if (gState.movedMax < 10) {
                  const isDouble = (nowMs - lastTapAt <= 320) && (Math.hypot(gState.lastX - lastTapX, gState.lastY - lastTapY) <= 24);
                  const clicks = isDouble ? 2 : 1;
                  lastTapAt = isDouble ? 0 : nowMs;
                  lastTapX = gState.lastX;
                  lastTapY = gState.lastY;
                  sendJSON({ type: 'pointerDown', nx: gState.lastNX, ny: gState.lastNY, button: 'left', clickCount: clicks });
                  sendJSON({ type: 'pointerUp', nx: gState.lastNX, ny: gState.lastNY, button: 'left', clickCount: clicks });
                }
              }
            }
            if (ev.touches.length === 0) gState = null;
          }, { passive: false });

          stage.addEventListener('touchcancel', () => {
            cancelActiveGesture();
          }, { passive: true });

          // Desktop fallback mouse click for browser preview
          el('videoCanvas').addEventListener('click', (ev) => {
            if (!isInteractive || pointerMode !== 'touch' || 'ontouchstart' in window) return;
            const pt = normalizedCanvasPoint(ev.clientX, ev.clientY);
            if (!pt) return;
            sendJSON({ type: 'pointerDown', nx: pt.nx, ny: pt.ny, button: 'left', clickCount: 1 });
            sendJSON({ type: 'pointerUp', nx: pt.nx, ny: pt.ny, button: 'left', clickCount: 1 });
          });

          // IME-safe text input dock
          const textInput = el('textInput');
          textInput.addEventListener('compositionstart', () => { isComposing = true; });
          textInput.addEventListener('compositionend', () => { isComposing = false; });
          el('inputDock').addEventListener('submit', (ev) => {
            ev.preventDefault();
            if (!isInteractive || isComposing) return;
            const value = textInput.value;
            if (!value) return;
            if (utf8Encoder.encode(value).length > 4096) return;
            const payload = { type: 'text', value };
            if (utf8Encoder.encode(JSON.stringify(payload)).length > 8192) return;
            if (sendJSON(payload)) {
              textInput.value = '';
            } else {
              showBanner(T.disconnected);
            }
          });

          // Utility key strip: 3-mode pointer toggle (Touch -> Trackpad -> Scroll) & image push
          el('scrollModeBtn').addEventListener('click', () => {
            cancelActiveGesture();
            pointerMode = pointerMode === 'touch' ? 'trackpad' : (pointerMode === 'trackpad' ? 'scroll' : 'touch');
            const label = pointerMode === 'trackpad' ? T.modeTrackpad : (pointerMode === 'scroll' ? T.modeScroll : T.modeTouch);
            el('scrollModeBtn').textContent = label;
            el('scrollModeBtn').classList.toggle('active-toggle', pointerMode !== 'touch');
            updateVirtualCursor();
          });

          async function loadImageSource(file) {
            if (typeof createImageBitmap === 'function') {
              const bmp = await createImageBitmap(file);
              return { source: bmp, width: bmp.width, height: bmp.height, close: () => bmp.close() };
            }
            const objURL = URL.createObjectURL(file);
            try {
              const img = await new Promise((resolve, reject) => {
                const tag = new Image();
                tag.onload = () => resolve(tag);
                tag.onerror = () => reject(new Error('decode'));
                tag.src = objURL;
              });
              return {
                source: img,
                width: img.naturalWidth || img.width,
                height: img.naturalHeight || img.height,
                close: () => URL.revokeObjectURL(objURL)
              };
            } catch (err) {
              URL.revokeObjectURL(objURL);
              throw err;
            }
          }

          async function downscaleImageToBase64(file) {
            const maxEdge = 1600;
            const maxB64 = 1500000;
            const decoded = await loadImageSource(file);
            const srcW = Math.max(1, decoded.width);
            const srcH = Math.max(1, decoded.height);
            const strip = (url) => {
              const idx = url.indexOf(',');
              return idx >= 0 ? url.slice(idx + 1) : url;
            };
            try {
              for (const edgeCap of [maxEdge, 1120]) {
                const scale = Math.min(1, edgeCap / Math.max(srcW, srcH));
                const outW = Math.max(1, Math.round(srcW * scale));
                const outH = Math.max(1, Math.round(srcH * scale));
                const off = document.createElement('canvas');
                off.width = outW;
                off.height = outH;
                const ctx = off.getContext('2d');
                if (ctx) ctx.drawImage(decoded.source, 0, 0, outW, outH);
                if (edgeCap === maxEdge && file.type === 'image/png' && outW * outH <= 900000) {
                  const pngB64 = strip(off.toDataURL('image/png'));
                  if (pngB64.length <= maxB64) return pngB64;
                }
                for (const q of [0.84, 0.65]) {
                  const jpgB64 = strip(off.toDataURL('image/jpeg', q));
                  if (jpgB64.length <= maxB64) return jpgB64;
                }
              }
              return null;
            } finally {
              decoded.close();
            }
          }

          el('sendImageBtn').addEventListener('click', () => {
            if (!isInteractive) return;
            el('imageUploadInput').click();
          });

          el('imageUploadInput').addEventListener('change', async () => {
            const input = el('imageUploadInput');
            const file = input.files && input.files[0];
            input.value = '';
            if (!file || !isInteractive) return;
            showBanner(T.imageUploading);
            try {
              const imageBase64 = await downscaleImageToBase64(file);
              if (!imageBase64) { showBanner(T.imageFailed); return; }
              const res = await fetch('./api/clipboard-image', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ imageBase64 })
              });
              const data = await res.json().catch(() => ({}));
              if (res.status === 403 && data.locked) { enterLocked(data); return; }
              if (res.status === 401) { closeWS(); show('pairScreen'); return; }
              if (!res.ok) { showBanner(T.imageFailed); return; }
              showBanner(T.imageSent);
              setTimeout(() => {
                if (el('viewerBanner').textContent === T.imageSent) showBanner('');
              }, 1800);
            } catch (_) {
              showBanner(T.imageFailed);
            }
          });

          el('phoneFitBtn').addEventListener('click', () => {
            if (!isInteractive) return;
            const nextEnabled = !phoneFitEnabled;
            if (sendJSON({ type: 'togglePhoneFit', enabled: nextEnabled })) {
              phoneFitEnabled = nextEnabled;
              updatePhoneFitBtn();
            } else {
              showBanner(T.disconnected);
            }
          });

          document.querySelectorAll('.key-btn').forEach((btn) => {
            btn.addEventListener('click', () => {
              if (!isInteractive) return;
              const name = btn.getAttribute('data-key');
              if (name) sendJSON({ type: 'key', name });
            });
          });

          el('pairForm').addEventListener('submit', async (ev) => {
            ev.preventDefault();
            el('pairError').textContent = '';
            const pin = el('pinInput').value.trim();
            try {
              const res = await fetch('./api/pair', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ pin })
              });
              const data = await res.json().catch(() => ({}));
              if (res.status === 403) { enterLocked(data); return; }
              if (res.status === 429) { el('pairError').textContent = T.pairRate(data.retryAfterSeconds || 30); return; }
              if (!res.ok) { el('pairError').textContent = T.pairInvalid; return; }
              el('pinInput').value = '';
              await loadWindows();
            } catch (_) {
              el('pairError').textContent = T.networkError;
            }
          });

          el('refreshBtn').addEventListener('click', () => loadWindows());
          el('logoutBtn').addEventListener('click', async () => {
            closeWS();
            try { await fetch('./api/logout', { method: 'POST' }); } catch (_) {}
            show('pairScreen');
          });
          el('backBtn').addEventListener('click', () => {
            closeWS();
            loadWindows();
          });
          el('windowSwitchBtn').addEventListener('click', () => openSwitcherSheet());
          el('switcherCloseBtn').addEventListener('click', () => el('switcherSheet').classList.remove('open'));
          el('switcherSheet').addEventListener('click', (ev) => {
            if (ev.target === el('switcherSheet')) el('switcherSheet').classList.remove('open');
          });
          el('zoomResetBtn').addEventListener('click', () => resetZoom());
          document.addEventListener('visibilitychange', () => {
            if (document.visibilityState === 'visible') {
              refreshRhythm();
              if (el('viewerScreen').classList.contains('active')
                  && activeWindowID !== null
                  && !intentionalWSClose
                  && (!ws || ws.readyState === WebSocket.CLOSED)
                  && reconnectTimer === null
                  && reconnectAttempts < maxReconnectAttempts) {
                scheduleReconnect();
              }
            }
          });
          window.addEventListener('pagehide', () => closeWS());
          refreshRhythm();
          loadState();
        })();
      </script>
    </body>
    </html>
    """
}

// MARK: - Web Server Protocol & Adapters

public struct RemoteWindowWebServerCallbacks: Sendable {
    public let curfewState: @Sendable () -> RemoteCurfewLockState
    public let cooldownSeconds: @Sendable () -> Int
    public let verifySessionCookie: @Sendable (String?) -> Bool
    public let pairWithPIN: @Sendable (String) -> RemoteWindowAuthOutcome
    public let logout: @Sendable () -> Void
    public let listEligibleWindows: @Sendable () -> (windows: [EligibleWindowDescriptor], interactive: Bool)
    public let onClientConnected: @Sendable () -> Void
    public let onClientDisconnected: @Sendable () -> Void
    public let onClientTextMessage: @Sendable (String) -> Void
    public let onVideoBackpressure: (@Sendable (Int) -> Void)?
    public let rhythmSnapshot: @Sendable () -> PhoneStatusSnapshot
    public let onPushClipboardImage: @Sendable (Data) -> RemoteClipboardImagePushOutcome

    public init(
        curfewState: @escaping @Sendable () -> RemoteCurfewLockState,
        cooldownSeconds: @escaping @Sendable () -> Int,
        verifySessionCookie: @escaping @Sendable (String?) -> Bool,
        pairWithPIN: @escaping @Sendable (String) -> RemoteWindowAuthOutcome,
        logout: @escaping @Sendable () -> Void,
        listEligibleWindows: @escaping @Sendable () -> (windows: [EligibleWindowDescriptor], interactive: Bool),
        onClientConnected: @escaping @Sendable () -> Void,
        onClientDisconnected: @escaping @Sendable () -> Void,
        onClientTextMessage: @escaping @Sendable (String) -> Void,
        onVideoBackpressure: (@Sendable (Int) -> Void)? = nil,
        rhythmSnapshot: @escaping @Sendable () -> PhoneStatusSnapshot = { .idle },
        onPushClipboardImage: @escaping @Sendable (Data) -> RemoteClipboardImagePushOutcome = { _ in .forbidden(reason: "unimplemented") }
    ) {
        self.curfewState = curfewState
        self.cooldownSeconds = cooldownSeconds
        self.verifySessionCookie = verifySessionCookie
        self.pairWithPIN = pairWithPIN
        self.logout = logout
        self.listEligibleWindows = listEligibleWindows
        self.onClientConnected = onClientConnected
        self.onClientDisconnected = onClientDisconnected
        self.onClientTextMessage = onClientTextMessage
        self.onVideoBackpressure = onVideoBackpressure
        self.rhythmSnapshot = rhythmSnapshot
        self.onPushClipboardImage = onPushClipboardImage
    }
}

public enum RemoteWindowServerState: Sendable, Equatable {
    case stopped
    case running(port: UInt16, localURL: URL, privateURL: URL?, warning: String?)
    case failed(String)
}

public protocol RemoteWindowWebServing: AnyObject, Sendable {
    var currentState: RemoteWindowServerState { get }
    func start(
        preferredPort: UInt16,
        registerWithDevgate: Bool,
        serviceName: String,
        callbacks: RemoteWindowWebServerCallbacks
    ) async -> RemoteWindowServerState
    func stop() async
    func sendTextMessage(_ json: String)
    func sendBinaryFrame(_ frame: RemoteBinaryFrame)
    func closeActiveClient(code: UInt16, reason: String)
}

public final class NoOpRemoteWindowWebServer: RemoteWindowWebServing, @unchecked Sendable {
    private struct State: Sendable {
        var serverState: RemoteWindowServerState = .stopped
        var startCount: Int = 0
        var stopCount: Int = 0
        var lastCloseCode: UInt16?
        var lastCloseReason: String?
        var sentTextMessages: [String] = []
        var sentBinaryFrames: [RemoteBinaryFrame] = []
        var callbacks: RemoteWindowWebServerCallbacks?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var currentState: RemoteWindowServerState { lock.withLock { $0.serverState } }
    public var startCount: Int { lock.withLock { $0.startCount } }
    public var stopCount: Int { lock.withLock { $0.stopCount } }
    public var lastCloseCode: UInt16? { lock.withLock { $0.lastCloseCode } }
    public var sentTextMessages: [String] { lock.withLock { $0.sentTextMessages } }
    public var sentBinaryFrames: [RemoteBinaryFrame] { lock.withLock { $0.sentBinaryFrames } }

    public func simulateClientConnected() {
        let cb = lock.withLock { $0.callbacks }
        cb?.onClientConnected()
    }

    public func simulateClientDisconnected() {
        let cb = lock.withLock { $0.callbacks }
        cb?.onClientDisconnected()
    }

    public func simulateVideoBackpressure(droppedFrames: Int) {
        let cb = lock.withLock { $0.callbacks }
        cb?.onVideoBackpressure?(droppedFrames)
    }

    public func start(
        preferredPort: UInt16,
        registerWithDevgate: Bool,
        serviceName: String,
        callbacks: RemoteWindowWebServerCallbacks
    ) async -> RemoteWindowServerState {
        let port = min(max(RemoteWindowControlConfigRecord.minPort, preferredPort), RemoteWindowControlConfigRecord.maxPort)
        let safeName = RemoteWindowControlConfigRecord.sanitizeServiceName(serviceName)
        let localURL = URL(string: "http://127.0.0.1:\(port)/")!
        let privateURL = registerWithDevgate
            ? URL(string: "https://macbook-pro.tail8fc667.ts.net/svc/\(safeName)/")
            : nil
        let running = RemoteWindowServerState.running(
            port: port,
            localURL: localURL,
            privateURL: privateURL,
            warning: nil
        )
        lock.withLock { s in
            s.serverState = running
            s.startCount += 1
            s.callbacks = callbacks
        }
        return running
    }

    public func stop() async {
        lock.withLock { s in
            s.serverState = .stopped
            s.stopCount += 1
            s.callbacks = nil
        }
    }

    public func sendTextMessage(_ json: String) {
        lock.withLock { $0.sentTextMessages.append(json) }
    }

    public func sendBinaryFrame(_ frame: RemoteBinaryFrame) {
        lock.withLock { $0.sentBinaryFrames.append(frame) }
    }

    public func closeActiveClient(code: UInt16, reason: String) {
        lock.withLock { s in
            s.lastCloseCode = code
            s.lastCloseReason = reason
        }
        simulateClientDisconnected()
    }
}

// MARK: - Live Loopback NWListener + RFC 6455 WebSocket Server

private struct LiveRemoteHandles: @unchecked Sendable {
    var listener: NWListener?
    var httpConnections: [ObjectIdentifier: NWConnection] = [:]
    var activeWS: NWConnection?
    var activeWSID: ObjectIdentifier?
    var isVideoSendInFlight: Bool = false
    var pendingVideoFrame: RemoteBinaryFrame?
    var droppedVideoFrameCount: Int = 0
}

public final class LiveRemoteWindowWebServer: RemoteWindowWebServing, @unchecked Sendable {
    private struct MetaState: Sendable {
        var serverState: RemoteWindowServerState = .stopped
        var registeredServiceName: String?
        var callbacks: RemoteWindowWebServerCallbacks?
    }

    private let queue = DispatchQueue(label: "com.openstage.remote-window.server", qos: .userInteractive)
    private let registrar: any DevgateRouteRegistering
    private let meta = OSAllocatedUnfairLock(initialState: MetaState())
    private let handlesLock = OSAllocatedUnfairLock(initialState: LiveRemoteHandles())

    public init(registrar: any DevgateRouteRegistering = LiveDevgateRouteRegistrar()) {
        self.registrar = registrar
    }

    deinit {
        let (listener, httpConns, wsConn) = handlesLock.withLock { s -> (NWListener?, [NWConnection], NWConnection?) in
            let l = s.listener
            let c = Array(s.httpConnections.values)
            let w = s.activeWS
            s.listener = nil
            s.httpConnections.removeAll()
            s.activeWS = nil
            s.activeWSID = nil
            s.pendingVideoFrame = nil
            s.isVideoSendInFlight = false
            return (l, c, w)
        }
        listener?.cancel()
        httpConns.forEach { $0.cancel() }
        wsConn?.cancel()
    }

    public var currentState: RemoteWindowServerState {
        meta.withLock { $0.serverState }
    }

    public func cancelHandlesImmediately() {
        let (listener, httpConns, wsConn) = handlesLock.withLock { s -> (NWListener?, [NWConnection], NWConnection?) in
            let l = s.listener
            let c = Array(s.httpConnections.values)
            let w = s.activeWS
            s.listener = nil
            s.httpConnections.removeAll()
            s.activeWS = nil
            s.activeWSID = nil
            s.pendingVideoFrame = nil
            s.isVideoSendInFlight = false
            return (l, c, w)
        }
        listener?.cancel()
        httpConns.forEach { $0.cancel() }
        wsConn?.cancel()
    }

    public func start(
        preferredPort: UInt16,
        registerWithDevgate: Bool,
        serviceName: String,
        callbacks: RemoteWindowWebServerCallbacks
    ) async -> RemoteWindowServerState {
        await stop()

        meta.withLock { $0.callbacks = callbacks }
        let base = min(max(RemoteWindowControlConfigRecord.minPort, preferredPort), RemoteWindowControlConfigRecord.maxPort)
        let upper = min(RemoteWindowControlConfigRecord.maxPort, base &+ 20)
        let safeName = RemoteWindowControlConfigRecord.sanitizeServiceName(serviceName)

        var boundPort: UInt16?
        var lastErrorDescription = "Unable to bind loopback port."
        for candidate in base...upper {
            switch await tryBindLoopback(port: candidate) {
            case let .success(actual):
                boundPort = actual
            case let .failure(err):
                lastErrorDescription = err.localizedDescription
            }
            if boundPort != nil { break }
        }

        guard let port = boundPort,
              let localURL = URL(string: "http://127.0.0.1:\(port)/") else {
            let fail = RemoteWindowServerState.failed(lastErrorDescription)
            meta.withLock {
                $0.serverState = fail
                $0.callbacks = nil
            }
            return fail
        }

        var privateURL: URL?
        var warning: String?
        if registerWithDevgate {
            switch await registrar.register(
                serviceName: safeName,
                port: port,
                label: "OpenStage Single-Window Remote",
                description: "Private Tailnet single-window live viewer & remote control"
            ) {
            case let .success(url):
                privateURL = url
                meta.withLock { $0.registeredServiceName = safeName }
            case let .failure(error):
                warning = "devgate unavailable (\(error)); listening locally on 127.0.0.1:\(port)."
            }
        }

        let running = RemoteWindowServerState.running(
            port: port,
            localURL: localURL,
            privateURL: privateURL,
            warning: warning
        )
        meta.withLock { $0.serverState = running }
        return running
    }

    public func stop() async {
        let (registered, callbacks) = meta.withLock { s -> (String?, RemoteWindowWebServerCallbacks?) in
            let name = s.registeredServiceName
            let cb = s.callbacks
            s.registeredServiceName = nil
            s.callbacks = nil
            s.serverState = .stopped
            return (name, cb)
        }

        let (listener, httpConns, wsConn) = handlesLock.withLock { s -> (NWListener?, [NWConnection], NWConnection?) in
            let l = s.listener
            let c = Array(s.httpConnections.values)
            let w = s.activeWS
            s.listener = nil
            s.httpConnections.removeAll()
            s.activeWS = nil
            s.activeWSID = nil
            s.pendingVideoFrame = nil
            s.isVideoSendInFlight = false
            return (l, c, w)
        }
        listener?.cancel()
        httpConns.forEach { $0.cancel() }
        if let wsConn {
            wsConn.cancel()
            callbacks?.onClientDisconnected()
        }

        if let registered {
            await registrar.unregister(serviceName: registered)
        }
    }

    public func sendTextMessage(_ json: String) {
        let ws = handlesLock.withLock { $0.activeWS }
        guard let ws else { return }
        let frame = RemoteWebSocketCodec.encodeServerFrame(opcode: .text, payload: Data(json.utf8))
        ws.send(content: frame, completion: .idempotent)
    }

    /// Single-slot video backpressure: keeps the latest IDR keyframe (`0x01`) or JPEG (`0x03`)
    /// and drops stale delta frames (`0x02`) while a previous video send is still in flight.
    public func sendBinaryFrame(_ frame: RemoteBinaryFrame) {
        let result = handlesLock.withLock { s -> (ws: NWConnection?, droppedDelta: Int?) in
            guard let ws = s.activeWS else { return (nil, nil) }
            if s.isVideoSendInFlight {
                if let pending = s.pendingVideoFrame,
                   pending.type == .h264Keyframe,
                   frame.type == .h264Delta {
                    // Never overwrite a queued IDR keyframe with a delta frame.
                    s.droppedVideoFrameCount += 1
                    return (nil, 1)
                }
                let didDrop = (s.pendingVideoFrame != nil)
                if didDrop {
                    s.droppedVideoFrameCount += 1
                }
                s.pendingVideoFrame = frame
                return (nil, didDrop ? 1 : nil)
            }
            s.isVideoSendInFlight = true
            return (ws, nil)
        }
        if let dropped = result.droppedDelta {
            let cb = meta.withLock { $0.callbacks }
            cb?.onVideoBackpressure?(dropped)
            return
        }
        guard let ws = result.ws else { return }
        sendEncodedVideoFrame(frame, on: ws)
    }

    private func sendEncodedVideoFrame(_ frame: RemoteBinaryFrame, on ws: NWConnection) {
        let wsID = ObjectIdentifier(ws)
        let encoded = RemoteWebSocketCodec.encodeServerFrame(
            opcode: .binary,
            payload: RemoteBinaryFrameCodec.encode(frame)
        )
        ws.send(content: encoded, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            let next: (NWConnection, RemoteBinaryFrame)? = self.handlesLock.withLock { s in
                guard s.activeWSID == wsID else { return nil }
                guard error == nil else {
                    s.isVideoSendInFlight = false
                    s.pendingVideoFrame = nil
                    return nil
                }
                if let queued = s.pendingVideoFrame, let current = s.activeWS {
                    s.pendingVideoFrame = nil
                    return (current, queued)
                }
                s.isVideoSendInFlight = false
                return nil
            }
            if let (nextWS, nextFrame) = next {
                self.sendEncodedVideoFrame(nextFrame, on: nextWS)
            }
        })
    }

    public func closeActiveClient(code: UInt16, reason: String) {
        let (ws, callbacks) = handlesLock.withLock { s -> (NWConnection?, RemoteWindowWebServerCallbacks?) in
            let w = s.activeWS
            s.activeWS = nil
            s.activeWSID = nil
            s.pendingVideoFrame = nil
            s.isVideoSendInFlight = false
            s.droppedVideoFrameCount = 0
            return (w, meta.withLock { $0.callbacks })
        }
        guard let ws else { return }
        let closeBytes = RemoteWebSocketCodec.encodeCloseFrame(code: code, reason: reason)
        ws.send(content: closeBytes, completion: .contentProcessed { _ in
            ws.cancel()
        })
        callbacks?.onClientDisconnected()
    }

    // MARK: - Loopback Listener & HTTP/WS Dispatch

    private func tryBindLoopback(port: UInt16) async -> Result<UInt16, Error> {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            return .failure(NSError(domain: "OpenStage.RemoteWindow", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid port \(port)"]))
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        parameters.allowLocalEndpointReuse = false

        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            return .failure(error)
        }

        return await withCheckedContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable (Result<UInt16, Error>) -> Void = { result in
                let shouldResume = resumed.withLock { flag -> Bool in
                    if flag { return false }
                    flag = true
                    return true
                }
                if shouldResume {
                    continuation.resume(returning: result)
                }
            }

            let listenerID = ObjectIdentifier(listener)
            listener.stateUpdateHandler = { [weak self, weak listener] newState in
                switch newState {
                case .ready:
                    let actual = listener?.port?.rawValue ?? port
                    finish(.success(actual))
                case let .failed(error):
                    listener?.cancel()
                    self?.handlesLock.withLock { s in
                        if let current = s.listener, ObjectIdentifier(current) == listenerID {
                            s.listener = nil
                        }
                    }
                    finish(.failure(error))
                case .cancelled:
                    self?.handlesLock.withLock { s in
                        if let current = s.listener, ObjectIdentifier(current) == listenerID {
                            s.listener = nil
                        }
                    }
                    finish(.failure(NSError(domain: "OpenStage.RemoteWindow", code: 2, userInfo: [NSLocalizedDescriptionKey: "Listener cancelled"])))
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                self?.handleHTTPConnection(connection)
            }

            queue.async { [weak self] in
                guard let self else {
                    listener.cancel()
                    finish(.failure(NSError(domain: "OpenStage.RemoteWindow", code: 3, userInfo: [NSLocalizedDescriptionKey: "Server deallocated"])))
                    return
                }
                self.handlesLock.withLock { $0.listener = listener }
                listener.start(queue: self.queue)
            }
        }
    }

    private struct ConnectionCleanupState: Sendable {
        var completed = false
        var timeoutTask: Task<Void, Never>?
    }

    private func handleHTTPConnection(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        handlesLock.withLock { $0.httpConnections[key] = connection }
        let cleanupState = OSAllocatedUnfairLock(initialState: ConnectionCleanupState())

        let cleanup: @Sendable () -> Void = { [weak self] in
            let (shouldClose, pendingTimeout) = cleanupState.withLock { s -> (Bool, Task<Void, Never>?) in
                if s.completed { return (false, nil) }
                s.completed = true
                let t = s.timeoutTask
                s.timeoutTask = nil
                return (true, t)
            }
            guard shouldClose else { return }
            pendingTimeout?.cancel()
            self?.handlesLock.withLock { _ = $0.httpConnections.removeValue(forKey: key) }
            connection.cancel()
        }

        let detachForWebSocket: @Sendable () -> Void = { [weak self] in
            let pendingTimeout = cleanupState.withLock { s -> Task<Void, Never>? in
                s.completed = true
                let t = s.timeoutTask
                s.timeoutTask = nil
                return t
            }
            pendingTimeout?.cancel()
            self?.handlesLock.withLock { _ = $0.httpConnections.removeValue(forKey: key) }
        }

        let timeoutTask = Task {
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            cleanup()
        }
        let alreadyCompleted = cleanupState.withLock { s -> Bool in
            if s.completed { return true }
            s.timeoutTask = timeoutTask
            return false
        }
        if alreadyCompleted { timeoutTask.cancel() }

        connection.start(queue: queue)
        receiveHTTP(connection: connection, accumulated: Data(), cleanup: cleanup, detachForWebSocket: detachForWebSocket)
    }

    private func receiveHTTP(
        connection: NWConnection,
        accumulated: Data,
        cleanup: @escaping @Sendable () -> Void,
        detachForWebSocket: @escaping @Sendable () -> Void
    ) {
        let hardCeiling = RemoteWindowHTTPCodec.maxHeaderBytes + RemoteWindowHTTPCodec.maxClipboardImageBodyBytes + 64
        if accumulated.count > hardCeiling {
            let errResp = RemoteWindowHTTPCodec.makeErrorResponse(
                status: 413,
                reason: "Payload Too Large",
                errorCode: "body_too_large"
            )
            connection.send(content: errResp.serialized(), completion: .contentProcessed { _ in cleanup() })
            return
        }

        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] content, _, isComplete, error in
            guard let self else {
                cleanup()
                return
            }
            var buffer = accumulated
            if let content { buffer.append(content) }
            if error != nil && buffer.isEmpty {
                cleanup()
                return
            }
            if let headerEnd = RemoteWindowHTTPCodec.headerTerminatorEndIndex(buffer) {
                let headerByteCount = headerEnd - buffer.startIndex
                if headerByteCount > RemoteWindowHTTPCodec.maxHeaderBytes {
                    let errResp = RemoteWindowHTTPCodec.makeErrorResponse(
                        status: 431,
                        reason: "Request Header Fields Too Large",
                        errorCode: "headers_too_large"
                    )
                    connection.send(content: errResp.serialized(), completion: .contentProcessed { _ in cleanup() })
                    return
                }
                let headerText = String(data: buffer.subdata(in: buffer.startIndex..<headerEnd), encoding: .utf8) ?? ""
                let expectedLength = Self.parseContentLength(from: headerText)
                let maxAllowedBody = Self.allowedBodyBytes(forHeaderText: headerText)
                let bodyCount = buffer.count - headerByteCount
                if expectedLength > maxAllowedBody || bodyCount > maxAllowedBody {
                    let errResp = RemoteWindowHTTPCodec.makeErrorResponse(
                        status: 413,
                        reason: "Payload Too Large",
                        errorCode: "body_too_large"
                    )
                    connection.send(content: errResp.serialized(), completion: .contentProcessed { _ in cleanup() })
                    return
                }
                if bodyCount >= expectedLength || isComplete || error != nil {
                    self.dispatchHTTPRequest(
                        rawData: buffer,
                        connection: connection,
                        cleanup: cleanup,
                        detachForWebSocket: detachForWebSocket
                    )
                    return
                }
            } else if buffer.count > RemoteWindowHTTPCodec.maxHeaderBytes {
                let errResp = RemoteWindowHTTPCodec.makeErrorResponse(
                    status: 431,
                    reason: "Request Header Fields Too Large",
                    errorCode: "headers_too_large"
                )
                connection.send(content: errResp.serialized(), completion: .contentProcessed { _ in cleanup() })
                return
            } else if isComplete || error != nil {
                cleanup()
                return
            }
            self.receiveHTTP(
                connection: connection,
                accumulated: buffer,
                cleanup: cleanup,
                detachForWebSocket: detachForWebSocket
            )
        }
    }

    private func dispatchHTTPRequest(
        rawData: Data,
        connection: NWConnection,
        cleanup: @escaping @Sendable () -> Void,
        detachForWebSocket: @escaping @Sendable () -> Void
    ) {
        guard let callbacks = meta.withLock({ $0.callbacks }) else {
            cleanup()
            return
        }
        let request: RemoteHTTPRequest
        switch RemoteWindowHTTPCodec.parseRequest(rawData: rawData) {
        case let .request(req):
            request = req
        case let .error(resp):
            connection.send(content: resp.serialized(), completion: .contentProcessed { _ in cleanup() })
            return
        }

        let cookie = request.cookieValue(named: RemoteWindowHTTPCodec.sessionCookieName)
        let isAuthed = callbacks.verifySessionCookie(cookie)
        let resolvedCookiePath: String = {
            if let forwardedPrefix = request.headers["x-forwarded-prefix"], !forwardedPrefix.isEmpty {
                return RemoteWindowHTTPCodec.sanitizeCookiePath(forwardedPrefix)
            }
            if request.isHTTPSForwarded,
               let serviceName = meta.withLock({ $0.registeredServiceName }) {
                return RemoteWindowHTTPCodec.sanitizeCookiePath("/svc/\(serviceName)/")
            }
            return "/"
        }()
        let ctx = RemoteWindowHTTPContext(
            curfewState: callbacks.curfewState(),
            isAuthenticated: isAuthed,
            cooldownSeconds: callbacks.cooldownSeconds(),
            isHTTPSForwarded: request.isHTTPSForwarded,
            cookiePath: resolvedCookiePath,
            onPair: callbacks.pairWithPIN,
            onLogout: callbacks.logout,
            onListWindows: callbacks.listEligibleWindows,
            rhythmSnapshot: callbacks.rhythmSnapshot,
            onPushClipboardImage: callbacks.onPushClipboardImage
        )
        let response = RemoteWindowHTTPCodec.handle(request: request, context: ctx)
        if response.statusCode == 101 {
            detachForWebSocket()
            connection.send(content: response.serialized(), completion: .contentProcessed { [weak self] error in
                guard let self, error == nil else {
                    connection.cancel()
                    return
                }
                self.promoteToActiveWebSocket(connection, callbacks: callbacks)
            })
        } else {
            connection.send(content: response.serialized(), completion: .contentProcessed { _ in cleanup() })
        }
    }

    private func promoteToActiveWebSocket(_ connection: NWConnection, callbacks: RemoteWindowWebServerCallbacks) {
        let newID = ObjectIdentifier(connection)
        let displaced = handlesLock.withLock { s -> NWConnection? in
            let prev = s.activeWS
            s.activeWS = connection
            s.activeWSID = newID
            s.isVideoSendInFlight = false
            s.pendingVideoFrame = nil
            s.droppedVideoFrameCount = 0
            return prev
        }
        if let displaced {
            let closeBytes = RemoteWebSocketCodec.encodeCloseFrame(
                code: RemoteWebSocketCloseCode.replaced.rawValue,
                reason: "replaced_by_newer_session"
            )
            displaced.send(content: closeBytes, completion: .contentProcessed { _ in
                displaced.cancel()
            })
        }
        callbacks.onClientConnected()
        receiveWebSocket(connection: connection, wsID: newID, buffer: Data(), callbacks: callbacks)
    }

    private func receiveWebSocket(
        connection: NWConnection,
        wsID: ObjectIdentifier,
        buffer: Data,
        callbacks: RemoteWindowWebServerCallbacks
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: RemoteWebSocketCodec.maxClientMessageBytes + 64) { [weak self] content, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var acc = buffer
            if let content { acc.append(content) }

            while !acc.isEmpty {
                switch RemoteWebSocketCodec.decodeClientFrame(from: acc) {
                case .needMoreData:
                    if isComplete || error != nil {
                        self.handleWSDisconnect(wsID: wsID, callbacks: callbacks)
                        connection.cancel()
                        return
                    }
                    self.receiveWebSocket(connection: connection, wsID: wsID, buffer: acc, callbacks: callbacks)
                    return
                case let .error(code, reason):
                    let closeBytes = RemoteWebSocketCodec.encodeCloseFrame(code: code.rawValue, reason: reason)
                    connection.send(content: closeBytes, completion: .contentProcessed { _ in
                        connection.cancel()
                    })
                    self.handleWSDisconnect(wsID: wsID, callbacks: callbacks)
                    return
                case let .frame(frame, consumed):
                    acc.removeFirst(consumed)
                    switch frame.opcode {
                    case .text:
                        if let text = String(data: frame.payload, encoding: .utf8) {
                            callbacks.onClientTextMessage(text)
                        }
                    case .ping:
                        let pong = RemoteWebSocketCodec.encodeServerFrame(opcode: .pong, payload: frame.payload)
                        connection.send(content: pong, completion: .idempotent)
                    case .close:
                        let closeReply = RemoteWebSocketCodec.encodeCloseFrame(code: RemoteWebSocketCloseCode.normal.rawValue, reason: "")
                        connection.send(content: closeReply, completion: .contentProcessed { _ in
                            connection.cancel()
                        })
                        self.handleWSDisconnect(wsID: wsID, callbacks: callbacks)
                        return
                    case .continuation:
                        let closeBytes = RemoteWebSocketCodec.encodeCloseFrame(
                            code: RemoteWebSocketCloseCode.protocolError.rawValue,
                            reason: "fragmented_frames_unsupported"
                        )
                        connection.send(content: closeBytes, completion: .contentProcessed { _ in
                            connection.cancel()
                        })
                        self.handleWSDisconnect(wsID: wsID, callbacks: callbacks)
                        return
                    case .binary, .pong:
                        break
                    }
                }
            }

            if isComplete || error != nil {
                self.handleWSDisconnect(wsID: wsID, callbacks: callbacks)
                connection.cancel()
                return
            }
            self.receiveWebSocket(connection: connection, wsID: wsID, buffer: acc, callbacks: callbacks)
        }
    }

    private func handleWSDisconnect(wsID: ObjectIdentifier, callbacks: RemoteWindowWebServerCallbacks) {
        let wasActive = handlesLock.withLock { s -> Bool in
            guard s.activeWSID == wsID else { return false }
            s.activeWS = nil
            s.activeWSID = nil
            s.isVideoSendInFlight = false
            s.pendingVideoFrame = nil
            s.droppedVideoFrameCount = 0
            return true
        }
        if wasActive {
            callbacks.onClientDisconnected()
        }
    }

    private static func parseContentLength(from headerText: String) -> Int {
        for line in headerText.components(separatedBy: "\r\n").dropFirst() {
            let lowered = line.lowercased()
            if lowered.hasPrefix("content-length:") {
                let raw = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                return max(0, Int(raw) ?? 0)
            }
        }
        return 0
    }

    private static func allowedBodyBytes(forHeaderText headerText: String) -> Int {
        guard let requestLine = headerText.components(separatedBy: "\r\n").first else {
            return RemoteWindowHTTPCodec.maxPairingBodyBytes
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return RemoteWindowHTTPCodec.maxPairingBodyBytes }
        let method = parts[0].uppercased()
        let rawPath = parts[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        if method == "POST" && rawPath == "/api/clipboard-image" {
            return RemoteWindowHTTPCodec.maxClipboardImageBodyBytes
        }
        return RemoteWindowHTTPCodec.maxPairingBodyBytes
    }
}
