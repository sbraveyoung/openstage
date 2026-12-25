# Phase 0 Technical Research: External Display Control, Focus Intelligence, Phone Live Status & Lock-Screen Synergy

**Feature**: `005-display-focus-phone-sync` | **Date**: 2026-12-21 | **Spec**: [spec.md](spec.md)

All unknowns from the Technical Context are resolved below using Apple system frameworks only (zero third-party SwiftPM dependencies, zero public exposure, zero telemetry).

---

## R1 — Phone Live Status Server (`Network.framework` `NWListener` + `devgate add rhythm`)

- **Decision**: Implement a lightweight, strictly read-only HTTP/1.1 loopback server inside `Sources/OpenStage/System/Lifecycle/PhoneStatusHTTPServer.swift` using Apple's `Network.framework` (`NWListener` bound via `NWParameters.tcp` with `requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: ...)`). Use preferred port `18421` with deterministic auto-increment fallback across `18421...18440` on `EADDRINUSE`. Enforce `GET` and `HEAD` only (`405 Method Not Allowed` with `Allow: GET, HEAD` for every other verb), cap request buffer at `4096` bytes, set `5s` idle connection timeout, and emit `Cache-Control: no-store` plus `X-Content-Type-Options: nosniff`. Serve relative asset links (`./status.json`, `./manifest.json`) so identical HTML works both on `http://127.0.0.1:<port>/` and behind Caddy's `handle_path /svc/rhythm/*` prefix-stripping rule at `https://macbook-pro.tail8fc667.ts.net/svc/rhythm/`. When enabled, register via `UserActionProcessSupervisor` running `~/.local/bin/devgate add rhythm <port> --label "OpenStage 节律状态" --desc "只读倒计时与微运动进度"`; when disabled or shutting down, run `~/.local/bin/devgate rm rhythm` (strictly fail-open if `devgate` is absent or exits non-zero).
- **Rationale**: Zero third-party HTTP libraries; strictly loopback-only (`127.0.0.1`); reuses the user's already-running private Tailscale Serve + Caddy gateway (`devgate`) with zero public exposure, zero cloud infra, and zero modification to existing `devgate` LaunchAgents. Relative paths guarantee compatibility with Caddy's verified `handle_path /svc/{name}/*` directive (confirmed in `~/.local/bin/devgate:470`).
- **Alternatives considered**:
  - *Direct `0.0.0.0` listener*: Rejected — violates `devgate` security red line and exposes unencrypted HTTP on LAN.
  - *Third-party Swift HTTP server (`Vapor`, `Hummingbird`, `Swifter`)*: Rejected — violates zero third-party SwiftPM dependency rule.
  - *iCloud/CloudKit push sync*: Rejected — violates zero-cloud/local-first privacy guarantee and adds unnecessary account coupling.

---

## R2 — 3-Layer System Lock-Screen Synergy (`IOPMAssertion` + `PreSleepTransitionGate` + `pmset` / `SACLockScreenImmediate`)

- **Decision**: Create `Sources/OpenStage/System/Lifecycle/SystemLockAndWakeController.swift` defining `SystemLockAndWakeControlling` with a headless `NoOpSystemLockAndWakeController` and live `LiveSystemLockAndWakeController`:
  1. **Layer 1 (Keep Awake During Break Curtains)**: Call `IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason, &assertionID)` via `IOKit.pwr_mgt` when a non-sleep full-screen break curtain is active and `keepAwakeDuringBreak == true`. Release deterministically via `IOPMAssertionRelease` on break end, snooze, early dismiss, mode change, `performSafeRecovery()`, `shutdown()`, and `deinit`.
  2. **Layer 2 (Sleep Settle-Delay Auto Action)**: When formal Sleep curfew (`!isDryRunActive`) is active with `autoActionOnSleepSettle != .none`, start an idle settle timer (`settleDelayMinutes`, clamped `1...15`, default `3`). Any breathing/brain-dump interaction resets the idle timer; opening Emergency Pass or receiving `.screenLocked` pauses it. When it fires:
     - `.displaySleep`: run `/usr/bin/pmset displaysleepnow` via `UserActionProcessSupervisor` with bounded timeout.
     - `.lockScreen`: dynamically resolve `SACLockScreenImmediate` via `dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY | RTLD_LOCAL)` + `dlsym` inside `Sources/OpenStage/System/`; if unavailable, fall back automatically to `/usr/bin/pmset displaysleepnow`.
  3. **Layer 3 (0s Post-Unlock Re-Cover)**: Reuse `AppContainer`'s existing `stageSleepWakeGate` (`PreSleepTransitionGate`, which already observes `NSWorkspace.willSleepNotification`, `didWakeNotification`, `screensDidSleepNotification`, `screensDidWakeNotification`, `com.apple.screenIsLocked`, and `com.apple.screenIsUnlocked` — zero duplicate observers). Add a fan-out observer callback hook on `PreSleepTransitionGate` so `DailyRhythmManager` receives `.screenLocked` (pause settle timer) and `.screenUnlocked` / `.screensDidWake` / `.didWake` (immediately invoke `reconcileNow()` + force multi-display curtain & brightness re-sync `<= 1s`, or smoothly reconcile into Morning Handoff if the block expired overnight).
