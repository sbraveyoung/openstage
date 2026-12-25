# Feature Specification: External Display Control, Focus Intelligence, Phone Live Status & Lock-Screen Synergy

**Feature Branch**: `main (Feature 005-display-focus-phone-sync; existing uncommitted Feature 003 & 004 baselines preserved)`

**Created**: 2026-12-21

**Status**: Approved (2026-12-21 — 3-Wave Phased Delivery, Physical Monitors Focus)

**Input**: User approved proceeding with all recommended directions from Feature 004 V2.1 review on 2026-12-21 ("验收通过，都听你的") and asked whether full-screen rest curtain mode can take over the system lock screen ("另外，全屏休息幕布模式下，我们能接管系统锁屏吗"). This specification defines the complete V3 expansion covering: (1) private local-network read-only phone live status perception during rest and focus sessions; (2) realistic three-layer synergy between full-screen rest curtains and the operating system lock screen (without attempting to bypass OS security boundaries); (3) practical external display hardware and resolution controls covering the core everyday subset of display management utilities; (4) research-backed focus aids including visual window spotlighting, 3-second Stage-switch breadcrumbs, and per-Stage principles with soft daily time budgets; (5) offline synthesized ambient soundscapes for Deep Work; and (6) a strictly local 4-axis habit radar with calm curtain theme unlocks and a 15-second Daily Wrap-Up story card.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Phone Live Status Perception During Rest & Focus (Priority: P1)

As a solo founder stepping away from the Mac for exercise, meals, or sleep, I want to check my Mac's current Daily Rhythm status and remaining countdown directly from my phone over my private local network so I can pace my workout or meal accurately without walking back to the desk or opening a remote desktop session.

**Why this priority**: When the Mac shows a full-screen curtain across the desk, the user is physically away from the monitor. Giving the phone calm, glanceable awareness of remaining time removes guesswork and eliminates unnecessary trips back to the desk.

**Independent Test**: Enable the Phone Live Status bridge, enter an active Exercise curtain, Gentle Reminder, Sleep curfew, and Deep Work session on the Mac, open the private mobile status page and read-only JSON endpoint from the phone (or another client on the same private network), and confirm live phase, ticking countdown, Dry-Run badge, next scheduled block, and today's exercise snack progress match the Mac—with zero unlock controls and zero public internet exposure.

**Acceptance Scenarios**:

1. **Given** the Phone Live Status bridge is enabled on the Mac, **When** the user opens the mobile status page on their phone (including as a Home Screen web app), **Then** they see the active phase label (such as Exercise Break, Meal Break, Sleep Sanctuary, Deep Work Shield, or Idle), a live countdown timer to phase end, whether Dry-Run mode is active, the next scheduled block start time, and today's completed exercise snack sets.
2. **Given** an automated shortcut, lock-screen widget, or wearable companion requests the read-only status endpoint, **When** the Mac serves the current snapshot, **Then** it returns a structured, bounded response reflecting the exact phase, expiry timestamp, Dry-Run flag, active block name, next block summary, and daily exercise tally with no sensitive personal notes, brain-dump entries, or work-stage titles exposed.
3. **Given** the user attempts to send any write, pause, unlock, or override action to the phone status service, **When** the request arrives, **Then** the service rejects it immediately because the phone companion is strictly read-only and never weakens desktop or sleep boundaries.
4. **Given** the Phone Live Status bridge is disabled (or toggled off), **When** the Mac runs normally, **Then** no local status listener accepts connections and zero status traffic is emitted.

---

### User Story 2 - Full-Screen Rest Curtain & System Lock-Screen Synergy (Priority: P1)

As someone using full-screen rest curtains for both daytime exercise and overnight sleep, I want clear, reliable coordination with the operating system's lock screen and display sleep so workout countdowns are not prematurely hidden by idle locking, overnight displays turn completely dark after my wind-down routine, and unlocking the Mac never lets me slip past an active curfew.

**Why this priority**: Operating systems intentionally isolate the password/biometric lock screen for security, so third-party software cannot replace or draw over it. A well-engineered three-layer synergy gives users practical real-world behavior while honestly respecting platform security boundaries.

**Independent Test**: Enter an Exercise curtain and verify the display stays awake past the normal idle screen-off threshold. Enter a Sleep curtain with automatic display sleep/lock delay enabled, wait past the configured settle delay (with no active interaction), and confirm display sleep/lock triggers cleanly. Manually lock and unlock the Mac during any active curfew and verify the full-screen curtain, brightness dimming state, and Stage locks are immediately re-engaged upon unlock.

**Acceptance Scenarios**:

1. **Given** an active non-sleep full-screen break curtain (such as Afternoon Exercise) has "Keep display awake during break" enabled, **When** the system idle timer would normally dim or lock the screen, **Then** OpenStage holds a temporary awake state for the duration of the break so the countdown and exercise snack prompt stay visible, and releases it automatically when the break ends, is dismissed, or is snoozed.
2. **Given** an active Sleep curtain has "Auto display sleep after settle delay" or "Auto lock screen after settle delay" configured (for example, 3 minutes after entering Sleep curfew and completing breathing/brain-dump), **When** the settle delay elapses without active interaction inside the curtain, **Then** OpenStage puts the display to sleep (eliminating overnight backlight) or invokes the standard OS lock screen as configured—stopping automatically if the user pauses during breathing or switches into an emergency pass.
3. **Given** the user manually locks the Mac, closes the lid, or wakes the display while any formal curfew (Sleep or Focused Break) is still active, **When** the user unlocks the session or the display wakes, **Then** OpenStage immediately re-applies the full-screen rest curtain across every connected display, restores the target dimmed brightness level, and keeps all locked Work Stages enforced.
4. **Given** the Mac wakes after a curfew block has already ended naturally overnight, **When** the user unlocks in the morning, **Then** OpenStage does not flash the expired curtain; instead it reconciles immediately, restores normal brightness and paused remote targets, and presents the morning handoff note if available.

---

### User Story 3 - External Display Hardware & Resolution Control (Priority: P1)

As a founder working on a high-resolution external desktop monitor alongside a laptop display, I want core external display controls built right into OpenStage—hardware brightness, contrast, speaker volume, input source switching, optional keyboard brightness/volume key takeover, deep software dimming, warm eye-care presets, logical resolution / crisp scaling presets, and multi-display layout protection—so I do not need a separate paid display utility running beside OpenStage.

**Why this priority**: Managing external monitor ergonomics directly reinforces circadian dimming, eye comfort, and clean multi-display Stage workspaces. Bundling the practical everyday core avoids duplicate background utilities while avoiding unnecessary low-level colorimetry complexity.

**Independent Test**: Connect an external display with hardware control enabled, adjust brightness, contrast, volume, and input source from OpenStage, test keyboard brightness/volume key takeover, apply deep sub-minimum software dimming and a warm eye-care preset, switch logical resolution presets, disconnect/reconnect the monitor to verify layout restoration, and verify graceful software fallback when hardware control is disabled or unavailable.

**Acceptance Scenarios**:

1. **Given** a compatible external display is connected, **When** the user opens the Display Control area inside OpenStage (Settings or quick menu control), **Then** they can inspect and adjust real hardware brightness, contrast, and speaker volume sliders plus switch the monitor's video input source when supported by the display.
2. **Given** the user enables "Native keyboard key takeover" for the external display under the cursor (or the selected primary external monitor), **When** they press standard display brightness or volume keys, **Then** OpenStage routes those adjustments smoothly to the external monitor with a clear minimal visual level indicator, and restores standard OS key routing immediately when disabled.
3. **Given** the user wants lower brightness than the monitor's physical 0% hardware floor (such as late-night wind-down), **When** they apply deep software dimming or choose a warm eye-care preset (for example, Daylight, Evening Warm, Night Candle), **Then** OpenStage blends the safe click-through dimming/warmth layer smoothly across the selected display(s) without interfering with mouse clicks or permanently altering display calibration.
4. **Given** the user switches between favorite logical resolutions or crisp scaling modes on a connected display, **When** they choose a preset, **Then** the display switches cleanly and offers a brief revert countdown if the resolution looks wrong, preventing unusable screen states.
5. **Given** a secondary external monitor disconnects and later reconnects (or wakes from sleep), **When** the topology returns, **Then** OpenStage preserves and restores the user's preferred monitor arrangement, nicknames, safe-area insets, and active scaling preset without scattering Stage windows across unintended screens.
6. **Given** an external display does not respond to hardware control queries (or hardware control is disabled in its on-screen menu), **When** the user adjusts brightness or applies presets, **Then** OpenStage displays a concise, helpful status message and falls back automatically to smooth software dimming with zero app freeze or error loop.

---

### User Story 4 - Focus Intelligence: Visual Spotlight, 3-Second Breadcrumbs & Stage Principles (Priority: P2)

As a knowledge worker juggling multiple project workspaces, I want gentle cognitive tools that lower visual distraction during Deep Work and eliminate attention residue when switching Stages—without nagging or interrupting my typing flow.

**Why this priority**: Research on attention residue and implementation intentions shows that tiny, well-timed context cues cut task-switching cost dramatically and help users stick to personal rules (like investment discipline or deep-coding boundaries) during high-pressure moments.

