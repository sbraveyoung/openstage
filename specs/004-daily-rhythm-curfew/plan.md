# Implementation Plan: Daily Rhythm, Stage Curfew & Sleep Wind-Down

**Branch**: `main (Feature 004-daily-rhythm-curfew; existing uncommitted Feature 003 baseline preserved)` | **Date**: 2026-12-21 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/004-daily-rhythm-curfew/spec.md` (Approved 2026-12-21 with user interview decisions)

**Supporting Artifacts**: [research.md](research.md) | [data-model.md](data-model.md) | [daily-rhythm-contracts.md](contracts/daily-rhythm-contracts.md) | [quickstart.md](quickstart.md) | [requirements.md](checklists/requirements.md)

---

## Summary

Build the complete **Daily Rhythm, Stage Curfew & Sleep Wind-Down** system directly inside OpenStage in one release (`FR-001`–`FR-024`, zero third-party dependencies, zero cloud/telemetry, no smart plugs required). The design adds local atomic persistence (`daily-rhythm-*.json` + Markdown journals), Apple Silicon native DDC/CI hardware brightness dimming for `DELL U2725QE` (isolated `IOAVService` SPI with click-through warm-amber fallback), zero-network `AVAudioEngine` breathing pacer + local NSDR audio playback, selective remote interactive entrypoint disconnection (preserving detached offline background tasks during Sleep, keeping remote entrypoints online during Afternoon Exercise), 3-point macOS Shortcuts dropdown + test runner, a deterministic wall-clock & Gradual Phase-Advance scheduler (`02:00 → 23:00`), Same-Day Commitment Lock + 60s high-friction Emergency Pass + power-off-safe Quit Guard, 4 dynamic circadian anchor nudges, CBT-I "Can't Sleep?" rescue card, and a **4-layer Bedside Phone Scrolling Defense**.

---

## Technical Context

**Language/Version**: Swift 6.0 (strict warnings-as-errors via `-Xswiftc -warnings-as-errors`)

**Primary Dependencies**: Apple system frameworks only — `Foundation`, `AppKit`, `SwiftUI`, `AVFoundation`, `IOKit`, `Combine`, `Observation`, `os` (zero third-party SwiftPM packages)

**Storage**: Strictly local atomic JSON (`DurableFile` with `F_FULLFSYNC`, atomic `rename`, `.corrupt` quarantine fail-open) + plain-text Markdown mirrors (`daily-rhythm/shutdown-notes.md`, `daily-rhythm/night-brain-dump.md`)

**Testing**: Swift Testing (`swift test --no-parallel`) across `OpenStageTests` and `OpenStageE2ETests`, sealed with GateHarness (`~/.local/bin/gate test`), plus Developer ID signed `.app` verification on macOS

**Target Platform**: macOS 14.0+ on Apple Silicon (verified live external display `DELL U2725QE` via `DCPAVServiceProxy`)

**Project Type**: Native macOS desktop application (`OpenStage`, 6-layer acyclic SwiftPM graph)

**Performance Goals**: Phase transition Stage lock + multi-display overlay display `<= 1s`; idle scheduler timer aligned to next phase boundary (zero busy-polling); DDC/CI I2C writes executed strictly on a background serial queue (zero `@MainActor` stalls)

**Constraints**: Zero network requests/telemetry; zero root/SIP changes; zero smart plugs; no forced OS sleep; no killing independent offline background jobs; `100%` `en`/`zh-Hans` localization parity; `ObsidianTheme` named tokens + single-layer `GlassSurface`; `>= 4.5:1` contrast (dark & light); `>= 44pt` hit targets; `accessibilityReduceMotion`; `NSTextView.hasMarkedText()` CJK IME guard

**Scale/Scope**: Single-user local workstation, multi-monitor setups, up to 20 rhythm blocks, 60-day rolling compliance history (7-day UI trend), 1 new Settings panel (`SettingsPanelID.dailyRhythm`, total `12 → 13`)

---

## Constitution Check

*Pre-Design & Post-Design Gate Evaluation against `.specify/memory/constitution.md`*

| Principle | Pre-Design | Post-Design | Notes |
| --- | --- | --- | --- |
| I. Approved Intent Before Implementation | PASS | PASS | `spec.md` approved; 6-layer acyclic graph preserved; zero third-party deps; private `IOAVService` SPI isolated in `Sources/OpenStage/System/`; full `en`/`zh-Hans`, `ObsidianTheme`, single-layer glass, contrast, IME, hit-target & reduced-motion contracts defined. |
| II. Small Batches And Owned Baselines | PASS | PASS | Branch `main`, HEAD `481af0f79e77313fa3f06dc397dab1f9fefd65f0`, 32 existing uncommitted Feature 003 files preserved untouched; single-writer checkout boundary explicit. |
| III. Test First (NON-NEGOTIABLE) | PASS | PASS | Implementation follows red-green-refactor per task; strict `-warnings-as-errors` and serial `--no-parallel` gates mandatory; 6 existing panel-count tests identified up front. |
| IV. Real Product Verification | PASS | PASS | Signed Developer ID build (`UK7MME38H9`) installed to `/Applications/OpenStage.app`; live `DELL U2725QE` DDC/CI test, live remote-app vs offline background task check, live Shortcuts run, and visual dark/light verification planned. |
| V. Security, Generated Sources And Recovery | PASS | PASS | Discrete argv `/usr/bin/shortcuts` (no shell interpolation), bounded timeouts, hard denylist protecting OpenStage/`devgate`/Tailscale/system apps, atomic `DurableFile` + `.corrupt` fail-open, OS power-off quit pass-through, zero telemetry. |
| VI. Independent Review And User Acceptance | PASS | PASS | Fresh independent Swift reviewer must return `Verdict: PASS` with 0 open P0–P3 findings; reviewer stays open until user accepts; itemized feature acceptance list included below. |
| VII. Simplicity And Measured Value | PASS | PASS | Reuses `DurableFile`, `UserActionProcessSupervisor`, `InstalledApplicationCatalog`, `MonitorManager`, `ObsidianTheme`, and `GlassSurface`; single optional `StageManager.stageSwitchGuard` hook; zero new frameworks or helpers. |

---

## Project Structure

### Documentation (this feature)

```text
specs/004-daily-rhythm-curfew/
├── spec.md                              # Approved spec (FR-001..FR-024)
├── checklists/
│   └── requirements.md                  # Spec quality checklist (all [x])
├── plan.md                              # This implementation plan
├── research.md                          # Phase 0 architecture & SPI decisions
├── data-model.md                        # Phase 1 Codable schemas & state machine
├── quickstart.md                        # Phase 1 end-to-end validation guide
└── contracts/
    └── daily-rhythm-contracts.md        # Inter-layer protocols & safety contracts