- **Rationale**: Respects macOS `loginwindow` security isolation honestly while closing every practical gap (break screen never dims off, overnight screen hits zero backlight, locking/unlocking never bypasses curfew).
- **Alternatives considered**:
  - *Custom `.saver` screen saver bundle*: Rejected — macOS screen savers cannot host interactive breathing/brain-dump controls and exit on pointer/key input.
  - *Synthetic `⌃⌘Q` CGEvent injection*: Rejected — fragile under input-source/TCC differences; `SACLockScreenImmediate` (isolated SPI with `pmset displaysleepnow` fallback) works cleanly and synchronously.
  - *Duplicate `DistributedNotificationCenter` observers inside `DailyRhythmManager`*: Rejected — `PreSleepTransitionGate` already consolidates those system notifications cleanly.

---

## R3 — External Display Core Control (BetterDisplay Subset)

- **Decision**: Extend existing display infrastructure without adding external dependencies:
  1. **Hardware DDC/CI Expansion (`Sources/OpenStage/System/Display/DisplayDDCBridge.swift`)**: Keep the existing `IOAVService` background serial queue and VESA MCCS packet codec (`DisplayDDCPacketCodec`). Add VCP codes:
     - `0x10` Brightness (existing)
     - `0x12` Contrast
     - `0x62` Audio Speaker Volume
     - `0x60` Input Source Select (preset codes: HDMI-1 `0x11`, HDMI-2 `0x12`, DisplayPort-1 `0x0F`, DisplayPort-2 `0x10`, USB-C `0x1B`)
     Expose `DisplayHardwareControlling` protocol (keeping `DisplayBrightnessControlling` backward-compatible via protocol refinement or wrapper conformance so existing tests remain green). Add 120ms trailing debounce on slider writes so rapid dragging never floods the I2C bus.
  2. **Optional Native Keyboard Key Takeover (`EventTapThread` + `DisplayControlHUDController`)**: Intercept `NX_SYSDEFINED` (`CGEventType(rawValue: 14)`) media/system key events only when `keyTakeoverEnabled == true` and the cursor/target display is an external display (`!isBuiltIn`). Parse `data1` subtype `8` (`NX_SUBTYPE_AUX_CONTROL_BUTTONS`) for `NX_KEYTYPE_BRIGHTNESS_UP` (`2`), `BRIGHTNESS_DOWN` (`3`), `SOUND_UP` (`0`), `SOUND_DOWN` (`1`), `MUTE` (`7`). Apply step adjustments asynchronously on `DisplayDDCBridge`'s serial queue and display a sleek, non-activating single-layer glass HUD (`DisplayControlHUDController`) with auto-dismiss after `1.6s`. Immediately release interception on toggle-off, disconnect, or `performSafeRecovery()`.
  3. **Deep Software Dimming + Warm Eye-Care Presets**: Enhance `CircadianWarmTintOverlayController` so each display uses **one** click-through borderless `NSWindow` compositing both dark software dimming alpha (`0.0...0.75`) and warm eye-care tint preset (`daylight`, `eveningWarm`, `nightCandle`). Zero extra overlay windows; pointer pass-through guaranteed (`ignoresMouseEvents = true`).
  4. **Resolution / HiDPI Quick-Switch & Multi-Display Anti-Drift (`DisplayModeController.swift`)**: Wrap `CGDisplayCopyAllDisplayModes` (filtering usable modes by unique logical `width × height`, scale factor, and max refresh rate, preferring HiDPI) and `CGBeginDisplayConfiguration` / `CGConfigureDisplayWithDisplayMode` / `CGCompleteDisplayConfiguration(.permanently)` with an automatic 15-second confirmation revert timer restoring the prior `CGDisplayMode` if unconfirmed. Persist preferred logical mode + relative `CGDisplayBounds` origin keyed by `MonitorSnapshot.stableKey` so `MonitorManager` restores arrangement, nicknames, safe-area insets, and mode on reconnect/wake.
