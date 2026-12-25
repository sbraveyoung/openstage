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
  Window-server and hardware helpers in [`Sources/OpenStage/System/`](Sources/OpenStage/System/) resolve optional private symbols inside macOS `SkyLight.framework`, `MultitouchSupport.framework`, and Apple Silicon `IOAVService` (DDC/CI display brightness/contrast) solely at runtime via `dlopen`/`dlsym`.
  Every SPI symbol check degrades cleanly and automatically to documented public Apple APIs (`NSWorkspace`, `NSRunningApplication`, Accessibility `AXUIElement`, CoreGraphics `CGWindowList`, software dimming overlays) whenever macOS restricts private calls under SIP or changes symbols across OS releases.
- **Distribution Outside the Mac App Store**:
  Because global window management, Accessibility (`AXUIElement`), Automation (`AppleEvents`), and multi-display workspace orchestration exceed Mac App Store sandbox entitlements, OpenStage is distributed directly via source builds (`swift build`), Developer ID / ad-hoc signed `.app` bundles, `.dmg` releases, and Homebrew Cask.
- **Clean-Room & Secrets Hygiene**:
  - Automated E2E gates fail on any commercial SDK or tracking symbols in sources, resources, or compiled binaries.
  - AI provider credentials and remote pairing verifiers live exclusively in macOS Keychain (`Security.framework`) and are excluded from JSON exports and diagnostic logs.

---

## Loopback-Only Companion & Single-Window Phone Remote Security Model

Both optional mobile companion services are disabled by default and engineered for zero public network exposure:

- **Strict Loopback Binding (`127.0.0.1`)**:
  `LivePhoneStatusHTTPServer` and `LiveRemoteWindowWebServer` bind exclusively to `127.0.0.1` (never `0.0.0.0` or `::`), relying on the user's private Tailnet HTTPS gateway for authenticated mesh transport. `PhoneStatusHTTPCodec` accepts read-only `GET`/`HEAD` requests within `maxRequestBytes` (`4096` bytes) and exposes zero unlock, pause, or configuration endpoints.
- **Salted SHA-256 6-Digit PIN Verifier & Escalating Rate-Limit Lockout**:
  `RemotePairingAuthManager` generates an unbiased rejection-sampled 6-digit pairing PIN (`SecRandomCopyBytes`) and persists only a 16-byte random salt (`remote.pairing.pin_salt.v1`) and 32-byte SHA-256 digest (`remote.pairing.pin_hash.v1`) in macOS Keychain, verified in constant time. Consecutive invalid PIN attempts enforce escalating brute-force lockouts (`30s` after 5 failures, `60s` after 6 failures, `300s` after 7+ failures, returning HTTP `429` with `Retry-After`) and log zero PIN digits.
- **`HttpOnly; SameSite=Strict` HMAC Session Cookie & Instant Revocation**:
  Successful pairing issues an `HttpOnly; SameSite=Strict` session cookie signed via 32-byte Keychain HMAC-SHA256 (`v1.<generation>.<expiresAt>.<nonce>.<signature>`). Clicking **Disconnect & Revoke**, rotating the PIN, or running **Safe Recovery** increments the persisted Keychain revocation generation counter (`remote.session.revocation_gen.v1`), invalidating all existing session cookies and active WebSocket streams immediately.
- **Quartz Window-Bounds Clamping & Strict 11-Key Input Allowlist**:
  `SingleWindowRemoteManager` restricts selectable windows to eligible user windows (excluding curfew/emergency overlays and locked-Stage windows), while `LiveRemoteInputInjector` verifies target process ownership (`target.pid != ProcessInfo.processInfo.processIdentifier`) and clamps/verifies every pointer, drag, and scroll coordinate strictly inside the live target window's Quartz bounds (`verifiedInBoundsPoint`), dropping NaN, infinite, or out-of-window events. Keyboard injection accepts only an explicit 11-key allowlist (`RemoteAllowedKey`: `escape`, `return`, `tab`, `backspace`, `arrowUp`, `arrowDown`, `arrowLeft`, `arrowRight`, `copy`, `paste`, `undo`), and serialized CJK text / image paste transactions preserve and restore prior `NSPasteboard` items.
- **Sleep Strict Curfew Hard Cutoff (`403` / WebSocket `4403`)**:
  Entering a formal (non-Dry-Run) Daily Rhythm Sleep Strict Curfew enforces an immediate server-side cutoff: active single-window capture halts, open WebSocket streams close with code `4403` (`curfewLocked`), and all HTTP window-list, frame, and input endpoints return `403 Forbidden` with zero remote unlock endpoints.
- **`Safe Recovery` Emergency Reset**:
  Triggering **Safe Recovery** (or automatic fail-open quarantine when a local rhythm configuration file is corrupted) immediately tears down full-screen curtains, restores pre-dim hardware DDC/CI brightness and software overlays, releases display keep-awake assertions and Stage locks, relaunches closed remote interactive apps, disables Single-Window Phone Remote, deletes Keychain PIN salt/hash verifiers, and increments the session revocation generation counter.