```

### Source Code (repository root)

```text
Sources/OpenStage/
├── Persistence/
│   ├── AppSupportPaths.swift            # EDIT: add 6 daily-rhythm file paths
│   ├── DailyRhythmRecords.swift         # NEW: v1 Codable DTOs + enums
│   └── DailyRhythmStore.swift           # NEW: atomic DurableFile + MD journals
├── System/
│   ├── Audio/
│   │   └── BreathingAudioEngine.swift   # NEW: AVAudioEngine pacer + local NSDR
│   ├── Display/
│   │   └── DisplayDDCBridge.swift       # NEW: isolated IOAVService DDC/CI SPI
│   └── Lifecycle/
│       ├── RemoteEntrypointController.swift  # NEW: selective quit/relaunch/denylist
│       └── SystemShortcutRunner.swift   # NEW: /usr/bin/shortcuts list & run
├── Core/
│   ├── DailyRhythm/
│   │   ├── DailyRhythmScheduler.swift   # NEW: pure phase/gradual/nudge/trend logic
│   │   └── DailyRhythmManager.swift     # NEW: @Observable coordinator & locks
│   └── Stage/
│       └── StageManager.swift           # EDIT: optional stageSwitchGuard (default nil)
├── UI/
│   ├── Shared/
│   │   └── ObsidianTheme.swift          # EDIT: named circadian amber/curtain tokens
│   ├── MenuBar/
│   │   └── MenuBarManager.swift         # EDIT: rhythm countdown & quick actions
│   ├── Overlays/
│   │   ├── CircadianWarmTintOverlayController.swift  # NEW: click-through warm veil
│   │   ├── DailyRhythmOverlayController.swift        # NEW: curfew/breathing/dump/CBT-I/pass
│   │   ├── WindDownCardController.swift              # NEW: shutdown note + phone/lamp ritual
│   │   └── MorningHandoffController.swift            # NEW: morning card + check-in + nudges
│   └── Settings/
│       ├── SettingsModels.swift         # EDIT: add SettingsPanelID.dailyRhythm
│       ├── SettingsView.swift           # EDIT: route .dailyRhythm panel
│       ├── SettingsViewModel.swift      # EDIT: hold dailyRhythmManager reference
│       └── Panels/
│           └── DailyRhythmSettingsPanel.swift        # NEW: complete Daily Rhythm UI
└── App/
    ├── AppContainer.swift               # EDIT: wire store/bridges/manager/overlays
    ├── AppDelegate.swift                # EDIT: quit guard w/ power-off pass-through
    ├── URLSchemeRouter.swift            # EDIT: add SettingsPanelRoute.dailyRhythm
    └── Coordinators/
        ├── URLRouteDispatcher.swift     # EDIT: map .dailyRhythm route
        └── SettingsWiring.swift         # EDIT: connect menu bar, quit & callbacks