**Independent Test**: Enable Visual Spotlight and start a Deep Work session, confirming the active window remains crisp while inactive windows softly dim. Switch away from a Stage after saving a one-line breadcrumb note, hover over that Stage's tab to verify the breadcrumb tooltip, and switch back. Configure up to 3 principles and a soft daily time budget for a Stage and verify the calm entry card and soft budget indicator appear when entering that Stage.

**Acceptance Scenarios**:

1. **Given** Visual Spotlight is enabled and a Deep Work Shield session is active, **When** the user focuses a window, **Then** all other visible windows receive a gentle ~20% translucent dimming veil (click-through and non-blocking) so the active window stands out effortlessly; disabling Spotlight, ending Deep Work, or switching out of focus removes the veil cleanly.
2. **Given** the user wants to leave a quick mental anchor before switching Stages, **When** they trigger the 3-second Stage-Switch Breadcrumb input (including CJK IME composition without premature submit) and save a single short line (for example, "Fixing checkout edge case line 42"), **Then** the note persists locally, appears calmly on that Stage's tab tooltip, and can be cleared or replaced in one click when returning.
3. **Given** the user configures a Stage's Principles & Soft Time Budget (up to 3 short personal rules and an optional daily soft duration budget), **When** they switch into that Stage for the first time in a session (or exceed the soft daily budget), **Then** a non-blocking dismissible banner displays the principles or gentle time-budget reminder without locking the user out of the Stage.
4. **Given** the system reduced-motion accessibility setting is enabled, **When** Spotlight dimming, breadcrumb cards, or principle banners appear or dismiss, **Then** transitions occur smoothly via minimal opacity changes or instantly without jarring animation.

---

### User Story 5 - Offline Ambient Soundscape Synthesizer (Priority: P2)

As someone who works better with consistent masking audio during deep focus, I want built-in offline ambient soundscapes—Pink Noise, Brown Noise, and Gentle Rain—that fade in when Deep Work starts and fade out smoothly when it ends, without streaming from the internet or opening a browser tab.

**Why this priority**: Continuous low-frequency acoustic masking reduces sudden environmental distraction while avoiding the lyrics/recommendation rabbit holes of streaming music apps.

**Independent Test**: Preview each soundscape (Pink Noise, Brown Noise, Gentle Rain) with volume control, enable auto-play during Deep Work, start and stop a Deep Work session to confirm smooth fade-in and fade-out, and verify clean mutual coordination when Sleep breathing audio starts.

**Acceptance Scenarios**:

1. **Given** the user opens the Soundscape controls inside Daily Rhythm / Deep Work settings or the quick menu, **When** they select Pink Noise, Brown Noise, or Gentle Rain and press Play, **Then** OpenStage generates continuous, click-free audio entirely offline with an adjustable volume slider (`0–100%`).
2. **Given** "Auto-play soundscape during Deep Work" is enabled, **When** a Deep Work session begins, **Then** the chosen soundscape fades in softly over a few seconds and fades out smoothly when Deep Work completes or is stopped manually.
3. **Given** the user enters a Sleep block and triggers the breathing audio pacer or local sleep audio track, **When** Sleep audio begins, **Then** any daytime Deep Work soundscape fades out automatically so overlapping audio streams never clash.
4. **Given** the Mac has no audio output device available (or audio is muted), **When** soundscape playback is requested, **Then** OpenStage skips playback gracefully without crashing, stalling, or displaying intrusive error dialogs.

---

### User Story 6 - Local 4-Axis Habit Radar, Calm Theme Unlocks & 15-Second Daily Wrap-Up Card (Priority: P2)

As a solo founder trying to stay strong, focused, and consistent over months, I want a lightweight, zero-cloud visual summary of my physical movement, deep focus, eye care, and rhythm habits—paired with calm unlockable curtain color palettes and a 15-second evening Daily Wrap-Up card—so healthy routines feel rewarding and evenings end with genuine psychological closure.

**Why this priority**: Purely restrictive rules cause fatigue over time. Positive feedback grounded in real daily consistency (plus a crisp end-of-day completion card) reinforces identity-based habits without social pressure, leaderboards, or cloud tracking.

**Independent Test**: Record sample exercise snacks, a completed Deep Work session, an eye-care break, and a compliant sleep cycle; open the 4-Axis Habit Radar and confirm accurate scores and streaks; verify unlocking a calm curtain theme palette when streak thresholds are met and applying it to the curtain preview; trigger and preview the 15-second Daily Wrap-Up card showing focus time, Stage distribution, exercise reps, and today's win.

