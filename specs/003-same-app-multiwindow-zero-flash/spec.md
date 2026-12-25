# Feature Specification: Universal Zero-Flash Multi-Window & Auxiliary Popup Management

**Feature Branch**: `main (spec pre-approval phase; existing uncommitted workspace baseline preserved)`

**Created**: 2026-12-19

**Status**: Approved (2026-12-19)

**Input**: User requirements confirmed after 4-voice Council review on 2026-12-19: (1) eliminate all screen-flashing across same-Stage tab switching, cross-Stage document opening, and Stage transitions; (2) keep secondary/auxiliary windows (e.g., WeChat articles, 墨问, mini-programs, image viewers) floating at their natural size above the main window unless manually dragged into a pane; (3) support both OpenStage pane tabs and macOS native in-window tabs for multi-document apps like Preview with zero flash; (4) ensure universal behavior across all macOS applications without hardcoded application whitelists.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Instant, Animation-Free Same-App Tab Switching Within a Workspace Pane (Priority: P1)

When multiple windows from the same application live as tabs inside a single workspace pane (for example, three PDF documents in Preview, two Finder folders, or multiple windows manually dragged into one pane), switching tabs feels instantaneous and completely calm: there are zero Dock minimize or restore animations, no extra minimized Dock tiles, no translucent sidebar bleed-through from hidden sibling windows, and no blank wallpaper flash between the outgoing tab and the incoming tab.

**Why this priority**: Same-app multi-window tab switching currently plays full-screen Dock minimize and restore animations (~1.1 seconds each under the default Genie effect) on every switch, causing the most distracting visual flash in daily work.

**Independent Test**: Place two to three windows of the same application into a single tabbed pane, switch between them repeatedly via tab bar clicks and keyboard shortcuts, and confirm zero Dock animations, zero extra minimized Dock items, seamless visual swap without exposing wallpaper, and instant keyboard focus transfer.

**Acceptance Scenarios**:

1. **Given** a workspace pane holding three tabs belonging to the same application (such as three PDF documents or two folder windows), **When** the user switches from tab 1 to tab 2 and tab 3, **Then** the incoming tab appears at the exact pane geometry and takes focus immediately before the outgoing tab leaves view, producing zero Dock minimize/restore animations and zero wallpaper flash.
2. **Given** a same-app inactive sibling tab belongs to an application that enforces strict on-screen bounds and rejects off-screen hiding, **When** that sibling becomes inactive, **Then** OpenStage gracefully keeps it hidden behind a fully covering active tab or falls back to minimizing only that constrained window so it never obstructs the active workspace.
3. **Given** an inactive same-app tab is parked off-screen and the user selects that window through the application's own Window menu or intra-app window-cycling shortcut, **When** focus shifts to that parked sibling, **Then** OpenStage automatically activates that tab inside its owning pane and pulls it back into view so keyboard input and CJK input method candidate windows never end up stranded at the screen edge.

---

### User Story 2 - Secondary & Auxiliary Windows Float Naturally Above Their Parent App Unless Manually Docked (Priority: P1)

When a running application opens a secondary or auxiliary window (such as a WeChat article, 墨问 note, mini-program, image viewer, document preview, or detached tool window) while new-window placement is set to keep floating, the new window opens and remains at its natural dimensions floating cleanly above the main application window — even when it initially appears with an empty title — until the user intentionally drags it into a workspace pane tab bar or split edge.

**Why this priority**: Auxiliary popups currently risk being captured into existing tab slots, resized abruptly to fill an entire pane, or buried behind their parent window during routine layout refreshes, causing jarring double-resize flashes and broken reading workflows.

**Independent Test**: Open a main application window inside a tabbed Stage configured to keep new windows floating, spawn secondary windows (including windows whose initial title is empty), trigger multiple sibling updates and layout refreshes, confirm every secondary window retains its natural floating size above the main window, and then manually drag one onto the pane tab bar to confirm explicit docking still succeeds.

**Acceptance Scenarios**:

1. **Given** an application already has at least one live managed window in a tabbed Stage with keep-floating placement active, **When** that application spawns a brand-new window (even with an empty initial title or standard window chrome identical to the main window), **Then** the new window does not hijack any previously closed or historical tab slot, does not stretch to fill the pane, and remains floating at its natural size above the main window.
2. **Given** one or more floating secondary windows sit visually above a tabbed main window, **When** passive layout refreshes, title updates, or unrelated sibling closes occur, **Then** OpenStage does not raise the underlying main window above any active floating window; only explicit user interaction with the main window or tab bar brings the main window forward.
3. **Given** a secondary window is floating over an active tabbed pane, **When** the user manually drags it onto the pane tab bar or an unlocked split edge, **Then** the window docks cleanly into the chosen pane or split slot and obeys zero-flash same-app tab switching from that point forward.
4. **Given** a parent window is currently parked off-screen and a newly spawned child window inherits an off-screen cascaded starting position, **When** the new floating window appears, **Then** OpenStage automatically rescues and centers it at its natural size inside the active display's visible workspace.

---

### User Story 3 - Zero-Flash Stage Transitions and Cross-Stage Document Opening (Priority: P1)

When switching away from a Stage, outgoing windows are moved to a safe unshared outer screen edge before the application is hidden, so switching between Stages stays smooth and opening a new file of that same application while working in another Stage never flashes old-Stage windows across the center of the screen. Returning to the previous Stage restores every window to its exact remembered position and size, and quitting the application or OpenStage always leaves windows at normal on-screen positions.

**Why this priority**: When macOS opens a file for an already-hidden application, it wakes that application before notifying window managers. Without preparing outgoing windows ahead of time, old-Stage windows flash across the center of the screen for one to three frames before being hidden again.

**Independent Test**: Leave one or more windows of a document app open in Stage B, switch to Stage A, double-click a new document from Finder or a chat app to launch it in Stage A, verify zero frames of Stage B's windows appear inside Stage A's visible viewport, switch back to Stage B to verify exact restoration, and cleanly quit OpenStage to confirm no window remains off-screen.

**Acceptance Scenarios**:

1. **Given** Stage B owns open windows of an application and the user switches to Stage A, **When** the switch finishes, **Then** Stage B's eligible outgoing windows are parked at a safe off-screen outer edge prior to hiding the application so subsequent OS-level wakeups cannot flash them at center-screen coordinates.
2. **Given** Stage B's windows are pre-parked and hidden while the user works in Stage A, **When** the user opens a new document belonging to that same application, **Then** only the newly opened document appears on Stage A with zero visible center-screen flash frames of Stage B's windows.
3. **Given** windows of Stage B were parked off-screen during Stage departure, **When** the user switches back to Stage B, **Then** every eligible Stage B window restores to its exact remembered geometry before becoming visible, with no stuck corner-clamped windows.
4. **Given** one or more windows are parked off-screen for either tab stacking or Stage isolation, **When** the user quits OpenStage or recovers from an unexpected termination, **Then** all parked windows are restored to valid on-screen coordinates so applications do not persist off-screen saved frames.

---

### User Story 4 - Universal Dual-Tab Compatibility Without Application Whitelists (Priority: P2)

Multi-document applications behave cleanly and flash-free regardless of whether the user keeps documents as separate windows managed by OpenStage pane tabs or grouped inside macOS native in-window tabs, and every third-party macOS application automatically receives the exact same behavior with zero hardcoded per-application whitelists.

**Why this priority**: Users frequently rely on both workspace-level tabs and native window tabs depending on the task, and app-specific whitelists break silently for new or non-listed apps and non-English system locales.

**Independent Test**: Test both separate-window mode and macOS native *Prefer tabs = Always* mode with Preview, Finder, and at least one third-party multi-document or chat app not present on any historical whitelist, across both same-Stage opening and cross-Stage opening.

**Acceptance Scenarios**:

1. **Given** an active Stage holds a visible window of a multi-document app and the user opens another document that merges into that window as a macOS native in-window tab, **When** the tab attaches, **Then** OpenStage leaves it natively tabbed in place without triggering any menu tear-off flash and refreshes the workspace tab title cleanly.
2. **Given** macOS is set to always prefer tabs when opening documents and an older window of an app is parked inside an inactive Stage, **When** opening a new document from the active Stage silently merges into that parked window's native tab group, **Then** OpenStage detects the tab-count growth while still off-screen and either detaches the new tab silently using language-independent action identification or smoothly migrates the window to the active Stage if detachment is unavailable, ensuring the new document is never stranded off-screen.
3. **Given** a multi-document or chat application that is not listed in any hardcoded app table spawns secondary windows or receives cross-Stage file opens, **When** those events occur, **Then** it automatically receives the exact same floating protection, zero-flash tab switching, and cross-Stage isolation as Preview and WeChat.

