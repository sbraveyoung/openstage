# Data Model: Daily Rhythm, Stage Curfew & Sleep Wind-Down (`004-daily-rhythm-curfew`)

**Created**: 2026-12-21 | **Spec**: [spec.md](spec.md) | **Research**: [research.md](research.md)

All records live in `Sources/OpenStage/Persistence/DailyRhythmRecords.swift` (pure `Foundation`, zero upper-layer imports), implement `Codable`, `Sendable`, and `Equatable`, and persist strictly locally via `DurableFile` atomic writes (`temp -> F_FULLFSYNC -> rename -> dir fsync`) with corrupt-file `.corrupt` quarantine failing open cleanly.

---

## 1. Persistence File Layout (`AppSupportPaths`)

Root directory: `~/Library/Application Support/OpenStage/` (or injected test root).

| Property on `AppSupportPaths` | Relative Path | Type / Schema | Purpose |
| --- | --- | --- | --- |
| `dailyRhythmDirectory` | `daily-rhythm/` | Directory | Holds Markdown journals exportable in Finder |
| `dailyRhythmConfigURL` | `daily-rhythm-config.json` | `DailyRhythmConfigurationRecord` (`v1`) | Rules, gradual plans, targets, display/audio/nudge/phone prefs, pending tomorrow edits |
| `dailyRhythmRuntimeURL` | `daily-rhythm-runtime.json` | `DailyRhythmRuntimeStateRecord` (`v1`) | Active phase, pass quota, remote/DDC restore ledgers, delivered nudges, shortcut statuses |
| `dailyRhythmJournalURL` | `daily-rhythm-journal.json` | `DailyRhythmJournalRecord` (`v1`) | Shutdown notes, brain-dump entries, emergency pass logs, morning check-ins, 7-day compliance |
| `dailyRhythmShutdownNotesMarkdownURL` | `daily-rhythm/shutdown-notes.md` | UTF-8 Markdown | Human-readable mirror of saved Shutdown Notes |
| `dailyRhythmBrainDumpMarkdownURL` | `daily-rhythm/night-brain-dump.md` | UTF-8 Markdown | Write-only timestamped Night Brain-Dump log |

Corrupt JSON recovery rule: any `DecodingError` quarantines the corrupt file to `<filename>.<timestamp>.corrupt` and returns safe disabled defaults (never locking the user out). Any previously persisted `closedAppIdentifiers`, `pausedServiceIdentifiers`, or `savedDisplayBrightnessEntries` loaded safely prior to reset are attempted for restoration.

---

## 2. Configuration Record (`daily-rhythm-config.json`)

### `DailyRhythmConfigurationRecord` (`SchemaVersioned`, `currentSchemaVersion = 1`)
- `schemaVersion: Int` (`1`)
- `masterEnabled: Bool` (default: `false` so existing OpenStage users experience zero disruption until opt-in)
- `blocks: [RhythmBlockRecord]` (default starter templates available via one-click add or onboarding helper)
- `remoteTargets: [RemoteEntrypointTargetRecord]` (default: `[]`; user-selected only)
- `circadianDisplay: CircadianDisplayConfigRecord`
- `audioGuide: SleepAudioConfigRecord`
- `circadianNudges: CircadianNudgeConfigRecord`
- `bedsidePhoneChecklist: BedsidePhoneChecklistRecord`
- `pendingEdits: [PendingNextDayRuleEditRecord]`

### `RhythmBlockCategory` (`String, Codable, Sendable, CaseIterable`)
- `sleep`, `exercise`, `meal`, `custom`