**Acceptance Scenarios**:

1. **Given** the user opens the Trends & Habits view, **When** local history is evaluated, **Then** a clean 4-axis radar chart and compact streak counters display the last 7 days across four pillars: **Body** (Exercise Snacks), **Focus** (Deep Work completed), **Vision** (20-20-20 Eye Care breaks), and **Rhythm** (Sleep/Break compliance). Empty day-1 state displays an inviting zero-state with clear next steps.
2. **Given** the user reaches local consistency milestones (for example, default Nocturnal Amber unlocked on day 1, Alpine Aurora unlocked at 3 active days, Frost Mist unlocked at 7 active days, Deep Indigo unlocked at 14 active days), **When** they open Curtain Theme selection, **Then** unlocked palettes can be selected and previewed immediately inside the full-screen rest curtain with verified readable contrast (`>= 4.5:1`) in both dark and light appearances.
3. **Given** a Sleep block enters wind-down (or the user clicks "Preview Today's Wrap-Up"), **When** the 15-second Daily Wrap-Up card opens, **Then** it summarizes total Deep Work duration today, top Stage focus distribution, total Exercise Snack sets/reps, and today's recorded small win in a single serene card, with one-click dismiss leading naturally into the wind-down routine.
4. **Given** all habit tracking stays strictly local, **When** the user resets or exports local configuration backups, **Then** zero habit data leaves the Mac and no external account or server is ever contacted.

---

### Edge Cases

