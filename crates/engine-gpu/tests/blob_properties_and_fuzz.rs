//! Property-based roundtrip tests and high-volume deterministic mutation/fuzz harness
//! for untrusted binary & archive parsers in `engine-gpu` and `engine-media`:
//! - `CompressedTilePayload::{from_raw, decompress, decompress_with_max_len, decompress_exact}`
//! - `decompress_tile_delta_checked`
//! - `CeramicMixingTray::decode_lz4_snapshot`
//! - `document::{save_avpp_atomic, load_avpp, load_avpp_with_budgets, load_avpp_for_engine}`
//!   (including inner `decode_tile_channel_blob` [`AVPT`] and `decode_mixing_tray_blob` [`AVPM`]).
//!
//! Zero external dev-dependencies; runs cleanly offline under `--locked`.

use std::collections::BTreeMap;
use std::fs;
use std::io::{Cursor, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use engine_core::{
    upsample_p3_to_pigment_ks, CanvasSizePreset, ColorP3, CustomOpacityLevel, CustomPigmentEntry,
    LayerBlendMode, LayerInfo, LayerWetState, PigmentId, PigmentRecipe, PigmentSetKind,
    SupportKind, ToolKind,
};
use engine_gpu::document::{
    encode_png_rgba8_display_p3, load_avpp, load_avpp_for_engine, load_avpp_with_budgets,
    save_avpp_atomic, ArchiveBudgets, AVPP_SCHEMA_VERSION, AVPP_TILE_MAGIC, AVPP_TRAY_MAGIC,
    MAX_LAYERS,
};
use engine_gpu::history::{
    compress_tile_delta, decompress_tile_delta_checked, expected_raw_tile_bytes,
};
use engine_gpu::snapshot::{
    AvppArchiveData, CompressedTilePayload, DocumentManifest, LayerTileArchive, MixingTraySnapshot,
    SnapshotChannel, MAX_SNAPSHOT_TILE_BYTES,
};
use engine_gpu::{EngineConfig, WatercolorEngine};
use engine_media::mixing_tray::{
    CeramicMixingTray, LEGACY_TRAY_BUFFER_BYTES, LEGACY_TRAY_SIZE, MIXING_TRAY_SIZE,
    TRAY_BUFFER_BYTES,
};
use engine_media::tile_pool::{pack_f16x2, unpack_f16x2};
use engine_stroke::{PointerKind, StrokePhase, StrokeSample};
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipArchive, ZipWriter};

// =============================================================================
// Deterministic SplitMix64 RNG, byte mutator, and RAII temp directory
// =============================================================================

#[derive(Clone, Debug)]
struct FuzzRng {
    state: u64,
}

impl FuzzRng {
    fn new(seed: u64) -> Self {
        Self { state: seed }
    }

    #[inline]
    fn next_u64(&mut self) -> u64 {
        self.state = self.state.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    #[inline]
    fn next_u32(&mut self) -> u32 {
        (self.next_u64() >> 32) as u32
    }

    #[inline]
    fn gen_usize(&mut self, upper_exclusive: usize) -> usize {
        debug_assert!(upper_exclusive > 0);
        (self.next_u64() as usize) % upper_exclusive
    }

    #[inline]
    fn gen_unit_f32(&mut self) -> f32 {
        ((self.next_u64() >> 40) as f32) / ((1u32 << 24) as f32)
    }

    fn fill_random_bytes(&mut self, dst: &mut [u8]) {
        let mut i = 0;
        while i + 8 <= dst.len() {
            let v = self.next_u64().to_le_bytes();
            dst[i..i + 8].copy_from_slice(&v);
            i += 8;
        }
        if i < dst.len() {
            let v = self.next_u64().to_le_bytes();
            for (slot, &b) in dst[i..].iter_mut().zip(v.iter()) {
                *slot = b;
            }
        }
    }

    /// Generate structured-or-random payload data covering zeros, runs, sparse patches, and noise.
    fn gen_payload(&mut self, len: usize) -> Vec<u8> {
        let mut out = vec![0u8; len];
        if len == 0 {
            return out;
        }
        match self.gen_usize(5) {
            0 => {
                // All zeros (maximally compressible)
            }
            1 => {
                // Constant byte fill
                let fill = (self.next_u64() & 0xFF) as u8;
                out.fill(fill);
            }
            2 => {
                // Sparse non-zero patches (realistic watercolor tile sparsity)
                let patches = 1 + self.gen_usize(6);
                for _ in 0..patches {
                    let start = self.gen_usize(len);
                    let span = (1 + self.gen_usize(64)).min(len - start);
                    self.fill_random_bytes(&mut out[start..start + span]);
                }
            }
            3 => {
                // Periodic gradient pattern
                let step = 1 + (self.next_u64() & 0x1F) as u8;
                let mut acc = (self.next_u64() & 0xFF) as u8;
                for b in &mut out {
                    *b = acc;
                    acc = acc.wrapping_add(step);
                }
            }
            _ => {
                // High-entropy random bytes (incompressible worst case)
                self.fill_random_bytes(&mut out);
            }
        }
        out
    }

    /// Deterministically mutate a byte buffer via truncation, bit-flip, byte-overwrite,
    /// oversized-u32 injection, deletion, insertion, or full random replacement.
    fn mutate_bytes(&mut self, seed_buf: &[u8], max_random_len: usize) -> Vec<u8> {
        let strategy = self.gen_usize(9);
        let mut buf = seed_buf.to_vec();
        match strategy {
            0 => {
                // Pure random bytes (including empty and very short)
                let len = if self.gen_usize(5) == 0 {
                    self.gen_usize(16)
                } else {
                    self.gen_usize(max_random_len.max(1))
                };
                let mut r = vec![0u8; len];
                self.fill_random_bytes(&mut r);
                return r;
            }
            1 => {
                // Truncate at a random offset
                if !buf.is_empty() {
                    let new_len = self.gen_usize(buf.len());
                    buf.truncate(new_len);
                }
            }
            2 => {
                // Flip 1..=8 random bits
                if !buf.is_empty() {
                    let flips = 1 + self.gen_usize(8);
                    for _ in 0..flips {
                        let idx = self.gen_usize(buf.len());
                        let bit = 1u8 << self.gen_usize(8);
                        buf[idx] ^= bit;
                    }
                }
            }
            3 => {
                // Inject dangerous integer boundary values (0, 1, u32::MAX, 2 GiB, etc.) at random offset
                const INTERESTING_U32: [u32; 9] = [
                    0,
                    1,
                    3,
                    4,
                    0x0002_0001,
                    0x0200_0000,
                    0x4000_0000,
                    0x8000_0000,
                    u32::MAX,
                ];
                if buf.len() >= 4 {
                    let offset = if self.gen_usize(2) == 0 {
                        // Bias toward header offsets (0, 4, 8, 12)
                        (self.gen_usize(4) * 4).min(buf.len() - 4)
                    } else {
                        self.gen_usize(buf.len() - 3)
                    };
                    let val = INTERESTING_U32[self.gen_usize(INTERESTING_U32.len())];
                    buf[offset..offset + 4].copy_from_slice(&val.to_le_bytes());
                }
            }
            4 => {
                // Delete a random slice
                if buf.len() > 2 {
                    let start = self.gen_usize(buf.len() - 1);
                    let del = (1 + self.gen_usize(32)).min(buf.len() - start);
                    buf.drain(start..start + del);
                }
            }
            5 => {
                // Insert random garbage bytes at a random offset or append trailing bytes
                let ins_len = 1 + self.gen_usize(48);
                let mut ins = vec![0u8; ins_len];
                self.fill_random_bytes(&mut ins);
                if self.gen_usize(2) == 0 || buf.is_empty() {
                    buf.extend_from_slice(&ins);
                } else {
                    let pos = self.gen_usize(buf.len());
                    buf.splice(pos..pos, ins);
                }
            }
            6 => {
                // Overwrite a contiguous span with invalid UTF-8 / 0xFF bytes
                if !buf.is_empty() {
                    let start = self.gen_usize(buf.len());
                    let span = (1 + self.gen_usize(24)).min(buf.len() - start);
                    for b in &mut buf[start..start + span] {
                        *b = if self.gen_usize(2) == 0 { 0xFF } else { 0x80 };
                    }
                }
            }
            7 => {
                // Duplicate a random chunk inside the buffer
                if buf.len() >= 8 {
                    let start = self.gen_usize(buf.len() - 4);
                    let span = (4 + self.gen_usize(32)).min(buf.len() - start);
                    let chunk = buf[start..start + span].to_vec();
                    let dst = self.gen_usize(buf.len());
                    buf.splice(dst..dst, chunk);
                }
            }
            _ => {
                // Multi-mutation combo: bit flip + truncate or append
                if !buf.is_empty() {
                    let idx = self.gen_usize(buf.len());
                    buf[idx] ^= 0x5A;
                    if self.gen_usize(2) == 0 && buf.len() > 4 {
                        let cut = self.gen_usize(buf.len());
                        buf.truncate(cut);
                    } else {
                        buf.push((self.next_u64() & 0xFF) as u8);
                    }
                }
            }
        }
        buf
    }
}

static FUZZ_TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new(tag: &str) -> Self {
        let seq = FUZZ_TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
        let path =
            std::env::temp_dir().join(format!("avpp_blob_fuzz_{tag}_{}_{seq}", std::process::id()));
        fs::create_dir_all(&path).expect("create temp fuzz dir");
        Self { path }
    }

