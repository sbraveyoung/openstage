# Implementation Plan: External Display Control, Focus Intelligence, Phone Live Status & Lock-Screen Synergy

**Branch**: `main (Feature 005-display-focus-phone-sync; existing uncommitted Feature 003 & 004 baselines preserved)` | **Date**: 2026-12-21 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/005-display-focus-phone-sync/spec.md` (Approved 2026-12-21 — 3-Wave phased delivery, physical monitors focus)

**Supporting Artifacts**: [research.md](research.md) | [data-model.md](data-model.md) | [feature-005-contracts.md](contracts/feature-005-contracts.md) | [quickstart.md](quickstart.md) | [requirements.md](checklists/requirements.md)

---

## Summary

Deliver Feature `005-display-focus-phone-sync` across **3 independently shippable, independently reviewed, and user-accepted waves**, strictly preserving OpenStage's zero third-party dependency, 6-layer acyclic SwiftPM architecture, local-first privacy guarantees, and existing Feature 003 + Feature 004 V2.1 baselines:

- **Wave 1 (Phone Live Status + 3-Layer Lock-Screen Synergy)**: Loopback-only (`127.0.0.1`) `Network.framework` read-only HTTP server mounted at `/svc/rhythm/` via `devgate` (mobile countdown PWA + `/status.json` for iOS Shortcuts) plus `IOPMAssertion` break keep-awake, Sleep settle-delay display sleep / OS lock (`SACLockScreenImmediate` SPI isolated with `pmset displaysleepnow` fallback), and `PreSleepTransitionGate` 0s post-unlock curtain re-engagement.
- **Wave 2 (External Display Core Control — BetterDisplay Subset)**: Expand `DisplayDDCBridge` with contrast/volume/input-source VCP codes & 120ms debounce, opt-in `NX_SYSDEFINED` keyboard brightness/volume key takeover in `EventTapThread` + single-layer HUD, combined deep software dimming & warm eye-care presets inside `CircadianWarmTintOverlayController`, logical resolution / HiDPI switching with 15s auto-revert safety guard, and multi-display arrangement restoration on reconnect.
- **Wave 3 (Focus Intelligence, Ambient Soundscapes, Habit Radar, Themes & Wrap-Up)**: Non-invasive `.below` Visual Spotlight scrim during Deep Work, CJK IME-safe 3-second Stage-Switch Breadcrumbs on `StagesBar`, per-Stage principles (up to 3) & soft daily time budgets, zero-network `AVAudioEngine` Pink/Brown/Gentle Rain soundscape synthesizer with Sleep-audio mutex, local 4-Axis Habit Radar (Body/Focus/Vision/Rhythm), 4 WCAG-verified unlockable Curtain Theme palettes, and a 15-second Daily Wrap-Up card.

---

## Technical Context

**Language/Version**: Swift 6.0 (strict warnings-as-errors via `-Xswiftc -warnings-as-errors`)

**Primary Dependencies**: Apple system frameworks only — `Foundation`, `AppKit`, `SwiftUI`, `Network`, `IOKit`, `AVFoundation`, `CoreGraphics`, `Combine`, `Observation`, `os` (zero third-party SwiftPM packages)

**Storage**: Strictly local atomic JSON (`DurableFile` with `F_FULLFSYNC`, atomic rename, `.corrupt` quarantine fail-open) extending `daily-rhythm-config.json` / `daily-rhythm-journal.json` and adding `display-control-config.json` (Wave 2) + `focus-intelligence.json` (Wave 3)

**Testing**: Swift Testing (`swift test --no-parallel`) across `OpenStageTests` and `OpenStageE2ETests`, sealed via GateHarness (`~/.local/bin/gate test` + `gate check`), plus signed `build/OpenStage.app` verification

**Target Platform**: macOS 14.0+ on Apple Silicon (verified connected external monitor `DELL U2725QE`, private Tailscale gateway `devgate`)

**Project Type**: Native macOS desktop application (`OpenStage`, 6-layer acyclic SwiftPM graph)

**Performance Goals**: Mobile status update `<= 2s`; post-unlock curtain re-cover `<= 1s`; DDC/CI & software dimming visual response `<= 500ms` (off `@MainActor`); Visual Spotlight toggle `<= 300ms`; zero busy-polling loops

**Constraints**: Zero third-party SwiftPM deps; zero public network exposure; zero telemetry; loopback-only (`127.0.0.1`) read-only phone status; zero OS lock-screen replacement; `100%` `en`/`zh-Hans` localization parity; `ObsidianTheme` tokens + single-layer `GlassSurface`; `>= 4.5:1` contrast (dark & light); `>= 44pt` hit targets; `accessibilityReduceMotion`; `NSTextView.hasMarkedText()` CJK IME safety

**Scale/Scope**: Single-user local workstation, multi-monitor setups, up to 20 rhythm blocks, 4 curtain theme palettes, 3 waves delivered sequentially with independent review and user acceptance per wave

---

## Constitution Check

*GATE: Evaluated Pre-Design & Post-Design against `.specify/memory/constitution.md`*

| Principle | Pre-Design | Post-Design | Notes |
| --- | --- | --- | --- |
| I. Approved Intent Before Implementation | PASS | PASS | `spec.md` approved 2026-12-21; 6-layer acyclic graph preserved; zero third-party deps; private SPI (`IOAVService`, `SACLockScreenImmediate`) isolated inside `Sources/OpenStage/System/`; EN/ZH parity, `ObsidianTheme`, contrast, IME, hit-target & reduced-motion contracts enforced. |
| II. Small Batches And Owned Baselines | PASS | PASS | Baseline recorded (`main`, `481af0f7…`); existing Feature 003 & Feature 004 V2.1 baselines preserved; strict 3-wave file ownership with one writer at a time. |
| III. Test First (NON-NEGOTIABLE) | PASS | PASS | Every wave starts with failing Swift Testing unit/integration tests before production edits, followed by strict build and serial full regression. |
| IV. Real Product Verification | PASS | PASS | Each wave builds Developer ID signed `build/OpenStage.app`, installs to `/Applications/OpenStage.app`, verifies `CDHash`, and walks through real macOS/monitor/iPhone journeys from `quickstart.md`. |
| V. Security, Generated Sources And Recovery | PASS | PASS | Phone status strictly loopback `127.0.0.1`, `GET`/`HEAD` only, zero journal leaks; `devgate` global configs untouched; Dry-Run blocks auto-lock; Safe Recovery releases every assertion, key hook, soundscape, and veil. |
| VI. Independent Review And User Acceptance | PASS | PASS | Fresh independent reviewer per wave re-runs gates and resolves all P0–P3 findings before requesting separate user acceptance per wave. |
| VII. Simplicity And Measured Value | PASS | PASS | Reuses `PreSleepTransitionGate`, `DisplayDDCBridge`, `EventTapThread`, `CircadianWarmTintOverlayController`, `MorningHandoffController`, and `AVAudioEngine` pattern; defers `CGVirtualDisplay`, XDR overdrive, and 3D LUT. |

---

## Project Structure

### Documentation (this feature)

```text
specs/005-display-focus-phone-sync/
├── spec.md                              # Approved specification (FR-001..FR-022)
├── plan.md                              # This implementation plan
├── research.md                          # Phase 0 technical decisions & rationale
├── data-model.md                        # Phase 1 backward-compatible DTOs & storage paths
├── quickstart.md                        # Phase 1 per-wave validation guide
├── checklists/
│   └── requirements.md                  # Spec quality checklist (16/16 passed)
├── contracts/
│   └── feature-005-contracts.md         # HTTP, protocol, theme-contrast & hygiene contracts
└── tasks.md                             # Next phase (/speckit-tasks — NOT created yet)
```

### Source Code (repository root — concrete additions & modifications by Wave)

```text
Sources/OpenStage/
├── Persistence/
│   ├── AppSupportPaths.swift                        # [W2/W3] add display-control-config.json & focus-intelligence.json
│   ├── DailyRhythmRecords.swift                     # [W1/W3] CurtainLockPolicy, PhoneStatusBridgeConfig, EyeCare/DeepWork logs
│   ├── DisplayControlRecords.swift                  # [W2 NEW] DisplayControlConfigurationRecord & presets
│   ├── DisplayControlStore.swift                    # [W2 NEW] Atomic DurableFile store + corrupt quarantine
│   ├── FocusIntelligenceRecords.swift               # [W3 NEW] FocusIntelligenceConfigurationRecord, Breadcrumbs, Rules, Ledger
│   └── FocusIntelligenceStore.swift                 # [W3 NEW] Atomic DurableFile store + corrupt quarantine
├── System/
│   ├── Lifecycle/
│   │   ├── PhoneStatusHTTPServer.swift              # [W1 NEW] Loopback NWListener read-only HTTP + PWA HTML + devgate helper
│   │   └── SystemLockAndWakeController.swift        # [W1 NEW] IOPMAssertion + pmset + isolated SACLockScreenImmediate SPI
│   ├── Display/
│   │   ├── DisplayDDCBridge.swift                   # [W2] Extend VCP 0x12/0x62/0x60 + debounce + DisplayHardwareControlling
│   │   ├── DisplayModeController.swift              # [W2 NEW] CGDisplayCopyAllDisplayModes + 15s revert token + arrangement restore
│   │   └── MonitorManager.swift                     # [W2] Hook saved arrangement restoration on reconnect/wake
│   ├── Input/
│   │   └── EventTapThread.swift                     # [W2] Opt-in NX_SYSDEFINED brightness/volume key interception hook
│   └── Audio/
│       └── AmbientSoundscapeEngine.swift            # [W3 NEW] Offline AVAudioEngine Pink/Brown/Gentle Rain synthesizer
├── Core/
│   ├── Continuity/
│   │   └── PreSleepTransitionGate.swift             # [W1] Add secondary lifecycle observer hook for DailyRhythmManager
│   ├── DailyRhythm/
│   │   ├── DailyRhythmManager.swift                 # [W1/W3] Lock synergy, phone snapshot builder, soundscape mutex, eye-care/DW logs
│   │   ├── HabitRadarCalculator.swift               # [W3 NEW] Pure 7-day 4-axis scoring, streaks & theme unlock thresholds
│   │   └── DailyWrapUpBuilder.swift                 # [W3 NEW] Pure DailyWrapUpSummary aggregator
│   └── Focus/
│       └── StageFocusTimeTracker.swift              # [W3 NEW] Event-driven Stage duration accumulator (pause on lock/sleep)
├── UI/
│   ├── Shared/
│   │   └── ObsidianTheme.swift                      # [W2/W3] Spotlight scrim + 4 WCAG-verified CurtainThemeID palettes
│   ├── Overlays/
│   │   ├── CircadianWarmTintOverlayController.swift # [W2] Combined per-display dim alpha + warm preset click-through veil
│   │   ├── DisplayControlHUDController.swift        # [W2 NEW] Key-takeover level HUD & 15s resolution revert HUD
│   │   ├── VisualSpotlightOverlayController.swift   # [W3 NEW] Click-through .below active-window scrim during Deep Work
│   │   ├── DailyRhythmOverlayController.swift       # [W1/W3] Interaction callback (resets Sleep settle timer) + theme palette support
│   │   └── MorningHandoffController.swift           # [W3] Stage principles/budget card & 15s Daily Wrap-Up card
│   ├── StagesBar/
│   │   └── StagesBarView.swift                      # [W3] 3-second breadcrumb tooltip & quick IME-safe edit trigger
│   └── Settings/Panels/
│       ├── DailyRhythmSettingsPanel.swift           # [W1/W3] Phone status card, Lock synergy policy, Soundscape, Radar, Themes, Wrap-Up
│       └── MonitorsSettingsPanel.swift              # [W2] DDC sliders, input source, key takeover, warm presets, resolution presets
└── App/
    ├── AppContainer.swift                           # [W1/W2/W3] Wire new managers/controllers & Safe Recovery cleanup
    └── Coordinators/
        ├── DailyRhythmCoordinator.swift             # [W1/W3] Push snapshots, sync lock-synergy & wrap-up/spotlight overlays
        └── SettingsWiring.swift                     # [W1/W2/W3] Connect UI callbacks, devgate bridge, key-takeover routing

