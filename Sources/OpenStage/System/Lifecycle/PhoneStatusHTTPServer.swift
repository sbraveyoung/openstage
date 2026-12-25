import Foundation
import Network
import OpenStagePersistence
import os

// MARK: - Devgate Route Registration

public enum DevgateRouteError: Error, Sendable, Equatable {
    case invalidServiceName(String)
    case binaryNotFound
    case registrationFailed(String)
}

public protocol DevgateRouteRegistering: Sendable {
    func register(
        serviceName: String,
        port: UInt16,
        label: String,
        description: String
    ) async -> Result<URL, DevgateRouteError>
    func unregister(serviceName: String) async
}

public struct NoOpDevgateRouteRegistrar: DevgateRouteRegistering {
    public init() {}

    public func register(
        serviceName: String,
        port: UInt16,
        label: String,
        description: String
    ) async -> Result<URL, DevgateRouteError> {
        guard PhoneStatusBridgeConfigRecord.isValidServiceName(serviceName) else {
            return .failure(.invalidServiceName(serviceName))
        }
        let safe = PhoneStatusBridgeConfigRecord.sanitizeServiceName(serviceName)
        return .success(URL(string: "https://macbook-pro.tail8fc667.ts.net/svc/\(safe)/")!)
    }

    public func unregister(serviceName: String) async {}
}

public final class LiveDevgateRouteRegistrar: DevgateRouteRegistering, @unchecked Sendable {
    private let commandExecutor: SystemCommandExecutor
    private let binaryPath: String
    private let fallbackTailnetHost: String

    public init(
        commandExecutor: @escaping SystemCommandExecutor = defaultSystemCommandExecutor,
        binaryPath: String? = nil,
        fallbackTailnetHost: String? = nil
    ) {
        self.commandExecutor = commandExecutor
        self.binaryPath = binaryPath
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".local/bin/devgate").path
        self.fallbackTailnetHost = fallbackTailnetHost
            ?? ProcessInfo.processInfo.environment["DEVGATE_TAILNET_HOST"]
            ?? "macbook-pro.tail8fc667.ts.net"
    }

    public func register(
        serviceName: String,
        port: UInt16,
        label: String,
        description: String
    ) async -> Result<URL, DevgateRouteError> {
        guard PhoneStatusBridgeConfigRecord.isValidServiceName(serviceName) else {
            return .failure(.invalidServiceName(serviceName))
        }
        guard FileManager.default.isExecutableFile(atPath: binaryPath) else {
            return .failure(.binaryNotFound)
        }
        let safeName = PhoneStatusBridgeConfigRecord.sanitizeServiceName(serviceName)
        let result = await commandExecutor(
            binaryPath,
            ["add", safeName, String(port), "--label", label, "--desc", description],
            .seconds(10)
        )
        guard result.exitCode == 0 else {
            let err = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(.registrationFailed(err.isEmpty ? "exit \(result.exitCode)" : err))
        }
        if let parsed = Self.extractHTTPSServiceURL(from: result.stdout, serviceName: safeName) {
            return .success(parsed)
        }
        return .success(URL(string: "https://\(fallbackTailnetHost)/svc/\(safeName)/")!)
    }

    public func unregister(serviceName: String) async {
        guard PhoneStatusBridgeConfigRecord.isValidServiceName(serviceName),
              FileManager.default.isExecutableFile(atPath: binaryPath) else {
            return
        }
        let safeName = PhoneStatusBridgeConfigRecord.sanitizeServiceName(serviceName)
        _ = await commandExecutor(binaryPath, ["rm", safeName], .seconds(10))
    }

    private static func extractHTTPSServiceURL(from stdout: String, serviceName: String) -> URL? {
        for rawToken in stdout.components(separatedBy: .whitespacesAndNewlines) {
            let token = rawToken.trimmingCharacters(in: CharacterSet(charactersIn: "(),;\"'"))
            if token.hasPrefix("https://"),
               token.contains("/svc/\(serviceName)/"),
               let url = URL(string: token) {
                return url
            }
        }
        return nil
    }
}