### `RhythmBlockRecord`
- `id: UUID`
- `name: String` (non-empty trimmed, max 60 chars)
- `category: RhythmBlockCategory`
- `enabled: Bool`
- `startMinutes: Int` (`0..<1440`, minutes since local midnight)
- `endMinutes: Int` (`0..<1440`; `endMinutes <= startMinutes` represents midnight-crossing span)
- `activeWeekdays: Set<Int>` (`1 = Sunday ... 7 = Saturday`, matching `Calendar.component(.weekday)`)
- `windDownMinutes: Int` (`0...60`)
- `lockWorkStages: Bool`
- `lockedStageIDs: [UUID]` (empty when `lockWorkStages == false`)
- `fallbackRestStageID: UUID?` (`nil` = clean desktop)
- `showFullScreenOverlay: Bool`
- `disconnectRemoteEntrypoints: Bool`
- `remoteTargetIDs: [UUID]`
- `preDisconnectWarningMinutes: Int` (`0...30`, default `5`)
- `maxEmergencyPassesPerBlock: Int` (`0...3`, default `1`)
- `emergencyPassDurationMinutes: Int` (`5...30`, default `15`)
- `onWindDownStartShortcutName: String?`
- `onStartShortcutName: String?`
- `onEndShortcutName: String?`
- `gradualPlan: GradualBedtimePlanRecord?`

**Built-in Starter Template Defaults (User Interview Confirmed)**:

| Template | Start–End | Wind-Down | Stage Lock & Overlay | Disconnect Remote | Gradual Plan |
| --- | --- | --- | --- | --- | --- |
| Sleep | `02:00–08:00` → `23:00–07:00` | `25 min` | ON | ON (user picks apps) | ON (`-15 min` / `4` calendar days, wake anchor `08:00 → 07:00`) |
| Lunch | `12:00–13:00` | `5 min` | ON | OFF (user-selectable) | `nil` |
| Afternoon Exercise | `16:30–17:30` | `5 min` | ON | **OFF** (keeps phone remote control online) | `nil` |
| Dinner | `18:30–19:30` | `5 min` | ON | OFF (user-selectable) | `nil` |

### `GradualBedtimePlanRecord`
- `enabled: Bool`
- `paused: Bool` (holding preserves `currentEffectiveStartMinutes` without resetting)
- `initialStartMinutes: Int` (`0..<1440`, default `120` = `02:00`)
- `targetStartMinutes: Int` (`0..<1440`, default `1380` = `23:00`)
- `stepMinutes: Int` (`5...60`, default `15`)
- `advanceMode: GradualAdvanceMode` (`calendarDays` | `compliantNights`)
- `advanceThreshold: Int` (`1...14`, default `4` for calendar days)
- `endTimeStrategy: GradualEndTimeStrategy` (`fixedWakeAnchor` | `shiftWithStart`)
- `targetEndMinutes: Int` (e.g. `420` = `07:00`; clamped so effective duration respects 14h cap)
- `currentEffectiveStartMinutes: Int`
- `currentEffectiveEndMinutes: Int`
- `lastAdvancedCycleKey: String?` (`"YYYY-MM-DD"` cycle start day)
- `compliantStreak: Int`

### `RemoteEntrypointTargetRecord`
- `id: UUID`
- `kind: RemoteEntrypointKind` (`interactiveApp` | `userService`)
- `identifier: String` (bundle ID for `interactiveApp`, user launchctl label for `userService`)
- `displayName: String`
- `autoRestoreOnEnd: Bool` (default `true`)

### `CircadianDisplayConfigRecord`
- `ddcDimmingEnabled: Bool` (default `true`)
- `targetBrightnessPercent: Int` (`5...50`, default `15`)
- `warmOverlayEnabled: Bool` (default `true`)
- `warmOverlayMaxOpacity: Double` (`0.05...0.55`, default `0.28`)

### `SleepAudioConfigRecord`
- `pacerSoundEnabled: Bool` (default `true`)
- `pacerVolume: Double` (`0.0...1.0`, default `0.35`)
- `localAudioFilePath: String?` (absolute path to `.mp3`/`.m4a`/`.wav`, validated before play)

