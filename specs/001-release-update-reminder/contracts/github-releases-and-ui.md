# External & UI Contracts: GitHub Release Update Awareness (`001-release-update-reminder`)

**Date**: 2026-12-17 | **Spec**: [spec.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/001-release-update-reminder/spec.md)

## 1. GitHub Releases HTTP Client Contract

- **Request**:
  - Method & Endpoint: `GET https://api.github.com/repos/sbraveyoung/openstage/releases?per_page=10`
  - Required Headers: `Accept: application/vnd.github+json`, `X-GitHub-Api-Version: 2022-11-28`, `User-Agent: OpenStage/<version>`
  - Conditional Header (when `cachedUpdateETag` is present): `If-None-Match: <etag>`
  - Forbidden Data: zero cookies, zero authorization tokens, zero hardware UUIDs, zero installation IDs, zero stage/window metadata.
- **Response Handling**:
  - `200 OK`: Decode array of release DTOs (`tag_name`, `name`, `draft`, `prerelease`, `target_commitish`, `published_at`, `created_at`, `body`, `html_url`), save response `ETag` header if present, evaluate against `BuildVersionStamp` and `UpdateChannel`.
  - `304 Not Modified`: Update `lastUpdateCheckEpoch` without invalidating cached state or surfacing false updates.
  - `403 Forbidden` / `429 Too Many Requests`: Map to `.rateLimited` (silent in background auto-check; concise localized status + retry in manual check).
  - Transport/Offline error or invalid JSON: Map to `.offline` / `.invalidPayload` (silent in background auto-check; localized status in manual check).
- **Download Navigation Allowlist (Option A)**:
  - Before invoking `NSWorkspace.shared.open`, `ReleaseURLValidator` MUST verify `scheme == "https"`, `host?.lowercased() == "github.com"`, and `path` starts with `"/sbraveyoung/openstage/"`. Any non-matching `html_url` from untrusted payload is rejected before browser handoff.

## 2. Settings Panel Contract (`UpdateSupportSettingsPanel`)

Inside `Section("Version & Updates")`:
1. Existing `Version` row (`OpenStage <version> (<build>)` + short commit SHA if embedded, e.g., `OpenStage 0.0.1 (1 · 52f52cb)`).
2. Existing `macOS` row and existing `Check for Updates Automatically` (`autoCheckUpdates`) `Toggle`.
3. New **Release Channel** `Picker` (`.labelsHidden()`, horizontal alignment matching `AGENTS.md` §6.1.2):
   - Option A: **Stable Releases Only** (`vX.Y.Z`)
   - Option B: **Stable + Rolling Latest Builds**
4. **Manual Check & Live Status Row**:
   - **Check for Updates…** button (shows inline progress spinner and disables duplicate requests while checking).
   - Compact status line showing one of:
     - Checking… (`ProgressView().controlSize(.small)`)
     - Up to date (with relative/formatted last check time)
     - Update available (`<displayTitle>` + **"View Update…"** / **"Open Download Page"** button)
     - Offline / Rate-limited / Error message + **"Retry"** button
   - If a version was previously skipped, show subtle "Skipped `<id>`" indicator with **"Clear Skipped Version"** button.

## 3. Floating Non-Activating Reminder Card Contract (`UpdateReminderController`)

- **Window & Focus Behavior**:
  - `LiquidGlassPanel` subclass (`canBecomeKey == false`, `canBecomeMain == false`), window level `.floating` / `>= .statusBar`, `FirstMouseHostingView` so single click triggers buttons immediately without activating OpenStage over active apps or breaking CJK IME composition (`NSTextView.hasMarkedText()`).
  - Top-right screen placement (`screen.visibleFrame` inset 24pt), single-layer `GlassSurface` + `ObsidianTheme` colors (zero nested `NSGlassEffectView`), >= 4.5:1 contrast in dark & light modes, honors `accessibilityReduceMotion`.
- **Content & Controls**:
  - App icon / sparkle symbol + Title: **"Update Available — <displayTitle>"** + channel badge (`Formal Release` / `Rolling Latest`).
  - Bounded `ScrollView` (max height ~140pt) for plain-text release summary notes with empty-notes localized fallback.
  - Action row (comfortable click targets, clear visual hierarchy):
    - Primary: **"Go to Download"** (opens verified release `htmlURL` in default browser, closes panel)
    - Secondary: **"Remind Me Later"** (24h snooze, closes panel)
    - Subtle / Tertiary: **"Skip This Version"** (persists `skippedUpdateIdentifier`, closes panel)

## 4. Menu Bar Contract (`MenuBarManager`)

- Bottom system section (above `Settings…`):
  - **When an update is available**: Highlighted item **"Update Available: <displayTitle>…"** (opens reminder card or brings update status forward).
  - Always present: **"Check for Updates…"** (triggers coalesced manual check and opens Settings/reminder feedback).

## 5. Bilingual Localization Keys (`en.lproj` & `zh-Hans.lproj`)

Every key MUST exist identically in both `Resources/Localizations/en.lproj/Localizable.strings` and `Resources/Localizations/zh-Hans.lproj/Localizable.strings`:
- `settings.update_support.channel_label`
- `settings.update_support.channel.stable_only`
- `settings.update_support.channel.stable_and_rolling`
- `settings.update_support.check_now`
- `settings.update_support.checking`
- `settings.update_support.status.up_to_date`
- `settings.update_support.status.up_to_date_checked_at`
- `settings.update_support.status.available`
- `settings.update_support.status.last_checked_never`
- `settings.update_support.status.error_offline`
- `settings.update_support.status.error_rate_limited`
- `settings.update_support.status.error_generic`
- `settings.update_support.view_update`
- `settings.update_support.retry_check`
- `settings.update_support.clear_skipped`
- `updates.reminder.title`
- `updates.reminder.badge.stable`
- `updates.reminder.badge.rolling`
- `updates.reminder.empty_notes`
- `updates.reminder.download_action`
- `updates.reminder.remind_later`
- `updates.reminder.skip_version`
- `updates.alert.up_to_date_title`
- `menubar.check_for_updates`
- `menubar.update_available_fmt`
