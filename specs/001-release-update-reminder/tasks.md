# Tasks: GitHub Release Update Awareness and In-App Reminder

**Input**: Design documents from `specs/001-release-update-reminder/`

**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/github-releases-and-ui.md`, `quickstart.md`

**Organization**: Organized by user story priority (P1 -> P2) so each increment is independently testable via strict TDD inside isolated worktree `wt-001`.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies on incomplete tasks)
- **[Story]**: User story mapping (`[US1]`, `[US2]`, `[US3]`)
- All production tasks follow the mandatory `Production Task Contract` below (Baseline -> RED -> GREEN -> REGRESSION -> REAL RUNTIME -> FINAL EVIDENCE -> DRIFT -> REVIEW -> ACCEPTANCE).

---

## Phase 1: Setup & Baseline Verification

**Purpose**: Establish isolated worktree baseline and embed build commit/timestamp metadata during packaging without mutating tracked static `Resources/Info.plist`.

- [X] T001 Verify pre-existing Dec 16 baseline files in isolated worktree `wt-001` via `swift build --build-tests -Xswiftc -warnings-as-errors` before making feature edits
- [X] T002 [P] Stamp `OSBuildCommitSHA` (`git rev-parse HEAD`) and `OSBuildTimestamp` (UTC ISO-8601) into assembled bundle Info.plist (`data-model.md` `BuildVersionStamp.commitSHA`, `BuildVersionStamp.buildTimestamp`) in `scripts/build_app.sh`

---

## Phase 2: Foundational Core & Backward-Compatible Persistence

**Purpose**: Core update domain types, comparison logic, URL allowlist, and persistence/backup extensions required across US1–US3.

**⚠️ CRITICAL**: Complete before User Story UI and integration tasks.

- [X] T003 [P] Write failing unit tests covering `SemanticVersion`, `UpdateChannel` dual-channel evaluation (`stableOnly` vs. `stableAndRollingLatest`), `BuildVersionStamp` rolling commit matching & unbundled dev fallback, draft exclusion, and `ReleaseURLValidator` host/path allowlist (`data-model.md` `UpdateChannel`, `ReleaseKind`, `SemanticVersion`, `BuildVersionStamp`, `ReleaseCandidate`) in `Tests/OpenStageTests/Updates/ReleaseComparisonAndChannelTests.swift`
- [X] T004 [P] Write failing unit tests covering `autoCheckUpdates == false` zero-network guarantee, conditional `ETag` `304 Not Modified`, Task coalescing, rate-limit/offline `UpdateCheckState` error mapping, `Skip This Version`, `Remind Me Later` 24h cooldown, `SettingsBackupDocument` legacy JSON decode + round-trip, `UpdateReminderPanel.canBecomeKey == false`, and EN/`zh-Hans` L10n parity (`data-model.md` `UpdateCheckState`, `ExtendedPreferencesRecord.*`, `SettingsBackupDocument.*`) in `Tests/OpenStageTests/Updates/UpdateReminderAndPersistenceTests.swift`
- [X] T005 Confirm RED test failure by running `swift test --no-parallel --filter "ReleaseComparison|UpdateReminder"` inside `wt-001`
- [X] T006 [P] Implement `UpdateChannel`, `ReleaseKind`, `BuildVersionStamp`, `SemanticVersion`, `ReleaseCandidate`, `UpdateCheckState`, `UpdateCheckErrorKind`, and `ReleaseURLValidator` (`data-model.md` all domain entities & `ReleaseCandidate.htmlURL` constraints) in `Sources/OpenStage/Core/Updates/UpdateModels.swift`
- [X] T007 [P] Implement `ReleaseComparisonEvaluator` (`data-model.md` comparison order: stable semver comparison, rolling `latest` SHA prefix + `publishedAt > buildTimestamp` guard, draft filtering) in `Sources/OpenStage/Core/Updates/ReleaseComparisonEvaluator.swift`
- [X] T008 Extend `SettingsBackupDocument` with optional backward-compatible `SettingsBackupDocument.updateChannelRawValue` (`String?`) and `SettingsBackupDocument.skippedUpdateIdentifier` (`String?`) via `decodeIfPresent` (`data-model.md` `SettingsBackupDocument`) in `Sources/OpenStage/Persistence/SettingsBackup.swift`
- [X] T009 Extend `SettingsPreferencesStore.ExtendedPreferencesRecord` with `updateChannelRaw`, `skippedUpdateIdentifier`, `updateRemindLaterUntilEpoch`, `cachedUpdateETag`, and `lastUpdateCheckEpoch` (`data-model.md` `ExtendedPreferencesRecord`) in `Sources/OpenStage/UI/Settings/SettingsPreferencesStore.swift`

**Checkpoint**: Core update domain models, evaluator, and persistence foundation compile and satisfy unit tests once checker/UI tasks wire in.

---

## Phase 3: User Story 1 - Automatic Background Check & Non-Intrusive Reminder (Priority: P1) 🎯 MVP

**Goal**: Enable `autoCheckUpdates`-driven background polling across `stableOnly` and `stableAndRollingLatest` channels and display a non-focus-stealing `LiquidGlassPanel` reminder card + Menu Bar indicator.

**Independent Test**: Run `ReleaseComparisonAndChannelTests` and `UpdateReminderAndPersistenceTests` verifying conditional `ETag` polling, channel selection, non-activating `UpdateReminderPanel`, and Menu Bar state updates.

- [X] T010 [US1] Implement `ReleaseHTTPFetching`, ephemeral `URLSessionReleaseFetcher`, conditional `If-None-Match` (`cachedUpdateETag`), task coalescing, deferred startup check (15s), and 24h scheduler (`contracts/github-releases-and-ui.md` §1) in `Sources/OpenStage/Core/Updates/GitHubReleaseUpdateChecker.swift`
- [X] T011 [P] [US1] Implement non-activating `UpdateReminderController` (`canBecomeKey == false`, `canBecomeMain == false`, single-layer `GlassSurface` + `ObsidianTheme` dark/light >= 4.5:1 contrast, `accessibilityReduceMotion`, `FirstMouseHostingView`) (`contracts/github-releases-and-ui.md` §3) in `Sources/OpenStage/UI/Overlays/UpdateReminderController.swift`
- [X] T012 [P] [US1] Add optional `Update Available: <displayTitle>…` and `Check for Updates…` menu items with live state binding (`contracts/github-releases-and-ui.md` §4) in `Sources/OpenStage/UI/MenuBar/MenuBarManager.swift`
- [X] T013 [US1] Integrate `ReleaseUpdateCoordinator` and `UpdateReminderController` lifecycle into `AppContainer` (respecting `.headless` test isolation so tests emit zero unmocked HTTP traffic) and trigger auto/manual checks cleanly in `Sources/OpenStage/App/AppContainer.swift`

**Checkpoint**: US1 passes automated tests for background checks, dual-channel resolution, non-activating floating reminder panel, and Menu Bar indicator.

---

## Phase 4: User Story 2 - Lightweight Browser Download, Skip Version & Remind Later (Priority: P1)

**Goal**: Deliver Option A browser handoff (`Go to Download`), persistent `Skip This Version`, and 24h `Remind Me Later` cooldown across reminder card, Menu Bar, and Settings.

**Independent Test**: Trigger update-available state in `UpdateReminderAndPersistenceTests`, exercise `Go to Download`, `Skip This Version`, `Remind Me Later`, and manual re-check behavior, and verify persisted suppression across relaunch.

- [X] T014 [US2] Wire `ReleaseCandidate.htmlURL` validation through `ReleaseURLValidator` before `NSWorkspace.shared.open`, `ExtendedPreferencesRecord.skippedUpdateIdentifier`, and `ExtendedPreferencesRecord.updateRemindLaterUntilEpoch` cooldown state transitions in `Sources/OpenStage/Core/Updates/GitHubReleaseUpdateChecker.swift` and `Sources/OpenStage/App/AppContainer.swift`
- [X] T015 [US2] Connect `UpdateReminderController` action closures (`Go to Download`, `Skip This Version`, `Remind Me Later`) and Menu Bar update action cleanly in `Sources/OpenStage/App/Coordinators/SettingsWiring.swift`

**Checkpoint**: Users can inspect updates, jump to GitHub Releases in default browser, skip specific versions persistently, or snooze reminders for 24h.

---

## Phase 5: User Story 3 - Settings Toggle, Channel Picker, Manual Check & Privacy Transparency (Priority: P2)

**Goal**: Wire `UpdateSupportSettingsPanel` controls (`autoCheckUpdates` toggle, `.labelsHidden()` channel picker, `Check for Updates…`, status/error/retry/clear-skipped row), backup export/import/reset, complete EN/`zh-Hans` L10n, and `PRIVACY.md` documentation.

**Independent Test**: Exercise SettingsViewModel update actions, verify `autoCheckUpdates == false` suppresses all background traffic, verify `SettingsBackupTests` export/import/reset fidelity, and pass EN/`zh-Hans` parity checks.

- [X] T016 [US3] Add update callback hooks & `UpdateCheckStatusSnapshot` to `SettingsCallbacks` / `SettingsModels.swift`, and expose channel, status, manual check, retry, open-download, and clear-skipped methods in `Sources/OpenStage/UI/Settings/SettingsViewModel.swift`
- [X] T017 [US3] Update backup export/import/reset handlers (`SettingsBackupDocument.updateChannelRawValue`, `SettingsBackupDocument.skippedUpdateIdentifier`, reset defaults) in `Sources/OpenStage/UI/Settings/SettingsBackupCoordinator.swift`
- [X] T018 [US3] Wire `UpdateSupportSettingsPanel` version commit display, `.labelsHidden()` channel `Picker`, `Check for Updates…` button with spinner/status/retry/open-download/clear-skipped controls using `ObsidianTheme` (`contracts/github-releases-and-ui.md` §2) in `Sources/OpenStage/UI/Settings/Panels/UpdateSupportSettingsPanel.swift` and connect callbacks in `Sources/OpenStage/App/Coordinators/SettingsWiring.swift`
- [X] T019 [P] [US3] Add all EN & `zh-Hans` localization keys (`contracts/github-releases-and-ui.md` §5) identically to `Resources/Localizations/en.lproj/Localizable.strings` and `Resources/Localizations/zh-Hans.lproj/Localizable.strings`
- [X] T020 [P] [US3] Update zero-telemetry network disclosure for opt-out GitHub Release update checks in `PRIVACY.md`

---

## Phase 6: Polish, Full Verification, Real Product Check, Independent Review & User Acceptance

- [X] T021 Verify GREEN on focused suite (`swift test --no-parallel --filter "ReleaseComparison|UpdateReminder|SettingsBackupTests|M5Phase6AlignmentTests|Phase2M4UIGlassL10nE2ETests"`) and full `swift build --build-tests -Xswiftc -warnings-as-errors` inside `wt-001`
- [x] T022 Integrate `001` onto main checkout cleanly (preserving all 39 Dec 16 files), run full serial `OpenStageTests` & `OpenStageE2ETests`, build & sign `build/OpenStage.app` via `./scripts/build_app.sh`, verify Developer ID signature (`UK7MME38H9`) + `OSBuildCommitSHA`/`OSBuildTimestamp` via `PlistBuddy`, deploy `/Applications/OpenStage.app`, capture `~/.local/bin/gate test --repo . -- swift test --no-parallel --filter "^OpenStageTests\."` receipt, and verify zero post-test source drift
- [ ] T023 Complete independent review by fresh `Reviewer-001` agent (rerunning build, tests, live `/Applications/OpenStage.app` Settings/MenuBar/overlay checks), fix all findings across all priority levels, re-verify, and obtain standalone User Acceptance #1 before closing Agent 1

---

## Production Task Contract *(mandatory)*

For every behavior-changing task above:
1. **Baseline** — Preserve all 39 Dec 16 files documented in `.harness/workspace-baseline.txt`.
2. **RED** — Write & observe failing test before production code.
3. **GREEN** — Minimal clean implementation passing focused tests.
4. **REGRESSION** — Full `swift build --build-tests -Xswiftc -warnings-as-errors` + serial `OpenStageTests` & `OpenStageE2ETests`.
5. **REAL RUNTIME** — Signed `/Applications/OpenStage.app` live launch, Settings/MenuBar/Reminder/Browser check.
6. **FINAL EVIDENCE** — GateHarness receipt, `codesign -dvvv`, `PlistBuddy`, exact exit codes & counts after last edit.
7. **DRIFT** — `.harness/changed-files.txt` matches working tree with zero post-receipt edits.
8. **REVIEW** — Fresh `Reviewer-001` audits & reruns verification gates; all P0–P3 findings resolved.
9. **ACCEPTANCE** — User explicitly accepts Agent 1 standalone before Agent 1 is closed.

## Final Delivery Gate

- [ ] All specification acceptance scenarios map to tests or real user actions.
- [ ] Normal, boundary, failure and recovery behavior have been checked.
- [ ] The project's standard build, lint, typecheck and test commands pass on the final state.
- [ ] Real product behavior and actual external state have been observed.
- [ ] Generated sources, dependencies, data safety and rollback requirements are satisfied.
- [ ] No post-test source drift or unreported unrelated modification exists.
- [ ] Independent review has rerun the gates and all findings are resolved.
- [ ] The implementation agent remains open until its separate user acceptance.
