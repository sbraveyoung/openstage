# Tasks: Universal Zero-Flash Multi-Window & Auxiliary Popup Management

**Input**: Design documents from `/specs/003-same-app-multiwindow-zero-flash/`

**Prerequisites**: [plan.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/003-same-app-multiwindow-zero-flash/plan.md), [spec.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/003-same-app-multiwindow-zero-flash/spec.md), [research.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/003-same-app-multiwindow-zero-flash/research.md), [data-model.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/003-same-app-multiwindow-zero-flash/data-model.md), [zero-flash-multiwindow-contract.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/003-same-app-multiwindow-zero-flash/contracts/zero-flash-multiwindow-contract.md), [quickstart.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/003-same-app-multiwindow-zero-flash/quickstart.md)

**Tests**: Mandatory strict TDD (`RED -> GREEN -> Regression`) for every behavioral change per `AGENTS.md` and `Production Task Contract`.

**Organization**: Organized by user story / approved 4-layer architecture (Batches A–E). Single writer in main checkout preserving all 15 baseline uncommitted files from `.harness/workspace-baseline-003.txt` and keeping `WindowInventoryCoordinator.swift` + Round-2 WeChat `orderOut:` logic untouched.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Disjoint files with no incomplete dependencies (note: single writer serializes writes in shared checkout).
- **[Story]**: Maps to user stories in `spec.md` (`US1`, `US2`, `US3`, `US4`).

---

## Phase 1: Setup (Baseline & Guardrails)

**Purpose**: Verify baseline integrity and read-only boundaries before making source edits.

- [x] T001 Verify `.harness/workspace-baseline-003.txt` (`main` @ `481af0f79e77313fa3f06dc397dab1f9fefd65f0`), confirm all 15 baseline entries in `.harness/changed-files.txt`, and confirm `Sources/OpenStage/Core/WindowInventory/WindowInventoryCoordinator.swift` has zero pending edits.

---

## Phase 2: Foundational — Batch A: Persistence & Watchdog Recovery (`FR-012`)

**Purpose**: Durable crash/quit tracking for active-Stage parked tabs without polluting `cachedStashedWindowIDs()`.

**Independent Test**: Legacy v1 JSON decodes with `parkedTabEntries == []`, CRUD round-trips cleanly without modifying `entries`, `cachedStashedWindowIDs()` excludes `parkedTabEntries`, and `WatchdogEntryHandler.performRescue` restores parked tabs even when `entries` is empty.

- [x] T002 Write failing Batch A unit tests (legacy v1 decode, upsert/remove isolation, `cachedStashedWindowIDs()` exclusion, `WatchdogEntryHandler` rescue with `entries == []`) in `Tests/OpenStageTests/ZeroFlashMultiWindowUnitTests.swift` and observe expected RED failure.
- [x] T003 Add `ParkedTabWindowRecord` (`ParkedTabWindowRecord.windowID`, `.pid`, `.bundleIdentifier`, `.stageID`, `.displayKey`, `.paneID`, `.originalFrame`, `.parkedAt` per `data-model.md`) and additive `WindowStashJournalRecord.parkedTabEntries` (`decodeIfPresent` backward compatible) in `Sources/OpenStage/Persistence/PersistenceRecords.swift`.
- [x] T004 Add `pendingParkedTabEntries()`, `recordParkedTabWindows(_:)`, and `removeRestoredParkedTabWindows(_:)` while keeping `cachedStashedWindowIDs()` strictly limited to `entries` and clearing both in `clearAll()` in `Sources/OpenStage/Persistence/WindowStashJournal.swift`.
- [x] T005 Update `WatchdogEntryHandler.performRescue(...)` to rescue `record.parkedTabEntries` via `restoreOriginalFrameIfValid` (including when `record.entries.isEmpty`) and clear recovered entries in `Sources/OpenStage/App/WatchdogEntryHandler.swift`.
- [x] T006 Re-run `ZeroFlashMultiWindowUnitTests` to confirm Batch A GREEN.

**Checkpoint**: Foundation ready — `WindowStashJournal` and `WatchdogEntryHandler` durably track and rescue parked tabs independently of inactive-Stage stashed windows.

---

## Phase 3: User Story 1 (P1) 🎯 MVP — Batch B: Layer 1 Same-Stage Zero-Flash Corner-Park (`FR-001`–`FR-004`, `FR-012`)

**Goal**: Eliminate Dock Genie minimize/restore animations during same-app TabStack tab switching with compositor-frozen incoming-first swap, clamp rejection fallback (`coveredBehind` / single-window `AXMinimized`), and focus-bounce restoration.

