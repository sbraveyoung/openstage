#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="$ROOT_DIR/build/OpenStage.app"
APP_BIN="$APP_DIR/Contents/MacOS/OpenStage"
APP_PLIST="$APP_DIR/Contents/Info.plist"
ENTITLEMENTS="$ROOT_DIR/Resources/OpenStage.entitlements"

SKIP_DMG=0
PRE_M8=0
STRICT_M8=0
SKIP_BUILD=0
SKIP_SMOKE=0
CONFIGURATION="release"
DISABLE_SANDBOX="${OPENSTAGE_SWIFTPM_DISABLE_SANDBOX:-0}"

SMOKE_DIR=""
SMOKE_APP_PID=""

usage() {
    cat <<'EOF'
Usage: scripts/verify_e2e.sh [options]

Options:
  --skip-dmg                 Skip DMG packaging and verification (Step 8).
                             Pre-M8, also skips M8 localization/SVG checks (Steps 5-6)
                             until Resources/Localizations or Resources/CustomSymbols exist.
  --pre-m8                   Explicitly skip M8-gated checks (Steps 5, 6, 8).
  --strict-m8                Require M8 checks (Steps 5, 6) unconditionally.
  --skip-build               Skip Step 1 (scripts/build_app.sh) and verify existing .app.
  --skip-smoke               Skip Step 9 (isolated launch smoke & --watchdog check).
  --configuration <cfg>      Build configuration: debug or release (default: release).
  --disable-sandbox          Forward --disable-sandbox to scripts/build_app.sh.
  -h, --help                 Show this help message.
EOF
}

log_step() {
    echo ""
    echo "==> [$1] $2"
}

log_pass() {
    echo "    PASS: $1"
}

log_skip() {
    echo "    SKIP [$1]: $2"
}

fail() {
    echo "    FAIL: $1" >&2
    exit 1
}

cleanup_smoke() {
    if [[ -n "${SMOKE_APP_PID:-}" ]]; then
        if kill -0 "$SMOKE_APP_PID" 2>/dev/null; then
            kill -TERM "$SMOKE_APP_PID" 2>/dev/null || true
            wait "$SMOKE_APP_PID" 2>/dev/null || true
        fi
        SMOKE_APP_PID=""
    fi
    if [[ -n "${SMOKE_DIR:-}" && -d "$SMOKE_DIR" ]]; then
        rm -rf "$SMOKE_DIR"
        SMOKE_DIR=""
    fi
}

trap cleanup_smoke EXIT

while [[ $# -gt 0 ]]; do
    case "$1" in
        --skip-dmg)
            SKIP_DMG=1
            shift
            ;;
        --pre-m8)
            PRE_M8=1
            shift
            ;;
        --strict-m8)
            STRICT_M8=1
            shift
            ;;
        --skip-build)
            SKIP_BUILD=1
            shift
            ;;
        --skip-smoke)
            SKIP_SMOKE=1
            shift
            ;;
        --configuration|-c)
            if [[ $# -lt 2 ]]; then
                echo "Missing value for $1" >&2
                exit 2
            fi
            CONFIGURATION="$2"
            shift 2
            ;;
        --disable-sandbox)
            DISABLE_SANDBOX=1
            shift
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ "$CONFIGURATION" != "debug" && "$CONFIGURATION" != "release" ]]; then
    echo "Unsupported configuration '$CONFIGURATION'. Expected 'debug' or 'release'." >&2
    exit 2
fi

if [[ "$PRE_M8" == "1" && "$STRICT_M8" == "1" ]]; then
    echo "Cannot combine --pre-m8 and --strict-m8." >&2
    exit 2
fi

# Isolated scratch & cache paths for SwiftPM / Clang
SCRATCH_ROOT="${SWIFTPM_SCRATCH_PATH:-${TMPDIR:-/tmp}/openstage_e2e_verify}"
mkdir -p "$SCRATCH_ROOT/tmp" "$SCRATCH_ROOT/clang-cache" "$SCRATCH_ROOT/swiftpm-cache"
export SWIFTPM_SCRATCH_PATH="$SCRATCH_ROOT"
export TMPDIR="$SCRATCH_ROOT/tmp"
export CLANG_MODULE_CACHE_PATH="$SCRATCH_ROOT/clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$SCRATCH_ROOT/swiftpm-cache"

if [[ "$DISABLE_SANDBOX" == "1" ]]; then
    export OPENSTAGE_SWIFTPM_DISABLE_SANDBOX=1
