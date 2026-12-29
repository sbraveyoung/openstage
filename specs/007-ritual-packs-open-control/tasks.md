# Feature 007 Tasks

- [x] T0: Record workspace baseline and write spec/plan/tasks under `specs/007-ritual-packs-open-control/`.
- [x] T1: `OpenStagePersistence` — `AppSupportPaths`, `RitualPackRecords`, `RitualPackStore`, `SettingsBackup`, and `RitualPacksPersistenceTests`.
- [x] T2: `OpenStageSystem` — `OpenStageEventBus`, `OpenStageEventStreamClient`, and `OpenStageEventBusTests`.
- [x] T3: `OpenStageCore` — `RitualPackEngine`, `RitualPackAIGenerator` (+ `BYOAIStagingTransport` JSON helper), and `RitualPackEngineAndAITests`.
- [x] T4: `OpenStageUI` & L10n — `PacerRingOverlayController`, `SurfaceRimGlowOverlayController`, `SurfaceCardOverlayController`, `ExtensionsSettingsPanel`, `SettingsModels`, `SettingsView`, `SettingsViewModel`, `SettingsBackupCoordinator`, `MenuBarManager`, `en`/`zh-Hans` `Localizable.strings`.
- [x] T5: `OpenStage` App — `ExtensionsCoordinator`, extended `OpenStageCLIServerAndClient` (`pack`/`ui`/`events` + curfew interlock), `OpenStageMCPServer`, `OpenStageMain`, `URLSchemeRouter`, `URLRouteDispatcher`, `LayoutOrchestrator`, `AppContainer`.
- [x] T6: Update existing panel/route count assertions & checklist; add `OpenStageCLIAndMCPControlPlaneTests` and `Feature007ExtensionsAndMCPE2ETests`.
- [x] T7: Full strict build, serial unit & E2E suites, GateHarness receipt, Release `.app` build/sign/`verify_e2e.sh`, install & live CLI/MCP smoke test, cross-model independent review.
