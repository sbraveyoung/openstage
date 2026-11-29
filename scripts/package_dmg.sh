#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_PATH="$ROOT_DIR/build/OpenStage.app"
OUTPUT_PATH="$ROOT_DIR/build/OpenStage.dmg"
VOL_NAME="OpenStage"
REBUILD_APP=0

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

if [[ "$REBUILD_APP" == "1" || ! -d "$APP_PATH" ]]; then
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

echo "==> Packaged and verified: $OUTPUT_PATH"