// MARK: - Server State & Protocol

public enum PhoneStatusServerState: Sendable, Equatable {
    case stopped
    case running(port: UInt16, localURL: URL, privateURL: URL?, warning: String?)
    case failed(String)
}

public protocol PhoneStatusServing: AnyObject, Sendable {
    var currentState: PhoneStatusServerState { get }
    func updateSnapshot(_ snapshot: PhoneStatusSnapshot)
    func start(
        preferredPort: UInt16,
        registerWithDevgate: Bool,
        serviceName: String
    ) async -> PhoneStatusServerState
    func stop() async
}

public final class NoOpPhoneStatusServer: PhoneStatusServing, @unchecked Sendable {
    private struct State: Sendable {
        var serverState: PhoneStatusServerState = .stopped
        var lastSnapshot: PhoneStatusSnapshot = .idle
        var startCount: Int = 0
        var stopCount: Int = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var currentState: PhoneStatusServerState { state.withLock { $0.serverState } }
    public var lastSnapshot: PhoneStatusSnapshot { state.withLock { $0.lastSnapshot } }
    public var startCount: Int { state.withLock { $0.startCount } }
    public var stopCount: Int { state.withLock { $0.stopCount } }

    public func updateSnapshot(_ snapshot: PhoneStatusSnapshot) {
        state.withLock { $0.lastSnapshot = snapshot }
    }

    public func start(
        preferredPort: UInt16,
        registerWithDevgate: Bool,
        serviceName: String
    ) async -> PhoneStatusServerState {
        let port = min(max(PhoneStatusBridgeConfigRecord.minPort, preferredPort), PhoneStatusBridgeConfigRecord.maxPort)
        let safeName = PhoneStatusBridgeConfigRecord.sanitizeServiceName(serviceName)
        let localURL = URL(string: "http://127.0.0.1:\(port)/")!
        let privateURL = registerWithDevgate
            ? URL(string: "https://macbook-pro.tail8fc667.ts.net/svc/\(safeName)/")
            : nil
        let running = PhoneStatusServerState.running(
            port: port,
            localURL: localURL,
            privateURL: privateURL,
            warning: nil
        )
        state.withLock {
            $0.serverState = running
            $0.startCount += 1
        }
        return running
    }

    public func stop() async {
        state.withLock {
            $0.serverState = .stopped
            $0.stopCount += 1
        }
    }
}

// MARK: - Pure Read-Only HTTP/1.1 Codec & Mobile PWA

public struct PhoneStatusHTTPResponse: Sendable, Equatable {
    public let statusCode: Int
    public let reasonPhrase: String
    public let headers: [String: String]
    public let body: Data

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

public enum PhoneStatusHTTPCodec: Sendable {
    public static let maxRequestBytes: Int = 4096

    public static func containsHeaderTerminator(_ data: Data) -> Bool {
        let crlf = Data([0x0D, 0x0A, 0x0D, 0x0A])
        let lf = Data([0x0A, 0x0A])
        return data.range(of: crlf) != nil || data.range(of: lf) != nil
    }

