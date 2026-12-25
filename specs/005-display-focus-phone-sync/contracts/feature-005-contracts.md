# Interface & Protocol Contracts: Feature `005-display-focus-phone-sync`

**Feature**: `005-display-focus-phone-sync` | **Date**: 2026-12-21 | **Spec**: [spec.md](spec.md)

---

## 1. Wave 1 — Phone Live Status HTTP Contract (`127.0.0.1:<port>` + `/svc/rhythm/`)

### Security & Transport Rules
- Listener MUST bind exclusively to `127.0.0.1` (loopback).
- Allowed HTTP methods: `GET`, `HEAD`. Any other method (`POST`, `PUT`, `PATCH`, `DELETE`, `OPTIONS`) MUST return `405 Method Not Allowed` with `Allow: GET, HEAD`.
- Response headers on all routes: `Cache-Control: no-store`, `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`.
- Request cap: `4096` bytes; idle timeout: `5s`; unknown path returns `404 Not Found`.

### Routes (relative paths for `handle_path /svc/rhythm/*` compatibility)
- `GET /` (or `/index.html`): Responsive dark/light mobile web app (`text/html; charset=utf-8`), zero external CDN/font/JS requests, polling `./status.json` every `2s` with local `1s` countdown ticking, bilingual UI, Apple Web App meta tags (`apple-mobile-web-app-capable`), zero unlock buttons.
- `GET /manifest.json`: Web App Manifest (`application/manifest+json`) using `"start_url": "./"`, `"display": "standalone"`, `"name": "OpenStage Rhythm"`.
- `GET /status.json`: Returns `200 OK` (`application/json; charset=utf-8`):
  ```json
  {
    "schemaVersion": 1,
    "phase": "active",
    "phaseLabelZH": "运动休息中",
    "phaseLabelEN": "Exercise Break",
    "blockName": "下午运动",
    "isDryRun": false,
    "isDeepWorkActive": false,
    "endsAtISO8601": "2026-12-21T09:30:00Z",
    "remainingSeconds": 1694,
    "nextBlockName": "晚饭",
    "nextBlockStartISO8601": "2026-12-21T10:30:00Z",
    "todayExerciseSets": 3,
    "updatedAtISO8601": "2026-12-21T09:01:46Z"
  }
  ```
- **Privacy Guarantee**: JSON payload MUST NOT contain `stoppedAt`, `tomorrowFirstStep`, `strayThoughts`, `brainDumpEntries`, `todayOneWin`, `overrideReason`, `lockedStageIDs`, or window titles.

### Registration Protocol (`DevgateRouteRegistering`)
```swift
public protocol DevgateRouteRegistering: Sendable {
    func register(serviceName: String, port: UInt16, label: String, description: String) async -> Result<URL, DevgateRouteError>
    func unregister(serviceName: String) async
}
```
When disabled or shutting down, listener cancels cleanly and `unregister` runs best-effort.

---

## 2. Wave 1 — `SystemLockAndWakeControlling` (`OpenStageSystem`)

```swift
public protocol SystemLockAndWakeControlling: AnyObject, Sendable {
    var isDisplayAwakeAssertionHeld: Bool { get }
    @discardableResult
    func acquireDisplayAwakeAssertion(reason: String) -> Bool
    func releaseDisplayAwakeAssertion()
    func putDisplaysToSleep() async -> Bool
    func lockScreenImmediately() async -> Bool
}
```
- `acquireDisplayAwakeAssertion` is idempotent (calling twice does not leak an assertion handle).
- `lockScreenImmediately()` tries `SACLockScreenImmediate` (isolated in `OpenStageSystem`) and falls back to `putDisplaysToSleep()` if unavailable.
- Headless tests inject `NoOpSystemLockAndWakeController` recording exact calls and assertion state.

---

## 3. Wave 2 — `DisplayHardwareControlling` & `DisplayModeControlling` (`OpenStageSystem`)

