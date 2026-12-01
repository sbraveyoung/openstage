# OpenStage Security Policy

## Reporting a Vulnerability
If you discover a security or privacy issue in OpenStage, please **do not disclose secrets or exploitable details in public issues before triage**:
1. Open a **GitHub Security Advisory** (private vulnerability report) on the repository, or contact the maintainers privately through the repository profile.
2. Include the macOS version, OpenStage version/commit hash, reproduction steps, and expected vs. actual behavior.
3. We aim to acknowledge reports promptly and ship coordinated fixes before public disclosure.

---

## macOS SIP & Private SPI Security Model

OpenStage prioritizes macOS platform integrity and user control:

- **Works with System Integrity Protection (SIP) Enabled**:
  OpenStage does **not** require disabling SIP, loading kernel extensions (kexts), installing privileged `root`/`sudo` helper daemons, or injecting code into other applications.
- **Safe Runtime SPI Probing (`dlopen` / `dlsym`)**:
  Window-server helpers in [`Sources/OpenStage/System/`](Sources/OpenStage/System/) resolve optional private symbols inside macOS `SkyLight.framework` and `MultitouchSupport.framework` solely at runtime via `dlopen`/`dlsym`.
  Every SPI symbol check degrades cleanly and automatically to documented public Apple APIs (`NSWorkspace`, `NSRunningApplication`, Accessibility `AXUIElement`, CoreGraphics `CGWindowList`) whenever macOS blocks private Space manipulation under SIP or changes symbols across OS releases.
- **Distribution Outside the Mac App Store**:
  Because global window management, Accessibility (`AXUIElement`), Automation (`AppleEvents`), and multi-display workspace orchestration exceed Mac App Store sandbox entitlements, OpenStage is distributed directly via source builds (`swift build`), Developer ID / ad-hoc signed `.app` bundles, `.dmg` releases, and Homebrew Cask.
- **Clean-Room & Secrets Hygiene**:
  - Automated E2E gates fail on any commercial SDK or tracking symbols in sources, resources, or compiled binaries.
  - AI provider credentials live exclusively in macOS Keychain (`Security.framework`) and are excluded from JSON exports and diagnostic logs.
