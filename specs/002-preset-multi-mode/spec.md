# Feature Specification: Multi-Mode Layout Preset Application (macOS Native, TileGrid, and TabStack)

**Feature Branch**: `main (spec + plan pre-approval phase; no implementation branch created)`

**Created**: 2026-12-17

**Status**: Approved (2026-12-17)

**Input**: User request on 2026-12-17: "预设的布局为啥默认是 tabstack 模式呢，macos 原生和分格布局可以吗？布局预设功能你也并行做，加快效率。" Enable layout presets (Dual Split 50/50, Focus + Sidebar 65/35, Grid Trio 1+2, Three Columns, Quad Grid, Centered Focus, custom presets, etc.) to apply in `macOS Native` and `TileGrid` modes in addition to `TabStack`, with user-configurable target mode behavior.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Apply Layout Presets in TileGrid Without Tab Bars (Priority: P1)

When a Stage is operating in `TileGrid` mode (or when the user chooses `TileGrid` as the target mode for applying a layout preset), applying any built-in or custom layout preset (such as 50/50, 65/35, 1+2, Three Columns, Quad Grid, or Centered Focus) arranges the Stage's eligible windows into a **tab-less split tree** mirroring the preset's split orientations, split proportions, pinned application affinities, and canvas bounds. Interactive resize dividers work immediately, and zero `TabStack` pane tab bars appear.

**Why this priority**: Previously, selecting any layout preset unconditionally forced the active Stage into `TabStack` (`tabbedLayout`), adding pane tab headers even when the user wanted clean tiled geometry in `TileGrid`.

**Independent Test**: Place 2 to 4 windows in an active Stage configured as `TileGrid`, set preset target behavior to follow the active Stage mode (or apply explicitly as `TileGrid`), trigger multiple built-in and custom presets, and verify window frames match the preset's split geometry, the Stage remains in `TileGrid`, interactive dividers function, and zero tab-bar overlays appear.

**Acceptance Scenarios**:

1. **Given** an active Stage in `TileGrid` mode with 3 eligible windows and preset application set to follow active Stage mode (or explicit `TileGrid`), **When** the user applies "Grid Trio (1+2)", **Then** the windows tile into a 60% primary pane on the left and two stacked 50/50 panes on the right, Stage mode stays `TileGrid`, and zero pane tab bars are shown.
2. **Given** a preset has pinned application preferences across specific panes (for example, editor in primary pane, terminal in secondary pane), **When** applied in `TileGrid` mode with those apps open, **Then** matching windows are routed to their corresponding preset leaf positions first before remaining windows fill remaining slots.
3. **Given** the user clicks Undo Layout after applying a preset in `TileGrid`, **When** undo completes, **Then** the previous Stage mode, previous split tree / frames, and previous preset assignment restore cleanly.

---

### User Story 2 - Apply Layout Presets in macOS Native as One-Shot Placement (Priority: P1)

When a Stage is operating in `macOS Native` mode (or when the user chooses `macOS Native` as the preset target mode), applying any layout preset performs a **one-shot geometry placement**: frontmost eligible Stage windows (matching pinned app affinities first, then front-to-back window order) are positioned and sized cleanly into the preset's pane rectangles within the safe display area (or partial canvas bounds such as Centered Focus). Afterward, the Stage remains in `macOS Native` mode with zero tab bars and zero continuous tiling lock-in, allowing users to freely drag, overlap, or float windows normally.

**Why this priority**: Users working primarily in `macOS Native` often want fast structured multi-window arrangements (e.g., side-by-side 65/35 or centered focus) without surrendering native window freedom to continuous auto-tiling or tabbed stacks.

**Independent Test**: Keep an active Stage in `macOS Native` mode with 3 open windows, apply "Focus + Sidebar (65/35)" or "Centered Focus" as `macOS Native`, verify the target windows snap to the exact preset rectangles, Stage mode remains `macOS Native`, subsequently dragging a window stays at its manually dragged frame instead of snapping back, and Undo Layout restores the original native frames.

**Acceptance Scenarios**:

