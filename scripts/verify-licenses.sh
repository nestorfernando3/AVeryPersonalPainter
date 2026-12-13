#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="$HOME/.cargo/bin:$PATH"
if [[ -n "${SSL_CERT_FILE:-}" && -z "${CARGO_HTTP_CAINFO:-}" ]]; then
    export CARGO_HTTP_CAINFO="$SSL_CERT_FILE"
fi

OFFLINE_FLAG=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --offline)
            OFFLINE_FLAG=(--offline)
            shift
            ;;
        -h|--help)
            echo "Usage: $0 [--offline]"
            echo "Runs full cargo-deny supply-chain verification (advisories, bans, licenses, sources)."
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            echo "Usage: $0 [--offline]" >&2
            exit 1
            ;;
    esac
done

if ! command -v cargo-deny >/dev/null 2>&1; then
    echo "Error: cargo-deny not found in PATH. Install with: cargo install cargo-deny --version 0.22.3 --locked" >&2
    exit 1
fi

cd "$ROOT_DIR"
echo "==> Verifying supply-chain policy via cargo-deny (advisories, bans, licenses, sources)..."
cargo deny --locked ${OFFLINE_FLAG[@]+"${OFFLINE_FLAG[@]}"} check
echo "==> Supply-chain policy check passed."