fi

echo "==> OpenStage E2E Verification Gate"
echo "    ROOT_DIR=$ROOT_DIR"
echo "    CONFIGURATION=$CONFIGURATION"
echo "    SWIFTPM_SCRATCH_PATH=$SWIFTPM_SCRATCH_PATH"

plist_get() {
    local plist_path="$1"
    local key_path="$2"
    /usr/libexec/PlistBuddy -c "Print :$key_path" "$plist_path" 2>/dev/null
}

assert_plist_eq() {
    local plist_path="$1"
    local key_path="$2"
    local expected="$3"
    local actual
    if ! actual="$(plist_get "$plist_path" "$key_path")"; then
        fail "Missing plist key '$key_path' in $plist_path"
    fi
    if [[ "$actual" != "$expected" ]]; then
        fail "Plist key '$key_path' in $plist_path: expected '$expected', got '$actual'"
    fi
}

assert_plist_nonempty() {
    local plist_path="$1"
    local key_path="$2"
    local actual
    if ! actual="$(plist_get "$plist_path" "$key_path")"; then
        fail "Missing plist key '$key_path' in $plist_path"
    fi
    if [[ -z "${actual//[[:space:]]/}" ]]; then
        fail "Plist key '$key_path' in $plist_path is empty"
    fi
}

should_skip_m8_resources() {
    if [[ "$PRE_M8" == "1" ]]; then
        return 0
    fi
    if [[ "$STRICT_M8" == "1" ]]; then
        return 1
    fi
    if [[ "$SKIP_DMG" == "1" && ! -d "$ROOT_DIR/Resources/Localizations" && ! -d "$ROOT_DIR/Resources/CustomSymbols" ]]; then
        return 0
    fi
    return 1
}

# ---------------------------------------------------------------------------
# Step 1: Build .app
# ---------------------------------------------------------------------------
log_step "1/9" "Build OpenStage.app"
if [[ "$SKIP_BUILD" == "1" ]]; then
    log_skip "--skip-build" "Skipping scripts/build_app.sh; validating existing bundle"
else
    BUILD_ARGS=(--configuration "$CONFIGURATION")
    if [[ "$DISABLE_SANDBOX" == "1" ]]; then
        BUILD_ARGS+=(--disable-sandbox)
    fi
    "$ROOT_DIR/scripts/build_app.sh" "${BUILD_ARGS[@]}"
fi

[[ -d "$APP_DIR" ]] || fail "App bundle not found: $APP_DIR"
[[ -x "$APP_BIN" ]] || fail "Executable not found or not executable: $APP_BIN"
log_pass "Built executable present at $APP_BIN"

# ---------------------------------------------------------------------------
# Step 2: Info.plist & Entitlements validation
# ---------------------------------------------------------------------------
log_step "2/9" "Validate Info.plist & OpenStage.entitlements"
[[ -f "$APP_PLIST" ]] || fail "Info.plist not found: $APP_PLIST"
[[ -f "$ENTITLEMENTS" ]] || fail "Entitlements file not found: $ENTITLEMENTS"

plutil -lint "$APP_PLIST" "$ENTITLEMENTS" >/dev/null || fail "plutil -lint failed"

assert_plist_eq "$APP_PLIST" "CFBundleIdentifier" "com.openstage.macos"
assert_plist_eq "$APP_PLIST" "CFBundleDisplayName" "OpenStage"
assert_plist_eq "$APP_PLIST" "CFBundleName" "OpenStage"
assert_plist_eq "$APP_PLIST" "CFBundleExecutable" "OpenStage"
assert_plist_eq "$APP_PLIST" "CFBundlePackageType" "APPL"
assert_plist_eq "$APP_PLIST" "LSMinimumSystemVersion" "14.0"
assert_plist_eq "$APP_PLIST" "LSUIElement" "true"
assert_plist_eq "$APP_PLIST" "NSPrincipalClass" "NSApplication"
assert_plist_eq "$APP_PLIST" "CFBundleURLTypes:0:CFBundleURLName" "com.openstage.macos.url"
assert_plist_eq "$APP_PLIST" "CFBundleURLTypes:0:CFBundleURLSchemes:0" "openstage"
assert_plist_nonempty "$APP_PLIST" "NSAccessibilityUsageDescription"
assert_plist_nonempty "$APP_PLIST" "NSScreenCaptureUsageDescription"
assert_plist_nonempty "$APP_PLIST" "NSAppleEventsUsageDescription"

