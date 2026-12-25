# Implementation Plan: Multi-Mode Layout Preset Application (macOS Native, TileGrid, and TabStack)

**Branch**: `feature/002-preset-multi-mode (isolated implementation worktree off main @ 52f52cbe)` | **Date**: 2026-12-17 | **Spec**: [spec.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/002-preset-multi-mode/spec.md)

**Input**: Feature specification from `specs/002-preset-multi-mode/spec.md`

## Summary

Lift the hard-coded `.tabbedLayout` restriction on layout preset assignment so any `BentoPreset` can apply cleanly across **macOS Native** (one-shot geometry snap), **TileGrid** (tab-less interactive `TileTreeRoot` preserving split orientations, proportions, pinned app affinities, and canvas bounds), and **TabStack**. Implement `PresetTileTreeBuilder` in `OpenStageLayout`, add `PresetApplyTargetMode` (`followStage`, `native`, `bentoBox`, `tabbedLayout`) plus per-preset `preferredMode: DefaultWindowMode?` and explicit per-action mode menus in `BentoBoxSettingsPanel`, unify `handlePresetSelectPreset(_:onMonitor:targetMode:)` in `DragDropCoordinator` / `SettingsWiring` / `LayoutOrchestrator`, and keep unconfigured legacy configs compatible with existing automated tests while exposing 1-click multi-mode control in EN & `zh-Hans`.

## Technical Context

**Language/Version**: Swift 6.0 (strict concurrency checking, `-warnings-as-errors`)

**Primary Dependencies**: Apple System Frameworks only (`CoreGraphics`, `Foundation`, `AppKit`, `SwiftUI`) across OpenStage's existing six-layer targets (`Package.swift`) — strictly zero third-party dependencies

**Storage**: `TabbedLayoutPresetStore` (`tabbed-presets.json` with optional `preferredMode: DefaultWindowMode?` via `decodeIfPresent`), `SettingsPreferencesStore.ExtendedPreferencesRecord` (`presetApplyTargetModeRaw`), and `SettingsBackupDocument` schema v1 optional field (`presetApplyTargetModeRawValue: String?`)

**Testing**: Swift Testing (`@Test`, `#expect`, `@MainActor`, serial `--no-parallel` suites across `OpenStageTests` & `OpenStageE2ETests`) covering tree synthesis, native placement, undo fidelity, backup backward-compatibility, and E2E AX frame placement

**Target Platform**: macOS 14.0+ (`/Applications/OpenStage.app`)

**Project Type**: Native macOS desktop window & stage manager (6-layer acyclic SwiftPM package)

**Performance Goals**: Pure tree conversion & native frame solve `< 5ms` synchronous execution on `@MainActor`; zero extra Accessibility polling storms or retile oscillation loops

**Constraints**: Preserve 100% compatibility with existing tests expecting legacy default fallback when unconfigured; never mutate saved `BentoPreset` definitions during `< panes` / `> panes` runtime adaptation; preserve single-layer `GlassSurface` + `.labelsHidden()` horizontal alignment + `>= 4.5:1` dark/light contrast; preserve Developer ID signature (`UK7MME38H9`)

**Scale/Scope**: Built-in 9 presets + arbitrary user custom binary split trees, 4 target mode strategies, 3 entry points (`Settings`, `MenuBar`, `SnapWheel`/`Hotkeys`), 2 localizations (`en`, `zh-Hans`)

## Constitution Check

*GATE: Passed pre-research and verified post-design.*

