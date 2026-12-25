# Implementation Plan: Single-Window Live Phone Remote Control

**Branch**: `006-single-window-phone-remote` (shared repo checkout `main`, `HEAD: 481af0f79e77313fa3f06dc397dab1f9fefd65f0`) | **Date**: 2026-12-22 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/006-single-window-phone-remote/spec.md`

## Summary

Deliver **Option 4 — Single-Window Live Phone Remote Control** over the user's existing private Tailscale HTTPS gateway with **zero VNC protocol** and **zero third-party SwiftPM dependencies**:
- Mac captures ONLY the selected window via `ScreenCaptureKit` (`SCContentFilter(desktopIndependentWindow:)`), encodes low-latency hardware H.264 via `VideoToolbox` (`VTCompressionSession`, no B-frames, AVCC + `avcC`), and streams over a loopback-only `Network.framework` WebSocket mounted behind `devgate add winremote <port>` (HTTPS 443).
- iPhone Safari (iOS 16.4+) decodes natively via `WebCodecs` `VideoDecoder` onto `<canvas>`, with automatic `0x03` JPEG still-frame fallback for older browsers or weak links.
- Protected by `KeychainSecretStore`-backed pairing PIN + HMAC session cookie + rate-limiting, Mac MenuBar live indicator + 1-click **Disconnect & Revoke**, and server-side **Daily Rhythm Sleep Strict Curfew** hard interlock (`4403` / `403`, zero unlock paths).
- Delivered in **2 independently verified, reviewed, and user-accepted waves**: **Wave A** (P1 MVP: `US1` + `US3`) and **Wave B** (P1/P2 Control: `US2` + `US4`).

## Technical Context

**Language/Version**: Swift 6.0 strict concurrency (`-warnings-as-errors`), self-contained zero-CDN ES2022/HTML/CSS mobile companion

**Primary Dependencies**: Apple system frameworks only (`Foundation`, `Network`, `ScreenCaptureKit`, `VideoToolbox`, `CoreMedia`, `CoreVideo`, `CoreGraphics`, `AppKit`, `ApplicationServices`, `Security`, `CryptoKit`, `SwiftUI`, `os`) — **zero third-party SwiftPM dependencies**

**Storage**: Non-secret config JSON via `AppSupportPaths` (`remote-window-control.json`); pairing verifier, HMAC signing key, and revocation generation stored strictly in `KeychainSecretStore` (`com.openstage.secrets`)

**Testing**: Swift Testing (`OpenStageTests` unit/contract + `OpenStageE2ETests` headless `E2EM8AppHarness`), real loopback HTTP/WS integration tests, GateHarness (`gate test` / `gate check`), real signed `/Applications/OpenStage.app` + real iPhone Safari verification

**Target Platform**: macOS 14.0+ (arm64 Apple Silicon host) + iOS/iPadOS Safari 16.4+ over private Tailscale HTTPS

**Project Type**: Native macOS desktop app (6-layer acyclic SwiftPM package) + embedded single-file mobile PWA

**Performance Goals**: First frame `< 3s` (p95), interactive median latency `< 250ms` on local/mesh Tailnet, `0%` capture/encoding CPU when idle, adaptive bitrate/fps backoff on slow links

**Constraints**: Strictly loopback (`127.0.0.1`) + private Tailnet only; zero VNC; zero public exposure/relays; zero telemetry; zero secrets/frames/typed text written to logs or backups; formal Sleep Strict Curfew hard-locked server-side (`< 1s` disconnect)

**Scale/Scope**: Single-user Mac with 1 active controlling phone session by default (clean preemption on new authorized session)

## Constitution Check

*GATE: Passed before Phase 0 research and re-verified after Phase 1 design.*

| Principle | Status | Verification Notes |
| --- | --- | --- |
| I. Approved Intent & 6-Layer Zero-Dep Architecture | PASS | `spec.md` approved 2026-12-22; `Package.swift` untouched; strict 6-layer DAG; `ObsidianTheme` / single-layer glass / EN+ZH parity / IME safety / `>= 44pt` touch targets planned |
| II. Small Batches & Owned Baselines | PASS | Baseline recorded (`main`, `HEAD: 481af0f79e77313fa3f06dc397dab1f9fefd65f0`); 2-wave delivery (Wave A → user acceptance → Wave B); single writer in shared checkout |
| III. Test First (TDD) | PASS | Every task starts with RED unit/contract/codec tests before minimal GREEN implementation; `-warnings-as-errors` + `--no-parallel` enforced |
| IV. Real Product Verification | PASS | Signed Developer ID `UK7MME38H9` `/Applications/OpenStage.app` + real iPhone Safari over Tailnet HTTPS walkthrough documented in [quickstart.md](quickstart.md) |
| V. Security, Generated Sources & Recovery | PASS | Default-off; Keychain-only secrets; rate-limited pairing; server-side curfew lock; Safe Recovery disables & revokes; zero third-party telemetry |
| VI. Independent Review & User Acceptance | PASS | Fresh independent reviewer per wave (`Verdict: PASS`, `0 open P0–P3`) + separate user acceptance before closing reviewer or starting Wave B |
| VII. Simplicity & Measured Value | PASS | Reuses `KeychainSecretStore`, `LiveDevgateRouteRegistrar`, `WindowThumbnailProvider` SCK patterns, and `DailyRhythmManager` curfew state; zero WebRTC/VNC bloat |

## Project Structure

### Documentation (this feature)

```text
specs/006-single-window-phone-remote/
├── spec.md                         # Approved specification (2026-12-22)
├── plan.md                         # This file
├── research.md                     # Phase 0 decisions (R1–R7)
├── data-model.md                   # Phase 1 DTOs, Keychain keys & state machine
├── quickstart.md                   # Phase 1 verification & real-device walkthrough
├── checklists/requirements.md      # 16/16 spec quality checklist
└── contracts/
    └── feature-006-contracts.md    # HTTP/WS wire format, Swift boundaries & l10n keys