    public static func handle(rawRequest: Data, snapshot: PhoneStatusSnapshot) -> PhoneStatusHTTPResponse {
        guard !rawRequest.isEmpty, rawRequest.count <= maxRequestBytes,
              let text = String(data: rawRequest, encoding: .utf8) else {
            return makeResponse(status: 400, reason: "Bad Request", contentType: "text/plain; charset=utf-8", body: Data("Bad Request".utf8))
        }

        let firstLine = String(text.prefix { $0 != "\r" && $0 != "\n" })
        let parts = firstLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            return makeResponse(status: 400, reason: "Bad Request", contentType: "text/plain; charset=utf-8", body: Data("Bad Request".utf8))
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        guard method == "GET" || method == "HEAD" else {
            return makeResponse(
                status: 405,
                reason: "Method Not Allowed",
                contentType: "text/plain; charset=utf-8",
                body: Data("Method Not Allowed".utf8),
                extraHeaders: ["Allow": "GET, HEAD"]
            )
        }

        let path = rawTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "/"
        let isHead = (method == "HEAD")

        switch path {
        case "/", "/index.html":
            let htmlData = Data(mobilePWAHTML.utf8)
            return makeResponse(
                status: 200,
                reason: "OK",
                contentType: "text/html; charset=utf-8",
                body: isHead ? Data() : htmlData,
                contentLength: htmlData.count,
                extraHeaders: [
                    "Content-Security-Policy": "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; manifest-src 'self'; base-uri 'none'; form-action 'none'"
                ]
            )

        case "/manifest.json":
            let manifestData = Data(webAppManifestJSON.utf8)
            return makeResponse(
                status: 200,
                reason: "OK",
                contentType: "application/manifest+json; charset=utf-8",
                body: isHead ? Data() : manifestData,
                contentLength: manifestData.count
            )

        case "/status.json":
            let encoder = JSONEncoder()
            let jsonData = (try? encoder.encode(snapshot)) ?? Data("{}".utf8)
            return makeResponse(
                status: 200,
                reason: "OK",
                contentType: "application/json; charset=utf-8",
                body: isHead ? Data() : jsonData,
                contentLength: jsonData.count
            )

        default:
            let msg = Data("Not Found".utf8)
            return makeResponse(
                status: 404,
                reason: "Not Found",
                contentType: "text/plain; charset=utf-8",
                body: isHead ? Data() : msg,
                contentLength: msg.count
            )
        }
    }

    private static func makeResponse(
        status: Int,
        reason: String,
        contentType: String,
        body: Data,
        contentLength: Int? = nil,
        extraHeaders: [String: String] = [:]
    ) -> PhoneStatusHTTPResponse {
        var headers: [String: String] = [
            "Content-Type": contentType,
            "Content-Length": String(contentLength ?? body.count),
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
            "Referrer-Policy": "no-referrer",
            "Content-Security-Policy": "default-src 'none'",
            "Connection": "close"
        ]
        for (k, v) in extraHeaders { headers[k] = v }
        return PhoneStatusHTTPResponse(statusCode: status, reasonPhrase: reason, headers: headers, body: body)
    }

    private static let webAppManifestJSON = """
    {"name":"OpenStage Rhythm","short_name":"Rhythm","start_url":"./","display":"standalone","background_color":"#0A0B0F","theme_color":"#0A0B0F"}
    """