    fn join(&self, name: &str) -> PathBuf {
        self.path.join(name)
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.path);
    }
}

const ALL_CHANNELS: [SnapshotChannel; 14] = [
    SnapshotChannel::DryRt,
    SnapshotChannel::SettledBank(0),
    SnapshotChannel::SettledBank(1),
    SnapshotChannel::SettledBank(2),
    SnapshotChannel::SettledBank(3),
    SnapshotChannel::Graphite,
    SnapshotChannel::FluidHalf,
    SnapshotChannel::FluidFull,
    SnapshotChannel::FluidWaterF32,
    SnapshotChannel::WetBank(0),
    SnapshotChannel::WetBank(1),
    SnapshotChannel::WetBank(2),
    SnapshotChannel::WetBank(3),
    SnapshotChannel::Mask,
];

const ALL_CHANNELS_FULL: [SnapshotChannel; 14] = ALL_CHANNELS;

fn build_zip_bytes(entries: &[(&str, &[u8])]) -> Vec<u8> {
    let mut cursor = Cursor::new(Vec::new());
    {
        let mut zip = ZipWriter::new(&mut cursor);
        let opts = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
        for &(name, data) in entries {
            zip.start_file(name, opts).expect("start zip entry");
            zip.write_all(data).expect("write zip entry");
        }
        zip.finish().expect("finish zip");
    }
    cursor.into_inner()
}

/// Patch the raw ZIP Local File Header (`PK\x03\x04`) and Central Directory Header (`PK\x01\x02`)
/// of entry #`target_idx` to claim DEFLATE (`method = 8`) or a spoofed huge uncompressed size
/// (`zip-bomb` attack surface) without needing `zip`'s deflate feature enabled.
fn patch_zip_entry_headers(
    mut zip_bytes: Vec<u8>,
    target_idx: usize,
    new_method: Option<u16>,
    spoof_uncompressed_size: Option<u32>,
) -> Vec<u8> {
    // Patch Local File Headers (`PK\x03\x04`)
    let mut seen_lfh = 0usize;
    let mut pos = 0usize;
    while pos + 30 <= zip_bytes.len() {
        if &zip_bytes[pos..pos + 4] == b"PK\x03\x04" {
            if seen_lfh == target_idx {
                if let Some(m) = new_method {
                    zip_bytes[pos + 8..pos + 10].copy_from_slice(&m.to_le_bytes());
                }
                if let Some(sz) = spoof_uncompressed_size {
                    zip_bytes[pos + 22..pos + 26].copy_from_slice(&sz.to_le_bytes());
                }
            }
            seen_lfh += 1;
            let comp_len =
                u32::from_le_bytes(zip_bytes[pos + 18..pos + 22].try_into().unwrap()) as usize;
            let name_len =
                u16::from_le_bytes(zip_bytes[pos + 26..pos + 28].try_into().unwrap()) as usize;
            let extra_len =
                u16::from_le_bytes(zip_bytes[pos + 28..pos + 30].try_into().unwrap()) as usize;
            pos = pos.saturating_add(30 + name_len + extra_len + comp_len);
        } else {
            break;
        }
    }
    // Patch Central Directory Headers (`PK\x01\x02`)
    let mut seen_cdh = 0usize;
    let mut cpos = 0usize;
    while cpos + 46 <= zip_bytes.len() {
        if &zip_bytes[cpos..cpos + 4] == b"PK\x01\x02" {
            if seen_cdh == target_idx {
                if let Some(m) = new_method {
                    zip_bytes[cpos + 10..cpos + 12].copy_from_slice(&m.to_le_bytes());
                }
                if let Some(sz) = spoof_uncompressed_size {
                    zip_bytes[cpos + 24..cpos + 28].copy_from_slice(&sz.to_le_bytes());
                }
            }
            seen_cdh += 1;
            let name_len =
                u16::from_le_bytes(zip_bytes[cpos + 28..cpos + 30].try_into().unwrap()) as usize;
            let extra_len =
                u16::from_le_bytes(zip_bytes[cpos + 30..cpos + 32].try_into().unwrap()) as usize;
            let comment_len =
                u16::from_le_bytes(zip_bytes[cpos + 32..cpos + 34].try_into().unwrap()) as usize;
            cpos = cpos.saturating_add(46 + name_len + extra_len + comment_len);
        } else {
            cpos += 1;
        }
    }
    zip_bytes
}

fn minimal_valid_manifest_json() -> Vec<u8> {
    let manifest = DocumentManifest {
        schema_version: AVPP_SCHEMA_VERSION,
        app_version: "0.2.0-beta.1".to_string(),
        canvas_preset: CanvasSizePreset::Canvas2K,
        width: 2048,
        height: 2048,
        px_per_mm: CanvasSizePreset::Canvas2K.px_per_mm(),
        support_kind: SupportKind::ColdPressCotton,
        support_warmth: 0.35,
        support_seed: 0x51A7_E90D,
        pigment_set: PigmentSetKind::Classic14,
        custom_pigments: Vec::new(),
        active_layer_index: 0,
        layers: vec![LayerInfo {
            id: 1,
            name: "Base".to_string(),
            visible: true,
            opacity: 1.0,
            locked: false,
            wet_state: LayerWetState::Dry,
            has_graphite: false,
            has_paint: true,
            has_mask: false,
            blend_mode: LayerBlendMode::Normal,
        }],
    };
    serde_json::to_vec(&manifest).expect("serialize minimal manifest")
}

fn minimal_valid_preview_png() -> Vec<u8> {
    encode_png_rgba8_display_p3(1, 1, &[245, 240, 232, 255]).expect("encode 1x1 preview")
}

fn minimal_valid_avpm_blob() -> Vec<u8> {
    let header_json = serde_json::to_vec(&serde_json::json!({
        "width": MIXING_TRAY_SIZE,
        "height": MIXING_TRAY_SIZE,
        "pigment_set": PigmentSetKind::Classic14,
        "active_recipe": PigmentRecipe::default()
    }))
    .expect("serialize tray header");
    let mut out = Vec::with_capacity(16 + header_json.len());
    out.extend_from_slice(&AVPP_TRAY_MAGIC);
    out.extend_from_slice(&1u32.to_le_bytes());
    out.extend_from_slice(&(header_json.len() as u32).to_le_bytes());
    out.extend_from_slice(&0u32.to_le_bytes()); // empty tray_lz4
    out.extend_from_slice(&header_json);
    out
}

fn build_avpt_blob(records: &[(u32, &[u8])]) -> Vec<u8> {
    let mut out = Vec::new();
    out.extend_from_slice(&AVPP_TILE_MAGIC);
    out.extend_from_slice(&(records.len() as u32).to_le_bytes());
    for &(tile_idx, payload) in records {
        out.extend_from_slice(&tile_idx.to_le_bytes());
        out.extend_from_slice(&(payload.len() as u32).to_le_bytes());
        out.extend_from_slice(payload);
    }
    out
}

fn write_and_load_for_engine(
    path: &Path,
    bytes: &[u8],
) -> Result<AvppArchiveData, engine_gpu::EngineError> {
    fs::write(path, bytes).expect("write temp avpp");
    load_avpp_for_engine(path)
}

fn write_and_load_full(
    path: &Path,
    bytes: &[u8],
    budgets: ArchiveBudgets,
) -> Result<AvppArchiveData, engine_gpu::EngineError> {
    fs::write(path, bytes).expect("write temp avpp");
    load_avpp_with_budgets(path, budgets)
}

fn build_png_ihdr_bomb(width: u32, height: u32) -> Vec<u8> {
    fn push_chunk(out: &mut Vec<u8>, kind: &[u8; 4], data: &[u8]) {
        out.extend_from_slice(&(data.len() as u32).to_be_bytes());
        out.extend_from_slice(kind);
        out.extend_from_slice(data);
        let mut h = crc32fast::Hasher::new();
        h.update(kind);
        h.update(data);
        out.extend_from_slice(&h.finalize().to_be_bytes());
    }
    let mut out = vec![137, 80, 78, 71, 13, 10, 26, 10];
    let mut ihdr = [0u8; 13];
    ihdr[0..4].copy_from_slice(&width.to_be_bytes());
    ihdr[4..8].copy_from_slice(&height.to_be_bytes());
    ihdr[8] = 8; // bit depth 8
    ihdr[9] = 6; // RGBA
    push_chunk(&mut out, b"IHDR", &ihdr);
    push_chunk(
        &mut out,
        b"IDAT",
        &[0x78, 0x01, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01],
    );
    push_chunk(&mut out, b"IEND", &[]);
    out
}

// =============================================================================
// PART A: Property-based lossless roundtrip tests
// =============================================================================

