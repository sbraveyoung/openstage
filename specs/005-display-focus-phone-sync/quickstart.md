# Quickstart Validation Guide: Feature `005-display-focus-phone-sync`

**Feature**: `005-display-focus-phone-sync` | **Date**: 2026-12-21 | **Spec**: [spec.md](spec.md) | **Contracts**: [contracts/feature-005-contracts.md](contracts/feature-005-contracts.md)

Run validation wave by wave after each wave's implementation and independent review.

---

## Prerequisites

- macOS 14.0+ (Apple Silicon recommended; tested with connected `DELL U2725QE` external display)
- Developer ID certificate `UK7MME38H9` installed for signed `.app` deployment
- Private Tailscale gateway `devgate` running (`127.0.0.1:18080` / `18081`) — do not stop or modify it
- GateHarness CLI at `~/.local/bin/gate`

---

## Wave 1 Validation — Phone Live Status & 3-Layer Lock-Screen Synergy

1. **Automated checks**:
   - `plutil -lint Resources/Localizations/en.lproj/Localizable.strings Resources/Localizations/zh-Hans.lproj/Localizable.strings`
   - `swift build --build-tests -Xswiftc -warnings-as-errors`
   - `swift test --skip-build --no-parallel --filter "PhoneStatus|LockSynergy|DailyRhythm|M4LocalizationAndUIPolishTests|Wave0To4UIDesignSystemAuditTests"`
2. **Loopback & read-only enforcement check**:
   - Enable **Phone Live Status** inside Settings → Daily Rhythm → Remote & Trends.
   - Verify `GET http://127.0.0.1:<port>/status.json` returns `200 OK` matching [feature-005-contracts.md](contracts/feature-005-contracts.md) with zero private journal text.
   - Verify `POST http://127.0.0.1:<port>/status.json` returns `405 Method Not Allowed`.
   - Open the mounted Tailnet URL `https://macbook-pro.tail8fc667.ts.net/svc/rhythm/` on iPhone Safari (and optionally Add to Home Screen). Confirm live countdown matches Mac preview transitions within `2s`.
   - Toggle **Phone Live Status** OFF and verify listener shuts down cleanly.
3. **3-layer lock-screen synergy check**:
   - Preview/enter an Exercise break with **Keep display awake** ON → confirm screen does not sleep early; close preview → confirm assertion released.
   - Under formal Sleep curfew (only after user explicitly approves disabling Dry-Run), verify **Auto display sleep / lock screen** triggers after settle delay and resets when clicking Breathing / Brain-Dump.
   - Press `⌃⌘Q` to lock the Mac mid-curfew, then unlock → verify curtain re-covers all connected displays within `1s`.

---

## Wave 2 Validation — External Display Control, Resolution & Anti-Drift

1. **Automated checks**:
   - `swift build --build-tests -Xswiftc -warnings-as-errors`
   - `swift test --skip-build --no-parallel --filter "DisplayControl|DisplayMode|Monitors|DailyRhythm|M4LocalizationAndUIPolishTests|Wave0To4UIDesignSystemAuditTests"`
2. **Real `DELL U2725QE` check**:
   - Open Settings → Monitors. Adjust Brightness, Contrast, Speaker Volume, and verify responsive external display change without UI stalls.
   - Enable **Native keyboard key takeover** and test Mac brightness/volume keys → confirm minimal HUD appears and adjusts external display; disable toggle and confirm normal OS keys resume.
   - Apply **Evening Warm** and **Night Candle** presets + deep software dimming → confirm pointer clicks pass straight through.
   - Switch to an alternate logical resolution preset **without** clicking Confirm → verify automatic revert back within `15s (±2s)`.
   - Unplug/sleep and reconnect/wake external display → verify nickname, arrangement, and scaling preset restore automatically.

---

## Wave 3 Validation — Focus Intelligence, Ambient Soundscapes, Habit Radar, Themes & Wrap-Up

1. **Automated checks**:
   - `swift build --build-tests -Xswiftc -warnings-as-errors`
   - `swift test --skip-build --no-parallel --filter "FocusIntelligence|Soundscape|HabitRadar|CurtainTheme|DailyRhythm|M4LocalizationAndUIPolishTests|Wave0To4UIDesignSystemAuditTests"`
2. **Real product check**:
   - Enable **Visual Spotlight** + **Brown Noise** auto-play and start a Deep Work Shield → verify background windows dim gently (`~20%`, click-through), soundscape fades in smoothly, and both clear cleanly on Stop.
   - Save a Chinese **3-second Stage Breadcrumb** (verifying IME composition safety), hover over that Stage tab on `StagesBar`, and confirm tooltip displays it.
   - Add 2 **Stage Principles** + a soft daily budget and switch into the Stage to verify the non-blocking entry card.
   - Inspect **4-Axis Habit Radar** (Body / Focus / Vision / Rhythm), preview unlocked **Curtain Themes** inside the 5-mode safe preview gallery (both dark & light), and preview the **15-second Daily Wrap-Up** card.

---

## Final Seal (End of Each Wave)

1. `~/.local/bin/gate test --repo . -- swift test --skip-build --no-parallel --filter "^OpenStageTests\."`
2. `./scripts/build_app.sh && codesign -dvvv --requirements - build/OpenStage.app`
3. `swift test --skip-build --no-parallel --filter "^OpenStageE2ETests\."`
4. `~/.local/bin/gate check --repo . --reply-file <factual-summary-file>` (must return `[G1] PASS`, `[G2] PASS`, `[G3] PASS`)
5. Independent reviewer re-runs strict build & tests and returns `Verdict: PASS` (`0 open P0–P3`)
6. Quit old `/Applications/OpenStage.app`, `ditto` signed build, verify matching `CDHash`, launch, check PID & error logs, and await user acceptance for that wave.