```

### Source Code (repository root)

```text
Sources/OpenStage/Persistence/
├── AppSupportPaths.swift                   # Add remoteWindowControlConfigFile
├── RemoteWindowControlRecords.swift        # NEW: DTOs, clamping, validation
└── RemoteWindowControlStore.swift          # NEW: atomic JSON persistence

Sources/OpenStage/System/RemoteWindow/
├── SingleWindowCaptureProvider.swift       # NEW: SCStream + VTCompressionSession H.264 + JPEG fallback
├── RemoteInputInjector.swift               # NEW (Wave B): live bounds CGEvent + CJK pasteboard snapshot/restore
└── RemoteWindowWebServer.swift             # NEW: loopback NWListener + WebSocket + bilingual PWA shell

Sources/OpenStage/Core/RemoteWindow/
├── RemotePairingAuthManager.swift          # NEW: Keychain PIN/HMAC cookie + rate limiter + revocation
├── RemoteCoordinateMapper.swift            # NEW (Wave B): normalized <-> Quartz window frame math
└── SingleWindowRemoteManager.swift         # NEW: @MainActor @Observable lifecycle, eligibility, curfew interlock

Sources/OpenStage/UI/
├── Settings/Panels/DailyRhythmSettingsPanel.swift  # Or dedicated card in Phone/Remote section (Wave A)
└── MenuBar/MenuBarManager.swift                    # Live connected badge + quick Disconnect (Wave A)

Sources/OpenStage/App/
├── AppContainer.swift                      # Wire live vs NoOp adapters + curfew policy + shutdown cleanup
└── Coordinators/SettingsWiring.swift       # Wire toggle/rotate/disconnect callbacks

Resources/Localizations/
├── en.lproj/Localizable.strings            # Exact Wave A/B EN keys
└── zh-Hans.lproj/Localizable.strings       # Exact Wave A/B ZH keys