#[test]
fn prop_compressed_tile_payload_and_channel_deltas_lossless_roundtrip() {
    const CASES: usize = 1_000;
    let mut rng = FuzzRng::new(0x711E_5A5E_2026_1211);

    // Edge sizes always tested first, followed by randomized sizes spanning 0..=MAX_SNAPSHOT_TILE_BYTES.
    let edge_sizes = [
        0usize,
        1,
        2,
        3,
        4,
        7,
        8,
        63,
        64,
        65,
        512,
        4096,
        8192,
        16384,
        32768,
        65536,
        MAX_SNAPSHOT_TILE_BYTES - 1,
        MAX_SNAPSHOT_TILE_BYTES,
    ];

    assert_eq!(
        CompressedTilePayload::empty()
            .decompress()
            .expect("empty payload"),
        None
    );

    for case in 0..CASES {
        let len = if case < edge_sizes.len() {
            edge_sizes[case]
        } else {
            rng.gen_usize(MAX_SNAPSHOT_TILE_BYTES + 1)
        };
        let raw = rng.gen_payload(len);
        let payload = CompressedTilePayload::from_raw(&raw);

        let decoded = payload
            .decompress()
            .expect("valid CompressedTilePayload must decompress")
            .expect("non-empty payload must yield Some");
        assert_eq!(
            decoded, raw,
            "lossless roundtrip mismatch at case {case} (len={len})"
        );

        let exact = payload
            .decompress_exact(len)
            .expect("decompress_exact matching length")
            .expect("Some");
        assert_eq!(exact, raw);

        // Wrong exact length must be rejected cleanly.
        let wrong_len = if len == MAX_SNAPSHOT_TILE_BYTES {
            len - 1
        } else {
            len + 1
        };
        assert!(
            payload.decompress_exact(wrong_len).is_err(),
            "decompress_exact must reject wrong len {wrong_len} (actual {len})"
        );

        // Strict upper bound enforcement.
        assert_eq!(
            payload
                .decompress_with_max_len(len)
                .expect("exact max_len")
                .as_deref(),
            Some(raw.as_slice())
        );
        if len > 0 {
            assert!(
                payload.decompress_with_max_len(len - 1).is_err(),
                "decompress_with_max_len must reject len > max_bytes"
            );
        }
    }

    // Verify all 13 SnapshotChannel variants (including WetBank(3) and Mask) through
    // `compress_tile_delta` / `decompress_tile_delta_checked`.
    for &channel in &ALL_CHANNELS_FULL {
        let expected_len = expected_raw_tile_bytes(channel);
        let raw = rng.gen_payload(expected_len);
        let compressed = compress_tile_delta(Some(&raw));
        let roundtripped = decompress_tile_delta_checked(channel, &compressed)
            .expect("checked channel delta roundtrip")
            .expect("Some");
        assert_eq!(roundtripped, raw);

        // Empty tile delta roundtrips to None.
        assert_eq!(
            decompress_tile_delta_checked(channel, &compress_tile_delta(None)).expect("None delta"),
            None
        );

        // Wrong raw length must be rejected by `decompress_tile_delta_checked`.
        let wrong_short = compress_tile_delta(Some(&raw[..expected_len - 1]));
        assert!(decompress_tile_delta_checked(channel, &wrong_short).is_err());
    }
}

#[test]
fn prop_mixing_tray_lz4_snapshot_native_and_legacy_roundtrip() {
    let mut rng = FuzzRng::new(0x74A7_1240_2026_1211);

    // Empty slice maps cleanly to Ok(None).
    assert_eq!(
        CeramicMixingTray::decode_lz4_snapshot(&[]).expect("empty tray"),
        None
    );

    // Native 672x672 lossless roundtrip across 8 diverse randomized tray patterns.
    let native_len = TRAY_BUFFER_BYTES as usize;
    let mut native_buf = vec![0u8; native_len];
    for case in 0..8 {
        native_buf.fill(0);
        match case {
            0 => {} // pristine porcelain
            1 => {
                // Sparse puddles at corners and center
                for px in [
                    0usize,
                    (MIXING_TRAY_SIZE as usize) - 1,
                    ((MIXING_TRAY_SIZE * MIXING_TRAY_SIZE) as usize) / 2,
                    ((MIXING_TRAY_SIZE * MIXING_TRAY_SIZE) as usize) - 1,
                ] {
                    let base = px * 40;
                    rng.fill_random_bytes(&mut native_buf[base..base + 40]);
                }
            }
            _ => {
                let patches = 4 + rng.gen_usize(12);
                for _ in 0..patches {
                    let start = (rng.gen_usize(native_len - 4096)) & !3;
                    let span = (128 + rng.gen_usize(4096)).min(native_len - start);
                    rng.fill_random_bytes(&mut native_buf[start..start + span]);
                }
            }
        }
        let lz4 = lz4_flex::compress_prepend_size(&native_buf);
        let decoded = CeramicMixingTray::decode_lz4_snapshot(&lz4)
            .expect("native 672x672 tray snapshot must decode")
            .expect("non-empty tray must yield Some");
        assert_eq!(decoded.len(), native_len);
        assert_eq!(decoded, native_buf, "native tray mismatch on case {case}");
    }

    // Legacy 512x512 upsampling roundtrip across 4 randomized valid f16 pigment/water pools.
    let legacy_dim = LEGACY_TRAY_SIZE as usize;
    let mut legacy_u32 = vec![0u32; legacy_dim * legacy_dim * 10];
    for case in 0..4 {
        legacy_u32.fill(0);
        let c0 = 0.2 + 0.6 * rng.gen_unit_f32();
        let w0 = 0.3 + 0.5 * rng.gen_unit_f32();
        let word_idx = rng.gen_usize(8);
        for y in 180..332 {
            for x in 180..332 {
                let base = (y * legacy_dim + x) * 10;
                legacy_u32[base + word_idx] = pack_f16x2(c0, 0.0);
                legacy_u32[base + 8] = pack_f16x2(w0, 0.0);
            }
        }
        let legacy_bytes: &[u8] = bytemuck::cast_slice(&legacy_u32);
        assert_eq!(legacy_bytes.len() as u64, LEGACY_TRAY_BUFFER_BYTES);
        let lz4 = lz4_flex::compress_prepend_size(legacy_bytes);
        let upsampled = CeramicMixingTray::decode_lz4_snapshot(&lz4)
            .expect("legacy 512x512 tray snapshot must upsample cleanly")
            .expect("Some");
        assert_eq!(upsampled.len() as u64, TRAY_BUFFER_BYTES);

        // Verify center pixel preserves pigment concentration & water accurately.
        let dst_u32: &[u32] = bytemuck::cast_slice(&upsampled);
        let cx = (MIXING_TRAY_SIZE / 2) as usize;
        let cy = (MIXING_TRAY_SIZE / 2) as usize;
        let base = (cy * MIXING_TRAY_SIZE as usize + cx) * 10;
        let [got_c, _] = unpack_f16x2(dst_u32[base + word_idx]);
        let [got_w, _] = unpack_f16x2(dst_u32[base + 8]);
        assert!(
            (got_c - c0).abs() < 2e-2,
            "legacy upsample case {case} conc mismatch: expected {c0}, got {got_c}"
        );
        assert!(
            (got_w - w0).abs() < 2e-2,
            "legacy upsample case {case} water mismatch: expected {w0}, got {got_w}"
        );
    }
}

