# Data Model: GitHub Release Update Awareness (`001-release-update-reminder`)

**Date**: 2026-12-17 | **Spec**: [spec.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/001-release-update-reminder/spec.md)

## 1. Domain Enums & Value Types (`OpenStagePersistence` / `OpenStageCore`)

### `UpdateChannel`
- `case stableOnly = "stableOnly"` — Matches published non-draft, non-prerelease semantic version tags (`vX.Y.Z`) strictly newer than the running `CFBundleShortVersionString`.
- `case stableAndRollingLatest = "stableAndRollingLatest"` — Matches eligible semantic version tags **and** non-draft rolling `latest` releases from commits newer than the running `OSBuildCommitSHA` / `OSBuildTimestamp`.
- Default fallback when unconfigured: `.stableOnly`.

### `ReleaseKind`
- `case stable` — Formal semantic tag (`vX.Y.Z`).
- `case rollingLatest` — Rolling `latest` tag (`OpenStage Latest (<sha7>)`).

### `BuildVersionStamp`
- `shortVersion: String` — From `Bundle.main.infoDictionary["CFBundleShortVersionString"]` (fallback `"0.0.1"`).
- `buildNumber: String` — From `CFBundleVersion` (fallback `"1"`).
- `commitSHA: String?` — Normalized lowercase hex SHA from `OSBuildCommitSHA` (optional when running unbundled tests).
- `buildTimestamp: Date?` — Parsed ISO-8601 date from `OSBuildTimestamp`.

### `SemanticVersion` (`Comparable`, `Hashable`, `Sendable`)
- Fields: `major: Int`, `minor: Int`, `patch: Int`.
- Accepts optional leading `v` or `V` (e.g., `"v0.0.2"`, `"0.1.0"`). Rejects non-semver tags like `"latest"` or malformed strings.

### `ReleaseCandidate` (`Identifiable`, `Equatable`, `Sendable`)
- `id: String` — Canonical deduplication and skip identifier:
  - Formal stable: `"tag:\(normalizedVersionString)"` (e.g., `"tag:0.0.2"`).
  - Rolling latest: `"rolling:\(shortCommitSHA)"` (e.g., `"rolling:52f52cb"`).
- `kind: ReleaseKind`
- `tagName: String` — Original tag (`"v0.0.2"` or `"latest"`).
- `displayTitle: String` — Human-readable display label (e.g., `"v0.0.2"` or `"Latest (52f52cb)"`).
- `commitSHA: String?` — Extracted commit SHA for rolling comparisons.
- `publishedAt: Date` — Remote release `published_at` (or `created_at` fallback).
- `summaryNotes: String` — Truncated/sanitized plain release notes (falls back cleanly when remote body is empty).
- `htmlURL: URL` — Verified `https://github.com/sbraveyoung/openstage/releases...` browser destination.

### `UpdateCheckState` (`Equatable`, `Sendable`)
- `case idle`
- `case checking`
- `case upToDate(checkedAt: Date)`
- `case updateAvailable(ReleaseCandidate, checkedAt: Date)`
- `case failed(UpdateCheckErrorKind, message: String, checkedAt: Date)` (`offline`, `rateLimited`, `httpError`, `invalidPayload`)

## 2. Persistence & Backup Schema Additions

### `SettingsPreferencesStore.ExtendedPreferencesRecord`
- `updateChannelRaw: String` (default `UpdateChannel.stableOnly.rawValue`)
- `skippedUpdateIdentifier: String?` (default `nil`)
- `updateRemindLaterUntilEpoch: TimeInterval?` (default `nil`)
- `cachedUpdateETag: String?` (default `nil`)
- `lastUpdateCheckEpoch: TimeInterval?` (default `nil`)

### `SettingsBackupDocument` (`Sources/OpenStage/Persistence/SettingsBackup.swift`)
- `public var updateChannelRawValue: String?` (decoded via `decodeIfPresent`, exported from `preferencesStore.updateChannel.rawValue`, reset to `.stableOnly` on factory reset).
- `public var skippedUpdateIdentifier: String?` (decoded via `decodeIfPresent`, cleared on factory reset).
- Ephemeral runtime state (`cachedUpdateETag`, `updateRemindLaterUntilEpoch`, `lastUpdateCheckEpoch`) is intentionally **excluded** from portable backups.

## 3. State Transitions & Suppression Invariants

1. **Disabled Auto-Check (`autoCheckUpdates == false`)**:
   - Scheduled startup check & 24-hour periodic task are cancelled immediately.
   - Zero background network calls emitted; manual **Check for Updates…** still runs on explicit user click.
2. **Comparison Order (`ReleaseComparisonEvaluator`)**:
   - Filter out `draft == true` releases; validate `htmlURL` host & path before inclusion.
   - Find highest eligible `.stable` candidate where `remoteVersion > localVersion`.
   - If `channel == .stableAndRollingLatest`, inspect non-draft `"latest"` release: eligible if its extracted commit SHA is valid, differs in prefix from `local.commitSHA` (when local SHA exists), and its `publishedAt` is strictly newer than `local.buildTimestamp` (or local `OSBuildCommitSHA` is present and differs while no local timestamp prevents comparison; never triggers if local SHA matches remote SHA prefix).
   - If both a newer `.stable` tag and a newer rolling build exist, compare timestamps or prefer formal `.stable` unless rolling build is strictly newer after the formal release.
3. **Reminder Presentation & Actions**:
   - Automatic reminder fires only when `state == .updateAvailable(candidate)` AND `candidate.id != skippedUpdateIdentifier` AND `(remindLaterUntil == nil || now >= remindLaterUntil)`.
   - **Go to Download**: validates `candidate.htmlURL`, opens default browser via URL opener, closes floating card.
   - **Skip This Version**: persists `skippedUpdateIdentifier = candidate.id`, closes card; suppresses future auto popups until a different `candidate.id` wins comparison.
   - **Remind Me Later**: persists `updateRemindLaterUntil = now + 86_400`, closes card; Menu Bar & Settings still display "Update Available".
   - **Manual Check**: clears snooze suppression in-session for explicit check output and surfaces skipped versions inline with "Open Release Page".
