# OpenStage Development & Verification Checklist

## 1. Architecture & Open-Source Invariants

### 1.1 Scope & Toolchain Invariants
- **Clean-room GPL-3.0 architecture (`v0.0.1`)**: Zero commercial licensing, payment, DRM, activation keys, telemetry, or account login modules anywhere in source, tests, or resources.
- **Zero third-party dependencies**: `Package.swift` (`// swift-tools-version: 6.0`, `platforms: [.macOS(.v14)]`) uses only Apple native frameworks (`Foundation`, `AppKit`, `SwiftUI`, `Combine`, `Observation`, `ApplicationServices`, `Carbon`, `IOKit`, `ScreenCaptureKit`, `CoreVideo`, `ServiceManagement`, `Security`, `OSLog`, and `dlopen`/`dlsym` bridges for `SkyLight.framework` and `MultitouchSupport.framework`).
- **Bundle & URL identity**: `LSUIElement = true`, `CFBundleIdentifier = com.openstage.macos`, `CFBundleShortVersionString = 0.0.1` (`v0.0.1`), `NSPrincipalClass = NSApplication`, URL scheme `openstage://`.
- **Glass compatibility**: `NSGlassEffectView` (`@available(macOS 26.0, *)`, subviews hosted via `glassView.contentView`) with `NSVisualEffectView` fallback on macOS 14.0–15.x; avoid `effectIsInteractive` unless gated by `#available(macOS 27.0, *)`.
- **Code signing**: Prefer installed `Developer ID Application` / `Apple Development` identity; automatically fall back to Ad-hoc signing (`codesign --force --deep --sign - --options runtime --entitlements Resources/OpenStage.entitlements`) verified by `codesign --verify --deep --strict`.

### 1.2 Acyclic 6-Target SwiftPM Dependency DAG
```
OpenStagePersistence
  └─> OpenStageSystem
        └─> OpenStageLayout
              └─> OpenStageCore
                    └─> OpenStageUI
                          └─> OpenStage (@main executableTarget)
```
Test targets (`OpenStageTests`, `OpenStageE2ETests`) depend on all 6 targets and import `@testable import OpenStage`.

### 1.3 Five Experience Red Lines (Non-Negotiable)
1. **R5.1 — Per-PID AX Isolation**: Never call `AXUIElement` on the main thread or a shared queue (`AppAXThreadRegistry` dedicated per-PID threads + `AXUnresponsiveProcessCooldown` + `AXReadBudget`).
2. **R5.2 — EnhancedUI PID Lease**: Temporarily disable `AXEnhancedUserInterface` per PID via lease (`EnhancedUITransactionCoordinator`) before window mutations and unconditionally restore on exit.
3. **R5.3 — Freeze + SkyLight Stash + Watchdog**: Stage transitions batch compositor updates (`CGSDisableUpdate`/`CGSReenableUpdate`), stash hidden windows in SkyLight private spaces (with `StashDegradation` fallback), and maintain a `WindowStashWatchdog` (`posix_spawn` self-copy + `flock` lease) to rescue stashed windows after an abnormal termination.
4. **R5.4 — Mission Control / Show Desktop / Fullscreen Respect**: `DesktopExposureMonitor` and `NativeSpaceCoordinator` suspend relayout during active Mission Control, Show Desktop, or native fullscreen transitions.
5. **R5.5 — Single-Slot Animation Mailbox**: `TileAnimator` (`CVDisplayLink`) feeds `AnimationWindowWriter` through a single-slot overwriting `AnimationWriteMailbox`, never queuing stale frames.