#[test]
fn prop_full_avpp_archive_and_tile_channel_blobs_lossless_roundtrip() {
    const CASES: usize = 120;
    let mut rng = FuzzRng::new(0xA799_0001_2026_1211);
    let tmp = TempDir::new("avpp_prop_rt");
    let file_path = tmp.join("prop_case.avpp");

    let presets = [
        CanvasSizePreset::Canvas2K,
        CanvasSizePreset::Canvas4K,
        CanvasSizePreset::CanvasA4Portrait,
        CanvasSizePreset::CanvasA4Landscape,
        CanvasSizePreset::Canvas3x2Landscape,
        CanvasSizePreset::CanvasA4Portrait300,
        CanvasSizePreset::CanvasA4Landscape300,
    ];
    let pigment_sets = [
        PigmentSetKind::Classic14,
        PigmentSetKind::LimitedTriad,
        PigmentSetKind::EarthBotanical,
    ];
    let blend_modes = [
        LayerBlendMode::Normal,
        LayerBlendMode::MultiplyGlaze,
        LayerBlendMode::ScreenLight,
    ];
    let wet_states = [
        LayerWetState::Dry,
        LayerWetState::WetActive,
        LayerWetState::WetPaused,
    ];
    let opacities = [
        CustomOpacityLevel::Transparent,
        CustomOpacityLevel::SemiOpaque,
        CustomOpacityLevel::Opaque,
    ];

    for case in 0..CASES {
        let preset = presets[case % presets.len()];
        let (width, height) = preset.dimensions();
        let (tx, ty) = engine_media::tile_grid_dims(width, height);
        let max_tiles = tx * ty;

        let support_kind = SupportKind::ALL[rng.gen_usize(SupportKind::ALL.len())];
        let pigment_set = pigment_sets[rng.gen_usize(pigment_sets.len())];

        let custom_count = rng.gen_usize(3);
        let mut custom_pigments = Vec::with_capacity(custom_count);
        for offset in 0..custom_count {
            let preview_p3 = ColorP3 {
                r: rng.gen_unit_f32(),
                g: rng.gen_unit_f32(),
                b: rng.gen_unit_f32(),
            };
            let opacity = opacities[rng.gen_usize(opacities.len())];
            let (k, s) = upsample_p3_to_pigment_ks(preview_p3, opacity);
            custom_pigments.push(CustomPigmentEntry {
                slot: 14 + offset as u32,
                name: format!("Pigmento Custom #{case}-{offset} ñáé"),
                k,
                s,
                opacity,
                preview_p3,
            });
        }

        let layer_count = 1 + rng.gen_usize(5);
        let mut layers = Vec::with_capacity(layer_count);
        let mut layer_archives = Vec::with_capacity(layer_count);
        let mut next_id = 1u64 + (rng.next_u64() % 100);

        for l_idx in 0..layer_count {
            let id = next_id;
            next_id += 1 + (rng.next_u64() % 7);
            let info = LayerInfo {
                id,
                name: format!("Capa {l_idx} · Acuarela #{case}"),
                visible: rng.gen_usize(4) != 0,
                opacity: rng.gen_unit_f32(),
                locked: rng.gen_usize(3) == 0,
                wet_state: wet_states[rng.gen_usize(wet_states.len())],
                has_graphite: rng.gen_usize(2) == 0,
                has_paint: rng.gen_usize(2) == 0,
                has_mask: rng.gen_usize(2) == 0,
                blend_mode: blend_modes[rng.gen_usize(blend_modes.len())],
            };

            let mut tiles = BTreeMap::new();
            let tile_entries = rng.gen_usize(6);
            for _ in 0..tile_entries {
                let tile_idx = rng.next_u32() % max_tiles;
                let channel = ALL_CHANNELS_FULL[rng.gen_usize(ALL_CHANNELS_FULL.len())];
                let raw_len = expected_raw_tile_bytes(channel);
                // Keep sparse patterns fast and realistic while preserving exact channel size.
                let mut raw = vec![0u8; raw_len];
                let patch_pos = rng.gen_usize(raw_len.saturating_sub(64).max(1));
                let patch_len = (1 + rng.gen_usize(64)).min(raw_len - patch_pos);
                rng.fill_random_bytes(&mut raw[patch_pos..patch_pos + patch_len]);
                tiles.insert((tile_idx, channel), lz4_flex::compress_prepend_size(&raw));
            }
            layers.push(info.clone());
            layer_archives.push(LayerTileArchive { info, tiles });
        }

        let active_layer_index = rng.gen_usize(layer_count);
        let manifest = DocumentManifest {
            schema_version: AVPP_SCHEMA_VERSION,
            app_version: "0.2.0-beta.1".to_string(),
            canvas_preset: preset,
            width,
            height,
            px_per_mm: preset.px_per_mm(),
            support_kind,
            support_warmth: rng.gen_unit_f32(),
            support_seed: rng.next_u64(),
            pigment_set,
            custom_pigments,
            active_layer_index,
            layers,
        };

        let preview_w = [1u32, 8, 17, 32][rng.gen_usize(4)];
        let preview_h = [1u32, 6, 13, 24][rng.gen_usize(4)];
        let mut preview_rgba8_p3 = vec![0u8; (preview_w * preview_h * 4) as usize];
        rng.fill_random_bytes(&mut preview_rgba8_p3);
        for px in preview_rgba8_p3.as_chunks_mut::<4>().0 {
            px[3] = 255;
        }

        let mut recipe = PigmentRecipe::single(
            PigmentId::ALL_V1[rng.gen_usize(PigmentId::ALL_V1.len())],
            rng.gen_unit_f32(),
            rng.gen_unit_f32(),
        );
        recipe.slots[14] = rng.gen_unit_f32() * 0.25;
        let tray_lz4 = if rng.gen_usize(3) == 0 {
            Vec::new()
        } else {
            let tray_sample_len = 64 + rng.gen_usize(4096);
            let tray_raw = rng.gen_payload(tray_sample_len);
            lz4_flex::compress_prepend_size(&tray_raw)
        };
        let mixing_tray = MixingTraySnapshot {
            width: MIXING_TRAY_SIZE,
            height: MIXING_TRAY_SIZE,
            pigment_set,
            active_recipe: recipe,
            tray_lz4,
        };

        let original = AvppArchiveData {
            manifest,
            preview_width: preview_w,
            preview_height: preview_h,
            preview_rgba8_p3,
            mixing_tray,
            layer_archives,
        };

        save_avpp_atomic(&file_path, &original)
            .unwrap_or_else(|e| panic!("save_avpp_atomic failed on case {case}: {e}"));

        // Verify ZIP container strictly uses STORE compression per ADR-0006.
        {
            let file = fs::File::open(&file_path).expect("open saved avpp");
            let mut zip = ZipArchive::new(file).expect("parse saved zip");
            for i in 0..zip.len() {
                let entry = zip.by_index(i).expect("zip entry");
                assert_eq!(
                    entry.compression(),
                    CompressionMethod::Stored,
                    "entry '{}' must use STORE",
                    entry.name().unwrap_or_default()
                );
            }
        }

        let loaded = load_avpp(&file_path)
            .unwrap_or_else(|e| panic!("load_avpp failed on case {case}: {e}"));
        assert_eq!(loaded.manifest, original.manifest);
        assert_eq!(loaded.preview_width, original.preview_width);
        assert_eq!(loaded.preview_height, original.preview_height);
        assert_eq!(loaded.preview_rgba8_p3, original.preview_rgba8_p3);
        assert_eq!(loaded.mixing_tray, original.mixing_tray);
        assert_eq!(loaded.layer_archives, original.layer_archives);

        // Verify every tile payload decompresses cleanly with exact channel byte length.
        for layer in &loaded.layer_archives {
            for (&(_tile_idx, ch), lz4_bytes) in &layer.tiles {
                let payload = CompressedTilePayload {
                    lz4_bytes: Some(lz4_bytes.clone()),
                };
                let raw = decompress_tile_delta_checked(ch, &payload)
                    .expect("roundtripped tile must decompress cleanly")
                    .expect("Some");
                assert_eq!(raw.len(), expected_raw_tile_bytes(ch));
            }
        }

        // Fast engine loader must agree on manifest, tray, and every layer archive.
        let engine_loaded = load_avpp_for_engine(&file_path)
            .unwrap_or_else(|e| panic!("load_avpp_for_engine failed on case {case}: {e}"));
        assert_eq!(engine_loaded.manifest, original.manifest);
        assert_eq!(engine_loaded.mixing_tray, original.mixing_tray);
        assert_eq!(engine_loaded.layer_archives, original.layer_archives);
    }
}

// =============================================================================
// PART B: High-volume deterministic mutation & adversarial fuzz corpus
// =============================================================================

