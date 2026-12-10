#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="$HOME/.cargo/bin:$PATH"
if [[ -n "${SSL_CERT_FILE:-}" && -z "${CARGO_HTTP_CAINFO:-}" ]]; then
    export CARGO_HTTP_CAINFO="$SSL_CERT_FILE"
fi

if ! command -v cargo-deny >/dev/null 2>&1; then
    echo "Error: cargo-deny not found in PATH. Install with: cargo install cargo-deny" >&2
    exit 1
fi

cd "$ROOT_DIR"
echo "==> Verifying dependency licenses via cargo-deny..."
cargo deny check licenses
echo "==> License policy check passed."