### 1.4 Nine Interface Boundaries
1. `OpenStagePersistence` (`SchemaVersioned`, `DurableFile`, `AppSupportPaths`, `SecretStoring`/`KeychainStore`, `DefaultWindowMode`, `StageID`, `WindowID`, `DisplayFingerprint`) ↔ All Layers.
2. `TCCPermissionChecking` & `PermissionsManager` (`System/Permissions`) ↔ `App` & `UI/Onboarding`.
3. `DisplayTopologyProviding` & `MonitorSnapshot` (`System/Display`) ↔ `Layout` / `Core` / `UI`.
4. `AXClientProviding`, `AppAXThreadScheduling`, `EnhancedUILeasing` (`System/Accessibility`) ↔ `Core`.
5. `WindowFrameApplying` (`System` ↔ `Layout` bridge wired by `AppContainer`).
6. `SkyLightBridging` & `WindowSpaceStashing` (`System/SkyLight`) ↔ `Core/Stage`.
7. `ActionDispatching` (`System/Input` ↔ `AppContainer` ↔ `Core` / `UI`).
8. `DesktopExposureProviding` & `WindowThumbnailProviding` (`System/Input`, `System/Capture`) ↔ `Layout` / `Core` / `UI`.
9. `WindowLayoutEligibility` (`Layout` ↔ `Core/Rules/WindowBehaviorRules`) + `URLRouteHandling` (`AppContainer`).

### 1.5 R4 Persistence Files & Keychain Storage
Root directory: `~/Library/Application Support/OpenStage/` (injectable via `AppSupportPaths(rootURL:)`):
- `stage-store.journal.json` (`StageStoreJournal`)
- `window-stash.journal.json` + `window-stash.journal.json.lock` (`WindowStashJournal` + `flock` lease)
- `workspace-checkpoint.json` (`WorkspaceContinuityCoordinator`)
- `saved-setups/*.json` (`SavedSetupLibrary`)
- `tabbed-presets.json` (`TabbedLayoutPresetStore`)
- `snap-wheel.json` (`SnapWheelLayoutEditor` / config)
- `app-routing-rules.json` (`AppRoutingRuleStore`)
- `user-actions.json` (`UserActionLibrary`)
- `ai-prompts.json` (`AIPromptLibrary`)
- `monitor-nicknames.json`, `display-spacing.json`, `openstage.lock`, `ipc.sock`
- `UserDefaults`: lightweight user preferences (`SettingsPreferencesStore`, `ShortcutPresetStore`).
- **Keychain** (`SecretStoring` / `KeychainSecretStore`): AI API keys and sensitive secrets only (never written to plaintext JSON, backups, or logs).

### 1.6 Enumerated Feature Matrix
- **3 Window Modes**: `native`, `bentoBox`, `tabbedLayout` (`DefaultWindowMode`).
- **16 Snap Zones**: `leftHalf`, `rightHalf`, `topHalf`, `bottomHalf`, `topLeftQuarter`, `topRightQuarter`, `bottomLeftQuarter`, `bottomRightQuarter`, `leftThird`, `centerThird`, `rightThird`, `leftTwoThirds`, `rightTwoThirds`, `maximize`, `center`, `almostMaximize`.
- **65 Shortcut Actions** (`ShortcutAction`): stage switching/CRUD/pinning, window snap (16 zones), BSP tile actions (focus/swap/resize/split/auto/undo/retile), layout mode switches, bento tab navigation, switcher/snap-wheel/stages-bar/AI-staging triggers, workspace save/restore, user actions, app/window focus & close.
- **38 Trackpad Gestures** (`TrackpadGesture`): 2/3/4/5-finger swipes, pinches, rotations, TipTap left/right/middle anti-misfire gestures, edge slides, and force/tap bindings.
- **15 AI Staging Actions** (`AIStagingAction`): create/rename/close stage, move/focus/close/minimize window, set stage mode, snap window, apply bento/tabbed preset, tile split/balance, open/launch app, tile-ignore/float toggle.
- **13 Settings Panels** (`SettingsPanelID` in 4 groups, with 16 `SettingsPanelRoute` aliases): `general`, `stages`, `workspaces`, `snapWheel`, `switcher`, `bentoBox`, `tiling`, `aiStaging`, `apps` (`Routing` / `Exceptions` / `Window Rules`), `dailyRhythm`, `monitors`, `shortcuts`, `updateSupport`.
- **7 Supported Browsers** (`BrowserTabScripting`): Safari, Google Chrome, Arc, Brave, Microsoft Edge, Vivaldi, Zen / Firefox.