**Independent Test**: Same-PID inactive tabs park at unshared outer display corner `(maxX - 2, maxY - 2)` with zero `minimizeWindow` calls; incoming tab restores and raises before outgoing parks; clamped siblings fall back cleanly; Window menu / `` Cmd+` `` focus pulls parked sibling back; `.native` switch / `rescueAllWindows()` / `shutdown()` restore all frames within `<= 1pt`.

### Tests for User Story 1 (RED First)

- [x] T007 [US1] Add failing Batch B unit & E2E tests covering `FR-001` (corner-park zero `minimizeWindow`), `FR-002` (incoming-restore-before-outgoing-park order + no `postSamePIDMinimizeFocusTask`), `FR-003` (`coveredBehind` vs single-window `AXMinimized` clamp fallback), `FR-004` (focus bounce restores parked sibling), and `FR-012` (`.native` / `rescueAllWindows` / `shutdown` restore) in `Tests/OpenStageTests/ZeroFlashMultiWindowUnitTests.swift` and `Tests/OpenStageE2ETests/ZeroFlashMultiWindowE2ETests.swift`.

### Implementation for User Story 1 (GREEN)

- [x] T008 [US1] Add thread-safe display-bounds provider for `LiveWindowFrameParker`, `originalFrameProvider` consulting `tabStackParkedOriginalFramesByWindowID`, `TabStackVisibilityLedger.parkedWindowIDs` / `.retainedParkedWindowIDs` mirrored into `protectedAlphaHiddenWindowIDs()`, `enableTabStackCornerParkOverride`, `tabStackParkedWindowIDs`, `retainedParkedTabWindowIDs`, `tabStackParkedOriginalFramesByWindowID`, `tabStackCoveredBehindWindowIDs` (per `data-model.md`), `isWindowConcealedByTabStack(_:)`, and parked-tab cleanup/restore in `restoreTabStackAlphaAndUnhide`, `clearTabStackTrackingForUserMinimize`, `reconcileObservedConstrainedFramesIfNeeded`, `shutdown()`, and `rescueAllWindows()` in `Sources/OpenStage/App/AppContainer.swift`.
- [x] T009 [US1] Update `prepareTabStackWindowForActivation`, `commitTabStackSelection` (compositor-frozen incoming-first/outgoing-second swap; skip `schedulePostSamePIDMinimizeFocusSettle` when `minimizedByPID` is empty), `syncTabStackInactiveVisibility` (write-ahead `parkedTabEntries`, `LiveWindowFrameParker` corner-park, `FR-003` clamp fallback, `enableTabStackCornerParkOverride == false` legacy branch), and `restoreAllTabStackHiddenWindows` in `Sources/OpenStage/App/Coordinators/DragDropCoordinator.swift`.
- [x] T010 [US1] Prune parked/covered tab tracking & `parkedTabEntries` in `.windowClosed`, and force explicit restoration in `.focusedWindowChanged` when focus enters `tabStackParkedWindowIDs` (`FR-004`) in `Sources/OpenStage/App/Coordinators/SettingsWiring.swift`.
- [x] T011 [US1] Align `T2`, `T6`/`T7`, and `T46` to corner-parking assertions and pin `T8`/`T45` to `enableTabStackCornerParkOverride = false` (preserving Dock-unminimize and Genie-cooldown coverage) in `Tests/OpenStageTests/TabStackMissionControlIsolationTests.swift`.
- [x] T012 [US1] Verify Batch B tests, `TabStackMissionControlIsolationTests`, and `Round17CrashAndOverviewDragTests` pass GREEN.

**Checkpoint**: User Story 1 independently functional and verified.

---

## Phase 4: User Story 3 (P1) — Batch C: Layer 2 Stage-Departure Pre-Park & Cascade Spawn Rescue (`FR-005`, `FR-006`)

**Goal**: Pre-park eligible outgoing Stage windows before `driver.hideApplication(pid:)` so OS-level `LaunchServices` wakeups never flash old-Stage windows center-screen, preserve original frames across inactive-tab handoffs, and center-rescue new child windows spawned at parked coordinates.

**Independent Test**: `miniaturize` parks strictly before `hideApplication`; clamp-rejected pre-park rolls back without corrupting `parkedFramesByWindowID` and still hides; `releaseAppHiddenWindowWithoutUnhiding` hands off `parkedOriginalFrame` cleanly; brand-new untracked window spawned at `(maxX - 2, maxY - 2)` centers at natural size inside `safeAreaFrame`.

### Tests for User Story 3 (RED First)

- [x] T013 [US3] Add failing Batch C unit & E2E tests covering pre-park-before-`hideApplication` ordering, clamp rollback, `releaseAppHiddenWindowWithoutUnhiding` frame handoff across Stage return, and `.windowAdded` cascade spawn center rescue (`FR-005`, `FR-006`) in `Tests/OpenStageTests/ZeroFlashMultiWindowUnitTests.swift` and `Tests/OpenStageE2ETests/ZeroFlashMultiWindowE2ETests.swift`.

### Implementation for User Story 3 (GREEN)

- [x] T014 [US3] Add `parkOffscreenBeforeHide(windowID:pid:originalFrame:avoidAdjacentDisplaySpill:timeout:onRejectedByClamp:)` using bounded `axThreadRegistry` wait (Red Line 1 safe) in `Sources/OpenStage/System/Accessibility/LiveWindowFrameParker.swift`.
- [x] T015 [US3] Update `miniaturize(windowID:fallbackOriginalFrame:)` to pre-park before `driver.hideApplication(pid:)` and store `PreParkedStageWindowState.parkedFramesByWindowID` (per `data-model.md`), and update `releaseAppHiddenWindowWithoutUnhiding(windowID:)` to transfer any recorded `parkedOriginalFrame` atomically in `Sources/OpenStage/System/Accessibility/LiveWindowVisibilityController.swift`.
- [x] T016 [US3] Ensure `WindowSpaceStash.stashWindows(_:)` avoids persisting corner-parked frames when non-parked alternatives exist and forward handed-off `parkedOriginalFramesByWindowID` from `restoreWindows(..., keepHiddenInactiveTabWindowIDs:)` in `Sources/OpenStage/System/SkyLight/WindowSpaceStash.swift`.
- [x] T017 [US3] Forward handed-off `parkedOriginalFramesByWindowID` through `onHandOffHiddenInactiveTabs` (leaving Round-2 WeChat `orderOut:` logic untouched) in `Sources/OpenStage/Core/Stage/StageManager.swift` and `Sources/OpenStage/App/AppContainer.swift`, and add untracked corner-parked `.windowAdded` center rescue (`FR-006`) in `Sources/OpenStage/App/Coordinators/SettingsWiring.swift`.
- [x] T018 [US3] Verify Batch C tests, `WeChatCrossStageScreenshotFixTests`, `WeChatAttachedSubwindowAdaptiveLayoutTests`, and `M2CoreVisibilityLayoutHardeningTests` pass GREEN.

**Checkpoint**: User Story 3 independently functional and verified.

---

## Phase 5: User Story 2 (P1) — Batch D: Layer 3 Live-PID Lineage Slot-Claim Block & Floating Z-Order Shield (`FR-007`–`FR-009`)

**Goal**: Keep secondary/auxiliary windows spawned by live processes floating at their natural size above their parent window under `.keepFloating` (even when `title == ""`), prevent passive retiles from raising tiled main windows above active floating windows, and preserve manual drag-to-tab-bar docking.

**Independent Test**: Live PID spawning empty-title `AXStandardWindow` claims zero closed/historical/in-place slots; relaunch with 0 live windows reclaims its slot; 10 passive retiles never raise pane windows above focused floating sibling; manual drag onto tab bar docks and enrolls in zero-flash corner-park switching.

### Tests for User Story 2 (RED First)

- [x] T019 [US2] Add failing Batch D unit & E2E tests covering live-PID lineage slot-claim block (empty title & `AXStandardWindow`), genuine relaunch reclaim, passive vs explicit Z-order shield across 10 refreshes, and manual drag-to-tab-bar docking (`FR-007`–`FR-009`) in `Tests/OpenStageTests/ZeroFlashMultiWindowUnitTests.swift` and `Tests/OpenStageE2ETests/ZeroFlashMultiWindowE2ETests.swift`.

### Implementation for User Story 2 (GREEN)

- [x] T020 [US2] Add `pidOwnsOtherLiveManagedWindow(pid:excludingWindowID:inStageID:)` (`LiveProcessWindowLineage` per `data-model.md`) and guard `claimRecentClosedTabSlotsIfNeeded` under `.keepFloating` (absent `.manageInLayout` override) in `Sources/OpenStage/App/AppContainer.swift`.
- [x] T021 [US2] Guard `inPlaceSameBundleReplacement` and slot-claim paths inside `retileActiveStage` (preserving empty-Stage initial seeding), shield active/focused unmanaged floating windows from passive `AXRaise` in `applyPostAnimationRaiseAndFocus` (`!activateFocusedTab`), and guard `performPostSwitchTabZOrderSettleCheck` against stealing focus from focused floating windows in `Sources/OpenStage/App/Coordinators/LayoutOrchestrator.swift`.
- [x] T022 [US2] Verify Batch D tests, `ManualPopupPlacementE2ETests`, and `TabStackMissionControlIsolationTests` (`T16`, `T41`) pass GREEN.

**Checkpoint**: User Story 2 independently functional and verified.

---

## Phase 6: User Story 4 (P2) — Batch E: Layer 4 Zero-Whitelist Dual-Tab Compatibility (`FR-010`, `FR-011`)

**Goal**: Eliminate `documentHandoffCandidateBundleIDs`, keep active-Stage macOS native tabs intact in place, and universally detect/detach (or fallback-migrate) cross-Stage off-screen native tab absorptions via locale-independent `kAXIdentifierAttribute == "moveTabToNewWindow:"`.

**Independent Test**: Active-Stage native tab stays intact with zero detach calls and updated title; synthetic non-listed app `com.acme.novelreader` detects off-screen `nativeTabCount` growth, detaches via `moveTabToNewWindow:` when supported, and migrates gracefully when unsupported; zero whitelist references exist in `Sources/`.

### Tests for User Story 4 (RED First)

- [x] T023 [US4] Add failing Batch E unit & E2E tests for active-Stage native tab retention (`FR-010`), synthetic non-listed app (`com.acme.novelreader`) cross-Stage detach + fallback migration (`FR-011`), and zero-whitelist assertion in `Tests/OpenStageTests/ZeroFlashMultiWindowUnitTests.swift` and `Tests/OpenStageE2ETests/ZeroFlashMultiWindowE2ETests.swift`.

### Implementation for User Story 4 (GREEN)

- [x] T024 [US4] Create `NativeWindowTabControlling` and `LiveNativeWindowTabController` (running on `axThreadRegistry` with `0.25s` timeout, locale-independent `kAXIdentifierAttribute == "moveTabToNewWindow:"`) in `Sources/OpenStage/System/Accessibility/NativeWindowTabController.swift`.
- [x] T025 [US4] Inject `nativeWindowTabController: any NativeWindowTabControlling` in `Sources/OpenStage/App/AppContainer.swift`.
- [x] T026 [US4] Delete `documentHandoffCandidateBundleIDs`, `isDocumentHandoffCandidateApp(bundleID:)`, and inline `detachNativeWindowTabToNewWindowIfPresent(pid:)`; update `handleApplicationActivated(pid:)` to capture `NativeWindowTabSnapshot` (per `data-model.md`) for all `inactivePreExistingPIDWindowIDs`, poll uniformly across all apps (`[0, 50, 80, 120, 180, 240, 320, 420]`), handle `CrossStageNativeTabAbsorptionEvent` (`.detachedNewWindow` vs `.migratedExistingWindow` per `data-model.md`), and preserve active-Stage native tabs in place in `Sources/OpenStage/App/Coordinators/LayoutOrchestrator.swift`.
- [x] T027 [US4] Verify Batch E tests and zero-whitelist grep check pass GREEN.

**Checkpoint**: All 4 layers (`US1`–`US4`) independently functional and verified.

---

## Phase 7: Polish, Full Gates, Live Deployment & Independent Review

- [x] T028 Update `.harness/changed-files.txt` with all modified and added Feature `003` files alongside the 15 baseline files; confirm `WindowInventoryCoordinator.swift` untouched, zero `documentHandoffCandidateBundleIDs` matches in `Sources/`, and `git diff --check` clean.
- [x] T029 Run full strict build (`swift build --build-tests -Xswiftc -warnings-as-errors`), full serial E2E (`swift test --skip-build --no-parallel --filter "^OpenStageE2ETests\."`), and GateHarness full serial unit receipt (`~/.local/bin/gate test --repo "$PWD" -- swift test --skip-build --no-parallel --filter "^OpenStageTests\."`).
- [x] T030 Build Developer ID signed `build/OpenStage.app` (`./scripts/build_app.sh`), verify `codesign` (`UK7MME38H9`), quit old app, `ditto` into `/Applications/OpenStage.app`, re-verify `codesign`, relaunch, and inspect live WindowServer frames + `/usr/bin/log`.
- [x] T031 Launch fresh independent Swift reviewer subagent (`Feature 003 Independent Reviewer`) to audit full diff, rerun strict build + targeted suites + `codesign`, resolve 100% of P0–P3 findings (re-running T029–T030 and re-reviewing until `Verdict: PASS` with zero open findings), run `gate check` + `devgate sync-herdr`, and present for user acceptance (keeping reviewer open).

---

## Production Task Contract

Every behavior-changing task above executes **Baseline → RED → GREEN → REGRESSION → REAL RUNTIME → FINAL EVIDENCE → DRIFT → REVIEW → ACCEPTANCE**. No commits or pushes are performed without explicit user authorization.

## Final Delivery Gate

- [x] All specification acceptance scenarios map to tests or real user actions.
- [x] Normal, boundary, failure and recovery behavior have been checked.
- [x] The project's standard build, lint, typecheck and test commands pass on the final state.
- [x] Real product behavior and actual external state have been observed.
- [x] Generated sources, dependencies, data safety and rollback requirements are satisfied.
- [x] No post-test source drift or unreported unrelated modification exists.
- [x] Independent review has rerun the gates and all findings are resolved.
- [x] The implementation agent remains open until its separate user acceptance.
