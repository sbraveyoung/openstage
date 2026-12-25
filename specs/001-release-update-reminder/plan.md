# Implementation Plan: GitHub Release Update Awareness and In-App Reminder

**Branch**: `feature/001-release-update-reminder (isolated implementation worktree off main @ 52f52cbe)` | **Date**: 2026-12-17 | **Spec**: [spec.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/001-release-update-reminder/spec.md)

**Input**: Feature specification from `specs/001-release-update-reminder/spec.md`

## Summary

Connect OpenStage's existing `autoCheckUpdates` preference to a zero-dependency native release update service (`GitHubReleaseUpdateChecker` in `OpenStageCore`), stamp build commit SHA & UTC timestamp into `Contents/Info.plist` during `./scripts/build_app.sh` packaging, support user-selectable **Stable Releases Only** vs. **Stable + Rolling Latest Builds** channels via `GET https://api.github.com/repos/sbraveyoung/openstage/releases?per_page=10` with conditional `ETag` caching, and surface updates through a non-activating `LiquidGlassPanel` reminder card (`Go to Download` browser Option A, `Skip This Version`, `Remind Me Later`), Menu Bar items, and `UpdateSupportSettingsPanel` controls with full `en` / `zh-Hans` parity and `PRIVACY.md` transparency.

## Technical Context

**Language/Version**: Swift 6.0 (strict concurrency checking, `-warnings-as-errors`)

**Primary Dependencies**: Apple System Frameworks only (`Foundation` `URLSession`, `AppKit`, `SwiftUI`, `os`) — strictly zero third-party SwiftPM dependencies (`Package.swift`)

**Storage**: `SettingsPreferencesStore.ExtendedPreferencesRecord` JSON (atomically persisted) + `SettingsBackupDocument` schema v1 optional fields (`decodeIfPresent` backward compatible) + `Bundle.main` `Info.plist` build stamp (`OSBuildCommitSHA`, `OSBuildTimestamp`)

**Testing**: Swift Testing (`@Test`, `#expect`, `@MainActor`, serial `--no-parallel` suites in `OpenStageTests` and `OpenStageE2ETests`) with mock `ReleaseHTTPFetching` transport and deterministic injected clock

**Target Platform**: macOS 14.0+ (Apple Silicon / Intel desktop app bundle `/Applications/OpenStage.app`)

**Project Type**: Native macOS desktop window & stage manager (6-layer acyclic SwiftPM package + shell packaging scripts)

**Performance Goals**: Zero synchronous network I/O on cold start (`>= 15s` deferred first auto check); version/SHA evaluation `< 5ms`; 24h cadence with `If-None-Match` (`ETag`) `304 Not Modified` short-circuit

**Constraints**: Zero third-party packages; zero telemetry or device IDs; `autoCheckUpdates == false` must emit 0 automatic network calls; non-activating reminder panel (`canBecomeKey == false`) must never break active typing or CJK IME marked text; single-layer `GlassSurface` + `ObsidianTheme` across dark/light modes; Developer ID code signature (`UK7MME38H9`) must remain intact

**Scale/Scope**: Dual-channel parser covering latest 10 GitHub Releases (~10 KB JSON), 3 UI surfaces (`UpdateSupportSettingsPanel`, `MenuBarManager`, `UpdateReminderController`), 2 localizations (`en`, `zh-Hans`)

## Constitution Check

*GATE: Passed pre-research and verified post-design.*

