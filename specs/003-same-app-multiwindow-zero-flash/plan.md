# Implementation Plan: Universal Zero-Flash Multi-Window & Auxiliary Popup Management

**Branch**: `main (plan phase; 15 pre-existing uncommitted files preserved)` | **Date**: 2026-12-19 | **Spec**: [spec.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/003-same-app-multiwindow-zero-flash/spec.md)

**Input**: Feature specification from [spec.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/003-same-app-multiwindow-zero-flash/spec.md) (approved by user on 2026-12-19)

## Summary

Eliminate screen flashing across all three multi-window scenarios — (1) same-Stage same-app tab switching, (2) Stage departure and cross-Stage document opening, and (3) secondary/auxiliary popup spawning — universally across all macOS applications with zero hardcoded bundle-ID whitelists and SIP enabled. Deliver the approved 4-layer architecture (**方案 A**):

1. **Layer 1 (`FR-001`–`FR-004`)**: Replace same-PID `TabStack` `AXMinimized` hiding with unshared outer-edge corner-parking (`LiveWindowFrameParker`) under compositor freeze (restore/raise incoming before parking outgoing), with clamp-rejection fallback (`coveredBehind` or single-window `AXMinimized`) and automatic focus-bounce restoration for Window menu / `` Cmd+` `` selection.
2. **Layer 2 (`FR-005`, `FR-006`)**: Pre-park eligible outgoing Stage windows to `(maxX - 2, maxY - 2)` **before** calling `driver.hideApplication(pid:)` so OS-level `LaunchServices` wakeups never flash old-Stage windows center-screen; restore exact frames on return and center-rescue brand-new child windows spawned at parked coordinates.
3. **Layer 3 (`FR-007`–`FR-009`)**: Guard closed/historical/in-place slot claiming by live-PID window lineage (even when `title == ""`) so running apps' secondary popups stay floating at natural size under `.keepFloating`; shield active floating windows from passive `AXRaise` during background retiles while preserving manual drag-to-tab-bar / split-edge docking.
4. **Layer 4 (`FR-010`–`FR-012`)**: Delete `documentHandoffCandidateBundleIDs`, keep active-Stage native `AXTabGroup` tabs intact in place, detect cross-Stage native-tab absorption universally via injectable `NativeWindowTabControlling` + locale-independent `moveTabToNewWindow:` detachment (or fallback migration), and durably track parked tabs in `WindowStashJournalRecord.parkedTabEntries` (without polluting `cachedStashedWindowIDs()`) for clean quit and Watchdog crash recovery.

## Technical Context

**Language/Version**: Swift 6.0 (strict concurrency checking, `-Xswiftc -warnings-as-errors`)

**Primary Dependencies**: Apple System Frameworks only (`AppKit`, `ApplicationServices`, `CoreGraphics`, `Foundation`, `os`) across OpenStage's existing six-layer SwiftPM targets (`Package.swift`) — strictly zero third-party dependencies

**Storage**: Additive `parkedTabEntries: [ParkedTabWindowRecord]` field on `WindowStashJournalRecord` (`window-stash.journal.json`, `schemaVersion = 1`, `decodeIfPresent` backward compatible) coordinated under existing `POSIXFileLock`

**Testing**: Swift Testing (`@Test`, `#expect`, `@MainActor`, serial `--no-parallel`) across `OpenStageTests` and `OpenStageE2ETests`, including new `ZeroFlashMultiWindowUnitTests` and `ZeroFlashMultiWindowE2ETests` plus aligned `TabStackMissionControlIsolationTests`

**Target Platform**: macOS 14.0+ with SIP enabled (`/Applications/OpenStage.app`, Developer ID `UK7MME38H9`)

**Project Type**: Native macOS desktop window & stage manager (6-layer acyclic SwiftPM package)

**Performance Goals**: Same-app tab visibility swap `< 50ms` orchestration time (no ~1.1s Dock Genie animations and no 1.5s post-minimize focus-settle polling loop); pure lineage/geometry checks `< 5ms` on `@MainActor`

