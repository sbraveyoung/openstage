# Contributing to OpenStage

Thank you for contributing to **OpenStage** (`https://github.com/sbraveyoung/openstage`). Please review the engineering rules, localization contracts, and mandatory live acceptance checklist below before opening a pull request.

---

## 1. Clean-Room & Licensing Rules

- **License**: All contributions are licensed under the **GNU General Public License v3.0 (GPL-3.0)** (`LICENSE`).
- **Zero Third-Party Dependencies**: `Package.swift` must use **only Apple system frameworks** (`AppKit`, `SwiftUI`, `Combine`, `ScreenCaptureKit`, `ApplicationServices`, `Carbon`, `ServiceManagement`, `OSLog`) plus dynamic `dlopen`/`dlsym` SPI wrappers in `Sources/OpenStage/System/`. Do not add SwiftPM external packages.
- **Zero Commercial / Telemetry Code**: Never introduce licensing checks, paywalls, StoreKit/Paddle hooks, accounts, hardware ID server check-ins, or telemetry/analytics SDKs.
- **Brand Hygiene**: Keep `com.openstage.macos`, `openstage://`, and `OpenStage` branding consistent. Do not introduce commercial brand strings or unverified links anywhere in `Sources/`, `Resources/`, `scripts/`, `docs/`, or `site/`.

---

## 2. Architecture & Target Dependency Rules

### 6-Target Acyclic SwiftPM Graph
Dependencies flow strictly downward; never introduce reverse or cyclic imports:

```text
OpenStagePersistence → OpenStageSystem → OpenStageLayout → OpenStageCore → OpenStageUI → OpenStage
```

### Five Experience Red Lines (`R5.1`–`R5.5`)
1. **`R5.1` Per-PID AX Isolation**: Accessibility queries/writes must run on per-PID actors/executors so one hung app never stalls other apps.
2. **`R5.2` `EnhancedUITransactionCoordinator`**: Temporarily drop `AXEnhancedUserInterface` with per-PID lease & `AXManualAccessibility` safety during frame writes.
3. **`R5.3` Compositor Freeze + SkyLight Stash + Watchdog**: Hide/show stages via private Space stashing (with graceful Alpha/hide/minimize degradation under SIP) and register stashed PIDs/WIDs with `WindowStashWatchdog`.
4. **`R5.4` `DesktopExposureMonitor`**: Pause retiling/layout mutations while Mission Control or App Exposé is active.
5. **`R5.5` `AnimationWriteMailbox`**: Coalesce per-window animation target frames in a single-slot mailbox so rapid retiles never queue stale positions.

---

## 3. Localization Parity (`en` ↔ `zh-Hans`)

- Every user-visible string in `Sources/OpenStage/UI/**/*.swift` **must** go through `L10n.string("...")`. Hardcoded SwiftUI string literals are rejected by `M4LocalizationAndUIPolishTests.zeroHardcodedUIStringLiteralsOrBrandResidue`.
- Every key added to `Resources/Localizations/en.lproj/Localizable.strings` **must** also be added identically to `Resources/Localizations/zh-Hans.lproj/Localizable.strings` with matching format specifiers (`%@`, `%d`, etc.) and zero unused keys.
- When adding/removing `Localizable.strings` keys, update the exact pinned key-count assertions in:
  - `Tests/OpenStageTests/M4LocalizationAndUIPolishTests.swift`
  - `Tests/OpenStageE2ETests/Tier4Phase2ScenarioExpansionTests.swift`
  - `Tests/OpenStageE2ETests/Phase2M4UIGlassL10nE2ETests.swift`
  - `Tests/OpenStageE2ETests/Tier4Wave3M8Tests.swift`
  - `Tests/OpenStageE2ETests/Wave3F19SettingsOnboardingTests.swift`
- When modifying `ShortcutAction.allCases`, update `Tests/OpenStageTests/M8SettingsURLI18nTests/AppContainerURLI18nAndAssetsTests.swift` to match the exact enum count.

---

## 4. Build, Test & Verification Commands

All PRs must pass warning-free compilation, tests, bundle signing, and the 9-gate E2E check:

```bash
# 1. Strict build (warnings as errors)
swift build --build-tests -Xswiftc -warnings-as-errors

# 2. Full unit & E2E test suites (never run probe_adversarial)
swift test --disable-sandbox --no-parallel -j 2 -Xswiftc -warnings-as-errors

# 3. Build & verify signed Release .app
./scripts/build_app.sh --configuration release --disable-sandbox
codesign --verify --deep --strict build/OpenStage.app

# 4. Run 9-gate bundle & clean-room verification
./scripts/verify_e2e.sh --strict-m8 --skip-build
```

If you edit `site/`, also run JS syntax checks (`node --check site/*.js`), verify zero external CDNs or broken local links, and test `site/` over HTTP (`python3 -m http.server` inside `site/`).

---

## 5. Documentation Contract

`BundleAndDocsM8Tests.swift` validates structural markers in `docs/`. When updating documentation, preserve:
- `### M0:` through `### M8:` `[x]` sections, `R5.1`–`R5.5`, and R4 persistence artifact names in `docs/DEVELOPMENT_CHECKLIST.md`.
- `TCC-*`, `DSP-*`, `TRK-*`, `SWT-*`, and `BRW-*` hardware/TCC checklist tokens in `docs/HARDWARE_TCC_ACCEPTANCE.md`.

---

## 6. Mandatory Live GUI/UX Acceptance Gate (`AGENTS.md` §2)

Unit tests and mock E2E tests verify code logic, **not** human desktop experience. Before merging any UI, input, or window-management change, build and launch `open build/OpenStage.app` and verify all 5 items on a live macOS desktop:

- [ ] **Onboarding & TCC Permissions**: Traffic-light buttons sit cleanly inside window bounds without corner clipping; Accessibility, Screen Recording, and Automation statuses auto-refresh on `NSApplication.didBecomeActiveNotification`; ad-hoc TCC reset recovery works; interactive checks show loading + clear success/failure feedback; users are never deadlocked.
- [ ] **Settings Geometry & Split Views**: Left navigation sidebar and right detail pane share identical full-window height with unified titlebar alignment; no wrapped/stacked `Picker` labels (`.labelsHidden()`).
- [ ] **Real Stage Switching & Visibility**: Switching Stage 1 → Stage 2 genuinely hides Stage 1 desktop windows (Space stash / fallback) and restores them cleanly on switch-back.
- [ ] **Layout Modes**: Switching between `Native`, `Bento Box`, and `TabStack` immediately retiles visible windows (or restores natural frames in `Native`) from Settings, Stages Bar, Menu Bar, or shortcuts.
- [ ] **Global Shortcuts, SnapWheel, Switcher & Chinese IME**: Shortcuts fire once (no Carbon + EventTap double-fire); HUD/overlays float at `level >= .popUpMenu`; clicking Switcher/StagesBar items genuinely activates and raises target windows; text/search fields activate and support macOS CJK IME (`NSTextView.hasMarkedText()`).
