#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIGURATION="release"
DISABLE_SANDBOX="${OPENSTAGE_SWIFTPM_DISABLE_SANDBOX:-0}"
UNIVERSAL=0
BUILD_DIR="${OPENSTAGE_BUILD_DIR:-$ROOT_DIR/build}"

usage() {
    cat <<'EOF'
Usage: scripts/build_app.sh [--configuration debug|release] [--disable-sandbox] [--universal] [--output-dir <dir>]
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --configuration|-c)
            if [[ $# -lt 2 ]]; then
                echo "Missing value for $1" >&2
                exit 2
            fi
            CONFIGURATION="$2"
            shift 2
            ;;
        --disable-sandbox)
            DISABLE_SANDBOX="1"
            shift
            ;;
        --universal)
            UNIVERSAL=1
            shift
            ;;
        --output-dir|-o)
            if [[ $# -lt 2 || -z "$2" ]]; then
                echo "Missing value for $1" >&2
                usage >&2
                exit 2
            fi
            BUILD_DIR="$2"
            shift 2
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

COMMON_SWIFT_ARGS=(--package-path "$ROOT_DIR" -c "$CONFIGURATION" --product OpenStage)
if [[ "$CONFIGURATION" == "release" ]]; then
    COMMON_SWIFT_ARGS+=(-Xlinker -dead_strip)
fi
if [[ -n "${SWIFTPM_SCRATCH_PATH:-}" ]]; then
    COMMON_SWIFT_ARGS+=(--scratch-path "$SWIFTPM_SCRATCH_PATH")
fi
if [[ -n "${CLANG_MODULE_CACHE_PATH:-}" ]]; then
    COMMON_SWIFT_ARGS+=(-Xswiftc -module-cache-path -Xswiftc "$CLANG_MODULE_CACHE_PATH")
fi

SANDBOX_ARGS=()
if [[ "$DISABLE_SANDBOX" == "1" ]]; then
    SANDBOX_ARGS=(--disable-sandbox -Xswiftc -disable-sandbox)
fi

run_swift_build_arch() {
    local arch="$1"
    local -a args=("${COMMON_SWIFT_ARGS[@]}")
    if [[ -n "$arch" ]]; then
        args+=(--arch "$arch")
    fi
    if [[ ${#SANDBOX_ARGS[@]} -gt 0 ]]; then
        args+=("${SANDBOX_ARGS[@]}")
    fi
    swift build "${args[@]}"
}

run_swift_build_with_fallback() {
    local arch="$1"
    if [[ "$DISABLE_SANDBOX" == "1" ]]; then
        run_swift_build_arch "$arch"
    else
        local build_log
        build_log="$(mktemp)"
        if ! run_swift_build_arch "$arch" 2>&1 | tee "$build_log"; then
            if grep -qE "sandbox-exec:|sandbox_apply: Operation not permitted" "$build_log"; then
                rm -f "$build_log"
                echo "==> Detected nested sandbox restriction; retrying SwiftPM build with --disable-sandbox..."
                DISABLE_SANDBOX="1"
                SANDBOX_ARGS=(--disable-sandbox -Xswiftc -disable-sandbox)
                run_swift_build_arch "$arch"
            else
                rm -f "$build_log"
                exit 1
            fi
        else
            rm -f "$build_log"
        fi
    fi
}

resolve_bin_dir() {
    local arch="$1"
    local -a bin_args=(--package-path "$ROOT_DIR" -c "$CONFIGURATION" --show-bin-path)
    if [[ -n "$arch" ]]; then
        bin_args+=(--arch "$arch")
    fi
    if [[ -n "${SWIFTPM_SCRATCH_PATH:-}" ]]; then
        bin_args+=(--scratch-path "$SWIFTPM_SCRATCH_PATH")
    fi
    if [[ ${#SANDBOX_ARGS[@]} -gt 0 ]]; then
        bin_args+=("${SANDBOX_ARGS[@]}")
    fi
    swift build "${bin_args[@]}"
}

APP_DIR="$BUILD_DIR/OpenStage.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

UNIVERSAL_TMP=""
cleanup_tmp() {
    if [[ -n "$UNIVERSAL_TMP" ]]; then
        rm -rf "$UNIVERSAL_TMP"
    fi
}
trap cleanup_tmp EXIT

if [[ "$UNIVERSAL" == "1" ]]; then
    echo "==> Building OpenStage ($CONFIGURATION, universal arm64 + x86_64)..."
    run_swift_build_with_fallback "arm64"
    ARM64_BIN="$(resolve_bin_dir "arm64")/OpenStage"
    run_swift_build_with_fallback "x86_64"
    X64_BIN="$(resolve_bin_dir "x86_64")/OpenStage"
    if [[ ! -x "$ARM64_BIN" || ! -x "$X64_BIN" ]]; then
        echo "Universal build missing slice binaries ($ARM64_BIN, $X64_BIN)" >&2
        exit 1
    fi
    UNIVERSAL_TMP="$(mktemp -d "${TMPDIR:-/tmp}/openstage_universal.XXXXXX")"
    EXECUTABLE_PATH="$UNIVERSAL_TMP/OpenStage"
    lipo -create -output "$EXECUTABLE_PATH" "$ARM64_BIN" "$X64_BIN"
else
    echo "==> Building OpenStage ($CONFIGURATION)..."
    run_swift_build_with_fallback ""
    BIN_DIR="$(resolve_bin_dir "")"
    EXECUTABLE_PATH="$BIN_DIR/OpenStage"
fi

if [[ ! -x "$EXECUTABLE_PATH" ]]; then
    echo "Built executable not found at: $EXECUTABLE_PATH" >&2
    exit 1
fi

echo "==> Assembling $APP_DIR..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$EXECUTABLE_PATH" "$MACOS_DIR/OpenStage"
chmod 755 "$MACOS_DIR/OpenStage"
if [[ "$CONFIGURATION" == "release" ]]; then
    echo "==> Stripping debug/local symbols (strip -x)..."
    strip -x "$MACOS_DIR/OpenStage"
fi
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

BUILD_COMMIT_SHA="$(git -C "$ROOT_DIR" rev-parse HEAD 2>/dev/null || true)"
BUILD_TIMESTAMP="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
if [[ -n "$BUILD_COMMIT_SHA" ]]; then
    /usr/libexec/PlistBuddy -c "Delete :OSBuildCommitSHA" "$CONTENTS_DIR/Info.plist" >/dev/null 2>&1 || true
    /usr/libexec/PlistBuddy -c "Add :OSBuildCommitSHA string $BUILD_COMMIT_SHA" "$CONTENTS_DIR/Info.plist"
fi
/usr/libexec/PlistBuddy -c "Delete :OSBuildTimestamp" "$CONTENTS_DIR/Info.plist" >/dev/null 2>&1 || true
/usr/libexec/PlistBuddy -c "Add :OSBuildTimestamp string $BUILD_TIMESTAMP" "$CONTENTS_DIR/Info.plist"

if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
    cp "$ROOT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi

if [[ -f "$ROOT_DIR/Resources/menu-icon.pdf" ]]; then
    cp "$ROOT_DIR/Resources/menu-icon.pdf" "$RESOURCES_DIR/menu-icon.pdf"
fi

if [[ -d "$ROOT_DIR/Resources/CustomSymbols" ]]; then
    mkdir -p "$RESOURCES_DIR/CustomSymbols"
    cp -R "$ROOT_DIR/Resources/CustomSymbols/." "$RESOURCES_DIR/CustomSymbols/"
fi

if [[ -d "$ROOT_DIR/Resources/Localizations" ]]; then
    for lproj in "$ROOT_DIR/Resources/Localizations"/*.lproj; do
        if [[ -d "$lproj" ]]; then
            cp -R "$lproj" "$RESOURCES_DIR/"
        fi
    done
fi

xattr -cr "$APP_DIR"

SIGNING_IDENTITY=""
SIGNING_IDENTITY_NAME=""

can_codesign_noninteractive() {
    local identity="$1"
    local probe_src="${2:-/usr/bin/true}"
    if [[ ! -f "$probe_src" ]]; then
        probe_src="/usr/bin/true"
    fi
    local probe_dir
    probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/openstage_cs_probe.XXXXXX")"
    cp "$probe_src" "$probe_dir/probe"
    chmod 755 "$probe_dir/probe"
    local ok=1
    if codesign --force --sign "$identity" "$probe_dir/probe" >/dev/null 2>&1; then
        ok=0
    fi
    rm -rf "$probe_dir"
    return "$ok"
}

KEYCHAIN_IDENTITIES_LOCKED=0

select_signing_identity() {
    if [[ -n "${OPENSTAGE_SIGNING_IDENTITY:-}" ]]; then
        SIGNING_IDENTITY="$OPENSTAGE_SIGNING_IDENTITY"
        SIGNING_IDENTITY_NAME="env:OPENSTAGE_SIGNING_IDENTITY ($OPENSTAGE_SIGNING_IDENTITY)"
        return 0
    fi

    local identities
    identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    local line
    local saw_candidate=0
    for pattern in '"Developer ID Application:' '"Apple Development:' '"Mac Development:'; do
        while IFS= read -r line; do
            [[ -z "$line" ]] && continue
            local candidate_id candidate_name
            candidate_id="$(printf '%s\n' "$line" | awk '{ print $2 }')"
            candidate_name="$(printf '%s\n' "$line" | sed -E 's/^[[:space:]]*[0-9]+\)[[:space:]]+[A-F0-9]+[[:space:]]+"(.*)"$/\1/')"
            if [[ -n "$candidate_id" ]]; then
                saw_candidate=1
                if can_codesign_noninteractive "$candidate_id" "$MACOS_DIR/OpenStage"; then
                    SIGNING_IDENTITY="$candidate_id"
                    SIGNING_IDENTITY_NAME="$candidate_name"
                    return 0
                fi
            fi
        done < <(printf '%s\n' "$identities" | grep -F "$pattern" || true)
    done

    KEYCHAIN_IDENTITIES_LOCKED="$saw_candidate"
    SIGNING_IDENTITY="-"
    SIGNING_IDENTITY_NAME="Ad-hoc (-)"
}

select_signing_identity
if [[ "$SIGNING_IDENTITY" == "-" ]]; then
    if [[ "$KEYCHAIN_IDENTITIES_LOCKED" == "1" ]]; then
        echo "==> WARNING: Keychain identities found but locked/non-interactive (errSecInternalComponent); falling back to Ad-hoc signing. Run 'security unlock-keychain ~/Library/Keychains/login.keychain-db' and re-run scripts/build_app.sh for Developer ID / Apple Development signing."
    else
        echo "==> WARNING: No Developer ID / Apple Development identity found; using Ad-hoc signing..."
    fi
else
    echo "==> Signing with Xcode certificate: $SIGNING_IDENTITY_NAME ($SIGNING_IDENTITY)"
fi

CODESIGN_ARGS=(
    --force
    --identifier "com.openstage.macos"
    --sign "$SIGNING_IDENTITY"
    --options runtime
)
if [[ "$SIGNING_IDENTITY" != "-" ]]; then
    CODESIGN_ARGS+=(--timestamp)
fi

codesign "${CODESIGN_ARGS[@]}" \
    --entitlements "$ROOT_DIR/Resources/OpenStage.entitlements" \
    "$MACOS_DIR/OpenStage"

codesign "${CODESIGN_ARGS[@]}" \
    --entitlements "$ROOT_DIR/Resources/OpenStage.entitlements" \
    "$APP_DIR"

echo "==> Verifying code signature..."
codesign --verify --deep --strict "$APP_DIR"

echo "==> Built and signed: $APP_DIR"
