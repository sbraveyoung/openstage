# OpenStage (`v0.0.1`)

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

## Core Features (Phases 1–6)

### 1. Stages & Multi-Display Switching
- **Instant Multi-Monitor Stages (`⌥1–9`)**: Named workspaces spanning all connected displays at once with zero slide animation.
- **Clean Window Stashing**: Inactive windows wait in private macOS Spaces (with automatic graceful degradation fallback and `WindowStashWatchdog` crash rescue) rather than parking at screen corners.
- **Native Spaces Compatibility**: Supports native macOS Spaces inside a Stage, plus **Pinned Displays** that stay visible across Stage switches.
- **Cross-Stage Window Sharing**: Per-window `Show in Stages / All Stages` membership with independent per-stage frames, plus `⌥`-drag sharing directly on the **Stages Bar** (`⌥↑`).

### 2. Per-Monitor Window Modes (`Enhanced Native` / `TabStack` / `Bento Box`)
- **TabStack**: Resizable BSP/preset pane tree with multi-app tabbed panes:
  - Full-pane frosted placeholder for empty panes (`Drag a window here` + `Launch app here`).
  - Dual-target drag overlay (`Join as Tab`, dashed `Drop to Swap`, live edge `Split %` preview, and `Source: Pane Closes` hint).
  - **Ghost Frame** divider drag preview showing app icon, window title, and live `W × H` pixel dimensions.
  - 4-edge tab bar (`Top` / `Bottom` / `Left` / `Right`), `Icons only` narrow vertical rail (`32–48pt` with hover title popover), scrollable wide rail, and true **Auto-hide** (minimal edge handle sliding out an opaque tab bar on hover).
  - `Compact`, `Comfortable`, and `Custom` layout styles (padding, opacity, narrow/wide tabs, contrast text, proportional height scaling).
  - `Reflow as Grid` (`⌘⌥G`), `Raise Floats`, per-pane MRU tab fallback, file-drag hover tab activation, safe right-click `Quit App` (`⌥` switches to `Relaunch App`), and background helper ghost-tab pruning (Claude, ChatGPT, Discord, WeChat, Antigravity, etc.).
  - Green traffic-light hover menu (`Move & Resize`, `Fill & Arrange`, `Toggle Pane Zoom / Enter Full Screen`).
- **NativeStack**: `⌥`-drag or hover-delay floating tab stacks inside `Enhanced Native`, 2-tab in-stack `Split View` with ratio resize, and lossless `TabStack ↔ Native` mode switching.
- **Layout Picker & New Window Placement**: Wireframe previews with per-layout shortcuts and configurable placement (`Automatic`, `Active Pane`, `Adjacent Pane`, `Own Pane`).

### 3. Snap Zones, Radial Snap Wheel & Window Behavior
- **17 Snap Zones**: Halves, quarters, thirds, two-thirds (`⌃⌥Q` / `⌃⌥Y` / `⌃⌥W`), center (`⌃⌥C`), maximize (`⌃⌥↩`), and almost maximize (`⌃⌥R`).
- **Radial Snap Wheel (`⌃⌥;` / 4-finger tap / middle-click)**:
  - Dual-ring frosted glass (or Classic obsidian) wheel with crisp pure-white linear icons, Force Touch haptics, and a live bottom action description + shortcut keycap capsule.
  - Adapts automatically in **TabStack** mode: inner ring switches to 8-way directional move-into-pane arrows, and 12 o'clock `Maximize` becomes reversible `Zoom / Restore Pane`.
  - Merged `Send to…` sector combining Stages and connected displays.
- **Window Behavior Rules**: Floating per-window popover (`Automatic`, `Manage in Layout`, `Keep Floating`) with persistent app/window rules.