- **OS Security Boundary During Curtain**: The user presses the system lock shortcut, closes the lid, or triggers Fast User Switching while a full-screen rest curtain is displayed. OpenStage must never fight the OS lock screen, must pause auto-sleep timers cleanly when already locked, and must immediately re-cover the desktop upon unlock if the curfew block is still active.
- **Multi-Display Hot-Plug & Wake During Lock Synergy**: An external monitor is unplugged while asleep and reconnected after unlocking mid-curfew. Every newly attached display must immediately receive the active curtain, dimming layer, and restored monitor profile without orphaned windows or flicker loops.
- **External Monitor Without Hardware Control**: Displays connected over adapters that block hardware queries, or monitors with hardware control turned off in their OSD menu, must smoothly fall back to software dimming without repeated blocking retries.
- **Resolution Switch Failure**: If a user selects an unsupported or uncomfortable logical resolution preset, the display control must provide a clear revert timer (default 15 seconds) so the screen automatically restores the previous known-good mode if unconfirmed.
- **Local Phone Status Port Collision or Gateway Down**: If the preferred loopback port is already occupied or the local private gateway is unavailable, OpenStage picks a free local port (or displays a calm non-blocking warning in Settings) and never crashes or delays desktop rhythm enforcement.
- **Privacy on Phone Status Page**: The phone status page and JSON snapshot must never expose private shutdown notes, night brain-dump text, Stage names marked private, or window titles.
- **Midnight & DST Rollover**: Daily Wrap-Up totals, Stage soft time budgets, and 4-axis habit radar scores must attribute activity consistently across midnight boundaries and local timezone/DST transitions using the same cycle-day rules as Daily Rhythm.
- **CJK IME Composition Safety**: Typing Chinese, Japanese, or Korean text into the 3-second Stage-Switch Breadcrumb or Stage Principles editor must never submit or dismiss prematurely while marked text composition is active.
- **Audio Engine / Output Device Unplug**: Disconnecting headphones or Bluetooth speakers during Pink/Brown/Rain soundscape playback must degrade cleanly without audio glitches, crashes, or stuck playback toggles.
- **Dry-Run Isolation**: While Daily Rhythm Dry-Run mode is enabled, Sleep auto-lock / auto-display-sleep MUST stay disabled so first-week evaluation never locks the user out unexpectedly.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST provide an opt-in, strictly read-only **Phone Live Status** local web page (mobile-friendly and installable to a phone Home Screen) reachable through the user's existing private local-network gateway, displaying active phase, live countdown timer, Dry-Run badge, next scheduled block, and today's exercise snack sets.
- **FR-002**: System MUST provide a strictly read-only **JSON status endpoint** alongside the mobile web page so phone shortcuts, widgets, and wearables can poll the current phase, expiry timestamp, Dry-Run status, next block summary, and today's exercise snack count without exposing private journals or window titles.
- **FR-003**: Phone Live Status MUST reject all mutating/unlock requests and MUST keep zero listeners active when disabled; when enabled, it MUST bind solely to the local loopback interface and never expose traffic to the public internet.
- **FR-004**: System MUST handle port collisions gracefully for Phone Live Status and display clear connection status (running / disabled / local port / private URL / gateway warning) in Settings without blocking core OpenStage functionality.
- **FR-005**: System MUST support **keeping the display awake** during active non-sleep full-screen break curtains (configurable per block category, default ON for Exercise) and MUST reliably release that awake state on break end, snooze, early dismiss, or Safe Recovery.
- **FR-006**: System MUST support optional **automatic display sleep or standard OS screen lock** after a configurable settle delay (default OFF in Dry-Run, user-configurable `1–15` minutes, default `3` minutes in formal Sleep curfew) when the user is idle inside the Sleep curtain, pausing the delay while the user actively interacts with breathing or brain-dump tools.
- **FR-007**: System MUST observe OS lock/unlock and display wake events and **immediately re-engage active full-screen rest curtains, brightness dimming, and Stage locks** upon unlock if a formal curfew is still in progress—while cleanly reconciling and restoring normal state if the curfew ended while locked.
- **FR-008**: System MUST expose **external display hardware controls** for compatible monitors: brightness, contrast, speaker volume, and input-source switching, executed asynchronously without stalling the user interface and reporting clear unavailable/fallback states when hardware control is unsupported.
- **FR-009**: System MUST offer an optional **native keyboard brightness/volume key takeover** toggle for external monitors with a subtle on-screen level HUD, cleanly restoring standard system key handling when turned off or when no external monitor is targeted.
- **FR-010**: System MUST provide **deep software dimming** (allowing perceived luminance below the physical monitor minimum) and selectable **warm eye-care presets** (Daylight, Evening Warm, Night Candle) using click-through layers that never block pointer input or permanently mutate OS color calibration.
- **FR-011**: System MUST provide **logical resolution and crisp scaling presets** for connected displays with a 15-second unconfirmed auto-revert safety guard, plus **multi-display layout anti-drift protection** that remembers and restores monitor arrangement, nicknames, insets, and scaling presets across disconnect/reconnect and wake events.
- **FR-012**: System MUST provide a **Visual Spotlight** toggle for Deep Work Shield that keeps the focused window unobstructed while softly dimming background windows (`~20%` translucent click-through veil, adjustable or toggleable), automatically clearing when Deep Work ends or Spotlight is toggled off.
- **FR-013**: System MUST provide a **3-second Stage-Switch Breadcrumb** optional one-line note per Stage (with CJK IME composition safety), displayed calmly on the Stage's tab hover tooltip and editable or clearable in one click.
- **FR-014**: System MUST allow defining **per-Stage Principles (up to 3 short rules)** and an optional **daily soft time budget**, presenting a calm, non-blocking, dismissible reminder card on session entry or soft budget reach without locking the Stage.
- **FR-015**: System MUST include a zero-network, locally synthesized **Ambient Soundscape engine** offering Pink Noise, Brown Noise, and Gentle Rain with volume control (`0–100%`), smooth fade-in/fade-out on Deep Work start/stop, automatic pause when Sleep audio begins, and graceful handling when no output device exists.
- **FR-016**: System MUST compute a strictly local **4-Axis Habit Radar** (Body, Focus, Vision, Rhythm) and streaks over a 7-day rolling window with clear zero-state guidance on day 1 and zero cloud/network transmission.
- **FR-017**: System MUST provide **unlockable calm Curtain Theme palettes** (minimum 4 distinct palettes unlocked strictly by local consistency thresholds, with day-1 default always unlocked) that preserve `>= 4.5:1` text contrast in both dark and light appearances and can be previewed via the existing 5-mode safe preview gallery.
- **FR-018**: System MUST generate and surface a **15-second Daily Wrap-Up card** at evening Sleep wind-down (and via a one-click preview button in Settings) showing today's Deep Work duration, Stage focus distribution, Exercise Snack sets/reps, and recorded small win.
- **FR-019**: All new user-visible strings across Settings, HUDs, tooltips, mobile status page, and error messages MUST have 100% bilingual parity in English and Simplified Chinese.
- **FR-020**: All new native desktop UI MUST follow the centralized design token system, avoid nested translucent glass layers, honor reduced-motion accessibility preferences, maintain `>= 44pt` equivalent interactive hit targets, and achieve `>= 4.5:1` contrast in both dark and light modes.
- **FR-021**: All new features MUST be independently toggleable with safe defaults (Dry-Run protects against unexpected auto-lock; Phone Live Status, keyboard key takeover, auto-lock delay, Spotlight, and Soundscape auto-play default cleanly without surprising existing workflows) and MUST integrate with the existing **Safe Recovery** action.
- **FR-022**: Persisted records for all new features MUST store atomically on disk using version-tolerant backward-compatible schemas so existing Feature 003 and Feature 004 data loads cleanly without loss or silent resets.