```swift
public enum DisplayVCPFeature: UInt8, Sendable, CaseIterable {
    case brightness = 0x10
    case contrast = 0x12
    case speakerVolume = 0x62
    case inputSource = 0x60
}

public protocol DisplayHardwareControlling: DisplayBrightnessControlling, Sendable {
    func readFeature(_ feature: DisplayVCPFeature, displayKey: String) async -> DisplayBrightnessReading?
    func setFeature(_ feature: DisplayVCPFeature, displayKey: String, value: Int, maximum: Int) async -> Bool
    func setInputSource(displayKey: String, code: UInt16) async -> Bool
}

public protocol DisplayModeControlling: Sendable {
    func availableModes(forDisplayID displayID: UInt32) -> [DisplayResolutionPresetRecord]
    func currentMode(forDisplayID displayID: UInt32) -> DisplayResolutionPresetRecord?
    func applyMode(_ mode: DisplayResolutionPresetRecord, displayID: UInt32) -> DisplayModeApplyToken?
    func revertMode(_ token: DisplayModeApplyToken) -> Bool
    func applyArrangement(_ arrangements: [SavedDisplayArrangementRecord], displayIDByKey: [String: UInt32]) -> Bool
}
```
- All hardware DDC/CI I2C traffic runs on the background serial queue inside `LiveDisplayDDCBridge`.
- `DisplayModeApplyToken` captures the previous mode so unconfirmed switches revert cleanly within `15s`.
- Headless tests inject fake controllers verifying debounce coalescing, fallback behavior, and 15s auto-revert.

---

## 4. Wave 3 — `AmbientSoundscapeSynthesizing` (`OpenStageSystem`)

```swift
public protocol AmbientSoundscapeSynthesizing: AnyObject, Sendable {
    var isPlaying: Bool { get }
    var activeKind: AmbientSoundscapeKind? { get }
    func play(kind: AmbientSoundscapeKind, volume: Double, fadeInSeconds: Double)
    func setVolume(_ volume: Double)
    func fadeOutAndStop(fadeOutSeconds: Double)
    func stopImmediately()
}
```
- Calling `play(...)` while another kind is playing smoothly transitions without clipping.
- Starting `SleepAudioGuiding` calls `fadeOutAndStop` on the ambient soundscape engine.

---

## 5. Wave 3 — `CurtainThemePalette` Contrast Contract (`OpenStageUI`)

Every `CurtainThemeID` (`.nocturnalAmber`, `.alpineAurora`, `.frostMist`, `.deepIndigo`) exposed from `ObsidianTheme` MUST provide:
- `curtainDeepBase(for:theme:)`
- `curtainAtmosphereTop(for:theme:tone:)`
- `curtainHorizonGlow(for:theme:tone:)`
- `curtainPrimaryText(for:theme:)`
- `curtainSecondaryText(for:theme:)`
- `curtainAccent(for:theme:)`
- `curtainOnAccent(for:theme:)`
- `curtainAccentText(for:theme:)`

**Hard Automated Gate**: For ALL 4 themes × BOTH `.dark` and `.light` appearances:
- Primary text on deep base `>= 4.5:1`
- Secondary text on deep base `>= 4.5:1`
- `onAccent` on `accent` button fill `>= 4.5:1`
- `accentText` on card/glow peak `>= 4.5:1`

---

## 6. Localization & UI Hygiene Contract (All Waves)

- New EN & ZH keys in `Resources/Localizations/{en,zh-Hans}.lproj/Localizable.strings` MUST pass `plutil -lint` and `M4LocalizationAndUIPolishTests` (100% parity, zero unused keys, zero hardcoded UI literals).
- Zero bare `Color(red:)` outside `ObsidianTheme.swift` (and existing allowlist).
- Zero nested `NSGlassEffectView` / `SystemGlassBackground`.
- All new text inputs use `IMEMarkedTextSafeField` (or preserve `NSTextView.hasMarkedText()`).
- All interactive buttons expose `>= 44pt` hit areas and `accessibilityLabel`; all animations guard `accessibilityReduceMotion`.
