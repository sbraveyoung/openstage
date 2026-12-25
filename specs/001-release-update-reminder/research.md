# Research & Architectural Decisions: GitHub Release Update Awareness (`001-release-update-reminder`)

**Date**: 2026-12-17 | **Spec**: [spec.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/001-release-update-reminder/spec.md)

## Decision 1: GitHub Releases Query Endpoint & Dual-Channel Matching

- **Decision**: Query the public GitHub Releases list endpoint (`GET https://api.github.com/repos/sbraveyoung/openstage/releases?per_page=10`) with headers `Accept: application/vnd.github+json`, `X-GitHub-Api-Version: 2022-11-28`, and conditional cache header `If-None-Match` (`ETag`), excluding `draft == true` entries.
- **Rationale**: Inspection of `.github/workflows/release.yml` shows OpenStage publishes two release streams with `make_latest: true`: semantic tags (`v*`, e.g., `v0.0.2`) and rolling `main` branch builds (`tag_name: "latest"`, title `"OpenStage Latest (<sha7>)"`, `target_commitish` / SHA). Calling `/releases/latest` alone would cause a subsequent `main` rolling release to shadow an intervening `v0.0.2` formal release when the user configures the **Stable Releases Only** channel. Fetching the top 10 releases (~10 KB JSON) lets a single conditional HTTP query evaluate **both** channels accurately without losing either stream.
- **Alternatives Considered**:
  - Calling `/releases/latest` only — rejected because rolling `latest` releases overwrite `latest` and hide formal semver tags from `stableOnly` users.
  - Using Sparkle (`sparkle-project/Sparkle`) — rejected because `AGENTS.md` and `Package.swift` enforce strictly zero third-party SwiftPM dependencies.

## Decision 2: Build Commit & Timestamp Stamping in Packaging Script

- **Decision**: Stamp `OSBuildCommitSHA` (`git rev-parse HEAD`) and `OSBuildTimestamp` (UTC ISO-8601 `date -u +"%Y-%m-%dT%H:%M:%SZ"`) into the assembled `build/OpenStage.app/Contents/Info.plist` using `/usr/libexec/PlistBuddy` inside `scripts/build_app.sh` right after copying `Resources/Info.plist` and before codesigning.
- **Rationale**: Tracked `Resources/Info.plist` retains clean version `0.0.1` without creating dirty git diffs on every commit, while built `.app` bundles carry exact commit identity. When evaluating the `stableAndRollingLatest` channel:
  1. Newer formal semver tags (`tagName` parsing as `X.Y.Z > local CFBundleShortVersionString`, ignoring `prerelease` unless opted into rolling) always qualify.
  2. Rolling `latest` releases extract their 7-to-40 hex commit SHA from release title `OpenStage Latest (<sha7>)` or fallback `target_commitish` (excluding raw branch names like `"main"`). If the remote rolling SHA prefix matches local `OSBuildCommitSHA` (or local `OSBuildTimestamp >= remote.publishedAt` when comparing same/newer local builds, or when local build lacks `OSBuildCommitSHA` such as unbundled `swift test`), OpenStage reports "Up to Date" or avoids false-positive rolling popups.
- **Alternatives Considered**:
  - Mutating tracked `Resources/Info.plist` on every build — rejected because it causes continuous git churn in working trees and CI.
  - Comparing only `CFBundleShortVersionString` — rejected because `release.yml` rolling builds stay on `latest` without incrementing `CFBundleShortVersionString`, making rolling build detection impossible.

## Decision 3: Layer Separation, HTTP Abstraction & Non-Activating Reminder UI

- **Decision**:
  - **Domain & Service (`OpenStageCore`, `Sources/OpenStage/Core/Updates/`)**: Pure Swift types (`UpdateChannel`, `BuildVersionStamp`, `SemanticVersion`, `ReleaseCandidate`, `UpdateCheckState`), `ReleaseComparisonEvaluator`, `ReleaseURLValidator` (allowlisting `https` host `github.com` with path prefix `/sbraveyoung/openstage/releases` or `/sbraveyoung/openstage` fallback, rejecting arbitrary redirects/schemes), `ReleaseHTTPFetching` protocol + `URLSessionReleaseFetcher` (no device headers, no API keys, no cookies via ephemeral `URLSessionConfiguration`), and `@MainActor @Observable ReleaseUpdateCoordinator` handling startup delay (15s), 24-hour background timer, Task coalescing, and snooze/skip rules.
  - **Reminder Overlay (`OpenStageUI`, `Sources/OpenStage/UI/Overlays/UpdateReminderController.swift`)**: `UpdateReminderPanel: LiquidGlassPanel` overriding `canBecomeKey { false }` and `canBecomeMain { false }` with `FirstMouseHostingView` (pattern matching `DisconnectedDisplayReminderController.swift`), styled with single-layer `GlassSurface` + `ObsidianTheme` tokens (no nested double `NSGlassEffectView`, dark & light >= 4.5:1 contrast, bounded scrollable release summary, `accessibilityReduceMotion` fade fallback, `<= 2`-click actions: **Go to Download**, **Skip This Version**, **Remind Me Later**).
  - **Settings & Menu Bar Integration (`OpenStageUI` & `OpenStage`)**: Wire `UpdateSupportSettingsPanel.swift` (`autoCheckUpdates` toggle, `UpdateChannel` Picker with `.labelsHidden()`, inline "Check for Updates…" button + loading/up-to-date/update-available/error status row) and `MenuBarManager.swift` ("Update Available: vX.Y.Z" conditional highlighted item + "Check for Updates…" menu item) via narrow `@MainActor` callbacks in `SettingsModels.swift`, wired in `SettingsWiring.swift` / `AppContainer.swift`.
- **Rationale**: Preserves OpenStage's strict six-layer acyclic target graph (`OpenStagePersistence` -> `OpenStageSystem` -> `OpenStageLayout` -> `OpenStageCore` -> `OpenStageUI` -> `OpenStage`), makes all network & timing logic 100% deterministic in headless `swift test` via mock `ReleaseHTTPFetching` & injected `() -> Date` clocks, and prevents focus theft or CJK IME interruption.

## Decision 4: Backward-Compatible Persistence, Backup & Privacy Documentation

- **Decision**:
  - Store `updateChannelRaw`, `skippedUpdateIdentifier`, `updateRemindLaterUntilEpoch`, `cachedUpdateETag`, and `lastUpdateCheckEpoch` inside `SettingsPreferencesStore.ExtendedPreferencesRecord` (`decodeIfPresent` defaults: `.stableOnly` for `updateChannel`, `nil` for skip/cooldown/ETag/timestamp).
  - Add optional `updateChannelRawValue: String?` and `skippedUpdateIdentifier: String?` to `SettingsBackupDocument` (`Sources/OpenStage/Persistence/SettingsBackup.swift`) using `decodeIfPresent`, preserving compatibility with all existing schema v1 JSON backups (`GeneralPreferencesRecord` untouched).
  - Update `PRIVACY.md` to document the opt-out public GitHub Releases query (`autoCheckUpdates == false` sends zero requests; when enabled, sends zero device identifiers, analytics, or credentials).
- **Alternatives Considered**:
  - Modifying `GeneralPreferencesRecord` or bumping `schemaVersion` — rejected to maintain seamless round-tripping with existing `OpenStage-Backup.json` fixtures and tests.
