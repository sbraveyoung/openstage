# Validation Quickstart: GitHub Release Update Awareness (`001-release-update-reminder`)

**Date**: 2026-12-17 | **Plan**: [plan.md](file:///Users/sbraveyoung/code/src/github.com/sbraveyoung/openstage/specs/001-release-update-reminder/plan.md)

## 1. Automated Unit, E2E & Receipt Verification

1. Strict Swift 6 compilation (warnings as errors):
   ```bash
   swift build --build-tests -Xswiftc -warnings-as-errors
   ```
2. Focused feature tests (RED first, then GREEN):
   ```bash
   swift test --no-parallel \
     --filter "ReleaseUpdate"
   ```
3. Full serial unit & E2E suites plus localization parity tests:
   ```bash
   swift test --no-parallel \
     --filter "^OpenStageTests\."
   swift test --no-parallel \
     --filter "^OpenStageE2ETests\."
   ```
4. Capture cryptographic GateHarness test receipt after final edit:
   ```bash
   ~/.local/bin/gate test --repo . -- \
     swift test --no-parallel --filter "^OpenStageTests\."
   ```

## 2. Packaging & Stamped Build Metadata Verification

1. Build and sign app bundle via `./scripts/build_app.sh`:
   ```bash
   ./scripts/build_app.sh
   ```
2. Verify Developer ID signature (MUST NOT be Ad-hoc) and embedded commit stamp:
   ```bash
   codesign -dvvv --requirements - build/OpenStage.app
   /usr/libexec/PlistBuddy -c "Print :OSBuildCommitSHA" \
     build/OpenStage.app/Contents/Info.plist
   /usr/libexec/PlistBuddy -c "Print :OSBuildTimestamp" \
     build/OpenStage.app/Contents/Info.plist
   ```
3. Deploy to `/Applications/OpenStage.app` (`osascript` graceful quit -> `ditto` -> re-verify `codesign` -> `open /Applications/OpenStage.app`).

## 3. Real Desktop Product Walk-Through

1. Open Settings -> System -> Update & Support. Confirm Version shows commit short SHA, **Release Channel** switches cleanly between **Stable Releases Only** and **Stable + Rolling Latest Builds** without label wrapping in EN & Simplified Chinese (`zh-Hans`).
2. Toggle **Check for Updates Automatically** OFF, wait or inspect diagnostics/logs to verify 0 outbound release-check requests occur.
3. Click **Check for Updates…** manually: observe loading state, real GitHub Releases result against `sbraveyoung/openstage`, dark & light mode readability, floating reminder card focus preservation (`canBecomeKey == false`, active foreground typing & CJK IME uninterrupted), **Remind Me Later**, **Skip This Version**, and **Go to Download** opening the validated GitHub Release page in the default browser.
