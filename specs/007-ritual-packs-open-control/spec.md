# Feature 007 Spec: Modular Ritual Packs & Open Local Control Plane

## 1. Intent & Why
OpenStage currently hardcodes Daily Rhythm reminders (sleep curfew, meals, exercise, 20-20-20 eye care, 90-min ultradian stretch) inside `DailyRhythmManager` (2,436 lines) and exposes only a narrow 9-command Unix socket CLI without event subscriptions, native UI surface APIs, or MCP integration.

Feature 007 delivers **both** requested pillars as one clean, zero-third-party-dependency vertical slice:
1. **Pillar A — Declarative Ritual & Habit Packs (`.openstagepack.json`)**: Toggleable, editable, importable/exportable life & health modules (including Kegel / 定时提肛 Pacer, Lunch, Dinner, Micro-Stretch, Hydration Pulse, 20-20-20 Eye Care) with context-aware anti-embarrassment guards and AI natural-language generation.
2. **Pillar B — Open Local Control Plane**: Extended local Unix socket CLI (`cli.sock`), real-time NDJSON event streaming bus (`events.sock`), curfew-gated native UI surface API (`notify`, `rim`, `pacer`, `pill`, `dismiss`), and a zero-dependency stdio MCP JSON-RPC 2.0 server (`OpenStage --mcp`).

## 2. Goals
- Provide 6 built-in declarative Ritual Packs (`kegel-pacer`, `lunch-break`, `dinner-break`, `micro-stretch`, `hydration-pulse`, `eye-care-2020`), all `enabled: false` initially so activation is explicit.
- Keep **Strict Sleep Curfew** as a protected kernel guardrail in `DailyRhythmManager` / `OpenStageCurfewInterlock`; surface it in the Modules tab linking to `Daily Rhythm`.
- Support context-aware triggers (`dailyTime`, `interval`, `continuousWork`, `stageTransition`, `manual`) and anti-embarrassment guards (`deferDuringMeeting`, `deferUntilStageTransition`, `scopedStageIDs`, `respectSleepCurfew`).
- Provide reusable native `LiquidGlass` / `ObsidianTheme` UI surfaces: `PacerRingOverlayController` (multi-phase ring + optional offline harmonic cue via `SleepAudioGuiding`), `SurfaceRimGlowOverlayController` (click-through multi-display rim glow), and `SurfaceCardOverlayController` (non-blocking floating card).
- Enable AI natural-language pack creation reusing `BYOAIStagingTransport` with a deterministic Chinese/English offline template parser fallback when no API key is configured.
- Expose real-time events over `events.sock` (`0600` + `getpeereid` same-UID verification, max 16 subscribers, 100-event ring buffer, non-blocking fan-out).
- Extend `OpenStage --cli` with `pack`, `ui`, and `events watch` commands, and ship `OpenStage --mcp` stdio JSON-RPC 2.0 server (15 tools, 3 resources).
- Keep `SettingsBackupDocument` backward-compatible with V1/V2 backups via optional `ritualPacks`.

## 3. Non-Goals
- No in-process dynamic code plugins (`.dylib`, WASM, embedded JS/Lua runtimes).
- No relaxing macOS Hardened Runtime or disabling library validation.
- No third-party SwiftPM dependencies.
- No remote cloud marketplace or telemetry; sharing is via local `.openstagepack.json` export/import.
- No replacing or weakening `DailyRhythmManager` Strict Sleep Curfew enforcement.

## 4. Anti-Goals
- Interrupting meetings/screen shares with private reminders when `deferDuringMeeting` is enabled.
- Allowing external scripts, packs, CLI, or MCP tools to bypass formal Sleep Curfew (must return exit code `3` / `curfew_active` or MCP `isError: true`).
- Blocking the main thread or crashing OpenStage when an event subscriber disconnects or stalls.
- Adding filler/tombstone UI copy, hardcoded RGB colors, `Color.accentColor`, or nested glass panels.

## 5. Security & Curfew Interlock Matrix
| Operation | Formal Sleep Curfew Active | Control Plane Disabled |
|---|---|---|
| `status`, `stage list`, `pack list`, `rhythm status`, `remote status` | Allowed | Allowed |
| `pack trigger`, `pack enable`, `pack disable`, `pack import` | Blocked (exit `3`, `curfew_active`) | Blocked (exit `1`, `control_plane_disabled`) |
| `ui notify`, `ui rim`, `ui pacer`, `ui pill` | Blocked (exit `3`, `curfew_active`) | Blocked (exit `1`, `control_plane_disabled`) |
| `ui dismiss` | Allowed | Allowed (clears stale surfaces) |
| `events watch` | Allowed (read-only stream) | Allowed when listening |

Note: Socket endpoints (`cli.sock`, `events.sock`) enforce `0700` parent directory (when fallback), `0600` socket mode, pre-connect `lstat`, and `getpeereid` == `geteuid()`.

## 6. Acceptance Criteria
- **Normal**: Enable/trigger built-in packs; complete pacer/card and verify local journal increments; export/import `.openstagepack.json`; generate pack via AI mock & offline parser; receive live `stage.switched` / `pack.*` NDJSON events over `events.sock`; execute all 15 MCP tools & read 3 MCP resources via `OpenStage --mcp`.
- **Boundary**: Handle 104-byte Unix `sun_path` limit; enforce 256 KB pack import limit, max 12 pacer phases, phase duration `1...120s`, cycles `1...60`, title `<= 80`, body `<= 240`, pill `<= 40`, rim duration `3...120s`, max 16 event subscribers, 100-event ring buffer, 30-day / 2,000-entry journal cap.
- **Failure / Recovery**: Corrupt `ritual-packs.json` quarantined cleanly with defaults loaded; broken pipe subscriber pruned without blocking; formal Sleep Curfew immediately clears non-sleep active surfaces and blocks external triggers; `SettingsBackup` import failure rolls back cleanly; `shutdown()` stops `events.sock`, cancels timer, dismisses overlays, and halts audio cues.
- **Non-Functional**: Swift 6 strict `-warnings-as-errors`, zero 3rd-party dylibs (`otool -L`), `en`/`zh-Hans` localization parity with zero fluff/tombstones, `Wave0To4UIDesignSystemAuditTests` compliant, `accessibilityReduceMotion` honored.

## 7. Traceability
- Persistence: `RitualPackRecords.swift`, `RitualPackStore.swift`, `AppSupportPaths.swift`, `SettingsBackup.swift` → `RitualPacksPersistenceTests.swift`
- Event Bus: `OpenStageEventBus.swift` → `OpenStageEventBusTests.swift`
- Engine & AI: `RitualPackEngine.swift`, `RitualPackAIGenerator.swift` → `RitualPackEngineAndAITests.swift`
- UI & Settings: `PacerRingOverlayController.swift`, `SurfaceRimGlowOverlayController.swift`, `SurfaceCardOverlayController.swift`, `ExtensionsSettingsPanel.swift`, `SettingsModels.swift`, `SettingsView.swift`, `SettingsViewModel.swift`, `MenuBarManager.swift`, `Localizable.strings` → `OpenStageCLIAndMCPControlPlaneTests.swift`, `Wave0To4UIDesignSystemAuditTests.swift`, `M4LocalizationAndUIPolishTests.swift`
- App Control Plane: `ExtensionsCoordinator.swift`, `OpenStageCLIServerAndClient.swift`, `OpenStageMCPServer.swift`, `OpenStageMain.swift`, `URLSchemeRouter.swift`, `URLRouteDispatcher.swift`, `LayoutOrchestrator.swift`, `AppContainer.swift` → `Feature007ExtensionsAndMCPE2ETests.swift`