---

## 2. Milestone Execution & Acceptance Checklists

### M0: Engineering Foundation & Permissions Onboarding
- [x] `Package.swift` (`swift-tools-version: 6.0`, `.macOS(.v14)`, zero 3p dependencies, 6 acyclic targets + `OpenStageTests` + `OpenStageE2ETests`).
- [x] `Resources/Info.plist` (`LSUIElement = true`, `CFBundleIdentifier = com.openstage.macos`, `openstage://` URL scheme, TCC usage descriptions) & `Resources/OpenStage.entitlements` (`app-sandbox = false`, `automation.apple-events = true`).
- [x] `scripts/build_app.sh` builds `OpenStage`, assembles `build/OpenStage.app`, signs with Developer ID / Apple Development / Ad-hoc fallback, and passes `codesign --verify --deep --strict`.
- [x] `Sources/OpenStage/Persistence/`: `AppSupportPaths.swift`, `SchemaVersioned.swift`, `DurableFile.swift`, `KeychainStore.swift`, `CoreTypes.swift`.
- [x] `Sources/OpenStage/System/`: `Logging/{OpenStageLog, Signpost}.swift`, `Permissions/{TCCPermissionChecking, PermissionsManager}.swift`.
- [x] `Sources/OpenStage/Layout/Shared/LayoutTargetBootstrap.swift` & `Sources/OpenStage/Core/CoreTargetBootstrap.swift`.
- [x] `Sources/OpenStage/UI/Shared/`: `SystemGlassView.swift`, `LiquidGlassPanel.swift`, `CustomSymbolLoader.swift`.
- [x] `Sources/OpenStage/App/`: `OpenStageMain.swift`, `AppDelegate.swift`, `SingleInstanceCoordinator.swift`, `LaunchAtLoginManager.swift`, `URLSchemeRouter.swift`, `AppContainer.swift`.
- [x] `Tests/OpenStageTests/M0FoundationTests/*` & `Tests/OpenStageE2ETests/E2EStubTests.swift` pass 100% under `swift test` (33/33 M0 tests).
- [x] `swift build`, `swift test`, `./scripts/build_app.sh`, `codesign --verify --deep --strict`, and `plutil -lint` verified clean.

### M1: Multi-Display Modeling & Isolated AX Perception
- [x] `MonitorManager`, `DisplayHardwareSerialReader` (IOKit), `MonitorNicknameStore`, `SafeAreaCalculator`, `DisplaySpacingConfiguration`, `DisplayIdentifyOverlay`.
- [x] Per-PID `AppAXThread` & `AppAXThreadRegistry` (R5.1), `AXUnresponsiveProcessCooldown`, `AXReadBudget`.
- [x] `WindowAccessibility` (`_AXUIElementGetWindow`, `_AXUIElementCreateWithRemoteToken`), `EnhancedUITransactionCoordinator` PID lease (R5.2).
- [x] `WindowTracker`, `WindowInventoryCoordinator`, `AXObserverLifecycleAuthority`, event coalescing, close confirmation, `WindowFingerprint`.
- [x] `M1PerceptionTests` pass 100% (44/44 M1 tests).

### M2-Base: SkyLight Stash, Crash Rescue Watchdog & Store
- [x] `SkyLightBridge` (`dlopen`/`dlsym`), `WindowSpaceBridge`, `WindowSpaceStash`, `StashDegradation` fallback (R5.3).
- [x] `WindowStashJournal`, `WindowStashWatchdog` (`posix_spawn` self-copy + `flock` lease), `WatchdogEntryHandler` (`--watchdog`).
- [x] `NativeSpaceCoordinator` (fullscreen isolation + terminal character-grid tolerance) (R5.4).
- [x] `PersistenceRecords`, `StageStore`, `StageStoreJournal`.
- [x] `M2BaseTests` pass 100%.