- **Principle I (Approved Intent & Architecture)**: `spec.md` documented for user approval alongside this plan before implementation. Zero cross-layer violations (`PresetTileTreeBuilder` lives cleanly in `OpenStageLayout`; models live in `OpenStagePersistence` / `OpenStageLayout`; UI controls live in `OpenStageUI`; orchestration lives in `OpenStage` target). EN & `zh-Hans` parity preserved, `.labelsHidden()` aligned pickers inside `ObsidianTheme` / `GlassCard` with zero double-glass nesting. **PASS.**
- **Principle II (Small Batches & Owned Baselines)**: Runs in isolated implementation worktree B off baseline `52f52cbe`, preserving all 39 Dec 16 files and keeping edits disjoint from `001-release-update-reminder` until sequential integration. **PASS.**
- **Principle III (Test First)**: Failing tests covering `PresetTileTreeBuilder`, `macOS Native` one-shot snap, `TileGrid` tab-less retile & divider drag, `< panes` / `== panes` / `> panes` boundary cases, mode precedence, `undoLayout`, legacy JSON decode, and L10n parity are written first and verified failing before implementation, then regression-tested against unmodified `OpenStageTests` & `OpenStageE2ETests`. **PASS.**
- **Principle IV (Real Product Verification)**: Built and signed `/Applications/OpenStage.app` tested live with real desktop windows in both `macOS Native` and `TileGrid` modes, interactive divider resize, post-snap free drag, `Undo Layout`, and light/dark UI checks. **PASS.**
- **Principle V (Security, Generated Sources & Recovery)**: Pure local layout transformation, zero network requests, backward-compatible optional fields (`decodeIfPresent`), never overwrites `tabbed-presets.json` geometry. **PASS.**
- **Principle VI (Independent Review & User Acceptance)**: Independent fresh reviewer inspects unified integrated diff and reruns gates before user conducts separate acceptance for Agent 2 (`002`). **PASS.**
- **Principle VII (Simplicity)**: Eliminates duplicate preset-application code between `SettingsWiring` and `DragDropCoordinator`, reuses `BentoLayoutSolver.resolvedCanvasRect` + `AutoBSPPlanner` + `TileEngine` instead of introducing new tiling engines. **PASS.**

## Project Structure

### Documentation (this feature)

```text
specs/002-preset-multi-mode/
├── spec.md                              # Feature specification (awaiting approval)
├── checklists/requirements.md           # Specification & readiness checklist
├── plan.md                              # This file
├── research.md                          # Phase 0 architectural decisions
├── data-model.md                        # Phase 1 entities, precedence & undo model
├── quickstart.md                        # Phase 1 validation guide
├── contracts/
│   └── preset-multi-mode-contract.md    # Settings, MenuBar, SnapWheel, ViewModel & L10n contracts
└── tasks.md                             # Phase 2 output (created after plan approval)
```

### Source Code (repository root)

```text
Sources/OpenStage/
├── Persistence/
│   ├── PersistenceRecords.swift         # Add optional preferredMode: DefaultWindowMode? to BentoPresetRecord (additive Codable)
│   └── SettingsBackup.swift             # Add optional presetApplyTargetModeRawValue: String? to SettingsBackupDocument
├── Layout/
│   ├── Bento/
│   │   ├── BentoPresetNode.swift        # Expose preferredMode: DefaultWindowMode? on BentoPreset
│   │   └── TabbedLayoutPresetStore.swift # Support setPreferredMode(_:forPresetID:persist:)
│   └── TileEngine/
│       └── PresetTileTreeBuilder.swift  # [NEW] Convert BentoPreset -> TileTreeRoot (.bentoBox) & one-shot frames (.native)
├── UI/
│   ├── Settings/
│   │   ├── SettingsModels.swift         # Add onAssignBentoPresetWithModeRequested callback
│   │   ├── SettingsPreferencesStore.swift # Add PresetApplyTargetMode + ExtendedPreferencesRecord.presetApplyTargetModeRaw
│   │   ├── SettingsViewModel.swift      # Add setPresetApplyTargetMode, setBentoPresetPreferredMode, targetMode parameter
│   │   └── Panels/
│   │       └── BentoAndTilingSettingsPanels.swift # Global preset mode Picker, per-preset Picker, "Apply as..." menu
│   └── MenuBar/
│       └── MenuBarManager.swift         # Ensure preset menu triggers preserve mode-aware resolution
└── App/
    ├── AppContainer.swift               # Store/clear preset-driven canvas bounds for TileGrid stages as needed
    └── Coordinators/
        ├── SettingsWiring.swift         # Wire onAssignBentoPresetWithModeRequested & backup round-trip
        ├── DragDropCoordinator.swift    # Extend handlePresetSelectPreset(_:onMonitor:targetMode:) across all 3 modes
        └── LayoutOrchestrator.swift     # Use preset-seeded TileTreeRoot / canvasBounds in .bentoBox + native undo cleanup

Resources/Localizations/
├── en.lproj/Localizable.strings         # English preset target mode strings
└── zh-Hans.lproj/Localizable.strings    # Simplified Chinese preset target mode strings

Tests/OpenStageTests/
└── Layout/                              # [NEW]
    ├── PresetTileTreeBuilderTests.swift # Unit tests for .native & .bentoBox synthesis, < panes / > panes, pinned apps, immutability
    └── PresetMultiModeCoordinationTests.swift # Container tests for precedence, undo, legacy decode, backup round-trip, L10n parity

Tests/OpenStageE2ETests/
└── PresetMultiModeE2ETests.swift        # [NEW] E2E journeys for Native snap + free drag, TileGrid tab-less tiling, Settings UI actions
```