---

### Edge Cases

- **Strict on-screen clamping**: Applications that override window positioning to reject off-screen coordinates must roll back cleanly without leaving a partial sliver or trapping clicks; they fall back either to staying visually behind a fully covering active tab or minimizing only that constrained window.
- **Multi-display shared edges and Hot Corners**: Parked windows must choose an unshared outer display edge so they never spill onto an adjacent monitor and never disrupt normal pointer interaction along shared display borders.
- **Empty initial titles and identical window chrome**: Newly spawned auxiliary windows that start with blank titles or standard window controls identical to the main window must still remain floating when the owning process already has live managed windows.
- **Off-screen cascaded child windows**: When an application computes a child window's starting position relative to a parked parent window, the newly born window must be detected as off-screen and centered onto the active display's visible workspace at its natural size.
- **Non-English and non-Simplified-Chinese locales**: Cross-Stage native tab detachment must rely on locale-independent action identifiers rather than localized menu titles, degrading gracefully to migrating the whole window when unavailable.
- **Focus restoration and CJK input methods**: Switching focus into a parked sibling via app menus or window-cycle shortcuts must immediately restore it into the visible pane before accepting text input, keeping IME candidate boxes on screen.
- **Abnormal exit or crash recovery**: If OpenStage terminates unexpectedly while windows are parked off-screen, recovery must restore all parked windows to their saved on-screen frames.
- **Empty Stage transition into tabbed layout**: Switching an uninitialized Stage into tabbed layout when keep-floating placement is enabled must continue seeding initial windows cleanly without treating live post-seed popups as initial windows.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: When multiple windows of the same application are assigned as tabs within an active workspace pane and per-window transparency hiding is unavailable, OpenStage MUST hide inactive same-app sibling tabs by parking them off-screen at an unshared outer display edge without modifying their dimensions, rather than minimizing them into the Dock.
- **FR-002**: During same-app tab switches inside a pane, OpenStage MUST synchronize visibility updates so the incoming tab is restored to pane bounds and brought forward before the outgoing tab is parked, eliminating blank wallpaper flashes and removing the need for multi-second post-minimize focus-settle polling.
- **FR-003**: When an application rejects off-screen parking for a specific inactive sibling tab, OpenStage MUST detect the clamping rejection and safely fall back (either leaving the window fully covered behind the active tab when geometry permits, or minimizing only that single constrained window) without stalling the switch or leaving an interactive sliver.
- **FR-004**: When keyboard focus moves to a same-app window that is currently parked off-screen as an inactive tab (via application Window menu, shortcut, or external activation), OpenStage MUST automatically activate that tab in its owning pane and restore it to pane geometry immediately.
- **FR-005**: When switching away from a Stage, OpenStage MUST capture valid on-screen original coordinates and pre-park eligible outgoing windows to a safe off-screen outer edge before hiding the owning application, and MUST restore those windows to their remembered geometry before surfacing them on return.
- **FR-006**: When a newly created window opens at an off-screen parked coordinate (for example, cascaded from a parked parent window), OpenStage MUST rescue it immediately by centering it at its natural dimensions within the active display's visible workspace without stretching it to fill a pane.
- **FR-007**: Under keep-floating new-window placement, whenever an application process already owns at least one live managed window, any newly created window identity from that same live process MUST NOT claim previously closed tab slots, historical tab slots, or in-place replacement slots — regardless of whether its initial title is empty or its window role matches the main window — unless the user manually drags it into a pane or explicitly invokes an in-layout rule.
- **FR-008**: During passive layout refreshes, title updates, or sibling closures, OpenStage MUST NOT raise a tiled main window above an active floating window belonging to the same Stage (including floating auxiliary windows of the same process); only explicit user selection of a pane window or tab raises that pane window above floating windows.
- **FR-009**: Manual drag-and-drop docking of any floating secondary window onto a pane tab bar or unlocked split drop zone MUST continue to work seamlessly and immediately enroll the docked window into zero-flash tab switching.
- **FR-010**: Within the active Stage, macOS native in-window tabs MUST remain intact in place without automatic tab tear-off, updating the corresponding workspace tab title cleanly when the active native tab changes.
- **FR-011**: During cross-Stage document opening, when a newly opened document silently merges into an inactive Stage window's native tab group, OpenStage MUST detect the tab-count growth while the window remains off-screen, attempt silent detachment using locale-independent action identification, and gracefully migrate the window to the active Stage if detachment is unsupported — removing hardcoded per-application document-handoff whitelists so the rule applies universally to all applications.
- **FR-012**: Every window parked off-screen (for either same-Stage tab hiding or Stage departure isolation) MUST be durably tracked so clean application quit and abnormal-exit recovery restore all parked windows to valid on-screen frames, preventing applications from persisting off-screen saved positions.

