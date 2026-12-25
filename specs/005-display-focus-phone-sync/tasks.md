---

description: "Actionable 3-Wave implementation tasks for Feature 005-display-focus-phone-sync"
---

# Tasks: External Display Control, Focus Intelligence, Phone Live Status & Lock-Screen Synergy

**Input**: Design documents from `/specs/005-display-focus-phone-sync/`

**Prerequisites**: [plan.md](plan.md), [spec.md](spec.md), [research.md](research.md), [data-model.md](data-model.md), [contracts/feature-005-contracts.md](contracts/feature-005-contracts.md), [quickstart.md](quickstart.md)

**Delivery Mode**: 3 sequential, independently verified, independently reviewed, and user-accepted waves (**Wave 1** executes now; **Wave 2** and **Wave 3** begin only after separate user acceptance of the preceding wave).

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (disjoint files, no shared mutable state)
- **[Story]**: User story mapping (`US1`–`US6`)
- File paths are repository-relative; constrained DTO fields cite `data-model.md`.

---

## Phase 1: Setup & Baseline (Wave 1)

- [x] T001 Confirm workspace baseline (`main`, `HEAD: 481af0f79e77313fa3f06dc397dab1f9fefd65f0`), preserve Feature 003 & Feature 004 V2.1 modifications, and confirm read-only boundaries (`Package.swift`, `Sources/OpenStage/Core/Tracker/WindowInventoryCoordinator.swift`, `Sources/OpenStage/Core/Continuity/PreSleepTransitionGate.swift`, `devgate` LaunchAgents) untouched.

---

## Phase 2: Foundational — Backward-Compatible Wave 1 Persistence DTOs

- [x] T002 [P] [US1] Write failing unit tests for Wave 1 DTO backward-compatible decoding, defaults, and constraint clamping in `Tests/OpenStageTests/PhoneStatusAndLockSynergyTests.swift` (covering `CurtainLockPolicyRecord.settleDelayMinutes` `1...15`, `PhoneStatusBridgeConfigRecord.preferredPort` `1024...65500`, `PhoneStatusBridgeConfigRecord.serviceName` `^[a-z0-9_-]{1,24}$` per `data-model.md`).
- [x] T003 [US1] [US2] Add `SleepSettleAutoAction`, `CurtainLockPolicyRecord` (`settleDelayMinutes` clamped `1...15` per `data-model.md`), `PhoneStatusBridgeConfigRecord` (`preferredPort` clamped `1024...65500` and `serviceName` validated against `^[a-z0-9_-]{1,24}$` per `data-model.md`), and runtime-only privacy-safe `PhoneStatusSnapshot` to `Sources/OpenStage/Persistence/DailyRhythmRecords.swift`, plus `decodeIfPresent` fields on `DailyRhythmConfigurationRecord`.

**Checkpoint**: Wave 1 persistence records decode legacy Feature 004 JSON with zero data loss and enforce every `data-model.md` constraint.

---

## Phase 3: Wave 1 — User Story 1: Phone Live Status Perception (Priority: P1)

**Goal**: Strictly read-only loopback (`127.0.0.1`) HTTP/1.1 mobile status web app + `/status.json` mounted via `devgate add rhythm` at `/svc/rhythm/`.

**Independent Test**: Enable Phone Live Status, poll `GET /status.json` (`200 OK`, zero private notes/stages) and `POST /status.json` (`405`), verify port-collision auto-fallback, and test live countdown updates on iPhone Safari over Tailnet.

### Tests (RED first)
- [x] T004 [P] [US1] Add failing codec, privacy-exclusion, method-rejection (`405`), oversized-request (`400`), real loopback `URLSession`, and port-collision fallback tests in `Tests/OpenStageTests/PhoneStatusAndLockSynergyTests.swift`.
- [x] T005 [P] [US1] Add failing scheduler `nextUpcomingBlock` tests (same-day, skipped weekday, midnight crossing) in `Tests/OpenStageTests/PhoneStatusAndLockSynergyTests.swift`.

