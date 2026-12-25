# Feature Specification: GitHub Release Update Awareness and In-App Reminder

**Feature Branch**: `main (spec-only pre-approval phase; no implementation branch created)`

**Created**: 2026-12-17

**Status**: Approved (2026-12-17)

**Input**: User request on 2026-12-17: Add automatic GitHub Release update awareness with an in-app non-intrusive reminder, a Settings toggle, user-selectable release channel covering both formal semver releases (`vX.Y.Z`) and rolling `latest` main builds, and lightweight browser download action (Option A).

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Automatic Background Check and Non-Intrusive In-App Reminder (Priority: P1)

When automatic update checking is enabled in OpenStage Settings, the application silently checks published project releases in the background after launch settles and once every 24 hours thereafter. Users choose whether they want to track formal versioned releases only (`vX.Y.Z`) or both formal releases and rolling development builds (`OpenStage Latest (<commit>)`). Whenever a newer release matching the chosen channel is published and has not been skipped by the user, OpenStage presents a floating in-app reminder card and a Menu Bar indicator without stealing keyboard focus or interrupting active work.

**Why this priority**: Currently the "Check for Updates Automatically" toggle exists in Settings UI and backup records, but performs no actual release lookup or user notification. Delivering genuine awareness with channel choice turns that dormant toggle into core product value.

**Independent Test**: Simulate or point the release source at a newer formal tag (for stable-only channel) and a newer rolling build commit (for dual channel) while OpenStage has automatic checking enabled, and verify the floating reminder card and Menu Bar indicator surface accurately without taking window focus.

**Acceptance Scenarios**:

1. **Given** automatic update checking is enabled and the channel is set to "Stable Releases Only", **When** a newer formal semantic version (for example, `v0.0.2` when running `v0.0.1`) is published while a rolling `latest` build with an updated commit is also present, **Then** OpenStage notifies the user about `v0.0.2` cleanly and does not trigger false reminders for rolling-only builds when no newer formal tag exists.
2. **Given** automatic update checking is enabled and the channel is set to "Stable + Rolling Latest Builds", **When** a rolling `latest` release is published from a newer commit than the currently running build, **Then** OpenStage displays the update reminder identifying the newer build commit/version and summary notes.
3. **Given** OpenStage is running the exact commit or formal version already published on GitHub Releases, **When** a background or manual check runs on either channel, **Then** OpenStage determines the app is up to date and shows no update reminder.
4. **Given** the user is typing in another application (including active CJK IME composition) or working in a fullscreen window when an automatic check discovers an update, **When** the in-app reminder appears, **Then** it must not steal focus, activate OpenStage over the active input session, or dismiss active IME composition.

---

### User Story 2 - Lightweight Browser Download, Skip Version, and Remind Later Actions (Priority: P1)

From the in-app reminder card, the Menu Bar, or the Update & Support settings panel, users can inspect what changed in the new release and take immediate lightweight action: open the GitHub Release page/download in their default browser (Option A), permanently skip reminders for that specific release identifier, or dismiss the reminder until the next reminder cycle.

**Why this priority**: Users explicitly chose lightweight browser handoff over silent auto-updating or in-app binary replacement so every update remains transparent, verifiable, and user-controlled.

**Independent Test**: Trigger an update-available state in the live application and test each of the three actions ("Go to Download", "Skip This Version", "Remind Me Later") plus reopening the reminder from Settings or the Menu Bar, confirming persistence and suppression rules.

**Acceptance Scenarios**:

1. **Given** an update reminder is visible for a newly detected release, **When** the user clicks "Go to Download", **Then** the user's default browser opens the corresponding published release download page for that tag/version and the floating card closes cleanly.
2. **Given** an update reminder is visible, **When** the user clicks "Skip This Version", **Then** OpenStage records that specific release identifier as skipped, dismisses the reminder card, suppresses future automatic reminders for that release across restarts, and automatically resumes reminders only when a still-newer release is published.
3. **Given** an update reminder is visible, **When** the user clicks "Remind Me Later" (or closes the card), **Then** the floating card closes for the current cooldown period (24 hours) without permanently skipping the release, while Settings and the Menu Bar continue to show that the update is available.
4. **Given** a release was skipped earlier, **When** the user explicitly triggers a manual "Check for Updates…" action in Settings or the Menu Bar, **Then** OpenStage still displays the available release details and download action on demand rather than hiding it from an explicit user inquiry.