**Constraints**: SIP remains enabled; zero hardcoded per-app document-handoff whitelists; `WindowStashJournal.cachedStashedWindowIDs()` strictly excludes active-Stage `parkedTabEntries`; `WindowInventoryCoordinator.swift` remains untouched; preserve CJK IME marked-text composition by never leaving focus in parked 2px corner windows; preserve Round-2 Stage-1 WeChat `orderOut:` fix; zero `git commit` or `git push` without explicit user authorization

**Scale/Scope**: Applies universally to all multi-window macOS apps (including Preview, Finder, WeChat, Electron/Qt/Cocoa/third-party apps), multi-display topologies with unshared outer-edge selection, both OpenStage pane tabs and macOS *Prefer tabs = Always* native tabs

## Constitution Check

*GATE: Passed pre-research and re-verified post-design.*

- **Principle I (Approved Intent & Architecture)**: `spec.md` approved by user on 2026-12-19 (`**Status**: Approved (2026-12-19)`). Six-layer acyclic graph preserved strictly (`OpenStagePersistence` holds `ParkedTabWindowRecord` & journal APIs; `OpenStageSystem` holds `NativeWindowTabControlling`, `LiveWindowFrameParker`, `LiveWindowVisibilityController`; `OpenStageCore` holds `StageManager` cascade rescue; `OpenStage` holds coordinator orchestration & `WatchdogEntryHandler`). Zero SwiftPM third-party dependencies. **PASS.**
- **Principle II (Small Batches & Owned Baselines)**: Baseline recorded in `.harness/workspace-baseline-003.txt` (`main` @ `481af0f79e77313fa3f06dc397dab1f9fefd65f0`, preserving 15 existing dirty/untracked files). Single writer in main checkout; `WindowInventoryCoordinator.swift` untouched. **PASS.**
- **Principle III (Test First)**: Implementation executes strict RED -> GREEN -> Regression slices across Layers 1–4. Existing `T8`/`T45` Dock-cooldown tests keep full `tabStackMinimizedWindowIDs` coverage via `enableTabStackCornerParkOverride = false`, while `T2`/`T6`/`T7`/`T46` align to corner-parking without weakening invariants. **PASS.**
- **Principle IV (Real Product Verification)**: Plan requires Developer ID signed `/Applications/OpenStage.app` installation and live walkthrough across Preview (3 PDFs + cross-Stage open + native tabs), WeChat (popups floating + manual drag-to-tab-bar), Finder (2 windows), Window menu / `` Cmd+` `` CJK IME check, and clean quit coordinate audit. **PASS.**
- **Principle V (Security, Generated Sources & Recovery)**: Pure local macOS Accessibility + compositor coordination; zero network/telemetry/SIP changes. Write-ahead persistence in `window-stash.journal.json` ensures clean quit and Watchdog crash recovery restore all parked coordinates; additive `decodeIfPresent` keeps legacy v1 journals readable. **PASS.**
- **Principle VI (Independent Review & User Acceptance)**: After implementation and full gates, spawn a brand-new independent Swift reviewer agent (distinct from implementer) to inspect the diff, rerun strict build/tests, verify `codesign`, and obtain `Verdict: PASS` with zero P0–P3 findings before user acceptance. **PASS.**
- **Principle VII (Simplicity)**: Reuses existing `LiveWindowFrameParker`, `WindowStashJournal`, `POSIXFileLock`, `axThreadRegistry`, and `windowSpaceBridge.withCompositorFrozen`, and deletes the obsolete 15-app `documentHandoffCandidateBundleIDs` table instead of adding parallel engines or whitelists. **PASS.**

## Project Structure

### Documentation (this feature)

```text
specs/003-same-app-multiwindow-zero-flash/
├── spec.md                              # Approved feature spec
├── checklists/requirements.md           # Spec readiness checklist
├── plan.md                              # This file
├── research.md                          # Phase 0 decisions & ground truth
├── data-model.md                        # Phase 1 entities & state machine
├── quickstart.md                        # Phase 1 build & live check guide
├── contracts/
│   └── zero-flash-multiwindow-contract.md
└── tasks.md                             # Phase 2 (after plan approval)
```

### Source Code (repository root)

```text
Sources/OpenStage/
├── Persistence/
│   ├── PersistenceRecords.swift         # Add ParkedTabWindowRecord + optional parkedTabEntries
│   └── WindowStashJournal.swift         # Add parkedTabEntries read/upsert/remove (isolated from cachedStashedWindowIDs)
├── System/
│   ├── Accessibility/
│   │   ├── NativeWindowTabController.swift # [NEW] NativeWindowTabControlling + live AX moveTabToNewWindow: impl
│   │   ├── LiveWindowFrameParker.swift  # Verify/expose non-parked safety helpers as needed
│   │   └── LiveWindowVisibilityController.swift # Pre-park before app.hide() + handoff frame preservation
│   └── SkyLight/
│       └── WindowSpaceStash.swift       # Ensure non-parked originalFrame resolution on stash
├── Core/
│   └── Stage/
│       └── StageManager.swift           # Pass non-parked originalFrame on depart + .windowAdded cascade rescue
└── App/
    ├── AppContainer.swift               # Parked tab state, override flag, live-PID lineage guard, quit/rescue restore
    ├── WatchdogEntryHandler.swift       # Restore record.parkedTabEntries on abnormal exit rescue
    └── Coordinators/
        ├── DragDropCoordinator.swift    # Layer 1 corner-park, freeze swap order, clamp fallback, restore
        └── LayoutOrchestrator.swift     # Focus-bounce link, slot guard, Z-order shield, delete whitelist, Layer 4 handoff

