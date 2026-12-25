# Interface Contracts: Daily Rhythm, Stage Curfew & Sleep Wind-Down (`004-daily-rhythm-curfew`)

**Created**: 2026-12-21 | **Spec**: [spec.md](spec.md) | **Data Model**: [data-model.md](data-model.md)

---

## 1. Layer 1 — `OpenStagePersistence`

### `DailyRhythmStoring` (`Sources/OpenStage/Persistence/DailyRhythmStore.swift`)
```swift
public struct DailyRhythmLoadResult<T: Sendable>: Sendable {
    public let value: T
    public let quarantinedURL: URL?
    public let warning: String?
}

public protocol DailyRhythmStoring: Sendable {
    func loadConfiguration() -> DailyRhythmLoadResult<DailyRhythmConfigurationRecord>
    func saveConfiguration(_ config: DailyRhythmConfigurationRecord) throws

    func loadRuntimeState() -> DailyRhythmLoadResult<DailyRhythmRuntimeStateRecord>
    func saveRuntimeState(_ state: DailyRhythmRuntimeStateRecord) throws

    func loadJournal() -> DailyRhythmLoadResult<DailyRhythmJournalRecord>
    func saveJournal(_ journal: DailyRhythmJournalRecord) throws

    func appendShutdownNoteMarkdown(_ note: ShutdownNoteRecord) throws
    func appendBrainDumpMarkdown(_ entry: NightBrainDumpEntryRecord) throws
}
```
- **Contract**: Uses `DurableFile` atomic temp-file + `F_FULLFSYNC` + `rename` + dir `fsync`. Any `DecodingError` quarantines the bad file to `.corrupt` and returns safe defaults (`masterEnabled = false`, empty ledgers) without throwing unhandled lockouts.

---

## 2. Layer 2 — `OpenStageSystem`

### `DisplayBrightnessControlling` (`Sources/OpenStage/System/Display/DisplayDDCBridge.swift`)
```swift
public struct DisplayBrightnessReading: Sendable, Equatable {
    public let displayKey: String
    public let displayName: String
    public let current: Int
    public let maximum: Int
}

public enum DisplayDDCStatus: Sendable, Equatable {
    case supported(displays: [DisplayBrightnessReading])
    case unavailableFallbackToSoftware(reason: String)
}

public protocol DisplayBrightnessControlling: Sendable {
    func probeExternalDisplays() async -> DisplayDDCStatus
    func readBrightness(displayKey: String) async -> DisplayBrightnessReading?
    func setBrightness(displayKey: String, value: Int, maximum: Int) async -> Bool
}
```
- **DDC/CI Wire Contract**:
  - Apple Silicon `IOAVService` resolved dynamically via `dlopen`/`dlsym` inside `Sources/OpenStage/System/Display/DisplayDDCBridge.swift`.
  - Slave address `0x37`, sub-address `0x51`, VCP opcode `0x10` (Luminance), XOR checksum byte.
  - Set packet bytes: `[0x84, 0x03, 0x10, UInt8(hi), UInt8(lo), checksum]`.
  - Get packet bytes: `[0x82, 0x01, 0x10, checksum]`.
  - Background serial queue only; clamped to `0...maximum`; `2–3` bounded retries with `>= 40 ms` spacing; returns `false` / `.unavailableFallbackToSoftware` cleanly when unsupported or DDC/CI disabled in OSD.

### `SystemShortcutRunning` (`Sources/OpenStage/System/Lifecycle/SystemShortcutRunner.swift`)
```swift
public protocol SystemShortcutRunning: Sendable {
    func listShortcuts() async -> Result<[String], ShortcutRunnerError>
    func runShortcut(named name: String, timeout: Duration) async -> ShortcutExecutionRecord
}
```
- **CLI Invocation Contract**:
  - Uses `UserActionProcessSupervising` (`UserActionProcessSupervisor`) with executable `/usr/bin/shortcuts`.
  - List: `arguments: ["list"]`, timeout `8s`.
  - Run: `arguments: ["run", trimmedName]`, timeout `10s` (never shell-interpolated; rejects names containing `\0` or starting with `-`).

