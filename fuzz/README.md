# AVeryPersonalPainter `cargo-fuzz` Harness

Coverage-guided libFuzzer targets for all untrusted binary and archive parser surfaces in `engine-gpu` and `engine-media` (`docs/DIAGNOSTICO-MEJORAS.md` §3.8).

This directory declares its own isolated `[workspace]` in `fuzz/Cargo.toml` so `cargo test --workspace --locked`, `cargo clippy --workspace`, and `cargo deny --locked check` on the main workspace are unaffected and remain 100% offline-reproducible.

## Targets

| Target | Parser surfaces covered |
|---|---|
| `load_avpp` | Full `.avpp` ZIP `STORE` parser (`load_avpp_with_budgets`, `load_avpp_for_engine`), `manifest.json` migration/validation, `preview.png` decoding, `AVPM` mixing tray container, `AVPT` tile blobs, and inner LZ4 decompression |
| `decode_tile_blob` | `CompressedTilePayload::decompress*`, `decompress_tile_delta_checked`, and `AVPT` tile-channel blob framing (`decode_tile_channel_blob`) |
| `decode_tray_blob` | `CeramicMixingTray::decode_lz4_snapshot` (native `672×672` + legacy `512×512` upsampling) and `AVPM` mixing tray container (`decode_mixing_tray_blob`) |

## Prerequisites (local or nightly CI)

```bash
rustup toolchain install nightly
cargo install cargo-fuzz
```

## Running Locally

Run from the repository root (`cargo fuzz` automatically detects `fuzz/Cargo.toml`):

```bash
# Quick 60-second smoke fuzz per target (capped RSS to detect any OOM regressions):
cargo +nightly fuzz run load_avpp -- -max_total_time=60 -rss_limit_mb=2048
cargo +nightly fuzz run decode_tile_blob -- -max_total_time=60 -rss_limit_mb=2048
cargo +nightly fuzz run decode_tray_blob -- -max_total_time=60 -rss_limit_mb=2048
```

## Nightly CI / Extended Runs

```bash
# 5-minute multi-job fuzzing per target with memory & artifact caps:
for target in load_avpp decode_tile_blob decode_tray_blob; do
  cargo +nightly fuzz run "$target" -- \
    -max_total_time=300 \
    -rss_limit_mb=2048 \
    -timeout=10 \
    -print_final_stats=1
done
```

### Reproducing & Minimizing a Crash Artifact

```bash
cargo +nightly fuzz run load_avpp fuzz/artifacts/load_avpp/crash-<hash>
cargo +nightly fuzz tmin load_avpp fuzz/artifacts/load_avpp/crash-<hash>
```

## Deterministic Offline Regression Companion

On stable toolchains and offline CI (without nightly/libFuzzer), the deterministic mutation corpus and roundtrip property tests live in:

- `crates/engine-gpu/tests/blob_properties_and_fuzz.rs`
- `crates/engine-core/tests/spectral_properties.rs`

Run them with:

```bash
RUSTUP_TOOLCHAIN=stable cargo test --workspace --release --locked
```
