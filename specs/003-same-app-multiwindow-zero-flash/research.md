# Research & Architectural Decisions: Universal Zero-Flash Multi-Window & Auxiliary Popup Management

**Feature**: `003-same-app-multiwindow-zero-flash`
**Date**: 2026-12-19
**Spec**: [spec.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/003-same-app-multiwindow-zero-flash/spec.md)

## Research Inputs & Live Ground Truth

Before selecting the architecture, we performed read-only runtime probes, code inspection, and a 4-voice Council review (Architect, Pragmatist, Critic, Skeptic):

1. **Host environment**: SIP-enabled macOS 14+ runtime (`SLSSetWindowAlpha(0)` and `SLSMoveWindowsToManagedSpace` blocked cross-process; `NSRunningApplication.hide()` is process-wide; host Dock `mineffect` is `genie` at ~1.1s).
2. **Active configuration**: `tabStackNewWindowPlacement` in `com.openstage.preferences.general.v1` is already `.keepFloating`, yet Stage `个人` held WeChat main (`wid=711`) and `墨问` (`wid=85029`, minimized) inside the same TabStack pane, and Stage `投资` held 3 Preview PDFs (`wid=103/104/105`, inactive ones minimized) inside one pane.
3. **Live AX attribute probe**:
   - WeChat auxiliary windows (`墨问`, articles, mini-programs) report `role=AXWindow`, `subrole=AXStandardWindow`, `id=nil`, `doc=nil`, `modal=0`, `sizeSettable=true`, `fsBtn=true`, and frequently spawn with `title=""` initially.
   - Preview PDFs report `subrole=AXDialog`, `id=PVDocumentWindow`, `doc=file:///...`.
   - Finder folders report `subrole=AXDialog`, `id=FinderWindow`.
   - Conclusion: Static AX role/subrole/button heuristics cannot reliably distinguish auxiliary popups from primary document windows.
4. **Council synthesis**: Confirmed **方案 A** (4-layer universal architecture with zero hardcoded bundle-ID whitelists and zero SIP relaxation).

---

## Decision 1 — Layer 1: Replace Same-PID TabStack `AXMinimized` With Outer-Edge Corner-Park (`FR-001`–`FR-004`)

