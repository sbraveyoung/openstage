#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIGURATION="release"
DISABLE_SANDBOX="${OPENSTAGE_SWIFTPM_DISABLE_SANDBOX:-0}"

usage() {
    cat <<'EOF'
Usage: scripts/build_app.sh [--configuration debug|release] [--disable-sandbox]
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

run_swift_build() {
    local -a args=("${COMMON_SWIFT_ARGS[@]}")
    if [[ ${#SANDBOX_ARGS[@]} -gt 0 ]]; then
        args+=("${SANDBOX_ARGS[@]}")
    fi
    swift build "${args[@]}"
}

echo "==> Building OpenStage ($CONFIGURATION)..."
if [[ "$DISABLE_SANDBOX" == "1" ]]; then
    run_swift_build
else
    BUILD_LOG="$(mktemp)"
    trap 'rm -f "$BUILD_LOG"' EXIT
    if ! run_swift_build 2>&1 | tee "$BUILD_LOG"; then
        if grep -qE "sandbox-exec:|sandbox_apply: Operation not permitted" "$BUILD_LOG"; then
            echo "==> Detected nested sandbox restriction; retrying SwiftPM build with --disable-sandbox..."
            DISABLE_SANDBOX="1"
            SANDBOX_ARGS=(--disable-sandbox -Xswiftc -disable-sandbox)
            run_swift_build
        else
            exit 1
        fi
    fi
    rm -f "$BUILD_LOG"
    trap - EXIT
fi

BIN_PATH_ARGS=(--package-path "$ROOT_DIR" -c "$CONFIGURATION" --show-bin-path)
if [[ -n "${SWIFTPM_SCRATCH_PATH:-}" ]]; then
    BIN_PATH_ARGS+=(--scratch-path "$SWIFTPM_SCRATCH_PATH")
fi
if [[ ${#SANDBOX_ARGS[@]} -gt 0 ]]; then
    BIN_PATH_ARGS+=("${SANDBOX_ARGS[@]}")
fi

BIN_DIR="$(swift build "${BIN_PATH_ARGS[@]}")"
EXECUTABLE_PATH="$BIN_DIR/OpenStage"
if [[ ! -x "$EXECUTABLE_PATH" ]]; then
    echo "Built executable not found at: $EXECUTABLE_PATH" >&2
    exit 1
fi

BUILD_DIR="$ROOT_DIR/build"
APP_DIR="$BUILD_DIR/OpenStage.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> Assembling $APP_DIR..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$EXECUTABLE_PATH" "$MACOS_DIR/OpenStage"
chmod 755 "$MACOS_DIR/OpenStage"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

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

select_signing_identity() {
    if [[ -n "${OPENSTAGE_SIGNING_IDENTITY:-}" ]]; then
        SIGNING_IDENTITY="$OPENSTAGE_SIGNING_IDENTITY"
        SIGNING_IDENTITY_NAME="env:OPENSTAGE_SIGNING_IDENTITY ($OPENSTAGE_SIGNING_IDENTITY)"
        return 0
    fi

    local identities
    identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    local line
    for pattern in '"Developer ID Application:' '"Apple Development:' '"Mac Development:'; do
        line="$(printf '%s\n' "$identities" | grep -F "$pattern" | head -n 1 || true)"
        if [[ -n "$line" ]]; then
            SIGNING_IDENTITY="$(printf '%s\n' "$line" | awk '{ print $2 }')"
            SIGNING_IDENTITY_NAME="$(printf '%s\n' "$line" | sed -E 's/^[[:space:]]*[0-9]+\)[[:space:]]+[A-F0-9]+[[:space:]]+"(.*)"$/\1/')"
            return 0
        fi
    done

    SIGNING_IDENTITY="-"
    SIGNING_IDENTITY_NAME="Ad-hoc (-)"
}

select_signing_identity
if [[ "$SIGNING_IDENTITY" == "-" ]]; then
    echo "==> WARNING: No Developer ID / Apple Development identity found; using Ad-hoc signing..."
else
    echo "==> Signing with Xcode certificate: $SIGNING_IDENTITY_NAME ($SIGNING_IDENTITY)"
fi

codesign \
    --force \
    --deep \
    --identifier "com.openstage.macos" \
    --sign "$SIGNING_IDENTITY" \
    --options runtime \
    --entitlements "$ROOT_DIR/Resources/OpenStage.entitlements" \
    "$APP_DIR"

echo "==> Verifying code signature..."
codesign --verify --deep --strict "$APP_DIR"

echo "==> Built and signed: $APP_DIR"