1. **Given** an active Stage in `macOS Native` mode with 2 windows and preset target behavior set to follow active Stage mode (or explicit `macOS Native`), **When** the user applies "Dual Split (50/50)", **Then** the two windows are resized and positioned cleanly side by side at 50/50 proportions, zero tab-bar or resize-divider overlays are created, and Stage mode remains `macOS Native`.
2. **Given** a Stage has 4 windows when applying a 2-pane preset in `macOS Native` mode, **When** placement finishes, **Then** the top 2 eligible/matching windows occupy the two preset panes while extra windows stay untouched in native mode rather than being hidden behind pane tabs.
3. **Given** a user applies a partial-canvas preset (such as "Centered Focus") in `macOS Native` mode, **When** frames are applied, **Then** the frontmost eligible window centers cleanly inside the normalized canvas bounds and Undo Layout restores its pre-preset native frame.

---

### User Story 3 - User-Selectable Preset Target Mode and Explicit Mode Chooser (Priority: P2)

Users have clear, flexible control over which Stage window mode a layout preset uses across three complementary levels, with 100% English and Simplified Chinese localization parity and backup portability:
1. **Global Preset Application Mode setting** in `Settings → Core → TileGrid → Layout Presets`: choose among **Follow Active Stage Mode**, **Always Switch to macOS Native**, **Always Switch to TileGrid**, or **Always Switch to TabStack**.
2. **Per-preset Preferred Mode override**: choose **Follow Global Setting**, **macOS Native**, **TileGrid**, or **TabStack** per preset card.
3. **Direct "Apply to Active Stage as…" target choice** on preset actions in Settings (and mode-preserving preset selection from Menu Bar / SnapWheel when configured).

**Why this priority**: Some workflows rely on presets automatically entering `TabStack` (including existing user muscle memory and backward compatibility), whereas other users prefer presets to enhance their current `macOS Native` or `TileGrid` workspace without forcibly switching modes.

**Independent Test**: Toggle the global Preset Application Mode setting across all four options, assign a per-preset preferred mode override on a custom preset, invoke "Apply to Active Stage", restart OpenStage, and export/import Settings Backup to confirm full persistence and expected target Stage mode behavior.

**Acceptance Scenarios**:

1. **Given** global Preset Application Mode is set to "Follow Active Stage Mode" and a preset has no per-preset override, **When** applying the preset while Stage 1 is `macOS Native`, Stage 2 is `TileGrid`, and Stage 3 is `TabStack`, **Then** Stage 1 executes one-shot native placement, Stage 2 generates a tab-less `TileGrid` split tree, and Stage 3 updates `TabStack` panes.
2. **Given** a user has an older saved configuration without the new preset target mode field, **When** OpenStage loads or imports that legacy configuration, **Then** existing default fallback behavior (`TabStack`) remains intact unless changed by the user, preventing unexpected behavior regressions for unmigrated setups.
3. **Given** a preset has a per-preset override set to `TileGrid` while global mode is `Follow Active Stage Mode`, **When** triggered via preset shortcut, Menu Bar, SnapWheel, or Settings "Apply" button on a `macOS Native` Stage, **Then** that preset honors its `TileGrid` override cleanly; conversely, picking an explicit mode from "Apply as…" overrides both for that single invocation.
4. **Given** Display Language is switched between English and Simplified Chinese (`zh-Hans`), **When** viewing Settings → TileGrid, preset cards, Menu Bar, and SnapWheel, **Then** all new mode choices, badges, and actions appear accurately translated with no clipped labels or vertical wrapping.

---

### Edge Cases

- **Fewer open windows than preset panes (`windows < panes`)**:
  - In `TileGrid`: empty leaf slots collapse cleanly so occupied windows expand proportionally across the preset structure without leaving dead blank holes or crashy zero-rect splits.
  - In `macOS Native`: available eligible windows fill the highest-priority / leftmost panes first, leaving unused panes harmlessly unoccupied without hiding or disrupting unrelated stages.
- **More open windows than preset panes (`windows > panes`)**:
  - In `TileGrid`: surplus eligible windows split cleanly into sub-splits of existing leaves (respecting user `keepFloating` placement preference if set to leave new windows floating), never hidden into hidden tab stacks.
  - In `macOS Native`: only up to the preset's pane capacity of frontmost/pinned windows are positioned cleanly; remaining native windows retain their existing frames and z-order.