Tests/OpenStageTests/
├── ZeroFlashMultiWindowUnitTests.swift  # [NEW] Layers 1–4 + journal + Watchdog + non-listed synthetic app tests
└── TabStackMissionControlIsolationTests.swift # Align T2/T6/T7/T46 to corner-park; pin T8/T45 override=false

Tests/OpenStageE2ETests/
└── ZeroFlashMultiWindowE2ETests.swift   # [NEW] Swap ordering, Stage pre-park, cascade rescue, floating + drag dock, zero-whitelist
```

**Structure Decision**: Reuse the repository's existing six-layer SwiftPM package layout verbatim. Only three new files are planned (`NativeWindowTabController.swift`, `ZeroFlashMultiWindowUnitTests.swift`, `ZeroFlashMultiWindowE2ETests.swift`); `WindowInventoryCoordinator.swift` and all unrelated modules remain untouched.

## Complexity Tracking

No Constitution violations require justification.

## Workspace Baseline And Change Ownership *(mandatory)*

- **Repository and revision**: `/Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage`, branch `main`, `HEAD` `481af0f79e77313fa3f06dc397dab1f9fefd65f0`.
- **Existing work in progress**: 15 pre-existing modified/untracked files recorded in `.harness/workspace-baseline-003.txt` and `.harness/changed-files.txt` (including Round-2 Stage-1 WeChat `orderOut:` fix in `StageManager.swift`, `AppContainer.swift`, `WeChatAttachedSubwindowAdaptiveLayoutTests.swift`, and prior `LayoutOrchestrator.swift`, `DragDropCoordinator.swift`, `SettingsWiring.swift`, `TileAnimator.swift`, `AnimationWriteMailbox.swift`, `AXClientProviding.swift`, `WindowAccessibility.swift`, `DragInteractionCoordinator.swift`, `TitleBarDragDetector.swift`, `TerminalAndExposureResilience.swift`, `M1PerceptionDoubles.swift`, `InAppTabDragSuppressionTests.swift`). All edits to shared files MUST be strictly additive and preserve prior accepted fixes.
- **Files owned by this change**: The exact list in `Source Code (repository root)` above (plus updating `.harness/changed-files.txt` during implementation). No UI localization files need modification unless a user-visible string is introduced during implementation (in which case EN and `zh-Hans` must stay 1:1).
- **Parallel execution boundary**: Single implementation writer in the main checkout; read-only research and independent final review may run in parallel.
- **Unavailable physical checks**: Headless Swift tests cannot observe real WindowServer compositor frames, Dock Genie animations, or live CJK IME candidate placement; those MUST be checked live on `/Applications/OpenStage.app` during real-product verification.

## Risk And Threat Model *(mandatory for behavior changes)*

- **Untrusted inputs and outputs**: Legacy `window-stash.journal.json` files lacking `parkedTabEntries` or containing corrupt/stale coordinates (NaN, `<= 0` size, dead PID) could crash decoding or move windows off-screen. Mitigated by `decodeIfPresent(...) ?? []`, finite/positive rect guards in `restoreOriginalFrameIfValid`, and dead-window pruning.
- **Permission and data boundaries**: Pure local Accessibility and WindowServer coordination; zero network traffic, zero telemetry, zero privilege escalation, zero SIP changes. Never bypasses TCC checks (`isProcessTrusted()`).
- **Concurrency and lifecycle**: All coordinator mutations run serialized on `@MainActor`, while AX IPC executes on per-PID `axThreadRegistry` threads guarded by monotonic `actionEpochByWindowID` tokens (preventing rapid A -> B -> C switches from applying stale park/restore writes). Write-ahead journal updates run under existing `POSIXFileLock` before off-screen moves.
- **Blast radius**:
  - Misclassifying an active-Stage parked tab as inactive-Stage stashed would cause Stage eviction -> prevented by keeping `parkedTabEntries` separate from `entries` and excluded from `cachedStashedWindowIDs()`.
  - Apps refusing off-screen parking could leave a sliver or block clicks -> prevented by `LiveWindowFrameParker` rollback + `FR-003` `coveredBehind` / single-window `AXMinimized` fallback.
  - Crashed OpenStage could leave windows at `(maxX - 2, maxY - 2)` -> prevented by durable `parkedTabEntries` + `WatchdogEntryHandler` + `rescueAllWindows()` + `shutdown()`.
  - Feature-level rollback switch: `enableTabStackCornerParkOverride = false` instantly restores legacy `AXMinimized` behavior for testing or emergency fallback.

## Verification And Recovery Design *(mandatory)*

1. **RED**: Write failing unit & E2E tests in `ZeroFlashMultiWindowUnitTests` and `ZeroFlashMultiWindowE2ETests` covering:
   - Same-PID inactive tab corner-parking with zero `minimizeWindow` calls (`FR-001`) and incoming-restore-before-outgoing-park ordering (`FR-002`).
   - Clamp rejection fallback (`coveredBehind` when enclosed, single-window `AXMinimized` when not enclosed) (`FR-003`).
   - Focus bounce onto parked sibling via Window menu / `` Cmd+` `` restores pane frame and activates tab (`FR-004`).
   - `LiveWindowVisibilityController.miniaturize` pre-parks before `driver.hideApplication(pid:)`, preserves `originalFrame` across `releaseAppHiddenWindowWithoutUnhiding`, and `.windowAdded` center-rescues off-screen cascaded child windows (`FR-005`, `FR-006`).
   - Live-PID slot-claim block (empty title and `AXStandardWindow`), passive retile floating Z-order shield, and manual drag-to-tab-bar docking (`FR-007`–`FR-009`).
   - Active-Stage native `AXTabGroup` retention without tear-off, cross-Stage off-screen `nativeTabCount` growth detection + locale-independent `moveTabToNewWindow:` detach + fallback migration for a synthetic non-listed app, and zero whitelist references (`FR-010`, `FR-011`).
   - `WindowStashJournal` `parkedTabEntries` round-trip, legacy v1 JSON decode, `cachedStashedWindowIDs()` isolation, clean quit restore, and `WatchdogEntryHandler` rescue (`FR-012`).
   Confirm expected failures before writing production edits.
