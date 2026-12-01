# OpenStage Hardware & TCC Manual Acceptance Checklist

This checklist covers real-hardware and live macOS TCC verification scenarios that cannot be fully exercised inside deterministic CI unit/integration tests (which abstract OS/hardware edges via protocol doubles). Execute on a physical Apple Silicon Mac running **macOS 14.0+** (including **macOS 26 Tahoe** for `NSGlassEffectView` verification).

**Test Environment Metadata**
- Tester: ____________________
- Date: ____________________
- Mac Model & Trackpad: ____________________
- macOS Version & Build: ____________________
- OpenStage Version / Bundle Path: `build/OpenStage.app`

---

## 1. TCC Permissions Authorization & AX-Loss Hot-Recovery

| ID | Procedure | Expected Result | Pass / Fail | Notes |
|---|---|---|---|---|
| **TCC-01** | Launch `OpenStage.app` cleanly on a fresh user account (`~/Library/Application Support/OpenStage` absent). | Onboarding PermissionFlow wizard opens automatically; `LSUIElement = true` (no Dock icon), `NSStatusBar` icon appears cleanly, Liquid Glass (`NSGlassEffectView` on macOS 26+ / `NSVisualEffectView` on macOS 14–15) renders without clipping. | `[ ] Pass` / `[ ] Fail` | |
| **TCC-02** | On the **Accessibility** step, click **Grant Permission** and enable OpenStage in **System Settings → Privacy & Security → Accessibility**. | Within ~500 ms (`fastPollingInterval`), status badge flips to **Granted**, **Continue** button enables, and `WindowTracker` + `EventTapThread` start tracking windows without restarting the app. | `[ ] Pass` / `[ ] Fail` | |
| **TCC-03** | While OpenStage is running with active windows/stages, toggle **off** OpenStage in System Settings → Accessibility, wait 2 s, then toggle it **back on**. | App does not crash; `WindowTracker` pauses, `HotkeyRouter` suspends EventTap, Onboarding/Settings displays **Lost — Awaiting Recovery** banner; upon re-enabling, `onAccessibilityRecovered` re-attaches `AXObserver`s and restores `EventTapThread` automatically. | `[ ] Pass` / `[ ] Fail` | |
| **TCC-04** | On the **Screen Recording** step, grant permission in System Settings → Privacy & Security → Screen Recording (or skip to test fallback, then grant later). | When denied/skipped: Switcher & StageStrip display app-icon placeholders with zero crash. When granted: live `ScreenCaptureKit` window thumbnails appear in Switcher & StageStrip. | `[ ] Pass` / `[ ] Fail` | |
| **TCC-05** | Trigger **Test Automation** or save/restore a browser workspace to prompt Automation TCC (`NSAppleEventsUsageDescription`). | macOS prompts for Automation control per browser (`Safari`, `Google Chrome`, etc.); granting allows tab capture/restore cleanly, denying fails soft with clear status. | `[ ] Pass` / `[ ] Fail` | |

---

## 2. Multi-Display Physical Hotplug, Clamshell / Sleep / Wake & Identify

| ID | Procedure | Expected Result | Pass / Fail | Notes |
|---|---|---|---|---|
| **DSP-01** | Connect an external display (USB-C / HDMI / Thunderbolt), open **Settings → Monitors**, and click **Identify Displays**. | Each physical monitor shows a centered `DisplayIdentifyOverlay` badge with correct display index, name, resolution, and `Main` tag; dismisses automatically after ~2.5 s. | `[ ] Pass` / `[ ] Fail` | |
| **DSP-02** | Assign a custom monitor nickname, outer edge insets / inner gap (`DisplaySpacingConfiguration`), and per-display mode override (`TileGrid` on external, `Native` on built-in). | Settings persist to `monitor-nicknames.json` / `display-spacing.json`; snapping & tiling on each monitor honor its individual safe area and window mode. | `[ ] Pass` / `[ ] Fail` | |
| **DSP-03** | Unplug the external display while windows reside in a Stage mapped to that display. | `ContinuityTopologyResolver` + `DisplayHoldingStage` preserve detached display windows cleanly without losing Stage membership or crashing. | `[ ] Pass` / `[ ] Fail` | |
| **DSP-04** | Re-plug the exact same external display (verifying IOKit serial/EDID fingerprint matching). | `WorkspaceContinuityCoordinator` reclaims held windows back to their original display & frames; `WakeRestoreUndoTransaction` can revert if unwanted. | `[ ] Pass` / `[ ] Fail` | |
| **DSP-05** | Close MacBook lid (clamshell) or put Mac to sleep for 30 s, then wake & unlock screen. | `PreSleepTransitionGate` pauses relayout during sleep/lock and waits for wake-settle before restoring topology without fighting macOS window repositioning. | `[ ] Pass` / `[ ] Fail` | |

---

## 3. Physical Trackpad Multitouch Gestures & Desktop Exposure Gating

