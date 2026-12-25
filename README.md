# OpenStage

**Native macOS Multi-Display Workspace & Tiling Window Manager**

[简体中文](README.zh-CN.md) · [Website](https://sbraveyoung.github.io/openstage/) · [Documentation & Shortcuts](https://sbraveyoung.github.io/openstage/docs.html) · [Contributing](CONTRIBUTING.md) · [License (GPL-3.0)](LICENSE)

![macOS 14.0+ (Sonoma – Tahoe 26)](https://img.shields.io/badge/macOS-14.0%2B%20(Sonoma%E2%80%93Tahoe%2026)-007aff)
![Swift 6.0 / AppKit + SwiftUI](https://img.shields.io/badge/Swift-6.0%20%7C%20AppKit%20%2B%20SwiftUI-f05138)
![Zero 3rd-Party Deps](https://img.shields.io/badge/Dependencies-Zero%203rd--Party-15803d)
![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-blue)
![SIP Enabled](https://img.shields.io/badge/SIP-Fully%20Enabled-0f172a)

---

## Overview

OpenStage is a clean-room, free, open-source (**GNU GPL-3.0**) native macOS workspace and window manager written in **Swift 6.0**, **AppKit**, and **SwiftUI** with **zero third-party SwiftPM dependencies**.

- **Repository**: [`https://github.com/sbraveyoung/openstage`](https://github.com/sbraveyoung/openstage)
- **Bundle Identifier**: `com.openstage.macos`
- **URL Scheme**: `openstage://`
- **UI Languages**: English (`en`) and Simplified Chinese (`zh-Hans`), plus automatic system language matching
- **Zero Commercial / Telemetry Code**: No accounts, no license keys, no paywalls, no DRM, no crash/analytics network calls

OpenStage organizes windows into named multi-display **Stages** that switch all connected monitors simultaneously without Spaces slide animations, while keeping **System Integrity Protection (SIP)** fully enabled.

---

## Core Features

### 1. Stages & Multi-Display Switching
- **Instant Multi-Monitor Stages (`⌥1–5` default, `1–9` configurable)**: Named workspaces spanning all connected displays at once with zero slide animation.
- **Clean Window Stashing**: Inactive windows wait in private macOS Spaces (with automatic graceful degradation fallback and `WindowStashWatchdog` crash rescue) rather than parking at screen corners.
- **Native Spaces Compatibility**: Supports native macOS Spaces inside a Stage, plus **Pinned Displays** that stay visible across Stage switches.
- **Cross-Stage Window Sharing & Animated StageStrip (`⌥↑`)**: Per-window `Show in Stages / All Stages` membership with independent per-stage frames, `⌥`-drag sharing directly on the **StageStrip**, and live spring drag-reordering of Stages (oscillation-free swap threshold across variable card heights, dashed `#N` landing slot, insertion seam indicator, Force Touch alignment haptics, and `Esc` revert).
- **Delayed Relaunch & Zero-Flash Multi-Window Isolation**: Preserves Stage ownership across delayed browser/PWA relaunches; parks inactive same-app window tabs (WeChat, Preview, Finder, and arbitrary multi-window apps) at unshared outer display edges inside compositor-batched transitions with zero Dock Genie animations; shields floating secondary popups and mini-programs at their natural size above parent windows; centers off-screen cascaded child spawns; restores all parked frames on clean quit or Watchdog crash recovery; and detaches cross-Stage native tabs universally using locale-independent actions with zero hardcoded app whitelists.

### 2. Per-Monitor Window Modes (`Enhanced Native` / `TabStack` / `TileGrid`)
- **TabStack**: Resizable BSP/preset pane tree with multi-app tabbed panes:
  - **Full-Screen TabStack Overview (`⌃⌥O` / Mission Control 4-finger swipe-up)**: Mirrors all pane layouts and 4-edge tab bars with Retina in-memory thumbnails, unread badge pills, and a horizontal floating-window tray (first-mouse click inside scroll containers, distinct mini-program/window titles, and Mission Control exit focus recovery).
  - **Multi-Select & Flexible Tab Dragging**: Multi-select tabs (`⌘`/`⇧`-click) and drag them together, drag unfocused tabs directly without switching first, drag an individual pane tab container independently without shifting other panes, and automatically adapt tab-bar width/height to size-limited apps.
  - Full-pane frosted placeholder for empty panes (`Drag a window here` + `Launch app here`).
  - Dual-target drag overlay (`Join as Tab`, cursor-aligned dashed `Drop to Swap`, live edge `Split %` preview, and `Source: Pane Closes` hint).
  - **Ghost Frame** divider drag preview showing app icon, window title, and live `W × H` pixel dimensions.
  - 4-edge tab bar (`Top` / `Bottom` / `Left` / `Right`), `Icons only` narrow vertical rail (`32–48pt` with hover title popover), scrollable wide rail, and true **Auto-hide** (minimal edge handle sliding out an opaque tab bar on hover).
  - `Compact`, `Comfortable`, and `Custom` layout styles (padding, opacity, narrow/wide tabs, contrast text, proportional height scaling).
  - `Reflow as Grid` (`⌘⌥G`), `Raise Floats`, per-pane MRU tab fallback, file-drag hover tab activation, safe right-click `Quit App` (`⌥` switches to `Relaunch App`), and background helper ghost-tab pruning (Claude, ChatGPT, Discord, WeChat, Antigravity, etc.).
  - Green traffic-light hover menu (`Move & Resize`, `Fill & Arrange`, `Toggle Pane Zoom / Enter Full Screen`).
- **NativeStack**: `⌥`-drag or hover-delay floating tab stacks inside `Enhanced Native`, 2-tab in-stack `Split View` with ratio resize, and lossless `TabStack ↔ Native` mode switching.
- **Cross-Mode Layout Presets & New Window Placement**: Wireframe previews with per-layout shortcuts, configurable placement (`Automatic`, `Active Pane`, `Adjacent Pane`, `Own Pane`, `Keep Floating`), and multi-mode preset application (`Follow Active Stage Mode`, `Enhanced Native` one-shot window placement, `TileGrid` tab-less interactive BSP split tree, or `TabStack` tabbed panes via per-preset `preferredMode` and `Apply as…`, all reversible with `Undo Layout`).

### 3. Snap Zones, Rectangular SnapDeck & Window Behavior
- **17 Snap Zones**: Halves, quarters, thirds, two-thirds (`⌃⌥Q` / `⌃⌥Y` / `⌃⌥W`), center (`⌃⌥C`), maximize (`⌃⌥↩`), and almost maximize (`⌃⌥R`).
- **Rectangular SnapDeck (`⌃⌥;` / 4-finger tap / middle-click)**:
  - Liquid-glass (or Classic obsidian) rectangular matrix card panel (screen 3×3 spatial grid + 2×4 quick-action dock + inline bottom submenu drawer) with a live target-window & Stage header, crisp linear icons, Force Touch haptics, and shortcut keycap pills.
  - Adapts automatically in **TabStack** mode: the screen matrix switches to 8-way directional move-into-pane arrows, and top-center becomes reversible `Zoom / Restore Pane`.
  - Merged `Send to…` drawer combining Stages and connected displays.
- **Window Behavior Rules**: Floating per-window popover (`Automatic`, `Manage in Layout`, `Keep Floating`) with persistent app/window rules.

### 4. Stage-Aware `⌘Tab` Switcher (Optional)
- Off by default; cleanly intercepts and restores native `⌘Tab` via `SymbolicHotKeyGuard`, or rebinds to any Tab combo (such as `⌃Tab`).
- Groups windows by Stage in StageStrip order; live fuzzy search across window titles, running apps, and non-running apps (`Open in <Stage>`).
- `⌘⌥B` **Bring Here**, `⌘1–9` direct Stage jump, `⌘⌥G` grouping (`All` / `Stage` / `App` / `Display`), `Visible Spaces Only`, launch thumbnail pre-warming, `Background tint` slider, `Keep Open (⌥)` pin, and `Needs attention` badge when closing unsaved documents.

### 5. Multi-Display Continuity & Saved Workspaces
- **Display Continuity**: Hardware serial/EDID fingerprinting with automatic checkpoint restore across sleep, wake, crash, or display unplug; `Move to Display` edge-crossing into facing panes; per-display spacing; disconnected display forget / 7-day reminder.
- **Saved Workspaces**: Save and restore multi-display Stage layouts with per-workspace global shortcuts, hover pane/window manifest previews, `Clean Load`, bottom restore progress + one-click `Undo` HUD, guided Browser Automation recovery, and AppleScript tab capture/restore across **7 browsers**:
  **Safari, Google Chrome, Arc, Brave, Microsoft Edge, Vivaldi, and Zen / Firefox**.

### 6. Daily Rhythm, Circadian Display DDC & Single-Window Phone Remote
- **Daily Rhythm & Sleep Sanctuary (`openstage://settings/daily-rhythm`)**: Multi-block daily scheduler (`Sleep` with Gradual Phase-Advance `-15 min` ramp, `Afternoon Exercise`, `Lunch`, `Dinner`, and `Deep Work`) with Same-Day Commitment Lock, 60-second high-friction Emergency Pass, evening Shutdown Note & next-morning handoff, 3-second Morning Check-In with 7-day local trend, 60-second Guided Breathing Ring + offline audio pacer, CBT-I rescue card, selective remote interactive entrypoint disconnection, 3-hook macOS Shortcuts linkage, and `Safe Recovery` emergency reset.
- **Circadian Display DDC & Lock-Screen Synergy**: External monitor DDC/CI hardware brightness dimming and display controls paired with click-through warm amber low-blue-light overlays; 3-layer rest curtain and macOS lock-screen synergy (break keep-awake assertion, Sleep settle-delay display sleep / OS lock trigger, immediate post-unlock curtain re-cover); and an opt-in loopback-only (`127.0.0.1`) read-only **Phone Live Status** countdown page exposing zero private notes or window titles.
- **Single-Window Live Phone Remote**: Opt-in (disabled by default) private Tailnet + `127.0.0.1` loopback single-window streaming via H.264 / WebCodecs (with adaptive bitrate and JPEG still-frame fallback), direct touch and virtual trackpad cursor, pinch-zoom, CJK text and image paste with automatic `NSPasteboard` restoration, strict 11-key utility strip, quick window switcher, Keychain-stored 6-digit PIN SHA-256 salted verifier (`30s/60s/300s` rate-limit lockout), `HttpOnly; SameSite=Strict` HMAC session cookie + instant revocation, MenuBar live indicator with one-click **Disconnect & Revoke**, and automatic Sleep Strict Curfew `403`/`4403` lockout.

### 7. BYO-Key AI Staging, 3-Track Shortcuts, Settings & Updates
- **BYO-Key & Local AI Staging (`⌥Z`)**: Natural-language `@`-mention layout planner with iterative `Change request` review chat, key-free **Prompt Preview** + excluded-app title redaction audit, domestic/international endpoint presets, **28 built-in provider presets** (OpenAI, Anthropic, Google Gemini, DeepSeek, Moonshot Kimi, Zhipu GLM, Qwen DashScope, MiniMax, SiliconFlow, Ollama, LM Studio, and more), with API keys stored exclusively in macOS **Keychain**.
- **4-Group, 13 Settings Panels (`⌃⌥,`)**: `Core`, `Controls`, `Automation`, and `System` (`General`, `Stages`, `Workspaces`, `SnapDeck`, `Switcher`, `TabStack`, `TileGrid`, `AI Staging`, 3-tab `Apps`, `Daily Rhythm`, `Monitors`, `Shortcuts`, and `Update & Support`), toolbar pin-on-top, and open-on-cursor-screen behavior.
- **Opt-Out GitHub Releases Update Reminder**: Dual-channel (`Stable` and `Stable + Rolling Latest`) conditional `ETag` update checker with zero cookies or identifiers, non-activating `LiquidGlassPanel` reminder card, `Skip This Version`, and 24-hour `Remind Me Later`.
- **3-Track Shortcuts**: `Standard` and `European` presets, unified Keyboard / Mouse / Trackpad (`38` gestures) bindings per action, single-key shortcuts, and follow-system `⌘\`` / `⌘<` switching.
- **MenuBar & Diagnostics**: Modular checkbox + drag-reorder menu items, `Restart OpenStage`, `Rescue Windows…`, `Reveal Diagnostic Log…` (10 MB rolling redacted log), and interactive sandbox Onboarding tour.

---

## Permissions & Privacy

| Permission | Requirement | Purpose |
|---|---|---|
| **Accessibility** | **Required** | Inspect, move, resize, and organize windows into Stages, Snap Zones, and TabStack panes (`didBecomeActiveNotification` auto-refresh + ad-hoc TCC reset helper), plus bounded input delivery during authenticated Single-Window Phone Remote sessions. |
| **Screen Recording** | **Optional** | Live `ScreenCaptureKit` thumbnails in the Switcher, StageStrip, and TabStack Overview, or single-window streaming during an authenticated Single-Window Phone Remote session. Kept in memory only; never written to disk or transmitted externally. |
| **Automation** | **Optional** | Save/restore browser tabs across the 7 supported browsers, run visible Terminal commands in Custom Actions, and execute user-configured local macOS Shortcuts. |

- **Not Required**: No SIP disabling, no Input Monitoring permission, no user accounts, no telemetry, no analytics cookies.

---

## Download & Build from Source

- **Direct Download (Universal `.dmg`)**: Grab the latest macOS (`arm64` + `x86_64`) installer directly from [**GitHub Releases**](https://github.com/sbraveyoung/openstage/releases/latest), open the DMG, and drag `OpenStage.app` into `/Applications`.
- **macOS**: 14.0+ (Sonoma, Sequoia, macOS 26 Tahoe; Apple Silicon & Intel)
- **Toolchain**: Xcode 16+ / Swift 6.0 (`swift-tools-version: 6.0`)

```bash
# 1. Strict build (warnings treated as errors)
swift build --build-tests -Xswiftc -warnings-as-errors

# 2. Run unit & E2E test suites
swift test --disable-sandbox --no-parallel -j 2 -Xswiftc -warnings-as-errors

# 3. Build signed Release .app bundle
./scripts/build_app.sh --configuration release --disable-sandbox
codesign --verify --deep --strict build/OpenStage.app
open build/OpenStage.app

# 4. Package DMG & run full 9-gate verification
./scripts/package_dmg.sh
./scripts/verify_e2e.sh --strict-m8 --skip-build
```

---

## Architecture (6-Target Acyclic SwiftPM DAG)

```text
OpenStagePersistence  (Sources/OpenStage/Persistence)
        │
        ▼
  OpenStageSystem     (Sources/OpenStage/System)
        │
        ▼
  OpenStageLayout     (Sources/OpenStage/Layout)
        │
        ▼
   OpenStageCore      (Sources/OpenStage/Core)
        │
        ▼
    OpenStageUI       (Sources/OpenStage/UI)
        │
        ▼
     OpenStage        (Sources/OpenStage/App — executable)
```

- **Tests**: `Tests/OpenStageTests/` (unit tests) & `Tests/OpenStageE2ETests/` (E2E suite), plus [CI workflow](.github/workflows/ci.yml)
- **Checklists & Hardware Acceptance**: [`docs/DEVELOPMENT_CHECKLIST.md`](docs/DEVELOPMENT_CHECKLIST.md) · [`docs/HARDWARE_TCC_ACCEPTANCE.md`](docs/HARDWARE_TCC_ACCEPTANCE.md)
- **Governance & Policies**: [`CONTRIBUTING.md`](CONTRIBUTING.md) · [`SECURITY.md`](SECURITY.md) · [`PRIVACY.md`](PRIVACY.md) · [`NOTICE`](NOTICE)
- **Website Source**: [`site/`](site/) (pure static HTML/CSS/JS, deployed via [`.github/workflows/deploy-pages.yml`](.github/workflows/deploy-pages.yml))

---

## Security, SIP & Distribution

- **Works with SIP Enabled**: OpenStage never asks you to disable macOS System Integrity Protection (SIP), install kernel extensions, or inject code into other processes. Optional runtime `dlopen`/`dlsym` window-server helpers in [`Sources/OpenStage/System/`](Sources/OpenStage/System/) automatically fall back to public Accessibility and `NSRunningApplication` APIs whenever restricted. See [`SECURITY.md`](SECURITY.md) for the full threat model.
- **Zero Telemetry & Local-First Privacy**: All Stage data stays on your Mac; optional AI provider credentials stay in macOS Keychain. See [`PRIVACY.md`](PRIVACY.md).
- **Independent Distribution**: Because system-wide window and Accessibility/Automation orchestration exceeds Mac App Store sandbox rules, OpenStage is distributed directly via source builds (`swift build`), signed `.app`/`.dmg` releases, and Homebrew.

---

## License

OpenStage is free software licensed under the **GNU General Public License v3.0 or later (GPL-3.0-or-later)**. See [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE) for full license terms and third-party acknowledgements.