### Key Entities

- **PhoneStatusSnapshot**: Read-only projection of live rhythm state (`phase`, `blockName`, `isDryRun`, `endsAt`, `nextBlockName`, `nextBlockStart`, `todayExerciseSets`, `updatedAt`). Contains zero journal text or private window titles.
- **CurtainLockPolicy**: Per-category display/lock coordination rules (`keepAwakeDuringBreak`, `autoActionOnSleepSettle` [none / displaySleep / lockScreen], `settleDelayMinutes`, `reCoverOnUnlock`).
- **ExternalDisplayControlState**: Per-display hardware and software state (`displayKey`, `ddcSupported`, `brightness`, `contrast`, `volume`, `inputSource`, `softwareDimOpacity`, `warmPreset`, `keyTakeoverEnabled`).
- **DisplayResolutionPreset**: Saved logical display mode (`displayKey`, `label`, `logicalWidth`, `logicalHeight`, `scaleFactor`, `refreshRate`, `isHiDPI`).
- **StageBreadcrumbNote**: Optional per-Stage continuity note (`stageID`, `noteText`, `updatedAt`).
- **StageIntentionRule**: Per-Stage principles and soft daily budget (`stageID`, `principles` [0–3 items], `softDailyBudgetMinutes`, `showOnEntry`).
- **AmbientSoundscapeSetting**: Soundscape synthesis configuration (`selectedKind` [pink / brown / rain], `volume`, `autoPlayWithDeepWork`, `fadeSeconds`).
- **HabitRadarSummary**: Computed 7-day rolling snapshot across 4 pillars (`bodyScore`, `focusScore`, `visionScore`, `rhythmScore`, `activeDaysStreak`, `longestStreak`).
- **CurtainThemePalette**: Named calm color theme (`id`, `localizationKey`, `unlockActiveDays`, `darkTokens`, `lightTokens`).
- **DailyWrapUpSummary**: End-of-day cognitive closure record (`cycleKey`, `totalDeepWorkMinutes`, `stageMinutesByID`, `exerciseSets`, `exerciseRepsSummary`, `todayOneWin`).

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Opening the private mobile status page or JSON endpoint from a phone on the same private network reflects a Mac rhythm state change within **2 seconds**, with **0** unlock controls exposed and **0** private notes leaked.
- **SC-002**: During an active Exercise curtain with keep-awake enabled, the screen remains visible continuously across the break period; during a formal Sleep curtain with settle-delay sleep/lock enabled, display sleep or OS lock triggers within **±10 seconds** of the configured idle threshold; upon manual unlock mid-curfew, the full-screen curtain re-covers every connected display within **1 second**.
- **SC-003**: On a compatible external monitor, adjusting brightness, contrast, volume, input source, or deep software dimming reflects visibly within **500 milliseconds** without freezing the main UI; unavailable displays fall back cleanly to software dimming with **100%** stability.
- **SC-004**: Switching a display resolution preset with no confirmation reverts safely within **15 seconds (±2 seconds)**, and reconnecting a previously configured external monitor restores saved arrangement, nickname, and preset without user intervention.
- **SC-005**: Enabling Visual Spotlight during Deep Work dims background windows smoothly within **300 milliseconds** and removes dimming cleanly within **300 milliseconds** on session end or toggle-off with zero blocked clicks.
- **SC-006**: Pink Noise, Brown Noise, and Gentle Rain soundscapes play continuously with zero external network requests, zero audible clipping or startup pops, and cleanly fade out whenever Sleep audio begins.
- **SC-007**: All 4 Habit Radar axes, theme unlock milestones, and the 15-second Daily Wrap-Up card render accurately on both empty day-1 histories and populated 14-day histories, with **100%** unlocked theme palettes meeting `>= 4.5:1` contrast in both dark and light appearances.
- **SC-008**: **100%** of new user-visible strings have matching English and Simplified Chinese translations, zero warnings under strict compilation, zero regressions across existing automated unit and end-to-end test suites, and zero post-test source drift.

## Assumptions

