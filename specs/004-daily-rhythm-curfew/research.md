# Phase 0 Research: Daily Rhythm, Stage Curfew & Sleep Wind-Down (`004-daily-rhythm-curfew`)

**Created**: 2026-12-21 | **Spec**: [spec.md](spec.md)

All technical unknowns identified during specification and hardware reconnaissance are resolved below. Zero third-party SwiftPM dependencies are required; every capability maps cleanly onto OpenStage's existing six-layer acyclic architecture and Apple system frameworks (macOS 14.0+).

---

## 1. Six-Layer Acyclic SwiftPM Architecture Placement

- **Decision**: Place new files strictly within OpenStage's existing six targets (`OpenStagePersistence → OpenStageSystem → OpenStageLayout → OpenStageCore → OpenStageUI → OpenStage`) with zero circular imports and zero third-party packages.
  - `OpenStagePersistence`: `DailyRhythmRecords.swift`, `DailyRhythmStore.swift`, additive paths in `AppSupportPaths.swift`.
  - `OpenStageSystem`: `DisplayDDCBridge.swift` (isolated Apple Silicon `IOAVService` SPI), `SystemShortcutRunner.swift`, `RemoteEntrypointController.swift`, `BreathingAudioEngine.swift`.
  - `OpenStageCore`: `DailyRhythmScheduler.swift`, `DailyRhythmManager.swift`, minimal optional `stageSwitchGuard` hook in `StageManager.swift`.
  - `OpenStageUI`: circadian tokens in `ObsidianTheme.swift`, `SettingsPanelID.dailyRhythm` in `SettingsModels.swift` / `SettingsView.swift`, `Panels/DailyRhythmSettingsPanel.swift`, `Overlays/CircadianWarmTintOverlayController.swift`, `Overlays/DailyRhythmOverlayController.swift`, `Overlays/WindDownCardController.swift`, `Overlays/MorningHandoffController.swift`, status/quit hook in `MenuBar/MenuBarManager.swift`.
  - `OpenStage` (`App/`): `SettingsPanelRoute.dailyRhythm` in `URLSchemeRouter.swift` & `URLRouteDispatcher.swift`, container & callback wiring in `AppContainer.swift` / `SettingsWiring.swift`, quit guard with system power-off pass-through in `AppDelegate.swift`.
- **Rationale**: Matches `Package.swift` and `AGENTS.md` hard rules, isolates all private SPI inside `Sources/OpenStage/System/`, and keeps domain scheduling logic purely deterministic and testable without UI or hardware.
- **Alternatives considered**:
  - Separate helper app or menu-bar daemon: Rejected — user explicitly requested building directly inside OpenStage, and a separate process would duplicate Stage locking, theme tokens, persistence, and signing.
  - Third-party SwiftPM packages (e.g., external DDC library): Rejected — violates OpenStage's zero third-party SwiftPM dependency contract.

---

## 2. Apple Silicon Hardware DDC/CI Control (`DELL U2725QE`)

- **Decision**: Implement `DisplayDDCBridge.swift` inside `Sources/OpenStage/System/Display/` using `IOKit` + `dlsym` to bind Apple Silicon's `IOAVServiceCreate`, `IOAVServiceCreateWithService`, `IOAVServiceWriteI2C`, and `IOAVServiceReadI2C` symbols (matching `SkyLightBridge.swift`'s dynamic-symbol safety pattern) behind a testable `DisplayBrightnessControlling` protocol.
  - Live host verification on 2026-12-21 confirmed `ioreg -r -c DCPAVServiceProxy -d 2` exposes `"Location" = "External"` for the connected `DELL U2725QE` (`5120 x 2880`).
  - Use standard VESA MCCS I2C slave `0x37`, sub-address `0x51`, VCP opcode `0x10` (Luminance / Brightness), XOR checksum, clamped values in `[0, maxBrightness]`, `2–3` bounded retries with `>= 40 ms` inter-packet delay on a dedicated serial background queue (never blocking `@MainActor`).
  - Persist pre-dim `DisplayBrightnessRestoreEntry` records **before** writing the first lowered brightness value so block end, Emergency Pass, or crash/reboot recovery restores the original brightness cleanly.
  - Degrade gracefully to the software click-through warm-amber dimming veil when no external `DCPAVServiceProxy` responds, when DDC/CI is off in the monitor OSD, or on built-in MacBook panels; surface an actionable OSD hint (`Others → DDC/CI = On`) plus a one-click **Test Display Dimming** action in Settings.