### M2-Core: Stage Engine, MenuBar & StagesBar
- [x] `Stage`, `StageManager`, `StageSwitchRequestArbiter`, focus & Z-Order restoration, native fullscreen isolation.
- [x] `MenuBarManager` (`NSStatusBar`) + `StagesBarController` (hot-edge reveal, card drag-and-drop).
- [x] `M2StageEngineTests` pass 100% (35/35 M2-Core tests).

### M3: Window Modes, Snap16, BSP Tiling, Bento, Tabs & Spring Animation
- [x] `SnapEngine` (16 `SnapZone` normalized frames + gap calculation) & `SnapOverlay`.
- [x] `NativeTabGroupController` (floating tab groups).
- [x] `TileEngine` (`TileTreeRoot` / `SplitNode` / `WindowLeaf`), `AutoBSPPlanner`, `BSPInsertionOverlay`, `BSPResizeOverlay`, `BSPResizeGhostOverlay`.
- [x] `BentoPresetNode`, `TabbedLayoutPresetStore`, `BentoLayoutSolver`, `PresetPaneTabOverlay` (tab bar, tear-off/merge, Option-swap, empty-pane launcher, locked structure).
- [x] `TileAnimator` (`CVDisplayLink`), `AnimationWriteMailbox` (single-slot overwrite, R5.5), `AnimationWindowWriter`, `LayoutUndoStack`.
- [x] `WindowBehaviorRules` (float, tile-ignore, center, mixed cross-display modes).
- [x] `M3LayoutAnimationTests` pass 100% (34/34 M3 tests).

### M4-Input: Global Input, Shortcuts & Trackpad Gestures
- [x] `CarbonHotKeyManager` (`RegisterEventHotKey`), `EventTapThread` (`CGEventTapCreate` + timeout self-healing), `SymbolicHotKeyGuard` (exit restore).
- [x] 65 `ShortcutAction` + `ShortcutSuperkey` + `ShortcutPreset` + `HotkeyRouter` + `KeyRecorderView` (`UCKeyTranslate`).
- [x] `RawTrackpadGestureMonitor` (`dlopen` `MultitouchSupport.framework`), `MultitouchDeviceWatcher`, 38 `TrackpadGesture` + TipTap anti-misfire state machine.
- [x] `DragInteractionCoordinator`, `TitleBarDragDetector`, `DesktopExposureMonitor` (Mission Control / Show Desktop gating, R5.4).
- [x] `M4InputSystemTests` pass 100% (38/38 M4 tests).

### M5: SnapWheel & Switcher (ScreenCaptureKit)
- [x] `SnapWheelController`, `SnapWheelView` (multi-ring glass wheel + outer-ring anti-misfire trajectory), `SnapWheelHapticTicker`, `SnapWheelLayoutEditor`.
- [x] `SwitcherController`, `WindowThumbnailProvider` (`ScreenCaptureKit`), `⌘Tab`/`⌘\`` replacement, fuzzy search, grid/list layout, stage grouping, quick close.
- [x] `M5OverlaysSwitcherTests` pass 100% (39/39 M5 tests).

### M6: Continuity, Workspaces & 7 Browsers
- [x] `WorkspaceContinuityCoordinator`, `PreSleepTransitionGate`, `ContinuityTopologyResolver`, `DisplayHoldingStage`, `WakeRestoreUndoTransaction`.
- [x] `SavedSetupLibrary`, `WorkspaceRestoreEngine` (app launch queue, missing-display policy), `SavedSetupUndoTransaction`.
- [x] `BrowserTabScripting` (`/usr/bin/osascript` save/restore for Safari, Chrome, Arc, Brave, Edge, Vivaldi, Zen/Firefox).
- [x] `M6ContinuityWorkspaceTests` pass 100% (24/24 M6 tests).

### M7: Routing Rules, UserActions & AI Staging
- [x] `AppRoutingRuleStore`, `PopupApps`, `StageExcludedApps`, `TileIgnoredApps`.
- [x] `UserActionLibrary`, `UserActionRunner` (`openApplication`/`openFile`/`command`/`shortcut`), `UserActionProcessSupervisor`.
- [x] `AIStagingManager`, `BYOAIStagingTransport` (OpenAI/Claude/compatible, Keychain key), `AIPromptLibrary`, `@` entity mentions, 15 `AIStagingAction`, Review UI & Undo transaction.
- [x] `M7RulesActionsAITests` pass 100%.