### `CircadianNudgeConfigRecord`
- `morningSunlightEnabled: Bool` (default `true`, triggers `+15 min` after morning Sleep end)
- `caffeineCutoffEnabled: Bool` (default `true`)
- `caffeineLeadMinutes: Int` (`360...720`, default `540` = `9h` before tonight's effective bedtime)
- `warmBathEnabled: Bool` (default `true`)
- `warmBathLeadMinutes: Int` (`45...180`, default `90` = `90m` before tonight's effective bedtime)
- `noNewBigTaskEnabled: Bool` (default `true`)
- `noNewBigTaskLeadMinutes: Int` (`15...120`, default `45` before wind-down start)

### `BedsidePhoneChecklistRecord`
- `iCloudFocusShared: Bool`
- `sleepFocusGrayscaleConfigured: Bool`
- `screenTimeLimitsConfigured: Bool`
- `chargerOutsideBedReach: Bool`
- `morningAutoReverseConfigured: Bool`
- Computed helper: `completedCount: Int` (`0...5`), `isComplete: Bool` (`completedCount == 5`).

### `PendingNextDayRuleEditRecord`
- `id: UUID`
- `target: PendingEditTarget` (`masterSwitchDisabled` | `blockUpdate(RhythmBlockRecord)` | `blockDelete(UUID)`)
- `effectiveCycleKey: String` (`"YYYY-MM-DD"`, earliest cycle after the locked cycle completes)
- `createdAt: Date`

---

## 3. Runtime State Record (`daily-rhythm-runtime.json`)

### `CurfewPhase` (`String, Codable, Sendable`)
- `idle`, `preWindDownCue`, `windDown`, `active`, `temporaryPass`, `ended`

### `DisplayBrightnessRestoreEntry`
- `displayKey: String` (matches `MonitorInfo.stableKey` / external service registry ID)
- `originalBrightness: Int`
- `maxBrightness: Int`
- `capturedAt: Date`

### `ShortcutExecutionRecord`
- `hookKey: String` (`"<blockID>.windDownStart"` | `"<blockID>.start"` | `"<blockID>.end"` | `"manualTest"`)
- `shortcutName: String`
- `succeeded: Bool`
- `message: String`
- `executedAt: Date`

### `DailyRhythmRuntimeStateRecord` (`SchemaVersioned`, `currentSchemaVersion = 1`)
- `schemaVersion: Int` (`1`)
- `activeBlockID: UUID?`
- `cycleKey: String?` (`"YYYY-MM-DD"` start date of active/wind-down cycle)
- `phase: CurfewPhase`
- `phaseEndsAt: Date?`
- `preDisconnectWarningShownForCycle: Bool`
- `passesUsedInCycle: Int`
- `activePassEndsAt: Date?`
- `closedAppIdentifiers: [String]` (only apps actually running when closed by OpenStage)
- `pausedServiceIdentifiers: [String]` (only services actually running when paused by OpenStage)
- `savedDisplayBrightnessEntries: [DisplayBrightnessRestoreEntry]`
- `deliveredNudgeKeys: Set<String>` (format: `"<cycleKey>:<nudgeKind>"`, bounded retention 14 days)
- `lastShortcutStatuses: [String: ShortcutExecutionRecord]`
- `lastReconciledAt: Date`

---

## 4. Journal Record (`daily-rhythm-journal.json`)

### `DailyRhythmJournalRecord` (`SchemaVersioned`, `currentSchemaVersion = 1`)
- `schemaVersion: Int` (`1`)
- `shutdownNotes: [ShutdownNoteRecord]`
- `brainDumpEntries: [NightBrainDumpEntryRecord]`
- `emergencyPasses: [EmergencyPassRecord]`
- `morningCheckIns: [MorningCheckInRecord]`
- `complianceHistory: [DailyComplianceRecord]` (trimmed to last 60 days for bounded file size; UI renders trailing 7 days)

### Record Shapes
- **`ShutdownNoteRecord`**: `id: UUID`, `cycleKey: String`, `createdAt: Date`, `stoppedAt: String`, `tomorrowFirstStep: String`, `strayThoughts: String`, `phoneParkedConfirmed: Bool`, `manualLampDimmedConfirmed: Bool`, `surfacedMorningAt: Date?`.
- **`NightBrainDumpEntryRecord`**: `id: UUID`, `cycleKey: String`, `createdAt: Date`, `text: String`.
- **`EmergencyPassRecord`**: `id: UUID`, `blockID: UUID`, `cycleKey: String`, `grantedAt: Date`, `expiresAt: Date`, `reason: String`, `kind: EmergencyPassKind` (`temporaryPass` | `quitOverride`).
- **`MorningCheckInRecord`**: `id: UUID`, `cycleKey: String`, `recordedAt: Date`, `sleepOnsetEase: Int` (`1...5`), `morningEnergy: Int` (`1...5`), `phoneFreeInBed: Bool?` (`nil` = skipped, `true` = did not scroll in bed, `false` = scrolled in bed).
- **`DailyComplianceRecord`**: `cycleKey: String`, `blockID: UUID`, `completedWithoutExcessOverride: Bool`, `emergencyPassesUsed: Int`, `phoneParked: Bool`, `phoneFreeInBed: Bool?`, `recordedAt: Date`.

---

## 5. Validation Matrix (`DailyRhythmScheduler`)

| Rule | Condition | Result |
| --- | --- | --- |
| Zero duration | `startMinutes == endMinutes` | Reject (`.zeroDuration`) |
| 24-hour lockout | `durationMinutes >= 1440` | Reject (`.fullDayLockout`) |
| Rolling 24h overlay cap | Enabled `showFullScreenOverlay` blocks overlap/union exceeds `840 min` (`14h`) in any rolling 24h window | Reject (`.exceedsMaxDailyOverlayDuration(totalMinutes:)`) |
| Empty weekdays | `activeWeekdays.isEmpty` or contains values outside `1...7` | Reject (`.invalidWeekdays`) |
| Wind-down bounds | `windDownMinutes < 0 || windDownMinutes > 60` | Reject (`.invalidWindDownMinutes`) |
| Denylisted remote target | Target matches OpenStage bundle ID, `devgate`, `com.cua-driver.daemon`, Tailscale, or critical macOS system bundle ID | Reject (`.protectedRemoteTarget(identifier:)`) |
| Invalid shortcut name | Contains `\0` or starts with `-` after trim | Reject (`.invalidShortcutName`) |
| Invalid gradual step | `stepMinutes < 5 || stepMinutes > 60` or `advanceThreshold < 1` | Reject (`.invalidGradualPlan`) |

---

## 6. State Transitions

| From | Event / Condition | To | Side Effects |
| --- | --- | --- | --- |
| `idle` | `now` in `[windDownStart - noNewBigTaskLead, windDownStart)` | `preWindDownCue` | Show non-blocking "No New Big Task" soft nudge (once per cycle) |
| `idle` / `preWindDownCue` | `now` in `[windDownStart, blockStart)` | `windDown` | Fire `onWindDownStart` shortcut (async); start DDC/CI brightness ramp + warm amber veil; show menu bar countdown & Wind-Down card (Shutdown Note + Phone Parked / Manual Lamp); trigger 5-min pre-disconnect warning |
| `windDown` / `idle` (wake jump) | `now` in `[blockStart, blockEnd)` | `active` | Record pre-dim DDC brightness (if not yet captured); switch away from locked Stages to Rest Stage / clean desktop; install Stage switch guard; display full-screen desk-away overlay on all displays; disconnect selected running interactive remote apps & start relaunch blocker; fire `onStart` shortcut (async) |
| `active` | Emergency Pass confirmed (`60s` countdown + exact phrase + quota available) | `temporaryPass` | Record `EmergencyPassRecord`; suspend Stage guard, overlays, relaunch blocker; restore DDC brightness temporarily; start `15m` countdown badge |
| `temporaryPass` | `now >= activePassEndsAt` (still `< blockEnd`) | `active` | Re-engage Stage guard, overlays, DDC dim, remote disconnect/relaunch block |
| `active` / `temporaryPass` | `now >= blockEnd` (or post-sleep/restart wake past `blockEnd`) | `ended` → `idle` | Lift Stage guard, dismiss overlays & warm veil, restore DDC brightness, auto-relaunch recorded `closedAppIdentifiers` & resume `pausedServiceIdentifiers`, clear restored ledger entries, fire `onEnd` shortcut (async), apply eligible `PendingNextDayRuleEditRecord`s, advance `GradualBedtimePlanRecord`, queue next-morning Shutdown Note handoff & 3s Morning Check-In & `+15m` Sunlight nudge |
