//! Frozen pure-data tile snapshots, CoW undo deltas, and `.avpp` archive structures
//! shared between `engine-gpu/src/history.rs`, `engine-gpu/src/document.rs`, and `engine-gpu/src/lib.rs`
//! (ADR-0006 & Issue #12).

use std::cell::RefCell;
use std::collections::BTreeMap;
use std::sync::{Arc, OnceLock};

use engine_core::{
    CanvasSizePreset, CustomPigmentEntry, LayerInfo, PigmentRecipe, PigmentSetKind, SupportKind,
};
use serde::{Deserialize, Serialize};

#[inline]
fn is_all_zero(bytes: &[u8]) -> bool {
    let (chunks, rem) = bytes.as_chunks::<16>();
    for c in chunks {
        if u128::from_ne_bytes(*c) != 0 {
            return false;
        }
    }
    rem.iter().all(|&b| b == 0)
}

/// Compress `raw` with 4-byte LE uncompressed length prefix using a thread-local reusable
/// `lz4_flex::block::CompressTable` and output scratch buffer — avoids per-tile 16 KiB
/// hash-table allocation/zeroing and oversized output buffer realloc/shrink!
pub(crate) fn compress_prepend_size_fast(raw: &[u8]) -> Vec<u8> {
    thread_local! {
        // Box `CompressTable` so thread-local storage itself stays pointer-aligned (avoids macOS
        // arm64 TLS over-alignment traps for wide/SIMD-aligned stack structs while allocating once
        // per worker thread).
        static SCRATCH: RefCell<(Box<lz4_flex::block::CompressTable>, Vec<u8>)> = RefCell::new((
            Box::new(lz4_flex::block::CompressTable::large()),
            Vec::with_capacity(4 + lz4_flex::block::get_maximum_output_size(MAX_SNAPSHOT_TILE_BYTES)),
        ));
    }
    SCRATCH.with(|cell| {
        let mut guard = cell.borrow_mut();
        let (table, buf) = &mut *guard;
        let max_comp = lz4_flex::block::get_maximum_output_size(raw.len());
        let needed = 4 + max_comp;
        if buf.len() < needed {
            buf.resize(needed, 0);
        }
        buf[..4].copy_from_slice(&(raw.len() as u32).to_le_bytes());
        if let Ok(written) =
            lz4_flex::block::compress_into_with_table(raw, &mut buf[4..needed], table.as_mut())
        {
            buf[..4 + written].to_vec()
        } else {
            lz4_flex::block::compress_prepend_size(raw)
        }
    })
}

/// Channel identifier for sparse `64x64` tile payloads stored in CoW undo deltas and `.avpp` files.
#[derive(Copy, Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub enum SnapshotChannel {
    /// `64x64` stratified dry `(R, T)` 8 bands packed `f16` (131,072 bytes raw per tile).
    DryRt,
    /// `64x64` liftable settled pigment bank `0..4` (`RGBA16F`, 32,768 bytes raw per tile).
    SettledBank(u8),
    /// `64x64` insoluble dry graphite `RG16F` (16,384 bytes raw per tile).
    Graphite,
    /// `32x32` half-res fluid velocity/pressure `RGBA16F` (8,192 bytes raw per tile).
    FluidHalf,
    /// `64x64` full-res wet mask + evap edge (`RG16F`, 16,384 bytes raw per tile).
    FluidFull,
    /// `64x64` active wet pigment bank `0..4` (`RGBA16F`, 32,768 bytes raw per tile).
    WetBank(u8),
    /// `64x64` masking-fluid reserve coverage `R8` (4,096 bytes raw per tile, ADR-0009).
    /// Appended last so the `bincode`/`serde` discriminants of older channels never shift.
    Mask,
    /// `64x64` full-precision free/capillary water `2 x f32` (32,768 bytes raw per tile, lockstep with `FluidFull`).
    /// Appended last so older `bincode`/`serde` discriminants never shift.
    FluidWaterF32,
}

/// Key identifying one specific sparse tile and channel inside one layer.
#[derive(Copy, Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct TileChannelKey {
    pub layer_id: u64,
    pub tile_idx: u32,
    pub channel: SnapshotChannel,
}