- **Principle I (Approved Intent & Architecture)**: `spec.md` approved by user (`2026-12-17`). Design preserves exact acyclic target ordering: `OpenStagePersistence` -> `OpenStageSystem` -> `OpenStageLayout` -> `OpenStageCore` -> `OpenStageUI` -> `OpenStage` (zero cycles, zero third-party SwiftPM packages, full EN/`zh-Hans` parity, `ObsidianTheme` + single-layer `GlassSurface`, CJK IME safe non-activating overlay). **PASS.**
- **Principle II (Small Batches & Owned Baselines)**: Pre-existing dirty working tree (39 entries from Dec 16 in `.harness/workspace-baseline.txt`) remains completely untouched via isolated implementation worktree. Minimal owned file set defined below. **PASS.**
- **Principle III (Test First)**: Each task writes failing `@Test` cases (version/SHA comparator, `ETag` & disabled zero-network guarantee, skip/remind-later state machine, URL allowlist, `SettingsBackup` compatibility, non-activating `UpdateReminderController`, L10n parity) before implementation, verified under `--warnings-as-errors` and serial `swift test --no-parallel`. **PASS.**
- **Principle IV (Real Product Verification)**: Planned live verification builds & signs `build/OpenStage.app`, verifies `OSBuildCommitSHA` + Developer ID `codesign`, installs to `/Applications/OpenStage.app`, and tests real Settings/MenuBar/Floating Card UI in dark & light appearances plus browser launch. **PASS.**
- **Principle V (Security, Generated Sources & Privacy)**: Strictly allowlists `https://github.com/sbraveyoung/openstage/...` release URLs; stamps generated `build/OpenStage.app/Contents/Info.plist` without polluting source `Resources/Info.plist`; documents opt-out check in `PRIVACY.md`. **PASS.**
- **Principle VI (Independent Review & User Acceptance)**: Dedicated fresh reviewer agent reruns build, serial tests, and live app inspection before user acceptance of Track A (`001`). **PASS.**
- **Principle VII (Simplicity)**: Uses Foundation `URLSession` + `DisconnectedDisplayReminderController`-style panel pattern; no unnecessary abstractions or frameworks. **PASS.**

## Project Structure

### Documentation (this feature)

```text
specs/001-release-update-reminder/
├── spec.md                              # Approved feature specification
├── checklists/requirements.md           # Specification & readiness checklist
├── plan.md                              # This file
├── research.md                          # Phase 0 architectural decisions
├── data-model.md                        # Phase 1 entities & state machine
├── quickstart.md                        # Phase 1 validation guide
├── contracts/
│   └── github-releases-and-ui.md        # HTTP, UI, L10n contracts
└── tasks.md                             # Phase 2 output (created after plan approval)
```

### Source Code (repository root)

```text
Sources/OpenStage/
├── Persistence/
│   └── SettingsBackup.swift             # Add optional updateChannelRawValue & skippedUpdateIdentifier
├── Core/
│   └── Updates/                         # [NEW]
│       ├── UpdateModels.swift           # UpdateChannel, SemanticVersion, BuildVersionStamp, ReleaseCandidate, UpdateCheckState, ReleaseURLValidator
│       ├── ReleaseComparisonEvaluator.swift # Deterministic dual-channel formal + rolling SHA comparison
│       └── GitHubReleaseUpdateChecker.swift # ReleaseHTTPFetching protocol, URLSession fetcher, ETag cache, 24h scheduler
├── UI/
│   ├── MenuBar/
│   │   └── MenuBarManager.swift         # Update available badge item & "Check for Updates..." action
│   ├── Overlays/
│   │   └── UpdateReminderController.swift # [NEW] Non-activating LiquidGlassPanel reminder card
│   └── Settings/
│       ├── SettingsModels.swift         # UpdateCallbacks & UI update status snapshot
│       ├── SettingsPreferencesStore.swift # Channel, skipped ID, snooze deadline, ETag, last check persistence
│       ├── SettingsViewModel.swift      # Bindings, manual check trigger, skip/clear-skip/download actions
│       └── Panels/
│           └── UpdateSupportSettingsPanel.swift # Channel picker, manual check button, status/error row
└── App/
    ├── AppContainer.swift               # Own ReleaseUpdateCoordinator & UpdateReminderController lifecycle
    └── Coordinators/
        └── SettingsWiring.swift         # Wire preferences, backup round-trip, SettingsViewModel & MenuBar callbacks

scripts/
└── build_app.sh                         # Stamp OSBuildCommitSHA & OSBuildTimestamp via PlistBuddy

Resources/Localizations/
├── en.lproj/Localizable.strings         # English update strings
└── zh-Hans.lproj/Localizable.strings    # Simplified Chinese update strings

PRIVACY.md                               # Document opt-out zero-identifier release check behavior

Tests/OpenStageTests/
└── Updates/                             # [NEW]
    ├── ReleaseComparisonAndChannelTests.swift # Semver, rolling SHA, same-commit suppression, URL validation, disabled auto-check
    └── UpdateReminderAndPersistenceTests.swift # Snooze/skip persistence, SettingsBackup compatibility, panel focus isolation, L10n parity
```