- **Rationale**: Zero external CLI installs (`m1ddc`/`ddcctl`/`BetterDisplay` are not installed on this Mac), zero third-party deps, safe failure isolation, and real hardware backlight dimming lowers circadian melanopic lux far better than software darkening alone.
- **Alternatives considered**:
  - Shelling out to `m1ddc` or `ddcctl`: Rejected — requires Homebrew third-party binary installation and breaks standalone zero-dependency `.app` delivery.
  - Software gamma/overlay only: Rejected as sole mechanism because `DELL U2725QE` backlight stays bright even behind a dark tint; retained as the automatic fallback and warm-spectrum layer.

---

## 3. Warm Amber Screen Veil & Multi-Display Curfew Overlay

- **Decision**: Separate two clean AppKit overlay layers using `ObsidianTheme` named circadian tokens:
  1. `CircadianWarmTintOverlayController`: non-activating, click-through (`ignoresMouseEvents = true`) `NSWindow` per display (`collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]`, `level = .floating`) rendering a subtle warm-amber low-blue-light veil during Wind-Down and Sleep without blocking input.
  2. `DailyRhythmOverlayController`: full-screen interactive desk-away `NSWindow` per connected display (`level = .popUpMenu` / above normal work windows and below system alerts) hosting block purpose, remaining time, Sleep tools (60s Guided Breathing Ring, audio toggle, local NSDR player, One-Way Night Brain-Dump, CBT-I "Can't Sleep?" card), and the high-friction Emergency Pass / Quit Guard modal.
  - Subscribe to `MonitorManager` display topology updates, `NSApplication.didChangeScreenParametersNotification`, and `NSWorkspace.didWakeNotification` to attach newly plugged monitors, resize changed displays, and tear down removed screens immediately.
- **Rationale**: Keeps Wind-Down usable while gently reducing blue light, guarantees multi-display coverage during hot-plug/wake, and respects macOS fullscreen Spaces cleanly.
- **Alternatives considered**:
  - Single monolithic window combining tint and modal: Rejected — a click-blocking window cannot tint the desktop during Wind-Down while users write their Shutdown Note or close apps.
  - Private `CGDisplaySetDisplayTransferByTable` gamma LUT mutation: Rejected — risks leaving monitors tinted after abnormal termination and fights macOS Night Shift / True Tone; an AppKit click-through window vanishes automatically if the process exits.

---

## 4. Zero-Network Procedural Audio Breathing Pacer & Local NSDR Playback

- **Decision**: Implement `BreathingAudioEngine.swift` inside `Sources/OpenStage/System/Audio/` using Apple's `AVFoundation` (`AVAudioEngine` + `AVAudioSourceNode` for procedural dual-harmonic breath cues, e.g. `196 Hz` / `293.66 Hz` amplitude-enveloped swell synchronized to inhale / top-up / exhale phases plus soft phase-transition chimes; `AVAudioPlayer` for user-selected local `.mp3`/`.m4a`/`.wav` NSDR or pink-noise tracks via `NSOpenPanel`).
  - Zero bundled media files, zero network calls, one-tap mute/stop, automatic stop on track completion, Emergency Pass, unlock, and `deinit`.
  - Wrap behind a `SleepAudioGuiding` protocol so unit tests verify lifecycle transitions headlessly without requiring audio hardware output.
- **Rationale**: Lets users close their eyes while performing Physiological Sigh or 4–6 Resonant Breathing (removing late-night eye light exposure), reuses system `AVFoundation`, and keeps repo size and privacy spotless.
- **Alternatives considered**:
  - Streaming ambient audio URLs or bundling large MP3s: Rejected — violates offline/zero-network design and bloats the app bundle.

---

## 5. Selective Remote Interactive Entrypoint Disconnection

