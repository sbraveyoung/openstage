# Interface Contracts: Single-Window Live Phone Remote Control (Feature 006)

**Date**: 2026-12-22 | **Spec**: [spec.md](spec.md) | **Data Model**: [data-model.md](data-model.md)

## 1. Loopback HTTP & WebSocket Endpoints (Relative Paths for `/svc/winremote/`)

All routes are served on `127.0.0.1:<port>` (strictly `.ipv4(.loopback)`) and proxied via `devgate add winremote <port>` at `https://<tailnet-host>/svc/winremote/`.

Security headers on every HTTP response:
- `Cache-Control: no-store`
- `X-Content-Type-Options: nosniff`
- `Referrer-Policy: no-referrer`
- `Content-Security-Policy` (`connect-src 'self' wss: ws:; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src 'self' blob: data:; default-src 'none'; base-uri 'none'; form-action 'none'`)

| Method & Path | Auth | Curfew-Locked Response | Normal Response |
| --- | --- | --- | --- |
| `GET /`, `GET /index.html` | Public (shell only) | `200` (renders read-only Locked UI) | `200` bilingual zero-CDN PWA (`WebCodecs` + JPEG fallback) |
| `GET /manifest.json` | Public | `200` | `200` relative `start_url: "./"` |
| `GET /api/state` | Public (minimal) | `200 { "locked": true, "phaseLabelZH": "...", "phaseLabelEN": "...", "endsAtISO8601": "..." }` | `200 { "locked": false, "authenticated": Bool, "cooldownSeconds": Int }` |
| `POST /api/pair` | Body `{ "pin": "123456" }` (max `256B`) | `403 { "locked": true, ... }` | `200` + `Set-Cookie: os_wr_sess=<hmac>; HttpOnly; Secure; SameSite=Strict; Path=/svc/<service>/` (or `Path=/` on direct loopback; `401` / `429 Retry-After`) |
| `POST /api/logout` | Cookie | `200` (clears cookie) | `200` (clears cookie) |
| `GET /api/windows` | Valid cookie | `403 { "locked": true, ... }` | `200 { "windows": [EligibleWindowDescriptor], "interactive": Bool }` |
| `GET /ws` (WS Upgrade) | Valid cookie | `403` (never upgrades; active WS closed `4403`) | Upgrades to binary video + JSON control channel |

## 2. WebSocket Wire Format

### Server → Client Binary Frames

Fixed 12-byte big-endian header followed by payload:

| Offset | Size | Description |
| --- | --- | --- |
| `0` | `1 byte` | Frame type: `0x01` = H.264 IDR Keyframe (AVCC), `0x02` = H.264 Delta (AVCC), `0x03` = JPEG Fallback frame |
| `1` | `1 byte` | Flags: bit `0` = `hasCodecConfig` (only used in text message), reserved `0` |
| `2` | `2 bytes` | Reserved (`0x0000`) |
| `4` | `8 bytes` | `timestampUs` (`UInt64`, big-endian microseconds) |
| `12` | `N bytes` | AVCC length-prefixed NAL payload (`0x01`/`0x02`) or raw JPEG bytes (`0x03`) |

### Server → Client Text (JSON) Messages

- `{ "type": "codecConfig", "codec": "avc1.4d002a", "avcCBase64": "...", "width": 1280, "height": 800, "windowID": 123 }`
- `{ "type": "windowMeta", "windowID": 123, "appName": "Notes", "width": 900, "height": 700, "interactive": true }`
- `{ "type": "status", "state": "streaming" | "paused" | "curfewLocked" | "permissionMissing" | "windowClosed", "reason": "...", "endsAtISO8601": "..." }`
- `{ "type": "pong", "ts": 1700000000000 }`

### Client → Server Text (JSON) Messages

Strictly capped at `8192` bytes per message; schema matches `RemoteInputAction` in [data-model.md](data-model.md).

### Custom WebSocket Close Codes

- `4401`: Unauthorized / session revoked
- `4403`: Formal Sleep Strict Curfew locked (client transitions immediately to read-only Locked view)
- `4409`: Replaced by a newer authorized session

## 3. Six-Layer SwiftPM Protocol Boundaries

Zero third-party dependencies; `Package.swift` untouched.

- **`OpenStagePersistence`**:
  - `RemoteWindowControlRecords.swift` (DTOs, clamping, validation)
  - `RemoteWindowControlStore.swift` (atomic JSON persistence + `AppSupportPaths.remoteWindowControlConfigFile`)
- **`OpenStageSystem`**:
  - `SingleWindowCaptureProviding` (`LiveSingleWindowCaptureProvider` using `SCStream` + `VTCompressionSession` + JPEG fallback; `NoOpSingleWindowCaptureProvider`)
  - `RemoteInputInjecting` (`LiveRemoteInputInjector` using `AXUIElement`/CG bounds + `CGEvent` + clipboard snapshot/restore; `NoOpRemoteInputInjector`)
  - `RemoteWindowWebServer` (`LiveRemoteWindowWebServer` using `Network.framework` `NWListener` + `NWProtocolWebSocket` + `LiveDevgateRouteRegistrar`; `NoOpRemoteWindowWebServer`)
- **`OpenStageCore`**:
  - `RemotePairingAuthManager` (uses `SecretStoring` / `KeychainSecretStore`, HMAC-SHA256 cookie verification, rate limiter)
  - `RemoteCoordinateMapper` (pure math: normalized `(nx, ny)` ↔ live Quartz window bounds + clamping)
  - `SingleWindowRemoteManager` (`@MainActor @Observable` coordinator enforcing eligibility, curfew interlock, single active session, idle timeout, and Safe Recovery)
- **`OpenStageUI`**:
  - `RemoteWindowSettingsSection` (inside `DailyRhythmSettingsPanel.swift` Tab 3 or dedicated card in Settings: enable toggle, pairing PIN reveal/rotate, copy URL, live session status, Disconnect & Revoke button, quality preset, idle timeout, allow-input toggle)
  - `MenuBarManager` live connected indicator + quick Disconnect item (shown only while `.streaming`)
- **`OpenStage` (`App/`)**:
  - `AppContainer.swift` wires live vs NoOp adapters (NoOp when `!orderPanelsOnScreen`), injects `RemoteCurfewPolicyChecking` backed by `dailyRhythmManager`, and calls `shutdownAndAwaitCleanup()` on quit.
  - `SettingsWiring.swift` binds Settings/MenuBar disconnect & toggle actions.

## 4. Planned Bilingual Localization Keys (`en.lproj` & `zh-Hans.lproj`)

All user-visible strings added to both files with 100% parity:
- `remote_window.title`, `remote_window.subtitle`, `remote_window.enable`
- `remote_window.status.disabled`, `remote_window.status.ready`, `remote_window.status.streaming`, `remote_window.status.view_only`, `remote_window.status.paused`, `remote_window.status.curfew_locked`, `remote_window.status.failed`
- `remote_window.pairing.pin_label`, `remote_window.pairing.rotate_pin`, `remote_window.pairing.disconnect_revoke`
- `remote_window.quality.label`, `remote_window.quality.auto`, `remote_window.quality.crisp`, `remote_window.quality.data_saver`
- `remote_window.idle_timeout_fmt`, `remote_window.allow_input`, `remote_window.copy_url`, `remote_window.open_browser`
- `remote_window.permission.screen_recording_missing`, `remote_window.permission.accessibility_missing`
- `menubar.remote_window.active_fmt`, `menubar.remote_window.disconnect`