    /// Self-contained, bilingual, zero-CDN mobile status companion with relative asset paths for `/svc/rhythm/` compatibility.
    private static let mobilePWAHTML = """
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
      <meta name="theme-color" media="(prefers-color-scheme: dark)" content="#0a0b0f">
      <meta name="theme-color" media="(prefers-color-scheme: light)" content="#f6f2ea">
      <meta name="apple-mobile-web-app-capable" content="yes">
      <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
      <meta name="apple-mobile-web-app-title" content="OpenStage">
      <link rel="manifest" href="./manifest.json">
      <title>OpenStage · Rhythm Status</title>
      <style>
        :root {
          --bg: #0a0b0f;
          --glow: rgba(230, 148, 72, 0.16);
          --card: rgba(255, 255, 255, 0.06);
          --border: rgba(255, 241, 218, 0.14);
          --fg: #f1ebe0;
          --muted: #b7aa97;
          --accent: #e6a85c;
        }
        @media (prefers-color-scheme: light) {
          :root {
            --bg: #f6f2ea;
            --glow: rgba(217, 146, 64, 0.16);
            --card: rgba(255, 255, 255, 0.78);
            --border: rgba(36, 28, 22, 0.12);
            --fg: #241c16;
            --muted: #5c4c3a;
            --accent: #9a440c;
          }
        }
        * { box-sizing: border-box; margin: 0; padding: 0; }
        body {
          min-height: 100dvh;
          display: flex;
          align-items: center;
          justify-content: center;
          padding: 24px;
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Rounded", sans-serif;
          background: radial-gradient(circle at 50% 25%, var(--glow), transparent 60%), var(--bg);
          color: var(--fg);
        }
        main {
          width: 100%;
          max-width: 400px;
          background: var(--card);
          border: 1px solid var(--border);
          border-radius: 28px;
          padding: 32px 24px;
          text-align: center;
          backdrop-filter: blur(20px);
        }
        .pill {
          display: inline-flex;
          align-items: center;
          gap: 8px;
          padding: 6px 14px;
          border-radius: 999px;
          border: 1px solid var(--border);
          font-size: 13px;
          font-weight: 600;
          margin-bottom: 20px;
        }
        .dot {
          width: 8px;
          height: 8px;
          border-radius: 50%;
          background: var(--accent);
        }
        .timer {
          font-size: 56px;
          font-weight: 200;
          font-variant-numeric: tabular-nums;
          letter-spacing: -0.02em;
          margin: 6px 0 8px;
        }
        .block {
          font-size: 18px;
          font-weight: 600;
          margin-bottom: 6px;
        }
        .meta {
          font-size: 13px;
          color: var(--muted);
          line-height: 1.5;
        }
        .grid {
          margin-top: 24px;
          padding-top: 18px;
          border-top: 1px solid var(--border);
          display: grid;
          grid-template-columns: 1fr 1fr;
          gap: 12px;
          text-align: left;
        }
        .tile {
          padding: 12px;
          border-radius: 14px;
          border: 1px solid var(--border);
        }
        .tile-label {
          font-size: 11px;
          color: var(--muted);
          margin-bottom: 4px;
        }
        .tile-val {
          font-size: 14px;
          font-weight: 600;
          font-variant-numeric: tabular-nums;
        }
        .dry {
          display: none;
          margin-bottom: 10px;
          font-size: 11px;
          font-weight: 600;
          color: var(--accent);
        }
        .foot {
          margin-top: 16px;
          font-size: 11px;
          color: var(--muted);
        }
        .link-pill {
          display: none;
          align-items: center;
          justify-content: center;
          min-height: 44px;
          min-width: 44px;
          max-width: 100%;
          margin-top: 18px;
          padding: 10px 18px;
          border-radius: 999px;
          border: 1px solid var(--border);
          color: var(--fg);
          text-decoration: none;
          font-size: 13px;
          font-weight: 600;
        }
      </style>
    </head>
    <body>
      <main>
        <div class="dry" id="dryBadge"></div>
        <div class="pill"><span class="dot"></span><span id="phaseLabel"></span></div>
        <div class="timer" id="countdown">--:--</div>
        <div class="block" id="blockName">OpenStage</div>
        <div class="meta" id="subMeta"></div>
        <div class="grid">
          <div class="tile">
            <div class="tile-label" id="nextLabel"></div>
            <div class="tile-val" id="nextBlock">—</div>
          </div>
          <div class="tile">
            <div class="tile-label" id="exerciseLabel"></div>
            <div class="tile-val" id="exerciseSets">—</div>
          </div>
        </div>
        <a class="link-pill" id="remoteLink" href="../winremote/"></a>
        <div class="foot" id="updatedAt"></div>
      </main>
      <script>
        const isZH = (navigator.language || '').toLowerCase().startsWith('zh');
        document.documentElement.lang = isZH ? 'zh-CN' : 'en';
        const copy = isZH ? {
          title: 'OpenStage · 状态',
          dry: '试运行',
          connecting: '连接中…',
          idle: '空闲',
          deepWork: '心流专注',
          noBlock: '当前无门禁',
          subMeta: '',
          subError: '无法连接 Mac 状态服务',
          nextLabel: '下一日程',
          exerciseLabel: '今日微运动',
          setsSuffix: ' 组',
          syncedPrefix: '更新于 ',
          remoteLink: '打开单窗远控'
        } : {
          title: 'OpenStage · Rhythm Status',
          dry: 'Dry-Run',
          connecting: 'Connecting…',
          idle: 'Idle',
          deepWork: 'Deep Work',
          noBlock: 'No Active Curfew',
          subMeta: '',
          subError: 'Mac status service unreachable',
          nextLabel: 'Next Block',
          exerciseLabel: 'Today Exercise',
          setsSuffix: ' sets',
          syncedPrefix: 'Updated ',
          remoteLink: 'Window Remote'
        };
        document.title = copy.title;
        document.getElementById('dryBadge').textContent = copy.dry;
        document.getElementById('phaseLabel').textContent = copy.connecting;
        document.getElementById('subMeta').textContent = copy.subMeta;
        document.getElementById('nextLabel').textContent = copy.nextLabel;
        document.getElementById('exerciseLabel').textContent = copy.exerciseLabel;
        document.getElementById('exerciseSets').textContent = `0${copy.setsSuffix}`;
        document.getElementById('remoteLink').textContent = copy.remoteLink;
        document.getElementById('updatedAt').textContent = '';

        let latestEndsAtMs = null;
        function fmtCountdown(ms) {
          if (ms === null || Number.isNaN(ms)) return '--:--';
          const sec = Math.max(0, Math.floor(ms / 1000));
          const h = Math.floor(sec / 3600);
          const m = Math.floor((sec % 3600) / 60);
          const s = sec % 60;
          const p = n => String(n).padStart(2, '0');
          return h > 0 ? `${h}:${p(m)}:${p(s)}` : `${p(m)}:${p(s)}`;
        }
        function fmtLocalTime(iso) {
          if (!iso) return '—';
          const d = new Date(iso);
          if (Number.isNaN(d.getTime())) return '—';
          return d.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
        }
        async function refresh() {
          try {
            const res = await fetch('./status.json', { cache: 'no-store' });
            if (!res.ok) throw new Error('http ' + res.status);
            const data = await res.json();
            const phaseText = isZH ? (data.phaseLabelZH || data.phaseLabelEN || copy.idle) : (data.phaseLabelEN || data.phaseLabelZH || copy.idle);
            document.getElementById('phaseLabel').textContent = phaseText;
            document.getElementById('blockName').textContent = data.blockName || (data.isDeepWorkActive ? copy.deepWork : copy.noBlock);
            document.getElementById('dryBadge').style.display = data.isDryRun ? 'block' : 'none';
            document.getElementById('subMeta').textContent = copy.subMeta;
            latestEndsAtMs = data.endsAtISO8601 ? new Date(data.endsAtISO8601).getTime() : null;
            const nextText = data.nextBlockName ? `${data.nextBlockName} ${fmtLocalTime(data.nextBlockStartISO8601)}` : '—';
            document.getElementById('nextBlock').textContent = nextText;
            document.getElementById('exerciseSets').textContent = `${data.todayExerciseSets || 0}${copy.setsSuffix}`;
            const isSleepCurfew = !data.isDryRun && data.phase === 'active' && (
              data.phaseLabelEN === 'Sleep Sanctuary' ||
              (data.phaseLabelZH || '').indexOf('睡眠') >= 0 ||
              (data.phaseLabelEN || '').toLowerCase().indexOf('sleep') >= 0
            );
            document.getElementById('remoteLink').style.display = isSleepCurfew ? 'none' : 'inline-flex';
            document.getElementById('updatedAt').textContent = `${copy.syncedPrefix}${fmtLocalTime(data.updatedAtISO8601)}`;
            document.getElementById('countdown').textContent = latestEndsAtMs ? fmtCountdown(latestEndsAtMs - Date.now()) : '--:--';
          } catch (_) {
            document.getElementById('subMeta').textContent = copy.subError;
            document.getElementById('remoteLink').style.display = 'none';
          }
        }
        setInterval(() => {
          if (latestEndsAtMs) {
            document.getElementById('countdown').textContent = fmtCountdown(latestEndsAtMs - Date.now());
          }
        }, 1000);
        setInterval(refresh, 2000);
        refresh();
      </script>
    </body>
    </html>
    """
}

// MARK: - Live Loopback NWListener Server

private struct HandlesState: @unchecked Sendable {
    var listener: NWListener?
    var connections: [ObjectIdentifier: NWConnection] = [:]
}

public final class LivePhoneStatusHTTPServer: PhoneStatusServing, @unchecked Sendable {
    private struct MetaState: Sendable {
        var serverState: PhoneStatusServerState = .stopped
        var snapshot: PhoneStatusSnapshot = .idle
        var registeredServiceName: String?
    }