### Implementation
- [x] T006 [US1] Create `Sources/OpenStage/System/Lifecycle/PhoneStatusHTTPServer.swift` implementing `DevgateRouteRegistering` (`LiveDevgateRouteRegistrar` validating `serviceName` `^[a-z0-9_-]{1,24}$` per `data-model.md` before `devgate add`/`rm`, fail-open), `PhoneStatusHTTPCodec` (`GET`/`HEAD` only, `405` otherwise, `4096` byte cap, `Cache-Control: no-store`, relative `./status.json` & `./manifest.json`, zero-CDN dark/light mobile PWA HTML), `PhoneStatusServing`, `NoOpPhoneStatusServer`, and `LivePhoneStatusHTTPServer` (`Network.framework` `NWListener` bound strictly to `127.0.0.1` across `preferredPort...(preferredPort + 20)` per `data-model.md`).
- [x] T007 [US1] Add `nextUpcomingBlock(config:at:calendar:)` to `Sources/OpenStage/Core/DailyRhythm/DailyRhythmScheduler.swift`.

---

## Phase 4: Wave 1 — User Story 2: 3-Layer Curtain & System Lock-Screen Synergy (Priority: P1)

**Goal**: Keep display awake during non-sleep full-screen breaks, trigger Sleep settle-delay display sleep / OS lock (suppressed in Dry-Run), and re-cover active curtains within `1s` on OS unlock/wake.

**Independent Test**: Verify `IOPMAssertion` acquire/release lifecycle on active Exercise vs Sleep, Sleep settle-delay timer reset on user interaction / pause on pass modal / Dry-Run suppression, and `.screenLocked` → `.screenUnlocked` re-cover callback (plus clean Morning Handoff when expired).

### Tests (RED first)
- [x] T008 [P] [US2] Add failing 3-layer lock synergy tests (break keep-awake, Dry-Run suppression, `.displaySleep`/`.lockScreen` settle triggers, interaction reset, pass-modal pause, post-unlock re-cover vs morning expiry) in `Tests/OpenStageTests/PhoneStatusAndLockSynergyTests.swift`.
- [x] T009 [P] [US1] [US2] Add failing end-to-end headless `E2EM8AppHarness` integration test in `Tests/OpenStageE2ETests/Feature005IntegrationE2ETests.swift` covering `stageSleepWakeGate` routing, Phone Live Status start/stop/preview updates, and `performSafeRecovery()` full reset.

### Implementation
- [x] T010 [US2] Create `Sources/OpenStage/System/Lifecycle/SystemLockAndWakeController.swift` implementing `SystemLockAndWakeControlling`, `NoOpSystemLockAndWakeController`, and `LiveSystemLockAndWakeController` (idempotent `IOKit.pwr_mgt` `IOPMAssertionCreateWithName`/`IOPMAssertionRelease` + `deinit`, supervised `/usr/bin/pmset displaysleepnow`, and isolated `dlopen`/`dlsym` `SACLockScreenImmediate` with automatic `displaySleep` fallback).
- [x] T011 [US1] [US2] Update `Sources/OpenStage/Core/DailyRhythm/DailyRhythmManager.swift` to accept `lockController`, `phoneStatusServer`, and optional `sleepSettleDelayOverrideSeconds`; add `buildPhoneStatusSnapshot()`, `pushPhoneStatusSnapshot()`, `updatePhoneStatusBridgeConfig(_:)`, `updateCurtainLockPolicy(_:)`, `notifyCurtainUserInteraction()`, `setCurtainPassModalOpen(_:)`, `handleSystemLifecycleEvent(_:)`, `onForceReCoverCurtain`, display-awake assertion sync, Sleep settle-delay timer sync, and full teardown in `performSafeRecovery()` and `shutdown()`.
- [x] T012 [US2] Update `Sources/OpenStage/UI/Overlays/DailyRhythmOverlayController.swift` with `onUserInteraction`, `onPassModalVisibilityChanged`, and `reAssertOverlayWindows(displayFrames:)`.
- [x] T013 [US1] [US2] Wire `AppContainer.swift` (live vs NoOp adapters, `stageSleepWakeGate.subscribeTransitions()` task cancelled in `shutdown()`), `DailyRhythmCoordinator.swift` (`pushPhoneStatusSnapshot()`), and `SettingsWiring.swift` (`onUserInteraction`, `onPassModalVisibilityChanged`, `onForceReCoverCurtain`).
- [x] T014 [US1] [US2] Add **Lock-Screen Synergy** card (Tab 2) and **Phone Live Status** card (Tab 3) to `Sources/OpenStage/UI/Settings/Panels/DailyRhythmSettingsPanel.swift` plus exact bilingual keys in `Resources/Localizations/en.lproj/Localizable.strings` and `Resources/Localizations/zh-Hans.lproj/Localizable.strings`.

