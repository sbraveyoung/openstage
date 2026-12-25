# Interface & UI Contracts: Multi-Mode Layout Preset Application (`002-preset-multi-mode`)

**Date**: 2026-12-17 | **Spec**: [spec.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/002-preset-multi-mode/spec.md)

## 1. Settings UI Contract (`BentoBoxSettingsPanel` in `Settings → Core → TileGrid`)

1. **Global Preset Application Mode Control** inside `Section("Layout Presets")` (above preset cards):
   - Uses `LabeledContent` + `Picker("", selection: ...)` with `.labelsHidden()` (`AGENTS.md` §6.1.2 aligned single-row layout, zero stacked/wrapped vertical labels):
     - **Follow Active Stage Mode** (`followStage`)
     - **macOS Native** (`native`)
     - **TileGrid** (`bentoBox`)
     - **TabStack** (`tabbedLayout`)
   - Compact explanatory caption below or footer using `ObsidianTheme` secondary text explaining one-shot native placement vs. tab-less tiling vs. tabbed panes.
2. **Per-Preset Card Enhancements** (inside `GlassCard`, zero nested `NSGlassEffectView`):
   - Small compact mode `Picker` (`Follow Global` / `macOS Native` / `TileGrid` / `TabStack`) bound to `viewModel.setBentoPresetPreferredMode(_:presetID:)` (using `.labelsHidden()`).
   - **Apply to Active Stage** primary action (`Button` + inline `Menu` / split menu items **"Apply Now"** + **"Apply as macOS Native"**, **"Apply as TileGrid"**, **"Apply as TabStack"**) so the user can either use the resolved default mode in 1 click or explicitly pick a target mode per invocation without mutating preferences.

## 2. Menu Bar, SnapWheel & Global Hotkey Contracts

- **Menu Bar (`MenuBarManager`)**:
  - Preset items keep existing 1-click trigger (`onSelectBentoPreset?(presetID)`), now routing through `handlePresetSelectPreset(presetID, targetMode: nil)` which respects `preset.preferredMode ?? globalPresetApplyTargetMode`.
  - Optionally exposes current resolved target hint or mode tag when hovering/sub-item displays, without breaking existing `bentoPresetsProvider` tests.
- **SnapWheel (`SettingsWiring.swift` / `DragDropCoordinator`)**:
  - `SnapWheelActionTarget.bentoPreset(presetID:label:)` routes cleanly through `handlePresetSelectPreset(presetID, onMonitor: ..., targetMode: nil)` so selecting a preset while a monitor is in `TileGrid` or `macOS Native` honors `Follow Active Stage Mode` / `preferredMode`.
- **Global Preset Hotkeys (`HotkeyRouter`)**:
  - Triggering a per-preset hotkey invokes `handlePresetSelectPreset(presetID, targetMode: nil)` identically.

## 3. `SettingsViewModel` & Callback Contracts (`SettingsModels.swift` / `SettingsViewModel.swift`)

- `SettingsCallbacks`:
  - Existing `onAssignBentoPresetRequested: ((UUID) -> Void)?` remains source-compatible for all existing call sites & tests.
  - Add optional `onAssignBentoPresetWithModeRequested: ((UUID, DefaultWindowMode?) -> Void)?` (when `nil`, `assignBentoPresetToActiveStage(_:targetMode:)` falls back cleanly to `onAssignBentoPresetRequested` for `nil` mode or direct `tabbedPresetStore` + `stageManager` update in isolated view-model unit tests).
- New `SettingsViewModel` methods:
  - `setPresetApplyTargetMode(_ mode: PresetApplyTargetMode)`
  - `setBentoPresetPreferredMode(_ mode: DefaultWindowMode?, presetID: UUID)`
  - `assignBentoPresetToActiveStage(_ presetID: UUID, targetMode: DefaultWindowMode? = nil)`

## 4. Bilingual Localization Keys (`en.lproj` & `zh-Hans.lproj`)

Every key MUST exist identically in both `Resources/Localizations/en.lproj/Localizable.strings` and `Resources/Localizations/zh-Hans.lproj/Localizable.strings`:
- `settings.bento_box.apply_target_mode`
- `settings.bento_box.apply_target_mode_hint`
- `settings.bento_box.target_mode.follow_stage`
- `settings.bento_box.target_mode.native`
- `settings.bento_box.target_mode.bento_box`
- `settings.bento_box.target_mode.tabstack`
- `settings.bento_box.preset_preferred_mode`
- `settings.bento_box.preset_preferred_mode.follow_global`
- `settings.bento_box.apply_as_menu`
- `settings.bento_box.apply_as_native`
- `settings.bento_box.apply_as_tilegrid`
- `settings.bento_box.apply_as_tabstack`