/// Maximum uncompressed byte size allowed for any sparse tile snapshot payload
/// (`DryRt` 64×64 × 16 `f16` lanes = 131,072 bytes).
pub const MAX_SNAPSHOT_TILE_BYTES: usize = 64 * 64 * 16 * 2;

/// LZ4-compressed raw byte payload for one sparse `64x64` tile (None = tile unallocated/empty).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct CompressedTilePayload {
    pub lz4_bytes: Option<Vec<u8>>,
}

impl CompressedTilePayload {
    pub fn empty() -> Self {
        Self { lz4_bytes: None }
    }

    /// Singleton shared empty tile payload (`Arc::clone` = zero heap allocation).
    pub fn empty_arc() -> Arc<Self> {
        static EMPTY: OnceLock<Arc<CompressedTilePayload>> = OnceLock::new();
        Arc::clone(EMPTY.get_or_init(|| Arc::new(Self::empty())))
    }

    pub fn from_raw(raw: &[u8]) -> Self {
        Self {
            lz4_bytes: Some(compress_prepend_size_fast(raw)),
        }
    }

    /// Zero-alloc cached singleton for standard all-zero tile sizes (4K/8K/16K/32K/131K),
    /// skipping both LZ4 compression and heap allocation on empty/clear tiles.
    pub fn from_raw_arc(raw: &[u8]) -> Arc<Self> {
        static Z_4K: OnceLock<Arc<CompressedTilePayload>> = OnceLock::new();
        static Z_8K: OnceLock<Arc<CompressedTilePayload>> = OnceLock::new();
        static Z_16K: OnceLock<Arc<CompressedTilePayload>> = OnceLock::new();
        static Z_32K: OnceLock<Arc<CompressedTilePayload>> = OnceLock::new();
        static Z_128K: OnceLock<Arc<CompressedTilePayload>> = OnceLock::new();
        let slot = match raw.len() {
            4_096 => Some(&Z_4K),
            8_192 => Some(&Z_8K),
            16_384 => Some(&Z_16K),
            32_768 => Some(&Z_32K),
            131_072 => Some(&Z_128K),
            _ => None,
        };
        if let Some(cell) = slot {
            if is_all_zero(raw) {
                return Arc::clone(cell.get_or_init(|| Arc::new(Self::from_raw(raw))));
            }
        }
        Arc::new(Self::from_raw(raw))
    }