---

## Phase 5: Wave 1 Verification, Independent Review, GateHarness Seal & Deploy

- [x] T015 [US1] [US2] Run `plutil -lint`, `swift build --build-tests -Xswiftc -warnings-as-errors`, and `swift test --skip-build --no-parallel --filter "PhoneStatusAndLockSynergyTests|Feature005IntegrationE2ETests|DailyRhythm|M4LocalizationAndUIPolishTests|Wave0To4UIDesignSystemAuditTests"`.
- [x] T016 [US1] [US2] Update `.harness/changed-files.txt` with Wave 1 added files and launch a fresh independent reviewer subagent (`Feature 005 Wave 1 Reviewer`); resolve ALL P0–P3 findings until `Verdict: PASS` (`0 open P0–P3`). Keep reviewer open until user accepts Wave 1.
- [x] T017 [US1] [US2] Seal zero-drift GateHarness receipt (`gate test` full `OpenStageTests`), build Developer ID signed `build/OpenStage.app`, run full `OpenStageE2ETests` (incl. `BundleAndDocsM8Tests`), pass `gate check`, deploy to `/Applications/OpenStage.app`, verify live PID / clean logs / `devgate` health / `devgate sync-herdr`, and submit Wave 1 for user acceptance.

**Wave 1 Checkpoint (STOP)**: Await explicit user acceptance of Wave 1 before closing the Wave 1 reviewer or starting Wave 2.

---

## Phase 6: Wave 2 — User Story 3: External Display Control, Resolution & Anti-Drift (Priority: P1 — Pending Wave 1 Acceptance)

- [x] T018 [P] [US3] Write failing unit tests in `Tests/OpenStageTests/ExternalDisplayControlTests.swift` covering VCP `0x12`/`0x62`/`0x60` packet codecs, 120ms write debounce, `DisplayWarmPreset` & `softwareDimOpacity` clamping `0.0...0.75` (`data-model.md`), `DisplayModeController` 15s auto-revert token, and saved arrangement restoration.
- [x] T019 [US3] Add `DisplayControlRecords.swift` (`DisplayWarmPreset`, `DisplayInputSourcePreset`, `DisplayResolutionPresetRecord`, `SavedDisplayArrangementRecord`, `PerDisplayControlPreferenceRecord` with `softwareDimOpacity` `0.0...0.75` & `warmTintOpacity` `0.0...0.55` per `data-model.md`, `DisplayControlConfigurationRecord`) and `DisplayControlStore.swift` + path in `AppSupportPaths.swift`.
- [x] T020 [US3] Extend `Sources/OpenStage/System/Display/DisplayDDCBridge.swift` with `DisplayVCPFeature` (`0x10`/`0x12`/`0x62`/`0x60`), `DisplayHardwareControlling`, and 120ms trailing write debounce.
- [x] T021 [US3] Create `Sources/OpenStage/System/Display/DisplayModeController.swift` (usable HiDPI/standard modes, `CGConfigureDisplayWithDisplayMode`, 15s auto-revert token, arrangement restore) and integrate reconnect restoration in `MonitorManager.swift`.
- [x] T022 [US3] Add opt-in `NX_SYSDEFINED` brightness/volume key interception hook in `EventTapThread.swift` (released immediately on toggle-off / Safe Recovery) and single-layer glass `DisplayControlHUDController.swift`.
- [x] T023 [US3] Upgrade `CircadianWarmTintOverlayController.swift` to composite per-display software dimming alpha + warm eye-care preset inside a single click-through `NSWindow`.
- [x] T024 [US3] Add DDC sliders, input source picker, key-takeover toggle, warm presets, deep dimming slider, and resolution preset selector (with 15s confirm/revert banner) to `MonitorsSettingsPanel.swift` + EN/ZH keys + Wave 2 tests, independent review, GateHarness seal, deploy, and user acceptance.

---

## Phase 7: Wave 3 — User Stories 4, 5 & 6: Focus Intelligence, Soundscapes, Habit Radar, Themes & Wrap-Up (Priority: P2 — Pending Wave 2 Acceptance)

