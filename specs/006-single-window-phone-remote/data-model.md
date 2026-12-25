# Data Model: Single-Window Live Phone Remote Control (Feature 006)

**Date**: 2026-12-22 | **Spec**: [spec.md](spec.md) | **Research**: [research.md](research.md)

All persisted configuration DTOs reside in `Sources/OpenStage/Persistence/RemoteWindowControlRecords.swift` (`Codable, Sendable, Equatable`, zero third-party dependencies, `decodeIfPresent` defaults for forward compatibility). Secrets live exclusively in `KeychainSecretStore`.

## 1. Persisted Non-Secret Configuration (`RemoteWindowControlConfigRecord`)

Stored at `AppSupportPaths.remoteWindowControlConfigFile` (`remote-window-control.json`). Excluded from containing any PINs, hashes, or session cookies.

| Field | Type | Default | Constraint / Validation |
| --- | --- | --- | --- |
| `schemaVersion` | `Int` | `1` | Positive integer |
| `enabled` | `Bool` | `false` | Strictly default-off (FR-001) |
| `preferredPort` | `UInt16` | `18451` | Clamped `1024...65500` (auto-scans `+20`) |
| `registerWithDevgate` | `Bool` | `true` | Optional Tailscale HTTPS mount via `devgate` |
| `serviceName` | `String` | `"winremote"` | Must match `^[a-z0-9][a-z0-9_-]{0,23}$` (fallback `"winremote"`) |
| `idleTimeoutMinutes` | `Int` | `15` | Clamped `1...60` |
| `qualityPreset` | `RemoteVideoQualityPreset` | `.auto` | Enum: `.auto`, `.crisp`, `.dataSaver` |
| `allowInputControl` | `Bool` | `true` | Allows disabling input globally for view-only mode |
| `excludedBundleIDs` | `[String]` | `[]` | Max 100 trimmed non-empty entries; excluded from window picker |

### `RemoteVideoQualityPreset`

| Case | Max Edge (px) | Target FPS | Target Bitrate (kbps) | JPEG Fallback FPS |
| --- | --- | --- | --- | --- |
| `.auto` | `1280` (backs off to `960` / `720`) | `30` (backs off to `15` / `10`) | `2500` (backs off to `1200` / `600`) | `3` |
| `.crisp` | `1600` | `30` | `4000` | `4` |
| `.dataSaver` | `960` | `15` | `800` | `2` |

## 2. Secure Keychain Entries (`KeychainSecretStore`, service `"com.openstage.secrets"`)

Explicitly excluded from `SettingsBackup`, logs, and diagnostics (FR-015):

| Account Key | Format | Purpose |
| --- | --- | --- |
| `remote.pairing.pin_salt.v1` | 16 random bytes | Salt for SHA-256 pairing PIN verifier |
| `remote.pairing.pin_hash.v1` | 32-byte SHA-256 digest | Verifier for current 6-digit pairing PIN |
| `remote.session.signing_key.v1` | 32 random bytes | HMAC-SHA256 key signing session cookies |
| `remote.session.revocation_gen.v1` | UTF-8 decimal `UInt64` | Incremented on Disconnect & Revoke / Safe Recovery |

## 3. Ephemeral Runtime Entities

### `RemoteSessionPhase` (state machine)

```text
disabled
  └─(enable)─► ready (waiting for paired client; 0% capture)
                 ├─(WS auth + selectWindow)─► streaming (or viewOnly if AX missing)
                 │                              ├─(window closed / Mac lock / sleep)─► paused
                 │                              ├─(client close / idle timeout / revoke)─► ready
                 │                              └─(formal Sleep Strict Curfew)─► curfewLocked
                 ├─(formal Sleep Strict Curfew)─► curfewLocked
                 │                                  └─(curfew ends)─► ready
                 ├─(port bind / encoder error)─► failed(reason)
                 └─(disable / Safe Recovery)─► disabled
```

### `RemoteSessionStatus`

- `phase: RemoteSessionPhase`
- `listeningPort: UInt16?`
- `localURL: URL?`
- `privateURL: URL?`
- `warning: String?`
- `activeWindowID: UInt32?`
- `activeAppName: String?`
- `isInteractive: Bool` (true iff `allowInputControl && hasAccessibilityPermission`)
- `transportMode: RemoteTransportMode` (`.h264WebCodecs` / `.jpegFallback` / `.none`)
- `connectedSince: Date?`
- `lastHeartbeatAt: Date?`

### `EligibleWindowDescriptor`

Projected exclusively to authenticated sessions (never leaks private notes, Stage names, or locked windows):

- `windowID: UInt32`
- `appName: String` (max 64 chars)
- `title: String` (truncated max 80 chars; omitted when app excluded)
- `width: Int` / `height: Int` (live point size, clamped `>= 1`)
- `aspectRatio: Double` (`width / max(1, height)`)
- `isFrontmost: Bool`

### `RemoteInputAction` (Wave B — strictly validated & bounded)

| `type` | Fields | Validation Bounds |
| --- | --- | --- |
| `pointerDown` | `nx: Double, ny: Double, button: String, clickCount: Int` | `nx, ny` finite clamped `0...1`; `button` in `["left", "right"]`; `clickCount` in `1...3` |
| `pointerMove` | `nx: Double, ny: Double` | finite clamped `0...1` |
| `pointerUp` | `nx: Double, ny: Double, button: String` | finite clamped `0...1`; `button` in `["left", "right"]` |
| `scroll` | `nx: Double, ny: Double, dx: Double, dy: Double` | `nx, ny` in `0...1`; `dx, dy` finite clamped `-1200...1200` |
| `text` | `value: String` | Non-empty UTF-8 `<= 4096` bytes; NEVER logged |
| `key` | `name: String` | Strict allowlist: `escape`, `return`, `tab`, `backspace`, `arrowUp`, `arrowDown`, `arrowLeft`, `arrowRight`, `copy`, `paste`, `undo` |
| `selectWindow` | `windowID: UInt32` | Must match current eligible window list |
| `requestKeyframe` | (none) | Rate-limited `<= 2 req/sec` |
| `setMode` | `mode: String` | `["h264", "jpeg"]` |
| `ping` | `ts: Double` | Heartbeat echo `pong` |

### `PairingRateLimiterState` (in-memory only)

- `consecutiveFailures: Int`
- `lockedUntil: Date?`
- Policy: failures `1...4` → immediate `401`; failure `5` → `30s`; `6` → `60s`; `>= 7` → `300s` (reset to `0` on valid pairing or Mac PIN rotation).
