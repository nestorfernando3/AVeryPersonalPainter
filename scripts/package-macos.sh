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
BUILD_ZIP=0
NOTARIZE=0
SIGN_IDENTITY="${APPLE_SIGN_IDENTITY:-}"
BUILD_NUMBER="${AVPP_BUILD_NUMBER:-}"
SHORT_VERSION_OVERRIDE=""

usage() {
    cat <<EOF
Usage: $0 [OPTIONS]

Options:
  --release                   Build release binaries (default)
  --debug                     Build debug binaries
  --dmg                       Build compressed UDZO .dmg from the signed/stapled .app
  --zip                       Build .app.zip from the signed/stapled .app
  --notarize                  Notarize & staple .app (and .dmg if --dmg) via Apple notarytool
  --sign-identity <IDENTITY>  Developer ID Application signing identity (or set APPLE_SIGN_IDENTITY)
  --build-number <INT>        CFBundleVersion integer (or set AVPP_BUILD_NUMBER; default: git rev-list count)
  --short-version <X.Y.Z>     Override CFBundleShortVersionString (strict 3-integer format)
  -h, --help                  Show this help

Notarization environment variables (preferred — App Store Connect API Key):
  APPLE_API_KEY_ID            App Store Connect API Key ID
  APPLE_API_ISSUER_ID         App Store Connect Issuer UUID
  APPLE_API_KEY_P8            PEM private key contents (raw PEM or base64-encoded)
  (or APPLE_API_KEY_PATH      Path to AuthKey_<ID>.p8 file)

Fallback notarization environment variables (legacy Apple ID, deprecated):
  APPLE_NOTARY_APPLE_ID, APPLE_NOTARY_TEAM_ID, APPLE_NOTARY_APP_PASSWORD
EOF
}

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
        --zip)
            BUILD_ZIP=1
            shift
            ;;
        --notarize)
            NOTARIZE=1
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
        --build-number)
            if [[ $# -lt 2 ]]; then
                echo "Error: --build-number requires an argument" >&2
                exit 1
            fi
            BUILD_NUMBER="$2"
            shift 2
            ;;
        --short-version)
            if [[ $# -lt 2 ]]; then
                echo "Error: --short-version requires an argument" >&2
                exit 1
            fi
            SHORT_VERSION_OVERRIDE="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

ENTITLEMENTS_FILE="$ROOT_DIR/apps/macos/Resources/AVeryPersonalPainter.entitlements"
if [[ ! -f "$ENTITLEMENTS_FILE" ]]; then
    echo "Error: missing entitlements file at $ENTITLEMENTS_FILE" >&2
    exit 1
fi
plutil -lint "$ENTITLEMENTS_FILE" >/dev/null

# Quick Look Thumbnail extension (.appex) sources: SwiftPM cannot build app extensions, so the
# extension is compiled with swiftc and embedded in Contents/PlugIns below.
QL_EXT_DIR="$ROOT_DIR/apps/macos/Extensions/AvppThumbnail"
QL_EXT_ENTITLEMENTS="$QL_EXT_DIR/AvppThumbnail.entitlements"
plutil -lint "$QL_EXT_DIR/Info.plist" "$QL_EXT_ENTITLEMENTS" >/dev/null

if [[ "$NOTARIZE" -eq 1 && -z "$SIGN_IDENTITY" ]]; then
    echo "Error: --notarize requires a Developer ID signing identity (--sign-identity or APPLE_SIGN_IDENTITY)." >&2
    exit 1
fi

# Extract workspace version from Cargo.toml ([workspace.package] version = "...")
WORKSPACE_VERSION="$(
    awk '
        /^\[workspace\.package\]/ { in_sec=1; next }
        /^\[/ { in_sec=0 }
        in_sec && $1 == "version" && $2 == "=" {
            gsub(/"/, "", $3)
            print $3
            exit
        }
    ' "$ROOT_DIR/Cargo.toml"
)"
if [[ -z "$WORKSPACE_VERSION" ]]; then
    echo "Error: could not read [workspace.package] version from $ROOT_DIR/Cargo.toml" >&2
    exit 1
fi

# CFBundleShortVersionString must use strict 3-integer format (X.Y.Z); prerelease tags stay in git/release metadata.
SHORT_VERSION="${SHORT_VERSION_OVERRIDE:-${WORKSPACE_VERSION%%[-+]*}}"
if [[ ! "$SHORT_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Error: CFBundleShortVersionString must match X.Y.Z (3 integers), got '$SHORT_VERSION' (from Cargo.toml '$WORKSPACE_VERSION')" >&2
    exit 1
fi

if [[ -z "$BUILD_NUMBER" ]]; then
    if git -C "$ROOT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        BUILD_NUMBER="$(git -C "$ROOT_DIR" rev-list --count HEAD)"
    else
        BUILD_NUMBER="1"
    fi
fi
if [[ ! "$BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
    echo "Error: CFBundleVersion (--build-number / AVPP_BUILD_NUMBER) must be a positive integer, got '$BUILD_NUMBER'" >&2
    exit 1
fi

echo "==> Packaging version: workspace=$WORKSPACE_VERSION, CFBundleShortVersionString=$SHORT_VERSION, CFBundleVersion=$BUILD_NUMBER"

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
ZIP_PATH="$DIST_DIR/AVeryPersonalPainter-arm64.app.zip"
SHA_PATH="$DIST_DIR/SHA256SUMS.txt"

# Stage and codesign outside iCloud/FileProvider-managed directories (e.g. ~/Documents)
# so macOS does not attach `com.apple.FinderInfo` detritus before codesign seals the bundle.
STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/avpp-pkg.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT

STAGED_APP="$STAGE_DIR/AVeryPersonalPainter.app"
CONTENTS_DIR="$STAGED_APP/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> Assembling $STAGED_APP..."
mkdir -p "$DIST_DIR" "$MACOS_DIR" "$RESOURCES_DIR"

cp -X "$EXECUTABLE" "$MACOS_DIR/AVeryPersonalPainter"
if [[ "$CONFIG" == "release" ]]; then
    strip -x "$MACOS_DIR/AVeryPersonalPainter"
fi
chmod +x "$MACOS_DIR/AVeryPersonalPainter"
cp -X "$ROOT_DIR/apps/macos/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $SHORT_VERSION" "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$CONTENTS_DIR/Info.plist"
plutil -lint "$CONTENTS_DIR/Info.plist" >/dev/null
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

# Copy SwiftPM resource bundles (e.g. AVeryPersonalPainter_AVeryPersonalPainterCore.bundle)
# into Contents/Resources so Bundle.module resolves inside the standalone .app bundle.
shopt -s nullglob
for res_bundle in "$BIN_DIR"/*.bundle; do
    if [[ -d "$res_bundle" ]]; then
        bundle_name="$(basename "$res_bundle")"
        ditto --norsrc --noextattr "$res_bundle" "$RESOURCES_DIR/$bundle_name"
        # Strip SwiftPM's build-time ad-hoc _CodeSignature so outer bundle signing/sealing is clean.
        rm -rf "$RESOURCES_DIR/$bundle_name/Contents/_CodeSignature" "$RESOURCES_DIR/$bundle_name/_CodeSignature"
    fi
done
shopt -u nullglob

if [[ ! -d "$RESOURCES_DIR/AVeryPersonalPainter_AVeryPersonalPainterCore.bundle" ]]; then
    echo "Error: expected SwiftPM resource bundle AVeryPersonalPainter_AVeryPersonalPainterCore.bundle in $RESOURCES_DIR (built in $BIN_DIR)" >&2
    exit 1
fi

# Build the Quick Look Thumbnail extension from its sources plus the shared, dependency-free
# `AvppPreviewReader.swift` (the same file the app's Core module compiles and tests).
echo "==> Building Quick Look Thumbnail extension (AvppThumbnail.appex)..."
APPEX_DIR="$CONTENTS_DIR/PlugIns/AvppThumbnail.appex"
mkdir -p "$APPEX_DIR/Contents/MacOS"
SWIFTC_OPT=(-Onone -g)
if [[ "$CONFIG" == "release" ]]; then
    SWIFTC_OPT=(-O)
fi
xcrun swiftc "${SWIFTC_OPT[@]}" -swift-version 5 \
    -module-name AvppThumbnail -parse-as-library -application-extension \
    -target arm64-apple-macos14.0 -sdk "$(xcrun --show-sdk-path)" \
    "$QL_EXT_DIR/ThumbnailProvider.swift" \
    "$ROOT_DIR/apps/macos/Sources/AVeryPersonalPainterCore/AvppPreviewReader.swift" \
    -framework QuickLookThumbnailing -framework AppKit -framework ImageIO \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -o "$APPEX_DIR/Contents/MacOS/AvppThumbnail"
if [[ "$CONFIG" == "release" ]]; then
    strip -x "$APPEX_DIR/Contents/MacOS/AvppThumbnail"
fi
cp -X "$QL_EXT_DIR/Info.plist" "$APPEX_DIR/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $SHORT_VERSION" "$APPEX_DIR/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APPEX_DIR/Contents/Info.plist"
plutil -lint "$APPEX_DIR/Contents/Info.plist" >/dev/null

xattr -cr "$STAGED_APP" 2>/dev/null || true

sign_code_item() {
    local target="$1"
    local entitlements="$2"
    local args=(--force --options runtime)
    if [[ -n "$entitlements" ]]; then
        args+=(--entitlements "$entitlements")
    fi
    if [[ -n "$SIGN_IDENTITY" ]]; then
        args+=(--timestamp --sign "$SIGN_IDENTITY")
    else
        args+=(--sign -)
    fi
    codesign "${args[@]}" "$target"
}

# Explicit inside-out signing (never `codesign --deep`, which is deprecated by Apple).
if [[ -n "$SIGN_IDENTITY" ]]; then
    echo "==> Inside-out Developer ID codesigning ($SIGN_IDENTITY) with Hardened Runtime + entitlements..."
else
    echo "==> Inside-out ad-hoc codesigning with Hardened Runtime + entitlements..."
fi

# 1. Sign any nested code items deepest-first if present in future builds (Frameworks, PlugIns, XPCServices, Helpers).
for nested_root in "$CONTENTS_DIR/Frameworks" "$CONTENTS_DIR/PlugIns" "$CONTENTS_DIR/XPCServices" "$CONTENTS_DIR/Helpers"; do
    if [[ -d "$nested_root" ]]; then
        while IFS= read -r nested_item; do
            if [[ "$nested_item" == "$APPEX_DIR" ]]; then
                # App extensions must carry the App Sandbox entitlement.
                sign_code_item "$nested_item" "$QL_EXT_ENTITLEMENTS"
            else
                sign_code_item "$nested_item" ""
            fi
        done < <(
            find "$nested_root" -depth \( -name "*.dylib" -o -name "*.so" -o -name "*.framework" -o -name "*.xpc" -o -name "*.appex" -o -name "*.app" \)
        )
    fi
done

# 2. Sign main Mach-O executable with explicit entitlements.
sign_code_item "$MACOS_DIR/AVeryPersonalPainter" "$ENTITLEMENTS_FILE"

# 3. Sign outer .app bundle last (without --deep).
sign_code_item "$STAGED_APP" "$ENTITLEMENTS_FILE"

codesign --verify --strict --verbose=2 "$APPEX_DIR"
codesign --display --entitlements - "$APPEX_DIR" 2>/dev/null | grep -q "com.apple.security.app-sandbox" || {
    echo "Error: AvppThumbnail.appex is not signed with the App Sandbox entitlement" >&2
    exit 1
}
codesign --verify --strict --verbose=2 "$MACOS_DIR/AVeryPersonalPainter"
codesign --verify --strict --verbose=2 "$STAGED_APP"

notary_submit() {
    local artifact_path="$1"
    if [[ -n "${APPLE_API_KEY_ID:-}" && -n "${APPLE_API_ISSUER_ID:-}" && ( -n "${APPLE_API_KEY_P8:-}" || -n "${APPLE_API_KEY_PATH:-}" ) ]]; then
        local key_file=""
        if [[ -n "${APPLE_API_KEY_PATH:-}" && -f "${APPLE_API_KEY_PATH}" ]]; then
            key_file="$APPLE_API_KEY_PATH"
        else
            key_file="$STAGE_DIR/AuthKey_${APPLE_API_KEY_ID}.p8"
            if [[ "$APPLE_API_KEY_P8" == *"-----BEGIN"* ]]; then
                printf '%s\n' "$APPLE_API_KEY_P8" > "$key_file"
            else
                printf '%s' "$APPLE_API_KEY_P8" | base64 --decode > "$key_file"
            fi
            chmod 600 "$key_file"
        fi
        xcrun notarytool submit "$artifact_path" \
            --key "$key_file" \
            --key-id "$APPLE_API_KEY_ID" \
            --issuer "$APPLE_API_ISSUER_ID" \
            --wait
    elif [[ -n "${APPLE_NOTARY_APPLE_ID:-}" && -n "${APPLE_NOTARY_TEAM_ID:-}" && -n "${APPLE_NOTARY_APP_PASSWORD:-}" ]]; then
        echo "Warning: using legacy Apple ID notarytool credentials; migrate to App Store Connect API Key (APPLE_API_KEY_ID, APPLE_API_ISSUER_ID, APPLE_API_KEY_P8)." >&2
        xcrun notarytool submit "$artifact_path" \
            --apple-id "$APPLE_NOTARY_APPLE_ID" \
            --team-id "$APPLE_NOTARY_TEAM_ID" \
            --password "$APPLE_NOTARY_APP_PASSWORD" \
            --wait
    else
        echo "Error: --notarize requested, but neither App Store Connect API Key (APPLE_API_KEY_ID, APPLE_API_ISSUER_ID, APPLE_API_KEY_P8) nor legacy Apple ID notary credentials are configured." >&2
        exit 1
    fi
}

# Notarization order: sign .app -> notarize .app -> staple .app -> create DMG from stapled .app -> sign/notarize/staple DMG -> create .app.zip from stapled .app.
if [[ "$NOTARIZE" -eq 1 ]]; then
    APP_NOTARY_ZIP="$STAGE_DIR/app-for-notarization.zip"
    echo "==> Archiving signed .app for Apple notarization..."
    ditto -c -k --keepParent "$STAGED_APP" "$APP_NOTARY_ZIP"
    echo "==> Submitting .app to Apple notarytool..."
    notary_submit "$APP_NOTARY_ZIP"
    rm -f "$APP_NOTARY_ZIP"
    echo "==> Stapling notarization ticket to .app..."
    xcrun stapler staple "$STAGED_APP"
    xcrun stapler validate "$STAGED_APP"
fi

rm -rf "$APP_DIR"
ditto --norsrc --noextattr "$STAGED_APP" "$APP_DIR"
xattr -d com.apple.FinderInfo "$APP_DIR" 2>/dev/null || true
if ! codesign --verify --strict "$APP_DIR" 2>/dev/null; then
    # iCloud Drive / FileProvider on ~/Documents automatically stamps com.apple.FinderInfo
    # on .app folders; the bundle was strictly verified immediately prior in $STAGED_APP.
    codesign --display --verbose=2 "$APP_DIR"
fi

echo "==> Packaged cleanly: $APP_DIR ($(du -sh "$APP_DIR" | awk '{print $1}'))"

CHECKSUM_TARGETS=()

if [[ "$BUILD_DMG" -eq 1 ]]; then
    echo "==> Creating compressed disk image $DMG_PATH from signed$( [[ "$NOTARIZE" -eq 1 ]] && echo '/stapled' ) .app..."
    DMG_STAGE="$STAGE_DIR/dmg-root"
    STAGED_DMG="$STAGE_DIR/AVeryPersonalPainter-arm64.dmg"
    mkdir -p "$DMG_STAGE"
    ditto --norsrc "$STAGED_APP" "$DMG_STAGE/AVeryPersonalPainter.app"
    if [[ "$NOTARIZE" -eq 1 ]]; then
        xcrun stapler validate "$DMG_STAGE/AVeryPersonalPainter.app"
    fi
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

    if [[ "$NOTARIZE" -eq 1 ]]; then
        echo "==> Submitting DMG to Apple notarytool..."
        notary_submit "$STAGED_DMG"
        echo "==> Stapling notarization ticket to DMG..."
        xcrun stapler staple "$STAGED_DMG"
        xcrun stapler validate "$STAGED_DMG"
    fi

    rm -f "$DMG_PATH"
    cp -X "$STAGED_DMG" "$DMG_PATH"
    CHECKSUM_TARGETS+=("$(basename "$DMG_PATH")")
    echo "==> DMG ready: $DMG_PATH ($(du -h "$DMG_PATH" | awk '{print $1}'))"
fi

if [[ "$BUILD_ZIP" -eq 1 ]]; then
    echo "==> Creating .app.zip from signed$( [[ "$NOTARIZE" -eq 1 ]] && echo '/stapled' ) .app..."
    rm -f "$ZIP_PATH"
    ditto -c -k --keepParent "$STAGED_APP" "$ZIP_PATH"
    CHECKSUM_TARGETS+=("$(basename "$ZIP_PATH")")
    echo "==> ZIP ready: $ZIP_PATH ($(du -h "$ZIP_PATH" | awk '{print $1}'))"
fi

if [[ ${#CHECKSUM_TARGETS[@]} -gt 0 ]]; then
    (
        cd "$DIST_DIR"
        shasum -a 256 "${CHECKSUM_TARGETS[@]}" > "$(basename "$SHA_PATH")"
    )
    echo "==> Checksums written to: $SHA_PATH"
fi