#[test]
fn fuzz_corpus_tile_payload_and_avpt_channel_blob_2500_cases() {
    const PAYLOAD_MUTATIONS: usize = 2_500;
    const AVPT_MUTATIONS: usize = 2_000;
    let mut rng = FuzzRng::new(0xF022_711E_2026_1211);
    let tmp = TempDir::new("fuzz_tile_blob");
    let avpp_path = tmp.join("tile_fuzz.avpp");

    let manifest_json = minimal_valid_manifest_json();
    let preview_png = minimal_valid_preview_png();
    let tray_blob = minimal_valid_avpm_blob();

    // --- 1. Explicit malformed `CompressedTilePayload` vectors (all MUST return Err) ---
    let mut forged_oversized_cases: Vec<Vec<u8>> = vec![
        vec![],
        vec![0],
        vec![0, 1],
        vec![0, 1, 2],
        // Declared size just over MAX_SNAPSHOT_TILE_BYTES, 100 MiB, 2 GiB, u32::MAX
        ((MAX_SNAPSHOT_TILE_BYTES as u32) + 1)
            .to_le_bytes()
            .into_iter()
            .chain([0u8; 8])
            .collect(),
        (100u32 * 1024 * 1024)
            .to_le_bytes()
            .into_iter()
            .chain([0u8; 8])
            .collect(),
        (2u32 * 1024 * 1024 * 1024)
            .to_le_bytes()
            .into_iter()
            .chain([0u8; 8])
            .collect(),
        u32::MAX.to_le_bytes().into_iter().chain([0u8; 8]).collect(),
        // Valid declared length (64), empty compressed body
        64u32.to_le_bytes().to_vec(),
        // Valid declared length (1024), truncated/corrupt LZ4 token
        1024u32
            .to_le_bytes()
            .into_iter()
            .chain([0xFF, 0xFF, 0x01, 0x00])
            .collect(),
    ];
    // Valid compressed 16-byte payload with tampered size prefix claiming 1024 bytes.
    let mut tampered = lz4_flex::compress_prepend_size(&[0x42u8; 16]);
    tampered[0..4].copy_from_slice(&1024u32.to_le_bytes());
    forged_oversized_cases.push(tampered);

    for (i, bad) in forged_oversized_cases.iter().enumerate() {
        let p = CompressedTilePayload {
            lz4_bytes: Some(bad.clone()),
        };
        assert!(
            p.decompress().is_err(),
            "malformed CompressedTilePayload #{i} must return Err"
        );
        assert!(
            p.decompress_exact(expected_raw_tile_bytes(SnapshotChannel::FluidHalf))
                .is_err(),
            "malformed CompressedTilePayload #{i} must fail decompress_exact"
        );
    }

    // --- 2. 2,500 deterministic mutations of `CompressedTilePayload` ---
    let seed_valid_lz4 = lz4_flex::compress_prepend_size(&rng.gen_payload(8192));
    for i in 0..PAYLOAD_MUTATIONS {
        let mutated = rng.mutate_bytes(&seed_valid_lz4, 2048);
        let payload = CompressedTilePayload {
            lz4_bytes: Some(mutated),
        };
        if let Ok(Some(buf)) = payload.decompress() {
            assert!(
                buf.len() <= MAX_SNAPSHOT_TILE_BYTES,
                "mutation {i} exceeded MAX_SNAPSHOT_TILE_BYTES: {}",
                buf.len()
            );
        }
        let ch = ALL_CHANNELS[i % ALL_CHANNELS.len()];
        if let Ok(Some(buf)) = decompress_tile_delta_checked(ch, &payload) {
            assert_eq!(buf.len(), expected_raw_tile_bytes(ch));
        }
    }

    // --- 3. Explicit malformed `AVPT` tile-channel blobs (via `load_avpp_for_engine`, all MUST return Err) ---
    let valid_tile_lz4 = lz4_flex::compress_prepend_size(&[0u8; 8192]);
    let valid_avpt = build_avpt_blob(&[(0, &valid_tile_lz4), (7, &valid_tile_lz4)]);
    let max_tiles_2k: u32 = (2048 / 64) * (2048 / 64); // 1024

    let mut oversized_inner_lz4 = Vec::new();
    oversized_inner_lz4.extend_from_slice(&((MAX_SNAPSHOT_TILE_BYTES as u32) + 1).to_le_bytes());
    oversized_inner_lz4.extend_from_slice(&[0u8; 8]);

    let malformed_avpt_blobs: Vec<(&str, Vec<u8>)> = vec![
        ("empty", vec![]),
        ("truncated_7", b"AVPT\x01\x00\x00".to_vec()),
        ("wrong_magic", b"XXXX\x00\x00\x00\x00".to_vec()),
        (
            "count_u32_max",
            AVPP_TILE_MAGIC
                .into_iter()
                .chain(u32::MAX.to_le_bytes())
                .collect(),
        ),
        (
            "count_exceeds_grid",
            AVPP_TILE_MAGIC
                .into_iter()
                .chain((max_tiles_2k + 1).to_le_bytes())
                .collect(),
        ),
        (
            "tile_idx_out_of_bounds",
            build_avpt_blob(&[(max_tiles_2k, &valid_tile_lz4)]),
        ),
        (
            "tile_idx_u32_max",
            build_avpt_blob(&[(u32::MAX, &valid_tile_lz4)]),
        ),
        ("payload_len_lt_4", build_avpt_blob(&[(0, &[1, 2, 3])])),
        (
            "payload_len_u32_max",
            AVPP_TILE_MAGIC
                .into_iter()
                .chain(1u32.to_le_bytes())
                .chain(0u32.to_le_bytes())
                .chain(u32::MAX.to_le_bytes())
                .chain([0u8; 16])
                .collect(),
        ),
        (
            "truncated_payload",
            valid_avpt[..valid_avpt.len() - 3].to_vec(),
        ),
        (
            "inner_lz4_oversized_prefix",
            build_avpt_blob(&[(0, &oversized_inner_lz4)]),
        ),
        (
            "duplicate_tile_idx",
            build_avpt_blob(&[(3, &valid_tile_lz4), (3, &valid_tile_lz4)]),
        ),
        (
            "trailing_garbage",
            valid_avpt.iter().copied().chain([0xDE, 0xAD]).collect(),
        ),
    ];

    for (label, bad_blob) in &malformed_avpt_blobs {
        for entry_name in ["layers/1/tiles_fluid_half.lz4", "layers/1/tiles_mask.lz4"] {
            let zip_bytes = build_zip_bytes(&[
                ("manifest.json", &manifest_json),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &tray_blob),
                (entry_name, bad_blob),
            ]);
            let res = write_and_load_for_engine(&avpp_path, &zip_bytes);
            assert!(
                res.is_err(),
                "malformed AVPT blob '{label}' in '{entry_name}' must return Err, got Ok"
            );
        }
    }

    // --- 3b. Explicit invalid raw lengths for `SnapshotChannel::Mask` (expected 4,096 B) ---
    let mask_expected = expected_raw_tile_bytes(SnapshotChannel::Mask);
    assert_eq!(mask_expected, 4096);
    for invalid_len in [0usize, 4095, 4097, 8192] {
        let wrong_mask = compress_tile_delta(Some(&vec![0xCCu8; invalid_len]));
        assert!(
            decompress_tile_delta_checked(SnapshotChannel::Mask, &wrong_mask).is_err(),
            "Mask tile with raw length {invalid_len} must be rejected by decompress_tile_delta_checked"
        );
    }

    // --- 4. 2,000 deterministic mutations of `AVPT` blobs (`tiles_fluid_half.lz4` & `tiles_mask.lz4`) ---
    let valid_mask_lz4 = lz4_flex::compress_prepend_size(&[0xFFu8; 4096]);
    let valid_mask_avpt = build_avpt_blob(&[(0, &valid_mask_lz4), (19, &valid_mask_lz4)]);
    let mut err_count = 0usize;
    for i in 0..AVPT_MUTATIONS {
        let (entry_name, seed_blob) = if i % 4 == 0 {
            ("layers/1/tiles_mask.lz4", &valid_mask_avpt)
        } else {
            ("layers/1/tiles_fluid_half.lz4", &valid_avpt)
        };
        let mutated = rng.mutate_bytes(seed_blob, 512);
        let zip_bytes = build_zip_bytes(&[
            ("manifest.json", &manifest_json),
            ("preview.png", &preview_png),
            ("palette/mixing_tray.lz4", &tray_blob),
            (entry_name, &mutated),
        ]);
        match write_and_load_for_engine(&avpp_path, &zip_bytes) {
            Err(_) => err_count += 1,
            Ok(arch) => {
                // Any mutation that happened to preserve valid AVPT framing must still respect
                // tile bounds and decompress safely without panicking.
                for (&(tile_idx, ch), tile_lz4) in &arch.layer_archives[0].tiles {
                    assert!(tile_idx < max_tiles_2k, "iter {i}: out of bounds tile_idx");
                    if let Ok(Some(buf)) = decompress_tile_delta_checked(
                        ch,
                        &CompressedTilePayload {
                            lz4_bytes: Some(tile_lz4.clone()),
                        },
                    ) {
                        assert_eq!(buf.len(), expected_raw_tile_bytes(ch));
                    }
                }
            }
        }
    }
    assert!(
        err_count > (AVPT_MUTATIONS * 80) / 100,
        "expected most AVPT mutations to be rejected cleanly, got {err_count}/{AVPT_MUTATIONS}"
    );
}

