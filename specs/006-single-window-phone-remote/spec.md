# Feature Specification: Single-Window Live Phone Remote Control

**Feature Branch**: `[006-single-window-phone-remote]`

**Created**: 2026-12-22

**Status**: Approved (2026-12-22)

**Input**: User description: "通过 Tailscale 连接手机时不用 VNC 协议控制电脑 App，在方案二与方案四中选择了方案四：把电脑上的某一个窗口单独实时投射到手机屏上并支持直接触控与输入。"

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Select & View a Single Live Window on Phone (Priority: P1)

A user away from their desk opens the private mobile companion on their phone over their private mesh network, completes one-time pairing, browses eligible open windows on the Mac, selects one window (for example, a messaging app or document editor), and sees that single window rendered live full-bleed on the phone screen without the surrounding desktop, menu bar, or unrelated windows.

**Why this priority**: This delivers the core promise of replacing full-desktop remote viewers with a clear, readable, single-window mobile experience while keeping idle resource usage at zero.

**Independent Test**: Enable single-window phone remote in Settings, pair a phone browser over the private network, choose one eligible window, confirm live visual updates fill the phone viewport without showing adjacent desktop content, and close the phone page to confirm capture stops immediately.

**Acceptance Scenarios**:

1. **Given** single-window phone remote is enabled and paired and no Sleep Strict Curfew is active, **When** the user selects an open eligible window on their phone, **Then** the phone displays a live visual feed of only that window within 3 seconds, scaled cleanly to fit the phone viewport with aspect ratio preserved.
2. **Given** a live session is active on the phone, **When** the user closes the phone page, switches away past the idle timeout, or disables the feature on the Mac, **Then** window capture terminates immediately and no background streaming continues.
3. **Given** a user opens the phone remote address before pairing or after pairing revocation, **When** the request arrives, **Then** the system denies access to the window list, live view, and control actions until a valid pairing credential is provided.

---

### User Story 2 - Direct Touch, Scroll & Chinese Text Input into the Target Window (Priority: P1)

While viewing a single live window on their phone, the user taps, double-taps, long-presses (secondary click), drags, scrolls, pinches to zoom in on small text, and types Chinese or English text using the phone's native keyboard and input method, with actions landing accurately inside the targeted window even after the window moves or resizes on the Mac.

**Why this priority**: Viewing alone is insufficient; accurate direct interaction and native Chinese input are essential to actually operating desktop apps from a phone without VNC frustration.

**Independent Test**: Connect a phone to a test editor or chat window, tap a specific input box, scroll a list, long-press for a context menu, pinch-zoom into a corner and tap accurately, and commit a Chinese phrase via the phone keyboard; verify the exact actions and characters land inside the intended target window.

**Acceptance Scenarios**:

1. **Given** a live single-window view is displayed on the phone at any zoom level or orientation, **When** the user taps, double-taps, long-presses, or drags on a visible control, **Then** the interaction maps proportionally to the exact corresponding point inside the live target window bounds.
2. **Given** the user focuses an editable area inside the remote window and opens the mobile text bar, **When** the user composes and commits Chinese or English text, **Then** the complete committed text is delivered accurately to the targeted window without mangled intermediate characters.
3. **Given** the user drags vertically or horizontally with two fingers (or in scroll mode), **When** the gesture completes, **Then** smooth scrolling occurs inside the targeted window rather than scrolling the outer mobile web page.

---

### User Story 3 - Security Boundary, Mac Kill Switch & Sleep Strict Curfew Interlock (Priority: P1)

The feature operates strictly inside the user's private mesh network, is disabled by default until explicitly turned on, protects every session with a revocable pairing credential, displays a clear live-session indicator on the Mac with a one-click disconnect control, and strictly obeys Daily Rhythm Sleep Strict Curfew rules so late-night remote control cannot bypass sleep recovery.

**Why this priority**: Remote control carries high security and sleep-discipline risk; privacy, instant revocation, and circadian guardrails are non-negotiable launch requirements.

