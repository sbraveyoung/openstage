# Quickstart Validation Guide: Daily Rhythm, Stage Curfew & Sleep Wind-Down (`004-daily-rhythm-curfew`)

**Created**: 2026-12-21 | **Spec**: [spec.md](spec.md) | **Data Model**: [data-model.md](data-model.md) | **Contracts**: [daily-rhythm-contracts.md](contracts/daily-rhythm-contracts.md)

Use this guide after implementation to verify the feature end-to-end across automated tests, Developer ID signed `.app` packaging, live `DELL U2725QE` DDC/CI hardware dimming, and real desktop journeys.

---

## 1. Prerequisites

- macOS 14.0+ on Apple Silicon with Swift 6.0 toolchain.
- External `DELL U2725QE` connected directly via USB-C / DisplayPort with monitor OSD `Others → DDC/CI = On`.
- Optional: Check live external DDC service presence:

```bash
ioreg -r -c DCPAVServiceProxy -d 2 | grep -E "Location|Proxy"
```

- Check `/usr/bin/shortcuts list` returns installed shortcuts without error.
- Keep `devgate` LaunchAgents and Tailscale untouched throughout verification.

---

## 2. Build, Automated Tests & Signature Gate

Run strictly serially (`--no-parallel`) from `/Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage`:

```bash
swift build --build-tests -Xswiftc -warnings-as-errors
```

```bash
~/.local/bin/gate test \
  --repo /Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage \
  -- swift test --skip-build --no-parallel \
  --filter "^OpenStageTests\."
```

```bash
swift test --skip-build --no-parallel \
  --filter "^OpenStageE2ETests\."
```

Build, verify Developer ID signing (must never be Ad-hoc), and deploy to `/Applications/OpenStage.app`:

```bash
./scripts/build_app.sh
codesign -dvvv --requirements - build/OpenStage.app
```

Verify `Authority=Developer ID Application: Beijing Xiangshui Zhouxing Technology Co., Ltd. (UK7MME38H9)` before replacing `/Applications/OpenStage.app` via `osascript` quit + `ditto` copy + `open /Applications/OpenStage.app`.

---

## 3. Real-Product Verification Walkthrough

### Scenario A: First-Time Setup & Templates (`FR-001`–`FR-004`, `FR-018`)
1. Open OpenStage Settings → **Daily Rhythm** (or open `openstage://settings/daily-rhythm`).
2. Add **Sleep**, **Lunch**, **Afternoon Exercise**, and **Dinner** templates.
3. Confirm defaults match: Sleep `02:00 → 23:00` (`-15m / 4d`, wake anchor `08:00 → 07:00`, disconnect remote ON), Lunch `12:00–13:00`, Afternoon Exercise `16:30–17:30` (disconnect remote **OFF**), Dinner `18:30–19:30`.
4. Confirm invalid spans (`0m`, `24h`, `>14h` rolling overlay overlap) are rejected with clear bilingual errors; inspect both English and Simplified Chinese in Dark and Light modes.

### Scenario B: Live `DELL U2725QE` DDC/CI Dimming & Restore (`FR-019`)
1. In Daily Rhythm Settings → **Circadian Display**, click **Test Display Dimming**.
2. Confirm the external Dell monitor hardware backlight smoothly drops and restores cleanly to its exact prior level (check fallback OSD hint if DDC/CI is off in OSD).
3. Verify warm-amber overlay tint is click-through during Wind-Down.

### Scenario C: Shortcuts Dropdown, Test Runner & Bedside Phone Defense (`FR-016`, `FR-023`, `FR-024`)
1. Refresh the installed Shortcuts dropdown across **On Wind-Down Start**, **On Block Start**, and **On Block End**.
2. Select a harmless test shortcut (and separately a missing name), click **Test Shortcut**, and confirm real status logging with zero crash/stall.
3. Toggle the 5-step **Bedside Phone Lockdown Checklist**, quit and relaunch OpenStage, and confirm checkmarks persist.
4. *(User-verified on physical iPhone)*: Follow the 5-step recipe (iCloud Focus sharing → Sleep Focus Grayscale/White Point/10% Brightness → Screen Time Downtime & 1-min limits → charger outside bed reach → morning auto-reverse).

### Scenario D: Wind-Down, Sleep Enforcement, Selective Remote Disconnect & Offline Tasks (`FR-005`–`FR-012`, `FR-020`–`FR-022`)
1. Start a short test Sleep block with a harmless test interactive GUI app selected as remote target, plus an unrelated background shell process (`sleep 600` or build task) running independently.
2. During Wind-Down: confirm menu bar countdown, DDC/CI dim, save a Shutdown Note with **Phone Parked** and **Manual Desk Lamp** checked; verify `daily-rhythm/shutdown-notes.md` exists.
3. When Sleep activates: confirm locked Stages cannot be entered via hotkey, StagesBar, menu bar, or URL route; confirm full-screen overlay covers all displays; confirm test interactive app quits cleanly and blocks relaunch while the independent background process stays alive uninterrupted.
4. Exercise Sleep overlay: run **60s Guided Breathing Ring** (Physiological Sigh + 4–6 + Reduced Motion), toggle **Eyes-Closed Audio Breathing Pacer**, play/stop a local `.m4a`/`.mp3` test track, type Chinese IME text into **One-Way Night Brain-Dump** (verify Return confirms candidate, does not submit mid-composition), and open **Can't Sleep?** CBT-I rescue card (verify zero work unlock paths).
5. When Sleep ends: confirm test interactive app auto-relaunches, DDC/CI brightness restores, Shutdown Note surfaces once next morning, **3-second Morning Check-In** records **Phone-Free in Bed**, and 7-day trend updates.

### Scenario E: Afternoon Exercise Remote Online (`FR-001`, `FR-011`)
1. Activate an **Afternoon Exercise** block and confirm Work Stages lock + desk-away overlay appears, while the selected remote interactive app stays **running online**.

### Scenario F: Commitment Lock, Emergency Pass, Quit Guard & Safe Recovery (`FR-013`–`FR-015`, `FR-017`)
1. Attempt to disable/weaken an active or `<= 30m`-upcoming block; confirm it stages as **Effective Tomorrow** and can be cancelled.
2. Trigger **Emergency Pass**: confirm continuous `60s` countdown + exact confirmation phrase (with CJK IME) → `15m` pass → auto re-lock → 2nd attempt blocked under 1-pass limit.
3. Press `Cmd+Q` during active curfew → verify Quit Guard modal intercepts instead of quitting instantly.
4. Corrupt a temporary copy of `daily-rhythm-config.json` in an isolated test root → confirm `.corrupt` quarantine, fail-open safe defaults, and zero crash/lockout.
5. Check live logs via `/usr/bin/log show --predicate 'subsystem == "com.openstage.app"' --last 5m` for zero unexpected errors.

---

## 4. Rollback & Safe Recovery

- Disable **Daily Rhythm** master switch outside lock windows, or trigger the in-app **Safe Recovery** action to restore locked Stages, overlays, DDC/CI brightness, and closed remote targets.
- Existing Stage/layout/shortcut JSON files are completely untouched; removing `daily-rhythm-*.json` and `daily-rhythm/` cleanly resets only Feature 004 state.