    private let queue = DispatchQueue(label: "com.openstage.phone-status-server", qos: .utility)
    private let registrar: any DevgateRouteRegistering
    private let meta = OSAllocatedUnfairLock(initialState: MetaState())
    private let handlesLock = OSAllocatedUnfairLock(initialState: HandlesState())

    public init(registrar: any DevgateRouteRegistering = LiveDevgateRouteRegistrar()) {
        self.registrar = registrar
    }

    deinit {
        let (listener, connections) = handlesLock.withLock { state -> (NWListener?, [NWConnection]) in
            let l = state.listener
            let c = Array(state.connections.values)
            state.listener = nil
            state.connections.removeAll()
            return (l, c)
        }
        listener?.cancel()
        for conn in connections {
            conn.cancel()
        }
    }

    public var currentState: PhoneStatusServerState {
        meta.withLock { $0.serverState }
    }

    public func updateSnapshot(_ snapshot: PhoneStatusSnapshot) {
        meta.withLock { $0.snapshot = snapshot }
    }

    public func start(
        preferredPort: UInt16,
        registerWithDevgate: Bool,
        serviceName: String
    ) async -> PhoneStatusServerState {
        await stop()

        let base = min(max(PhoneStatusBridgeConfigRecord.minPort, preferredPort), PhoneStatusBridgeConfigRecord.maxPort)
        let upper = min(PhoneStatusBridgeConfigRecord.maxPort, base &+ 20)
        let safeName = PhoneStatusBridgeConfigRecord.sanitizeServiceName(serviceName)

        var boundPort: UInt16?
        var lastErrorDescription = "Unable to bind loopback port."

        for candidate in base...upper {
            switch await tryBindLoopback(port: candidate) {
            case .success(let actualPort):
                boundPort = actualPort
            case .failure(let err):
                lastErrorDescription = err.localizedDescription
            }
            if boundPort != nil { break }
        }

        guard let port = boundPort,
              let localURL = URL(string: "http://127.0.0.1:\(port)/") else {
            let fail = PhoneStatusServerState.failed(lastErrorDescription)
            meta.withLock { $0.serverState = fail }
            return fail
        }

        var privateURL: URL?
        var warning: String?
        if registerWithDevgate {
            switch await registrar.register(
                serviceName: safeName,
                port: port,
                label: "OpenStage Rhythm Status",
                description: "Live Daily Rhythm countdown & exercise snack counter"
            ) {
            case .success(let url):
                privateURL = url
                meta.withLock { $0.registeredServiceName = safeName }
            case .failure(let error):
                warning = "devgate unavailable (\(error)); listening locally on 127.0.0.1:\(port)."
            }
        }

        let running = PhoneStatusServerState.running(
            port: port,
            localURL: localURL,
            privateURL: privateURL,
            warning: warning
        )
        meta.withLock { $0.serverState = running }
        return running
    }