**Structure Decision**: Keep OpenStage's existing six-layer SwiftPM targets untouched (`PresetTileTreeBuilder.swift` lives inside `OpenStageLayout`; `PresetApplyTargetMode` & optional record fields live in `OpenStagePersistence`; UI lives in `OpenStageUI`; orchestration lives in `OpenStage`).

## Complexity Tracking

No Constitution violations require justification.

## Workspace Baseline And Change Ownership *(mandatory)*

- **Repository and revision**: `/Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage`, branch `main`, `HEAD` `52f52cbe1da08e5b3511597fa0da25f13ef96646`.
- **Existing work in progress**: 37 modified tracked files + 2 untracked files from `Dec 16` recorded in `.harness/workspace-baseline.txt`. Crucially, note that `PersistenceRecords.swift`, `AppContainer.swift`, `SettingsWiring.swift`, and `LayoutOrchestrator.swift` already contain Dec 16 continuity changes (`stageSleepWakeGate`, `historicalStageOrigins`). All `002` edits to those files MUST be strictly additive and preserve every Dec 16 fix intact.
- **Files owned by this change**: Only the files listed in `Source Code (repository root)` above (`PresetTileTreeBuilder.swift`, `BentoPresetNode.swift`, `TabbedLayoutPresetStore.swift`, `PersistenceRecords.swift`, `SettingsBackup.swift`, `SettingsModels.swift`, `SettingsPreferencesStore.swift`, `SettingsViewModel.swift`, `BentoAndTilingSettingsPanels.swift`, `MenuBarManager.swift`, `AppContainer.swift`, `SettingsWiring.swift`, `DragDropCoordinator.swift`, `LayoutOrchestrator.swift`, both `Localizable.strings` files, and new `PresetMultiMode*Tests`).
- **Parallel execution boundary**: Implemented in **isolated Git worktree B** (distinct from `001-release-update-reminder`'s worktree A) with Dec 16 baseline seeded. Shared hub files (`SettingsBackup.swift`, `SettingsModels.swift`, `SettingsPreferencesStore.swift`, `SettingsViewModel.swift`, `MenuBarManager.swift`, `AppContainer.swift`, `SettingsWiring.swift`, `Localizable.strings`) touch distinct feature properties/sections and are merged sequentially onto the main checkout by the coordinator before unified testing.
- **Unavailable physical checks**: Headless Swift tests simulate AX window frame moves via `MockAXClient`; therefore post-snap interactive dragging by hand and real multi-app window responsiveness in macOS Accessibility MUST be verified on live `/Applications/OpenStage.app`.

## Risk And Threat Model *(mandatory for behavior changes)*

- **Untrusted inputs and outputs**: Custom `tabbed-presets.json` or imported `OpenStage-Backup.json` could hold unknown string values for `preferredMode` or `presetApplyTargetModeRaw`. Mitigated via safe optional enum decoding (`DefaultWindowMode(rawValue:)` / `PresetApplyTargetMode(rawValue:) ?? .tabbedLayout`) that never throws or crashes on unknown enum cases.
- **Permission and data boundaries**: Purely local layout & persistence logic; preserves user window ownership and never overrides Stage window membership rules or `keepFloating` window exceptions.
- **Concurrency and lifecycle**: All coordinator state mutations (`stageModeTransitionTask?.cancel()`, `stageManager.setStageMode`, `tileTreesByStageDisplay`, `bentoPaneStatesByStageDisplay`, `canvasBoundsOverrideByStageDisplay`) run serialized on `@MainActor`. Setting `suppressStageModeEventRetile = true` around `setStageMode` prevents re-entrant retile storms when constructing a preset-backed `TileTreeRoot`.
- **Blast radius**: Incorrect tree synthesis or retile overwrite could fall back to balanced auto-BSP (`buildBalanced`) instead of preserving the preset, or accidentally disturb existing `.tabbedLayout` tests. Mitigated by unit tests pinning exact leaf splits/ratios and keeping unconfigured fallback `.tabbedLayout` while verifying full `OpenStageTests` + `OpenStageE2ETests`.

## Verification And Recovery Design *(mandatory)*

1. **RED**: Write failing unit & E2E tests (`PresetTileTreeBuilderTests`, `PresetMultiModeCoordinationTests`, `PresetMultiModeE2ETests`) testing `.native` one-shot snap + post-snap free movement, `.bentoBox` tab-less split tree synthesis across `0` / `< panes` / `== panes` / `> panes` + pinned apps + zero tab overlays, precedence chain, `undoLayout`, legacy JSON decode, backup round-trip, and EN/`zh-Hans` L10n parity; observe expected compilation/test failure via `swift test --no-parallel --filter "PresetTileTreeBuilder|PresetMultiMode"`.
2. **GREEN**: Implement `PresetTileTreeBuilder`, persistence/backup models, Settings UI controls, coordinator unification, and localization strings; verify `PresetTileTreeBuilder|PresetMultiMode` tests pass 100%.
3. **REGRESSION**: After sequential integration of both `001` and `002` onto the main checkout, run `swift build --build-tests -Xswiftc -warnings-as-errors`, full serial `swift test --no-parallel --filter "^OpenStageTests\."`, full serial `swift test --no-parallel --filter "^OpenStageE2ETests\."` (including untouched `Tier5AdversarialSweepE2ETests`, `M4AGlassOnboardingSettingsTests`, `TabStackMissionControlIsolationTests`), and `gate test --repo . -- swift test --no-parallel --filter "^OpenStageTests\."`.
4. **REAL PRODUCT**: Build `./scripts/build_app.sh`, verify Developer ID signature (`UK7MME38H9`), install & launch `/Applications/OpenStage.app`, interactively test presets across `macOS Native` and `TileGrid` stages, drag windows after native snap, drag split dividers after TileGrid preset, undo both, and verify dark/light Settings controls in EN & `zh-Hans`.
5. **EVIDENCE**: Record serial build/test outputs, GateHarness receipt, Developer ID `codesign` output, and live multi-mode behavior verification notes.
6. **DRIFT CHECK**: Verify `.harness/changed-files.txt`, confirm all 39 Dec 16 continuity/isolation edits remain intact, and verify zero source changes occurred after final GateHarness receipt.
7. **RECOVERY**: Users can immediately revert to `TabStack` preset mode via the Settings dropdown without losing presets, stages, or backups; legacy `tabbed-presets.json` and backups decode without errors.
8. **INDEPENDENT REVIEW**: Spawn an independent review subagent after unified integration to audit both `001` and `002` changes, verify Dec 16 Stage continuity fixes remain intact, re-run full strict build + serial tests + live `/Applications/OpenStage.app` verification, and require separate user acceptance for Agent 1 (`001`) and Agent 2 (`002`).

## Task Sizing And Stop Conditions

- Split `tasks.md` into independently verifiable slices (`PresetTileTreeBuilder` pure layout, persistence & backup compatibility, `SettingsViewModel` & `BentoBoxSettingsPanel` UI, `DragDropCoordinator` / `LayoutOrchestrator` integration, unit/E2E tests & live verification).
- Stop and re-plan if integrating `002` into `LayoutOrchestrator.swift` / `PersistenceRecords.swift` conflicts with Dec 16 `DeepAudit` / `Continuity` fixes or breaks any untouched regression test in `OpenStageTests` / `OpenStageE2ETests`.