assert_plist_eq "$ENTITLEMENTS" "com.apple.security.app-sandbox" "false"
assert_plist_eq "$ENTITLEMENTS" "com.apple.security.automation.apple-events" "true"
log_pass "Info.plist and OpenStage.entitlements match contract"

# ---------------------------------------------------------------------------
# Step 3: Code signature & embedded entitlements
# ---------------------------------------------------------------------------
log_step "3/9" "Verify code signature and embedded entitlements"
codesign --verify --deep --strict "$APP_DIR" || fail "codesign --verify --deep --strict failed"

CODESIGN_OUTPUT="$(codesign -dv --entitlements :- "$APP_DIR" 2>&1)" || fail "codesign -dv --entitlements failed"
if ! grep -q '^Identifier=com\.openstage\.macos$' <<<"$CODESIGN_OUTPUT"; then
    fail "Signed bundle Identifier is not com.openstage.macos"
fi

python3 - "$CODESIGN_OUTPUT" <<'PY'
import plistlib
import sys

raw = sys.argv[1]
start = raw.find("<?xml")
if start == -1:
    start = raw.find("<plist")
if start == -1:
    sys.stderr.write("Embedded entitlements XML not found in codesign output\n")
    sys.exit(1)

plist_bytes = raw[start:].encode("utf-8")
data = plistlib.loads(plist_bytes)
if data.get("com.apple.security.app-sandbox") is not False:
    sys.stderr.write(f"Expected com.apple.security.app-sandbox == False, got {data.get('com.apple.security.app-sandbox')!r}\n")
    sys.exit(1)
if data.get("com.apple.security.automation.apple-events") is not True:
    sys.stderr.write(f"Expected com.apple.security.automation.apple-events == True, got {data.get('com.apple.security.automation.apple-events')!r}\n")
    sys.exit(1)
PY
log_pass "Signature valid and embedded entitlements verified"

# ---------------------------------------------------------------------------
# Step 4: Zero third-party linkage (otool -L)
# ---------------------------------------------------------------------------
log_step "4/9" "Audit zero third-party dynamic library linkage (otool -L)"
LINKED_LIBS="$(otool -L "$APP_BIN" | grep -vE ':$' | sed -E 's/^[[:space:]]+//; s/ \(compatibility version .*$//' | sort -u)"
[[ -n "$LINKED_LIBS" ]] || fail "otool -L returned no linked libraries"

DISALLOWED_LIBS=()
while IFS= read -r lib; do
    [[ -z "$lib" ]] && continue
    if [[ ! "$lib" =~ ^(/System/Library/|/usr/lib/|@rpath/libswift[A-Za-z0-9_]*\.dylib$) ]]; then
        DISALLOWED_LIBS+=("$lib")
    fi
done <<<"$LINKED_LIBS"

