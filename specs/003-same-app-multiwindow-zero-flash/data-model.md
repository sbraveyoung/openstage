# Data Model: Universal Zero-Flash Multi-Window & Auxiliary Popup Management

**Feature**: `003-same-app-multiwindow-zero-flash`
**Date**: 2026-12-19
**Spec**: [spec.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/003-same-app-multiwindow-zero-flash/spec.md)

All new types respect OpenStage's existing six-layer acyclic SwiftPM graph:
`OpenStagePersistence` → `OpenStageSystem` → `OpenStageLayout` → `OpenStageCore` → `OpenStageUI` → `OpenStage`.

---

## 1. `OpenStagePersistence` (`PersistenceRecords.swift`, `WindowStashJournal.swift`)

### `ParkedTabWindowRecord`

Durable record for an active-Stage same-app inactive tab currently parked at an unshared outer display corner.

| Field | Type | Validation / Invariant |
|---|---|---|
| `windowID` | `WindowID` | Non-zero `CGWindowID`; unique key within `parkedTabEntries` |
| `pid` | `pid_t` | `> 0`; owning process identifier |
| `bundleIdentifier` | `String` | Trimmed lowercase bundle ID (may be empty if unavailable) |
| `stageID` | `StageID` | Owning active Stage ID |
| `displayKey` | `String` | Stable display key of the pane's monitor |
| `paneID` | `UUID` | Owning `BentoPaneRuntimeState` identifier |
| `originalFrame` | `PersistedRect` | Finite coordinates, `width > 0`, `height > 0`, guaranteed non-parked |
| `parkedAt` | `Date` | UTC timestamp written ahead of `setWindowFrame` park mutation |

### `WindowStashJournalRecord` (Additive Extension, `schemaVersion = 1`)

| Field | Type | Default / Compatibility |
|---|---|---|
| `entries` | `[StashedWindowRecord]` | Unchanged; inactive-Stage stashed windows only |
| `parkedTabEntries` | `[ParkedTabWindowRecord]` | New additive field; `decodeIfPresent(...) ?? []` for legacy v1 JSON |

**Critical Isolation Invariant**:
- `WindowStashJournal.cachedStashedWindowIDs()` **MUST** continue returning strictly `Set(entries.map(\.windowID))`. Active-Stage parked tabs in `parkedTabEntries` MUST NOT appear in `cachedStashedWindowIDs()`.
- `WatchdogEntryHandler`, `AppContainer.shutdown()`, and `AppContainer.rescueAllWindows()` drain **both** `entries` and `parkedTabEntries` on restore/recovery.

---

## 2. `OpenStageSystem` (`NativeWindowTabController.swift`, `LiveWindowVisibilityController.swift`)

### `NativeWindowTabSnapshot`

Captured before cross-Stage document-open polling for each window in `inactivePreExistingPIDWindowIDs`.

| Field | Type | Notes |
|---|---|---|
| `windowID` | `WindowID` | Pre-existing inactive-Stage window |
| `pid` | `pid_t` | Owning process |
| `title` | `String` | Trimmed window title before handoff |
| `documentURL` | `String?` | Trimmed `AXDocument` URL before handoff |
| `nativeTabCount` | `Int?` | Radio-button count inside `AXTabGroup` (`nil` if unreadable/absent) |

### `PreParkedStageWindowState` (Inside `LiveWindowVisibilityController`)

Extends existing locked `State` in `LiveWindowVisibilityController`:

| Field | Type | Role |
|---|---|---|
| `parkedFramesByWindowID` | `[WindowID: PersistedRect]` | Non-parked coordinates saved **before** `driver.hideApplication(pid:)` |
| `actionEpochByWindowID` | `[WindowID: UInt64]` | Monotonic cancellation token guarding async park/restore/hide-retry |
| `hiddenWindowsByPID` | `[pid_t: Set<WindowID>]` | Windows hidden by process-level `app.hide()` |
| `minimizedWindows` | `Set<WindowID>` | Windows degraded to `AXMinimized` (e.g., clamp or `app.hide()` immunity) |

**Pre-Park-Before-Hide State Transitions**:

```mermaid
stateDiagram-v2
    [*] --> OnScreen: visible in departing Stage
    OnScreen --> PreParked: capture non-parked originalFrame -> parkOffscreen()
    PreParked --> PreParkedAndHidden: driver.hideApplication(pid)
    PreParked --> OnScreenClampFallback: onRejectedByClamp -> rollback + hide/minimize fallback
    PreParkedAndHidden --> Restoring: Stage return / Watchdog / quit
    Restoring --> OnScreen: restoreFrame(originalFrame) before surface / unhide
    PreParkedAndHidden --> HandedOffToTabStack: releaseAppHiddenWindowWithoutUnhiding() preserves originalFrame
```

---

## 3. `OpenStage` App Layer (`AppContainer.swift`, `DragDropCoordinator.swift`, `LayoutOrchestrator.swift`)

### `TabStackSiblingConcealmentMode`

Explicit runtime representation of how an inactive same-PID sibling tab is currently concealed:

| Case | Meaning | Tracking Set(s) |
|---|---|---|
| `parkedOffscreen(originalFrame: PersistedRect)` | Default SIP-compatible zero-animation hide at unshared outer corner | `tabStackParkedWindowIDs`, `tabStackParkedOriginalFramesByWindowID`, `journal.parkedTabEntries` |
| `coveredBehind(coveringWindowID: WindowID)` | Clamp-rejected sibling fully enclosed by active tab's frame | `tabStackCoveredBehindWindowIDs` |
| `minimizedToDock` | Clamp-rejected uncovered sibling or explicit test override (`enableTabStackCornerParkOverride == false`) | `tabStackMinimizedWindowIDs` |

### `AppContainer` TabStack Parking State

| Property | Type | Invariant |
|---|---|---|
| `enableTabStackCornerParkOverride` | `Bool?` | `nil` uses runtime default (`frameParker != nil`); `false` forces legacy `AXMinimized` (used by Dock-cooldown tests `T8`/`T45`) |
| `tabStackParkedWindowIDs` | `Set<WindowID>` | Active-Stage same-PID siblings parked off-screen; included in `tabStackVisibilityLedger` / `protectedAlphaHiddenWindowIDs()` |
| `retainedParkedTabWindowIDs` | `Set<WindowID>` | Parked same-PID tabs retained while their Stage is inactive or owning PID is app-hidden |
| `tabStackParkedOriginalFramesByWindowID` | `[WindowID: PersistedRect]` | Non-parked pane geometry recorded before parking; cleared upon restore or window close |
| `tabStackCoveredBehindWindowIDs` | `Set<WindowID>` | Clamp-rejected siblings verified enclosed by active tab frame; cleared on tab switch / `.native` / close |

### `LiveProcessWindowLineage` (Query Semantics)

Computed on `@MainActor` from `windowTracker.windows` + `stageManager` + `bentoPaneStatesByStageDisplay`:
- `pidOwnsOtherLiveManagedWindow(pid: pid_t, excludingWindowID: WindowID, inStageID: StageID?) -> Bool`
- Returns `true` when `pid > 0` owns at least one other live (still present in `windowTracker`) non-closed managed window in the Stage (or pane), excluding `excludingWindowID` and excluding windows explicitly marked `.keepFloating`.
- When `true` and `preferencesStore.tabStackNewWindowPlacement == .keepFloating` (without an explicit `.manageInLayout` override), newly spawned `CGWindowID`s of that `pid` are blocked from claiming `RecentClosedTabSlot`, `historicalTabSlot`, or `inPlaceSameBundleReplacement` — even when `title == ""`.

### `CrossStageNativeTabAbsorptionEvent`

| Field | Type | Notes |
|---|---|---|
| `windowID` | `WindowID` | Off-screen inactive-Stage window receiving absorbed tab |
| `pid` | `pid_t` | Owning process |
| `priorTitle` / `currentTitle` | `String` | Trimmed titles before/after poll |
| `priorDocumentURL` / `currentDocumentURL` | `String?` | Trimmed `AXDocument` URLs before/after poll |
| `priorNativeTabCount` / `currentNativeTabCount` | `Int?` | Radio count inside `AXTabGroup` before/after poll |
| `resolution` | `.detachedNewWindow(WindowID)` or `.migratedExistingWindow(WindowID)` | Detached via `moveTabToNewWindow:` if supported; otherwise migrates window to `activeStageID` and restores pre-parked frame |
