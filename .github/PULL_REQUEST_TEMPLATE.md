## Summary

Describe the change, root cause (if fixing a bug), and user-facing impact.

## Verification Checklist

- [ ] `swift build --build-tests -Xswiftc -warnings-as-errors` passes cleanly.
- [ ] Zero third-party SwiftPM dependencies added and zero commercial/telemetry code introduced.
- [ ] `en.lproj` and `zh-Hans.lproj` `Localizable.strings` keys stay 1:1 in sync and pass `plutil -lint`.
- [ ] Relevant unit & E2E suites pass (`swift test --disable-sandbox --no-parallel`).
- [ ] UI/input/window changes verified live in `build/OpenStage.app` (`AGENTS.md` §2).