---

### User Story 3 - Settings Toggle, Channel Selection, Manual Check, and Zero-Telemetry Privacy Guarantee (Priority: P2)

In Settings (`System → Update & Support`), users can enable or disable automatic background update checking, switch between the two release channels, view the last check timestamp and current update status, manually trigger "Check for Updates…", and export/import these preferences via Settings Backup. Turning off automatic checks immediately halts all background network requests, preserving OpenStage's zero-telemetry promise.

**Why this priority**: Explicit control over network behavior and dual-channel selection ensures strict adherence to user consent, offline reliability, and privacy transparency.

**Independent Test**: Toggle automatic update checking OFF and confirm zero outbound update queries occur across startup and idle cycles; switch channel presets and trigger manual checks across offline, up-to-date, and update-available states; export/import backup JSON to verify round-trip fidelity.

**Acceptance Scenarios**:

1. **Given** "Check for Updates Automatically" is toggled OFF, **When** OpenStage launches, stays open across multiple days, or wakes from sleep, **Then** zero automatic update requests are issued; periodic timers remain suspended unless automatic checking is re-enabled or the user manually clicks "Check for Updates…".
2. **Given** the user clicks "Check for Updates…" manually in Settings or the Menu Bar while offline or rate-limited, **When** the request fails, **Then** Settings presents a concise localized status message explaining the failure and offering retry, whereas failed background checks never interrupt the user with error popups.
3. **Given** the user changes the Update Channel (for example, from "Stable Releases Only" to "Stable + Rolling Latest Builds") or skips a version, **When** the user quits and relaunches OpenStage or exports and re-imports a Settings Backup file, **Then** both the selected channel and skipped version preference remain intact.
4. **Given** a user switches OpenStage's display language between English and Simplified Chinese, **When** viewing Settings, the Menu Bar, and the update reminder card, **Then** every label, status badge, error message, and action button renders in the chosen language with balanced layout and readable contrast.

---

### Edge Cases

