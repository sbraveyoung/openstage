#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_PATH="$ROOT_DIR/build/OpenStage.app"
OUTPUT_PATH="$ROOT_DIR/build/OpenStage.dmg"
VOL_NAME="OpenStage"
REBUILD_APP=0
CUSTOM_APP_PATH=0

usage() {
    cat <<'EOF'
Usage: scripts/package_dmg.sh [--app-path PATH] [--output PATH] [--volname NAME] [--rebuild]
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app-path)
            if [[ $# -lt 2 ]]; then
                echo "Missing value for $1" >&2
                exit 2
            fi
            APP_PATH="$2"
            CUSTOM_APP_PATH=1
            shift 2
            ;;
        --output|-o)
            if [[ $# -lt 2 ]]; then
                echo "Missing value for $1" >&2
                exit 2
            fi
            OUTPUT_PATH="$2"
            shift 2
            ;;
        --volname)
            if [[ $# -lt 2 ]]; then
                echo "Missing value for $1" >&2
                exit 2
            fi
            VOL_NAME="$2"
            shift 2
            ;;
        --rebuild)
            REBUILD_APP=1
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

if [[ "$REBUILD_APP" == "1" || ( "$CUSTOM_APP_PATH" == "0" && ! -d "$APP_PATH" ) ]]; then
    echo "==> OpenStage.app missing or --rebuild requested; invoking scripts/build_app.sh..."
    "$ROOT_DIR/scripts/build_app.sh"
fi

if [[ ! -d "$APP_PATH" ]]; then
    echo "App bundle not found at: $APP_PATH" >&2
    exit 1
fi

OUTPUT_DIR="$(dirname "$OUTPUT_PATH")"
mkdir -p "$OUTPUT_DIR"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/openstage_dmg_stage.XXXXXX")"
STAGING_DIR="$WORK_DIR/staging"
mkdir -p "$STAGING_DIR"
cleanup() {
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

echo "==> Staging $APP_PATH and /Applications symlink..."
ditto "$APP_PATH" "$STAGING_DIR/$(basename "$APP_PATH")"
ln -s /Applications "$STAGING_DIR/Applications"

rm -f "$OUTPUT_PATH"
echo "==> Creating compressed UDZO DMG at $OUTPUT_PATH..."
if ! hdiutil create \
    -volname "$VOL_NAME" \
    -srcfolder "$STAGING_DIR" \
    -fs HFS+ \
    -ov \
    -format UDZO \
    "$OUTPUT_PATH"; then
    echo "==> hdiutil create unavailable (e.g. sandboxed DiskArbitration); falling back to hdiutil makehybrid + convert UDZO..."
    rm -f "$OUTPUT_PATH"
    HYBRID_DMG="$WORK_DIR/hybrid.dmg"
    hdiutil makehybrid \
        -hfs \
        -hfs-volume-name "$VOL_NAME" \
        -o "$HYBRID_DMG" \
        "$STAGING_DIR"
    hdiutil convert \
        "$HYBRID_DMG" \
        -format UDZO \
        -o "$OUTPUT_PATH"
    rm -f "$HYBRID_DMG"
fi

echo "==> Verifying DMG image integrity..."
hdiutil verify "$OUTPUT_PATH"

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

DMG_SIGNING_IDENTITY="${OPENSTAGE_SIGNING_IDENTITY:-}"
if [[ -z "$DMG_SIGNING_IDENTITY" ]]; then
    IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    for pattern in '"Developer ID Application:' '"Apple Development:' '"Mac Development:'; do
        while IFS= read -r LINE; do
            [[ -z "$LINE" ]] && continue
            CANDIDATE_ID="$(printf '%s\n' "$LINE" | awk '{ print $2 }')"
            if [[ -n "$CANDIDATE_ID" ]] && can_codesign_noninteractive "$CANDIDATE_ID" "$APP_PATH/Contents/MacOS/OpenStage"; then
                DMG_SIGNING_IDENTITY="$CANDIDATE_ID"
                break 2
            fi
        done < <(printf '%s\n' "$IDENTITIES" | grep -F "$pattern" || true)
    done
    if [[ -z "$DMG_SIGNING_IDENTITY" && -n "$IDENTITIES" ]]; then
        echo "==> WARNING: No non-interactive codesign identity available for outer DMG; preserving inner signed .app."
    fi
fi
if [[ -n "$DMG_SIGNING_IDENTITY" && "$DMG_SIGNING_IDENTITY" != "-" ]]; then
    echo "==> Signing DMG with identity $DMG_SIGNING_IDENTITY..."
    codesign --force --timestamp --sign "$DMG_SIGNING_IDENTITY" "$OUTPUT_PATH"
    codesign --verify --strict "$OUTPUT_PATH"
fi

echo "==> Packaged and verified: $OUTPUT_PATH"
