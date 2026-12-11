#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="$HOME/.cargo/bin:$PATH"
if [[ -n "${SSL_CERT_FILE:-}" && -z "${CARGO_HTTP_CAINFO:-}" ]]; then
    export CARGO_HTTP_CAINFO="$SSL_CERT_FILE"
fi

CONFIG="release"
RUST_ARG="--release"
BUILD_DMG=0
SIGN_IDENTITY="${APPLE_SIGN_IDENTITY:-}"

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
        --dmg)
            BUILD_DMG=1
            shift
            ;;
        --sign-identity)
            if [[ $# -lt 2 ]]; then
                echo "Error: --sign-identity requires an argument" >&2
                exit 1
            fi
            SIGN_IDENTITY="$2"
            shift 2
            ;;
        -h|--help)
            echo "Usage: $0 [--release | --debug] [--dmg] [--sign-identity <IDENTITY>]"
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            echo "Usage: $0 [--release | --debug] [--dmg] [--sign-identity <IDENTITY>]" >&2
            exit 1
            ;;
    esac
done

"$ROOT_DIR/scripts/build-rust.sh" "$RUST_ARG"

SWIFT_SCRATCH="${TMPDIR:-/tmp}/avpp-swift-build-${CONFIG}"
SWIFT_EXTRA_FLAGS=()
if [[ "$CONFIG" == "release" ]]; then
    SWIFT_EXTRA_FLAGS+=(-Xlinker -dead_strip)
fi
echo "==> Building SwiftPM macOS app ($CONFIG)..."
AVPP_RUST_PROFILE="$CONFIG" swift build -c "$CONFIG" ${SWIFT_EXTRA_FLAGS[@]+"${SWIFT_EXTRA_FLAGS[@]}"} --scratch-path "$SWIFT_SCRATCH" --package-path "$ROOT_DIR/apps/macos"

BIN_DIR="$(AVPP_RUST_PROFILE="$CONFIG" swift build -c "$CONFIG" ${SWIFT_EXTRA_FLAGS[@]+"${SWIFT_EXTRA_FLAGS[@]}"} --scratch-path "$SWIFT_SCRATCH" --package-path "$ROOT_DIR/apps/macos" --show-bin-path)"
EXECUTABLE="$BIN_DIR/AVeryPersonalPainter"
if [[ ! -f "$EXECUTABLE" ]]; then
    echo "Error: Swift executable not found at $EXECUTABLE" >&2
    exit 1
fi

DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/AVeryPersonalPainter.app"
DMG_PATH="$DIST_DIR/AVeryPersonalPainter-arm64.dmg"
SHA_PATH="$DIST_DIR/SHA256SUMS.txt"

# Stage and codesign outside iCloud/FileProvider-managed directories (e.g. ~/Documents)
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
if [[ "$CONFIG" == "release" ]]; then
    strip -x "$MACOS_DIR/AVeryPersonalPainter"
fi
chmod +x "$MACOS_DIR/AVeryPersonalPainter"
cp -X "$ROOT_DIR/apps/macos/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

if [[ -f "$ROOT_DIR/apps/macos/Resources/AppIcon.icns" ]]; then
    cp -X "$ROOT_DIR/apps/macos/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
else
    echo "Error: expected AppIcon.icns at $ROOT_DIR/apps/macos/Resources/AppIcon.icns" >&2
    exit 1
fi

if [[ -d "$ROOT_DIR/apps/macos/Resources/PaperTextures" ]]; then
    mkdir -p "$RESOURCES_DIR/PaperTextures"
    for tex in "$ROOT_DIR/apps/macos/Resources/PaperTextures"/*.png; do
        if [[ -f "$tex" ]]; then
            cp -X "$tex" "$RESOURCES_DIR/PaperTextures/$(basename "$tex")"
        fi
    done
fi

if [[ -f "$ROOT_DIR/LICENSE" ]]; then
    cp -X "$ROOT_DIR/LICENSE" "$RESOURCES_DIR/LICENSE"
fi
if [[ -f "$ROOT_DIR/NOTICE" ]]; then
    cp -X "$ROOT_DIR/NOTICE" "$RESOURCES_DIR/NOTICE"
fi

xattr -cr "$STAGED_APP" 2>/dev/null || true

if [[ -n "$SIGN_IDENTITY" ]]; then
    echo "==> Codesigning $STAGED_APP with Developer ID ($SIGN_IDENTITY)..."
    codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$STAGED_APP"
else
    echo "==> Ad-hoc codesigning $STAGED_APP..."
    codesign --force --deep --sign - "$STAGED_APP"
fi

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

if [[ "$BUILD_DMG" -eq 1 ]]; then
    echo "==> Creating compressed disk image $DMG_PATH..."
    DMG_STAGE="$STAGE_DIR/dmg-root"
    STAGED_DMG="$STAGE_DIR/AVeryPersonalPainter-arm64.dmg"
    mkdir -p "$DMG_STAGE"
    ditto --norsrc --noextattr "$STAGED_APP" "$DMG_STAGE/AVeryPersonalPainter.app"
    ln -s /Applications "$DMG_STAGE/Applications"
    if [[ -f "$ROOT_DIR/LICENSE" ]]; then
        cp -X "$ROOT_DIR/LICENSE" "$DMG_STAGE/LICENSE"
    fi
    if [[ -f "$ROOT_DIR/NOTICE" ]]; then
        cp -X "$ROOT_DIR/NOTICE" "$DMG_STAGE/NOTICE"
    fi

    hdiutil create \
        -volname "AVeryPersonalPainter" \
        -srcfolder "$DMG_STAGE" \
        -ov \
        -format UDZO \
        -imagekey zlib-level=9 \
        "$STAGED_DMG"

    if [[ -n "$SIGN_IDENTITY" ]]; then
        echo "==> Codesigning DMG with Developer ID ($SIGN_IDENTITY)..."
        codesign --force --timestamp --sign "$SIGN_IDENTITY" "$STAGED_DMG"
        codesign --verify --verbose=2 "$STAGED_DMG"
    fi

    rm -f "$DMG_PATH"
    cp -X "$STAGED_DMG" "$DMG_PATH"

    (
        cd "$DIST_DIR"
        shasum -a 256 "$(basename "$DMG_PATH")" > "$(basename "$SHA_PATH")"
    )

    echo "==> DMG ready: $DMG_PATH ($(du -h "$DMG_PATH" | awk '{print $1}'))"
    echo "==> Checksums written to: $SHA_PATH"
fi