    public func stop() async {
        let registered = meta.withLock { state -> String? in
            let name = state.registeredServiceName
            state.registeredServiceName = nil
            state.serverState = .stopped
            return name
        }

        let (listener, connections) = handlesLock.withLock { state -> (NWListener?, [NWConnection]) in
            let l = state.listener
            let c = Array(state.connections.values)
            state.listener = nil
            state.connections.removeAll()
            return (l, c)
        }
        listener?.cancel()
        for conn in connections {
            conn.cancel()
        }

        if let registered {
            await registrar.unregister(serviceName: registered)
        }
    }

    private func tryBindLoopback(port: UInt16) async -> Result<UInt16, Error> {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            return .failure(NSError(domain: "OpenStage.PhoneStatus", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid port \(port)"]))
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
                case .failed(let error):
                    listener?.cancel()
                    self?.handlesLock.withLock { state in
                        if let current = state.listener, ObjectIdentifier(current) == listenerID {
                            state.listener = nil
                        }
                    }
                    finish(.failure(error))
                case .cancelled:
                    self?.handlesLock.withLock { state in
                        if let current = state.listener, ObjectIdentifier(current) == listenerID {
                            state.listener = nil
                        }
                    }
                    finish(.failure(NSError(domain: "OpenStage.PhoneStatus", code: 2, userInfo: [NSLocalizedDescriptionKey: "Listener cancelled"])))
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }

            queue.async { [weak self] in
                guard let self else {
                    listener.cancel()
                    finish(.failure(NSError(domain: "OpenStage.PhoneStatus", code: 3, userInfo: [NSLocalizedDescriptionKey: "Server deallocated"])))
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

    private func handleConnection(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        handlesLock.withLock { $0.connections[key] = connection }
        let cleanupState = OSAllocatedUnfairLock(initialState: ConnectionCleanupState())

        let cleanup: @Sendable () -> Void = { [weak self] in
            let (shouldClose, pendingTimeout) = cleanupState.withLock { state -> (Bool, Task<Void, Never>?) in
                if state.completed { return (false, nil) }
                state.completed = true
                let task = state.timeoutTask
                state.timeoutTask = nil
                return (true, task)
            }
            guard shouldClose else { return }
            pendingTimeout?.cancel()
            self?.handlesLock.withLock { _ = $0.connections.removeValue(forKey: key) }
            connection.cancel()
        }

        let timeoutTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            cleanup()
        }
        let alreadyCompleted = cleanupState.withLock { state -> Bool in
            if state.completed {
                return true
            }
            state.timeoutTask = timeoutTask
            return false
        }
        if alreadyCompleted {
            timeoutTask.cancel()
        }

        connection.start(queue: queue)
        receiveNextChunk(connection: connection, accumulated: Data(), cleanup: cleanup)
    }

    private func receiveNextChunk(
        connection: NWConnection,
        accumulated: Data,
        cleanup: @escaping @Sendable () -> Void
    ) {
        let remaining = (PhoneStatusHTTPCodec.maxRequestBytes + 1) - accumulated.count
        guard remaining > 0 else {
            let response = PhoneStatusHTTPCodec.handle(rawRequest: accumulated, snapshot: meta.withLock { $0.snapshot })
            connection.send(content: response.serialized(), completion: .contentProcessed { _ in cleanup() })
            return
        }

        connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { [weak self] content, _, isComplete, error in
            guard let self else {
                cleanup()
                return
            }
            var buffer = accumulated
            if let content {
                buffer.append(content)
            }
            if error != nil && buffer.isEmpty {
                cleanup()
                return
            }
            if error != nil || buffer.count > PhoneStatusHTTPCodec.maxRequestBytes || isComplete || PhoneStatusHTTPCodec.containsHeaderTerminator(buffer) {
                let snapshot = self.meta.withLock { $0.snapshot }
                let response = PhoneStatusHTTPCodec.handle(rawRequest: buffer, snapshot: snapshot)
                connection.send(content: response.serialized(), completion: .contentProcessed { _ in cleanup() })
                return
            }
            self.receiveNextChunk(connection: connection, accumulated: buffer, cleanup: cleanup)
        }
    }
}
