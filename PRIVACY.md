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

## Local Storage
- Workspaces, Stages, SnapDeck configurations, TileGrid layouts, rules, and preferences are stored **exclusively on your Mac** under standard macOS application containers (`~/Library/Application Support/OpenStage/` and UserDefaults).
- Optional JSON configuration backups contain only user settings and exclude sensitive secrets.

## Optional AI Workspace Assistant & API Keys
- OpenStage never sends workspace or application lists to any model endpoint unless you explicitly enable and trigger an AI action (or test an AI provider connection) in Settings.
- Provider API keys entered by the user are stored strictly in the **macOS Keychain** (`Security.framework`) and are redacted from logs, backups, and diagnostics exports.
- When you choose a local runtime (such as Ollama, LM Studio, or vLLM on `localhost`), requests never leave your machine.

## macOS System Permissions (TCC)
OpenStage requests macOS permissions strictly for local window and workspace features and explains every purpose before prompting:
- **Accessibility (`AXUIElement`)**: Read window geometry, move/resize windows during Stage switches, TileGrid tiling, TabStack layouts, and global shortcuts.
- **Screen Recording (optional)**: Capture local window thumbnails in StageStrip / Window Switcher previews. Thumbnails stay in memory and are never saved to disk or transmitted.
- **Automation / Apple Events (optional)**: Inspect and switch active browser tabs or save/restore workspace URLs when explicitly requested by the user.