**Structure Decision**: Keep OpenStage's existing six-layer SwiftPM package layout (`Package.swift`) unchanged (`Sources/OpenStage/Core/Updates/` compiles inside `OpenStageCore`; `UpdateReminderController.swift` compiles inside `OpenStageUI`). Zero `Package.swift` target edits needed.

## Complexity Tracking

No Constitution violations require justification.

## Workspace Baseline And Change Ownership *(mandatory)*

- **Repository and revision**: `/Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage`, branch `main`, `HEAD` `52f52cbe1da08e5b3511597fa0da25f13ef96646`.
- **Existing work in progress**: 37 modified tracked files + 2 untracked files (`FocusedElementRoleCache.swift`, `DeepAudit20261213RemediationTests.swift`) from `Dec 16`, recorded in `.harness/workspace-baseline.txt`. **Zero overlap** with `001` except shared integration hubs `AppContainer.swift` and `SettingsWiring.swift`, which will be integrated cleanly after isolated worktree completion without overwriting any Dec 16 diff.
- **Files owned by this change**: Only the files enumerated in `Source Code (repository root)` above:
  - New: `Sources/OpenStage/Core/Updates/*.swift`, `Sources/OpenStage/UI/Overlays/UpdateReminderController.swift`, `Tests/OpenStageTests/Updates/*.swift`.
  - Modified: `SettingsBackup.swift`, `MenuBarManager.swift`, `SettingsModels.swift`, `SettingsPreferencesStore.swift`, `SettingsViewModel.swift`, `UpdateSupportSettingsPanel.swift`, `AppContainer.swift`, `SettingsWiring.swift`, `scripts/build_app.sh`, `en.lproj/Localizable.strings`, `zh-Hans.lproj/Localizable.strings`, `PRIVACY.md`.
- **Parallel execution boundary**: During implementation, Track A (`001-release-update-reminder`) runs in **isolated Git worktree A** (seeded with the baseline Dec 16 diff so tests compile identically) with zero simultaneous edits in Track B's (`002-preset-multi-mode`) worktree B. Notice `SettingsBackup.swift`, `SettingsModels.swift`, `SettingsPreferencesStore.swift`, `SettingsViewModel.swift`, `MenuBarManager.swift`, `AppContainer.swift`, `SettingsWiring.swift`, and `Localizable.strings` are touched by both tracks on **distinct, non-overlapping properties/sections**, so patches are integrated sequentially onto the main checkout by the coordinator after each subagent finishes, followed by combined build/test/GateHarness verification.
- **Unavailable physical checks**: Automated CI cannot test interactive user clicking on GitHub releases over an external network during offline unit tests; therefore live online check, browser handoff, and dark/light visual inspection on macOS desktop will be executed directly against `/Applications/OpenStage.app` using real Mac desktop runtime during verification.

## Risk And Threat Model *(mandatory for behavior changes)*