if [[ ${#DISALLOWED_LIBS[@]} -gt 0 ]]; then
    printf '    Disallowed dylib linkage: %s\n' "${DISALLOWED_LIBS[@]}" >&2
    fail "Detected non-system dynamic library linkage"
fi
LIB_COUNT="$(printf '%s\n' "$LINKED_LIBS" | grep -c . || true)"
log_pass "All $LIB_COUNT linked libraries are Apple system frameworks/runtime"

# ---------------------------------------------------------------------------
# Step 5: Localization parity (en.lproj / zh-Hans.lproj)
# ---------------------------------------------------------------------------
log_step "5/9" "Verify en.lproj & zh-Hans.lproj Localizable.strings parity"
if should_skip_m8_resources; then
    log_skip "pre-M8" "Localizations not yet active (use --strict-m8 to enforce)"
else
    EN_STRINGS="$APP_DIR/Contents/Resources/en.lproj/Localizable.strings"
    ZH_STRINGS="$APP_DIR/Contents/Resources/zh-Hans.lproj/Localizable.strings"
    [[ -f "$EN_STRINGS" ]] || fail "Missing bundle localization: $EN_STRINGS"
    [[ -f "$ZH_STRINGS" ]] || fail "Missing bundle localization: $ZH_STRINGS"

    plutil -lint "$EN_STRINGS" "$ZH_STRINGS" >/dev/null || fail "plutil -lint failed on Localizable.strings"

    EN_JSON="$(plutil -convert json -o - "$EN_STRINGS")"
    ZH_JSON="$(plutil -convert json -o - "$ZH_STRINGS")"
    python3 - "$EN_JSON" "$ZH_JSON" <<'PY'
import json
import re
import sys

en = json.loads(sys.argv[1])
zh = json.loads(sys.argv[2])

if not isinstance(en, dict) or not isinstance(zh, dict):
    sys.stderr.write("Localizable.strings did not decode to JSON dictionaries\n")
    sys.exit(1)

if len(en) == 0:
    sys.stderr.write("en.lproj/Localizable.strings is empty\n")
    sys.exit(1)

en_keys = sorted(en.keys())
zh_keys = sorted(zh.keys())
if en_keys != zh_keys:
    missing_in_zh = sorted(set(en_keys) - set(zh_keys))
    extra_in_zh = sorted(set(zh_keys) - set(en_keys))
    sys.stderr.write(f"Localization key mismatch: missing_in_zh={missing_in_zh[:10]}, extra_in_zh={extra_in_zh[:10]}\n")
    sys.exit(1)

for lang, mapping in (("en", en), ("zh-Hans", zh)):
    empty_keys = [k for k, v in mapping.items() if not isinstance(v, str) or not v.strip()]
    if empty_keys:
        sys.stderr.write(f"Empty localization values in {lang}: {empty_keys[:10]}\n")
        sys.exit(1)

banned_zh = [
    "未实现", "暂不支持", "暂未开放", "敬请期待", "即将推出",
    "已按要求隐藏", "按要求隐藏", "已过滤", "不包含", "仅展示", "仅显示",
    "无远程解锁", "无需智能插座", "隐私脱敏",
    "点击查看详情", "点击修改", "点击前置", "点击体验", "点击 Restore", "点击绿灯", "点击标签条",
    "按场景聚合", "自动汇总", "管理器尚未挂载", "默认关闭", "纯本地运行", "仅安全存储", "无 VNC",
    "只读视图", "只读状态视图", "不影响离线", "不受影响",
    "3 层协同", "3 钩子", "反向门禁", "禁开新大坑",
    "DisplayHoldingStage", "CVDisplayLink", "ScreenCaptureKit",
    "KeychainSecretStore", "SymbolicHotKeyGuard", "WindowStashWatchdog",
    "NSApplication.didBecomeActiveNotification", "MultitouchSupport.framework",
]
banned_en = [
    re.compile(r"\bnot (?:yet )?implemented\b", re.I),
    re.compile(r"\bnot supported yet\b", re.I),
    re.compile(r"\bcoming soon\b", re.I),
    re.compile(r"\bhidden as requested\b", re.I),
    re.compile(r"\bfiltered out\b", re.I),
    re.compile(r"\bonly (?:displays|shows)\b", re.I),
    re.compile(r"\bno remote unlock\b", re.I),
    re.compile(r"\b(?:zero|no) smart plugs?\b", re.I),
    re.compile(r"\bprivacy-sanitized\b", re.I),
    re.compile(r"\bclick to (?:view details|edit|focus|bring to front|switch foreground)\b", re.I),
    re.compile(r"\bclick (?:restore|green traffic light|tab bar)\b", re.I),
    re.compile(r"\bmanager is not attached\b", re.I),
    re.compile(r"\boff by default\b", re.I),
    re.compile(r"\bdefault off\b", re.I),
    re.compile(r"\bzero vnc\b", re.I),
    re.compile(r"\bstored strictly in\b", re.I),
    re.compile(r"\bread-only (?:view|status|live)\b", re.I),
    re.compile(r"\bkeeps offline tasks alive\b", re.I),
    re.compile(r"\bstay untouched\b", re.I),
    re.compile(r"\bremain undisturbed\b", re.I),
    re.compile(r"\b3 hooks\b", re.I),
    re.compile(r"DisplayHoldingStage", re.I),
    re.compile(r"CVDisplayLink", re.I),
    re.compile(r"ScreenCaptureKit", re.I),
    re.compile(r"KeychainSecretStore", re.I),
    re.compile(r"SymbolicHotKeyGuard", re.I),
    re.compile(r"WindowStashWatchdog", re.I),
    re.compile(r"NSApplication\.didBecomeActiveNotification", re.I),
    re.compile(r"MultitouchSupport\.framework", re.I),
]

copy_violations = []
for lang, mapping in (("en", en), ("zh-Hans", zh)):
    for key in sorted(mapping.keys()):
        val = mapping[key]
        for term in banned_zh:
            if term in val:
                copy_violations.append(f"{lang}:{key} [{term}] -> {val}")
        for pat in banned_en:
            if pat.search(val):
                copy_violations.append(f"{lang}:{key} [{pat.pattern}] -> {val}")

if copy_violations:
    sys.stderr.write("UI copy hygiene violations detected:\n  " + "\n  ".join(copy_violations[:20]) + "\n")
    sys.exit(1)

print(f"    Verified {len(en_keys)} localization keys with 100% en/zh-Hans parity and zero-fluff copy check")
PY
    log_pass "en.lproj and zh-Hans.lproj Localizable.strings verified"
fi

# ---------------------------------------------------------------------------
# Step 6: CustomSymbols SVG assets (6 required files)
# ---------------------------------------------------------------------------
log_step "6/9" "Verify CustomSymbols SVG assets"
if should_skip_m8_resources; then
    log_skip "pre-M8" "CustomSymbols not yet active (use --strict-m8 to enforce)"
else
    SYMBOLS_DIR="$APP_DIR/Contents/Resources/CustomSymbols"
    REQUIRED_SYMBOLS=(third_left third_center third_right two_thirds_left two_thirds_right center_two_thirds)
    for sym in "${REQUIRED_SYMBOLS[@]}"; do
        svg_path="$SYMBOLS_DIR/${sym}.svg"
        [[ -s "$svg_path" ]] || fail "Missing or empty SVG asset: $svg_path"
        grep -qiE '<svg' "$svg_path" || fail "Invalid SVG asset (missing <svg tag): $svg_path"
    done
    log_pass "All ${#REQUIRED_SYMBOLS[@]} CustomSymbols SVG assets present and valid"
fi

# ---------------------------------------------------------------------------
# Step 7: Clean-room symbol & source scan
# ---------------------------------------------------------------------------
log_step "7/9" "Run clean-room source, resource & binary scan"
CLEANROOM_PATTERN='Paddle|StoreKit|LicenseKey|license_key|Paywall|ReceiptValidation|ReceiptValidator|SubscriptionManager|activateLicense|accountLogin'
DRM_WORD_PATTERN='(^|[^[:alnum:]_])DRM([^[:alnum:]_]|$)'

[[ -d "$ROOT_DIR/Sources" ]] || fail "Sources directory not found"
[[ -d "$ROOT_DIR/Resources" ]] || fail "Resources directory not found"
[[ -f "$ROOT_DIR/Package.swift" ]] || fail "Package.swift not found"

SOURCE_HITS="$(grep -rnIE "$CLEANROOM_PATTERN" "$ROOT_DIR/Sources" "$ROOT_DIR/Resources" "$ROOT_DIR/Package.swift" || true)"
SOURCE_DRM_HITS="$(grep -rnIiE "$DRM_WORD_PATTERN" "$ROOT_DIR/Sources" "$ROOT_DIR/Resources" "$ROOT_DIR/Package.swift" || true)"
if [[ -n "$SOURCE_HITS" || -n "$SOURCE_DRM_HITS" ]]; then
    echo "$SOURCE_HITS" >&2
    echo "$SOURCE_DRM_HITS" >&2
    fail "Clean-room violation detected in sources/resources"
fi

BIN_STRINGS_HITS="$(strings "$APP_BIN" | grep -E "$CLEANROOM_PATTERN" || true)"
BIN_DRM_HITS="$(strings "$APP_BIN" | grep -iE "$DRM_WORD_PATTERN" || true)"
NM_OUTPUT="$(nm -gj "$APP_BIN" 2>/dev/null || true)"
BIN_NM_HITS="$(printf '%s\n' "$NM_OUTPUT" | grep -E "$CLEANROOM_PATTERN" || true)"
BIN_NM_DRM_HITS="$(printf '%s\n' "$NM_OUTPUT" | grep -iE "$DRM_WORD_PATTERN" || true)"

if [[ -n "$BIN_STRINGS_HITS" || -n "$BIN_DRM_HITS" || -n "$BIN_NM_HITS" || -n "$BIN_NM_DRM_HITS" ]]; then
    echo "$BIN_STRINGS_HITS" >&2
    echo "$BIN_DRM_HITS" >&2
    echo "$BIN_NM_HITS" >&2
    echo "$BIN_NM_DRM_HITS" >&2
    fail "Clean-room violation detected in compiled binary"
fi
log_pass "Zero prohibited licensing, payment, DRM, or account symbols found"

# ---------------------------------------------------------------------------
# Step 8: DMG packaging & verification
# ---------------------------------------------------------------------------
log_step "8/9" "Package and verify DMG"
if [[ "$PRE_M8" == "1" ]]; then
    log_skip "pre-M8" "DMG packaging skipped (--pre-m8)"
elif [[ "$SKIP_DMG" == "1" ]]; then
    log_skip "--skip-dmg" "DMG packaging skipped"
else
    PACKAGE_DMG_SCRIPT="$ROOT_DIR/scripts/package_dmg.sh"
    [[ -x "$PACKAGE_DMG_SCRIPT" ]] || fail "Missing or non-executable script: $PACKAGE_DMG_SCRIPT"
    "$PACKAGE_DMG_SCRIPT"

    DMG_PATH="$ROOT_DIR/build/OpenStage.dmg"
    [[ -s "$DMG_PATH" ]] || fail "Expected non-empty DMG at $DMG_PATH"
    hdiutil verify "$DMG_PATH" || fail "hdiutil verify failed for $DMG_PATH"
    log_pass "DMG verified: $DMG_PATH"
fi

# ---------------------------------------------------------------------------
# Step 9: Isolated .app launch smoke & --watchdog CLI
# ---------------------------------------------------------------------------
log_step "9/9" "Run isolated .app launch smoke & --watchdog CLI check"
if [[ "$SKIP_SMOKE" == "1" ]]; then
    log_skip "--skip-smoke" "Launch smoke and --watchdog checks skipped"
else
    SMOKE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/openstage_smoke.XXXXXX")"
    mkdir -p "$SMOKE_DIR/home/Library/Application Support" "$SMOKE_DIR/tmp"

    CFFIXED_USER_HOME="$SMOKE_DIR/home" HOME="$SMOKE_DIR/home" TMPDIR="$SMOKE_DIR/tmp" "$APP_BIN" >/dev/null 2>&1 &
    SMOKE_APP_PID=$!

    for _ in $(seq 1 11); do
        sleep 0.2
        if ! kill -0 "$SMOKE_APP_PID" 2>/dev/null; then
            rc=0
            wait "$SMOKE_APP_PID" || rc=$?
            SMOKE_APP_PID=""
            fail "OpenStage exited prematurely during smoke launch (exit=$rc)"
        fi
    done

    for _ in $(seq 1 15); do
        if [[ -d "$SMOKE_DIR/home/Library/Application Support/OpenStage/saved-setups" ]]; then
            break
        fi
        if ! kill -0 "$SMOKE_APP_PID" 2>/dev/null; then
            rc=0
            wait "$SMOKE_APP_PID" || rc=$?
            SMOKE_APP_PID=""
            fail "OpenStage exited prematurely while waiting for AppSupport setup (exit=$rc)"
        fi
        sleep 0.2
    done

    [[ -d "$SMOKE_DIR/home/Library/Application Support/OpenStage/saved-setups" ]] || \
        fail "Expected isolated AppSupport directory inside $SMOKE_DIR/home/Library/Application Support/OpenStage/"

    kill -TERM "$SMOKE_APP_PID"
    rc=0
    wait "$SMOKE_APP_PID" || rc=$?
    SMOKE_APP_PID=""
    if [[ "$rc" -ne 0 && "$rc" -ne 143 ]]; then
        fail "OpenStage terminated with unexpected status after SIGTERM: $rc (expected 0 or 143)"
    fi
    log_pass "Isolated .app survived >=2.2s and exited cleanly on SIGTERM (status=$rc)"

    watchdog_rc=0
    CFFIXED_USER_HOME="$SMOKE_DIR/home" HOME="$SMOKE_DIR/home" TMPDIR="$SMOKE_DIR/tmp" "$APP_BIN" --watchdog >/dev/null 2>&1 || watchdog_rc=$?
    if [[ "$watchdog_rc" -ne 0 ]]; then
        fail "OpenStage --watchdog exited with non-zero status: $watchdog_rc"
    fi
    [[ -f "$SMOKE_DIR/home/Library/Application Support/OpenStage/window-stash.journal.json.lock" ]] || \
        fail "Expected isolated watchdog lock file at $SMOKE_DIR/home/Library/Application Support/OpenStage/window-stash.journal.json.lock"
    log_pass "OpenStage --watchdog exited with status 0 (isolated lock verified)"

    cleanup_smoke
fi

echo ""
echo "==> All OpenStage E2E verification gates completed successfully."