- **Decision**: Implement `RemoteEntrypointController.swift` behind a `RemoteEntrypointControlling` protocol inside `Sources/OpenStage/System/Lifecycle/`.
  - All disconnected targets are strictly **user-selected** (no hardcoded mandatory kill list). Discovery UI reuses `InstalledApplicationCatalog` plus running `NSRunningApplication`s to suggest interactive remote/streaming GUI apps (e.g., `Orca`, `Sunshine`) while displaying a clear notice explaining that detached background daemons/offline tasks stay untouched.
  - Hard safety denylist unconditionally rejects: OpenStage's own bundle ID (`Bundle.main.bundleIdentifier`), `devgate` / `com.cua-driver.daemon` / Tailscale identifiers, and critical macOS system processes (`com.apple.finder`, `com.apple.loginwindow`, `com.apple.WindowServer`, `com.apple.dock`, `com.apple.SystemUIServer`, `com.apple.notificationcenterui`).
  - At block start: record only **currently running** selected interactive apps in `DailyRhythmRuntimeStateRecord.closedAppIdentifiers` (never mark already-closed apps for relaunch), invoke graceful `NSRunningApplication.terminate()` (never blind `SIGKILL` of unrelated process trees), and monitor `NSWorkspace.didLaunchApplicationNotification` to gently terminate relaunch attempts while enforced (paused during an active Emergency Pass).
  - For optional user-selected user-domain `launchctl` services, invoke `/bin/launchctl` via `UserActionProcessSupervisor` with discrete `arguments` arrays and never touch system-domain daemons or denylisted labels.
  - On block end or post-crash/reboot startup reconciliation past block expiry: relaunch recorded apps via `NSWorkspace.shared.openApplication(at:configuration:)` and resume recorded services; clear each ledger entry only after the restore attempt completes.
- **Rationale**: Live process recon confirmed `Orca.app` GUI and detached `Orca Agents.app` (`orca-provider-exec` → `agy`) / `orca-terminal-host` run with `ppid=1`. Quitting only the user-selected interactive GUI host breaks phone-to-agent late-night compulsion without killing overnight offline long-running tasks.
- **Alternatives considered**:
  - Forcing macOS sleep (`pmset sleepnow`) or killing Tailscale: Rejected — user explicitly chose to disconnect only remote interactive entrypoints while keeping independent offline long-running tasks alive.

---

## 6. Stage Lock Gate & Zero-Regression Wiring

- **Decision**: Add a single optional closure on `StageManager`:
  `public var stageSwitchGuard: (@MainActor (StageID, StageSwitchReason) -> Bool)?` (default `nil`).
  - Checked inside `switchToStage(_:scope:reason:)` before mutating active stage state; bypassed for internal curfew-exit transitions (using a new `.systemRecovery` / dedicated curfew fallback bypass) so OpenStage can always move the user **out** of a locked Stage into the designated Rest Stage or clean desktop.
  - Because the default is `nil`, 100% of existing StageManager tests and callers experience zero behavior change.
- **Rationale**: Protects every navigation path uniformly (hotkeys, StagesBar, MenuBar, Switcher, URL routes) with one minimal gate rather than scattering lock checks across five separate coordinators.
- **Alternatives considered**:
  - Checking curfew state inside each shortcut/UI handler individually: Rejected — easy to miss a route (e.g., `openstage://stage/switch` or Switcher) and harder to test exhaustively.

---

## 7. Quit Guard vs macOS Power-Off Safety

- **Decision**: Intercept casual quits in both `AppDelegate.applicationShouldTerminate(_:)` and `menuBarManager.onQuit`.
  - ALWAYS return `.terminateNow` immediately when `isExitingAsSecondaryInstance` is true OR `AppDelegate.isSystemPowerOffQuitEvent(NSAppleEventManager.shared().currentAppleEvent)` is true (flushing the runtime ledger cleanly before exit).
  - During an active enforced block (with no active Emergency Pass or confirmed quit override), user-initiated `Cmd+Q` / menu bar Quit returns `.terminateCancel` and presents the high-friction Quit Guard modal (60-second calm countdown + exact confirmation phrase + CJK IME marked-text protection).
- **Rationale**: Prevents accidental late-night impulse quits while guaranteeing macOS shutdown, restart, and logout are never stalled or blocked.
- **Alternatives considered**:
  - Blocking all `applicationShouldTerminate` calls unconditionally: Rejected — would hang macOS shutdown/reboot dialogs.

---

## 8. Settings Panel Registration & Existing Count-Test Parity Audit

