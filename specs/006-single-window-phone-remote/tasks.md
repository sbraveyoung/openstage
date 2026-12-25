# Tasks: Single-Window Live Phone Remote Control

**Input**: Design documents from `/specs/006-single-window-phone-remote/`

**Prerequisites**: [plan.md](plan.md), [spec.md](spec.md), [research.md](research.md), [data-model.md](data-model.md), [contracts/feature-006-contracts.md](contracts/feature-006-contracts.md), [quickstart.md](quickstart.md)

**Tests**: Mandatory TDD (RED → GREEN → full regression → GateHarness receipt) per project `AGENTS.md` and Production Task Contract.

**Organization**: Organized by delivery wave and user story priority. **Wave A (`US3` + `US1` MVP)** ships first, completes independent review and user acceptance, and **gates Wave B (`US2` + `US4`)**.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies on incomplete tasks)
- **[Story]**: User story mapping (`[US1]`, `[US2]`, `[US3]`, `[US4]`)
- Exact repository-relative file paths included in every task

## Path Conventions

Six-layer acyclic SwiftPM package (`Package.swift` untouched, zero third-party dependencies):
`Sources/OpenStage/Persistence/`, `Sources/OpenStage/System/RemoteWindow/`, `Sources/OpenStage/Core/RemoteWindow/`, `Sources/OpenStage/UI/`, `Sources/OpenStage/App/`, `Resources/Localizations/`, `Tests/OpenStageTests/`, `Tests/OpenStageE2ETests/`.

**Read-only / forbidden boundaries**: `Package.swift`, `Sources/OpenStage/Core/Tracker/WindowInventoryCoordinator.swift`, `Sources/OpenStage/Core/Continuity/PreSleepTransitionGate.swift`, and global `devgate` / Tailscale LaunchAgents. Preserve all existing uncommitted Feature 003 / 004 / 005 Wave 1 / Dry-Run / StagesBar baseline edits.

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Establish baseline ownership, directory structure, and test-first scaffolds

- [x] T001 Confirm read-only boundary cleanliness (`Package.swift`, `WindowInventoryCoordinator.swift`, `PreSleepTransitionGate.swift`) and record Feature 006 Wave A planned file ownership in `.harness/changed-files.txt`
- [x] T002 Create Wave A directories and failing test scaffolds in `Tests/OpenStageTests/SingleWindowRemoteTests.swift` and `Tests/OpenStageE2ETests/Feature006RemoteE2ETests.swift` (TDD RED baseline covering DTOs, auth, codecs, live loopback WS, coordinator lifecycle, curfew interlock, and headless `E2EM8AppHarness` flows)

---

## Phase 2: Foundational (DTOs & Atomic Persistence)

**Purpose**: Shared non-secret configuration DTOs, runtime state enums, and atomic persistence blocking all user stories

**⚠️ CRITICAL**: Must finish before US1/US3/US2/US4 production implementation.

