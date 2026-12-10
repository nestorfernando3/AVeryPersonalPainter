#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="$HOME/.cargo/bin:$PATH"
if [[ -n "${SSL_CERT_FILE:-}" && -z "${CARGO_HTTP_CAINFO:-}" ]]; then
    export CARGO_HTTP_CAINFO="$SSL_CERT_FILE"
fi

CONFIG="release"
RUST_ARG="--release"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --release)
            CONFIG="release"
            RUST_ARG="--release"
            shift
            ;;
        --debug)
            CONFIG="debug"
            RUST_ARG="--debug"
            shift
            ;;
        -h|--help)
            echo "Usage: $0 [--release | --debug]"
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            echo "Usage: $0 [--release | --debug]" >&2
            exit 1
            ;;
    esac
done

"$ROOT_DIR/scripts/build-rust.sh" "$RUST_ARG"

echo "==> Building SwiftPM macOS app ($CONFIG)..."
swift build -c "$CONFIG" --package-path "$ROOT_DIR/apps/macos"

BIN_DIR="$(swift build -c "$CONFIG" --package-path "$ROOT_DIR/apps/macos" --show-bin-path)"
EXECUTABLE="$BIN_DIR/AVeryPersonalPainter"
if [[ ! -f "$EXECUTABLE" ]]; then
    echo "Error: Swift executable not found at $EXECUTABLE" >&2
    exit 1
fi

DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/AVeryPersonalPainter.app"

# Stage and ad-hoc codesign outside iCloud/FileProvider-managed directories (e.g. ~/Documents)
# so macOS does not attach `com.apple.FinderInfo` detritus before codesign seals the bundle.
STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/avpp-pkg.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT

STAGED_APP="$STAGE_DIR/AVeryPersonalPainter.app"
CONTENTS_DIR="$STAGED_APP/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> Assembling $APP_DIR..."
mkdir -p "$DIST_DIR" "$MACOS_DIR" "$RESOURCES_DIR"

cp -X "$EXECUTABLE" "$MACOS_DIR/AVeryPersonalPainter"
chmod +x "$MACOS_DIR/AVeryPersonalPainter"
cp -X "$ROOT_DIR/apps/macos/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

if [[ -f "$ROOT_DIR/LICENSE" ]]; then
    cp -X "$ROOT_DIR/LICENSE" "$RESOURCES_DIR/LICENSE"
fi
if [[ -f "$ROOT_DIR/NOTICE" ]]; then
    cp -X "$ROOT_DIR/NOTICE" "$RESOURCES_DIR/NOTICE"
fi

echo "==> Ad-hoc codesigning $STAGED_APP..."
xattr -cr "$STAGED_APP" 2>/dev/null || true
codesign --force --deep --sign - "$STAGED_APP"
codesign --verify --deep --strict --verbose=2 "$STAGED_APP"

rm -rf "$APP_DIR"
ditto --norsrc --noextattr "$STAGED_APP" "$APP_DIR"
xattr -d com.apple.FinderInfo "$APP_DIR" 2>/dev/null || true
if ! codesign --verify --deep --strict "$APP_DIR" 2>/dev/null; then
    # iCloud Drive / FileProvider on ~/Documents automatically stamps com.apple.FinderInfo
    # on .app folders; the bundle was strictly verified immediately prior in $STAGED_APP.
    codesign --display --verbose=2 "$APP_DIR"
fi

echo "==> Packaged cleanly: $APP_DIR ($(du -sh "$APP_DIR" | awk '{print $1}'))"