#[test]
fn adversarial_mask_tile_payloads_fail_transactionally_without_corrupting_engine() {
    let tmp = TempDir::new("adversarial_mask_engine");
    let mut engine = WatercolorEngine::new_headless(EngineConfig::default())
        .expect("headless GPU init for adversarial mask test");

    let stroke_line = |eng: &mut WatercolorEngine, p0: [f32; 2], p1: [f32; 2], t0: f64| {
        let steps = 20usize;
        let samples: Vec<StrokeSample> = (0..=steps)
            .map(|i| {
                let f = i as f32 / steps as f32;
                StrokeSample {
                    x: p0[0] + (p1[0] - p0[0]) * f,
                    y: p0[1] + (p1[1] - p0[1]) * f,
                    pressure: 0.90,
                    altitude: 1.2,
                    azimuth: 0.0,
                    barrel_rotation: 0.0,
                    time_sec: t0 + i as f64 * 0.01,
                    phase: if i == 0 {
                        StrokePhase::Down
                    } else if i == steps {
                        StrokePhase::Up
                    } else {
                        StrokePhase::Move
                    },
                    pointer_kind: PointerKind::Pen,
                    buttons_mask: 1,
                }
            })
            .collect();
        eng.push_stroke_samples(&samples);
    };

    // Build a non-trivial live painting with dry paint, a second layer, and active masking fluid.
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(140.0);
    engine.set_brush_water(0.76);
    engine.set_brush_load(0.88);
    stroke_line(&mut engine, [500.0, 760.0], [1500.0, 760.0], 0.0);
    engine.dry_instantly();

    let upper = engine.add_layer("Reserva Activa");
    assert_eq!(upper, 1);
    engine.set_tool(ToolKind::MaskingFluid);
    engine.set_brush_size(140.0);
    stroke_line(&mut engine, [600.0, 1024.0], [1400.0, 1024.0], 1.0);
    engine.flush_pending_undo();

    let baseline_mask_tiles = engine.active_layer_mask_tiles();
    assert!(
        baseline_mask_tiles > 0,
        "baseline must hold live mask tiles"
    );
    let baseline_mask_cov = engine.probe_active_layer_pixel(1000, 1024).mask_coverage;
    assert!(
        baseline_mask_cov > 0.90,
        "baseline mask coverage must be high"
    );
    let baseline_canvas = engine
        .render_to_rgba8_display_p3(256, 256)
        .expect("baseline render");
    let baseline_layer_count = engine.layer_count();
    let baseline_active_layer = engine.active_layer_index();
    let baseline_l0 = engine.layer_info(0).expect("layer 0");
    let baseline_l1 = engine.layer_info(1).expect("layer 1");
    let baseline_undo_steps = engine.telemetry().undo_steps;
    assert!(baseline_undo_steps >= 2);

    let manifest_json = minimal_valid_manifest_json();
    let preview_png = minimal_valid_preview_png();
    let tray_blob = minimal_valid_avpm_blob();
    let valid_mask_tile = lz4_flex::compress_prepend_size(&[0xFFu8; 4096]);
    let max_tiles_2k: u32 = (2048 / 64) * (2048 / 64);

    // Build adversarial `layers/1/tiles_mask.lz4` payloads covering invalid sizes (4095, 4097,
    // 8192 bytes — all <= MAX_SNAPSHOT_TILE_BYTES so they must be rejected during engine restore),
    // corrupt LZ4 bodies, forged 2 GiB prefixes, bad framing, duplicate tiles, and OOB indices.
    let mask_4095 = build_avpt_blob(&[(0, &lz4_flex::compress_prepend_size(&[0xAAu8; 4095]))]);
    let mask_4097 = build_avpt_blob(&[(0, &lz4_flex::compress_prepend_size(&[0xBBu8; 4097]))]);
    let mask_8192 = build_avpt_blob(&[(0, &lz4_flex::compress_prepend_size(&[0xCCu8; 8192]))]);

    let mut corrupt_lz4_body = 4096u32.to_le_bytes().to_vec();
    corrupt_lz4_body.extend_from_slice(&[0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01]);
    let mask_corrupt_lz4 = build_avpt_blob(&[(0, &corrupt_lz4_body)]);

    let mut forged_2gib = (2u32 * 1024 * 1024 * 1024).to_le_bytes().to_vec();
    forged_2gib.extend_from_slice(&[0u8; 8]);
    let mask_2gib = build_avpt_blob(&[(0, &forged_2gib)]);

    let mask_oob_idx = build_avpt_blob(&[(max_tiles_2k, &valid_mask_tile)]);
    let mask_dup_idx = build_avpt_blob(&[(5, &valid_mask_tile), (5, &valid_mask_tile)]);
    let mask_bad_magic = b"NOPE\x01\x00\x00\x00".to_vec();

    let single_layer_cases: [(&str, Vec<u8>); 8] = [
        ("mask_raw_4095_bytes", mask_4095),
        ("mask_raw_4097_bytes", mask_4097),
        ("mask_raw_8192_bytes", mask_8192.clone()),
        ("mask_corrupt_lz4_stream", mask_corrupt_lz4),
        ("mask_forged_2gib_prefix", mask_2gib),
        ("mask_oob_tile_idx", mask_oob_idx),
        ("mask_duplicate_tile_idx", mask_dup_idx),
        ("mask_bad_avpt_magic", mask_bad_magic),
    ];

    let mut archives_to_test: Vec<(&str, Vec<u8>)> = single_layer_cases
        .into_iter()
        .map(|(label, blob)| {
            let zip = build_zip_bytes(&[
                ("manifest.json", &manifest_json),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &tray_blob),
                ("layers/1/tiles_mask.lz4", &blob),
            ]);
            (label, zip)
        })
        .collect();

    // Multi-layer late failure: valid Layer 1 mask tile + invalid 8192-byte Layer 2 mask tile
    // on a different canvas preset (A4 300 ppi) to verify full transactional rollback.
    let two_layer_manifest = DocumentManifest {
        schema_version: AVPP_SCHEMA_VERSION,
        app_version: "0.2.0-beta.1".to_string(),
        canvas_preset: CanvasSizePreset::CanvasA4Portrait300,
        width: 2496,
        height: 3520,
        px_per_mm: CanvasSizePreset::CanvasA4Portrait300.px_per_mm(),
        support_kind: SupportKind::RoughCotton,
        support_warmth: 0.72,
        support_seed: 0x1234_5678,
        pigment_set: PigmentSetKind::EarthBotanical,
        custom_pigments: Vec::new(),
        active_layer_index: 1,
        layers: vec![
            LayerInfo {
                id: 10,
                name: "Valid Mask Layer 1".to_string(),
                visible: true,
                opacity: 1.0,
                locked: false,
                wet_state: LayerWetState::Dry,
                has_graphite: false,
                has_paint: false,
                has_mask: false,
                blend_mode: LayerBlendMode::Normal,
            },
            LayerInfo {
                id: 20,
                name: "Corrupt Mask Layer 2".to_string(),
                visible: true,
                opacity: 1.0,
                locked: false,
                wet_state: LayerWetState::Dry,
                has_graphite: false,
                has_paint: false,
                has_mask: false,
                blend_mode: LayerBlendMode::Normal,
            },
        ],
    };
    let two_layer_manifest_json =
        serde_json::to_vec(&two_layer_manifest).expect("serialize 2-layer manifest");
    let valid_layer1_mask_blob = build_avpt_blob(&[(0, &valid_mask_tile)]);
    archives_to_test.push((
        "mask_multilayer_layer2_8192_bytes",
        build_zip_bytes(&[
            ("manifest.json", &two_layer_manifest_json),
            ("preview.png", &preview_png),
            ("palette/mixing_tray.lz4", &tray_blob),
            ("layers/10/tiles_mask.lz4", &valid_layer1_mask_blob),
            ("layers/20/tiles_mask.lz4", &mask_8192),
        ]),
    ));

    for (label, zip_bytes) in &archives_to_test {
        let bad_path = tmp.join(&format!("{label}.avpp"));
        fs::write(&bad_path, zip_bytes).expect("write adversarial mask .avpp");

        let res = engine.load_avpp(&bad_path);
        assert!(
            res.is_err(),
            "adversarial mask archive '{label}' must fail engine.load_avpp cleanly"
        );

        // Live document must remain completely intact and renderable bit-for-bit.
        engine
            .tick_and_render(1.0 / 60.0)
            .unwrap_or_else(|e| panic!("{label}: tick_and_render failed after rejected load: {e}"));
        assert_eq!(
            engine.layer_count(),
            baseline_layer_count,
            "{label}: layer count mutated"
        );
        assert_eq!(
            engine.active_layer_index(),
            baseline_active_layer,
            "{label}: active layer mutated"
        );
        assert_eq!(
            engine.layer_info(0).expect("l0").name,
            baseline_l0.name,
            "{label}: layer 0 mutated"
        );
        assert_eq!(
            engine.layer_info(1).expect("l1").name,
            baseline_l1.name,
            "{label}: layer 1 mutated"
        );
        assert_eq!(
            engine.active_layer_mask_tiles(),
            baseline_mask_tiles,
            "{label}: live mask tile count mutated"
        );
        assert!(
            (engine.probe_active_layer_pixel(1000, 1024).mask_coverage - baseline_mask_cov).abs()
                < 1e-4,
            "{label}: live mask coverage mutated"
        );
        assert_eq!(
            engine.telemetry().undo_steps,
            baseline_undo_steps,
            "{label}: undo history lost"
        );
        let canvas_now = engine
            .render_to_rgba8_display_p3(256, 256)
            .expect("render after rejected mask archive");
        assert_eq!(
            canvas_now, baseline_canvas,
            "{label}: rendered pixels mutated"
        );
    }

    assert!(
        engine.undo(),
        "live undo stack must remain intact after rejected adversarial mask loads"
    );
}