- **Unparseable or missing commit metadata in local build**: If running an unbundled or local development build that lacks embedded build commit metadata while configured on the dual channel, OpenStage gracefully falls back to formal semantic version comparison and build timestamp rather than falsely reporting every rolling build as an update.
- **Rolling `latest` re-tag to same commit or older timestamp**: When a rolling release tag points to the same commit as the running build or carries an equal/older publication timestamp relative to the running build's commit/build timestamp, it MUST NOT trigger a false-positive notification.
- **Prereleases and draft releases**: Draft releases MUST never be treated as published updates; prerelease flags follow the formal vs. rolling matching contract cleanly without crashing on empty release notes.
- **Conditional revalidation and rate limits**: Repeated background checks reuse conditional cache validators when unmodified so unchanged polls avoid exhausting unauthenticated rate limits or causing redundant UI churn.
- **Long or Markdown-rich release notes**: Very long or multi-paragraph release bodies MUST be safely truncated/scrollable within bounded card dimensions without overflowing Settings, Menu Bar, or floating card bounds.
- **Multiple rapid manual clicks**: Clicking "Check for Updates…" repeatedly while a check is in flight MUST coalesce to a single active request with clear loading feedback.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST honor the persistent `autoCheckUpdates` preference in Settings: when enabled, background checks run after a non-blocking startup delay and at most once per 24 hours; when disabled, zero background network checks are performed.
- **FR-002**: Users MUST be able to choose in Settings between two release channels: **Stable Releases Only** (formal semantic version tags such as `vX.Y.Z`) and **Stable + Rolling Latest Builds** (formal tags plus rolling `latest` builds published from newer commits).
- **FR-003**: System MUST stamp each packaged application build artifact with its source commit short/full identifier and build timestamp during packaging without modifying tracked static source files unnecessarily, so runtime comparisons can reliably distinguish the installed rolling build from newer remote rolling releases.
- **FR-004**: System MUST evaluate remote release eligibility deterministically against the currently running app version and build commit, preventing false-positive notifications for identical versions, identical rolling commits, or local development builds.
- **FR-005**: When an eligible unskipped newer release is detected in the background (or via manual check), System MUST present a non-focus-stealing in-app reminder card showing release version/build title, brief release notes, and **Go to Download**, **Skip This Version**, and **Remind Me Later** actions.
- **FR-006**: Clicking **Go to Download** MUST open the verified remote release download destination (validated secure project release URL) in the user's default browser without performing silent background installation or self-modification.
- **FR-007**: Clicking **Skip This Version** MUST persist the specific release identifier to suppress future automatic reminders for that release across app restarts while still allowing manual update checks to reveal it.
- **FR-008**: Settings (`System → Update & Support`) and the Menu Bar MUST expose a manual **Check for Updates…** action plus clear visual indicators for checking/loading, up-to-date, update-available (with quick jump to download), and failure/retry states.
- **FR-009**: Automatic update channel selection and skipped-release state MUST persist safely across restarts and round-trip cleanly through Settings Backup export, import, and factory reset workflows with backward-compatible decoding for older backup files.
- **FR-010**: All user-visible strings across Settings, Menu Bar, and the reminder card MUST have full English and Simplified Chinese (`zh-Hans`) parity, follow the app's single-layer translucent design tokens across dark and light appearances, and document the strictly opt-out, zero-identifier GitHub lookup behavior in `PRIVACY.md`.

### Key Entities *(include if feature involves data)*

- **UpdateChannel**: User preference defining release eligibility (`stableOnly` vs. `stableAndRollingLatest`).
- **ReleaseCandidate**: Normalized snapshot of a published release containing release kind (`stable` vs. `rollingLatest`), version/tag identifier, commit short/full SHA (when present), publication date, localized/plaintext summary notes, and validated browser destination URL.
- **UpdateCheckOutcome**: Observable result of an automated or manual check (`idle`, `checking`, `upToDate`, `updateAvailable`, or failure summary), along with last successful check timestamp and conditional cache token for throttling/caching.
- **SkippedReleaseRecord**: Persisted identifier of the release version or rolling commit SHA explicitly dismissed by "Skip This Version", paired with a separate cooldown timestamp for "Remind Me Later".

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: When automatic checking is disabled, 0 outbound release-check requests are emitted across app startup, stage switching, sleep/wake cycles, and idle runtime.
- **SC-002**: 100% of test cases across semantic version comparison, rolling `latest` commit comparison, same-commit suppression, draft/prerelease exclusion, and channel filtering evaluate deterministically in under 50 ms per check without false positives.
- **SC-003**: Users complete checking for updates, inspecting the reminder card, and opening the browser download link (or skipping/deferring) in at most 2 clicks without interrupting active keyboard focus or IME composition in foreground windows.
- **SC-004**: 100% of newly introduced update UI strings pass English and Simplified Chinese (`zh-Hans`) key-parity checks and render cleanly across both light and dark macOS appearances without truncation or contrast failures.
- **SC-005**: Update preferences (auto-check toggle, release channel, skipped identifier) preserve 100% state fidelity across app relaunch and Settings Backup export/import cycles.

## Assumptions

- OpenStage continues to distribute signed DMG archives exclusively on GitHub Releases under the repository `sbraveyoung/openstage` using the dual-mode workflow already defined in `.github/workflows/release.yml` (tagged `v*` releases and rolling `latest` releases).
- Unauthenticated public read-only requests to GitHub's public Releases endpoints suffice for the 24-hour background interval and conditional `ETag` polling; users behind strict offline networks can disable automatic checks cleanly.
- Lightweight Option A (opening the GitHub Release page in the browser) satisfies user update delivery expectations without introducing Sparkle, third-party SwiftPM dependencies, or privileged self-replacement code paths.