- [x] T003 Add `remoteWindowControlConfigFile` (`remote-window-control.json`) to `Sources/OpenStage/Persistence/AppSupportPaths.swift` and create `Sources/OpenStage/Persistence/RemoteWindowControlRecords.swift` implementing `RemoteWindowControlConfigRecord` and `RemoteVideoQualityPreset` per `data-model.md` (`RemoteWindowControlConfigRecord.schemaVersion`, `RemoteWindowControlConfigRecord.enabled`, `RemoteWindowControlConfigRecord.preferredPort`, `RemoteWindowControlConfigRecord.registerWithDevgate`, `RemoteWindowControlConfigRecord.serviceName`, `RemoteWindowControlConfigRecord.idleTimeoutMinutes`, `RemoteWindowControlConfigRecord.qualityPreset`, `RemoteWindowControlConfigRecord.allowInputControl`, `RemoteWindowControlConfigRecord.excludedBundleIDs`, `RemoteVideoQualityPreset`), plus ephemeral `RemoteTransportMode`, `RemoteSessionPhase`, `RemoteSessionStatus` (`RemoteSessionStatus.phase`, `RemoteSessionStatus.listeningPort`, `RemoteSessionStatus.localURL`, `RemoteSessionStatus.privateURL`, `RemoteSessionStatus.warning`, `RemoteSessionStatus.activeWindowID`, `RemoteSessionStatus.activeAppName`, `RemoteSessionStatus.isInteractive`, `RemoteSessionStatus.transportMode`, `RemoteSessionStatus.connectedSince`, `RemoteSessionStatus.lastHeartbeatAt`), `EligibleWindowDescriptor` (`EligibleWindowDescriptor.windowID`, `EligibleWindowDescriptor.appName`, `EligibleWindowDescriptor.title`, `EligibleWindowDescriptor.width`, `EligibleWindowDescriptor.height`, `EligibleWindowDescriptor.aspectRatio`, `EligibleWindowDescriptor.isFrontmost`), and `RemoteCurfewLockState`
- [x] T004 Create `Sources/OpenStage/Persistence/RemoteWindowControlStore.swift` implementing `RemoteWindowControlLoadResult`, `RemoteWindowControlStoring`, atomic `DurableFile` persistence with corrupt-file quarantine returning fail-closed default (`RemoteWindowControlConfigRecord.enabled` from `data-model.md`), and `InMemoryRemoteWindowControlStore`

**Checkpoint**: Foundational DTOs and persistence ready — Wave A (`US3` + `US1`) implementation can proceed.

---

## Phase 3: User Story 3 — Security Boundary, Mac Kill Switch & Sleep Strict Curfew Interlock (Priority: P1, Wave A)

**Goal**: Strictly default-off, Keychain-backed revocable pairing with escalating lockout, loopback + private Tailscale HTTPS boundary, Mac kill switch, and unbypassable server-side Sleep Strict Curfew interlock (`4403` / `403`).

**Independent Test**: Verify fresh launch binds zero listeners; verify wrong PINs trigger `30s`/`60s`/`300s` cooldowns; verify cookie tampering/revocation returns `401`/`4401`; verify Disconnect & Revoke terminates active WS `< 1s`; verify formal Sleep Strict Curfew closes WS with `4403` and returns `403` with zero unlock controls while Dry-Run remains non-blocking.

### Tests for User Story 3 (RED First)

- [x] T005 [P] [US3] Write failing unit tests in `Tests/OpenStageTests/SingleWindowRemoteTests.swift` covering DTO clamping/sanitization, `RemotePairingAuthManager` Keychain isolation/constant-time checks/5-failure escalating lockout/revocation/Safe Recovery, `RemoteWindowHTTPCodec` security headers/CSP/oversized body rejection/curfew `403`, and `SingleWindowRemoteManager` curfew `4403`/Dry-Run/Exercise locked-Stage filtering/Safe Recovery/concurrent `start()` vs `stop()` race safety

### Implementation for User Story 3

- [x] T006 [US3] Implement `Sources/OpenStage/Core/RemoteWindow/RemotePairingAuthManager.swift` with `PairingVerificationResult`, `PairingRateLimiterState` (`PairingRateLimiterState.consecutiveFailures`, `PairingRateLimiterState.lockedUntil` per `data-model.md`), and `SecretStoring` / `KeychainSecretStore` entries (`remote.pairing.pin_salt.v1`, `remote.pairing.pin_hash.v1`, `remote.session.signing_key.v1`, `remote.session.revocation_gen.v1` per `data-model.md`), `SecRandomCopyBytes` 6-digit PIN, constant-time SHA-256 & HMAC-SHA256 cookie signing/verification, `rotatePIN()`, `revokeAllSessions()`, and `clearForSafeRecovery()` with zero secret logging
- [x] T007 [US3] Add `RemoteWindowHTTPCodec` security headers, `POST /api/pair` (256B body cap, `HttpOnly; Secure; SameSite=Strict; Path=./` cookie), `POST /api/logout`, `GET /api/state`, curfew-locked `403` responses, and `RemoteCurfewLockState` enforcement inside `Sources/OpenStage/System/RemoteWindow/RemoteWindowWebServer.swift`
- [x] T008 [US3] Add MenuBar live indicator and 1-click Disconnect action (`remoteWindowActiveAppName`, `onDisconnectRemoteWindow`, `onOpenRemoteWindowSettings`) in `Sources/OpenStage/UI/MenuBar/MenuBarManager.swift` (visible only while streaming)

