# Quickstart & Validation Guide: Zero-Flash Multi-Window Management

**Feature**: `003-same-app-multiwindow-zero-flash`
**Date**: 2026-12-19
**Plan**: [plan.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/003-same-app-multiwindow-zero-flash/plan.md)

Every command below is safe to copy verbatim (`<= 68` chars/line).

---

## 1. Strict Compile & Static Check

```bash
swift build --build-tests \
  -Xswiftc -warnings-as-errors
```

Expected: exit code `0`, zero warnings.

---

## 2. Targeted Feature `003` & Regression Tests (Serial)

```bash
swift test --skip-build --no-parallel \
  --filter "ZeroFlashMultiWindow"

swift test --skip-build --no-parallel \
  --filter "TabStackMissionControlIsolationTests"

swift test --skip-build --no-parallel \
  --filter "WeChatAttachedSubwindowAdaptiveLayoutTests"

swift test --skip-build --no-parallel \
  --filter "ManualPopupPlacementE2ETests"
```

Expected: `0` failures across all four targeted runs.

---

## 3. Full Serial E2E & GateHarness Unit Receipt

```bash
swift test --skip-build --no-parallel \
  --filter "^OpenStageE2ETests\."

~/.local/bin/gate test \
  --repo "$PWD" \
  -- swift test --skip-build --no-parallel \
  --filter "^OpenStageTests\."
```

Expected: all E2E and unit tests pass; `.harness/test-receipt.json`
is refreshed with zero tree drift.

---

## 4. Build, Sign, Install & Launch `/Applications/OpenStage.app`

```bash
./scripts/build_app.sh
codesign -dvvv --requirements - build/OpenStage.app
osascript -e 'tell application "OpenStage" to quit'
ditto build/OpenStage.app /Applications/OpenStage.app
codesign -dvvv --requirements - /Applications/OpenStage.app
open /Applications/OpenStage.app
```

Expected: Developer ID `UK7MME38H9` intact (not Ad-hoc) on both
`build/OpenStage.app` and `/Applications/OpenStage.app`.

---

## 5. Live Desktop Verification Checklist

1. **Same-Stage zero-flash tabs (`FR-001`, `FR-002`, `SC-001`)**:
   Switch repeatedly across 3 Preview PDFs in Stage `投资` and
   2 Finder windows in Stage `工作`. Confirm `0` Dock Genie
   animations, `0` minimized Dock tiles, no wallpaper flash, and
   instant keyboard focus.
2. **Focus bounce & CJK IME (`FR-004`)**:
   Select an inactive parked sibling via the app's `Window` menu
   or `` Cmd+` ``. Confirm it snaps back to the pane frame and
   Chinese IME candidates render inside the pane (not screen edge).
3. **WeChat secondary floating windows (`FR-007`–`FR-009`)**:
   In Stage `个人`, open an article, `墨问`, mini-program, or image
   viewer from WeChat. Confirm natural floating size above the main
   window across passive refreshes; then manually drag one onto the
   pane tab bar and confirm docking + zero-flash switching.
4. **Stage departure pre-park & cross-Stage PDF (`FR-005`, `FR-011`)**:
   Leave Preview PDFs in Stage `投资`, switch to Stage `工作`, and
   double-click a new PDF from Finder. Confirm `0` flash frames of
   `投资` PDFs center-screen; switch back to `投资` and confirm
   all 3 PDFs restore within `<= 1pt`. Repeat with macOS
   *Prefer tabs = Always*.
5. **Cascade spawn rescue (`FR-006`)**:
   Spawn a child window from a parked parent; verify it centers at
   natural size on the active display.
6. **Clean quit safety (`FR-012`, `SC-005`)**:
   Quit OpenStage while parked tabs and inactive Stages exist. Inspect
   WindowServer frames via `/usr/bin/log` or probe script and confirm
   `0` windows remain at `(maxX - 2, maxY - 2)`.