#[test]
fn fuzz_corpus_mixing_tray_lz4_and_avpm_blob_2500_cases() {
    const TRAY_LZ4_MUTATIONS: usize = 2_500;
    const AVPM_MUTATIONS: usize = 600;
    let mut rng = FuzzRng::new(0xF022_74A7_2026_1211);
    let tmp = TempDir::new("fuzz_tray_blob");
    let avpp_path = tmp.join("tray_fuzz.avpp");

    // --- 1. Explicit malformed `CeramicMixingTray::decode_lz4_snapshot` inputs (ALL must Err) ---
    let bad_prefixes: [u32; 11] = [
        0,
        1,
        512,
        65536,
        (LEGACY_TRAY_BUFFER_BYTES as u32) - 1,
        (LEGACY_TRAY_BUFFER_BYTES as u32) + 1,
        (TRAY_BUFFER_BYTES as u32) - 1,
        (TRAY_BUFFER_BYTES as u32) + 1,
        256 * 1024 * 1024,
        2u32 * 1024 * 1024 * 1024,
        u32::MAX,
    ];
    for truncated in [&[0u8][..], &[0, 1][..], &[0, 1, 2][..]] {
        assert!(CeramicMixingTray::decode_lz4_snapshot(truncated).is_err());
    }
    for &prefix in &bad_prefixes {
        let mut forged = prefix.to_le_bytes().to_vec();
        forged.extend_from_slice(&[0u8; 16]);
        assert!(
            CeramicMixingTray::decode_lz4_snapshot(&forged).is_err(),
            "tray prefix {prefix} must be rejected without allocating"
        );
    }
    // Valid declared prefix (TRAY_BUFFER_BYTES or LEGACY_TRAY_BUFFER_BYTES) with short/corrupt LZ4 body.
    for valid_prefix in [TRAY_BUFFER_BYTES as u32, LEGACY_TRAY_BUFFER_BYTES as u32] {
        // Truncated body
        assert!(CeramicMixingTray::decode_lz4_snapshot(&valid_prefix.to_le_bytes()).is_err());
        // Valid small LZ4 block whose actual uncompressed size < declared size
        let tiny_block = lz4_flex::block::compress(&[0u8; 64]);
        let mut mismatch = valid_prefix.to_le_bytes().to_vec();
        mismatch.extend_from_slice(&tiny_block);
        assert!(CeramicMixingTray::decode_lz4_snapshot(&mismatch).is_err());
        // Corrupt LZ4 block
        let mut corrupt = valid_prefix.to_le_bytes().to_vec();
        corrupt.extend_from_slice(&[0xFF, 0xFF, 0xFF, 0x01, 0x00, 0xAA]);
        assert!(CeramicMixingTray::decode_lz4_snapshot(&corrupt).is_err());
    }

    // --- 2. 2,500 deterministic mutations targeting `CeramicMixingTray::decode_lz4_snapshot` ---
    let mut seed_native_prefix = (TRAY_BUFFER_BYTES as u32).to_le_bytes().to_vec();
    seed_native_prefix.extend_from_slice(&[0x1F, 0x00, 0x01, 0x00, 0xFF, 0x50, 0x00, 0x00]);
    let mut seed_legacy_prefix = (LEGACY_TRAY_BUFFER_BYTES as u32).to_le_bytes().to_vec();
    seed_legacy_prefix.extend_from_slice(&[0x1F, 0x00, 0x01, 0x00, 0xFF, 0x50, 0x00, 0x00]);

    for i in 0..TRAY_LZ4_MUTATIONS {
        let mutated = match i % 3 {
            0 => rng.mutate_bytes(&seed_native_prefix, 1024),
            1 => rng.mutate_bytes(&seed_legacy_prefix, 1024),
            _ => {
                let len = 1 + rng.gen_usize(1024);
                let mut r = vec![0u8; len];
                rng.fill_random_bytes(&mut r);
                r
            }
        };
        if mutated.is_empty() {
            assert_eq!(
                CeramicMixingTray::decode_lz4_snapshot(&mutated).unwrap(),
                None
            );
        } else {
            assert!(
                CeramicMixingTray::decode_lz4_snapshot(&mutated).is_err(),
                "random/malformed tray lz4 mutation #{i} unexpectedly decoded"
            );
        }
    }

    // --- 3. Explicit malformed `AVPM` tray container blobs (via `load_avpp_for_engine`) ---
    let manifest_json = minimal_valid_manifest_json();
    let preview_png = minimal_valid_preview_png();
    let valid_avpm = minimal_valid_avpm_blob();

    let mut avpm_bad_ver = valid_avpm.clone();
    avpm_bad_ver[4..8].copy_from_slice(&99u32.to_le_bytes());

    let mut avpm_huge_hdr = valid_avpm.clone();
    avpm_huge_hdr[8..12].copy_from_slice(&u32::MAX.to_le_bytes());

    let mut avpm_huge_payload = valid_avpm.clone();
    avpm_huge_payload[12..16].copy_from_slice(&u32::MAX.to_le_bytes());

    let zero_dim_hdr = serde_json::to_vec(&serde_json::json!({
        "width": 0,
        "height": 672,
        "pigment_set": PigmentSetKind::Classic14,
        "active_recipe": PigmentRecipe::default()
    }))
    .unwrap();
    let mut avpm_zero_dim = Vec::new();
    avpm_zero_dim.extend_from_slice(&AVPP_TRAY_MAGIC);
    avpm_zero_dim.extend_from_slice(&1u32.to_le_bytes());
    avpm_zero_dim.extend_from_slice(&(zero_dim_hdr.len() as u32).to_le_bytes());
    avpm_zero_dim.extend_from_slice(&0u32.to_le_bytes());
    avpm_zero_dim.extend_from_slice(&zero_dim_hdr);

    let mut avpm_bad_utf8 = Vec::new();
    let bad_json = b"{\"width\":\xFF\xFE}";
    avpm_bad_utf8.extend_from_slice(&AVPP_TRAY_MAGIC);
    avpm_bad_utf8.extend_from_slice(&1u32.to_le_bytes());
    avpm_bad_utf8.extend_from_slice(&(bad_json.len() as u32).to_le_bytes());
    avpm_bad_utf8.extend_from_slice(&0u32.to_le_bytes());
    avpm_bad_utf8.extend_from_slice(bad_json);

    let mut avpm_oversized_inner = valid_avpm.clone();
    avpm_oversized_inner[12..16].copy_from_slice(&8u32.to_le_bytes());
    avpm_oversized_inner.extend_from_slice(&((TRAY_BUFFER_BYTES as u32) + 1).to_le_bytes());
    avpm_oversized_inner.extend_from_slice(&[0u8; 4]);

    let malformed_avpm_cases: Vec<(&str, Vec<u8>)> = vec![
        ("empty", vec![]),
        ("truncated_15", valid_avpm[..15].to_vec()),
        (
            "wrong_magic",
            b"AVPT\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00".to_vec(),
        ),
        ("bad_version", avpm_bad_ver),
        ("huge_header_len", avpm_huge_hdr),
        ("huge_payload_len", avpm_huge_payload),
        ("zero_dim_header", avpm_zero_dim),
        ("invalid_utf8_json", avpm_bad_utf8),
        ("oversized_inner_lz4", avpm_oversized_inner),
        (
            "trailing_byte",
            valid_avpm.iter().copied().chain([0x00]).collect(),
        ),
    ];
    for (label, bad_tray) in &malformed_avpm_cases {
        let zip_bytes = build_zip_bytes(&[
            ("manifest.json", &manifest_json),
            ("preview.png", &preview_png),
            ("palette/mixing_tray.lz4", bad_tray),
        ]);
        assert!(
            write_and_load_for_engine(&avpp_path, &zip_bytes).is_err(),
            "malformed AVPM '{label}' must return Err"
        );
    }

    // --- 4. 600 deterministic mutations of `AVPM` tray container ---
    for _ in 0..AVPM_MUTATIONS {
        let mutated = rng.mutate_bytes(&valid_avpm, 512);
        let zip_bytes = build_zip_bytes(&[
            ("manifest.json", &manifest_json),
            ("preview.png", &preview_png),
            ("palette/mixing_tray.lz4", &mutated),
        ]);
        if let Ok(arch) = write_and_load_for_engine(&avpp_path, &zip_bytes) {
            let _ = CeramicMixingTray::decode_lz4_snapshot(&arch.mixing_tray.tray_lz4);
        }
    }
}