**Checkpoint**: Security, pairing, revocation, and curfew interlock contracts proven independently.

---

## Phase 4: User Story 1 — Select & View a Single Live Window on Phone (Priority: P1, Wave A)

**Goal**: Capture ONLY the selected Mac window via `ScreenCaptureKit`, encode low-latency hardware H.264 via `VideoToolbox` (with `0x03` JPEG fallback), serve over loopback `NWListener` + pure Swift RFC 6455 WebSocket behind `devgate add winremote <port>`, and render full-bleed inside a self-contained zero-CDN bilingual mobile PWA (`WebCodecs` `VideoDecoder` + JPEG fallback).

**Independent Test**: Enable remote in Mac Settings, pair over private URL, select one eligible window, confirm first frame `< 3s` containing only that window, close phone tab to confirm capture stops immediately (`0%` idle capture), and confirm second authorized WS preempts first with close `4409`.

### Tests for User Story 1 (RED First)

- [x] T009 [P] [US1] Write failing codec, loopback TCP HTTP+WS integration, and single-window manager tests in `Tests/OpenStageTests/SingleWindowRemoteTests.swift` covering `RemoteBinaryFrameCodec` 12-byte big-endian envelope (`0x01`/`0x02`/`0x03`), `RemoteWebSocketCodec` RFC 6455 accept vector/masking/`1002`/`1009`/`4401`/`4403`/`4409`, `GET /` zero XSS sinks + relative `./` paths, `GET /manifest.json`, port-collision scan, `4409` preemption, idle timeout, lock/sleep pause, missing Screen Recording warning, and missing Accessibility view-only degradation

### Implementation for User Story 1

- [x] T010 [P] [US1] Create `Sources/OpenStage/System/RemoteWindow/SingleWindowCaptureProvider.swift` implementing `RemoteCaptureEvent`, `SingleWindowCaptureProviding`, `NoOpSingleWindowCaptureProvider`, and `LiveSingleWindowCaptureProvider` (`SCContentFilter(desktopIndependentWindow:)` single-window-only `SCStream`, `VTCompressionSession` low-latency H.264 AVCC + `avcC` atom + `avc1.PPCCLL`, `CIContext` `0x03` JPEG fallback per `RemoteVideoQualityPreset` in `data-model.md`, `OSAllocatedUnfairLock` teardown in `deinit`)
- [x] T011 [US1] Complete `Sources/OpenStage/System/RemoteWindow/RemoteWindowWebServer.swift` with `RemoteBinaryFrameCodec`, `RemoteWebSocketCodec` (`CryptoKit.Insecure.SHA1`), bilingual zero-CDN `WebCodecs`+JPEG PWA (`textContent`-only DOM, Obsidian dark/light `>= 4.5:1` contrast, `>= 44px` controls, `prefers-reduced-motion`, read-only curfew lock screen), `LiveRemoteWindowWebServer` (loopback `.ipv4(.loopback)`, `allowLocalEndpointReuse = false`, port scan `preferredPort...+20`, `DevgateRouteRegistering`, single-slot video backpressure, `4409` preemption, Swift 6 `ObjectIdentifier(listener)` + `Task<Void, Never>` cleanup), and `NoOpRemoteWindowWebServer`
- [x] T012 [US1] Create `Sources/OpenStage/Core/RemoteWindow/SingleWindowRemoteManager.swift` (`@MainActor @Observable`) coordinating `RemoteWindowControlStoring`, `RemotePairingAuthManager`, `SingleWindowCaptureProviding`, and `RemoteWindowWebServing` with generation-guarded `start()`/`stop()`/`setEnabled(_:)`/`updateConfiguration(_:)`/`rotatePairingPIN()`/`disconnectAndRevoke()`/`performSafeRecovery()`/`shutdownAndAwaitCleanup()`, `eligibleWindows()` privacy/locked-Stage filtering, Wave A client messages (`selectWindow`, rate-limited `requestKeyframe`, `setMode`, `ping`), `syncCurfewPolicy(_:)`, `handleSystemLifecycleEvent(_:)`, idle timeout watchdog, and `onStatusChanged` callback (`RemoteSessionPhase` and `RemoteSessionStatus` in `data-model.md`)
- [x] T013 [US1] Add headless E2E tests in `Tests/OpenStageE2ETests/Feature006RemoteE2ETests.swift` covering fresh default-off launch, EN/ZH Settings render, MenuBar live badge & Disconnect, Sleep Strict Curfew interlock vs Dry-Run pass-through, Safe Recovery reset, and `SettingsBackupService` zero-secret export

