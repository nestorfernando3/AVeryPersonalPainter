#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="$HOME/.cargo/bin:$PATH"
if [[ -n "${SSL_CERT_FILE:-}" && -z "${CARGO_HTTP_CAINFO:-}" ]]; then
    export CARGO_HTTP_CAINFO="$SSL_CERT_FILE"
fi

PROFILE="release"
CARGO_FLAGS=(--release)

while [[ $# -gt 0 ]]; do
    case "$1" in
        --release)
            PROFILE="release"
            CARGO_FLAGS=(--release)
            shift
            ;;
        --debug)
            PROFILE="debug"
            CARGO_FLAGS=()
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

cd "$ROOT_DIR"

echo "==> Building engine-ffi staticlib ($PROFILE)..."
cargo build --locked -p engine-ffi ${CARGO_FLAGS[@]+"${CARGO_FLAGS[@]}"}

HEADER_OUT="$ROOT_DIR/apps/macos/Sources/CAvppEngine/include/avpp_engine.h"
echo "==> Verifying/regenerating C ABI header ($HEADER_OUT)..."
if ! command -v cbindgen >/dev/null 2>&1; then
    echo "Error: cbindgen not found in PATH. Install with: cargo install cbindgen --version 0.29.4 --locked" >&2
    exit 1
fi

HEADER_TMP="$(mktemp "${TMPDIR:-/tmp}/avpp_engine.h.XXXXXX")"
trap 'rm -f "$HEADER_TMP"' EXIT
cbindgen \
    --config "$ROOT_DIR/crates/engine-ffi/cbindgen.toml" \
    --crate engine-ffi \
    --output "$HEADER_TMP"

if [[ ! -f "$HEADER_OUT" ]] || ! cmp -s "$HEADER_TMP" "$HEADER_OUT"; then
    mv "$HEADER_TMP" "$HEADER_OUT"
else
    rm -f "$HEADER_TMP"
fi

STATIC_LIB="$ROOT_DIR/target/$PROFILE/libavpp_engine.a"
if [[ ! -f "$STATIC_LIB" ]]; then
    echo "Error: expected static library not found at $STATIC_LIB" >&2
    exit 1
fi

echo "==> Built staticlib: $STATIC_LIB ($(du -h "$STATIC_LIB" | awk '{print $1}'))"