- The user's private local-network gateway is already installed and managed externally; OpenStage only registers and deregisters its own local loopback service route without modifying the gateway's global configuration or exposing anything publicly.
- Standard macOS security boundaries prevent third-party apps from replacing, drawing interactive controls above, or intercepting unlock credentials on the OS lock screen; therefore lock-screen synergy uses keep-awake assertions, standard display sleep / OS lock triggers, and immediate post-unlock re-engagement.
- Physical external display control targets standard hardware-protocol-compliant monitors (such as the user's connected Dell UltraSharp 27); monitors without hardware protocol support automatically use software dimming.
- Lightweight virtual displays for phone-aspect remote viewing are intentionally deferred as an optional follow-up toggle pending explicit user opt-in during plan approval, keeping Wave 2 tightly focused on physical monitors.
- All habit tracking, streaks, theme unlocks, wrap-up summaries, breadcrumbs, and principles remain strictly local on the user's Mac with zero cloud sync, zero social sharing, and zero external telemetry.
- Recommended phased delivery splits implementation into 3 independently verifiable and user-accepted waves: **Wave 1** (Phone Live Status + Lock-Screen Synergy), **Wave 2** (External Display Core Control + Resolution/Anti-Drift), and **Wave 3** (Focus Intelligence + Offline Soundscapes + Habit Radar / Themes / Wrap-Up Card).

## Production Acceptance *(mandatory)*

### Scope Boundaries

- **Non-goals**:
  - Replacing, skinning, overlaying interactive controls onto, or bypassing the OS password/biometric lock screen.
  - Ultra-bright HDR/XDR luminance overdrive (conflicts with eye-care and sleep goals).
  - Low-level EDID overrides or 3D LUT hardware colorimeter calibration.
  - Cloud accounts, public web hosting, social leaderboards, or remote unlock buttons on the phone companion.
  - Window-churn / dopamine debounce detection (explicitly excluded by the user earlier).
  - Introducing any third-party package dependencies.
- **Existing baseline**:
  - Uncommitted Feature 003 (zero-flash multi-window) and Feature 004 V2.1 (daily rhythm, 5-mode safe previews, weekday pill fix, editorial curtain redesign, Developer ID signed and deployed to `/Applications/OpenStage.app`).
- **Read-only boundaries**:
  - Existing package dependency manifest (zero third-party dependencies added).
  - Existing window inventory tracking baseline file.
  - Existing private preview gateway daemon configurations and network tunnel settings (never stop, uninstall, or expose publicly).
  - All previously validated Feature 003 and Feature 004 V2.1 behaviors.

### Real User And System Verification

- **Primary journey**:
  - Wave 1: Open mobile status page and status endpoint from iPhone on private network during active Exercise/Sleep preview and formal states; test Exercise keep-awake, Sleep settle-delay display sleep/lock, and manual lock → unlock 0s curtain re-engagement.
  - Wave 2: Adjust real external monitor brightness, contrast, volume, warm preset, deep dimming, and resolution preset (confirming revert safety), then unplug/replug or wake to confirm layout restoration.
  - Wave 3: Start a Deep Work session with Visual Spotlight + Brown Noise soundscape, save a 3-second Stage breadcrumb and inspect tooltip, verify Stage principles card, inspect 4-Axis Habit Radar & unlock/preview a curtain theme, and preview the 15-second Daily Wrap-Up card.
- **Boundary journey**:
  - Empty day-1 radar/wrap-up state, maximum-length breadcrumb & principle strings (with CJK IME composition), single-display and multi-display hot-plug, 0% hardware floor + deep software dimming, loopback port already occupied, Dry-Run active blocking auto-lock.
- **Failure and recovery**:
  - External monitor DDC/CI disabled or disconnected falls back cleanly to software dimming; gateway unavailable shows non-blocking warning while desktop rhythm continues; missing audio output device skips playback cleanly; Safe Recovery releases awake assertions, restores brightness/dimming/key routing, stops soundscapes, and clears Spotlight veils.
- **Affected real artifact**:
  - Signed `/Applications/OpenStage.app` (Developer ID, never Ad-hoc), connected physical external monitor (`DELL U2725QE`), iPhone Safari / Shortcuts over private local network, macOS Lock Screen & display sleep/wake state.

### Non-Functional Acceptance

- **Reliability and data safety**: Atomic local persistence with corruption quarantine and backward-compatible decoding for all existing Feature 003 & 004 files; Safe Recovery resets every new runtime assertion and veil.
- **Security and privacy**: Phone status server binds strictly to loopback (`127.0.0.1`), enforces read-only HTTP methods (`GET`/`HEAD` only), omits private notes/window titles, emits zero public traffic, and stores zero credentials or telemetry.
- **Usability and accessibility**: Dark and light appearance parity with `>= 4.5:1` text contrast across all new settings, cards, tooltips, and unlocked curtain palettes; CJK IME marked-text protection on every new text field; `>= 44pt` equivalent hit targets; reduced-motion fallbacks; 100% EN/ZH localization parity.
- **Performance and cost**: Zero busy-polling loops; hardware display I/O runs asynchronously off the main UI thread; Spotlight veil and soundscape synthesis keep idle CPU minimal and zero memory growth across repeated start/stop cycles.

### Release Evidence And Recovery

- **Standard verification command**: Strict zero-warning compilation, full serial unit and end-to-end test suites, signed release app packaging and certificate verification, localized string syntax & parity checks, and automated GateHarness evidence checks (`gate test` + `gate check`).
- **Real-runtime evidence**: Live `/Applications/OpenStage.app` PID & clean error log check, Developer ID signature verification, external monitor read/write check, private network mobile status response screenshot/output, and manual lock/unlock recovery verification.
- **Rollout and rollback**: Phased across 3 independently shippable waves; every capability ships behind its own explicit toggle and Dry-Run protection; disabling a toggle or triggering Safe Recovery immediately restores normal system display, key, audio, and stage state without deleting user history.
- **Independent review**: A freshly launched independent reviewer agent must inspect all changes and re-run build/test verification for each wave, closing all P0–P3 findings before requesting user acceptance per wave.

### Requirement Traceability

| Requirement | Acceptance test | Real evidence | Owner |
|---|---|---|---|
| FR-001 | Mobile status HTML rendering & live phase projection unit/integration tests | iPhone Safari screenshot & Home Screen check over private network | Wave 1 Impl + User |
| FR-002 | JSON status endpoint schema & privacy exclusion unit tests | Real HTTP JSON output check from private network endpoint | Wave 1 Impl |
| FR-003 | Read-only method rejection (POST/PUT/DELETE) & disabled zero-listener tests | Loopback bind & method rejection log | Wave 1 Impl |
| FR-004 | Port-collision auto-fallback & gateway-unavailable fail-open tests | Settings status indicator check | Wave 1 Impl |
| FR-005 | Awake-assertion lifecycle tests across start/snooze/dismiss/end/recovery | Live Exercise break screen-stay-awake check | Wave 1 Impl + User |
| FR-006 | Sleep settle-delay timer, interaction-pause & Dry-Run suppression tests | Timed Sleep curtain display-sleep/lock verification | Wave 1 Impl + User |
| FR-007 | OS lock/unlock & wake reconciliation unit/E2E tests | Real manual lock/unlock re-cover timing check | Wave 1 Impl + User |
| FR-008 | Hardware brightness/contrast/volume/input packet & fallback tests | Live `DELL U2725QE` adjustment verification | Wave 2 Impl + User |
| FR-009 | Brightness/volume key takeover & clean release unit/integration tests | Live keyboard key adjustment test on external monitor | Wave 2 Impl + User |
| FR-010 | Deep software dimming & warm preset click-through overlay tests | Multi-display dark/warm click-through check | Wave 2 Impl + User |
| FR-011 | Resolution preset auto-revert timer & topology restore unit/E2E tests | Live resolution revert & reconnect layout verification | Wave 2 Impl + User |
| FR-012 | Visual Spotlight veil lifecycle & click-through tests | Live Deep Work active/background window contrast check | Wave 3 Impl + User |
| FR-013 | Stage breadcrumb persistence, tooltip display & CJK IME tests | Live Stage tab hover tooltip with Chinese text | Wave 3 Impl + User |
| FR-014 | Stage principles cap (3 rules) & soft daily time-budget tests | Live Stage entry card & dismiss check | Wave 3 Impl + User |
| FR-015 | Offline Pink/Brown/Rain synthesis, fade & Sleep-audio mutex tests | Live audio playback, fade & Sleep handoff check | Wave 3 Impl + User |
| FR-016 | 4-Axis Habit Radar scoring, day-1 empty state & midnight rollover tests | Live Trends & Habits view inspection | Wave 3 Impl + User |
| FR-017 | Theme unlock thresholds & `>= 4.5:1` contrast audit tests (dark/light) | Live Curtain Theme switching in preview gallery | Wave 3 Impl + User |
| FR-018 | Daily Wrap-Up aggregation & wind-down presentation tests | Live 15-second Daily Wrap-Up preview check | Wave 3 Impl + User |
| FR-019 | Automated EN/ZH plist lint, parity & hardcoded-string audit tests | Clean localization audit pass | All Waves |
| FR-020 | UI design-system token, glass, contrast, IME & reduced-motion audit tests | Automated audit + dark/light visual inspection | All Waves |
| FR-021 | Safe default toggle checks & Safe Recovery full reset tests | Live Safe Recovery verification | All Waves |
| FR-022 | Backward-compatible decode & atomic save/corrupt-quarantine tests | Existing Feature 003/004 data load check on launch | All Waves |
