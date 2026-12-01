# Changelog

All notable changes to **OpenStage** are documented in this file.

## [0.0.1] - 2026-12-01

### Added
- Clean-room GNU **GPL-3.0-or-later** macOS 14.0+ multi-display Stage & Window Workspace Manager (`Swift 6.0`, zero third-party SwiftPM dependencies).
- Multi-display simultaneous **Stage** switching (`⌥1–5` default, `1–9` configurable) with SkyLight private Space stashing, graceful SIP-enabled degradation fallback, and `WindowStashWatchdog` orphan rescue.
- Per-monitor window modes: **Enhanced Native** (with `NativeStack` floating tab stacks and 2-tab Split View), **TabStack** (resizable BSP/preset pane trees, 4-edge tab bar, Icons Only vertical rail, auto-hide handles, Ghost Frame live dimensions, green traffic-light hover menu, helper ghost-tab pruning), and **TileGrid**.
- **SnapDeck** rectangular matrix quick-action card (`⌃⌥;`, 4-finger tap, middle-click) with TabStack 8-way pane-move adaptation, Force Touch haptics, and merged `Send to…` Stage/Display drawer.
- Stage-aware **Switcher** (`⌘Tab` via `SymbolicHotKeyGuard`, or custom Tab bindings) with live search, grouping modes, `⌘⌥B` Bring Here, and unsaved-document `Needs attention` badge protection.
- Multi-display **Continuity** checkpoints & Serial/EDID topology matching, **Saved Workspaces** with browser tab restoration across 7 browsers (Safari, Chrome, Arc, Brave, Edge, Vivaldi, Zen), and BYO-Key / local Ollama **AI Staging** (`⌥Z`, Keychain storage, Prompt Preview, redaction audit).
- Bilingual English (`en`) and Simplified Chinese (`zh-Hans`) localization, VoiceOver accessibility labels, `Reduce Motion` compliance, zero-write idle power optimizations, and self-hosted static docs/interactive sandboxes (`site/`).