Tests/
├── OpenStageTests/SingleWindowRemoteTests.swift        # Unit: DTO, auth, rate-limit, curfew, WS codec, mapper, input bounds
└── OpenStageE2ETests/Feature006RemoteE2ETests.swift    # Headless E2EM8AppHarness integration
```

**Structure Decision**: Extends the existing 6-layer SwiftPM package cleanly by placing hardware/network adapters in `Sources/OpenStage/System/RemoteWindow/`, domain/auth/interlock logic in `Sources/OpenStage/Core/RemoteWindow/`, and DTOs/stores in `Sources/OpenStage/Persistence/`. Reuses `KeychainSecretStore` and `LiveDevgateRouteRegistrar`.

## Complexity Tracking

No Constitution violations (`0` exceptions required).

## Workspace Baseline And Change Ownership

- **Repository and revision**: `/Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage`, branch `main`, `HEAD: 481af0f79e77313fa3f06dc397dab1f9fefd65f0`.
- **Existing work in progress**: Feature 003, Feature 004 V2.1, Feature 005 Wave 1, Daily Rhythm Dry-Run popup updates, and StagesBar centered 2×2 compact pure icon grid (all preserved intact).
- **Files owned by this change**: Listed in `Source Code` tree above (plus `.harness/changed-files.txt` and `specs/006-single-window-phone-remote/`).
- **Read-only boundaries**: `Package.swift`, `Sources/OpenStage/Core/Tracker/WindowInventoryCoordinator.swift`, `Sources/OpenStage/Core/Continuity/PreSleepTransitionGate.swift`, global `devgate` / Tailscale LaunchAgents.
- **Parallel execution boundary**: Single writer in shared checkout; read-only independent reviewer runs after each wave.
- **Unavailable physical checks**: Automated headless tests cannot render real iPhone Safari `WebCodecs` video decoding or grant macOS TCC permissions; real iPhone Safari + signed `/Applications/OpenStage.app` verification is required during user acceptance per [quickstart.md](quickstart.md).

## Risk And Threat Model

- **Untrusted inputs and outputs**: Mobile HTTP/WS payloads, PIN attempts, window titles, and typed text treated as untrusted. Strictly size-capped (`256B` pairing body, `8192B` WS control JSON, `4096B` UTF-8 text), allowlisted key codes only, normalized coordinates clamped `[0, 1]`, HTML uses `textContent` only (zero XSS sinks), strict CSP.
- **Permission and data boundaries**: Default-off; loopback + existing private Tailscale HTTPS only; `KeychainSecretStore` isolates PIN verifier/HMAC key/revocation generation (excluded from backups/logs); Screen Recording missing fails cleanly with guidance; Accessibility missing degrades cleanly to view-only; zero typed text or captured frames written to disk logs.
- **Concurrency and lifecycle**: Generation-guarded `start()`/`stop()`/`performSafeRecovery()` teardown (same pattern verified in Feature 005 Wave 1); `OSAllocatedUnfairLock` protects `NWListener` / `NWConnection` / `VTCompressionSession` handles including `deinit`; single-slot frame queue drops stale deltas under slow network instead of buffering RAM; single active session preempts prior socket (`4409`).
- **Blast radius**: Worst-case failure leaves user's remote window viewer disabled/disconnected (fail-closed) without affecting local Stages, Daily Rhythm locks, or clipboard (restored asynchronously after paste, guarded by changeCount check).

## Verification And Recovery Design

1. **RED**: Write failing unit & E2E tests covering DTO clamping, pairing/HMAC/rate-limit/revocation, WS codec framing, eligibility filtering, curfew `4403`/`403` interlock, idle teardown, coordinate mapping (Wave B), and text/key allowlist (Wave B).
2. **GREEN**: Implement minimal passing Wave A code first (then Wave B after user acceptance of Wave A).
3. **REGRESSION**: `plutil -lint`, `swift build --build-tests -Xswiftc -warnings-as-errors`, `swift test --no-parallel --filter "^OpenStageTests\."` (via `~/.local/bin/gate test`), `./scripts/build_app.sh` + Developer ID `codesign`, `swift test --no-parallel --filter "^OpenStageE2ETests\."`.
4. **REAL PRODUCT**: Install signed `/Applications/OpenStage.app`, run [quickstart.md](quickstart.md) walkthrough on real iPhone Safari over Tailnet HTTPS (enable → pair → single window view → disconnect/revoke → curfew lock → Wave B touch/scroll/zoom/CJK input).
5. **EVIDENCE**: Record exact build/test/E2E counts, `CDHash`, live PID, clean logs, and real iPhone check results.
6. **DRIFT CHECK**: Run `~/.local/bin/gate check` confirming `[G1]`/`[G2]`/`[G3]` `PASS` with zero source edits after receipt.
7. **RECOVERY**: Default-off opt-in; **Disconnect & Revoke** / Safe Recovery immediately stops capture, unregisters `devgate` route, bumps revocation generation, and clears active state without altering Stages or Daily Rhythm data.
8. **INDEPENDENT REVIEW**: Launch a fresh read-only reviewer subagent per wave; resolve ALL P0–P3 findings until `Verdict: PASS` (`0 open P0–P3`) before user acceptance.

## Task Sizing And Stop Conditions

- Each task in `tasks.md` (to be generated by `/speckit-tasks` after plan approval) produces one independently testable increment with exact file ownership.
- STOP immediately after Wave A for independent review + user acceptance before starting Wave B.
- Stop if `Package.swift` would need modification, if a read-only boundary is implicated, or if `git commit`/`git push` is needed (requires separate explicit user authorization).