### 4. Stage-Aware `⌘Tab` Switcher (Optional)
- Off by default; cleanly intercepts and restores native `⌘Tab` via `SymbolicHotKeyGuard`, or rebinds to any Tab combo (such as `⌃Tab`).
- Groups windows by Stage in Stages Bar order; live fuzzy search across window titles, running apps, and non-running apps (`Open in <Stage>`).
- `⌘⌥B` **Bring Here**, `⌘1–9` direct Stage jump, `⌘⌥G` grouping (`All` / `Stage` / `App` / `Display`), `Visible Spaces Only`, launch thumbnail pre-warming, `Background tint` slider, `Keep Open (⌥)` pin, and `Needs attention` badge when closing unsaved documents.

### 5. Multi-Display Continuity & Saved Workspaces
- **Display Continuity**: Hardware serial/EDID fingerprinting with automatic checkpoint restore across sleep, wake, crash, or display unplug; `Move to Display` edge-crossing into facing panes; per-display spacing; disconnected display forget / 7-day reminder.
- **Saved Workspaces**: Save and restore multi-display Stage layouts with per-workspace global shortcuts, hover pane/window manifest previews, `Clean Load`, bottom restore progress + one-click `Undo` HUD, guided Browser Automation recovery, and AppleScript tab capture/restore across **7 browsers**:
  **Safari, Google Chrome, Arc, Brave, Microsoft Edge, Vivaldi, and Zen / Firefox**.

### 6. BYO-Key AI Staging, 3-Track Shortcuts & Settings
- **BYO-Key & Local AI Staging (`⌥Z`)**: Natural-language `@`-mention layout planner with iterative `Change request` review chat, key-free **Prompt Preview** + excluded-app title redaction audit, domestic/international endpoint presets, **28 built-in provider presets** (OpenAI, Anthropic, Google Gemini, DeepSeek, Moonshot Kimi, Zhipu GLM, Qwen DashScope, MiniMax, SiliconFlow, Ollama, LM Studio, and more), with API keys stored exclusively in macOS **Keychain**.
- **4-Group Settings (`⌃⌥,`)**: `Core`, `Controls`, `Automation`, and `System` (with unified 3-tab `Apps`), toolbar pin-on-top, and open-on-cursor-screen behavior.
- **3-Track Shortcuts**: `Standard` and `European` presets, unified Keyboard / Mouse / Trackpad (`38` gestures) bindings per action, single-key shortcuts, and follow-system `⌘\`` / `⌘<` switching.
- **MenuBar & Diagnostics**: Modular checkbox + drag-reorder menu items, `Restart OpenStage`, `Rescue Windows…`, `Reveal Diagnostic Log…` (10 MB rolling redacted log), and interactive sandbox Onboarding tour.

---

## Permissions & Privacy

| Permission | Requirement | Purpose |
|---|---|---|
| **Accessibility** | **Required** | Inspect, move, resize, and organize windows into Stages, Snap Zones, and TabStack panes (`didBecomeActiveNotification` auto-refresh + ad-hoc TCC reset helper). |
| **Screen Recording** | **Optional** | Live `ScreenCaptureKit` thumbnails in the Switcher and Stages Bar. Kept in memory only; never written to disk or transmitted. Falls back cleanly to app icons. |
| **Automation** | **Optional** | Save/restore browser tabs across the 7 supported browsers and run visible Terminal commands in Custom Actions. |

- **Not Required**: No SIP disabling, no Input Monitoring permission, no user accounts, no telemetry, no analytics cookies.

---

## System Requirements & Build from Source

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

- **Tests**: `Tests/OpenStageTests/` (unit tests) & `Tests/OpenStageE2ETests/` (E2E suite)
- **Checklists & Hardware Acceptance**: [`docs/DEVELOPMENT_CHECKLIST.md`](docs/DEVELOPMENT_CHECKLIST.md) · [`docs/HARDWARE_TCC_ACCEPTANCE.md`](docs/HARDWARE_TCC_ACCEPTANCE.md)
- **Website Source**: [`site/`](site/) (pure static HTML/CSS/JS, deployed via [`.github/workflows/deploy-pages.yml`](.github/workflows/deploy-pages.yml))

---

## License

OpenStage is licensed under the **GNU General Public License v3.0 (GPL-3.0)**. See [`LICENSE`](LICENSE) for the full license text.