### Key Entities

- **ParkedTabSiblingRecord**: Runtime tracking entry for an inactive same-app tab currently parked off-screen inside an active Stage, recording its owner process, owning pane, original on-screen frame, and fallback state (parked, covered, or minimized).
- **PreParkedStageWindowState**: Recorded pre-departure geometry and parked lifecycle state for an outgoing Stage window moved off-screen prior to process hiding, linked to durable crash-recovery storage.
- **LiveProcessWindowLineage**: Policy fact representing whether a running process currently owns any live managed window, used to block newly spawned auxiliary windows from hijacking closed/historical tab slots.
- **CrossStageNativeTabAbsorptionEvent**: Observed growth in native tab count, document identity, or title on an off-screen inactive-Stage window during cross-Stage document opening, driving silent detachment or fallback migration.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: `0` Dock minimize or restore animations and `0` extra minimized Dock tiles occur during standard same-app tab switches in workspace panes across unclamped multi-window apps (including Preview, Finder, and docked WeChat windows).
- **SC-002**: Same-app tab visibility swap completes in `< 50ms` of orchestration time with zero blank wallpaper frames exposed between outgoing and incoming tabs.
- **SC-003**: `0` visible center-screen flash frames of inactive-Stage windows appear when opening a new document for a hidden app from another Stage.
- **SC-004**: `100%` of newly spawned secondary windows from live processes (including empty-title initial spawns) keep their natural floating size and remain above their parent main window across 10 consecutive passive layout refreshes when keep-floating placement is active, while manual drag-to-tab-bar docking succeeds `100%` of the time.
- **SC-005**: `100%` of parked windows restore to their pre-parked on-screen coordinates within `<= 1pt` upon Stage return, explicit tab activation, clean OpenStage quit, and simulated crash-recovery replay.
- **SC-006**: `0` hardcoded per-application document-handoff whitelists remain in the cross-Stage document-open pipeline, and automated verification confirms identical handling for synthetic third-party applications not referenced anywhere in production code.

## Assumptions

- OpenStage continues operating with macOS System Integrity Protection (SIP) enabled using standard Accessibility and permitted system display/compositor coordination; disabling SIP is not required.
- The user's default preference for new windows in tabbed Stages remains keep-floating (which is already active on the host environment), and users who explicitly opt into automatic, active-pane, adjacent-pane, or own-pane placement retain their chosen setting.
- Pre-existing explicit per-window or persistent app rules configured by the user (for example, always floating or always managing a specific window) continue taking precedence over automatic defaults.
- Multi-display setups keep pinned monitors unaffected by non-pinned Stage departures and avoid parking windows on edges shared between adjacent monitors.

## Production Acceptance *(mandatory)*

### Scope Boundaries

- **Non-goals**:
  - Does not disable or require disabling macOS SIP, and introduces zero third-party SwiftPM dependencies.
  - Does not alter `TabStack` visual tab-bar design, Mission Control overview card layout, or preset multi-mode logic (`specs/002-preset-multi-mode`).
  - Does not override explicit user-configured window behavior rules (`manageInLayout` / `keepFloating` persistent rules or per-window session overrides) or self-hiding tray-app suppression safeguards (`#7`).
  - Does not alter the Round-2 WeChat `orderOut:` LaunchServices reopen rescue logic already accepted and passing in `StageManager.swift`.
  - Does not modify unrelated pre-existing uncommitted work from earlier sessions.