- **Untrusted inputs and outputs**: Remote GitHub JSON responses and `html_url` / `body` strings are untrusted external input. Mitigated via strict `Codable` DTOs (never evaluating scripts/HTML), control-character stripping and bounded length on release summary notes, and strict `ReleaseURLValidator` enforcing `https://github.com/sbraveyoung/openstage/...` before `NSWorkspace.shared.open`.
- **Permission and data boundaries**: Unauthenticated read-only `GET` using ephemeral `URLSessionConfiguration` (no cookies, no cached credentials, no Keychain reads, no stage/window data). Does not touch macOS Accessibility/Screen Recording/Automation TCC state or Keychain secrets. Turning `autoCheckUpdates` OFF immediately cancels scheduled tasks.
- **Concurrency and lifecycle**: `ReleaseUpdateCoordinator` runs `@MainActor` with single-flight coalesced `checkTask: Task<UpdateCheckResult, Never>?` preventing concurrent duplicate HTTP calls or stale out-of-order UI overwrites; `UpdateReminderController` uses the `DisconnectedDisplayReminderController` `OSAllocatedUnfairLock` + `detachContentAndClose()` safe panel teardown pattern (`deinit` crash prevention).
- **Blast radius**: Worst-case failure (GitHub API down/changed schema) only causes background update checks to stay silent or manual checks to show an inline localized error row; zero impact on Stage switching, window stashing, tiling, or workspace persistence.

## Verification And Recovery Design *(mandatory)*

1. **RED**: Write failing unit tests in `Tests/OpenStageTests/Updates/` covering semver comparison, rolling SHA matching & same-commit suppression, `autoCheckUpdates == false` zero-network invariant, URL allowlist rejection of non-GitHub URLs, `SettingsBackup` legacy JSON decoding + round-trip, skip/remind-later suppression, `UpdateReminderPanel.canBecomeKey == false`, and EN/`zh-Hans` L10n key parity; run `swift test --no-parallel --filter "ReleaseUpdate|UpdateReminder"` and observe expected compilation/test failure.
2. **GREEN**: Implement build stamping in `scripts/build_app.sh`, `OpenStageCore/Updates`, `OpenStageUI/Overlays/UpdateReminderController.swift`, Settings/MenuBar/Backup wiring, `PRIVACY.md`, and localization entries; verify `swift test --no-parallel --filter "ReleaseUpdate|UpdateReminder"` passes 100%.
3. **REGRESSION**: After sequential integration into the main checkout, run `swift build --build-tests -Xswiftc -warnings-as-errors`, full serial `swift test --no-parallel --filter "^OpenStageTests\."`, full serial `swift test --no-parallel --filter "^OpenStageE2ETests\."`, and `gate test --repo . -- swift test --no-parallel --filter "^OpenStageTests\."`.
4. **REAL PRODUCT**: Build `./scripts/build_app.sh`, verify Developer ID `codesign` (`UK7MME38H9`) and `OSBuildCommitSHA` inside `build/OpenStage.app/Contents/Info.plist`, quit & update `/Applications/OpenStage.app`, launch real app, inspect `UpdateSupportSettingsPanel` (both channels, loading/status/error states, dark & light modes, EN & `zh-Hans`), verify Menu Bar entries, test reminder overlay focus safety & browser handoff.
5. **EVIDENCE**: Record exact build/test outputs, GateHarness receipt, `codesign -dvvv`, `PlistBuddy` output, and live UI verification observations.
6. **DRIFT CHECK**: Verify `.harness/changed-files.txt` matches intended diff, preserved Dec 16 files remain intact, and zero source edits occurred after the final GateHarness receipt.
7. **RECOVERY**: User can immediately disable background checks via `Settings → Update & Support → Check for Updates Automatically (OFF)`; developers can revert the clean file set without affecting existing `SettingsBackup` files or stage journals.
8. **INDEPENDENT REVIEW**: Spawn an independent review subagent (never the `001` implementer) to audit diff quality, security/URL validation, single-layer glass UI, L10n parity, re-run `swift build --build-tests -Xswiftc -warnings-as-errors` + serial tests, verify `/Applications/OpenStage.app`, and submit verdict before user acceptance of the `001` subagent.

## Task Sizing And Stop Conditions

- Split `tasks.md` into small independently testable slices (`Build stamp`, `Core evaluator & checker`, `Persistence & backup`, `Reminder panel & Settings/MenuBar UI`, `Tests & live verification`).
- Stop and report if `scripts/build_app.sh` codesigning falls back to Ad-hoc, if an unexpected shared edit conflicts with the Dec 16 baseline, or if any existing test suite fails outside expected RED tests.
