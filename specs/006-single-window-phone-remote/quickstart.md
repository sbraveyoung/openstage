# Quickstart & Validation Guide: Single-Window Live Phone Remote Control (Feature 006)

**Date**: 2026-12-22 | **Spec**: [spec.md](spec.md) | **Plan**: [plan.md](plan.md) | **Contracts**: [contracts/feature-006-contracts.md](contracts/feature-006-contracts.md)

## Prerequisites

- macOS 14.0+ with Developer ID signed `/Applications/OpenStage.app` (`UK7MME38H9`).
- macOS **Screen Recording** permission granted (required for live single-window view) and **Accessibility** permission granted (required for touch/key control; missing AX degrades cleanly to view-only).
- Tailscale active on both Mac and iPhone, with `devgate` LaunchAgents running.
- iPhone Safari (iOS 16.4+ recommended for hardware `WebCodecs` H.264; older browsers automatically use JPEG fallback).

## Automated Verification Commands

```bash
plutil -lint \
  Resources/Localizations/en.lproj/Localizable.strings \
  Resources/Localizations/zh-Hans.lproj/Localizable.strings

swift build --build-tests -Xswiftc -warnings-as-errors

swift test --skip-build --no-parallel \
  --filter "SingleWindowRemote|Feature006"

~/.local/bin/gate test \
  --repo /Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage \
  -- swift test --skip-build --no-parallel --filter "^OpenStageTests\."

./scripts/build_app.sh
codesign -dvvv --requirements - build/OpenStage.app

swift test --skip-build --no-parallel \
  --filter "^OpenStageE2ETests\."
```

## Real Product Acceptance Walkthrough (Wave A & Wave B)

1. **Default-Off Check (Wave A)**: Fresh launch confirms single-window phone remote is **Disabled**, no port is bound, and MenuBar shows zero active remote badge.
2. **Enable & Pair on iPhone (Wave A)**:
   - Open OpenStage Settings → enable **Single-Window Phone Remote**.
   - Note the 6-digit pairing PIN and copy the private Tailnet URL (`https://<tailnet-host>/svc/winremote/`).
   - Open on iPhone Safari, enter PIN → confirm window picker lists eligible open Mac windows (excluding curfew/emergency-pass UI).
   - Tap a single window (e.g., TextEdit or Notes) → confirm first live frame `< 3s`, showing ONLY that window (no desktop/menu bar).
   - Confirm Mac MenuBar displays active live indicator.
3. **Kill Switch & Sleep Curfew Interlock (Wave A)**:
   - Click **Disconnect & Revoke** on Mac → confirm iPhone disconnects `< 1s` and requires re-pairing.
   - Re-pair, start a live stream, activate a formal Sleep Strict Curfew test → confirm stream terminates immediately (`4403`), `/api/windows` returns `403`, and iPhone displays read-only Locked countdown with zero unlock controls.
   - Close iPhone tab while streaming → confirm Mac capture stops (`0%` idle capture).
4. **Touch, Scroll, Zoom & CJK Input (Wave B)**:
   - Tap, double-tap, long-press (context menu), drag, scroll, pinch-zoom into a corner, and rotate portrait ↔ landscape; verify clicks land within `4pt`.
   - Move and resize the target Mac window mid-session; verify mapping tracks the new bounds.
   - Submit a Chinese sentence (e.g., `测试中文输入是否完整上屏`) via mobile text bar → verify intact insertion and Mac clipboard unchanged afterward.
   - Tap utility keys (`Esc`, `Return`, `Tab`, arrows, Copy/Paste/Undo) and switch windows via the top quick switcher bar.
5. **Degradation & Recovery**:
   - Trigger Safe Recovery on Mac → confirm remote disables, credentials revoke, and route unregisters cleanly.
