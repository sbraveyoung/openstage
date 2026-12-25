# Data Model: Feature `005-display-focus-phone-sync`

**Feature**: `005-display-focus-phone-sync` | **Date**: 2026-12-21 | **Spec**: [spec.md](spec.md)

All persisted DTOs live in `OpenStagePersistence` (zero upper-layer dependencies), use `Codable, Sendable, Equatable`, decode backward-compatibly via `decodeIfPresent` defaults (so all existing Feature 003 and Feature 004 JSON files load with zero loss), and save atomically via `DurableFile` (`F_FULLFSYNC`, atomic rename, `.corrupt` quarantine fail-open).

---

## 1. Storage Paths (`AppSupportPaths` additions)

- Existing `daily-rhythm-config.json` (extended with optional V3 fields, all backward-compatible)
- Existing `daily-rhythm-journal.json` (extended with optional eye-care & deep-work log arrays)
- New `display-control-config.json` — Wave 2 external display preferences, warm presets, keyboard takeover, saved resolution presets & relative display origins
- New `focus-intelligence.json` — Wave 3 Stage breadcrumbs, Stage principles/soft budgets, daily Stage focus duration ledger, ambient soundscape settings, spotlight toggle & selected curtain theme ID

---

## 2. Wave 1 DTOs (Extensions to `DailyRhythmRecords.swift`)

### `SleepSettleAutoAction` (Enum)
- `none` (default in Dry-Run and initial setup)
- `displaySleep` (turn display off via `/usr/bin/pmset displaysleepnow`)
- `lockScreen` (lock OS session via `SACLockScreenImmediate`, fallback to `displaySleep`)

### `CurtainLockPolicyRecord` (added as `curtainLockPolicy: CurtainLockPolicyRecord` on `DailyRhythmConfigurationRecord`)
- `keepAwakeDuringBreak: Bool = true` (applies to non-sleep full-screen curtains)
- `autoActionOnSleepSettle: SleepSettleAutoAction = .none`
- `settleDelayMinutes: Int = 3` (clamped `1...15`)
- `reCoverOnUnlock: Bool = true`

### `PhoneStatusBridgeConfigRecord` (added as `phoneStatusBridge: PhoneStatusBridgeConfigRecord` on `DailyRhythmConfigurationRecord`)
- `enabled: Bool = false` (safe default: zero listeners when disabled)
- `preferredPort: UInt16 = 18421` (fallback scan `18421...18440`)
- `registerWithDevgate: Bool = true`
- `serviceName: String = "rhythm"` (validated against `^[a-z0-9_-]{1,24}$`)

### `PhoneStatusSnapshot` (Runtime-only read-only DTO, never persisted)
- `schemaVersion: Int = 1`
- `phase: CurfewPhase`
- `phaseLabelZH: String`
- `phaseLabelEN: String`
- `blockName: String?`
- `isDryRun: Bool`
- `isDeepWorkActive: Bool`
- `endsAtISO8601: String?`
- `remainingSeconds: Int?`
- `nextBlockName: String?`
- `nextBlockStartISO8601: String?`
- `todayExerciseSets: Int`
- `updatedAtISO8601: String`
- **Privacy invariant**: Zero shutdown notes, zero brain-dump text, zero Stage names, zero window titles, zero override reasons.

---

## 3. Wave 2 DTOs (`Sources/OpenStage/Persistence/DisplayControlRecords.swift`)

### `DisplayWarmPreset` (Enum)
- `daylight` (`softwareDimOpacity: 0.0`, `warmTintOpacity: 0.0`)
- `eveningWarm` (`softwareDimOpacity: 0.12`, `warmTintOpacity: 0.22`)
- `nightCandle` (`softwareDimOpacity: 0.35`, `warmTintOpacity: 0.42`)

### `DisplayInputSourcePreset` (Enum, VCP `0x60` values)
- `hdmi1 = 0x11`
- `hdmi2 = 0x12`
- `displayPort1 = 0x0F`
- `displayPort2 = 0x10`
- `usbC = 0x1B`

### `DisplayResolutionPresetRecord`
- `displayKey: String`
- `label: String` (e.g., `"2560×1440 HiDPI 120Hz"`)
- `logicalWidth: Int`
- `logicalHeight: Int`
- `pixelWidth: Int`
- `pixelHeight: Int`
- `refreshRateHz: Double`
- `isHiDPI: Bool`

### `SavedDisplayArrangementRecord`
- `displayKey: String`
- `originX: Int`
- `originY: Int`
- `preferredResolution: DisplayResolutionPresetRecord?`
- `updatedAt: Date`

### `PerDisplayControlPreferenceRecord`
- `displayKey: String`
- `softwareDimOpacity: Double = 0.0` (clamped `0.0...0.75`)
- `warmPreset: DisplayWarmPreset = .daylight`
- `warmTintOpacity: Double = 0.0` (clamped `0.0...0.55`)
- `lastKnownContrast: Int?` (`0...100`)
- `lastKnownVolume: Int?` (`0...100`)
- `lastInputSourceCode: UInt16?`

