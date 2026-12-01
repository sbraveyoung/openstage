# OpenStage Agent Development & Acceptance Guidelines

## 1. Architecture & Open-Source Engineering Constraints
- **Platform**: macOS 14.0+ / Tahoe 26 native SwiftUI + AppKit (`LiquidGlassPanel` / `SystemGlassBackground`).
- **Zero third-party SwiftPM dependencies**: Only Apple system frameworks (`AppKit`, `SwiftUI`, `Combine`, `ScreenCaptureKit`, `ApplicationServices`, `Carbon`, `ServiceManagement`, `OSLog`) and private `SkyLight.framework` / `MultitouchSupport.framework` runtime `dlopen`/`dlsym` SPI in `Sources/OpenStage/System/`.
- **Open-Source Mission (GPL-3.0-or-later)**: OpenStage is an independent, clean-room macOS Stage & Window Workspace Manager (`v0.0.1`) with zero commercial licensing, DRM, paywall, account login, or telemetry code.
- **Localization parity**: Any new key added to `Resources/Localizations/en.lproj/Localizable.strings` MUST also be added identically to `Resources/Localizations/zh-Hans.lproj/Localizable.strings`.
- **Compiler strictness**: All changes must pass `swift build --build-tests -Xswiftc -warnings-as-errors` and `swift test`.

## 2. Mandatory Product & Live GUI/UX Acceptance Gate (Before Any Delivery)
Code reviews, unit tests, and mock E2E suites verify **code logic**, NOT **human product experience**.
Before reporting any UI, input, or window-management change as complete, you MUST build `build/OpenStage.app` via `./scripts/build_app.sh`, launch the real app (`open build/OpenStage.app`), and verify from an actual user's perspective:

1. **Onboarding & System Permissions (TCC)**:
   - Traffic-light close/minimize buttons sit cleanly inside the window without clipping custom corners.
   - Granting/revoking Accessibility, Screen Recording, or Automation auto-refreshes when returning to OpenStage (`NSApplication.didBecomeActiveNotification`), with a reset-TCC recovery action for ad-hoc rebuilds and an escape path so users are never trapped.
   - Interactive permission checks (e.g., "Test Browser Automation") show clear loading progress and explicit success/failure feedback.
2. **Settings Window Geometry & Split Views**:
   - Left navigation sidebar and right detail pane share identical full-window height with native unified toolbar/titlebar alignment.
   - No vertically wrapped or stacked control labels (`Picker` with `.labelsHidden()`).
3. **Real Stage Switching & Window Visibility**:
   - Switching from Stage 1 to Stage 2 actually hides Stage 1 desktop app windows on real macOS (gracefully degrading from SkyLight private Space -> Alpha/park -> `NSRunningApplication.hide` / `AXMinimized` under SIP) and cleanly restores/activates them when switching back.
4. **Layout Modes (`Native` / `TileGrid` / `Tabbed Layout`)**:
   - Changing a Stage's layout mode immediately retiles visible windows on screen (or restores natural frames when returning to `Native`) regardless of whether triggered via Settings, StageStrip, MenuBar, or keyboard shortcut.
5. **Global Shortcuts, SnapDeck, StageStrip & Switcher (incl. Chinese IME)**:
   - Hotkeys trigger exactly once (no Carbon + EventTap double-fire toggling panels open then shut).
   - HUD/Preview overlays (SnapDeck, Switcher) float above Settings and app windows (`level >= .popUpMenu`).
   - Clicking an app/window in Switcher or StageStrip genuinely activates and raises it on macOS 14+ (`NSRunningApplication.activate` + AX raise).
   - Text/search inputs properly activate and accept macOS CJK / Chinese IME composition (`NSTextView.hasMarkedText()` must not be intercepted).