- **Decision**: In `DragDropCoordinator.syncTabStackInactiveVisibility` (`Sources/OpenStage/App/Coordinators/DragDropCoordinator.swift#L1412`, `#L1620-1681`), when `protectedVisiblePIDs.contains(pid)` (same process owns both an active pane window and an inactive sibling tab) and corner parking is enabled (`isTabStackCornerParkEnabled`), hide the inactive sibling via `LiveWindowFrameParker.parkOffscreen(windowID:pid:originalFrame:avoidAdjacentDisplaySpill:onRejectedByClamp:)` (`Sources/OpenStage/System/Accessibility/LiveWindowFrameParker.swift#L88-206`) at `(display.maxX - 2, display.maxY - 2)` preserving its exact `size`, instead of calling `windowAccessibility.minimizeWindow`.
- **Swap ordering**: During `commitTabStackSelection` (`DragDropCoordinator.swift#L1209`), execute the visibility transition under compositor freeze (`windowSpaceBridge.freezeCompositor()`): restore the incoming tab frame and `AXRaise` **before** parking the outgoing tab. This prevents blank wallpaper frames between outgoing and incoming tabs and removes the need to trigger the 1.5s `schedulePostSamePIDMinimizeFocusSettle` loop (`DragDropCoordinator.swift#L1150`) for parked siblings.
- **Clamp rejection fallback (`FR-003`)**: When `onRejectedByClamp` fires (e.g., an app's `constrainFrameRect` refuses off-screen placement), evaluate whether the owning pane's active tab frame encloses the clamped window (`activeFrame.insetBy(dx: -1, dy: -1).contains(clampedFrame)`):
  - If covered: record in `tabStackCoveredBehindWindowIDs` and leave it stacked behind the active tab (zero Dock animation).
  - Otherwise: degrade **only** that single constrained window to `tabStackMinimizedWindowIDs` (`AXMinimized`).
- **Focus-bounce linkage (`FR-004`)**: When focus shifts to a window in `tabStackParkedWindowIDs` (via the app's own `Window` menu, `` Cmd+` ``, or external activation), immediately route through `activateTabbedPaneForWindowIfNeeded(windowID:stageID:isExplicitSelection:true)` and restore its pane frame so keyboard input and CJK IME candidate windows (`NSTextView.hasMarkedText()`) are never stranded at the screen corner.
- **Rationale**: Moving `kAXPositionAttribute` alone takes ~1–3ms with zero WindowServer Genie animation, zero extra minimized Dock tiles, and zero sidebar vibrancy bleed-through from overlapping hidden windows. Existing `LiveWindowFrameParker` already enforces unshared outer-display selection (`avoidAdjacentDisplaySpill: true`), `>= 85%` off-screen validation, and rollback on clamp rejection.
- **Existing test alignment (no weakened coverage)**:
  - `TabStackMissionControlIsolationTests` `T2`, `T6`/`T7`, and `T46` cover unclamped same-PID inactive tabs; they update to assert `tabStackParkedWindowIDs` / `retainedParkedTabWindowIDs`, `isMinimized == false`, parked outer-corner frames, and full restoration on `.native` switch and `rescueAllWindows()`.
  - `TabStackMissionControlIsolationTests` `T8` (Dock unminimize after cooldown) and `T45` (Genie 1.15s cooldown) retain exact `tabStackMinimizedWindowIDs` coverage via `enableTabStackCornerParkOverride = false`, plus new Feature `003` tests cover `FR-003` cover-behind vs. single-window minimize fallback.
  - `Round17CrashAndOverviewDragTests` `R17-7`/`R17-8` and `TabStackMissionControlIsolationTests#L1400` exercise *distinct-PID* `declineHidePIDs` (`!protectedVisiblePIDs.contains(pid)` -> `declinedHideRetryPIDs`), which remains untouched and green.
- **Alternatives considered**:
  - *Keep `AXMinimized` and shorten Dock animation via `defaults write com.apple.dock mineffect scale`*: Mutates the user's global macOS preference and still produces ~300–500ms animation flashes and minimized Dock tiles. Rejected.
  - *Z-order stacking only (no parking)*: Fails when sibling windows are wider/taller than the active tab or expose translucent vibrancy bleed-through along edges/shadows. Retained solely as the `FR-003` clamp-rejection sub-case when fully covered.
  - *`SLSSetWindowAlpha(0)`*: Blocked by SIP cross-process on macOS 14+. Used automatically only when the capability succeeds.

---

## Decision 2 — Layer 2: Stage-Departure Pre-Parking Before `app.hide()` & Cascade Spawn Rescue (`FR-005`, `FR-006`)

- **Decision**:
  1. In `LiveWindowVisibilityController.miniaturize(windowID:fallbackOriginalFrame:)` (`Sources/OpenStage/System/Accessibility/LiveWindowVisibilityController.swift#L383-520`), when `frameParker != nil` and the window is eligible to be hidden via `app.hide()` (inside `StageManager`'s compositor-frozen departure transaction), pre-park the outgoing window to `(display.maxX - 2, display.maxY - 2)` **before** invoking `driver.hideApplication(pid:)`, recording the non-parked `originalFrame` in `parkedFramesByWindowID[windowID]`.
  2. In `WindowSpaceStash.stashWindows` (`Sources/OpenStage/System/SkyLight/WindowSpaceStash.swift#L141-235`), ensure `originalFrame` resolves cleanly from non-parked sources (consulting `tabStackParkedOriginalFramesByWindowID` or saved pane bounds if the window was already parked as an inactive same-Stage tab) before writing the write-ahead entry to `WindowStashJournal`.
  3. In `LiveWindowVisibilityController.releaseAppHiddenWindowWithoutUnhiding(windowID:)` (`LiveWindowVisibilityController.swift#L873`), safely hand off or retain `parkedFramesByWindowID[windowID]` when an inactive TabStack sibling stays hidden across a Stage return, guaranteeing no window is ever unhidden while stranded off-screen.
  4. In `.windowAdded` handling (inside `StageManager`), when a brand-new `CGWindowID` appears that is neither in `stashJournal.cachedStashedWindowIDs()` nor in `tabStackParkedWindowIDs` / `retainedParkedTabWindowIDs`, and its initial frame satisfies `liveWindowFrameParker.isFrameCornerParked(window.frame)`, immediately center-rescue it at its natural `(width, height)` inside the active monitor's `safeAreaFrame` (`FR-006`).
- **Rationale**: Council critic analysis highlighted that macOS `LaunchServices` wakes a hidden process in WindowServer *before* delivering `NSWorkspace.didActivateApplicationNotification`. Post-activation concealment therefore always leaks 1–3 center-screen flash frames of inactive-Stage windows. Pre-parking before `app.hide()` ensures the OS wakes the old windows off-screen where they are invisible; restoring their recorded `originalFrame` before surfacing on Stage return preserves exact geometry and avoids polluting `NSWindowFrameAutosaveName`.
- **Alternatives considered**:
  - *Hide faster inside `handleApplicationActivated`*: Structurally impossible to beat `LaunchServices` because WindowServer composites the newly unhidden process before OpenStage receives the activation notification. Rejected.
  - *Skip `app.hide()` entirely and rely only on corner-parking for Stage departures*: Leaves hidden-Stage apps visible in `Cmd+Tab` / Mission Control and wastes GPU backing surfaces. Keeping `app.hide()` *after* pre-parking yields both zero flash and clean Mission Control isolation.

---

## Decision 3 — Layer 3: Live-PID Slot-Claim Block & Passive Retile Floating Z-Order Shield (`FR-007`–`FR-009`)

- **Decision**:
  1. **Live-PID Lineage Guard (`FR-007`)**: Add a live-process ownership check (`pidOwnsOtherLiveManagedWindow(pid:excludingWindowID:inStageID:)`) guarding `consumeRecentClosedTabSlot`, `lookupHistoricalTabSlot` (`Sources/OpenStage/App/AppContainer.swift#L1346-1384`, `#L1498-1688`), and `inPlaceSameBundleReplacement` (`Sources/OpenStage/App/Coordinators/LayoutOrchestrator.swift#L2650-2722`). Under `tabStackNewWindowPlacement == .keepFloating` (absent an explicit `.manageInLayout` override), if `pid` already owns at least one live managed window (i.e., the process did **not** exit/relaunch), block any newly spawned `CGWindowID` of that `pid` from claiming closed, historical, or replacement tab slots — even when `title == ""`. Process relaunch (`0` live windows, new `pid`) and uninitialized empty-Stage seeding (`seedUnassignedWindows && !hasExistingPaneAssignments`) remain unaffected.
  2. **Passive Retile Floating Z-Order Shield (`FR-008`, `FR-009`)**: In `LayoutOrchestrator.applyPostAnimationRaiseAndFocus` (`LayoutOrchestrator.swift#L4140-4215`) and post-switch Z-order settle checks, when `!activateFocusedTab`, suppress `AXRaise` on any tiled pane window whenever an active/focused unmanaged floating window exists on the same Stage (especially floating siblings sharing that pane window's `pid`). Explicit tab clicks (`activateFocusedTab == true`) and manual drag-to-tab-bar / split-edge docking (`ManualPopupPlacementE2ETests`) remain unchanged.
- **Rationale**: Blocking slot claims by live-PID lineage handles empty-title initial spawns and `AXStandardWindow` clones universally without per-app heuristics or fragile title matching. Shielding passive raises prevents background refreshes and sibling closes from burying floating articles, `墨问` notes, or mini-programs behind the main window.
- **Alternatives considered**:
  - *Classify popups by `AXSubrole` / `AXIdentifier` / resizable bit / window size*: Disproved by live AX probe (WeChat secondary windows are `AXStandardWindow` with `id=nil` and `fsBtn=true`, whereas Preview PDFs and Finder folders report `subrole=AXDialog`). Rejected.
  - *Delay slot claiming until title becomes non-empty*: Causes a visible resize flash when the popup later settles and still fails when titles are identical or empty. Rejected.

---

## Decision 4 — Layer 4: Zero-Whitelist Dual-Tab Compatibility (`FR-010`, `FR-011`)

- **Decision**:
  1. Delete `documentHandoffCandidateBundleIDs` and `isDocumentHandoffCandidateApp(bundleID:)` (`LayoutOrchestrator.swift#L7525-7549`, `#L7745`).
  2. **Same-Stage (`FR-010`)**: Never invoke native tab detachment on an already-visible active-Stage window; macOS native `AXTabGroup` tabs stay intact in place and keep workspace tab titles synced via `kAXTitleChangedNotification`.
  3. **Cross-Stage (`FR-011`)**: Extract native tab inspection and detachment behind an injectable `NativeWindowTabControlling` protocol in `OpenStageSystem` (`NativeWindowTabController.swift`, live calls dispatched on `axThreadRegistry.schedule(for: pid)`). Snapshot `(title, documentURL, nativeTabCount)` for all `inactivePreExistingPIDWindowIDs`, run the unified poll schedule `[0, 50, 80, 120, 180, 240, 320, 420]` universally across all apps (returning immediately when a new `CGWindowID` appears or when `nativeTabCount`, `title`, or `documentURL` mutates), detach off-screen strictly via locale-independent `kAXIdentifierAttribute == "moveTabToNewWindow:"` (no primary reliance on English/Chinese menu strings), and gracefully migrate the window to `activeStageID` + restore its pre-parked frame if `moveTabToNewWindow:` is absent or disabled.
- **Rationale**: Eliminates the 15-app hardcoded whitelist, handles non-English / non-Simplified-Chinese locales reliably, and supports both OpenStage pane tabs and macOS *Prefer tabs = Always* seamlessly across every macOS app.
- **Alternatives considered**:
  - *Expand the bundle-ID whitelist with more PDF/editor apps*: Fails for every new/internal/niche app and still breaks across non-English locales. Rejected.
  - *Always tear off native tabs even inside the active Stage*: Directly violates user requirement #3 ("both compatible and zero flash") and triggers menu-press flashes. Rejected.

---

## Decision 5 — Durable Quit & Watchdog Crash Recovery Without Polluting `cachedStashedWindowIDs()` (`FR-012`)

- **Decision**:
  - Extend `WindowStashJournalRecord` (`Sources/OpenStage/Persistence/PersistenceRecords.swift#L351`) with an additive `parkedTabEntries: [ParkedTabWindowRecord]` property decoded via `decodeIfPresent([ParkedTabWindowRecord].self, forKey: .parkedTabEntries) ?? []`, preserving `schemaVersion = 1` backward compatibility.
  - Preserve a strict invariant in `WindowStashJournal.cachedStashedWindowIDs()` (`Sources/OpenStage/Persistence/WindowStashJournal.swift#L306-309`): it MUST continue returning **only** `entries.map(\.windowID)` (inactive-Stage stashed windows), so active-Stage parked tabs are never misclassified as inactive-Stage stashed windows by `StageManager`, `AppContainer.isWindowStashedOrInactiveOnly`, or `restoreAllTabStackHiddenWindows`.
  - Add dedicated `recordParkedTabWindows(_:)`, `removeRestoredParkedTabWindows(_:)`, and `pendingParkedTabEntries()` APIs on `WindowStashJournal`.
  - Update `WatchdogEntryHandler.performRescue` (`Sources/OpenStage/App/WatchdogEntryHandler.swift#L143-255`), `AppContainer.shutdown()`, `restoreAllTabStackHiddenWindows`, and `AppContainer.rescueAllWindows()` to restore both `entries` and `parkedTabEntries` to valid on-screen frames.
- **Rationale**: Reusing the existing `POSIXFileLock`-protected write-ahead `window-stash.journal.json` guarantees atomic durability across crashes, SIGKILL, and quit recovery without introducing a second lock file or breaking legacy journal decoding.
- **Alternatives considered**:
  - *Store parked tabs inside `entries` with a flag*: Risks polluting `cachedStashedWindowIDs()` across dozens of Stage-isolation call sites. Rejected in favor of a separate sibling field.
  - *Keep parked tab coordinates only in memory*: Leaves windows stranded at `(maxX - 2, maxY - 2)` after abrupt OpenStage termination. Rejected.

---

## Existing Baseline Safeguards

- `WindowInventoryCoordinator.swift` remains **untouched** (earlier broad `markApplicationsUnhidden` changes broke ghost-tab close confirmation on Electron apps and were reverted).
- Round-2 Stage-1 WeChat `orderOut:` LaunchServices reopen fix in `StageManager.swift` and `WeChatAttachedSubwindowAdaptiveLayoutTests.swift` (`T19`–`T21`) remains completely untouched.
- Zero third-party SwiftPM dependencies; zero changes to the six-layer acyclic target graph.