- **Empty Stage (`0` eligible windows)**: Applying a preset in `macOS Native` or `TileGrid` updates Stage assignment/mode cleanly with zero errors, zero empty placeholder popups in `macOS Native`, and clean recovery once the next window arrives.
- **Multi-monitor & display-mode overrides**: If the focused display has a per-display window mode override (e.g., primary monitor in `TileGrid`, secondary monitor in `TabStack`), "Follow Active Stage Mode" respects the active target display's resolved window mode rather than blindly overwriting it.
- **Locked built-in preset geometry**: Applying a preset in `TileGrid` or `macOS Native` with fewer/more windows MUST NOT mutate the underlying saved `BentoPreset` definition in `tabbed-presets.json`.
- **Divider resize vs. TabStack pane resize**: Resizing a split divider in `TileGrid` after applying a preset updates the live `TileGrid` split tree cleanly without triggering TabStack tab overlays.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST support applying any built-in or custom layout preset in three target modes: **macOS Native** (one-shot frame placement), **TileGrid** (tab-less binary split tree tiling), and **TabStack** (multi-tabbed preset panes).
- **FR-002**: Applying a preset targeting **TileGrid** MUST preserve split orientations, split proportions, pinned application affinities, and normalized canvas bounds from the preset definition while constructing an interactive tab-less tiling tree and keeping/setting the target Stage mode to `TileGrid` with zero `TabStack` pane tab overlays.
- **FR-003**: Applying a preset targeting **macOS Native** MUST perform a one-shot frame placement of eligible windows (matching pinned application bundle affinities first, then front-to-back window order) into the preset's solved frames within the display safe area, leaving Stage mode as `macOS Native` with zero persistent tiling lock-in or pane overlays.
- **FR-004**: Applying a preset across **TileGrid** and **macOS Native** MUST handle window counts below, equal to, and above the preset's pane count deterministically without mutating saved preset definitions or dropping/hiding surplus windows.
- **FR-005**: System MUST support full Undo Layout restoration across preset application in `macOS Native`, `TileGrid`, and `TabStack`, restoring pre-application Stage mode, window frames, split trees/pane states, and preset assignments.
- **FR-006**: Settings (`Core → TileGrid → Layout Presets`) MUST expose a persistent global **Preset Application Mode** control supporting: Follow Active Stage Mode, macOS Native, TileGrid, and TabStack, with backward-compatible default fallback for legacy configurations.
- **FR-007**: Each preset definition MUST support an optional per-preset preferred application mode (`Follow Global`, `macOS Native`, `TileGrid`, or `TabStack`) selectable in Settings, alongside an explicit per-invocation mode choice menu on Settings preset cards.
- **FR-008**: Preset selection entry points (Settings panel, Menu Bar presets submenu, SnapWheel preset sectors, and global preset hotkeys) MUST resolve target mode deterministically using precedence: explicit per-action override > per-preset preferred mode > global Preset Application Mode (resolved against the target Stage/display mode when set to Follow Active Stage).
- **FR-009**: Global preset mode preference and per-preset preferred mode overrides MUST persist across app restarts and round-trip cleanly through Settings Backup export, import, and factory reset workflows with 100% English and Simplified Chinese (`zh-Hans`) localization parity and single-layer glass UI compliance.

### Key Entities *(include if feature involves data)*

- **PresetApplyTargetMode**: Persistent global preference controlling which window mode applies when activating a layout preset (`followStage`, `native`, `bentoBox`, `tabbedLayout`), with legacy-compatible default behavior when unset.
- **BentoPresetPreferredMode (`DefaultWindowMode?`)**: Optional per-preset target mode override stored alongside preset geometry (`nil` means follow global `PresetApplyTargetMode`).
- **PresetNativePlacementPlan**: Computed one-shot `[WindowID: Frame]` assignment produced for `macOS Native` mode from preset bounds, pinned app affinities, and frontmost window order.
- **PresetTileTreeSynthesis**: Conversion of a layout preset's binary tree structure, ratios, canvas bounds, and pinned app matching into a live tab-less tiling tree when targeting `TileGrid` (`bentoBox`).

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Users can apply any built-in or custom preset onto a `macOS Native` or `TileGrid` Stage in 1 action without forcibly switching into `TabStack` (0 unexpected mode switches when `Follow Active Stage` or target mode is selected).
- **SC-002**: 100% of tested window-count combinations (`0`, `1`, `< panes`, `== panes`, `> panes`) and pinned-app matches compute valid within-safe-area window frames and interactive trees deterministically without overlapping or dropping windows, and Undo Layout restores pre-preset state with `<= 1pt` geometric fidelity.
- **SC-003**: 100% of existing automated test scenarios expecting legacy default behavior continue passing unchanged alongside all newly added multi-mode preset unit and end-to-end tests.
- **SC-004**: Preset target mode settings and per-preset overrides preserve 100% state fidelity across application restarts and Settings Backup export/import/reset round-trips.
- **SC-005**: 100% of new Settings and Menu UI labels pass English and Simplified Chinese (`zh-Hans`) localization parity checks and render without vertical label wrapping, horizontal clipping, or contrast regressions in dark and light appearances.