- [x] T025 [P] [US4] [US5] [US6] Write failing unit tests in `Tests/OpenStageTests/FocusIntelligenceAndHabitTests.swift` covering `StageBreadcrumbNoteRecord.noteText` (`<= 160` chars), `StageIntentionRuleRecord.principles` (`<= 3` items, `<= 120` chars) & `softDailyBudgetMinutes` (`10...720`), `AmbientSoundscapeConfigRecord` (`volume` `0.0...1.0`, `fadeInSeconds` `0.5...6.0`, `fadeOutSeconds` `0.5...6.0` per `data-model.md`), Sleep-audio mutex, `HabitRadarCalculator` 4-axis normalization & streaks, all 4 `CurtainThemeID` palettes `>= 4.5:1` dark/light WCAG contrast, and `DailyWrapUpBuilder` aggregation.
- [x] T026 [US4] [US5] [US6] Add `FocusIntelligenceRecords.swift`, `FocusIntelligenceStore.swift`, `AppSupportPaths.swift` path, and backward-compatible `deepWorkSessionLogs` / `eyeCareBreakLogs` on `DailyRhythmJournalRecord`.
- [x] T027 [P] [US5] Create `Sources/OpenStage/System/Audio/AmbientSoundscapeEngine.swift` (`pinkNoise` Paul Kellet IIR, `brownNoise` leaky integrator, `gentleRain` stochastic droplets, smooth fade-in/out, output-unplug resilience, mutex with `SleepAudioGuiding`).
- [x] T028 [P] [US4] Create `Sources/OpenStage/Core/Focus/StageFocusTimeTracker.swift` (event-driven per-Stage daily seconds ledger, paused on lock/sleep) and `Sources/OpenStage/UI/Overlays/VisualSpotlightOverlayController.swift` (`.below` active window click-through scrim, `accessibilityReduceMotion`).
- [x] T029 [P] [US6] Create `HabitRadarCalculator.swift` and `DailyWrapUpBuilder.swift` in `Sources/OpenStage/Core/DailyRhythm/`, plus 4 WCAG-verified `CurtainThemeID` palettes in `ObsidianTheme.swift`.
- [x] T030 [US4] [US5] [US6] Integrate 3-second breadcrumb tooltip & IME-safe editor in `StagesBarView.swift`, Stage principles / soft-budget card & 15s Daily Wrap-Up card in `MorningHandoffController.swift`, theme-aware rendering in `DailyRhythmOverlayController.swift`, and Soundscape / Spotlight / Habit Radar diamond chart / Theme selector / Wrap-Up preview controls in `DailyRhythmSettingsPanel.swift` + EN/ZH keys.
- [x] T031 [US4] [US5] [US6] Wave 3 verification, fresh independent review (`Verdict: PASS`, `0 open P0–P3`), GateHarness zero-drift seal, signed deploy to `/Applications/OpenStage.app`, and separate user acceptance.

---

## Dependencies & Execution Order

- Phase 1 → Phase 2 (`T002`–`T003`) → Phase 3 (`US1`) & Phase 4 (`US2`) → Phase 5 (Wave 1 Gate & User Acceptance)
- Wave 1 User Acceptance → Phase 6 (Wave 2: `US3` + Review + User Acceptance)
- Wave 2 User Acceptance → Phase 7 (Wave 3: `US4`–`US6` + Review + User Acceptance)

## Production Task Contract

Every behavior-changing task follows: **Baseline → RED → GREEN → REGRESSION → REAL RUNTIME → FINAL EVIDENCE → DRIFT → REVIEW → ACCEPTANCE**. `[P]` applies strictly to disjoint files with one writer in the shared checkout. No `git commit`/`git push` without explicit user authorization.

## Final Delivery Gate (Per Wave)

- [ ] All specification acceptance scenarios for the wave map to automated tests or real user actions.
- [ ] Normal, boundary, failure, and recovery behavior verified.
- [ ] `plutil -lint`, `swift build --build-tests -Xswiftc -warnings-as-errors`, `OpenStageTests` (GateHarness sealed), `OpenStageE2ETests`, and Developer ID `codesign` pass on final state.
- [ ] Real product behavior observed on signed `/Applications/OpenStage.app`.
- [ ] Zero post-test source drift and zero unintended edits outside owned wave files.
- [ ] Fresh independent reviewer returns `Verdict: PASS` (`0 open P0–P3`).
- [ ] Wave reviewer agent remains open until user explicitly accepts that wave.