2. **GREEN**: Implement Layers 1–4 + persistence/Watchdog recovery in small batches, turning each slice green and updating `TabStackMissionControlIsolationTests` `T2`/`T6`/`T7`/`T46` (and pinning `T8`/`T45` to `enableTabStackCornerParkOverride = false`).
3. **REGRESSION**: Run `git diff --check`, `swift build --build-tests -Xswiftc -warnings-as-errors`, targeted `ZeroFlashMultiWindow`, `TabStackMissionControlIsolationTests`, `WeChatAttachedSubwindowAdaptiveLayoutTests`, `ManualPopupPlacementE2ETests`, `Round17CrashAndOverviewDragTests`, full serial `swift test --skip-build --no-parallel --filter "^OpenStageE2ETests\."`, and `~/.local/bin/gate test --repo "$PWD" -- swift test --skip-build --no-parallel --filter "^OpenStageTests\."`.
4. **REAL PRODUCT**: Build `./scripts/build_app.sh`, verify Developer ID `UK7MME38H9` via `codesign`, quit old app, `ditto` into `/Applications/OpenStage.app`, re-verify `codesign`, relaunch, and run live checks from [quickstart.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/003-same-app-multiwindow-zero-flash/quickstart.md) across Preview, WeChat, Finder, and clean quit.
5. **EVIDENCE**: Save serial test summaries, GateHarness receipt hash, `codesign` output, live WindowServer coordinates before/after switches & quit, and `/usr/bin/log` traces.
6. **DRIFT CHECK**: Verify `.harness/changed-files.txt` lists every modified/added file, confirm `WindowInventoryCoordinator.swift` and Round-2 WeChat `orderOut:` logic remain untouched, and confirm zero source changes occur after the final GateHarness receipt.
7. **RECOVERY**: Legacy `window-stash.journal.json` decodes cleanly with `parkedTabEntries == []`; `enableTabStackCornerParkOverride = false` reverts Layer 1 instantaneously; full rollback reverts only Feature `003` hunks without disturbing the 15 baseline edits.
8. **INDEPENDENT REVIEW**: Spawn a fresh independent Swift reviewer subagent (distinct from the implementer) to audit the entire diff, re-run strict build, targeted & regression checks, verify `codesign`, and issue `Verdict: PASS` with 0 P0–P3 findings before submitting for user acceptance.