    /// Validate and decompress into caller-supplied `scratch` (must have `scratch.len() >= expected_bytes`),
    /// returning `Ok(true)` if non-empty and valid, `Ok(false)` if empty, or `Err` on corruption/size mismatch.
    /// Zero per-tile heap allocation — used for transactional streaming undo Phase 1 verification.
    pub fn validate_exact_into_scratch(
        &self,
        expected_bytes: usize,
        scratch: &mut [u8],
    ) -> Result<bool, String> {
        let Some(bytes) = self.lz4_bytes.as_deref() else {
            return Ok(false);
        };
        if bytes.len() < 4 {
            return Err(format!(
                "lz4 decompress failed: truncated size prefix ({} bytes < 4)",
                bytes.len()
            ));
        }
        let declared_len = u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]) as usize;
        if declared_len != expected_bytes {
            return Err(format!(
                "lz4 decompress rejected: declared uncompressed size {declared_len} != expected {expected_bytes}"
            ));
        }
        if scratch.len() < expected_bytes {
            return Err(format!(
                "lz4 scratch too small: {} < {expected_bytes}",
                scratch.len()
            ));
        }
        let written = lz4_flex::block::decompress_into(&bytes[4..], &mut scratch[..expected_bytes])
            .map_err(|e| format!("lz4 decompress failed: {e}"))?;
        if written != expected_bytes {
            return Err(format!(
                "lz4 decompress size mismatch: expected {expected_bytes} bytes, decompressed {written}"
            ));
        }
        Ok(true)
    }

    /// Decompress the tile payload after validating its 4-byte little-endian uncompressed size
    /// prefix against `MAX_SNAPSHOT_TILE_BYTES` BEFORE allocating the destination buffer.
    pub fn decompress(&self) -> Result<Option<Vec<u8>>, String> {
        self.decompress_with_max_len(MAX_SNAPSHOT_TILE_BYTES)
    }

    /// Decompress the tile payload enforcing `declared_uncompressed_len <= max_bytes`
    /// BEFORE allocating the output buffer (prevents attacker-controlled OOM allocations).
    pub fn decompress_with_max_len(&self, max_bytes: usize) -> Result<Option<Vec<u8>>, String> {
        let Some(bytes) = self.lz4_bytes.as_deref() else {
            return Ok(None);
        };
        if bytes.len() < 4 {
            return Err(format!(
                "lz4 decompress failed: truncated size prefix ({} bytes < 4)",
                bytes.len()
            ));
        }
        let declared_len = u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]) as usize;
        if declared_len > max_bytes {
            return Err(format!(
                "lz4 decompress rejected: declared uncompressed size {declared_len} exceeds limit {max_bytes}"
            ));
        }
        let mut raw = vec![0u8; declared_len];
        let written = lz4_flex::block::decompress_into(&bytes[4..], &mut raw)
            .map_err(|e| format!("lz4 decompress failed: {e}"))?;
        if written != declared_len {
            return Err(format!(
                "lz4 decompress size mismatch: declared {declared_len} bytes, decompressed {written}"
            ));
        }
        Ok(Some(raw))
    }

    /// Decompress the tile payload requiring its declared and actual uncompressed length to equal
    /// `expected_bytes` exactly BEFORE allocating.
    pub fn decompress_exact(&self, expected_bytes: usize) -> Result<Option<Vec<u8>>, String> {
        let Some(bytes) = self.lz4_bytes.as_deref() else {
            return Ok(None);
        };
        if bytes.len() < 4 {
            return Err(format!(
                "lz4 decompress failed: truncated size prefix ({} bytes < 4)",
                bytes.len()
            ));
        }
        let declared_len = u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]) as usize;
        if declared_len != expected_bytes {
            return Err(format!(
                "lz4 decompress rejected: declared uncompressed size {declared_len} != expected {expected_bytes}"
            ));
        }
        let mut raw = vec![0u8; declared_len];
        let written = lz4_flex::block::decompress_into(&bytes[4..], &mut raw)
            .map_err(|e| format!("lz4 decompress failed: {e}"))?;
        if written != expected_bytes {
            return Err(format!(
                "lz4 decompress size mismatch: expected {expected_bytes} bytes, decompressed {written}"
            ));
        }
        Ok(Some(raw))
    }

    pub fn memory_bytes(&self) -> usize {
        self.lz4_bytes.as_ref().map_or(0, Vec::len)
    }
}

/// Persisted state of the sculpted porcelain mixing tray (native `672x672`, legacy `512x512`) + active recipe.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct MixingTraySnapshot {
    pub width: u32,
    pub height: u32,
    pub pigment_set: PigmentSetKind,
    pub active_recipe: PigmentRecipe,
    /// LZ4-compressed raw 16-slot + water ceramic buffer bytes.
    pub tray_lz4: Vec<u8>,
}

/// Complete sparse tile payload for a single layer (for `.avpp` persistence & full structural undo).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct LayerTileArchive {
    pub info: LayerInfo,
    /// Map `(tile_idx, channel)` -> LZ4-compressed tile bytes (only non-empty tiles stored!).
    pub tiles: BTreeMap<(u32, SnapshotChannel), Vec<u8>>,
}

/// Top-level `manifest.json` embedded inside a single-file `.avpp` ZIP `STORE` document (ADR-0006).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct DocumentManifest {
    pub schema_version: u32,
    pub app_version: String,
    pub canvas_preset: CanvasSizePreset,
    pub width: u32,
    pub height: u32,
    pub px_per_mm: f32,
    pub support_kind: SupportKind,
    pub support_warmth: f32,
    pub support_seed: u64,
    pub pigment_set: PigmentSetKind,
    pub custom_pigments: Vec<CustomPigmentEntry>,
    pub active_layer_index: usize,
    pub layers: Vec<LayerInfo>,
}

/// Complete in-memory representation transferred between `WatercolorEngine` and `.avpp` I/O.
#[derive(Clone, Debug)]
pub struct AvppArchiveData {
    pub manifest: DocumentManifest,
    /// Display P3 RGBA8 preview image (`preview_width x preview_height x 4`) for `preview.png`.
    pub preview_width: u32,
    pub preview_height: u32,
    pub preview_rgba8_p3: Vec<u8>,
    pub mixing_tray: MixingTraySnapshot,
    pub layer_archives: Vec<LayerTileArchive>,
}