Resources/Localizations/
├── en.lproj/Localizable.strings         # EDIT: add all Daily Rhythm EN keys
└── zh-Hans.lproj/Localizable.strings    # EDIT: exact ZH counterpart for every key

Tests/
├── OpenStageTests/
│   ├── DailyRhythmPersistenceAndSchedulerTests.swift # NEW: schema, gradual, validation, nudges
│   ├── DailyRhythmSystemAdaptersTests.swift          # NEW: DDC packet/fallback, shortcuts, denylist, audio
│   ├── DailyRhythmManagerAndLockTests.swift          # NEW: locks, pass, quit guard, recovery, IME
│   ├── DailyRhythmUIAndL10nTests.swift               # NEW: tokens, contrast, reduce-motion, parity
│   ├── M2Phase3SnapWheelBehaviorTests.swift          # EDIT: panel count 12 -> 13
│   ├── M3Phase4SwitcherAndGuardTests.swift           # EDIT: panel count 12 -> 13
│   ├── M5Phase6AlignmentTests.swift                  # EDIT: panel count 12 -> 13
│   └── M8SettingsURLI18nTests/
│       └── SettingsPanelsAndOnboardingTests.swift    # EDIT: panel 12->13, route 15->16
└── OpenStageE2ETests/
    ├── DailyRhythmEndToEndTests.swift                # NEW: full Sleep/Exercise/pass/recovery flows
    ├── Tier3Wave3M8Tests.swift                       # EDIT: panel count 12 -> 13
    └── Wave3F19SettingsOnboardingTests.swift         # EDIT: panel 12->13, route 15->16