**Independent Test**: Verify the feature starts disabled with zero listening services; verify unauthenticated requests are denied; verify Mac Settings shows an active indicator with one-click Disconnect that terminates the phone session within 1 second; verify entering formal Sleep Strict Curfew instantly terminates an active stream and locks all window-list/stream/control access with a clear Locked status until morning (while Dry-Run mode remains non-blocking and Exercise breaks remain usable on non-locked stages).

**Acceptance Scenarios**:

1. **Given** a fresh installation or Safe Recovery reset, **When** the user inspects remote-control status, **Then** single-window phone remote is disabled, accepts zero connections, and exposes no pairing credential.
2. **Given** a phone is actively viewing and controlling a window, **When** the user clicks **Disconnect & Revoke** on the Mac, **Then** the session ends within 1 second, the pairing credential is invalidated, and the phone displays a disconnected state requiring re-pairing.
3. **Given** a formal Sleep Strict Curfew becomes active (non-Dry-Run), **When** a phone is connected or tries to connect, **Then** the active session terminates immediately, window listing and all control actions are refused with a clear Locked state showing only rest countdown information, and no remote unlock action exists.
4. **Given** a daytime or afternoon Exercise break is active and allows remote access, **When** the user selects a window belonging to an unlocked Stage, **Then** viewing and control continue to work while windows belonging strictly to locked work Stages remain unavailable for remote selection.

---

### User Story 4 - Quick Window Switcher, Utility Keys & Adaptive Fallback (Priority: P2)

During a live session, the user can switch directly to another eligible Mac window from a compact switcher bar on the phone, send common desktop keys (`Esc`, `Return`, `Tab`, arrow keys, Copy, Paste, Undo) from a slim utility strip, and continue using the session on weaker networks or older mobile browsers through automatic quality reduction and periodic still-frame fallback.

**Why this priority**: Multi-window workflows and desktop shortcuts make phone control genuinely practical day-to-day, while graceful degradation keeps the experience usable across varying network speeds and browser capabilities.

**Independent Test**: Switch between two open windows from the mobile top bar, trigger `Esc` and `Tab` keys from the utility strip, simulate throttled bandwidth and verify automatic frame-rate reduction without session drop, and simulate a browser without live video playback to verify readable still-frame fallback updates.

**Acceptance Scenarios**:

1. **Given** an active live session, **When** the user taps the window switcher bar and chooses another eligible window, **Then** the view transitions cleanly to the newly selected window without returning to a full-desktop view.
2. **Given** an active live session, **When** the user taps utility keys (`Esc`, `Return`, `Tab`, arrows, Copy, Paste, Undo), **Then** the corresponding action reaches the active target window immediately.
3. **Given** network throughput drops or the phone browser lacks real-time video decoding, **When** a session is active, **Then** the system lowers visual update rate/quality smoothly or switches to periodic still-frame updates with clear status feedback, and recovers when conditions improve.

---

### Edge Cases