### `RemoteEntrypointControlling` (`Sources/OpenStage/System/Lifecycle/RemoteEntrypointController.swift`)
```swift
public protocol RemoteEntrypointControlling: Sendable {
    func isTargetProtected(kind: RemoteEntrypointKind, identifier: String) -> Bool
    func runningInteractiveAppIdentifiers(matching targetBundleIDs: Set<String>) -> [String]
    func terminateInteractiveApp(bundleIdentifier: String) -> Bool
    func relaunchInteractiveApp(bundleIdentifier: String) async -> Bool
    func isUserServiceRunning(label: String) async -> Bool
    func pauseUserService(label: String) async -> Bool
    func resumeUserService(label: String) async -> Bool
    func startRelaunchObserver(
        blockedBundleIDsProvider: @escaping @Sendable () -> Set<String>,
        onRelaunchIntercepted: @escaping @MainActor (String) -> Void
    )
    func stopRelaunchObserver()
}
```
- **Safety Denylist Contract** (unconditionally protected):
  - `Bundle.main.bundleIdentifier` (OpenStage itself)
  - `devgate` / `com.local.devgate` / `com.cua-driver.daemon` / `io.tailscale.*` / `com.tailscale.*`
  - `com.apple.finder`, `com.apple.loginwindow`, `com.apple.WindowServer`, `com.apple.dock`, `com.apple.SystemUIServer`, `com.apple.controlcenter`, `com.apple.notificationcenterui`
- **Process Preservation Contract**: Calls graceful `NSRunningApplication.terminate()` only on user-selected running interactive GUI apps; never sends `SIGKILL` to detached child processes or offline long-running tasks.

### `SleepAudioGuiding` (`Sources/OpenStage/System/Audio/BreathingAudioEngine.swift`)
```swift
public enum BreathingPattern: String, Codable, Sendable, CaseIterable {
    case physiologicalSigh // ~2s inhale + 1s top-up inhale + 6s slow exhale
    case resonant46        // 4s inhale + 6s exhale
}

public protocol SleepAudioGuiding: AnyObject, Sendable {
    var isPacerPlaying: Bool { get }
    var isLocalTrackPlaying: Bool { get }
    func startPacer(pattern: BreathingPattern, volume: Double)
    func updatePacerPhase(_ phase: BreathingPhaseKind)
    func stopPacer()
    func playLocalTrack(url: URL, volume: Double) throws
    func stopLocalTrack()
    func stopAll()
}
```
- **Zero-Network Contract**: Procedural `AVAudioEngine` + `AVAudioSourceNode` and local file `AVAudioPlayer` only; stops cleanly on finish, mute, unlock, and `deinit`.

---

## 3. Layer 4 — `OpenStageCore`

### `DailyRhythmScheduler` (`Sources/OpenStage/Core/DailyRhythm/DailyRhythmScheduler.swift`)
- Pure deterministic `struct` (injected `now: Date`, `Calendar`, `TimeZone`):
  - `validateConfiguration(_ config: DailyRhythmConfigurationRecord) -> [DailyRhythmValidationError]`
  - `effectiveSchedule(for block: RhythmBlockRecord, on cycleDate: Date, calendar: Calendar) -> EffectiveBlockWindow?`
  - `advanceGradualPlanIfEligible(_ plan: GradualBedtimePlanRecord, completedCycleKey: String, wasCompliant: Bool) -> GradualBedtimePlanRecord`
  - `evaluatePhase(config: DailyRhythmConfigurationRecord, runtime: DailyRhythmRuntimeStateRecord, at now: Date, calendar: Calendar) -> DailyRhythmEvaluation`
  - `computeCircadianNudges(for sleepWindow: EffectiveBlockWindow, settings: CircadianNudgeConfigRecord, lastMorningUnlockAt: Date?) -> [ScheduledCircadianNudge]`
  - `computeSevenDayTrend(journal: DailyRhythmJournalRecord, referenceDate: Date, calendar: Calendar) -> SevenDayRhythmTrend` (includes `phoneFreeBedStreak: Int`).

### `StageManager.stageSwitchGuard` (`Sources/OpenStage/Core/Stage/StageManager.swift`)
- Minimal additive property:
  `public var stageSwitchGuard: (@MainActor (StageID, StageSwitchReason) -> Bool)?` (default `nil`).
- Returning `false` rejects switching into a locked Stage and returns `.blocked` / throws localized `StageManagerError` without altering existing Stage state.
- Bypassed for internal curfew exit transitions (`reason == .systemRecovery`).