- **Rationale**: Reuses existing `IOAVService`, `EventTapThread`, `CircadianWarmTintOverlayController`, and `MonitorManager` seams cleanly.
- **Alternatives considered**:
  - *Private `CGVirtualDisplay` creation in Wave 2*: Deferred per approved scope (physical monitors focus; avoids fragile private API churn).
  - *HDR/XDR overdrive & 3D LUT/EDID injection*: Explicitly rejected (conflicts with eye-care/sleep goals, high risk/complexity).
  - *Shelling out to `betterdisplaycli` or `m1ddc`*: Rejected — violates zero external binary dependency rule.

---

## R4 — Visual Spotlight, 3-Second Breadcrumbs & Per-Stage Principles

- **Decision**:
  1. **Visual Spotlight (`VisualSpotlightOverlayController` in `Sources/OpenStage/UI/Overlays/`)**: Active only when `isDeepWorkActive && config.visualSpotlightEnabled`. Places a click-through borderless dark scrim (`opacity`, default `0.20`, range `0.10...0.45`, token `ObsidianTheme.spotlightScrimColor`) per display ordered directly **below** the frontmost focused app window (`window.order(.below, relativeTo: focusedWindowNumber)`), refreshing strictly on `NSWorkspace.didActivateApplicationNotification` / active window change events (zero polling). Immediately clears when Deep Work ends, spotlight toggles off, or Safe Recovery runs. Respects `accessibilityReduceMotion` (instant alpha change vs `0.2s` ease-out).
  2. **3-Second Stage-Switch Breadcrumb**: Store `StageBreadcrumbNote` per `StageID` in `focus-intelligence.json`. Trigger via compact button on `StagesBar` card hover/context menu or global shortcut / menu bar item; edit with `IMEMarkedTextSafeField` (strict CJK IME `hasMarkedText()` protection). Surface on `StagesBarView` Stage card `.compactHoverTooltip` and a subtle pinned caption indicator.
  3. **Per-Stage Principles & Soft Time Budget**: Store `StageIntentionRule` (`0...3` concise lines + optional `softDailyBudgetMinutes`) per `StageID`. A lightweight event-driven `StageFocusTimeTracker` accumulates elapsed seconds per `StageID` on Stage switches, sleep/lock pauses, and 60s foreground checkpoints (zero busy-polling). Surface a single non-blocking dismissible banner via `MorningHandoffController` once per session entry (when `showOnEntry == true`) or when today's accumulated time crosses `softDailyBudgetMinutes` (never locks the Stage).
- **Rationale**: Grounded in Leroy (2009) attention-residue and Gollwitzer (1999) implementation-intention research with ultra-low friction and zero interruption to typing or IME composition.
- **Alternatives considered**:
  - *Dimming individual background windows via `SkyLight` window-level alpha*: Rejected — mutating other apps' live window alpha risks interfering with Feature 003 zero-flash hiding state machine; a single click-through scrim ordered `.below` the active window is completely non-invasive and zero-risk.

---

## R5 — Offline Ambient Soundscape Synthesizer

- **Decision**: Add `Sources/OpenStage/System/Audio/AmbientSoundscapeEngine.swift` conforming to `AmbientSoundscapeSynthesizing` (plus `NoOpAmbientSoundscapeEngine` for headless tests). Reuse the lock-free `AVAudioEngine` + `AVAudioSourceNode` render architecture proven in `LiveBreathingAudioEngine.swift`:
  - **Pink Noise**: Paul Kellet 7-stage IIR pinking filter driven by deterministic xorshift64 white noise.
  - **Brown Noise**: Leaky integrator (`y = 0.992 * y + 0.04 * white`) with gentle DC-blocking high-pass and `tanh` soft clip.
  - **Gentle Rain**: Soft filtered pink/brown bed mixed with stochastic low-amplitude droplet impulses shaped by short exponential envelopes.
  - **Fading & Mutex**: Smooth linear ramp (`fadeInSeconds = 2.0`, `fadeOutSeconds = 1.5`) evaluated inside the render callback (click-free, zero timer jitter). Starting `SleepAudioGuiding` pacer or local sleep audio automatically triggers `soundscape.fadeOutAndStop()`. Gracefully no-ops when output `channelCount == 0` or `sampleRate == 0`, and observes `AVAudioEngineConfigurationChange` to handle headphone unplug safely.