## Assumptions

- Users migrating from older versions of OpenStage whose configs predate `PresetApplyTargetMode` expect no silent breakage of existing preset behavior unless they choose `Follow Active Stage Mode`, `macOS Native`, or `TileGrid` (note: once available in Settings UI, new users can switch the global option in 1 click).
- For presets in `TileGrid` whose `canvasBounds` are narrower than full screen (e.g., Centered Focus `0.76 x 0.86` or Left Two-Thirds `0.66 x 1.0`), tiling within those normalized canvas bounds respects the preset's intentional viewport framing until the user triggers a different preset or resets bounds.
- One-shot `macOS Native` preset placement records undo history (`pushUndoSnapshot`) so `Cmd+Option+Z` / Undo Layout reverts cleanly without locking windows into subsequent retiles.

## Production Acceptance *(mandatory)*

### Scope Boundaries

- **Non-goals**:
  - Does not alter `TabStack` multi-tab dragging, tab-bar visual styling, or Mission Control TabStack overview behavior beyond keeping existing `TabStack` preset application working identically.
  - Does not rewrite AI Staging (`AIStagingManager`) NL instruction prompting or create new built-in geometric presets.
  - Does not touch any GitHub Release update-checking logic (handled separately in Feature `001-release-update-reminder`).
- **Existing baseline**:
  - Repository `HEAD`: `52f52cbe1da08e5b3511597fa0da25f13ef96646`, branch `main`.
  - Current behavior in `SettingsWiring.swift` (`onAssignBentoPresetRequested`) and `DragDropCoordinator.swift` (`handlePresetSelectPreset`) unconditionally switches non-tabbed Stages to `.tabbedLayout`.
  - Preserved concurrent dirty baseline from Dec 16 (37 modified tracked files + 2 untracked files listed in `.harness/workspace-baseline.txt`).
- **Read-only boundaries**:
  - All 39 pre-existing Dec 16 files remain preserved untouched except carefully scoped additive integration in shared `SettingsWiring.swift` (and `LayoutOrchestrator.swift` / `AppContainer.swift` if needed) without altering or reverting existing Stage continuity/isolation fixes.
  - Existing user `tabbed-presets.json` and `OpenStage-Backup.json` schemas MUST decode backward-compatibly without migration errors.

### Real User And System Verification

- **Primary journey**: Build and install signed `/Applications/OpenStage.app`; set **Preset Application Mode** to **Follow Active Stage Mode** in `Settings → Core → TileGrid`; apply a preset on a live `macOS Native` Stage (verify Safari/Finder/Terminal windows snap cleanly to 50/50 or 65/35 with zero tab bars and remain freely draggable afterward); switch Stage to `TileGrid` and apply Grid Trio (1+2) (verify tab-less tiling with live split divider drag and zero pane tab bars); trigger Undo Layout on both Stages.
- **Boundary journey**: Test `windows < panes`, `windows == panes`, `windows > panes` (`keepFloating` vs. auto-split), empty Stage (`0` windows), partial-canvas preset (`Centered Focus`), per-preset override (`TileGrid`) overriding global setting (`macOS Native`), and Settings Backup export/import/reset.
- **Failure and recovery**: Verify invalid/deleted preset ID returns explicit localized error without corrupting Stage mode; verify loading a legacy `tabbed-presets.json` and legacy `OpenStage-Backup.json` lacking new fields works with zero crash or data loss; verify switching language between English and `zh-Hans` updates Settings controls cleanly.
- **Affected real artifact**: Signed `/Applications/OpenStage.app`, live desktop windows positioned via Accessibility API, `BSPResizeOverlay` dividers (in `TileGrid`), `PresetPaneTabOverlay` dismissal (in `macOS Native` / `TileGrid`), `tabbed-presets.json`, `Settings → Core → TileGrid` UI, Menu Bar `Layout Presets` submenu, and SnapWheel mode sectors.