### M8: 12 Settings Panels, Backup, URL Routes, i18n, DMG & `v0.0.1` Alignment
- [x] 12 Settings panels in 4 groups (`SettingsPanelID`, `SettingsView`, `SettingsViewModel`, `SettingsPreferencesStore`) + `SettingsWindowController` (pin-on-top, cursor-screen centering, dynamic `window.title` refresh on language switch) + merged 3-tab `Apps` (`Routing` / `Exceptions` / `Window Rules`).
- [x] `SettingsBackup` (`SettingsBackupDocument`, `SettingsBackupService`, `SettingsBackupCoordinator`) schema-versioned export/import roundtrip (`v0.0.1` default with `"1.0.0"` import compatibility) with pre-mutation strict validation, atomic rollback, `AppRoutingRuleExtraRecord` (`priority`/`role`/`subrole`) fidelity, hardened secret key/token scanning (`importDocument` & `importOrQuarantine`), and zero Keychain/ephemeral leakage.
- [x] Full `URLSchemeRouter` (`openstage://settings/apps`, `app-routing`, `exclude-apps`, `window-rules`, `?tab=`) + `ShortcutAction` + `Standard`/`European` presets + 3-track shortcuts + single-key IME-safe suppression + follow-system `⌘\``/`⌘<` + modular MenuBar (`Rescue Windows…`, `Reveal Diagnostic Log…` 10 MB rolling redacted log, `Restart OpenStage`) wired in `AppContainer` & `AppDelegate`.
- [x] `Onboarding` PermissionFlow UI (`OnboardingView`, `OnboardingViewModel`, `OnboardingWindowController`, `PostStartOnboardingView` 5-task interactive sandbox, `Resources/CustomSymbols/*.svg`, `Resources/Localizations/{en,zh-Hans}.lproj/Localizable.strings` 1044 keys with 100% parity) + `v0.0.1` alignment across `Info.plist`, fallbacks, and AI Staging follow-up/Prompt Preview/dual-region presets.
- [x] `scripts/package_dmg.sh` & `docs/HARDWARE_TCC_ACCEPTANCE.md`.
- [x] `OpenStageTests` M0–M8 unit & integration suites pass (`344/344` M0–M8 tests across 52 suites; `356/356` across 53 suites including Tier 5 hardening).

### E2E & Final Acceptance Gate
- [x] Opaque-box E2E Suite (`OpenStageE2ETests` Tiers 1–4 covering all 40 Feature Inventory items) passes 100% (`264/264` Tier 1–4 tests across 27 suites; `267/267` across 28 suites including Tier 5 E2E verification).
- [x] Tier 5 adversarial hardening (`GAP-01`..`GAP-13`, `Observation #15` overlay wiring, and R2 Reviewer Findings 1–3: `SwitcherController.refreshThumbnails` cancellation race, `StagesBarController` nonexistent-window drop rejection, and Red Line 4 overlay dismissal) implemented and verified (`356/356` `OpenStageTests` across 53 suites in 3/3 consecutive parallel runs; `267/267` `OpenStageE2ETests` across 28 suites in `--no-parallel` and default parallel).
- [x] `./scripts/build_app.sh --disable-sandbox` & `./scripts/package_dmg.sh` succeed (`build/OpenStage.app`, `build/OpenStage.dmg`); `codesign --verify --deep --strict --verbose=2`, `hdiutil verify`, and isolated `.app` smoke launch + `--watchdog` pass (`9/9`) via `./scripts/verify_e2e.sh --strict-m8 --disable-sandbox`.
- [ ] **Pre-UAT Build Status**: Interim pre-UAT deliverable verified with all automated unit, E2E, bundle, codesign, and DMG gates passing; Final Tier-5 `ZERO_GAPS` convergence & Whole-Project Forensic Audit are deferred pending user on-device validation (`docs/HARDWARE_TCC_ACCEPTANCE.md`).
