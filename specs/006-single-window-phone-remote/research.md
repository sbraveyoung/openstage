# Phase 0 Research: Single-Window Live Phone Remote Control (Feature 006)

**Date**: 2026-12-22 | **Spec**: [spec.md](spec.md)

## R1: Single-Window Capture via ScreenCaptureKit

- **Decision**: Capture ONLY the user-selected window using `ScreenCaptureKit` `SCStream` with `SCContentFilter(desktopIndependentWindow:)` and `SCStreamConfiguration` (`kCVPixelFormatType_420Yp8BiPlanarVideoRange`, `showsCursor = true`, `ignoreShadowsSingleWindow = true`, `queueDepth = 3`), passing zero-copy `IOSurface`-backed `CVPixelBuffer` frames directly to the encoder.
- **Rationale**: Reuses macOS 14+ native framework already imported in `WindowThumbnailProvider.swift` (`@preconcurrency import ScreenCaptureKit`). Capturing a desktop-independent window isolates that single app window even when occluded on the Mac desktop, excludes unrelated desktop/menu bar/other chat windows, and drops capture CPU to `0%` immediately when stopped.
- **Alternatives considered**:
  - `CGWindowListCreateImage`: deprecated on macOS 14+, high CPU copy overhead, poor real-time frame rate.
  - Full-display capture + cropping: violates FR-006 (could leak overlapping windows or notifications).

## R2: Low-Latency Hardware H.264 Encoding via VideoToolbox + JPEG Fallback

- **Decision**: Encode captured `CVPixelBuffer` frames using `VideoToolbox` `VTCompressionSession` configured for real-time low-latency H.264 (`kCMVideoCodecType_H264`, `kVTVideoEncoderSpecification_EnableLowLatencyRateControl = true`, `kVTCompressionPropertyKey_RealTime = true`, `kVTCompressionPropertyKey_AllowFrameReordering = false`, `kVTProfileLevel_H264_Main_AutoLevel`, GOP `maxKeyFrameInterval = 60` + on-demand IDR on new client/recovery). Emit AVCC length-prefixed NAL units alongside the `avcC` `AVCDecoderConfigurationRecord` extracted from `CMFormatDescriptionGetExtension(... "SampleDescriptionExtensionAtoms")`, guarded by a single-slot send queue (drop stale non-keyframe deltas under backpressure, request IDR on drop recovery). Provide JPEG still-frame fallback (`0x03` frames via `CIContext`/`CGImageDestination`, 2–4 fps) for browsers without `VideoDecoder`.
- **Rationale**: Zero third-party codecs, near-zero CPU usage via Apple Silicon hardware encoder, no B-frame reordering latency (1-in/1-out), and Safari's `VideoDecoder` consumes AVCC + `avcC` `description` natively via hardware `VideoToolbox` decoding.
- **Alternatives considered**:
  - HEVC/H.265: smaller bitrate on paper, less predictable WebCodecs hardware decoding profile strings across iOS 16.4–26.x Safari.
  - Software libvpx/VP8/x264: violates zero third-party SwiftPM dependency red line and raises CPU/thermals.
  - MJPEG only: excessive bandwidth over cellular/Tailnet mesh and sluggish scrolling/animations.

## R3: Zero-Dependency Transport via Loopback WebSocket + Tailscale Caddy HTTPS → iOS Safari WebCodecs

- **Decision**: Build a dedicated `Network.framework` `NWListener` bound strictly to `.ipv4(.loopback)` (`allowLocalEndpointReuse = false`, port scan `18451...18471`) supporting HTTP/1.1 + native RFC 6455 WebSocket upgrade (`NWProtocolWebSocket.Options`), mounted via existing `devgate add winremote <port>` behind Tailscale Serve HTTPS 443 (`handle_path /svc/winremote/*`). Mobile web client uses `WebCodecs` `VideoDecoder` (supported on iOS/iPadOS Safari 16.4+, full support in Safari 26.0+) drawing decoded `VideoFrame` objects onto a DPR-scaled `<canvas>` (`frame.close()` immediately to prevent GPU leaks), with automatic fallback to `0x03` JPEG frames if `typeof VideoDecoder === 'undefined'` or decode fails.
- **Rationale**: Zero third-party SwiftPM dependencies (`Package.swift` stays untouched), zero VNC protocol, zero STUN/TURN servers or extra open UDP ports (travels over the existing Tailscale-authenticated HTTPS 443 reverse proxy using relative URLs `./ws`, `./api/...`, `./manifest.json`). Note: Caddy `reverse_proxy` transparently proxies HTTP/1.1 WebSocket upgrades.
- **Alternatives considered**:
  - WebRTC (`libwebrtc` / `pion`): violates zero third-party SwiftPM dependency rule, adds tens of MBs of binary bloat, requires ICE/SDP/SRTP/UDP hole-punching machinery over Tailscale where HTTPS TCP/WS already runs encrypted inside WireGuard.
  - RFB / VNC: explicitly excluded by user; full-desktop poor UX and slow CPU encoding.

## R4: Pairing & Session Authentication via Existing KeychainSecretStore

