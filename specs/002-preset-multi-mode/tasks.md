# Tasks: Multi-Mode Layout Preset Application (macOS Native, TileGrid, and TabStack)

**Input**: Design documents from `specs/002-preset-multi-mode/`

**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/preset-multi-mode-contract.md`, `quickstart.md`

**Organization**: Organized by user story priority (P1 -> P2) so each increment is independently testable via strict TDD inside isolated worktree `wt-002`.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies on incomplete tasks)
- **[Story]**: User story mapping (`[US1]`, `[US2]`, `[US3]`)
- All production tasks follow the mandatory `Production Task Contract` below (Baseline -> RED -> GREEN -> REGRESSION -> REAL RUNTIME -> FINAL EVIDENCE -> DRIFT -> REVIEW -> ACCEPTANCE).

---

## Phase 1: Setup & Baseline Verification

**Purpose**: Confirm clean compilation of `Dec 16`-seeded isolated worktree `wt-002` before feature implementation.

- [ ] T001 Verify Dec 16 baseline compilation in isolated worktree `wt-002` via `swift build --build-tests -Xswiftc -warnings-as-errors` before making feature edits

---

## Phase 2: Foundational Domain, Synthesis & Compatibility Persistence

**Purpose**: Implement core `PresetApplyTargetMode`, optional per-preset `preferredMode`, backup compatibility, and pure `PresetTileTreeBuilder` required by US1–US3.

**⚠️ CRITICAL**: Complete before UI & Stage coordinator wiring tasks.

- [ ] T002 [P] Write failing layout unit tests covering `PresetTileTreeBuilder.buildTileTree` (preserves split axes & clamped ratios `[0.15, 0.85]`, pinned bundle priority matching, collapsing `< panes` leaves, sub-splitting `> panes` vs. `keepExtraWindowsFloating`, `0` windows, non-mutation of input `BentoPreset`) and `PresetTileTreeBuilder.solveNativePlacementFrames` (`BentoLayoutSolver.resolvedCanvasRect`, `gap`, pinned apps, up to `paneCount` windows) (`data-model.md` `PresetTileTreeResult.tree`, `PresetTileTreeResult.canvasRect`, `PresetNativePlacementPlan.framesByWindowID`) in `Tests/OpenStageTests/Layout/PresetTileTreeBuilderTests.swift`
- [ ] T003 [P] Write failing coordination & persistence unit tests covering precedence (`explicit targetMode > BentoPreset.preferredMode > ExtendedPreferencesRecord.presetApplyTargetModeRaw`), legacy `.tabbedLayout` fallback when unconfigured, `SettingsBackupDocument.presetApplyTargetModeRawValue` round-trip, legacy JSON decoding without `preferredMode`, `undoLayout` across `.native` and `.bentoBox`, and EN/`zh-Hans` L10n parity (`data-model.md` `PresetApplyTargetMode`, `BentoPresetRecord.preferredMode`, `ExtendedPreferencesRecord.presetApplyTargetModeRaw`, `SettingsBackupDocument.presetApplyTargetModeRawValue`) in `Tests/OpenStageTests/Layout/PresetMultiModeCoordinationTests.swift`
- [ ] T004 [P] Write failing E2E tests covering `.native` one-shot snap + post-snap free drag, `.bentoBox` tab-less tiling with `BSPResizeOverlay` handles & zero `PresetPaneTabOverlay` tabs, partial `canvasBounds` (`Centered Focus`), and `undoLayout` restoration in `Tests/OpenStageE2ETests/PresetMultiModeE2ETests.swift`
- [ ] T005 Confirm RED test failure by running `swift test --no-parallel --filter "PresetTileTreeBuilder|PresetMultiMode"` inside `wt-002`
- [ ] T006 [P] Add `PresetApplyTargetMode` enum (`resolvedMode(currentStageMode:)`) and optional `BentoPresetRecord.preferredMode: DefaultWindowMode?` via `decodeIfPresent` (`data-model.md` `PresetApplyTargetMode`, `BentoPresetRecord.preferredMode`) in `Sources/OpenStage/Persistence/PersistenceRecords.swift`
- [ ] T007 [P] Expose `BentoPreset.preferredMode: DefaultWindowMode?` (`data-model.md` `BentoPreset.preferredMode`) in `Sources/OpenStage/Layout/Bento/BentoPresetNode.swift` and add `setPreferredMode(_:forPresetID:persist:)` in `Sources/OpenStage/Layout/Bento/TabbedLayoutPresetStore.swift`
- [ ] T008 Implement pure `PresetTileTreeBuilder` (`buildTileTree` returning `PresetTileTreeResult` & `solveNativePlacementFrames` returning `PresetNativePlacementPlan`, reusing `BentoLayoutSolver.resolvedCanvasRect` & `AutoBSPPlanner`) (`data-model.md` `PresetTileTreeResult`, `PresetNativePlacementPlan`) in `Sources/OpenStage/Layout/TileEngine/PresetTileTreeBuilder.swift`
- [ ] T009 Add `ExtendedPreferencesRecord.presetApplyTargetModeRaw` (`data-model.md` `ExtendedPreferencesRecord.presetApplyTargetModeRaw`) in `Sources/OpenStage/UI/Settings/SettingsPreferencesStore.swift` and `SettingsBackupDocument.presetApplyTargetModeRawValue` (`data-model.md` `SettingsBackupDocument.presetApplyTargetModeRawValue`) in `Sources/OpenStage/Persistence/SettingsBackup.swift`

**Checkpoint**: Pure preset-to-TileGrid / Native solver and backward-compatible models compile cleanly.

---

## Phase 3: User Story 1 - Apply Layout Presets in TileGrid Without Tab Bars (Priority: P1) 🎯 MVP

**Goal**: Applying any preset targeting `.bentoBox` (`TileGrid`) builds a live tab-less BSP split tree (`TileTreeRoot`), activates `BSPResizeOverlay` handles, suppresses pane tab overlays, honors partial `canvasBounds`, and supports full `undoLayout`.

**Independent Test**: Run `PresetTileTreeBuilderTests` and `PresetMultiModeE2ETests` `TileGrid` tests verifying split tree fidelity, divider resizing, zero `presetPaneTabOverlayController` models, and `undoLayout`.

- [ ] T010 [US1] Extend `LayoutOrchestrator.retileActiveStage` `.bentoBox` branch to solve frames and split handles inside non-fullscreen `canvasBoundsOverrideByStageDisplay` (via `BentoLayoutSolver.resolvedCanvasRect`), clear `bentoPaneStatesByStageDisplay` / pane tab overlays cleanly, and support preset-seeded tree undo (`MultiDisplayUndoState`) in `Sources/OpenStage/App/Coordinators/LayoutOrchestrator.swift`
- [ ] T011 [US1] Update `handlePresetSelectPreset(_:onMonitor:targetMode:)` to resolve target mode precedence and execute `.bentoBox` preset assignment + `PresetTileTreeBuilder.buildTileTree` seeding without forcing `.tabbedLayout` in `Sources/OpenStage/App/Coordinators/DragDropCoordinator.swift`

**Checkpoint**: Presets applied in `TileGrid` mode stay in `TileGrid` with interactive dividers and zero tab bars.

---

## Phase 4: User Story 2 - Apply Layout Presets in macOS Native as One-Shot Placement (Priority: P1)

**Goal**: Applying any preset targeting `.native` (`macOS Native`) executes one-shot window positioning (`PresetTileTreeBuilder.solveNativePlacementFrames`), leaves Stage in `.native` with zero continuous retile lock-in or overlays, and supports `undoLayout`.

**Independent Test**: Run `PresetMultiModeCoordinationTests` and `PresetMultiModeE2ETests` `.native` snap + post-snap drag + `undoLayout` tests.

- [ ] T012 [US2] Implement `.native` one-shot branch in `handlePresetSelectPreset(_:onMonitor:targetMode:)`: push undo snapshot, set/keep `.native` mode, clear `tileTreesByStageDisplay` / `bentoPaneStatesByStageDisplay` for that Stage/display, dismiss tab & divider overlays, apply frames via `applyTargetFrames`, and update `stageManager` recorded window frames in `Sources/OpenStage/App/Coordinators/DragDropCoordinator.swift` and `Sources/OpenStage/App/AppContainer.swift`

**Checkpoint**: Users can snap windows using any preset in `macOS Native` mode and drag windows freely afterward or undo cleanly.

---

## Phase 5: User Story 3 - User-Selectable Preset Target Mode, Explicit Menu & Backup Round-Trip (Priority: P2)

**Goal**: Expose global Preset Application Mode picker (`Follow Active Stage Mode` / `macOS Native` / `TileGrid` / `TabStack`), per-preset `preferredMode` picker, and explicit `Apply as…` menu in Settings, route Menu Bar/SnapWheel/Hotkeys uniformly, support backup export/import/reset, and maintain 100% EN/`zh-Hans` parity.

**Independent Test**: Verify `SettingsViewModel` / `SettingsBackupTests` / `BentoBoxSettingsPanel` bindings, precedence tests, untouched legacy `S1-BUG-07` & `M4AGlassOnboardingSettingsTests`, and EN/`zh-Hans` L10n parity.

- [ ] T013 [US3] Add `onAssignBentoPresetWithModeRequested` to `SettingsCallbacks` (`Sources/OpenStage/UI/Settings/SettingsModels.swift`), add `setPresetApplyTargetMode`, `setBentoPresetPreferredMode`, and `assignBentoPresetToActiveStage(_:targetMode:)` in `Sources/OpenStage/UI/Settings/SettingsViewModel.swift`, and wire backup export/import/reset in `Sources/OpenStage/UI/Settings/SettingsBackupCoordinator.swift`
- [ ] T014 [US3] Unify `SettingsWiring` `onAssignBentoPresetRequested` / `onAssignBentoPresetWithModeRequested` to delegate through `handlePresetSelectPreset(_:targetMode:)` (`Sources/OpenStage/App/Coordinators/SettingsWiring.swift`) and verify Menu Bar / SnapWheel preset invocation paths in `Sources/OpenStage/UI/MenuBar/MenuBarManager.swift`
- [ ] T015 [US3] Add `.labelsHidden()` aligned global **Preset Application Mode** `Picker`, per-preset preferred mode `Picker`, and **Apply to Active Stage / Apply as…** menu (`contracts/preset-multi-mode-contract.md` §1) using `ObsidianTheme` / `GlassCard` in `Sources/OpenStage/UI/Settings/Panels/BentoAndTilingSettingsPanels.swift`
- [ ] T016 [P] [US3] Add all EN & `zh-Hans` localization keys (`contracts/preset-multi-mode-contract.md` §4) identically to `Resources/Localizations/en.lproj/Localizable.strings` and `Resources/Localizations/zh-Hans.lproj/Localizable.strings`

---

## Phase 6: Polish, Full Verification, Real Product Check, Independent Review & User Acceptance

- [ ] T017 Verify GREEN inside `wt-002` across `PresetTileTreeBuilder`, `PresetMultiMode`, `BentoPresetAndSolverTests`, `M4AGlassOnboardingSettingsTests`, `Tier5AdversarialSweepE2ETests`, `Phase16TabStackCustomizationE2ETests`, `Phase2M4UIGlassL10nE2ETests`, and strict `swift build --build-tests -Xswiftc -warnings-as-errors`
- [ ] T018 Complete independent review in `wt-002` by fresh `Reviewer-002` agent (including dry-run merge compatibility check with `001`), resolve every P0–P3 finding; then after Agent 1 standalone acceptance, integrate `002` onto main checkout, run full serial `OpenStageTests` & `OpenStageE2ETests`, deploy signed `/Applications/OpenStage.app`, capture `~/.local/bin/gate test --repo . -- swift test --no-parallel --filter "^OpenStageTests\."` receipt, run final live verification & independent check, and obtain separate User Acceptance #2 before closing Agent 2

---

## Production Task Contract *(mandatory)*

For every behavior-changing task above:
1. **Baseline** — Preserve all 39 Dec 16 files in `.harness/workspace-baseline.txt`.
2. **RED** — Write & observe failing test before production code.
3. **GREEN** — Minimal clean implementation passing focused tests.
4. **REGRESSION** — Full `swift build --build-tests -Xswiftc -warnings-as-errors` + serial `OpenStageTests` & `OpenStageE2ETests` (including unmodified legacy tests).
5. **REAL RUNTIME** — Signed `/Applications/OpenStage.app` live multi-mode preset placement in `macOS Native` & `TileGrid`, divider drag, post-snap free drag, `Undo Layout`, dark/light EN/`zh-Hans` Settings check.
6. **FINAL EVIDENCE** — GateHarness receipt, `codesign -dvvv`, exact exit codes & counts after last edit.
7. **DRIFT** — `.harness/changed-files.txt` matches working tree with zero post-receipt edits.
8. **REVIEW** — Fresh `Reviewer-002` audits & reruns verification gates; all P0–P3 findings resolved.
9. **ACCEPTANCE** — User explicitly accepts Agent 2 independently from Agent 1 before closing Agent 2.

## Final Delivery Gate

- [ ] All specification acceptance scenarios map to tests or real user actions.
- [ ] Normal, boundary, failure and recovery behavior have been checked.
- [ ] The project's standard build, lint, typecheck and test commands pass on the final state.
- [ ] Real product behavior and actual external state have been observed.
- [ ] Generated sources, dependencies, data safety and rollback requirements are satisfied.
- [ ] No post-test source drift or unreported unrelated modification exists.
- [ ] Independent review has rerun the gates and all findings are resolved.
- [ ] The implementation agent remains open until its separate user acceptance.
