---
root: true
targets: ["*"]
description: "OpenStage Swift 6 / macOS 14+ project overview and engineering guardrails"
globs: ["**/*"]
---

# OpenStage Overview

- **Source of Truth**: Follow `AGENTS.md` and `DESIGN.md` at the repository root.
- **Native Stack**: Swift 6 (`swift-tools-version: 6.0`), macOS 14.0+ (`AppKit`, `SwiftUI`), 6 acyclic SwiftPM targets (`OpenStagePersistence` -> `OpenStageSystem` -> `OpenStageLayout` -> `OpenStageCore` -> `OpenStageUI` -> `OpenStage`), zero third-party SwiftPM dependencies.
- **Website Stack**: Dependency-free static showcase in `site/` (`index.html`, `docs.html`, `styles.css`, `app.js`, `i18n.js`, `docs.js`, `sandboxes.js`).
- **UI Governance**: Single primary UI/UX skill is `ui-ux-pro-max`; obey `ObsidianTheme` and `:root` design tokens with WCAG >= 4.5:1 text contrast, full accessibility labels, `accessibilityReduceMotion`, and CJK IME safety.
- **Verification**: Run `swift build --build-tests -Xswiftc -warnings-as-errors`, serial `swift test --no-parallel`, `./scripts/build_app.sh` + live launch, and Playwright rendering for `site/`.