Resources/Localizations/
├── en.lproj/Localizable.strings                     # [W1/W2/W3] Bilingual EN keys
└── zh-Hans.lproj/Localizable.strings                # [W1/W2/W3] Exact ZH-Hans counterparts

Tests/
├── OpenStageTests/
│   ├── PhoneStatusAndLockSynergyTests.swift         # [W1 NEW]
│   ├── ExternalDisplayControlTests.swift            # [W2 NEW]
│   └── FocusIntelligenceAndHabitTests.swift         # [W3 NEW]
└── OpenStageE2ETests/
    └── Feature005IntegrationE2ETests.swift          # [W1..W3 NEW]
```

**Structure Decision**: Extends OpenStage's existing 6-layer acyclic SwiftPM layout directly (no new targets, keeping `Package.swift` 100% untouched). All private macOS SPI stays strictly confined inside `Sources/OpenStage/System/`.

---

## Complexity Tracking

No Constitution violations require waiver. Dynamic SPI calls (`IOAVService`, `SACLockScreenImmediate`) follow the exact existing `dlopen`/`dlsym` isolation pattern inside `Sources/OpenStage/System/` with safe software/CLI fallbacks and headless test doubles.

---

## Workspace Baseline And Change Ownership

- **Repository and revision**: `/Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage`, branch `main`, `HEAD: 481af0f79e77313fa3f06dc397dab1f9fefd65f0`
- **Existing work in progress**: Uncommitted Feature 003 (zero-flash multi-window) and Feature 004 V2.1 (daily rhythm, 5-mode safe previews, weekday pill fix, editorial curtain redesign — verified, reviewed `PASS`, Developer ID signed & deployed). All existing modifications remain preserved and untouched outside Wave-owned files.
- **Read-only boundaries**: `Package.swift`, `Sources/OpenStage/Core/Tracker/WindowInventoryCoordinator.swift`, all `devgate` / Tailscale LaunchAgents and global gateway config files.
- **Parallel execution boundary**: Single writer in shared checkout per wave; independent review runs read-only against the finished wave before user acceptance.
- **Unavailable physical checks**: Automated CI/headless tests cannot physically lock the macOS session, unplug the `DELL U2725QE`, listen to analog speakers, or view iPhone Safari; these are validated via real-product walkthrough steps in `quickstart.md` with explicit user confirmation where hardware/OS interaction is required.

---

## Risk And Threat Model

- **Untrusted inputs and outputs**:
  - HTTP requests hitting `PhoneStatusHTTPServer`: bounded to `4096` bytes, `GET`/`HEAD` only (`405` otherwise), fixed route allowlist (`404` otherwise), zero shell/path interpolation.
  - `serviceName` passed to `devgate`: strict `^[a-z0-9_-]{1,24}$` regex allowlist before process execution via `UserActionProcessSupervisor`.
  - Breadcrumb & Stage principle text: length-capped (`160` / `120` chars), trimmed, rendered strictly as plain text (never HTML/script interpreted).
  - External monitor I2C replies: checksum-validated and bounds-clamped inside `DisplayDDCPacketCodec`.
- **Permission and data boundaries**:
  - Phone status server binds exclusively to `127.0.0.1` (zero LAN/public exposure), omits all journals/notes/window titles, and exposes zero mutating endpoints.
  - Keyboard key takeover reuses existing Accessibility/EventTap grant only when explicitly enabled; never modifies TCC or root state.
  - `SACLockScreenImmediate` performs only standard user-session locking (identical to `⌃⌘Q`).
- **Concurrency and lifecycle**:
  - All UI/state mutations run on `@MainActor`; DDC/CI I2C traffic runs on its serial background queue with 120ms debounce; `AmbientSoundscapeEngine` renders lock-free from snapshot parameters; `PhoneStatusHTTPServer` uses an isolated serial queue; `IOPMAssertion` is idempotent and released on every exit path including `deinit` and `performSafeRecovery()`.
  - Restart recovery: if OpenStage restarts mid-curfew or after sleep, `reconcileNow()` restores curtains/dimming or finishes morning handoff cleanly without leaving orphaned assertions or stale soundscapes.
- **Blast radius**:
  - Accidental bad resolution switch → mitigated by mandatory 15-second auto-revert token.
  - Accidental overnight auto-lock during evaluation → blocked completely while Dry-Run mode is active.
  - `devgate` route registration failure → fail-open warning, zero impact on desktop rhythm enforcement.

---

## Verification And Recovery Design

Executed identically for **each** of Wave 1, Wave 2, and Wave 3:

1. **RED**: Write focused failing tests for the wave's contracts, edge cases, and failure paths (`PhoneStatusAndLockSynergyTests`, `ExternalDisplayControlTests`, `FocusIntelligenceAndHabitTests`, `Feature005IntegrationE2ETests`) and confirm expected failures via `swift test --no-parallel`.
2. **GREEN**: Implement the minimal code for the wave's owned files and re-run targeted tests + `plutil -lint`.
3. **REGRESSION**: Run `swift build --build-tests -Xswiftc -warnings-as-errors`, `M4LocalizationAndUIPolishTests`, `Wave0To4UIDesignSystemAuditTests`, full `OpenStageTests` via `~/.local/bin/gate test`, and full `OpenStageE2ETests` after building signed `build/OpenStage.app`.
4. **REAL PRODUCT**: Build and verify Developer ID signature (`UK7MME38H9`) via `./scripts/build_app.sh`, install into `/Applications/OpenStage.app`, launch, inspect PID and error logs, and execute the wave's live checklist in [quickstart.md](quickstart.md).
5. **EVIDENCE**: Record exact command outputs, test counts, `CDHash`, and `gate check` verdict (`[G1] PASS`, `[G2] PASS`, `[G3] PASS`).
6. **DRIFT CHECK**: Zero source edits permitted after the final `gate test` receipt is stamped.
7. **RECOVERY**: Each wave's capabilities ship behind explicit toggles (default-safe), respect Dry-Run mode, integrate with **Safe Recovery**, and keep backward-compatible JSON storage so rolling back requires only toggling off or restoring previous `.app`.
8. **INDEPENDENT REVIEW**: Launch a fresh independent reviewer agent per wave to inspect diffs, re-run strict build & tests, close ALL P0–P3 findings, and keep the reviewer open until the user explicitly accepts that wave.

---

## Task Sizing And Stop Conditions

- Each task generated in `tasks.md` owns a minimal disjoint file set and yields one independently verifiable outcome.
- Stop and re-plan immediately if any private macOS symbol behaves unexpectedly on the current OS build, any read-only boundary (`Package.swift`, `WindowInventoryCoordinator.swift`, `devgate` global daemon config) is implicated, or any existing test reveals an unrelated regression.
- Do not bundle unrelated refactors, `CGVirtualDisplay`, XDR overdrive, 3D LUT calibration, or any excluded feature into this plan.
