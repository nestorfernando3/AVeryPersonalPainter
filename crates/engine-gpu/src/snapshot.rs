//! Frozen pure-data tile snapshots, CoW undo deltas, and `.avpp` archive structures
//! shared between `engine-gpu/src/history.rs`, `engine-gpu/src/document.rs`, and `engine-gpu/src/lib.rs`
//! (ADR-0006 & Issue #12).

use std::collections::BTreeMap;

use engine_core::{
    CanvasSizePreset, CustomPigmentEntry, LayerInfo, PigmentRecipe, PigmentSetKind, SupportKind,
};
use serde::{Deserialize, Serialize};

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
    /// `64x64` full-res free/capillary water + wet_mask + evap_edge (32,768 bytes raw per tile).
    FluidFull,
    /// `64x64` active wet pigment bank `0..4` (`RGBA16F`, 32,768 bytes raw per tile).
    WetBank(u8),
}

/// Key identifying one specific sparse tile and channel inside one layer.
#[derive(Copy, Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct TileChannelKey {
    pub layer_id: u64,
    pub tile_idx: u32,
    pub channel: SnapshotChannel,
}

/// LZ4-compressed raw byte payload for one sparse `64x64` tile (None = tile unallocated/empty).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct CompressedTilePayload {
    pub lz4_bytes: Option<Vec<u8>>,
}

impl CompressedTilePayload {
    pub fn empty() -> Self {
        Self { lz4_bytes: None }
    }

    pub fn from_raw(raw: &[u8]) -> Self {
        Self {
            lz4_bytes: Some(lz4_flex::compress_prepend_size(raw)),
        }
    }

    pub fn decompress(&self) -> Result<Option<Vec<u8>>, String> {
        match &self.lz4_bytes {
            None => Ok(None),
            Some(bytes) => lz4_flex::decompress_size_prepended(bytes)
                .map(Some)
                .map_err(|e| format!("lz4 decompress failed: {e}")),
        }
    }

    pub fn memory_bytes(&self) -> usize {
        self.lz4_bytes.as_ref().map_or(0, Vec::len)
    }
}

/// Persisted state of the `512x512` ceramic mixing tray + active recipe.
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
    /// Modified sparse tiles before the action (restored on Undo).
    pub before_tiles: BTreeMap<TileChannelKey, CompressedTilePayload>,
    /// Modified sparse tiles after the action (restored on Redo).
    pub after_tiles: BTreeMap<TileChannelKey, CompressedTilePayload>,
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
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct StructuralStateSnapshot {
    pub support_kind: SupportKind,
    pub support_warmth: f32,
    pub active_layer_index: usize,
    pub layers: Vec<LayerInfo>,
    pub tray: Option<MixingTraySnapshot>,
}

impl StructuralStateSnapshot {
    pub fn estimated_bytes(&self) -> usize {
        let tray_b = self.tray.as_ref().map_or(0, |t| t.tray_lz4.len());
        256 + self.layers.len() * 64 + tray_b
    }
}
