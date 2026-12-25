# Validation Quickstart: Multi-Mode Layout Preset Application (`002-preset-multi-mode`)

**Date**: 2026-12-17 | **Plan**: [plan.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/002-preset-multi-mode/plan.md)

## 1. Automated Unit, E2E & Receipt Verification

1. Strict Swift 6 compilation (warnings as errors):
   ```bash
   swift build --build-tests -Xswiftc -warnings-as-errors
   ```
2. Focused feature tests (RED first, then GREEN):
   ```bash
   swift test --no-parallel \
     --filter "PresetMultiMode"
   ```
3. Legacy compatibility regression checks (must pass 100% unmodified):
   ```bash
   swift test --no-parallel \
     --filter "BentoPresetAndSolverTests|Tier5AdversarialSweepE2ETests"
   ```
4. Full serial unit & E2E suites plus GateHarness receipt:
   ```bash
   swift test --no-parallel --filter "^OpenStageTests\."
   swift test --no-parallel --filter "^OpenStageE2ETests\."
   ~/.local/bin/gate test --repo . -- \
     swift test --no-parallel --filter "^OpenStageTests\."
   ```

## 2. Live `/Applications/OpenStage.app` Verification

1. Build signed app (`./scripts/build_app.sh`), verify Developer ID signature (`UK7MME38H9`), install to `/Applications/OpenStage.app`, and launch.
2. Open **Settings → Core → TileGrid → Layout Presets**:
   - Confirm **Preset Application Mode** Picker aligns cleanly in a single row in EN and `zh-Hans` (zero wrapped labels) in light and dark appearances.
   - Switch it to **Follow Active Stage Mode**.
3. **macOS Native preset test**:
   - On a `macOS Native` Stage with 2+ windows (e.g. Finder + Safari/Terminal), click "Apply to Active Stage" on `Dual Split (50/50)` (and test `Centered Focus`).
   - Confirm windows snap accurately, Stage mode remains `macOS Native`, zero tab bars appear, dragging one window leaves it freely at its new frame, and `Undo Layout` restores original frames.
4. **TileGrid preset test**:
   - On a `TileGrid` Stage with 3 windows, apply `Grid Trio (1+2)` (and test explicit **"Apply as TileGrid"** from a `TabStack` Stage).
   - Confirm Stage mode becomes/stays `TileGrid`, windows tile cleanly into the 60% / (50%/50%) split tree with working interactive dividers and zero pane tab bars, and `Undo Layout` restores the previous mode and frames cleanly.
