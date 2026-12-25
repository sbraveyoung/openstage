# OpenStage Privacy Policy

OpenStage is designed from the ground up as a local-first, zero-telemetry macOS utility.

## Zero Telemetry & Zero Cloud Accounts
- **No analytics, tracking, crash uploaders, or account logins**: OpenStage does not collect usage metrics, hardware identifiers, window titles, or telemetry of any kind, and does not send telemetry on launch, idle, or quit.
- **No external third-party SDKs**: The app has zero third-party networking or analytics dependencies.

## Optional Release Update Checks (Opt-Out, Zero Identifiers)
- When **Check for Updates Automatically** is enabled in **Settings → System → Update & Support**, OpenStage performs a read-only `GET` query to the public GitHub Releases endpoint (`https://api.github.com/repos/sbraveyoung/openstage/releases?per_page=10`) after launch settles and at most once every 24 hours (using `ETag` / `If-None-Match` conditional caching).
- Update queries run on an ephemeral `URLSession` with **zero cookies, zero authorization tokens, zero hardware/installation IDs, and zero workspace or window metadata**.
- Turning **Check for Updates Automatically** **OFF** immediately halts all background update checks (zero automatic outbound network requests; manual **Check for Updates…** performs the same read-only public lookup on demand).
- Choosing **Go to Download** opens only the verified `https://github.com/sbraveyoung/openstage/...` release page in your default browser without performing silent background installation or self-modification.

## Local Storage & Daily Rhythm Journals
- Workspaces, Stages, SnapDeck configurations, TileGrid/TabStack layouts, rules, monitor fingerprints, and preferences are stored **exclusively on your Mac** under standard macOS application containers (`~/Library/Application Support/OpenStage/` and `UserDefaults`).
- **Daily Rhythm & Sleep Sanctuary local files**: Rhythm block schedules (`daily-rhythm-config.json`), crash-recovery runtime ledgers (`daily-rhythm-runtime.json`), compliance & Morning Check-In trends (`daily-rhythm-journal.json`), evening Shutdown Notes (`~/Library/Application Support/OpenStage/daily-rhythm/shutdown-notes.md`), and one-way Night Brain-Dump entries (`~/Library/Application Support/OpenStage/daily-rhythm/night-brain-dump.md`) are written strictly to your local disk in human-readable JSON/Markdown with zero cloud sync or external transmission.
- Synthesized breathing pacers, offline ambient soundscapes, and external display DDC/CI dimming execute locally with zero network access.
- Optional JSON configuration backups (`SettingsBackupDocument`) contain only portable user settings and exclude private journal Markdown files, pairing verifiers, and API keys.

## Optional Loopback Phone Live Status (`127.0.0.1`)
- When **Phone Live Status** is explicitly enabled in **Settings → Daily Rhythm**, OpenStage starts a read-only local HTTP listener bound strictly to the IPv4 loopback interface (`127.0.0.1`) for private Tailnet / local reverse-proxy viewing (`GET` / `HEAD` only; zero listeners run when disabled).
- The status page and JSON snapshot (`PhoneStatusSnapshot`) expose **only** coarse rhythm timing metadata: schema version, active phase (with localized EN/ZH phase labels), block name, Dry-Run flag (`isDryRun`), Deep Work active state (`isDeepWorkActive`), countdown expiry timestamp (`endsAtISO8601`) and remaining seconds (`remainingSeconds`), next scheduled block name and start timestamp (`nextBlockStartISO8601`), today's completed exercise sets (`todayExerciseSets`), and snapshot update timestamp (`updatedAtISO8601`).
- **Zero private text leakage**: Shutdown Notes, Night Brain-Dump entries, Stage breadcrumb notes, window titles, and application lists are never included in Phone Live Status responses.

## Optional Loopback Single-Window Live Phone Remote (`127.0.0.1`)
- **Disabled by default**: Single-Window Live Phone Remote starts turned **OFF** with zero network listeners and zero screen capture activity until explicitly enabled by the user.
- **Loopback-only binding & zero cloud relays**: When enabled, the web/WebSocket service binds strictly to `127.0.0.1` for private Tailnet HTTPS forwarding. OpenStage never binds `0.0.0.0`, never opens public ports, and uses zero third-party cloud relays or external signaling servers.
- **Keychain-only pairing & signing secrets**: Pairing uses a 6-digit PIN whose 16-byte random salt (`remote.pairing.pin_salt.v1`), SHA-256 salted verifier (`remote.pairing.pin_hash.v1`), 32-byte HMAC-SHA256 session signing key (`remote.session.signing_key.v1`), and revocation generation counter (`remote.session.revocation_gen.v1`) are stored strictly in the **macOS Keychain** (`Security.framework`). Plaintext PINs and session tokens are never written to disk, JSON backups, or diagnostic logs.
- **Memory-only video frames & clipboard preservation**: H.264 / JPEG frames captured from the single selected window, injected CJK text, and pasted images exist solely in volatile memory during an active authenticated session and are **never recorded to disk or transmitted to any cloud service**. Clipboard-assisted CJK text and image paste snapshots and restores your prior `NSPasteboard` contents automatically.

## Optional AI Workspace Assistant & API Keys
- OpenStage never sends workspace or application lists to any model endpoint unless you explicitly trigger an AI Staging prompt (`⌥Z`) or test an AI provider connection in Settings.
- Only application names, bundle identifiers, non-excluded window titles, display dimensions, and your prompt are sent to your configured endpoint—never screenshots, pixel buffers, or document bodies.
- Provider API keys entered by the user are stored strictly in the **macOS Keychain** (`Security.framework`) and are redacted from logs, backups, and diagnostics exports.
- When you choose a local runtime (such as Ollama, LM Studio, or vLLM on `127.0.0.1`), requests never leave your machine.

## macOS System Permissions (TCC)
OpenStage requests macOS permissions strictly for local window, workspace, and user-enabled private companion features and explains every purpose before prompting:
- **Accessibility (`AXUIElement`)**: Read window geometry, move/resize/park windows during Stage switches, TileGrid tiling, TabStack layouts, and global shortcuts, and deliver bounded pointer/key/paste events into the single selected window during an authenticated Single-Window Phone Remote session.
- **Screen Recording (optional)**: Capture in-memory live window thumbnails in StageStrip, Switcher, and TabStack Overview, or stream the single user-selected window in memory during an active authenticated Single-Window Phone Remote session. Frames are never saved to disk or uploaded to external servers.
- **Automation / Apple Events (optional)**: Save and restore browser tabs across supported browsers, run user-configured Terminal Custom Actions, or invoke local macOS Shortcuts / system lock-screen coordination when explicitly configured by the user.