**Checkpoint**: Wave A core streaming, transport, auth, and E2E logic complete.

---

## Phase 5: Wave A UI, AppContainer Wiring & Verification Gate *(STOP for User Acceptance)*

**Purpose**: Integrate Wave A cleanly into Settings, MenuBar, AppContainer, DailyRhythmCoordinator, and EN/ZH localization, then verify, review, seal, and deploy signed `/Applications/OpenStage.app`.

- [x] T014 Update `Sources/OpenStage/UI/Settings/SettingsViewModel.swift` (optional `singleWindowRemoteManager`), `Sources/OpenStage/UI/Settings/Panels/DailyRhythmSettingsPanel.swift` (Tab 3 `singleWindowRemoteSection` using `flatCard`, `ObsidianTheme`, `.labelsHidden()`, PIN reveal/copy/rotate, URL copy/open, Disconnect & Revoke, quality preset, idle timeout, allow-input toggle, missing TCC permission warnings, and Safe Recovery hook), and exact Wave A bilingual keys in `Resources/Localizations/en.lproj/Localizable.strings` and `Resources/Localizations/zh-Hans.lproj/Localizable.strings` (100% parity, zero orphans, no inline interpolated `Text("...")`)
- [x] T015 Wire `SingleWindowRemoteManager` (live vs NoOp adapters, injected `secretStore` & `drCommandExecutor`), `stageSleepWakeGate` lock/sleep forwarding, `shutdown()` cleanup in `Sources/OpenStage/App/AppContainer.swift`, curfew policy sync in `Sources/OpenStage/App/Coordinators/DailyRhythmCoordinator.swift`, and MenuBar/Settings callbacks in `Sources/OpenStage/App/Coordinators/SettingsWiring.swift`
- [x] T016 Run Wave A verification (`plutil -lint`, `swift build --build-tests -Xswiftc -warnings-as-errors`, targeted `SingleWindowRemote|Feature006|DailyRhythm|M4LocalizationAndUIPolishTests|Wave0To4UIDesignSystemAuditTests`, `git diff --check`, forbidden-files zero diff), launch fresh independent reviewer (`Feature 006 Wave A Reviewer`), resolve ALL P0–P3 findings until `Verdict: PASS` (`0 open P0–P3`) — keeping reviewer alive until user acceptance
- [x] T017 Seal Wave A with `~/.local/bin/gate test` (`^OpenStageTests\.`), build Developer ID signed `.app` (`./scripts/build_app.sh` + `codesign` `UK7MME38H9`), run full `^OpenStageE2ETests\.`, gracefully replace/launch `/Applications/OpenStage.app` (wait for exit, `ditto`, verify matching `CDHash` & live PID & 0 new errors), run `~/.local/bin/devgate sync-herdr`, verify `~/.local/bin/gate check` (`[G1]`/`[G2]`/`[G3]` PASS), and **STOP for user Wave A acceptance**

**Checkpoint**: Wave A (`US1` + `US3`) deployed and waiting for explicit user acceptance before Wave B begins.

