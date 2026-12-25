# Tasks: Daily Rhythm, Stage Curfew & Sleep Wind-Down (`004-daily-rhythm-curfew`)

**Input**: Approved design artifacts in `specs/004-daily-rhythm-curfew/` (`spec.md`, `plan.md`, `research.md`, `data-model.md`, `contracts/daily-rhythm-contracts.md`, `quickstart.md`)

**Production Contract**: Every behavior-changing task follows **Baseline → RED → GREEN → REGRESSION → REAL RUNTIME → FINAL EVIDENCE → DRIFT → REVIEW → ACCEPTANCE**. Single writer in shared checkout; zero third-party SwiftPM dependencies; zero changes to `WindowInventoryCoordinator.swift`, `devgate`, or Tailscale; zero `git commit` / `git push` without explicit user authorization.

---

## Batch 0 — Setup & Baseline

- [x] **T001** Capture `.harness/workspace-baseline-004.txt` (branch `main`, HEAD `481af0f79e77313fa3f06dc397dab1f9fefd65f0`, 32 preserved Feature 003 entries, read-only boundaries) and generate this `tasks.md`.

---

## Batch 1 — Persistence (`OpenStagePersistence`) & Pure Scheduler (`OpenStageCore`) [TDD]

- [x] **T002** [US1][US2][US3][US6][US7] Write RED tests in `Tests/OpenStageTests/DailyRhythmPersistenceAndSchedulerTests.swift` covering `AppSupportPaths` 6 daily-rhythm paths, `DailyRhythmStore` atomic round-trip + `.corrupt` quarantine fail-open + Markdown journal appends, 4 built-in templates (`Sleep`, `Lunch`, `Afternoon Exercise` w/ remote kept online, `Dinner`), schedule/overlap/14h/denylist/shortcut/gradual validation, multi-week Gradual Phase-Advance (`calendarDays`, `compliantNights`, `fixedWakeAnchor`, `shiftWithStart`, `paused`, DST/midnight crossing), wall-clock phase state machine, 4 dynamic circadian nudges, and 7-day trend + `phoneFreeBedStreak`. Observe expected failure (RED).
- [x] **T003** [US1][US2][US3][US6][US7] Implement GREEN for Batch 1:
  - Owned files: `Sources/OpenStage/Persistence/AppSupportPaths.swift` (edit), `Sources/OpenStage/Persistence/DailyRhythmRecords.swift` (new), `Sources/OpenStage/Persistence/DailyRhythmStore.swift` (new), `Sources/OpenStage/Core/DailyRhythm/DailyRhythmScheduler.swift` (new).
  - Verify: `swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build --no-parallel --filter "DailyRhythmPersistenceAndSchedulerTests"`.

---

## Batch 2 — System Adapters (`OpenStageSystem`) [TDD]

- [x] **T004** [US4][US6][US7] Write RED tests in `Tests/OpenStageTests/DailyRhythmSystemAdaptersTests.swift` covering `DisplayDDCPacketCodec` Get/Set XOR checksum + clamping + retry + fallback, `SystemShortcutRunner` name validation + `list` parsing + discrete-argv `run` + timeout/error capture, `RemoteEntrypointSafetyDenylist` (OpenStage, `devgate`, `com.cua-driver.daemon`, Tailscale, system bundle IDs) + running-only tracking + relaunch observer + mock `launchctl`, and `BreathingAudioEngine` cadence + local audio validation + mute/stop lifecycle. Observe expected failure (RED).
- [x] **T005** [US4][US6][US7] Implement GREEN for Batch 2:
  - Owned files: `Sources/OpenStage/System/Display/DisplayDDCBridge.swift` (new), `Sources/OpenStage/System/Lifecycle/SystemShortcutRunner.swift` (new), `Sources/OpenStage/System/Lifecycle/RemoteEntrypointController.swift` (new), `Sources/OpenStage/System/Audio/BreathingAudioEngine.swift` (new).
  - Keep `OpenStageSystem` dependent strictly on `OpenStagePersistence`.
  - Verify: `swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build --no-parallel --filter "DailyRhythmSystemAdaptersTests"`.