/// Discrete undoable delta capturing before/after state for modified tiles and/or document metadata.
#[derive(Clone, Debug)]
pub struct UndoDelta {
    pub label: String,
    /// Modified sparse tiles before the action (restored on Undo), shared via `Arc` across
    /// consecutive overlapping deltas (`before[k+1] == after[k]`) to avoid duplicate RAM copies.
    pub before_tiles: BTreeMap<TileChannelKey, Arc<CompressedTilePayload>>,
    /// Modified sparse tiles after the action (restored on Redo).
    pub after_tiles: BTreeMap<TileChannelKey, Arc<CompressedTilePayload>>,
    /// Optional layer-stack / support structural snapshot before/after for structural actions
    /// (add/delete/duplicate/reorder/merge layer, support swap, clear).
    pub before_meta: Option<StructuralStateSnapshot>,
    pub after_meta: Option<StructuralStateSnapshot>,
}

impl UndoDelta {
    pub fn estimated_bytes(&self) -> usize {
        let mut total = self.label.len() + 128;
        for v in self.before_tiles.values() {
            total += v.memory_bytes() + 32;
        }
        for v in self.after_tiles.values() {
            total += v.memory_bytes() + 32;
        }
        if let Some(m) = &self.before_meta {
            total += m.estimated_bytes();
        }
        if let Some(m) = &self.after_meta {
            total += m.estimated_bytes();
        }
        total
    }
}

/// Structural metadata + optional full layer snapshots for layer stack & support undo actions.
#[derive(Clone, Debug, PartialEq)]
pub struct StructuralStateSnapshot {
    pub support_kind: SupportKind,
    pub support_warmth: f32,
    pub active_layer_index: usize,
    pub layers: Vec<LayerInfo>,
    pub tray: Option<Arc<MixingTraySnapshot>>,
}

impl StructuralStateSnapshot {
    pub fn estimated_bytes(&self) -> usize {
        let tray_b = self.tray.as_ref().map_or(0, |t| t.tray_lz4.len());
        256 + self.layers.len() * 64 + tray_b
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn compressed_tile_payload_rejects_malicious_huge_size_prefix_without_allocating() {
        // 2 GiB declared uncompressed length prefix with a tiny body must fail immediately.
        let mut forged = Vec::new();
        forged.extend_from_slice(&(2u32 * 1024 * 1024 * 1024).to_le_bytes());
        forged.extend_from_slice(&[0u8; 8]);
        let payload = CompressedTilePayload {
            lz4_bytes: Some(forged),
        };
        let err = payload
            .decompress()
            .expect_err("2 GiB prefix must be rejected");
        assert!(err.contains("exceeds limit"), "unexpected error: {err}");

        // Declared size 1 byte over MAX_SNAPSHOT_TILE_BYTES is also rejected.
        let mut just_over = Vec::new();
        just_over.extend_from_slice(&((MAX_SNAPSHOT_TILE_BYTES as u32) + 1).to_le_bytes());
        just_over.extend_from_slice(&[0u8; 4]);
        let over_payload = CompressedTilePayload {
            lz4_bytes: Some(just_over),
        };
        assert!(over_payload.decompress().is_err());

        // Truncated size prefix (< 4 bytes) returns Err cleanly.
        let trunc = CompressedTilePayload {
            lz4_bytes: Some(vec![1, 2, 3]),
        };
        assert!(trunc.decompress().is_err());

        // Valid max-size DryRt tile roundtrips bit-for-bit.
        let raw = vec![0x5Au8; MAX_SNAPSHOT_TILE_BYTES];
        let valid = CompressedTilePayload::from_raw(&raw);
        assert_eq!(valid.decompress().unwrap().as_deref(), Some(raw.as_slice()));
        assert_eq!(
            valid
                .decompress_exact(MAX_SNAPSHOT_TILE_BYTES)
                .unwrap()
                .as_deref(),
            Some(raw.as_slice())
        );
        assert!(valid.decompress_exact(8192).is_err());

        // Empty slice and None payload both work cleanly.
        let zero = CompressedTilePayload::from_raw(&[]);
        assert_eq!(zero.decompress().unwrap().as_deref(), Some([].as_slice()));
        assert_eq!(CompressedTilePayload::empty().decompress().unwrap(), None);
    }
}
