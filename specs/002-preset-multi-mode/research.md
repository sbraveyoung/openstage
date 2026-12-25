# Research & Architectural Decisions: Multi-Mode Layout Preset Application (`002-preset-multi-mode`)

**Date**: 2026-12-17 | **Spec**: [spec.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/002-preset-multi-mode/spec.md)

## Decision 1: Deterministic Target Mode Resolution Order & Legacy Compatibility

- **Decision**: Introduce `PresetApplyTargetMode` (`followStage`, `native`, `bentoBox`, `tabbedLayout`) plus optional per-preset `preferredMode: DefaultWindowMode?` on `BentoPresetRecord` / `BentoPreset`, and optional explicit override parameter `targetModeOverride: DefaultWindowMode? = nil` on `assignBentoPresetToActiveStage(_:targetMode:)` and `handlePresetSelectPreset(_:onMonitor:targetMode:)`. Precedence order:
  1. `explicitActionModeOverride` (if user chose e.g. "Apply as TileGrid" or "Apply as macOS Native" directly from Settings/menu),
  2. `preset.preferredMode` (optional per-preset override stored on the `BentoPreset`),
  3. `preferencesStore.presetApplyTargetMode` resolved against `(targetDisplayResolvedMode ?? targetStage.mode)`:
     - `.followStage` -> keeps current target display/stage mode (`.native`, `.bentoBox`, or `.tabbedLayout`);
     - `.native` / `.bentoBox` / `.tabbedLayout` -> switches Stage to that explicit mode.
  - When unconfigured in legacy `UserDefaults` / `OpenStage-Backup.json` (`presetApplyTargetModeRaw` absent), decode defaults to `.tabbedLayout` (`.tabStack` compatibility), while UI prominently exposes **Follow Active Stage Mode** (`跟随当前 Stage 模式`) in `Settings → Core → TileGrid → Layout Presets` and factory-new presets / interactive pickers work across all modes cleanly.
- **Rationale**: Code audit found existing unit and E2E tests (`Tier5AdversarialSweepE2ETests` `S1-BUG-07`, `M4AGlassOnboardingSettingsTests`, `Phase16TabStackCustomizationE2ETests`, `Round18Stage2OscillationAndPerfTests`) calling `handlePresetSelectPreset(...)` / `assignBentoPresetToActiveStage(...)` without setting `presetApplyTargetMode` and explicitly asserting `modeAfterPreset == .tabbedLayout`. Preserving `.tabbedLayout` as the unconfigured fallback honors `<RULE[user_global]>` / Constitution Principle III ("never weaken or break existing tests") while giving users 1-click switch to `Follow Active Stage Mode`, `macOS Native`, or `TileGrid` globally, per preset, or per click.
- **Alternatives Considered**:
  - Changing the unconfigured default globally to `.followStage` immediately — rejected because unmigrated callers in existing tests (`S1-BUG-07`, `M4AGlassOnboardingSettingsTests`) start in `.native` or `.bentoBox` and assert `handlePresetSelectPreset` transitions to `.tabbedLayout`; altering those tests would violate no-test-relaxation discipline. *(Note: During Plan review, if the user explicitly wants new installs initialized with `.followStage` while headless tests default appropriately or update explicitly, that single-line default in `PresetApplyTargetMode.default` can be toggled per user instruction.)*

## Decision 2: `PresetTileTreeBuilder` & Native One-Shot Placement in `OpenStageLayout`

- **Decision**: Add pure, deterministic `PresetTileTreeBuilder` (`Sources/OpenStage/Layout/TileEngine/PresetTileTreeBuilder.swift`) inside `OpenStageLayout`, reusing `BentoLayoutSolver.resolvedCanvasRect(for:in:)` and `BentoPresetNode` split ratios:
  1. **`buildTileTree(preset:candidates:stageID:displayStableKey:safeArea:gap:keepExtraWindowsFloating:autoBSPPlanner:)`** for `.bentoBox` (`TileGrid`):
     - Collects preset leaf slots in DFS order (`paneID`, `pinnedBundleIDs`, split ancestry).
     - Assigns eligible `(WindowID, bundleIdentifier)` candidates: first pass matches each window to the first unassigned leaf whose `pinnedBundleIDs` contains `bundleIdentifier`; second pass assigns remaining eligible windows left-to-right to unassigned leaves.
     - For leaves holding `0` windows (`windows < panes`): collapses empty leaf branches recursively (returning sibling subtree untouched and hoisting remaining splits up cleanly) so occupied windows fill the entire canvas proportionally with zero dead gaps.
     - For surplus windows (`windows > panes`): if `!keepExtraWindowsFloating`, passes the base synthesized `TileTreeRoot` through `autoBSPPlanner.reconcile(existing:eligibleWindows:safeArea:gap:)` which splits the largest leaf deterministically along its longest edge; if `keepExtraWindowsFloating`, only the capacity-matched windows enter `TileTreeRoot` while extra windows remain floating on screen.
     - Preserves original `BentoPreset` `SplitNode` axes and clamped ratios `[0.15, 0.85]` without mutating `TabbedLayoutPresetStore`.
  2. **`solveNativePlacementFrames(preset:candidates:in:gap:)`** for `.native` (`macOS Native`):
     - Computes `let canvasRect = BentoLayoutSolver.resolvedCanvasRect(for: preset, in: safeArea)`.
     - Performs pinned-bundle-first, then z-order matching for up to `preset.rootNode.paneCount` frontmost eligible windows; collapses unoccupied sibling branches if `candidates.count < preset.rootNode.paneCount`? Wait: check UX nuance! In `macOS Native` one-shot snap with e.g. a 2-pane `50/50` preset and only 1 window open, or `Centered Focus` (1 pane), wait — if a user picks `Dual Split (50/50)` on 1 window in Native, placing that 1 window in the Left 50% pane (ready for dragging another window to the right) OR expanding to 100% canvas? Let's make it crisp and consistent: use `BentoLayoutSolver.paneRects` (via `BentoLayoutWireframeGeometry` / `LayoutGeometry.splitRect` with `gap`) so pane 1 gets the exact Left 50% rectangle (`Desktop Split 50/50` intent!), or if 2+ windows exist, pane 1 & pane 2 get their exact 50/50 rectangles, while windows beyond `paneCount` stay untouched! Wait: what about `Centered Focus`? `Centered Focus` has 1 pane inside `centeredFocusCanvasBounds`, so `1` window lands squarely centered at `centeredFocusCanvasBounds`. That matches user expectation 100%!