---

## Batch 3 — Core Coordinator & Stage Lock Gate (`OpenStageCore`) [TDD]

- [x] **T006** [US1][US2][US3][US4][US5][US6][US7] Write RED tests in `Tests/OpenStageTests/DailyRhythmManagerAndLockTests.swift` covering `StageManager.stageSwitchGuard` (blocking all navigation paths, bypassing for curfew exit, `nil` no-regression), full Sleep cycle (pre-wind-down cue, wind-down note + phone/lamp ritual, DDC capture before dim, Stage lock, selective remote quit + relaunch block, auto-restore, morning handoff + check-in + sunlight nudge), Afternoon Exercise remote-online preservation, Same-Day Commitment Lock (`<= 30m` + active routing weakening edits to Effective Tomorrow), 60s high-friction Emergency Pass (countdown, exact phrase, 15m pass, auto re-lock, 1-pass quota), Quit Guard + Safe Recovery, crash/reboot reconciliation, 5-step Bedside Phone checklist, and `Test Display Dimming` / `Test Shortcut`. Observe expected failure (RED).
- [x] **T007** [US1][US2][US3][US4][US5][US6][US7] Implement GREEN for Batch 3:
  - Owned files: `Sources/OpenStage/Core/Stage/StageManager.swift` (minimal additive `stageSwitchGuard`, `onStageSwitchBlockedByGuard`, `switchToStageBypassingGuard`, `stashActiveStageForCurfew`), `Sources/OpenStage/Core/DailyRhythm/DailyRhythmManager.swift` (new).
  - Verify: `swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build --no-parallel --filter "DailyRhythmManagerAndLockTests"`.

---

## Batch 4 — UI (`OpenStageUI`), App Wiring (`OpenStage`), Localizations & E2E [TDD]

- [x] **T008** [US3][US5][US6][US7] Write RED tests in `Tests/OpenStageTests/DailyRhythmUIAndL10nTests.swift` covering `ObsidianTheme` circadian token WCAG `>= 4.5:1` contrast (dark & light), `IMEMarkedTextSafeField` (`hasMarkedText()` protection), `CircadianWarmTintOverlayController` click-through multi-display behavior, `DailyRhythmOverlayController` hot-plug + Breathing Ring reduced motion + CBT-I 0-unlock isolation + Emergency Pass 60s/phrase gating, `DailyRhythmSettingsPanel` headless rendering, `openstage://settings/daily-rhythm` route, and `AppDelegate.applicationShouldTerminate` quit guard vs OS power-off pass-through. Observe expected failure (RED).
- [x] **T009** [US1][US2][US3][US4][US5][US6][US7] Implement GREEN for UI, Theme & Localizations:
  - Owned files: `Sources/OpenStage/UI/Shared/ObsidianTheme.swift`, `Sources/OpenStage/UI/Shared/IMEMarkedTextSafeField.swift`, `Sources/OpenStage/UI/Overlays/CircadianWarmTintOverlayController.swift`, `Sources/OpenStage/UI/Overlays/DailyRhythmOverlayController.swift`, `Sources/OpenStage/UI/Overlays/WindDownCardController.swift`, `Sources/OpenStage/UI/Overlays/MorningHandoffController.swift`, `Sources/OpenStage/UI/Settings/Panels/DailyRhythmSettingsPanel.swift`, `Sources/OpenStage/UI/Settings/SettingsModels.swift`, `Sources/OpenStage/UI/Settings/SettingsView.swift`, `Sources/OpenStage/UI/Settings/SettingsViewModel.swift`, `Sources/OpenStage/UI/MenuBar/MenuBarManager.swift`, `Resources/Localizations/en.lproj/Localizable.strings`, `Resources/Localizations/zh-Hans.lproj/Localizable.strings`.
  - Enforce zero bare `Color(red:)` outside `ObsidianTheme.swift`, zero forbidden named colors, zero nested glass, `.labelsHidden()` on Pickers, `>= 44pt` hit targets, `accessibilityReduceMotion`, CJK IME `hasMarkedText()`, and 100% EN/ZH key parity.