---

## Phase 6: User Story 2 — Direct Touch, Scroll & Chinese Text Input (Priority: P1, Wave B — Gated on Wave A User Acceptance)

**Goal**: Accurate direct touch, double-tap, long-press, drag, two-finger/scroll-mode scrolling, pinch-zoom, and intact CJK/English text input into live target windows even after move/resize/rotate.

**Independent Test**: Tap, double-tap, long-press, drag, scroll, pinch-zoom corner tap (`<= 4pt`), move/resize window mid-session, and submit Chinese sentence verifying intact delivery and unchanged Mac clipboard.

- [x] T018 [P] [US2] Write failing unit tests in `Tests/OpenStageTests/SingleWindowRemoteTests.swift` for `RemoteCoordinateMapper` (clamping, rotation, pinch-zoom, moved/resized Quartz bounds, `<= 4pt`) and `RemoteInputInjector` bounds (`RemoteInputAction.pointerDown`, `RemoteInputAction.pointerMove`, `RemoteInputAction.pointerUp`, `RemoteInputAction.scroll`, `RemoteInputAction.text` per `data-model.md`) plus CJK pasteboard snapshot/restore
- [x] T019 [US2] Create `Sources/OpenStage/Core/RemoteWindow/RemoteCoordinateMapper.swift` mapping normalized `[0, 1]` coordinates to live Quartz window frames across displays, DPI scales, zoom, and rotation (`RemoteInputAction.pointerDown`, `RemoteInputAction.pointerMove`, `RemoteInputAction.pointerUp`, `RemoteInputAction.scroll` per `data-model.md`)
- [x] T020 [US2] Create `Sources/OpenStage/System/RemoteWindow/RemoteInputInjector.swift` (`RemoteInputInjecting`, `LiveRemoteInputInjector`, `NoOpRemoteInputInjector`) enforcing live bounds checks, `CGEvent` mouse/scroll injection, and `NSPasteboard` changeCount-guarded snapshot/restore for `RemoteInputAction.text` (`<= 4096` UTF-8 bytes, never logged, per `data-model.md`)
- [x] T021 [US2] Wire gesture canvas, pinch-zoom viewport, scroll mode, and IME-safe mobile text-entry bar in `Sources/OpenStage/System/RemoteWindow/RemoteWindowWebServer.swift` and `Sources/OpenStage/Core/RemoteWindow/SingleWindowRemoteManager.swift`

---

## Phase 7: User Story 4 — Quick Window Switcher, Utility Keys & Adaptive Fallback (Priority: P2, Wave B — Gated on Wave A User Acceptance)

**Goal**: Top quick window switcher bar, slim utility key strip (`Esc`, `Return`, `Tab`, arrows, Copy, Paste, Undo), and adaptive bitrate/fps backoff + JPEG recovery feedback.

**Independent Test**: Switch between two windows from mobile top bar, trigger utility keys, throttle throughput and verify smooth quality backoff without session drop, and force missing `VideoDecoder` to verify readable JPEG fallback.

- [x] T022 [P] [US4] Write failing unit tests in `Tests/OpenStageTests/SingleWindowRemoteTests.swift` for `RemoteInputAction.key` strict allowlist, `RemoteInputAction.selectWindow` eligibility check, `RemoteInputAction.requestKeyframe` rate limiting, `RemoteInputAction.setMode`, and adaptive quality step-down/step-up (`data-model.md`)
- [x] T023 [US4] Implement strict `RemoteInputAction.key` allowlist (`escape`, `return`, `tab`, `backspace`, `arrowUp`, `arrowDown`, `arrowLeft`, `arrowRight`, `copy`, `paste`, `undo` per `data-model.md`), `selectWindow` transition without desktop flash, and adaptive bitrate/fps backoff (`RemoteVideoQualityPreset` per `data-model.md`) in `Sources/OpenStage/System/RemoteWindow/SingleWindowCaptureProvider.swift` and `Sources/OpenStage/Core/RemoteWindow/SingleWindowRemoteManager.swift`
- [x] T024 [US4] Add mobile quick window switcher bar, `>= 44px` utility key strip, and transport/backoff status pill in `Sources/OpenStage/System/RemoteWindow/RemoteWindowWebServer.swift` plus any new Wave B EN/ZH keys in `Resources/Localizations/en.lproj/Localizable.strings` and `Resources/Localizations/zh-Hans.lproj/Localizable.strings`

