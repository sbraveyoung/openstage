# Internal Module Contracts: Zero-Flash Multi-Window & Auxiliary Popup Management

**Feature**: `003-same-app-multiwindow-zero-flash`
**Date**: 2026-12-19
**Spec**: [spec.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/003-same-app-multiwindow-zero-flash/spec.md)

All contracts preserve the six-layer acyclic SwiftPM graph and strictly avoid third-party dependencies or hardcoded application bundle-ID whitelists.

---

## 1. `OpenStagePersistence` — `WindowStashJournal`

Source: `Sources/OpenStage/Persistence/WindowStashJournal.swift`

```swift
public func pendingParkedTabEntries() throws -> [ParkedTabWindowRecord]

public func recordParkedTabWindows(
    _ entries: [ParkedTabWindowRecord]
) throws

public func removeRestoredParkedTabWindows(
    _ windowIDs: [WindowID]
) throws
```

**Guarantees**:
- `recordParkedTabWindows(_:)` upserts by `windowID` inside the existing `POSIXFileLock`-protected `window-stash.journal.json` write-ahead file without altering `entries`, `stashSpaceID`, or `stashMethod`.
- `removeRestoredParkedTabWindows(_:)` removes restored/closed entries without modifying `entries`.
- `cachedStashedWindowIDs()` continues returning **only** `entries.map(\.windowID)`.
- `clearAll()` clears both `entries` and `parkedTabEntries`.
- Decoding a legacy v1 JSON lacking `parkedTabEntries` succeeds with `parkedTabEntries == []`.

---

## 2. `OpenStageSystem` — `NativeWindowTabControlling`

New file: `Sources/OpenStage/System/Accessibility/NativeWindowTabController.swift`

```swift
public protocol NativeWindowTabControlling: Sendable {
    func inspectNativeTabCount(
        pid: pid_t,
        windowID: WindowID
    ) async -> Int?

    func detachActiveNativeTabViaIdentifier(
        pid: pid_t
    ) async -> Bool
}
```

**Guarantees**:
- Live implementation (`LiveNativeWindowTabController`) runs strictly on `axThreadRegistry.schedule(for: pid)` with `AXUIElementSetMessagingTimeout(..., 0.25)` — never synchronous IPC on the main thread.
- `inspectNativeTabCount(pid:windowID:)` locates the window's `kAXTabGroupRole` child and returns the count of `kAXRadioButtonRole` children (or `nil` when absent/unreadable).
- `detachActiveNativeTabViaIdentifier(pid:)` checks `hasMultiTabGroup` (`radioCount >= 2`) and matches menu items strictly by locale-independent `kAXIdentifierAttribute == "moveTabToNewWindow:"` (no localized string dependency as primary selector). Returns `false` if unavailable, disabled, or `AXUIElementPerformAction` fails.
- Injectable test double in `OpenStageTests` / `OpenStageE2ETests` simulates arbitrary non-listed apps with `AXTabGroup` growth, localized/non-English menus, and missing/disabled `moveTabToNewWindow:`.

---

## 3. `OpenStageSystem` — `LiveWindowVisibilityController`

Source: `Sources/OpenStage/System/Accessibility/LiveWindowVisibilityController.swift`

**Contract for `miniaturize(windowID:fallbackOriginalFrame:)` (`FR-005`)**:
1. Capture non-parked `originalFrame` (preferring non-parked `originalFrameProvider`, then non-parked `fallbackOriginalFrame`, then non-parked live frame).
2. When `frameParker != nil` and hiding an outgoing window via `app.hide()` (not already immune):
   - Call `liveParker.parkOffscreen(windowID:pid:originalFrame:avoidAdjacentDisplaySpill:true, onRejectedByClamp:)` **before** invoking `driver.hideApplication(pid:)`.
   - Record `parkedFramesByWindowID[windowID] = originalFrame` only when not rejected and epoch still matches.
   - If clamp-rejected on an outgoing-only window, still proceed with `driver.hideApplication(pid:)` without corrupting `parkedFramesByWindowID`.