#[test]
fn fuzz_corpus_load_avpp_untrusted_archives_2500_cases() {
    const ARCHIVE_MUTATIONS: usize = 2_200;
    let mut rng = FuzzRng::new(0xF022_A799_2026_1211);
    let tmp = TempDir::new("fuzz_load_avpp");
    let avpp_path = tmp.join("untrusted.avpp");

    let manifest_json = minimal_valid_manifest_json();
    let preview_png = minimal_valid_preview_png();
    let tray_blob = minimal_valid_avpm_blob();
    let valid_tile_lz4 = lz4_flex::compress_prepend_size(&[0u8; 8192]);
    let valid_avpt = build_avpt_blob(&[(0, &valid_tile_lz4)]);

    let valid_archive_bytes = build_zip_bytes(&[
        ("manifest.json", &manifest_json),
        ("preview.png", &preview_png),
        ("palette/mixing_tray.lz4", &tray_blob),
        ("layers/1/tiles_fluid_half.lz4", &valid_avpt),
    ]);

    let strict_budgets = ArchiveBudgets {
        max_layers: MAX_LAYERS,
        max_entries: 64,
        max_json_entry_bytes: 1024 * 1024,
        max_entry_bytes: 4 * 1024 * 1024,
        max_total_bytes: 8 * 1024 * 1024,
    };

    // Baseline sanity check: valid archive loads cleanly.
    assert!(write_and_load_full(&avpp_path, &valid_archive_bytes, strict_budgets).is_ok());

    // --- 1. Explicit adversarial `.avpp` attack corpus (ALL must return Err cleanly) ---
    let png_ihdr_bomb = build_png_ihdr_bomb(65_536, 65_536);

    let invalid_utf8_manifest = b"{\"schema_version\":1,\"app_version\":\"\xFF\xFE\xFD\"}";
    let truncated_json_manifest = b"{\"schema_version\":1,\"layers\":[";

    let mut bad_schema_zero: DocumentManifest = serde_json::from_slice(&manifest_json).unwrap();
    bad_schema_zero.schema_version = 0;

    let mut bad_schema_future: DocumentManifest = serde_json::from_slice(&manifest_json).unwrap();
    bad_schema_future.schema_version = AVPP_SCHEMA_VERSION + 1;

    let mut bad_dims_mismatch: DocumentManifest = serde_json::from_slice(&manifest_json).unwrap();
    bad_dims_mismatch.width = 4096;

    let mut bad_empty_layers: DocumentManifest = serde_json::from_slice(&manifest_json).unwrap();
    bad_empty_layers.layers.clear();

    let mut bad_too_many_layers: DocumentManifest = serde_json::from_slice(&manifest_json).unwrap();
    for id in 2..=(MAX_LAYERS as u64 + 2) {
        let mut l = bad_too_many_layers.layers[0].clone();
        l.id = id;
        bad_too_many_layers.layers.push(l);
    }

    let mut bad_dup_layer_id: DocumentManifest = serde_json::from_slice(&manifest_json).unwrap();
    let dup = bad_dup_layer_id.layers[0].clone();
    bad_dup_layer_id.layers.push(dup);

    let mut bad_active_oob: DocumentManifest = serde_json::from_slice(&manifest_json).unwrap();
    bad_active_oob.active_layer_index = 99;

    let mut bad_custom_slot: DocumentManifest = serde_json::from_slice(&manifest_json).unwrap();
    let (k, s) = upsample_p3_to_pigment_ks(
        ColorP3 {
            r: 0.5,
            g: 0.2,
            b: 0.8,
        },
        CustomOpacityLevel::Transparent,
    );
    bad_custom_slot.custom_pigments.push(CustomPigmentEntry {
        slot: 3, // invalid! must be 14 or 15
        name: "BadSlot".to_string(),
        k,
        s,
        opacity: CustomOpacityLevel::Transparent,
        preview_p3: ColorP3::default(),
    });

    let adversarial_archives: Vec<(&str, Vec<u8>)> = vec![
        ("empty_file", vec![]),
        ("not_a_zip", b"not a zip archive at all".to_vec()),
        (
            "truncated_zip",
            valid_archive_bytes[..valid_archive_bytes.len() / 2].to_vec(),
        ),
        // Compression bomb / non-STORE compression method & spoofed huge uncompressed size (ADR-0006)
        (
            "deflated_manifest_zip_bomb_surface",
            patch_zip_entry_headers(valid_archive_bytes.clone(), 0, Some(8), None),
        ),
        (
            "deflated_tile_zip_bomb_surface",
            patch_zip_entry_headers(valid_archive_bytes.clone(), 3, Some(8), None),
        ),
        (
            "spoofed_4gib_zip_bomb_header",
            patch_zip_entry_headers(valid_archive_bytes.clone(), 3, None, Some(u32::MAX)),
        ),
        // Path traversal & malformed layer paths
        (
            "path_traversal_manifest",
            build_zip_bytes(&[
                ("../manifest.json", &manifest_json),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &tray_blob),
            ]),
        ),
        (
            "path_traversal_layers_dotdot",
            build_zip_bytes(&[
                ("manifest.json", &manifest_json),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &tray_blob),
                ("layers/../etc/passwd", &valid_avpt),
            ]),
        ),
        (
            "path_traversal_nested_layer",
            build_zip_bytes(&[
                ("manifest.json", &manifest_json),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &tray_blob),
                ("layers/1/../../tiles_dry_rt.lz4", &valid_avpt),
            ]),
        ),
        (
            "unknown_layer_id_entry",
            build_zip_bytes(&[
                ("manifest.json", &manifest_json),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &tray_blob),
                ("layers/999/tiles_fluid_half.lz4", &valid_avpt),
            ]),
        ),
        (
            "invalid_channel_slug",
            build_zip_bytes(&[
                ("manifest.json", &manifest_json),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &tray_blob),
                ("layers/1/tiles_wet_bank_9.lz4", &valid_avpt),
            ]),
        ),
        // Invalid UTF-8 & invalid JSON manifests
        (
            "invalid_utf8_manifest",
            build_zip_bytes(&[
                ("manifest.json", invalid_utf8_manifest),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &tray_blob),
            ]),
        ),
        (
            "truncated_json_manifest",
            build_zip_bytes(&[
                ("manifest.json", truncated_json_manifest),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &tray_blob),
            ]),
        ),
        // Schema & manifest constraint violations
        (
            "schema_version_0",
            build_zip_bytes(&[
                (
                    "manifest.json",
                    &serde_json::to_vec(&bad_schema_zero).unwrap(),
                ),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &tray_blob),
            ]),
        ),
        (
            "schema_version_future",
            build_zip_bytes(&[
                (
                    "manifest.json",
                    &serde_json::to_vec(&bad_schema_future).unwrap(),
                ),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &tray_blob),
            ]),
        ),
        (
            "dimensions_preset_mismatch",
            build_zip_bytes(&[
                (
                    "manifest.json",
                    &serde_json::to_vec(&bad_dims_mismatch).unwrap(),
                ),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &tray_blob),
            ]),
        ),
        (
            "empty_layers",
            build_zip_bytes(&[
                (
                    "manifest.json",
                    &serde_json::to_vec(&bad_empty_layers).unwrap(),
                ),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &tray_blob),
            ]),
        ),
        (
            "too_many_layers",
            build_zip_bytes(&[
                (
                    "manifest.json",
                    &serde_json::to_vec(&bad_too_many_layers).unwrap(),
                ),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &tray_blob),
            ]),
        ),
        (
            "duplicate_layer_id",
            build_zip_bytes(&[
                (
                    "manifest.json",
                    &serde_json::to_vec(&bad_dup_layer_id).unwrap(),
                ),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &tray_blob),
            ]),
        ),
        (
            "active_layer_oob",
            build_zip_bytes(&[
                (
                    "manifest.json",
                    &serde_json::to_vec(&bad_active_oob).unwrap(),
                ),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &tray_blob),
            ]),
        ),
        (
            "invalid_custom_pigment_slot",
            build_zip_bytes(&[
                (
                    "manifest.json",
                    &serde_json::to_vec(&bad_custom_slot).unwrap(),
                ),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &tray_blob),
            ]),
        ),
        // Missing required entries & corrupt/bomb preview.png
        (
            "missing_preview",
            build_zip_bytes(&[
                ("manifest.json", &manifest_json),
                ("palette/mixing_tray.lz4", &tray_blob),
            ]),
        ),
        (
            "missing_mixing_tray",
            build_zip_bytes(&[
                ("manifest.json", &manifest_json),
                ("preview.png", &preview_png),
            ]),
        ),
        (
            "bad_preview_signature",
            build_zip_bytes(&[
                ("manifest.json", &manifest_json),
                ("preview.png", b"NOT_A_PNG_DATA"),
                ("palette/mixing_tray.lz4", &tray_blob),
            ]),
        ),
        (
            "png_ihdr_dimension_bomb",
            build_zip_bytes(&[
                ("manifest.json", &manifest_json),
                ("preview.png", &png_ihdr_bomb),
                ("palette/mixing_tray.lz4", &tray_blob),
            ]),
        ),
    ];

    for (label, bytes) in &adversarial_archives {
        assert!(
            write_and_load_full(&avpp_path, bytes, strict_budgets).is_err(),
            "adversarial .avpp '{label}' must fail load_avpp_with_budgets cleanly"
        );
        if *label != "png_ihdr_dimension_bomb" {
            // Note: `load_avpp_for_engine` intentionally skips decoding preview.png pixels and
            // checks only the 8-byte PNG signature; every other structural/manifest/ZIP attack
            // must also fail `load_avpp_for_engine`.
            assert!(
                write_and_load_for_engine(&avpp_path, bytes).is_err(),
                "adversarial .avpp '{label}' must fail load_avpp_for_engine cleanly"
            );
        }
    }

    // --- 2. Tight archive budget enforcement (entry-count & total-byte DoS limits) ---
    let tight_entries = ArchiveBudgets {
        max_entries: 2,
        ..strict_budgets
    };
    assert!(write_and_load_full(&avpp_path, &valid_archive_bytes, tight_entries).is_err());

    let tight_total = ArchiveBudgets {
        max_total_bytes: 128,
        ..strict_budgets
    };
    assert!(write_and_load_full(&avpp_path, &valid_archive_bytes, tight_total).is_err());

    let tight_json = ArchiveBudgets {
        max_json_entry_bytes: 32,
        ..strict_budgets
    };
    assert!(write_and_load_full(&avpp_path, &valid_archive_bytes, tight_json).is_err());

    // --- 3. 2,200 deterministic mutations of raw `.avpp` archive bytes ---
    let mut rejected = 0usize;
    for i in 0..ARCHIVE_MUTATIONS {
        let mutated = if i % 4 == 0 {
            let len = rng.gen_usize(2048);
            let mut r = vec![0u8; len];
            rng.fill_random_bytes(&mut r);
            r
        } else {
            rng.mutate_bytes(&valid_archive_bytes, 2048)
        };
        let res_full = write_and_load_full(&avpp_path, &mutated, strict_budgets);
        let res_eng = load_avpp_for_engine(&avpp_path);
        if res_full.is_err() {
            rejected += 1;
        }
        // Any mutation that happened to leave valid ZIP/JSON framing intact (e.g., flipping a
        // character inside a layer name) must still produce sane, bounded metadata and safe tiles.
        if let Ok(arch) = res_full {
            assert!(!arch.manifest.layers.is_empty());
            assert!(arch.manifest.layers.len() <= MAX_LAYERS);
            assert!(arch.manifest.active_layer_index < arch.manifest.layers.len());
            let _ = CeramicMixingTray::decode_lz4_snapshot(&arch.mixing_tray.tray_lz4);
        }
        if let Ok(arch) = res_eng {
            assert!(!arch.manifest.layers.is_empty());
        }
    }
    assert!(
        rejected > (ARCHIVE_MUTATIONS * 85) / 100,
        "expected vast majority of archive mutations to fail cleanly, got {rejected}/{ARCHIVE_MUTATIONS}"
    );
}