### Non-Functional Acceptance

- **Reliability and data safety**: Applying presets in `macOS Native` or `TileGrid` MUST never mutate the stored `BentoPreset` tree structure in `TabbedLayoutPresetStore`, and Stage mode/window membership remains durable across retile and workspace persistence.
- **Security and privacy**: Pure local layout calculation and persistence; zero network traffic or privilege elevation.
- **Usability and accessibility**: New `Picker` controls in `BentoBoxSettingsPanel` MUST use `.labelsHidden()` aligned inside `LabeledContent` matching `AGENTS.md` §6.1.2 (zero vertical wrapping or stacked labels), maintain >= 4.5:1 text contrast in dark & light modes inside `GlassCard`, and preserve CJK IME / focus sanity.
- **Performance and cost**: Tree conversion (`BentoPresetNode -> TileTreeRoot`) and native one-shot frame calculation execute synchronously in `< 5ms` on the main actor without extra AX polling bursts or infinite retile oscillation.

### Release Evidence And Recovery

- **Standard verification command**: `swift build --build-tests -Xswiftc -warnings-as-errors`, `swift test --no-parallel --filter "^OpenStageTests\."`, `swift test --no-parallel --filter "^OpenStageE2ETests\."`, `./scripts/build_app.sh`, `codesign -dvvv --requirements - build/OpenStage.app`, and `~/.local/bin/gate test --repo . -- swift test --no-parallel --filter "^OpenStageTests\."`.
- **Real-runtime evidence**: Real `/Applications/OpenStage.app` verification logs / observations confirming native one-shot snap, tab-less `TileGrid` preset tiling + divider drag, undo restoration, Developer ID signature (`UK7MME38H9`), and Settings UI rendering in dark & light modes across EN/`zh-Hans`.
- **Rollout and rollback**: Users can immediately restore historical behavior by keeping or switching **Preset Application Mode** to `TabStack`; code rollback touches only additive multi-mode preset builder, preference keys, and wiring with zero breaking file schema changes.
- **Independent review**: A fresh review agent (distinct from both `001` and `002` implementers) inspects the integrated codebase, runs strict build + full serial unit/E2E test suites + live `/Applications/OpenStage.app` checks, and issues a written verdict before separate user acceptance of this feature.

### Requirement Traceability

| Requirement | Acceptance test | Real evidence | Owner |
|---|---|---|---|
| FR-001 | Unit & E2E tests applying presets across `.native`, `.bentoBox`, `.tabbedLayout` | Serial `OpenStageTests` & `OpenStageE2ETests` receipts | OpenStage Maintainer / Implementer |
| FR-002 | `PresetTileTreeBuilder` & `LayoutOrchestrator` `TileGrid` E2E tests (zero tab overlays) | Live desktop `TileGrid` preset placement + divider drag observation | OpenStage Maintainer / Implementer |
| FR-003 | `macOS Native` one-shot frame placement & post-apply drag-stays-free tests | Live desktop `macOS Native` preset snap + free window move observation | OpenStage Maintainer / Implementer |
| FR-004 | Boundary tests for `0`, `< panes`, `== panes`, `> panes` + pinned bundle routing | Passing boundary test cases + saved preset immutability check | OpenStage Maintainer / Implementer |
| FR-005 | `undoLayout` unit & E2E tests restoring frames, mode, trees & preset assignment | Serial test receipt for native + TileGrid preset undo | OpenStage Maintainer / Implementer |
| FR-006 | SettingsViewModel & legacy backup compatibility tests for global target mode | Live `Settings → TileGrid` picker UI screenshot/state & test pass | OpenStage Maintainer / Implementer |
| FR-007 | Per-preset `preferredMode` & explicit "Apply as…" menu tests & UI inspection | `tabbed-presets.json` legacy decode test + UI action verification | OpenStage Maintainer / Implementer |
| FR-008 | Precedence tests across Settings, MenuBar, SnapWheel, and global hotkeys | E2E hotkey/MenuBar/SnapWheel preset mode resolution test receipt | OpenStage Maintainer / Implementer |
| FR-009 | `SettingsBackup` round-trip tests & EN/zh-Hans L10n parity tests | Passing backup + L10n tests + light/dark UI contrast check | OpenStage Maintainer / Implementer |