---

## Phase 8: Final Polish & Cross-Cutting Verification (Wave B Gate)

- [x] T025 Update `Tests/OpenStageE2ETests/Feature006RemoteE2ETests.swift` and `.harness/changed-files.txt` for Wave B coverage, verify `plutil -lint`, strict build, targeted & full `gate test`, signed `.app`, `OpenStageE2ETests`, and live `/Applications/OpenStage.app` deployment per `quickstart.md`
- [x] T026 Launch fresh independent Wave B reviewer, resolve ALL P0–P3 findings until `Verdict: PASS` (`0 open P0–P3`), run `gate check`, and submit Wave B for separate user acceptance

---

## Dependencies & Execution Order

- **Phase 1 (Setup)** → **Phase 2 (Foundational DTOs/Store)** → **Phase 3 (`US3`, Wave A)** & **Phase 4 (`US1`, Wave A)** → **Phase 5 (Wave A UI/Wiring/Review/Deploy/User Acceptance Gate)**
- **HARD GATE**: Phase 6 (`US2`, Wave B), Phase 7 (`US4`, Wave B), and Phase 8 MUST NOT begin until the user explicitly accepts Wave A.
- Parallel opportunities within Wave A: `T005` & `T009` test authoring; `T006` (`RemotePairingAuthManager`) & `T010` (`SingleWindowCaptureProvider`) disjoint files after `T003`–`T004`.

## Parallel Example (Wave A)

```text
After T004:
  - Write T005 + T009 tests in Tests/OpenStageTests/SingleWindowRemoteTests.swift (single writer)
  - Implement T006 (Core/RemoteWindow/RemotePairingAuthManager.swift) and T010 (System/RemoteWindow/SingleWindowCaptureProvider.swift) in parallel
  - Implement T007+T011 (System/RemoteWindow/RemoteWindowWebServer.swift) and T008 (UI/MenuBar/MenuBarManager.swift)
  - Integrate T012 (SingleWindowRemoteManager.swift) → T013–T015 → T016–T017
```

## Implementation Strategy

- **MVP First (Wave A = `US1` + `US3`)**: Deliver secure, revocable, curfew-locked single-window live viewing on iPhone Safari with zero VNC and zero third-party deps. Stop at `T017` for independent review + user acceptance.
- **Incremental Delivery (Wave B = `US2` + `US4`)**: Add direct touch, scroll, pinch-zoom, CJK input, quick switcher, utility keys, and adaptive backoff after Wave A acceptance.

## Final Delivery Gate (Wave A)

- [x] Wave A acceptance scenarios (`US1` + `US3`) map to passing unit/E2E tests or real iPhone Safari walkthrough steps.
- [x] Normal, boundary, failure, and recovery behaviors checked.
- [x] `plutil -lint`, `swift build --build-tests -Xswiftc -warnings-as-errors`, `gate test` (`^OpenStageTests\.`), Developer ID `codesign`, and `^OpenStageE2ETests\.` pass on final state.
- [x] Real `/Applications/OpenStage.app` deployed and verified live (`CDHash`, PID, 0 new errors); iPhone Safari checklist provided.
- [x] `Package.swift`, `WindowInventoryCoordinator.swift`, `PreSleepTransitionGate.swift`, and global `devgate`/Tailscale LaunchAgents remain untouched.
- [x] `gate check` reports `[G1]`/`[G2]`/`[G3]` PASS with zero post-test source drift.
- [x] Fresh independent Wave A reviewer reports `Verdict: PASS` (`0 open P0–P3`) and remains alive until user acceptance.