- **Decision**: Add `SettingsPanelID.dailyRhythm` inside `SettingsSidebarGroup.automation` (preserving the 4 sidebar groups `[.core, .controls, .automation, .system]`, updating `SettingsPanelID` from `12` → `13`) and add `SettingsPanelRoute.dailyRhythm` (`openstage://settings/daily-rhythm`, updating `SettingsPanelRoute` from `15` → `16`).
- **Known Existing Snapshot-Count Tests to Update During Implementation** (verified via grep on 2026-12-21):
  1. `Tests/OpenStageTests/M2Phase3SnapWheelBehaviorTests.swift` (`SettingsPanelID.allCases.count == 12`)
  2. `Tests/OpenStageTests/M3Phase4SwitcherAndGuardTests.swift` (`SettingsPanelID.allCases.count == 12`)
  3. `Tests/OpenStageTests/M5Phase6AlignmentTests.swift` (`SettingsPanelID.allCases.count == 12`, grouped count `12`)
  4. `Tests/OpenStageTests/M8SettingsURLI18nTests/SettingsPanelsAndOnboardingTests.swift` (`SettingsPanelID.allCases.count == 12`, `SettingsPanelRoute.allCases.count == 15`)
  5. `Tests/OpenStageE2ETests/Tier3Wave3M8Tests.swift` (`SettingsPanelID.allCases.count == 12`)
  6. `Tests/OpenStageE2ETests/Wave3F19SettingsOnboardingTests.swift` (`SettingsPanelID.allCases.count == 12`, `SettingsPanelRoute.allCases.count == 15`)
- **Rationale**: Keeping Daily Rhythm as a dedicated sidebar panel provides clean discoverability for templates, gradual advance, DDC/CI testing, audio/NSDR, nudges, Shortcuts dropdown, Bedside Phone checklist, and 7-day trend without overcrowding `General` or `Stages`. Updating those exact 6 hardcoded count assertions to `13` / `16` preserves full parity invariants.
- **Alternatives considered**:
  - Hiding Daily Rhythm inside a tab of `General`: Rejected — too dense and hard to surface via `openstage://settings/daily-rhythm`.

---

## 9. Shortcuts 3-Point Runner & Bedside Phone Scrolling Defense

- **Decision**: Implement `SystemShortcutRunner.swift` reusing `UserActionProcessSupervisor` (`UserActionProcessSupervising`) for `/usr/bin/shortcuts list` and `/usr/bin/shortcuts run <shortcutName>` using discrete `arguments` arrays (never shell interpolation), `10s` bounded timeout, and non-blocking async dispatch.
  - Validate shortcut names (non-empty after trim, reject leading `-` flag injection and NUL bytes).
  - Support 3 hook slots per block (`onWindDownStartShortcutName`, `onStartShortcutName`, `onEndShortcutName`) plus a one-click **Test Shortcut** button reporting real stdout/stderr/exit status.
  - Pair with zero-smart-plug **4-layer Bedside Phone Scrolling Defense**: (1) early Wind-Down + Block Start/End Sleep Focus linkage to iPhone Personal Automation, (2) persistent 5-step interactive Bedside Phone Lockdown Checklist with copyable bilingual iPhone recipes (plus manual BenQ ScreenBar Halo warm/off cue), (3) Wind-Down card one-tap Phone Parked & Manual Lamp commitment checkboxes, and (4) Morning Check-In Phone-Free Bed tap feeding the **Phone-Free Bed Streak** in the 7-day trend.
- **Rationale**: Closes the real-world phone-in-bed loophole without requiring smart plugs, cloud accounts, or an iOS companion app. Live recon on 2026-12-21 confirmed `/usr/bin/shortcuts list` succeeds cleanly on this Mac and already lists personal shortcuts (`睡眠`, `下班提醒`, `吃褪黑素`, etc.).
- **Alternatives considered**:
  - Smart-plug integration / HomeKit SDK / Matter controller: Rejected — user explicitly chose no smart plugs; macOS Shortcuts already bridges Focus Mode and optional smart-home actions whenever a user wants them later.
  - `Process` invoking `/bin/sh -c "shortcuts run ..."`: Rejected — command injection hazard when shortcut names contain quotes or shell metacharacters.