### `DailyRhythmManager` (`Sources/OpenStage/Core/DailyRhythm/DailyRhythmManager.swift`)
- `@MainActor @Observable` coordinator owning:
  - Wall-clock timer aligned to next phase boundary (zero busy-polling; reconciles immediately on `NSWorkspace.didWakeNotification` and clock/time-zone change).
  - Same-Day Commitment Lock check (`isBlockInCommitmentLock(_ blockID: UUID, at now: Date) -> Bool`, `30 min` pre-start + entire active phase) routing weakening edits into `PendingNextDayRuleEditRecord` while allowing tightening edits immediately.
  - High-friction Emergency Pass (`requiredCountdownSeconds = 60`, exact confirmation phrase check, `passesUsedInCycle < maxEmergencyPassesPerBlock`, `15 min` temporary pass, automatic re-enforcement).
  - Quit Guard decision (`shouldInterceptQuit(at now: Date) -> Bool`), returning `false` when no enforced block is active, during an active pass, or after confirmed quit override.
  - Orchestration of DDC/CI ramp & restore, warm-tint controller callback, remote disconnect/relaunch & restore, 3-point async shortcuts, Shutdown Note, Night Brain-Dump, CBT-I rescue card, Morning Check-In, and 4 dynamic circadian nudges.

---

## 4. Layer 5 — `OpenStageUI`

### Design-System Compliance Contract (`Wave0To4UIDesignSystemAuditTests`)
- **Named tokens only**: Add all new circadian warm-amber, twilight curtain, and calm sleep-overlay colors inside `Sources/OpenStage/UI/Shared/ObsidianTheme.swift`. Zero bare `Color(red:)` and zero forbidden named colors (`Color.orange`, `Color.red`, `Color.green`, `Color.blue`, `Color.purple`) in any other file under `Sources/OpenStage/UI/`.
- **Single-layer glass**: Never nest `NSGlassEffectView` / `SystemGlassBackground` inside `LiquidGlassPanel`; inner cards use `.glassCard(...)`.
- **Contrast & hit targets**: Text contrast `>= 4.5:1` and non-text control borders `>= 3:1` in both dark and light appearances; interactive targets `>= 44pt` equivalent on overlays and checklists.
- **Reduced motion**: Breathing Ring and overlay transitions check `@Environment(\.accessibilityReduceMotion)` and replace scaling animations with clear phase text and gentle opacity changes.
- **CJK IME safety**: Shutdown Note, One-Way Night Brain-Dump, and Emergency Pass confirmation phrase text views MUST check `NSTextView.hasMarkedText()` before handling Return/submit so Chinese/CJK candidate confirmation never submits prematurely.
- **Localization parity**: Every string added to `Resources/Localizations/en.lproj/Localizable.strings` MUST have an exact counterpart in `Resources/Localizations/zh-Hans.lproj/Localizable.strings` (verified by `M4LocalizationAndUIPolishTests`).

### Settings Registration
- `SettingsSidebarGroup.automation.panels` includes `.dailyRhythm` (`[.aiStaging, .apps, .dailyRhythm]`).
- `SettingsPanelID.dailyRhythm`: SF Symbol `"moon.stars.fill"`, localization keys `"settings.nav.daily_rhythm"` and `"settings.daily_rhythm.subtitle"`.

---

## 5. Layer 6 — `OpenStage` (`App/`)

### URL Scheme Contract (`URLSchemeRouter.swift` & `URLRouteDispatcher.swift`)
- New route case: `SettingsPanelRoute.dailyRhythm` accepting `openstage://settings/daily-rhythm` (normalized aliases: `"dailyrhythm"`, `"rhythm"`, `"curfew"`, `"sleep"`).
- Dispatches directly to `settingsWindowController.show(panel: .dailyRhythm)`.

### Quit Guard Contract (`AppDelegate.swift`)
- `applicationShouldTerminate(_:)`:
  1. If `isExitingAsSecondaryInstance` → return `.terminateNow`.
  2. If `Self.isSystemPowerOffQuitEvent(NSAppleEventManager.shared().currentAppleEvent)` → `container.handleSystemWillPowerOff(...)`, flush Daily Rhythm runtime ledger (never stalling shutdown/restart/logout), return `.terminateNow`.
  3. If `container.dailyRhythmManager.shouldInterceptQuit()` → present high-friction Quit Guard modal and return `.terminateCancel`.
  4. Otherwise → return `.terminateNow`.
- `menuBarManager.onQuit` routes through the same check so menu bar Quit and `Cmd+Q` behave identically.