- What happens when the targeted window is closed, minimized, moved to another display, resized, or its app quits mid-session? The phone shows an informative paused/ended notice within 2 seconds and offers quick selection of another eligible window without crashing or leaving stale capture running.
- What happens when the Mac sleeps, locks, or loses Screen Recording or Accessibility permission mid-session? Capture and input stop immediately, the phone clearly states why the session paused (locked, sleeping, or permission required), and Mac Settings displays the missing permission prompt with recovery guidance.
- What happens when the user opens a second phone tab or device while a session is already running? Only one active control session is allowed at a time by default; connecting a new authorized client either cleanly replaces the prior session (with notice to the old client) or prompts the user without leaving two competing input streams.
- What happens when the user's phone is rotated between portrait and landscape? The viewport re-fits the target window smoothly while preserving accurate coordinate mapping after rotation.
- What happens when the user attempts repeated invalid pairing codes? The service applies escalating lockout cooldowns after consecutive failures and logs zero secret codes in plain diagnostics.
- What happens when the Mac's private mesh network route is temporarily unavailable? Local setup remains intact without crashing, displays a clear unreachable warning on the Mac, and avoids exposing the service to public networks.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: Feature MUST be disabled by default on first launch and after Safe Recovery, starting zero listening or capture activity until explicitly enabled by the user.
- **FR-002**: Users MUST be able to enable/disable single-window phone remote, generate or rotate a pairing credential, view live connection status (idle, connected, paused, locked, error), and trigger one-click **Disconnect & Revoke** from Mac Settings (bilingual English and Simplified Chinese).
- **FR-003**: System MUST restrict network reachability exclusively to the user's private mesh network and loopback, refusing public exposure, and MUST reject every unauthenticated request to list windows, view frames, or send input.
- **FR-004**: System MUST require explicit pairing before granting access, enforce temporary rate-limiting after repeated invalid pairing attempts, and allow full credential revocation that immediately invalidates existing phone sessions.
- **FR-005**: System MUST return only eligible non-private user windows for selection (excluding locked-Stage windows during active breaks, system lock/login surfaces, and the app's own emergency-pass/curfew overlays).
- **FR-006**: System MUST stream ONLY the single selected window's visual content (never full-desktop capture) and stop capture immediately when the user switches windows, closes the session, disconnects, locks the Mac, or enters Sleep Strict Curfew.
- **FR-007**: System MUST accurately map phone touch gestures (tap, double-tap, long-press as secondary click, drag, and two-finger/scroll-mode scrolling) to the live target window's current position and dimensions across zoom levels, window resizes, multi-display layouts, and portrait/landscape rotation.
- **FR-008**: System MUST provide a mobile text-entry bar that accepts full mobile keyboard and Chinese input-method composition and delivers committed text cleanly to the targeted window without corrupting active composition.
- **FR-009**: System MUST provide a compact utility key strip (`Esc`, `Return`, `Tab`, arrow keys, Copy, Paste, Undo) and a quick window switcher bar allowing one-tap transition between eligible windows.
- **FR-010**: System MUST enforce a hard **Daily Rhythm Sleep Strict Curfew** interlock: entering formal Sleep Strict Curfew immediately disconnects any active remote session, stops capture and input injection, and returns a clear read-only Locked status on the phone with zero remote unlock paths.
- **FR-011**: System MUST remain safe during Daily Rhythm Dry-Run mode (allowing viewing/testing without formal Sleep lockout) and during non-Sleep Exercise breaks that permit remote access (still hiding windows belonging exclusively to locked work Stages).
- **FR-012**: System MUST handle missing macOS Screen Recording or Accessibility permissions gracefully by clearly reporting degraded/unavailable capabilities (view-only if Accessibility is missing; setup guidance if Screen Recording is missing) without crashing.
- **FR-013**: System MUST adapt frame rate/quality dynamically under constrained bandwidth and provide a periodic still-frame fallback for mobile browsers unable to play live video smoothly, without dropping control responsiveness.
- **FR-014**: System MUST display an unmistakable live indicator on the Mac (in MenuBar and/or Settings) whenever a phone is actively viewing or controlling a window, showing connected state and a quick Disconnect action.
- **FR-015**: System MUST protect sensitive data: never write pairing credentials, raw typed text, or captured window frames to disk logs, crash reports, settings backups, or external servers; zero third-party telemetry or remote relays.
- **FR-016**: All Mac-side UI added for this feature MUST use existing theme tokens, avoid nested glass surfaces, keep >= 4.5:1 dark/light text contrast, respect reduced-motion preferences, preserve >= 44pt equivalent interactive hit targets where appropriate, support Chinese IME composition safety, and maintain 100% English / Simplified Chinese localization parity.

### Key Entities

- **RemoteControlConfiguration**: Persisted non-secret user preference controlling whether the feature is enabled, idle auto-disconnect timeout, single-session policy, quality preset (Auto / Crisp / Data-Saver), and whether to exclude specific apps from remote selection.
- **RemotePairingState**: Securely stored revocable pairing credential verifier and session revocation generation (excluded from settings backups and diagnostic logs).
- **RemoteSessionStatus**: Ephemeral runtime state describing current connection lifecycle (disabled, ready, connected, paused, curfewLocked, failed), active target window identifier, view-only vs interactive capability, and last heartbeat timestamp.
- **EligibleWindowDescriptor**: Minimal privacy-scoped metadata returned to an authenticated phone picker (window identifier, app display name, optional truncated title, aspect ratio, locked/available status) without exposing unrelated Stage names or private journaling data.
- **RemoteInputAction**: Validated, bounded user interaction event (normalized pointer coordinates in `[0, 1]`, scroll delta, committed text payload with size limit, or allowlisted utility key code) mapped strictly onto the active target window.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Opening a selected single window on a paired phone over the private network displays the first live frame within 3 seconds in 95% of attempts on normal local/mesh connections.
- **SC-002**: Interactive touch and utility key actions visibly reflect inside the target window in under 250 ms median latency on normal local/mesh connections.
- **SC-003**: 100% of unauthorized requests, revoked credentials, and Sleep Strict Curfew access attempts are denied with zero leaked frames or injected input.
- **SC-004**: Closing the phone view, triggering Mac Disconnect, or entering formal Sleep Strict Curfew terminates capture and releases active control within 1 second (0% lingering background capture while idle).
- **SC-005**: Chinese and English phrases committed from the phone keyboard arrive completely intact in target macOS text fields in 100% of verification runs across primary messaging/editor apps.
- **SC-006**: Coordinate mapping accuracy stays within 4 screen points of the intended tap target after window move, window resize, pinch-zoom, and phone orientation rotation.

## Assumptions

- Both Mac and phone are already connected to the user's existing private mesh network over HTTPS with no public internet exposure required.
- No full-desktop VNC protocol is used; the feature focuses strictly on single-window live viewing and control inside a mobile browser.
- Audio forwarding, multi-cursor collaboration, file transfer, remote OS login-screen unlocking, and public-internet relays are intentionally excluded from this release.
- Existing OS permissions (Screen Recording for viewing, Accessibility for input control) are granted by the user through standard macOS prompts when enabling the feature.
- Only one phone actively controls a window at a time by default to avoid conflicting pointer/keyboard focus.

## Production Acceptance

### Scope Boundaries

- **Non-goals**: Replacing full-desktop tools (e.g., Sunshine/Moonlight) for multi-window gaming/video editing; VNC protocol support; audio streaming; file transfer; unlocking the macOS system login screen; public internet access or third-party cloud relays; dopamine-debounce or unrelated Wave 2/3 Feature 005 items.
- **Existing baseline**: OpenStage on macOS 14.0+ (`main`), Feature 005 Wave 1 phone read-only status & 3-layer lock-screen synergy, StagesBar 2×2 compact pure icon grid, and Daily Rhythm Dry-Run popup behavior.
- **Read-only boundaries**: `Package.swift` (zero third-party SwiftPM dependencies), `WindowInventoryCoordinator.swift`, `PreSleepTransitionGate.swift`, global private gateway / Tailscale LaunchAgents, and existing Feature 003 / 004 / 005 Wave 1 unrelated behavior.

### Real User And System Verification

- **Primary journey**: Enable single-window remote in Mac Settings → pair an iPhone browser over the private network → pick an unlocked messaging or editor window → verify live single-window display → tap, scroll, pinch-zoom, send a utility key, and submit Chinese text → verify exact response inside the real Mac window → disconnect from Mac and confirm session terminates.
- **Boundary journey**: Rotate phone portrait ↔ landscape; resize/move the target Mac window mid-session; connect when a work Stage is locked during an afternoon Exercise break (confirm locked-Stage windows are excluded); test missing Accessibility permission (confirm view-only degradation).
- **Failure and recovery**: Submit repeated invalid pairing credentials (confirm cooldown rejection); close/quit the target Mac window mid-session (confirm clean notice & switcher recovery); trigger formal Sleep Strict Curfew mid-session (confirm immediate termination and Locked refusal with zero unlock paths); trigger Mac Safe Recovery (confirm disabled state and revoked session); simulate weak network or missing live video playback (confirm graceful still-frame fallback).
- **Affected real artifact**: Signed `/Applications/OpenStage.app` running on macOS, real iPhone Safari browser over private Tailnet HTTPS, live macOS target app windows (e.g., Notes/TextEdit/Finder/WeChat), MenuBar live indicator, and Daily Rhythm curfew interlock state.

### Non-Functional Acceptance

- **Reliability and data safety**: Fail-closed on auth errors or curfew lock; fail-open/graceful notice on window close, display disconnect, or transient network drop; zero lingering capture processes after disconnect or app exit; settings backup excludes all pairing credentials.
- **Security and privacy**: Default off; private mesh + loopback only; strict pairing credential verification with rate-limiting and instant revocation; strict input-size bounds and allowlisted keys; zero frames, typed text, or secrets written to logs or sent to external services; Sleep Strict Curfew enforced server-side (cannot be bypassed by modified mobile page).
- **Usability and accessibility**: Mobile layout optimized for one-handed portrait and full-bleed landscape viewing (`>= 44pt` touch targets on key bars, dark/light contrast `>= 4.5:1`); Mac Settings and MenuBar indicator adhere to project theme, reduced motion, Chinese IME safety, and 100% EN/ZH localization parity.
- **Performance and cost**: 0% capture/encoding CPU when no phone session is active; first frame `< 3s` and interactive median latency `< 250ms` on local/mesh links; automatic bitrate/frame-rate backoff under weak connectivity; zero ongoing third-party hosting or relay cost.

### Release Evidence And Recovery

- **Standard verification command**: `plutil -lint` EN/ZH, `swift build --build-tests -Xswiftc -warnings-as-errors`, `swift test --no-parallel --filter "^OpenStageTests\."` (GateHarness receipt), `./scripts/build_app.sh` + Developer ID `codesign` verification, `swift test --no-parallel --filter "^OpenStageE2ETests\."`, and `gate check`.
- **Real-runtime evidence**: Live `/Applications/OpenStage.app` PID & clean logs, real iPhone Safari single-window viewing/touch/Chinese-input verification screenshot/confirmation, Sleep curfew termination check, and zero-idle-capture check after disconnect.
- **Rollout and rollback**: Disabled by default behind explicit user opt-in toggle in Settings; one-click Disconnect & Revoke or Safe Recovery immediately stops capture and invalidates credentials; disabling the feature or rolling back the app bundle leaves all existing Stage/Daily Rhythm configurations intact.
- **Independent review**: Fresh read-only reviewer agent reruns build, tests, security/curfew interlock checks, and returns `Verdict: PASS` (`0 open P0–P3`), followed by separate user acceptance.

### Requirement Traceability

| Requirement | Acceptance test | Real evidence | Owner |
| --- | --- | --- | --- |
| FR-001 | Default-off & Safe Recovery tests | Fresh launch / Safe Recovery check | Engineering |
| FR-002 | Settings UI & l10n tests | Mac Settings screenshot & live toggle | Engineering |
| FR-003 | Loopback/private boundary & auth denial tests | Unauthenticated mobile request denial | Engineering |
| FR-004 | Pairing, rate-limit & revocation tests | Live iPhone pairing & Mac revoke check | Engineering |
| FR-005 | Eligible window filter unit & E2E tests | Window picker excluding locked/curfew UI | Engineering |
| FR-006 | Capture start/stop lifecycle tests | Idle resource check after close/disconnect | Engineering |
| FR-007 | Coordinate mapping unit tests (zoom/resize/rotate) | Live iPhone tap/scroll/drag on moved window | Engineering |
| FR-008 | Input text validation & IME tests | Live Chinese phrase committed into Mac app | Engineering |
| FR-009 | Utility key allowlist & window switch tests | Live `Esc`/`Tab`/switch on iPhone | Engineering |
| FR-010 | Formal Sleep Strict Curfew interlock tests | Active session terminated on curfew entry | Engineering |
| FR-011 | Dry-Run & Exercise break E2E tests | Exercise break unlocked-window check | Engineering |
| FR-012 | Missing TCC permission graceful degradation tests | View-only state check without Accessibility | Engineering |
| FR-013 | Adaptive quality & still-frame fallback tests | Throttled/fallback status verification | Engineering |
| FR-014 | Live indicator & MenuBar disconnect test | Active indicator visible during iPhone view | Engineering |
| FR-015 | Secret-exclusion & backup/log redaction tests | Backup & log grep confirming zero secrets | Engineering |
| FR-016 | Design-system, contrast & EN/ZH parity tests | Dark/light Mac & mobile visual check | Engineering |