3. On `unminiaturize(windowID:fallbackOriginalFrame:)`:
   - Restore `parkedFramesByWindowID[windowID]` to the remembered non-parked coordinates **before** surfacing the window so `NSWindowFrameAutosaveName` and visible frames stay exact within `<= 1pt`.

**Contract for `releaseAppHiddenWindowWithoutUnhiding(windowID:)`**:
- When an inactive TabStack sibling stays hidden across a Stage return, release process-level `hiddenWindowsByPID` ownership while **returning or preserving** any recorded `parkedFramesByWindowID[windowID]` so the owning TabStack ledger inherits the exact original frame and never strands the window off-screen on subsequent unhide.

---

## 4. `OpenStageSystem` & `OpenStageCore` — `WindowSpaceStash` & `StageManager`

- `WindowSpaceStash.stashWindows(_:)` (`Sources/OpenStage/System/SkyLight/WindowSpaceStash.swift#L141`):
  - Resolves `originalFrame` from non-parked sources before persisting the write-ahead journal entry (never overwriting a valid saved frame with `(maxX - 2, maxY - 2)`).
- `StageManager` `.windowAdded` cascade spawn rescue (`FR-006`):
  - For any brand-new `CGWindowID` not in `stashJournal.cachedStashedWindowIDs()`, not in `tabStackParkedWindowIDs`, and not in `retainedParkedTabWindowIDs`:
    - If `liveWindowFrameParker.isFrameCornerParked(window.frame)` is `true`, compute a centered rect preserving the window's natural `(width, height)` (clamped to fit `safeAreaFrame`) inside the active monitor's `safeAreaFrame` and restore it immediately without stretching it to pane dimensions.
  - Preserves Round-2 WeChat `orderOut:` LaunchServices reopen rescue logic completely unchanged.

---

## 5. `OpenStage` — `DragDropCoordinator` & `AppContainer`

Sources:
- `Sources/OpenStage/App/Coordinators/DragDropCoordinator.swift`
- `Sources/OpenStage/App/AppContainer.swift`

**Contract for `syncTabStackInactiveVisibility(activeWindows:inactiveWindows:)` (`FR-001`–`FR-003`)**:
1. When `protectedVisiblePIDs.contains(pid)` and corner parking is enabled (`(enableTabStackCornerParkOverride ?? true) && frameParkerAvailable`):
   - **Write-ahead**: persist `ParkedTabWindowRecord` (using non-parked `originalFrame`) to `stashJournal.recordParkedTabWindows(_:)` before calling `parkOffscreen`.
   - Park via `liveWindowFrameParker.parkOffscreen(..., avoidAdjacentDisplaySpill: true, onRejectedByClamp:)`.
   - Add to `tabStackParkedWindowIDs` & `tabStackParkedOriginalFramesByWindowID`; keep `tabStackMinimizedWindowIDs` untouched and `minimizeWindow` uncalled (`0` Dock Genie animations).
   - **Clamp rejection (`FR-003`)**: if `onRejectedByClamp` fires for the current epoch:
     - Remove from `tabStackParkedWindowIDs` and `parkedTabEntries`.
     - If active tab's pane frame encloses clamped window frame (`insetBy(dx: -1, dy: -1).contains(clampedFrame)`): insert into `tabStackCoveredBehindWindowIDs` (no Dock animation).
     - Else: insert into `tabStackMinimizedWindowIDs` and call `windowAccessibility.minimizeWindow` for **only** that constrained window.
2. When `enableTabStackCornerParkOverride == false`: preserve legacy `AXMinimized` behavior (supports Dock-cooldown regression tests `T8`/`T45`).
3. **Swap ordering in `commitTabStackSelection` (`FR-002`)**:
   - Under `windowSpaceBridge.withCompositorFrozen`: first restore incoming parked tab's `originalFrame` (and remove from `tabStackParkedWindowIDs` / `parkedTabEntries`) + raise/focus incoming window, **then** park outgoing sibling tab.
   - Skip `schedulePostSamePIDMinimizeFocusSettle` when `minimizedByPID` is empty (parked siblings complete instantaneously).