## Task Sizing And Stop Conditions

- Split `tasks.md` (created **after** user approves this plan) into 5 independently verifiable batches:
  1. **Batch A (Persistence & Recovery)**: `ParkedTabWindowRecord`, `WindowStashJournal` `parkedTabEntries` APIs, `WatchdogEntryHandler` rescue, legacy decode & isolation tests.
  2. **Batch B (Layer 1 — Same-Stage Corner-Park)**: `DragDropCoordinator` corner-park, freeze ordering, `FR-003` clamp fallback, `FR-004` focus-bounce link, quit/mode-exit restore, `TabStackMissionControlIsolationTests` alignment.
  3. **Batch C (Layer 2 — Stage Pre-Park & Cascade Rescue)**: `LiveWindowVisibilityController` pre-park-before-`app.hide()`, `releaseAppHiddenWindowWithoutUnhiding` handoff preservation, `WindowSpaceStash` non-parked frame lookup, `StageManager` `.windowAdded` center rescue.
  4. **Batch D (Layer 3 — Floating Popup Shield)**: Live-PID lineage slot-claim guard (`AppContainer` & `LayoutOrchestrator`) + passive retile floating Z-order shield + manual drag-dock regression check.
  5. **Batch E (Layer 4 — Zero-Whitelist Dual-Tab)**: `NativeWindowTabController.swift`, remove `documentHandoffCandidateBundleIDs`, same-Stage native tab preservation, cross-Stage universal poll + `moveTabToNewWindow:` detach / fallback migration, full gates + signed live deployment + independent review.
- **Stop and re-plan if**:
  - Any untouched regression test in `OpenStageTests` / `OpenStageE2ETests` fails due to an unexpected interaction with `parkedTabEntries` or pre-park ordering.
  - Fixing a regression appears to require modifying `WindowInventoryCoordinator.swift` or altering Round-2 WeChat `orderOut:` logic.
  - Real macOS testing discovers an app whose pre-parked `app.hide()` corrupts `NSWindowFrameAutosaveName` even after restoring coordinates on unhide.