- **Existing baseline**:
  - Branch `main`, `HEAD` `481af0f79e77313fa3f06dc397dab1f9fefd65f0`.
  - Current runtime on `/Applications/OpenStage.app` (`PID 55343`, Developer ID `UK7MME38H9`) operates under SIP `.miniaturizeHide` with `tabStackNewWindowPlacement = keepFloating`.
  - Confirmed live defects: `个人` Stage holds WeChat main (`wid=711`) + 墨问 (`wid=85029`, minimized); `投资` Stage holds 3 Preview PDFs (`wid=103/104/105`, inactive ones minimized); Dock uses default Genie effect (~1.1s); cross-Stage document open wakes hidden processes before parking; `documentHandoffCandidateBundleIDs` hardcodes 15 bundle IDs.
  - Baseline snapshot recorded in `.harness/workspace-baseline-003.txt` (preserving the 15 existing modified/untracked files listed in `.harness/changed-files.txt`).
- **Read-only boundaries**:
  - Six-layer acyclic SwiftPM target graph (`OpenStagePersistence` -> `OpenStageSystem` -> `OpenStageLayout` -> `OpenStageCore` -> `OpenStageUI` -> `OpenStage`) remains unchanged with private SPI isolated inside `Sources/OpenStage/System/`.
  - `WindowInventoryCoordinator.swift` must remain untouched unless planning proves an explicit necessity approved by the user.
  - No `git commit`, `git push`, or remote service changes without explicit user authorization.

### Real User And System Verification

- **Primary journey**:
  1. Build Developer ID signed `/Applications/OpenStage.app` via `./scripts/build_app.sh`, verify `codesign`, quit old process, install via `ditto`, and relaunch.
  2. **Same-Stage zero-flash tabs**: Switch repeatedly among the 3 Preview PDFs in `投资` Stage and 2 Finder windows in `工作` Stage — verify zero Dock Genie animations, zero minimized Dock tiles, zero wallpaper/vibrancy bleed-through, and instant focus.
  3. **WeChat secondary floating windows**: In `个人` Stage, open an article, 墨问, mini-program, or image preview from WeChat — verify it floats at natural size above WeChat main window without stretching or burying on passive refreshes; then manually drag it onto the pane tab bar to confirm clean docking and zero-flash tab switching.
  4. **Cross-Stage document open**: With Preview windows open in `投资` Stage, switch to `工作` Stage and double-click a new PDF from Finder — verify zero frames of `投资` Stage PDFs flash center-screen, the new PDF appears cleanly in `工作` Stage, and switching back to `投资` Stage restores the original 3 PDFs intact.
  5. **Clean quit safety**: Quit OpenStage while tabs/Stages have parked windows and confirm all parked windows return to valid on-screen coordinates (none stranded at `(maxX-2, maxY-2)`).