```

**Structure Decision**: Extends OpenStage's existing six-layer SwiftPM layout directly. All private hardware SPI (`IOAVService`) stays inside `Sources/OpenStage/System/Display/`, mirroring `SkyLightBridge.swift` and `MultitouchSupportBridge.swift`.

---

## Complexity Tracking

| Violation | Why Needed | Simpler Alternative Rejected Because |
| --- | --- | --- |
| Private `IOAVService` SPI loaded via `dlsym` inside `Sources/OpenStage/System/Display/DisplayDDCBridge.swift` | Native hardware backlight dimming on Apple Silicon external displays (`DELL U2725QE`) with zero third-party SwiftPM dependencies or Homebrew tools | Software-only dimming leaves monitor backlight bright; shelling out to `m1ddc`/`ddcctl` adds missing external binary dependencies |
| Expand `SettingsPanelID` (`12 → 13`) and `SettingsPanelRoute` (`15 → 16`) | Dedicated discoverable surface for blocks, gradual plan, DDC/CI test, audio/NSDR, Shortcuts dropdown, Bedside Phone checklist, and 7-day trend | Cramming 24 FRs into `General` or `Stages` degrades usability and breaks deep-link clarity |

---

## Workspace Baseline And Change Ownership

- **Repository and revision**: `/Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage`, branch `main`, HEAD `481af0f79e77313fa3f06dc397dab1f9fefd65f0`.
- **Existing work in progress**: 32 uncommitted entries from the verified Feature 003 zero-flash multi-window baseline (25 modified tracked files + 7 untracked paths including `.harness/`, `NativeWindowTabController.swift`, Feature 003 test files, and `specs/`). All unrelated baseline files must remain untouched.
- **Files owned by this change**: Exact tree listed under *Project Structure* above plus `specs/004-daily-rhythm-curfew/*` and `.harness/changed-files.txt` during implementation. Zero edits to `Sources/`, `Tests/`, `Resources/`, or `.harness/` occur until this plan is approved and `tasks.md` begins.
- **Read-only boundaries**:
  - `Sources/OpenStage/Core/Tracker/WindowInventoryCoordinator.swift` (must remain untouched).
  - Running `devgate` LaunchAgents (`127.0.0.1:18080`, `127.0.0.1:18081`) and Tailscale configuration.
  - All 32 existing uncommitted Feature 003 baseline modifications.
  - Independent offline long-running background processes during Sleep curfew.
- **Parallel execution boundary**: Single writer in the shared checkout during implementation (`tasks.md` executed in small sequential batches). Read-only research and final independent review may run separately.
- **Unavailable physical checks**: iPhone-side iOS Personal Automation (`Sleep Focus → Grayscale + Reduce White Point + 10% Brightness`), iOS Screen Time Downtime / 1-min App Limits, and physical placement of the phone charger outside bed reach execute on the user's physical iPhone. OpenStage automates the Mac-side Shortcuts trigger and provides the persistent 5-step bilingual setup checklist; final iPhone-side confirmation rests with the user.

---

## Risk And Threat Model

- **Untrusted inputs and outputs**:
  - Shortcut names could contain quotes, spaces, shell metacharacters, or leading `-` flags → pass strictly as discrete `arguments` to `/usr/bin/shortcuts` via `UserActionProcessSupervisor` (never `/bin/sh -c`), validate non-empty/no `\0`/no leading `-`, enforce bounded `8s`/`10s` timeout.
  - Corrupted JSON files on disk (`daily-rhythm-*.json`) → quarantine to `.corrupt` and fail open to `masterEnabled = false` so users are never locked out.
  - Invalid local audio path → validate file existence and extension (`.mp3`/`.m4a`/`.wav`) before `AVAudioPlayer`; report error inline cleanly.
- **Permission and data boundaries**:
  - Zero elevated privileges, zero root LaunchDaemons, zero SIP changes, zero network/telemetry traffic.
  - Hard safety denylist unconditionally prevents selecting or terminating OpenStage itself, `devgate`, `com.cua-driver.daemon`, Tailscale, or critical macOS system bundle IDs.
  - Local Shutdown Notes, Brain-Dump entries, and check-ins live strictly inside `~/Library/Application Support/OpenStage/` (or injected test root).
- **Concurrency and lifecycle**:
  - DDC/CI I2C calls run strictly on a dedicated serial background queue with bounded retries and `>= 40 ms` spacing (no `@MainActor` blocking).
  - Pre-dim brightness and closed-remote-app identifiers persist **before** destructive transitions so crash/reboot/wake always reconciles and restores cleanly.
  - `AppDelegate.applicationShouldTerminate` unconditionally lets macOS shutdown, restart, logout, and secondary-instance exits pass through immediately (`.terminateNow`) while flushing the ledger.
  - `NSTextView.hasMarkedText()` protects Chinese/CJK IME composition across Shutdown Note, Night Brain-Dump, and Emergency Pass phrase fields.
- **Blast radius**:
  - Feature defaults to `masterEnabled = false` for zero disruption to existing OpenStage workflows.
  - Additive storage files (`daily-rhythm-*.json` and `daily-rhythm/`) leave existing Stage/layout/shortcut stores completely untouched.
  - Accidental 24h self-lockout blocked by `0-duration`, `24h`, and `>14h` rolling 24h overlay cap validation plus the 60s Emergency Pass and Safe Recovery path.

---

## Verification And Recovery Design

1. **RED**: Write failing unit & E2E tests first for each task (persistence/quarantine, gradual plan/14h validation/nudges/trend, DDC packet & fallback, Shortcuts argv/timeout, remote denylist & relaunch, audio pacer lifecycle, Stage guard, Commitment Lock/Emergency Pass/Quit Guard, CJK IME safety, localization parity, theme audit).
2. **GREEN**: Implement the smallest clean change inside the assigned layer to turn each focused test suite green.
3. **REGRESSION**: Run `swift build --build-tests -Xswiftc -warnings-as-errors`, full serial `OpenStageTests`, and full serial `OpenStageE2ETests` (including the 6 updated panel/route count tests and `Wave0To4UIDesignSystemAuditTests` + `M4LocalizationAndUIPolishTests`).
4. **REAL PRODUCT**: Build Developer ID signed `build/OpenStage.app` via `./scripts/build_app.sh`, verify `codesign -dvvv --requirements - build/OpenStage.app` shows `TeamIdentifier=UK7MME38H9`, quit old instance via `osascript`, install with `ditto` to `/Applications/OpenStage.app`, launch, and execute all Scenarios A–F in [quickstart.md](quickstart.md) — including live `DELL U2725QE` DDC/CI dim & restore, Sleep remote disconnect vs offline background process survival, Afternoon Exercise remote-online check, harmless Shortcut trigger, audio pacer/local track playback, and dark/light visual checks.
5. **EVIDENCE**: Capture real test outputs via `~/.local/bin/gate test --repo /Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage -- swift test --skip-build --no-parallel --filter "^OpenStageTests\."`, live `/usr/bin/log` output, persisted Markdown/JSON inspection, and live DDC/CI & PID evidence.
6. **DRIFT CHECK**: Verify no source files change after final verification (`git status --short`, `.harness/changed-files.txt`, GateHarness receipt check).
7. **RECOVERY**: Validate `.corrupt` quarantine fail-open, mid-block restart recovery, post-expiry auto-restore of closed remote apps & DDC brightness, and documented Safe Recovery action. Rollback removes Feature 004 files or reverts to the prior signed `.app` without touching existing Stage/layout stores.
8. **INDEPENDENT REVIEW**: Launch a fresh independent Swift reviewer agent to inspect all diffs, check architecture/security/read-only boundaries, rerun strict build and relevant `--no-parallel` suites, and return `Verdict: PASS` with 0 open P0–P3 findings. Keep the reviewer alive until user acceptance completes.

---

## Task Sizing And Stop Conditions

- Each task in `tasks.md` owns one cohesive layer/slice, produces one independently testable result, and ends with strict zero-warning compilation and focused green tests.
- Stop and re-plan if: a read-only boundary (`WindowInventoryCoordinator.swift`, `devgate`, Tailscale, Feature 003 baseline) would be affected; a SwiftPM cycle or third-party dependency appears necessary; live `DELL U2725QE` DDC/CI behaves differently from the I2C `0x37/0x51/0x10` spec; or a verification gate fails twice consecutively.
- Do not bundle unrelated refactoring or touch Feature 003 fixes.
- Do not run `git commit` or `git push` without explicit user authorization.

---

## Complete Feature List (For Scope Approval & Post-Delivery 1-by-1 User Acceptance)

1. **Multi-Block Daily Rhythm Templates**: Built-in **Sleep** (`02:00 → 23:00` gradual, `-15m/4d`, wake `08:00 → 07:00`), **Lunch** (`12:00–13:00`), **Afternoon Exercise** (`16:30–17:30`, remote kept online), and **Dinner** (`18:30–19:30`), plus custom block CRUD, active weekdays, midnight-crossing spans, and `0m` / `24h` / `>14h` rolling validation.
2. **Gradual Phase-Advance Bedtime Plan**: Calendar-day or compliant-night advancement (`5–60 min` step), fixed wake anchor vs shift-with-start mode, pause/hold without losing progress, and nightly schedule preview.
3. **Wind-Down Countdown & Shutdown Note ("Tomorrow's First Step")**: Unobtrusive countdown + menu bar status, plain-text/Markdown local offloading (`shutdown-notes.md`), and one-tap **Phone Parked** + **Manual Desk Lamp** ritual checkboxes.
4. **Next-Morning Continuity & 3-Second Morning Check-In**: Surfaces last night's Shutdown Note once next morning, records sleep onset ease (`1–5`), morning energy (`1–5`), and **Phone-Free in Bed** (`No / Yes`), updating the **7-day local trend & Phone-Free Bed Streak**.
5. **60-Second Guided Breathing Ring**: Physiological Sigh (double inhale + long exhale) and 4–6 Resonant Breathing modes, with `accessibilityReduceMotion` accessible fallback.
6. **Eyes-Closed Audio Breathing Pacer & Local NSDR Slot**: Offline `AVAudioEngine` synthesized breath cue (one-tap mute) + user-picked local `.mp3`/`.m4a`/`.wav` NSDR/pink-noise playback slot with auto-stop on finish/unlock.
7. **One-Way Night Brain-Dump**: Write-only timestamped capture (`night-brain-dump.md`) on the Sleep overlay with zero work previews and full CJK IME marked-text protection.
8. **CBT-I "Can't Sleep?" Rescue Card**: Low-luminance warm-amber 3-step stimulus-control guide on Sleep overlay (step away → 2m Physiological Sigh / NSDR → Brain-Dump) with zero work unlock paths.
9. **Work Stage Curfew & Multi-Display Desk-Away Overlay**: Automatic switch to Rest Stage/clean desktop, Stage-switch blocking across all navigation triggers (hotkeys, StagesBar, Menu Bar, Switcher, URL routes), and hot-plug/wake-aware full-screen overlay across every connected display.
10. **Selective Remote Interactive Entrypoint Disconnection**: User-selected interactive apps / optional user services with 5-minute warning, graceful quit, relaunch blocking during Sleep, auto-relaunch on expiry/restart, hard safety denylist (protects OpenStage/`devgate`/Tailscale/system apps), **offline background tasks untouched**, and **remote kept online during Afternoon Exercise**.
11. **Circadian Light Runway (`DELL U2725QE` DDC/CI + Warm Amber Veil)**: Native hardware brightness dimming & lossless restore during Wind-Down/Sleep, click-through warm amber low-blue-light veil, automatic software fallback + OSD hint (`Others → DDC/CI = On`), and **Test Display Dimming** button.
12. **4 Dynamic Circadian Anchor Nudges**: Independently toggleable non-blocking reminders anchored to tonight's gradual bedtime — **Morning Sunlight** (`+15m` post-unlock), **Caffeine Cutoff** (`bedtime - 9h`), **Warm Bath / Foot Soak** (`bedtime - 90m`), and **No New Big Task** soft gate (`30–60m` pre-wind-down).
13. **Same-Day Commitment Lock**: 30 min pre-start + active phase routes weakening edits (and master-switch disable) to **Effective Tomorrow** with pending-edit review/cancel.
14. **High-Friction Emergency Pass & Power-Off-Safe Quit Guard**: 60-second continuous calm countdown + exact confirmation phrase (CJK IME safe) → 15-min pass (default max 1 per block) → auto re-lock; intercepts casual `Cmd+Q`/menu quit without ever blocking macOS shutdown/restart/logout; includes Safe Recovery + `.corrupt` quarantine fail-open.
15. **3-Point Shortcuts Dropdown & Test Runner**: Discovers local `/usr/bin/shortcuts list` for **On Wind-Down Start**, **On Block Start**, and **On Block End**, async bounded execution, real failure logging, and one-click **Test Shortcut** button.
16. **4-Layer Bedside Phone Scrolling Defense (Zero Smart Plugs)**: Early Focus sync + persistent interactive 5-step iPhone lockdown checklist (with copyable EN/ZH recipes & manual ScreenBar Halo warm/off cue) + Wind-Down Phone Parked checkbox + Morning Check-In Phone-Free Bed streak.
17. **Bilingual Settings Panel, Menu Bar, URL Route & Obsidian Theme**: Dedicated `Daily Rhythm` panel in Settings (`openstage://settings/daily-rhythm`), menu bar countdown & quick controls, `100%` `en`/`zh-Hans` parity, `ObsidianTheme` named tokens, single-layer `GlassSurface`, Dark/Light `>= 4.5:1` contrast, and `>= 44pt` hit targets.