### `DisplayControlConfigurationRecord` (`display-control-config.json`)
- `schemaVersion: Int = 1`
- `nativeKeyTakeoverEnabled: Bool = false` (safe default: OS handles keys until opted in)
- `restoreLayoutOnReconnect: Bool = true`
- `perDisplayPreferences: [String: PerDisplayControlPreferenceRecord] = [:]`
- `savedArrangements: [String: SavedDisplayArrangementRecord] = [:]`

---

## 4. Wave 3 DTOs (`Sources/OpenStage/Persistence/FocusIntelligenceRecords.swift` + journal extensions)

### `AmbientSoundscapeKind` (Enum)
- `pinkNoise`
- `brownNoise`
- `gentleRain`

### `CurtainThemeID` (Enum)
- `nocturnalAmber` (`unlockActiveDays: 0`)
- `alpineAurora` (`unlockActiveDays: 3`)
- `frostMist` (`unlockActiveDays: 7`)
- `deepIndigo` (`unlockActiveDays: 14`)

### `AmbientSoundscapeConfigRecord`
- `selectedKind: AmbientSoundscapeKind = .brownNoise`
- `volume: Double = 0.35` (clamped `0.0...1.0`)
- `autoPlayWithDeepWork: Bool = false`
- `fadeInSeconds: Double = 2.0` (clamped `0.5...6.0`)
- `fadeOutSeconds: Double = 1.5` (clamped `0.5...6.0`)

### `StageBreadcrumbNoteRecord`
- `stageID: UUID`
- `noteText: String` (trimmed, capped at `160` characters)
- `updatedAt: Date`

### `StageIntentionRuleRecord`
- `stageID: UUID`
- `principles: [String]` (capped at `3` non-empty entries, each max `120` characters)
- `softDailyBudgetMinutes: Int?` (nil or clamped `10...720`)
- `showOnEntry: Bool = true`

### `StageDailyFocusRecord`
- `cycleKey: String` (`YYYY-MM-DD`)
- `secondsByStageID: [UUID: Int]` (retained for 30 days)

### `FocusIntelligenceConfigurationRecord` (`focus-intelligence.json`)
- `schemaVersion: Int = 1`
- `visualSpotlightEnabled: Bool = false`
- `visualSpotlightOpacity: Double = 0.20` (clamped `0.08...0.45`)
- `soundscape: AmbientSoundscapeConfigRecord = .init()`
- `selectedCurtainTheme: CurtainThemeID = .nocturnalAmber`
- `breadcrumbsByStageID: [UUID: StageBreadcrumbNoteRecord] = [:]`
- `intentionRulesByStageID: [UUID: StageIntentionRuleRecord] = [:]`
- `dailyStageFocusLedger: [StageDailyFocusRecord] = []`

### Journal Extensions (`DailyRhythmJournalRecord` — optional backward-compatible fields)
- `deepWorkSessionLogs: [DeepWorkSessionLogRecord] = []` (`cycleKey`, `startedAt`, `endedAt`, `durationMinutes`, `completedNaturally`, `focusLabel`, capped at `200`)
- `eyeCareBreakLogs: [EyeCareBreakLogRecord] = []` (`cycleKey`, `completedAt`, capped at `400`)

### Computed View Models (Never Persisted)
- `HabitRadarSummary`: `bodyScore`, `focusScore`, `visionScore`, `rhythmScore` (`0...100`), `activeDaysStreak`, `longestStreak`, `unlockedThemes: [CurtainThemeID]`, `nextUnlockTheme: CurtainThemeID?`, `daysToNextUnlock: Int?`
- `DailyWrapUpSummary`: `cycleKey`, `totalDeepWorkMinutes`, `topStageDurations: [(stageID: UUID, stageName: String, minutes: Int)]`, `exerciseSets`, `exerciseRepsSummary`, `todayOneWin`

---

## 5. Validation Rules & State Transitions

1. All numeric config inputs are clamped deterministically on `init` and mutation (no crashes on corrupt/extreme values).
2. `PhoneStatusBridgeConfigRecord.serviceName` must match `^[a-z0-9_-]{1,24}$`; invalid values fall back to `"rhythm"`.
3. `CurtainLockPolicyRecord.autoActionOnSleepSettle` is strictly ignored while `dryRunModeEnabled == true`.
4. `StageIntentionRuleRecord.principles` keeps at most `3` non-empty trimmed items.
5. `DisplayResolutionPresetRecord` switches ALWAYS start a 15-second confirmation window; if unconfirmed (or timer expires), previous `CGDisplayMode` is restored automatically.
6. Corrupt JSON files (`display-control-config.json`, `focus-intelligence.json`) are quarantined with a `.corrupt.<timestamp>` suffix and replaced with safe defaults plus a visible warning banner (matching Feature 004 fail-open discipline).