- **Boundary journey**:
  - Test macOS *Prefer tabs = Always* when opening a PDF across Stages; test spawning a child window while its parent is parked off-screen (verify automatic centering); test an app rejecting off-screen parking (`constrainFrameRect` clamp fallback); test multi-display unshared edge selection; test focusing a parked sibling via app Window menu / `` Cmd+` ``.
- **Failure and recovery**:
  - Fault-inject failed off-screen park writes, non-localized menu missing `moveTabToNewWindow:`, abrupt process exit with parked entries in `window-stash.journal.json` (verify Watchdog/startup recovery restores frames), and user `Cmd+H` hiding (verify OpenStage never fights fresh manual hide).
- **Affected real artifact**:
  - Signed `/Applications/OpenStage.app`, live desktop windows via Accessibility API and WindowServer, `window-stash.journal.json`, `workspace-layout.json`, `TabStack` pane overlays, and Switcher / Window menu focus routing.

### Non-Functional Acceptance

- **Reliability and data safety**: Zero silent data loss in `window-stash.journal.json` or `workspace-layout.json`; parked-window coordinates are durably persisted prior to off-screen moves and atomically cleared on restore/close; Stage-switch rollback restores pre-parked coordinates cleanly.
- **Security and privacy**: Pure local macOS Accessibility and window-state management; zero network traffic, zero telemetry, zero privilege escalation, zero SIP relaxation.
- **Usability and accessibility**: Respects `accessibilityReduceMotion`, preserves CJK IME marked-text composition (`NSTextView.hasMarkedText()`) by never dropping focus into parked 2px corner windows, and keeps any user-facing localization keys aligned 1:1 between `en.lproj/Localizable.strings` and `zh-Hans.lproj/Localizable.strings`.
- **Performance and cost**: Tab visibility swap completes synchronously within `< 50ms` (excluding external app IPC timeouts) with zero multi-second post-minimize focus-settle polling loops and bounded retry counts on clamped or unresponsive apps.

### Release Evidence And Recovery

- **Standard verification command**: `git diff --check`, `swift build --build-tests -Xswiftc -warnings-as-errors`, `swift test --skip-build --no-parallel --filter "^OpenStageE2ETests\."`, `~/.local/bin/gate test --repo /Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage -- swift test --skip-build --no-parallel --filter "^OpenStageTests\."`, `./scripts/build_app.sh`, and `codesign -dvvv --requirements - /Applications/OpenStage.app`.
- **Real-runtime evidence**: Live WindowServer coordinate/onscreen snapshots and `/usr/bin/log` traces for WeChat, Preview, and Finder covering same-Stage tab switching, floating popup preservation, cross-Stage PDF opening, Stage round-trips, and clean quit coordinate restoration, plus updated `TabStackMissionControlIsolationTests` / new Feature `003` unit & E2E suites.
- **Rollout and rollback**: Keep an internal feature-guard or clean fallback branch to `AXMinimized` strictly for clamped/rejected windows; full rollback reverts only the Feature `003` commit/patch set while preserving backward-compatible `window-stash.journal.json` and `workspace-layout.json` decoding.
- **Independent review**: A fresh independent Swift reviewer agent (distinct from the implementation agent) inspects the full diff, reruns strict build, targeted and regression checks, verifies `codesign`, and issues `PASS` after all P0–P3 findings are resolved, followed by separate user acceptance.

### Requirement Traceability

| Requirement | Acceptance test | Real evidence | Owner |
|---|---|---|---|
| FR-001 | Unit & E2E tests verifying same-PID inactive tabs park off-screen with zero `minimizeWindow` calls | Live Preview (3 PDFs) & Finder (2 windows) WindowServer coordinates + Dock check | OpenStage Implementer |
| FR-002 | E2E tab-switch ordering test verifying incoming restore/raise precedes outgoing park under freeze | Visual switch walkthrough across Preview & WeChat docked tabs | OpenStage Implementer |
| FR-003 | Unit tests for `onRejectedByClamp` cover-behind vs single-window minimize fallback | Fault-injected clamped-window test receipt | OpenStage Implementer |
| FR-004 | Unit & E2E focus-bounce test selecting parked sibling activates tab and restores pane frame | Live Window menu / shortcut selection test with CJK input check | OpenStage Implementer |
| FR-005 | `StageManager` departure pre-park-before-hide ordering & return restore tests | `/usr/bin/log` + WindowServer snapshots across Stage A/B switch | OpenStage Implementer |
| FR-006 | `.windowAdded` off-screen cascade coordinate rescue unit & E2E test | Verified centered frame on synthetic child spawned at `(maxX-2, maxY-2)` | OpenStage Implementer |
| FR-007 | Slot-claim guard tests for live PID spawning empty-title/standard-chrome secondary window | Live WeChat article / 墨问 / mini-program floating check | OpenStage Implementer |
| FR-008 | Passive `retileActiveStage` Z-order shield test with active floating sibling | Live WeChat popup stays above main window across refresh/resize | OpenStage Implementer |
| FR-009 | Manual drag-to-tab-bar / split-edge docking E2E test for floating secondary window | Live drag of floating WeChat popup into pane tab bar | OpenStage Implementer |
| FR-010 | Active-Stage native `AXTabGroup` preservation & title-sync test (zero tear-off) | Live Preview native tab opening in active Stage | OpenStage Implementer |
| FR-011 | Cross-Stage off-screen native tab detection, locale-independent detach & fallback migration + zero-whitelist check | Synthetic non-listed app E2E test + grep confirming zero bundle-ID handoff list | OpenStage Implementer |
| FR-012 | Clean quit & Watchdog journal recovery tests for parked tab and Stage windows | Post-quit WindowServer check confirming 0 windows left at `(maxX-2, maxY-2)` | OpenStage Implementer |
