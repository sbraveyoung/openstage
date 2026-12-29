# Feature 007 Plan: 6-Layer Architecture & Verification

## 1. Module Map (Acyclic 6-Target DAG)
1. **OpenStagePersistence** (Foundation only)
   - `AppSupportPaths.swift`: `eventsSocketURL`, `ritualPacksConfigURL`, `ritualPacksJournalURL`.
   - `RitualPackRecords.swift`: DTOs, validation, built-in 6-pack templates, library/journal/export records.
   - `RitualPackStore.swift`: `RitualPackStoring` + `DurableFile` atomic store with quarantine.
   - `SettingsBackup.swift`: optional `ritualPacks: RitualPackLibraryRecord?`.
2. **OpenStageSystem**
   - `IPC/OpenStageEventBus.swift`: `OpenStageEvent`, `OpenStageEventBus` (`AF_UNIX` `0600` + `getpeereid` NDJSON server, max 16 clients, 100-event ring buffer), `OpenStageEventStreamClient`.
3. **OpenStageCore**
   - `RitualPacks/RitualPackEngine.swift`: state/scheduler/context guards/journal/import-export/external UI surface API.
   - `RitualPacks/RitualPackAIGenerator.swift`: `BYOAIStagingTransport` JSON generation helper + deterministic ZH/EN offline parser fallback.
4. **OpenStageUI**
   - `Overlays/PacerRingOverlayController.swift`: multi-phase floating pacer ring + optional `SleepAudioGuiding`.
   - `Overlays/SurfaceRimGlowOverlayController.swift`: click-through multi-display rim glow with countdown pill.
   - `Overlays/SurfaceCardOverlayController.swift`: non-blocking floating action card.
   - `Settings/Panels/ExtensionsSettingsPanel.swift`: 2-tab panel (`Modules` / `Control & MCP`), pack editor & AI generator sheets.
   - `Settings/SettingsModels.swift`, `SettingsView.swift`, `SettingsViewModel.swift`, `SettingsBackupCoordinator.swift`, `MenuBar/MenuBarManager.swift`, `Resources/Localizations/{en,zh-Hans}.lproj/Localizable.strings`.
5. **OpenStage (App)**
   - `App/Coordinators/ExtensionsCoordinator.swift`: owns store/engine/eventBus/overlays + 15s evaluation tick + AppContainer event hooks.
   - `App/CLI/OpenStageCLIServerAndClient.swift`: curfew interlock helpers + `pack`, `ui`, `events watch` commands.
   - `App/CLI/OpenStageMCPServer.swift`: zero-dep stdio JSON-RPC 2.0 MCP server (15 tools, 3 resources).
   - `App/OpenStageMain.swift`: `--mcp` entry branch.
   - `App/URLSchemeRouter.swift`, `App/Coordinators/URLRouteDispatcher.swift`, `App/Coordinators/LayoutOrchestrator.swift`: `openstage://settings/extensions` & `openstage://pack/trigger`.
   - `App/AppContainer.swift`: lifecycle wiring (`init`, `start`, `syncDailyRhythmPresentation`, `shutdown`).

## 2. Risks & Mitigations
- **Unix `sun_path` 104-byte limit**: Route `events.sock` through `UnixSocketSingleInstanceTransport.resolvedSocketURL(preferred:)`.
- **Headless test isolation**: Keep `enableCLISocketServer == false` in `AppRuntimeConfiguration.headless`; allow `eventsSocketURL` override in `AppContainer.init`.
- **Slow/dead event subscribers**: Use a dedicated serial writer queue with `SO_NOSIGPIPE` and non-blocking `O_NONBLOCK` writes; drop failing subscriber FDs immediately.
- **UI design & copy hygiene gates**: Strictly use `ObsidianTheme`, zero nested glass, zero banned words, literal `L10n.string(...)` references for every new key.

## 3. Rollback & Recovery
- All new config/journal files are isolated under `ritual-packs*.json`; legacy backups ignore missing `ritualPacks`.
- `ExtensionsCoordinator.performSafeRecovery()` and `shutdown()` clear overlays, stop audio cues, cancel timers, and close `events.sock` without touching `DailyRhythmManager` curfew lock state.

## 4. Real-App Verification Plan
1. `swift build --build-tests -Xswiftc -warnings-as-errors`
2. `swift test --no-parallel --filter "^OpenStageTests\."`
3. `swift test --no-parallel --filter "^OpenStageE2ETests\."`
4. `./scripts/build_app.sh --configuration release --disable-sandbox`
5. `codesign --verify --deep --strict build/OpenStage.app && ./scripts/verify_e2e.sh --strict-m8 --skip-dmg --skip-build`
6. Install `/Applications/OpenStage.app`, launch, and smoke-test live `--cli pack list --json`, `--cli ui rim`, `--cli ui pacer`, `--cli ui dismiss`, `--mcp` JSON-RPC handshake/tools/resources, and `openstage://settings/extensions`.
7. Independent cross-model code & verification review.