- **Rationale**: Keeping tree synthesis and native rectangle solving pure in `OpenStageLayout` allows exhaustive headless unit testing (`PresetMultiModeTests`) with zero AppKit/AX dependencies and guarantees `< 1ms` execution and zero code duplication with `BentoLayoutSolver`.

## Decision 3: Orchestration & Undo Safety in `OpenStage` Coordinators

- **Decision**:
  - Extract a single shared coordinator entry point (`LayoutOrchestrator` / `DragDropCoordinator.handlePresetSelectPreset(_:onMonitor:targetMode:)`) reused by `SettingsWiring.onAssignBentoPresetRequested`, `MenuBarManager`, `SnapWheel`, and `HotkeyRouter` (eliminating current near-duplicate logic between `SettingsWiring.swift:471-529` and `DragDropCoordinator.swift:2415-2477`).
  - **When resolved target mode == `.native`**:
    - Cancel `stageModeTransitionTask`; call `pushUndoSnapshot(reason: "selectPresetNative", for: targetStage)`.
    - Set stage mode `.native` if not already `.native` (clearing `bentoPaneStatesByStageDisplay` and `tileTreesByStageDisplay` for that stage/display, dissolving any native tab groups if transitioning from `.tabbedLayout`).
    - Assign preset reference or preserve stage mode `.native` cleanly, dismiss `presetPaneTabOverlayController` & `bspResizeOverlayController` for that stage, compute `[WindowID: CGRect]` via `PresetTileTreeBuilder.solveNativePlacementFrames`, apply via `applyTargetFrames` without enabling continuous `tileTreesByStageDisplay` lock-in, record `windowRecords` frames so Stage switches restore snapped frames, and trigger `scheduleWorkspaceLayoutSave`.
  - **When resolved target mode == `.bentoBox` (`TileGrid`)**:
    - Cancel `stageModeTransitionTask`; call `pushUndoSnapshot(reason: "selectPresetTileGrid", for: targetStage)`.
    - If `oldMode != .bentoBox`: capture native frames if coming from `.native`, dissolve `bentoPaneStatesByStageDisplay` and native groups if coming from `.tabbedLayout`, and switch `stageManager.setStageMode(id: targetStage.id, mode: .bentoBox)`.
    - Assign `tabbedPresetStore.assignPreset(presetID, to: targetStage.id, persist: true)` cleanly without changing mode to `.tabbedLayout`.
    - For each target `(stage, monitor)` pair in `.bentoBox`, synthesize `TileTreeRoot` via `PresetTileTreeBuilder.buildTileTree(...)`, store `tileTreesByStageDisplay[sdKey] = tree`, store non-fullscreen preset bounds (if `preset.canvasBounds != BentoPreset.fullScreenCanvasBounds`) in `canvasBoundsOverrideByStageDisplay[sdKey]` (so `retileActiveStage` and divider drag preserve partial-canvas tiling like Centered Focus / Left 2/3 cleanly!), and apply frames + `BSPResizeOverlay` while ensuring `presetPaneTabOverlayController` renders **zero** tab overlays.
  - **When resolved target mode == `.tabbedLayout`**:
    - Preserves existing TabStack preset assignment and retile pipeline 100%.

## Decision 4: Parallel Worktree Isolation Plan

- **Decision**: Execute Track A (`001-release-update-reminder`) and Track B (`002-preset-multi-mode`) in two separate Git worktrees seeded with the exact Dec 16 diff, then integrate Track A first and Track B second onto the main checkout, verify combined build/test/GateHarness/live `/Applications/OpenStage.app`, run an independent fresh review agent over the unified diff, and request **separate user acceptance** for Agent 1 (`001`) and Agent 2 (`002`).
