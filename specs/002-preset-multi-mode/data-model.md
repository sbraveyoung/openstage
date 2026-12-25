# Data Model: Multi-Mode Layout Preset Application (`002-preset-multi-mode`)

**Date**: 2026-12-17 | **Spec**: [spec.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/002-preset-multi-mode/spec.md)

## 1. Enums & Value Types

### `PresetApplyTargetMode` (`OpenStagePersistence`)
- `case followStage = "followStage"` — Preserves the target Stage/display's current `DefaultWindowMode` (`.native`, `.bentoBox`, or `.tabbedLayout`).
- `case native = "native"` — Applies preset via one-shot `macOS Native` placement and keeps/sets Stage mode `.native`.
- `case bentoBox = "bentoBox"` — Applies preset as a tab-less `TileGrid` BSP tree and keeps/sets Stage mode `.bentoBox`.
- `case tabbedLayout = "tabbedLayout"` — Applies preset in `TabStack` mode with pane tab bars.
- Resolution helper:
  ```swift
  public func resolvedMode(currentStageMode: DefaultWindowMode) -> DefaultWindowMode
  ```
- Legacy fallback when key is absent in existing `UserDefaults` / `OpenStage-Backup.json`: `.tabbedLayout`.

### `BentoPreset.preferredMode` & `BentoPresetRecord.preferredMode` (`OpenStagePersistence` / `OpenStageLayout`)
- Type: `DefaultWindowMode?` (optional, default `nil`).
- `nil` -> **Follow Global Setting** (`PresetApplyTargetMode`).
- Non-nil (`.native`, `.bentoBox`, `.tabbedLayout`) -> overrides global `PresetApplyTargetMode` whenever this specific preset is invoked via Settings button, Menu Bar, SnapWheel, or global hotkey (unless overridden by an explicit per-click target mode action).
- Decoded via `decodeIfPresent(DefaultWindowMode.self, forKey: .preferredMode)` and encoded conditionally (`preferredMode == nil` omitted to keep canonical built-in preset JSON concise and 100% compatible with older versions).

### `PresetTileTreeResult` (`OpenStageLayout` / `PresetTileTreeBuilder`)
- `tree: TileTreeRoot` — Synthesized tab-less BSP tree mapped onto `safeArea` / `resolvedCanvasRect` with original split axes & clamped ratios.
- `assignedWindowIDs: [WindowID]` — Eligible windows placed into preset leaves (pinned bundle matches first, then z-order).
- `overflowWindowIDs: [WindowID]` — Surplus windows either auto-tiled into sub-splits or kept floating depending on `keepExtraWindowsFloating`.
- `canvasRect: CGRect` — Resolved effective rectangle (`BentoLayoutSolver.resolvedCanvasRect(for: preset, in: safeArea)`).

### `PresetNativePlacementPlan` (`OpenStageLayout` / `PresetTileTreeBuilder`)
- `framesByWindowID: [WindowID: CGRect]` — Exact CG top-left frames for up to `preset.rootNode.paneCount` matched windows (matching `pinnedBundleIDs` first, then front-to-back window order).
- `canvasRect: CGRect` — Resolved effective rectangle within `safeArea`.

## 2. Persistence & Backup Schema Additions

### `SettingsPreferencesStore.ExtendedPreferencesRecord`
- `presetApplyTargetModeRaw: String` (default `PresetApplyTargetMode.tabbedLayout.rawValue` when key is absent in existing configs).

### `SettingsBackupDocument` (`Sources/OpenStage/Persistence/SettingsBackup.swift`)
- `public var presetApplyTargetModeRawValue: String?` (decoded via `decodeIfPresent`, exported from `preferencesStore.presetApplyTargetMode.rawValue`, reset cleanly on `resetAllSettings()`).
- Per-preset `preferredMode` automatically rides inside `SettingsBackupDocument.tabbedPresets: TabbedPresetStoreRecord?` with zero breaking schema version bump (`schemaVersion = 1`).

## 3. Target Mode Precedence & State Invariants

1. **Mode Resolution Formula**:
   - `resolved = explicitActionModeOverride ?? preset.preferredMode ?? preferencesStore.presetApplyTargetMode.resolvedMode(currentStageMode: displayResolvedMode ?? targetStage.mode)`
2. **State Separation by Mode**:
   - `resolved == .native`: Stage becomes `.native`, `tileTreesByStageDisplay[sdKey] = nil`, `bentoPaneStatesByStageDisplay[sdKey] = nil`, tab/divider overlays dismissed, one-shot `applyTargetFrames` writes `framesByWindowID`, saved preset remains unchanged.
   - `resolved == .bentoBox`: Stage becomes `.bentoBox`, `bentoPaneStatesByStageDisplay[sdKey] = nil`, `tileTreesByStageDisplay[sdKey]` initialized from `PresetTileTreeBuilder.buildTileTree(...)`, `canvasBoundsOverrideByStageDisplay[sdKey]` stores non-fullscreen `preset.canvasBounds` (if custom/centered/2-thirds), `BSPResizeOverlay` active, zero `PresetPaneTabOverlay` tabs shown.
   - `resolved == .tabbedLayout`: Stage becomes `.tabbedLayout`, `tileTreesByStageDisplay[sdKey] = nil`, standard `bentoPaneStatesByStageDisplay` + `PresetPaneTabOverlay` behavior preserved.
3. **Undo Restoration (`LayoutSnapshot` & `MultiDisplayUndoState`)**:
   - Snapshot captured **before** mutating mode, tree, pane states, or frames; `.undoLayout` restores prior `stageMode`, `tileTreesByStageDisplay`, `bentoPaneStatesByStageDisplay`, `canvasBoundsOverrideByStageDisplay`, `tabbedPresetStore` assignment, and prior window frames.