## Production Acceptance *(mandatory)*

### Scope Boundaries

- **Non-goals**:
  - Zero third-party updater frameworks (no Sparkle or external SwiftPM packages).
  - Zero in-app `.dmg` downloading, SHA-256 verification automation, mounting, or binary self-replacement (reserved out-of-scope per user selection of Option A).
  - No telemetry, usage metrics, machine identifiers, or authenticated user tokens sent with release queries.
  - Does not include changing Stage layout preset mode-switching behavior (user question #1 regarding keeping `macOS Native` / `TileGrid` modes when applying layout presets will be scoped separately if requested).
- **Existing baseline**:
  - Repository `HEAD`: `52f52cbe1da08e5b3511597fa0da25f13ef96646` on branch `main`, app version `0.0.1` (`Resources/Info.plist`), build number `1`.
  - Existing dormant UI & storage: `autoCheckUpdates` boolean exists in `SettingsPreferencesStore`, `SettingsBackup`, and `UpdateSupportSettingsPanel`, with zero backing network/check service.
  - Preserved concurrent dirty baseline from Dec 16: 37 modified tracked files + 2 untracked files (`FocusedElementRoleCache.swift`, `DeepAudit20261213RemediationTests.swift`) documented in `.harness/workspace-baseline.txt`.
- **Read-only boundaries**:
  - All 39 pre-existing dirty/untracked files from Dec 16 MUST remain untouched unless genuinely required by a shared interface (none expected, and any overlap would require explicit re-planning).
  - Existing user workspace/stage persistence stores (`stage-store.journal.json`, `workspace-layout.json`) MUST NOT be altered by update checks.
  - Do not commit, push, or alter `.github/workflows/release.yml` release-publishing cadence.

### Real User And System Verification

- **Primary journey**: Build and launch signed `/Applications/OpenStage.app`; enable automatic checking (or trigger manual "Check for Updates…" in `Settings → System → Update & Support` / Menu Bar) against a real/reproducible GitHub Release payload (or live `sbraveyoung/openstage` release); verify update status, floating non-activating `LiquidGlassPanel` reminder card appearance in both light and dark modes, Menu Bar update item visibility, and default browser launch on "Go to Download".
- **Boundary journey**: Switch Update Channel between "Stable Releases Only" and "Stable + Rolling Latest Builds"; verify rolling `latest` commits matching the stamped build metadata report "Up to Date" (no false alert), whereas a different newer rolling commit triggers only when Dual Channel is selected; test "Skip This Version" and "Remind Me Later" persistence across app relaunch and Settings Backup export/import/reset.
- **Failure and recovery**: Disconnect network / inject rate-limit HTTP 403 & malformed JSON responses: verify background automatic checks produce zero disruptive modal alerts, while manual "Check for Updates…" displays localized inline error feedback with a working retry button; turning OFF `autoCheckUpdates` stops scheduled checks cleanly without crash or leaked timers.
- **Affected real artifact**: Signed `/Applications/OpenStage.app` (`Contents/Info.plist` build commit stamp, `com.openstage.macos` UserDefaults/preferences JSON, Settings window, Menu Bar menu, floating reminder `NSPanel`, and macOS default browser opening the GitHub Release URL).

### Non-Functional Acceptance

- **Reliability and data safety**: Corrupt or unavailable GitHub JSON responses cannot crash OpenStage or corrupt saved preferences; preference writes remain atomic (`DurableFile` / `UserDefaults`), and older backups without channel/skip keys decode cleanly using safe defaults.
- **Security and privacy**: Only validated `https://github.com/sbraveyoung/openstage/...` release URLs may be opened in the browser; `URLRequest` sends zero custom tracking headers, device IDs, or stored API keys; `autoCheckUpdates == false` guarantees zero automatic network requests; `PRIVACY.md` updated to accurately reflect this behavior.
- **Usability and accessibility**: Reminder floating panel MUST keep `canBecomeKey == false` and `canBecomeMain == false` (never stealing focus or breaking CJK IME); Settings & reminder actions meet contrast >= 4.5:1 across dark/light modes, avoid nested double `NSGlassEffectView`, provide >= 44pt comfortable hit areas where applicable, respect `accessibilityReduceMotion`, and prevent truncation/wrapping across EN & `zh-Hans`.
- **Performance and cost**: Launch update check is deferred off the startup critical path; background polling uses `ETag` / `If-None-Match` conditional caching with `>= 24h` cadence so repeated checks consume minimal network/CPU resources.

### Release Evidence And Recovery

- **Standard verification command**: `swift build --build-tests -Xswiftc -warnings-as-errors`, `swift test --no-parallel --filter "^OpenStageTests\."`, `swift test --no-parallel --filter "^OpenStageE2ETests\."`, `./scripts/build_app.sh`, `codesign -dvvv --requirements - build/OpenStage.app`, and `~/.local/bin/gate test --repo . -- swift test --no-parallel --filter "^OpenStageTests\."`.
- **Real-runtime evidence**: Signed `/Applications/OpenStage.app` codesign output confirming Developer ID (`UK7MME38H9`), verified `Contents/Info.plist` build SHA stamp, screenshot/UI state verification of Settings Update & Support panel + Menu Bar + non-activating reminder card in dark/light mode, and observed browser URL launch log.
- **Rollout and rollback**: Can be instantly neutralized by toggling `Check for Updates Automatically` OFF in Settings without data loss; code rollback removes only the newly added update service/UI files cleanly with zero schema migration breakage for existing backups or Stage data.
- **Independent review**: After final edits and verification receipts, spawn a separate review agent (different from implementer) to inspect the diff, run strict build/tests and live app checks independently, and report findings across all priority levels before requesting user acceptance.

### Requirement Traceability

| Requirement | Acceptance test | Real evidence | Owner |
|---|---|---|---|
| FR-001 | Unit & E2E tests for auto-check timer scheduling vs. disabled zero-network guarantee | Test receipt + live toggle verification with zero requests when disabled | OpenStage Maintainer / Implementer |
| FR-002 | Unit tests filtering stable tags vs. rolling `latest` releases per `UpdateChannel` | Test receipt + Settings channel picker screenshot in EN and zh-Hans | OpenStage Maintainer / Implementer |
| FR-003 | Packaging & plist parsing test verifying stamped commit SHA and build date | Built `OpenStage.app` `Info.plist` inspection after `build_app.sh` | OpenStage Maintainer / Implementer |
| FR-004 | Version & rolling-SHA comparison tests covering equal, older, newer, local dev | Serial test receipt showing all boundary assertions passing | OpenStage Maintainer / Implementer |
| FR-005 | UI controller & non-activating panel tests verifying reminder card & focus isolation | Live floating reminder panel inspection & IME focus-preservation check | OpenStage Maintainer / Implementer |
| FR-006 | URL validation tests (official sbraveyoung/openstage repository allowlist) + click flow | Observed default browser opening valid GitHub Release page on click | OpenStage Maintainer / Implementer |
| FR-007 | Skip-version & remind-later state machine tests across relaunch & newer releases | Persisted preferences check & relaunched app suppression verification | OpenStage Maintainer / Implementer |
| FR-008 | Settings ViewModel & MenuBar tests for loading, up-to-date, available, and error states | Live Settings panel & Menu Bar menu verification across states | OpenStage Maintainer / Implementer |
| FR-009 | SettingsBackup round-trip & legacy backup backward-compatibility tests | Test receipt covering encode/decode & factory reset restoration | OpenStage Maintainer / Implementer |
| FR-010 | EN/zh-Hans L10n parity test + theme/contrast/no-double-glass inspection + `PRIVACY.md` | Parity test pass + visual audit in light and dark modes | OpenStage Maintainer / Implementer |