- **Rationale**: Zero network traffic, zero bundled multi-MB audio files, zero third-party deps, zero pops/clicks, and clean audio handoff between daytime Deep Work and nighttime Sleep.
- **Alternatives considered**:
  - *Bundled looping `.mp3` / `.wav` assets*: Rejected — inflates `.app` bundle size and risks audible loop seams.
  - *Web/streaming audio*: Rejected — violates offline/zero-telemetry guarantees and invites browser distractions.

---

## R6 — Local 4-Axis Habit Radar, Calm Curtain Theme Unlocks & 15-Second Daily Wrap-Up Card

- **Decision**:
  1. **Habit Radar (`HabitRadarCalculator` pure struct in `OpenStageCore`)**: Aggregates rolling 7-day data from `DailyRhythmJournalRecord` (adding optional `eyeCareBreakLogs: [Date]` and `deepWorkSessionLogs: [DeepWorkLogEntryRecord]` with backward-compatible decoding) into normalized `0...100` pillar scores:
     - **Body**: Exercise Snack sets vs configurable gentle weekly target (default `14` sets / 7 days).
     - **Focus**: Completed Deep Work minutes vs target (default `300` min / 7 days).
     - **Vision**: Completed 20-20-20 Eye Care breaks vs target (default `21` breaks / 7 days).
     - **Rhythm**: Compliant rhythm days vs `7`.
     Also computes `activeDaysStreak` and `longestStreak` (an active day counts if any pillar recorded activity or compliant block). Render a crisp vector diamond 4-axis radar chart with SwiftUI `Path` using `ObsidianTheme` tokens (no third-party charting packages).
  2. **4 Calm Curtain Theme Palettes (`CurtainThemeID` in `ObsidianTheme.swift`)**:
     - `.nocturnalAmber` (unlock: `0` active days — day-1 default, preserves V2.1 visual identity)
     - `.alpineAurora` (unlock: `3` active days — calm slate-pine & cool mint glow)
     - `.frostMist` (unlock: `7` active days — quiet misty quartz & glacier blue glow)
     - `.deepIndigo` (unlock: `14` active days — deep midnight indigo & soft lavender-slate glow)
     Every palette defines complete dark and light token sets verified by unit tests to achieve `>= 4.5:1` WCAG AA contrast for primary text, secondary text, accent labels, and accent buttons.
  3. **15-Second Daily Wrap-Up Card**: Computed by `DailyWrapUpBuilder` (pure helper in `OpenStageCore`) combining today's Deep Work total, top Stage focus distribution from `StageFocusTimeTracker`, today's Exercise Snack sets/reps summary, and `todayOneWin` from the latest Shutdown Note. Presented cleanly in `MorningHandoffController` (or a dedicated lightweight modal sheet triggered at Sleep wind-down start & via a one-click preview button in Settings).
- **Rationale**: Pure local math, zero cloud/social anxiety, cohesive visual identity, deterministic unit-testable contrast guarantees.
- **Alternatives considered**:
  - *Leaderboard / punishing streak-reset mechanics*: Rejected — increases sympathetic stress and guilt instead of calming daily closure.

---

## R7 — 3-Wave Delivery Architecture

- **Wave 1**: Phone Live Status (`/svc/rhythm/` + `/svc/rhythm/status.json`) + 3-Layer Lock-Screen Synergy (`IOPMAssertion` + Sleep settle-delay display sleep/lock + `PreSleepTransitionGate` 0s re-cover).
- **Wave 2**: External Display Core Control (DDC/CI brightness/contrast/volume/input + keyboard key takeover + HUD + deep software dimming & warm presets + resolution/HiDPI 15s auto-revert + multi-display anti-drift).
- **Wave 3**: Focus Intelligence (Visual Spotlight + 3s Stage Breadcrumbs + Stage Principles/soft budgets) + Offline Ambient Soundscapes + 4-Axis Habit Radar / 4 Curtain Theme Unlocks / 15-Second Daily Wrap-Up Card.