- [x] **T010** [US4][US5][US6] Implement App Wiring & Update 6 Panel/Route Count Tests + Add E2E Suite:
  - Owned files: `Sources/OpenStage/App/URLSchemeRouter.swift`, `Sources/OpenStage/App/Coordinators/URLRouteDispatcher.swift`, `Sources/OpenStage/App/AppContainer.swift`, `Sources/OpenStage/App/Coordinators/SettingsWiring.swift`, `Sources/OpenStage/App/AppDelegate.swift`; update count assertions (`12→13`, `15→16`) in `Tests/OpenStageTests/M2Phase3SnapWheelBehaviorTests.swift`, `Tests/OpenStageTests/M3Phase4SwitcherAndGuardTests.swift`, `Tests/OpenStageTests/M5Phase6AlignmentTests.swift`, `Tests/OpenStageTests/M8SettingsURLI18nTests/SettingsPanelsAndOnboardingTests.swift`, `Tests/OpenStageE2ETests/Tier3Wave3M8Tests.swift`, `Tests/OpenStageE2ETests/Wave3F19SettingsOnboardingTests.swift`; create `Tests/OpenStageE2ETests/DailyRhythmEndToEndTests.swift`.
  - Inject no-op/deterministic doubles under `AppRuntimeConfiguration.headless` so existing tests remain side-effect-free.
  - Verify: `swift build --build-tests -Xswiftc -warnings-as-errors`, `DailyRhythmUIAndL10nTests`, `DailyRhythmEndToEndTests`, `Wave0To4UIDesignSystemAuditTests`, `M4LocalizationAndUIPolishTests`, and updated count tests.

---

## Batch 5 — Full Regression, Signed Deploy, Live Checks, Independent Review & GateHarness Seal

- [x] **T011** Run full serial regression (`OpenStageTests` + `OpenStageE2ETests`), build Developer ID signed `build/OpenStage.app` (`TeamIdentifier=UK7MME38H9`), install to `/Applications/OpenStage.app`, and run real-product verification (`openstage://settings/daily-rhythm`, live `DELL U2725QE` DDC/CI read/dim/restore, live `/usr/bin/shortcuts list` & harmless test run, `/usr/bin/log` audit, `devgate` health check).
- [x] **T012** Write `.harness/changed-files.txt`, run fresh independent Swift reviewer (`Role: "Feature 004 Independent Reviewer"`), fix 100% of P0–P3 findings and re-review until `Verdict: PASS` with 0 open findings, run final zero-drift `gate test` + `OpenStageE2ETests` + signed `.app` redeploy + `devgate sync-herdr`, keep reviewer open, and deliver the 17-item user acceptance checklist.

---

## Final Delivery Gate

- [x] All `FR-001`–`FR-024` and `SC-001`–`SC-011` mapped to green tests or real runtime/user evidence.
- [x] Normal, boundary, failure, and recovery flows verified (incl. `.corrupt` quarantine, crash recovery, OS power-off pass-through).
- [x] `swift build --build-tests -Xswiftc -warnings-as-errors`, full serial `OpenStageTests` (GateHarness), and full serial `OpenStageE2ETests` pass on final state.
- [x] Developer ID signed `/Applications/OpenStage.app` verified and running; live `DELL U2725QE` DDC/CI & Shortcuts results captured.
- [x] `WindowInventoryCoordinator.swift`, `devgate`, Tailscale, and unrelated Feature 003 baseline untouched.
- [x] Zero post-test source drift verified.
- [x] Fresh independent reviewer returned `Verdict: PASS` with 0 open P0–P3 findings.
- [x] Reviewer remains open pending user 1-by-1 acceptance of the 17-item feature list.