- **Decision**: Reuse `Sources/OpenStage/Persistence/KeychainStore.swift` (`KeychainSecretStore`, service `com.openstage.secrets`) for storing:
  - `remote.pairing.pin_hash.v1` (SHA-256 salted verifier of 6-digit one-time/rotatable pairing PIN; PIN shown only in Mac Settings while unpaired/rotated)
  - `remote.session.signing_key.v1` (32-byte `SecRandomCopyBytes` HMAC-SHA256 signing key)
  - `remote.session.revocation_gen.v1` (monotonically incremented integer on **Disconnect & Revoke** / Safe Recovery)
  Issue `HttpOnly; Secure; SameSite=Strict; Path=./` session cookies upon valid pairing (matching `X-Forwarded-Proto: https` or loopback dev test). Enforce escalating lockout after 5 consecutive failed PIN attempts (`30s` → `60s` → `300s`). Single active control session by default (new authorized connection cleanly preempts previous WS with close code `4409`).
- **Rationale**: Zero secrets written to JSON configs, `SettingsBackup`, or logs. Reuses existing audited `KeychainSecretStore` helper.
- **Alternatives considered**:
  - Plaintext token in `UserDefaults` or JSON config: leaks via backups and violates FR-015 / Principle V.
  - Unauthenticated Tailscale-only access: fails FR-003/FR-004 and does not protect against other devices on the tailnet.

## R5: Window-Scoped Touch, Scroll, Zoom & CJK Input Injection

- **Decision**: Client sends normalized coordinates `(nx, ny)` in `[0.0, 1.0]` relative to the rendered `<canvas>` image rect (accounting for CSS pinch-zoom pan offset and device orientation). Server resolves the target window's live `AXUIElement` / `CGWindowListCopyWindowInfo` bounds immediately before every input event, converts to Quartz screen coordinates `(frame.origin.x + nx * frame.width, frame.origin.y + ny * frame.height)`, clamps inside the window frame, verifies the target window is still eligible (not locked Stage, not curfew overlay), raises the window within its Stage when tapped, and injects `CGEvent` mouse/scroll events. For committed CJK/English text (from a dedicated mobile `<form>`/`<input>` that guards `compositionstart`/`compositionend`), server snapshots current `NSPasteboard.general` items, writes the bounded text (`<= 4096` UTF-8 bytes), posts `⌘V` to the focused target window PID, and restores the prior pasteboard after `180ms` on a non-blocking task. Utility keys are strictly allowlisted (`escape`, `return`, `tab`, `arrowUp/Down/Left/Right`, `copy`, `paste`, `undo`, `backspace`).
- **Rationale**: Normalized coordinates stay accurate within `<= 4pt` across window resize, move, zoom, and rotation. Snapshot-and-restore pasteboard delivery guarantees 100% intact Chinese IME output across WeChat, Notes, Cursor, and Electron apps without corrupting the user's clipboard.
- **Alternatives considered**:
  - Raw `CGEventKeyboardSetUnicodeString` per keystroke: unreliable with Electron/Chromium/WeChat multiline IME editors and drops characters on rapid bursts.
  - Screen-space coordinates from client: breaks immediately whenever the Mac window moves or resizes.

## R6: Daily Rhythm Sleep Strict Curfew Hard Interlock

- **Decision**: Inject a read-only `RemoteCurfewPolicyChecking` closure/protocol from `AppContainer` into `SingleWindowRemoteCoordinator` (and listen to `DailyRhythmManager` revision changes). When formal Sleep Strict Curfew is active (`!isDryRunActive && currentPhase == .active && activeBlock?.enforcementLevel == .strictCurfew && activeBlock?.category == .sleep`), server immediately:
  1. Closes active WebSocket with custom close code `4403` and stops `SCStream` + `VTCompressionSession` within `< 1s`.
  2. Returns `403 Forbidden` JSON (`{ "locked": true, "phaseLabelZH": "...", "phaseLabelEN": "...", "endsAtISO8601": "..." }`) on all `/api/*` endpoints and refuses WebSocket upgrades.
  3. Serves a read-only Locked view on the mobile page with zero unlock buttons.
  During Dry-Run mode, curfew lock does NOT block remote testing. During non-Sleep Exercise breaks allowing remote access, windows belonging strictly to locked Stages are filtered out of `/api/windows` and rejected if targeted.
- **Rationale**: Enforced strictly server-side so even a modified client script cannot bypass Sleep curfew.
- **Alternatives considered**:
  - Client-only hiding of buttons: trivially bypassed and violates SC-003.

## R7: Two-Wave Phased Delivery Plan

- **Decision**: Deliver Feature 006 in two independently reviewed and user-accepted waves:
  - **Wave A (P1 MVP — `US1` + `US3`)**: Persistence DTOs + Keychain pairing + loopback WS/HTTP server + `devgate add winremote` + `ScreenCaptureKit` single-window capture + `VideoToolbox` H.264 + JPEG fallback + iPhone Safari `WebCodecs` viewer + Mac Settings card + MenuBar live indicator & Disconnect/Revoke + Sleep Strict Curfew hard interlock.
  - **Wave B (P1/P2 Complete Control — `US2` + `US4`)**: Normalized touch/double-tap/long-press/drag/scroll/pinch-zoom coordinate mapping + live window bounds clamping + CJK IME mobile input bar with pasteboard snapshot/restore + allowlisted utility key strip + quick window switcher bar + adaptive quality/bitrate/fps backoff & recovery.
- **Rationale**: Keeps batches small, independently testable, and ships a working single-window secure live viewer + curfew interlock in Wave A before adding input injection in Wave B.