| ID | Procedure | Expected Result | Pass / Fail | Notes |
|---|---|---|---|---|
| **TRK-01** | In **Settings → Shortcuts**, verify `Detected Multitouch Devices >= 1` on built-in MacBook trackpad or Apple Magic Trackpad. | Device watcher detects hardware immediately and hot-updates on Magic Trackpad Bluetooth connect/disconnect. | `[ ] Pass` / `[ ] Fail` | |
| **TRK-02** | Exercise representative gestures across all 38 `TrackpadGesture` categories (2/3/4-finger swipes, 3/4/5-finger pinches, 2-finger rotate left/right, edge swipes, multi-finger taps/clicks, TipTap Left/Right/Middle). | Configured `ShortcutAction`s fire accurately with zero duplicate triggers (`awaitingAllLiftAfterEmit` + cooldown respected). | `[ ] Pass` / `[ ] Fail` | |
| **TRK-03** | Rest palm lightly on bottom corner of trackpad while typing/moving cursor; perform rapid accidental finger brush during 1-finger or 2-finger rest. | Palm rejection (`palmMaxSize` / `cornerPalmZone`) and TipTap anti-misfire (`tipTapMinBaseDwell` / drift limits) suppress false triggers. | `[ ] Pass` / `[ ] Fail` | |
| **TRK-04** | Open **Mission Control** (3-finger swipe up / F3), **Application Windows**, or **Show Desktop** while triggering stage switch, title-bar drag, or `SnapDeck` / `Switcher`. | `DesktopExposureMonitor` detects active Dock exposure layer (`Red Line 4`), suspends relayout/drag/overlays, and resumes deferred stage switch cleanly once Mission Control exits. | `[ ] Pass` / `[ ] Fail` | |

---

## 4. `⌘Tab` / `⌘\`` Switcher Takeover & SnapDeck Haptics

| ID | Procedure | Expected Result | Pass / Fail | Notes |
|---|---|---|---|---|
| **SWT-01** | Enable **Intercept `⌘Tab` and `⌘\``** in **Settings → Switcher**; press `⌘Tab` and `⌘Shift+Tab`, then release `⌘`. | Native macOS app switcher is suppressed (`SymbolicHotKeyGuard`); OpenStage `SwitcherController` appears with live thumbnails, Stage grouping, and commits selected window (switching Stage if needed) on `⌘` release. | `[ ] Pass` / `[ ] Fail` | |
| **SWT-02** | Press `⌘\`` (backtick) on a multi-window app (e.g., Finder / Safari / Terminal). | Switcher opens filtered to `.appWindows` scope for the active app only. | `[ ] Pass` / `[ ] Fail` | |
| **SWT-03** | While Switcher is open, type a fuzzy query (e.g., `"xcd"`), press `↑/↓/←/→` and `⌫` / `W` to quick-close a test window. | Fuzzy search ranks matching windows with highlighted characters; quick-close closes the target window via AX and updates the list without closing Switcher. | `[ ] Pass` / `[ ] Fail` | |
| **SWT-04** | Quit `OpenStage.app` (`⌘Q` from MenuBar, and also test `kill -9` + relaunch/watchdog). | On clean quit: `SymbolicHotKeyGuard.restoreAll()` immediately restores native `⌘Tab` / `⌘\`` functionality. On `kill -9`: `WindowStashWatchdog` rescues any hidden/stashed windows back to user space within seconds. | `[ ] Pass` / `[ ] Fail` | |
| **WHL-01** | Trigger **SnapDeck** at screen center and near screen edges/corners; sweep cursor across screen-matrix tiles, command dock cards, and the inline submenu drawer, then release/click. | Panel clamps cleanly inside monitor visible frame; physical trackpad delivers subtle haptic ticks (`NSHapticFeedbackManager`) on tile/submenu/commit transitions; downward corridor dwell prevents accidental collapse when entering the submenu drawer; `SnapOverlay` previews the target zone live. | `[ ] Pass` / `[ ] Fail` | |

---

## 5. Seven-Browser Tab Save & Restore (`BrowserTabScripting`)

Ensure Automation TCC permission is granted for each installed browser under test, with at least 2 tabs (including 1 multi-tab window) open before capturing a Saved Workspace in **Settings → Workspaces**.

| ID | Browser (`SupportedBrowser`) | Bundle Identifier | Capture Tabs | Restore Tabs | Pass / Fail | Notes |
|---|---|---|---|---|---|---|
| **BRW-01** | **Safari** | `com.apple.Safari` | Captures URLs & window grouping | Reopens window(s) with saved tab URLs & active tab | `[ ] Pass` / `[ ] Fail` | |
| **BRW-02** | **Google Chrome** | `com.google.Chrome` | Captures URLs & window grouping | Reopens window(s) with saved tab URLs | `[ ] Pass` / `[ ] Fail` | |
| **BRW-03** | **Arc** | `company.thebrowser.Browser` | Captures URLs & window grouping | Reopens window(s) with saved tab URLs | `[ ] Pass` / `[ ] Fail` | |
| **BRW-04** | **Brave** | `com.brave.Browser` | Captures URLs & window grouping | Reopens window(s) with saved tab URLs | `[ ] Pass` / `[ ] Fail` | |
| **BRW-05** | **Microsoft Edge** | `com.microsoft.edgemac` | Captures URLs & window grouping | Reopens window(s) with saved tab URLs | `[ ] Pass` / `[ ] Fail` | |
| **BRW-06** | **Vivaldi** | `com.vivaldi.Vivaldi` | Captures URLs & window grouping | Reopens window(s) with saved tab URLs | `[ ] Pass` / `[ ] Fail` | |
| **BRW-07** | **Zen / Firefox** | `app.zen-browser.zen` / `org.mozilla.firefox` | Captures URLs / active fallback gracefully | Reopens saved URLs cleanly without AppleScript hang | `[ ] Pass` / `[ ] Fail` | |

---

## Sign-Off Summary
- Total Checks Passed: _____ / 26
- Blocking Defects Found: None / Listed above
- Sign-off Signature & Timestamp: ____________________