4. **Query & Protection Parity**:
   - `protectedAlphaHiddenWindowIDs()` and `tabStackVisibilityLedger` include `tabStackParkedWindowIDs`.
   - `isWindowConcealedByTabStack(_:)` returns `true` for app-hidden, minimized, parked, or covered-behind windows.
   - `restoreAllTabStackHiddenWindows(synchronous:includeRetainedMinimized:)`, `AppContainer.shutdown()`, and `AppContainer.rescueAllWindows()` restore all parked tabs synchronously on quit/mode-exit and remove their `parkedTabEntries`.

---

## 6. `OpenStage` — `LayoutOrchestrator`

Source: `Sources/OpenStage/App/Coordinators/LayoutOrchestrator.swift`

1. **Parked Focus-Bounce Linkage (`FR-004`)**:
   - When `focusedWindowChanged` or `handleApplicationActivated` observes focus landing on `wid` in `tabStackParkedWindowIDs`, immediately call `activateTabbedPaneForWindowIfNeeded(windowID: wid, stageID: ownerStageID, isExplicitSelection: true)` so the window restores to pane bounds before accepting keyboard/CJK IME input.
2. **Live-PID Slot-Claim Guard (`FR-007`)**:
   - Guard `consumeRecentClosedTabSlot`, `lookupHistoricalTabSlot`, and `inPlaceSameBundleReplacement`: when `preferencesStore.tabStackNewWindowPlacement == .keepFloating`, `windowBehaviorRules.runtimeWindowBehaviorOverride(for: wid) != .manageInLayout`, and `pidOwnsOtherLiveManagedWindow(pid:excludingWindowID:inStageID:) == true`, return `nil` / skip replacement — regardless of empty `title`.
   - Uninitialized empty-Stage seeding (`seedUnassignedWindows && !hasExistingPaneAssignments`) and genuine process relaunch (`0` live windows for `pid`) remain permitted.
3. **Passive Retile Floating Z-Order Shield (`FR-008`, `FR-009`)**:
   - In `applyPostAnimationRaiseAndFocus(raiseItems:activateFocusedTab:expectedEpoch:)`: when `!activateFocusedTab`, skip `AXRaise` on any pane window that would rise above an active/focused unmanaged floating window on the same Stage (including floating siblings of the same `pid`).
   - Explicit user tab switches (`activateFocusedTab == true`) and manual drag-to-tab-bar / split-edge docking remain unchanged.
4. **Universal Zero-Whitelist Cross-Stage Handoff (`FR-010`, `FR-011`)**:
   - Remove `documentHandoffCandidateBundleIDs` and `isDocumentHandoffCandidateApp(bundleID:)`.
   - Same-Stage: never invoke `detachActiveNativeTabViaIdentifier` on active-Stage visible windows; update workspace tab title on `kAXTitleChangedNotification`.
   - Cross-Stage: snapshot `(title, documentURL, nativeTabCount)` for all `inactivePreExistingPIDWindowIDs` via `nativeWindowTabController`; apply unified poll delays `[0, 50, 80, 120, 180, 240, 320, 420]` to all apps universally; detect growth in `nativeTabCount` (or `title`/`documentURL` change) off-screen; attempt `detachActiveNativeTabViaIdentifier(pid:)`; if unavailable/disabled, migrate the window to `activeStageID` and restore its pre-parked frame.

---

## 7. `OpenStage` — `WatchdogEntryHandler`

Source: `Sources/OpenStage/App/WatchdogEntryHandler.swift`

- In `performRescue(...)`, after rescuing `record.entries`, iterate `record.parkedTabEntries`:
  - Call `restoreOriginalFrameIfValid(for: windowID, pid: pid, originalFrame: entry.originalFrame, frameParker: frameParker)`.
  - Ensure `alpha` is restored if `windowAlpha` capability is present.
  - Clear `parkedTabEntries` via `journal.removeRestoredParkedTabWindows(...)` (or `clearAll()` when both `entries` and `parkedTabEntries` succeed completely).
