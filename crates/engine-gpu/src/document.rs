//! Native `.avpp` single-file ZIP `STORE` + LZ4 document persistence (ADR-0006 & Issue #12).
//!
//! Display P3 / sRGB PNG and JPEG image export lives in [`crate::export`] and is re-exported
//! here for backwards compatibility.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs::{self, File, OpenOptions};
use std::io::{BufWriter, Cursor, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use engine_core::{PigmentRecipe, PigmentSetKind, MAX_SLOT_BANKS};
use serde::{Deserialize, Serialize};
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipArchive, ZipWriter};

use crate::export::PNG_SIGNATURE;
pub use crate::export::{
    encode_png_rgba16_display_p3, encode_png_rgba8_display_p3, export_linear_p3_image,
    export_rgba16f_p3_image, gamut_map_linear_p3_to_linear_srgb_oklch, linear_p3_to_linear_srgb,
};
use crate::snapshot::{
    compress_prepend_size_fast, AvppArchiveData, DocumentManifest, LayerTileArchive,
    MixingTraySnapshot, SnapshotChannel,
};
use crate::EngineError;

/// Current `.avpp` document schema version (ADR-0006).
///
/// - `1`: initial format.
/// - `2`: adds the per-layer masking-fluid reserve channel `tiles_mask.lz4` (ADR-0009).
pub const AVPP_SCHEMA_VERSION: u32 = 2;
/// Minimum `.avpp` schema version supported for migration.
pub const MIN_SUPPORTED_AVPP_SCHEMA_VERSION: u32 = 1;
/// Maximum number of layers permitted in a single `.avpp` document / studio stack.
pub const MAX_LAYERS: usize = 32;
/// Maximum number of ZIP entries permitted inside a single `.avpp` archive.
pub const MAX_ARCHIVE_ENTRIES: usize = 512;
/// Maximum cumulative uncompressed byte budget across all entries in a single `.avpp` archive (2 GiB).
pub const MAX_ARCHIVE_TOTAL_BYTES: u64 = 2 * 1024 * 1024 * 1024;
/// Valid custom pigment slot indices (`+` user palette slots 14 and 15).
pub const CUSTOM_PIGMENT_SLOT_MIN: u32 = 14;
pub const CUSTOM_PIGMENT_SLOT_MAX: u32 = 15;
/// 4-byte binary magic prefix for `layers/<layer_id>/tiles_<channel>.lz4` channel blobs.
pub const AVPP_TILE_MAGIC: [u8; 4] = *b"AVPT";
/// 4-byte binary magic prefix for `palette/mixing_tray.lz4`.
pub const AVPP_TRAY_MAGIC: [u8; 4] = *b"AVPM";

const AVPP_TRAY_FORMAT_VERSION: u32 = 1;
const MAX_JSON_ENTRY_BYTES: u64 = 32 * 1024 * 1024;
const MAX_ARCHIVE_ENTRY_BYTES: u64 = 512 * 1024 * 1024;

/// Configurable resource limits enforced while loading untrusted `.avpp` archives.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub struct ArchiveBudgets {
    pub max_layers: usize,
    pub max_entries: usize,
    pub max_json_entry_bytes: u64,
    pub max_entry_bytes: u64,
    pub max_total_bytes: u64,
}

impl Default for ArchiveBudgets {
    fn default() -> Self {
        Self {
            max_layers: MAX_LAYERS,
            max_entries: MAX_ARCHIVE_ENTRIES,
            max_json_entry_bytes: MAX_JSON_ENTRY_BYTES,
            max_entry_bytes: MAX_ARCHIVE_ENTRY_BYTES,
            max_total_bytes: MAX_ARCHIVE_TOTAL_BYTES,
        }
    }
}

static ATOMIC_TEMP_SEQ: AtomicU64 = AtomicU64::new(0);

#[derive(Serialize, Deserialize)]
struct MixingTrayHeader {
    width: u32,
    height: u32,
    pigment_set: PigmentSetKind,
    active_recipe: PigmentRecipe,
}

/// RAII temporary sibling file guard ensuring partial writes are cleaned up on any error or panic.
struct TempFileGuard {
    path: PathBuf,
    active: bool,
}

impl TempFileGuard {
    fn new(path: PathBuf) -> Self {
        Self { path, active: true }
    }

    fn disarm(&mut self) {
        self.active = false;
    }
}

impl Drop for TempFileGuard {
    fn drop(&mut self) {
        if self.active {
            let _ = fs::remove_file(&self.path);
        }
    }
}

fn build_sibling_temp_path(target: &Path) -> Result<PathBuf, EngineError> {
    let file_name = target
        .file_name()
        .and_then(|n| n.to_str())
        .filter(|n| !n.is_empty())
        .ok_or_else(|| {
            EngineError::Io(format!(
                "target path '{}' has no valid filename",
                target.display()
            ))
        })?;
    let parent = target
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    let pid = std::process::id();
    let seq = ATOMIC_TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
    Ok(parent.join(format!("{file_name}.tmp.{pid}.{seq}")))
}

pub(crate) fn write_atomic_with<F>(target: &Path, write_fn: F) -> Result<(), EngineError>
where
    F: FnOnce(File) -> Result<File, EngineError>,
{
    let temp_path = build_sibling_temp_path(target)?;
    let mut guard = TempFileGuard::new(temp_path.clone());

    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temp_path)
        .map_err(|e| {
            EngineError::Io(format!(
                "failed to create atomic temp file '{}': {e}",
                temp_path.display()
            ))
        })?;

    let mut file = write_fn(file)?;
    file.flush().map_err(|e| {
        EngineError::Io(format!(
            "failed to flush temp file '{}': {e}",
            temp_path.display()
        ))
    })?;
    file.sync_all().map_err(|e| {
        EngineError::Io(format!(
            "failed to sync temp file '{}': {e}",
            temp_path.display()
        ))
    })?;
    drop(file);

    fs::rename(&temp_path, target).map_err(|e| {
        EngineError::Io(format!(
            "atomic rename '{}' -> '{}' failed: {e}",
            temp_path.display(),
            target.display()
        ))
    })?;
    guard.disarm();
    sync_parent_dir(target)?;
    Ok(())
}

#[cfg(unix)]
fn sync_parent_dir(target: &Path) -> Result<(), EngineError> {
    let parent = target
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    let dir = File::open(parent).map_err(|e| {
        EngineError::Io(format!(
            "failed to open parent directory '{}' for fsync: {e}",
            parent.display()
        ))
    })?;
    dir.sync_all().map_err(|e| {
        EngineError::Io(format!(
            "failed to fsync parent directory '{}': {e}",
            parent.display()
        ))
    })
}

#[cfg(not(unix))]
fn sync_parent_dir(_target: &Path) -> Result<(), EngineError> {
    Ok(())
}

pub(crate) fn write_bytes_atomic(target: &Path, bytes: &[u8]) -> Result<(), EngineError> {
    write_atomic_with(target, |mut file| {
        file.write_all(bytes)
            .map_err(|e| EngineError::Io(format!("failed to write '{}': {e}", target.display())))?;
        Ok(file)
    })
}

/// Write a file cleanly via a sibling temp file + atomic `rename` WITHOUT calling per-file
/// `file.sync_all()` or `sync_parent_dir()`. Used for high-volume batch outputs (e.g. time-lapse
/// frame sequences) where partial/corrupt files must never appear on cancel or error, while
/// avoiding hundreds of redundant APFS `fsync` barriers.
pub(crate) fn write_atomic_no_fsync_with<F>(target: &Path, write_fn: F) -> Result<(), EngineError>
where
    F: FnOnce(File) -> Result<File, EngineError>,
{
    let temp_path = build_sibling_temp_path(target)?;
    let mut guard = TempFileGuard::new(temp_path.clone());

    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temp_path)
        .map_err(|e| {
            EngineError::Io(format!(
                "failed to create temp file '{}': {e}",
                temp_path.display()
            ))
        })?;

    let mut file = write_fn(file)?;
    file.flush().map_err(|e| {
        EngineError::Io(format!(
            "failed to flush temp file '{}': {e}",
            temp_path.display()
        ))
    })?;
    drop(file);

    fs::rename(&temp_path, target).map_err(|e| {
        EngineError::Io(format!(
            "rename '{}' -> '{}' failed: {e}",
            temp_path.display(),
            target.display()
        ))
    })?;
    guard.disarm();
    Ok(())
}

pub(crate) fn checked_rgba_len(
    width: u32,
    height: u32,
    bytes_per_pixel: usize,
) -> Result<usize, EngineError> {
    if width == 0 || height == 0 {
        return Err(EngineError::Io(format!(
            "image dimensions must be non-zero, got {width}x{height}"
        )));
    }
    (width as usize)
        .checked_mul(height as usize)
        .and_then(|px| px.checked_mul(bytes_per_pixel))
        .ok_or_else(|| {
            EngineError::Io(format!(
                "image dimensions {width}x{height} overflow byte buffer size"
            ))
        })
}

fn channel_slug(channel: SnapshotChannel) -> Result<String, EngineError> {
    match channel {
        SnapshotChannel::DryRt => Ok("dry_rt".to_string()),
        SnapshotChannel::SettledBank(bank) => {
            if usize::from(bank) >= MAX_SLOT_BANKS {
                return Err(EngineError::Io(format!(
                    "invalid settled bank index {bank} (expected 0..{MAX_SLOT_BANKS})"
                )));
            }
            Ok(format!("settled_bank_{bank}"))
        }
        SnapshotChannel::Graphite => Ok("graphite".to_string()),
        SnapshotChannel::Mask => Ok("mask".to_string()),
        SnapshotChannel::FluidHalf => Ok("fluid_half".to_string()),
        SnapshotChannel::FluidFull => Ok("fluid_full".to_string()),
        SnapshotChannel::FluidWaterF32 => Ok("fluid_water_f32".to_string()),
        SnapshotChannel::WetBank(bank) => {
            if usize::from(bank) >= MAX_SLOT_BANKS {
                return Err(EngineError::Io(format!(
                    "invalid wet bank index {bank} (expected 0..{MAX_SLOT_BANKS})"
                )));
            }
            Ok(format!("wet_bank_{bank}"))
        }
    }
}

fn parse_channel_slug(slug: &str) -> Result<SnapshotChannel, EngineError> {
    match slug {
        "dry_rt" => Ok(SnapshotChannel::DryRt),
        "graphite" => Ok(SnapshotChannel::Graphite),
        "mask" => Ok(SnapshotChannel::Mask),
        "fluid_half" => Ok(SnapshotChannel::FluidHalf),
        "fluid_full" => Ok(SnapshotChannel::FluidFull),
        "fluid_water_f32" => Ok(SnapshotChannel::FluidWaterF32),
        _ => {
            if let Some(rest) = slug.strip_prefix("settled_bank_") {
                let bank: u8 = rest.parse().map_err(|_| {
                    EngineError::Io(format!("invalid settled bank channel slug '{slug}'"))
                })?;
                if usize::from(bank) >= MAX_SLOT_BANKS {
                    return Err(EngineError::Io(format!(
                        "settled bank index {bank} out of range (0..{MAX_SLOT_BANKS})"
                    )));
                }
                Ok(SnapshotChannel::SettledBank(bank))
            } else if let Some(rest) = slug.strip_prefix("wet_bank_") {
                let bank: u8 = rest.parse().map_err(|_| {
                    EngineError::Io(format!("invalid wet bank channel slug '{slug}'"))
                })?;
                if usize::from(bank) >= MAX_SLOT_BANKS {
                    return Err(EngineError::Io(format!(
                        "wet bank index {bank} out of range (0..{MAX_SLOT_BANKS})"
                    )));
                }
                Ok(SnapshotChannel::WetBank(bank))
            } else {
                Err(EngineError::Io(format!(
                    "unrecognized .avpp tile channel '{slug}'"
                )))
            }
        }
    }
}

fn parse_layer_tile_entry_name(name: &str) -> Result<(u64, SnapshotChannel), EngineError> {
    let rest = name
        .strip_prefix("layers/")
        .ok_or_else(|| EngineError::Io(format!("expected 'layers/' prefix in '{name}'")))?;
    let (id_str, file_part) = rest.split_once('/').ok_or_else(|| {
        EngineError::Io(format!(
            "malformed layer tile path '{name}' (expected layers/<layer_id>/tiles_<channel>.lz4)"
        ))
    })?;
    if file_part.contains('/') {
        return Err(EngineError::Io(format!(
            "unexpected nested path inside layer entry '{name}'"
        )));
    }
    let layer_id: u64 = id_str
        .parse()
        .map_err(|_| EngineError::Io(format!("invalid numeric layer id '{id_str}' in '{name}'")))?;
    let slug = file_part
        .strip_prefix("tiles_")
        .and_then(|s| s.strip_suffix(".lz4"))
        .ok_or_else(|| {
            EngineError::Io(format!(
                "invalid tile filename '{file_part}' in '{name}' (expected tiles_<channel>.lz4)"
            ))
        })?;
    let channel = parse_channel_slug(slug)?;
    Ok((layer_id, channel))
}

fn write_tile_channel_blob<W: Write>(
    writer: &mut W,
    tiles: &[(u32, &[u8])],
) -> Result<(), EngineError> {
    let count = u32::try_from(tiles.len())
        .map_err(|_| EngineError::Io("tile count exceeds u32::MAX".to_string()))?;
    for &(_, lz4_bytes) in tiles {
        if u32::try_from(lz4_bytes.len()).is_err() {
            return Err(EngineError::Io(
                "tile LZ4 payload exceeds u32::MAX".to_string(),
            ));
        }
    }
    writer
        .write_all(&AVPP_TILE_MAGIC)
        .and_then(|()| writer.write_all(&count.to_le_bytes()))
        .map_err(|e| EngineError::Io(format!("failed to write AVPT header: {e}")))?;
    for &(tile_idx, lz4_bytes) in tiles {
        let len = lz4_bytes.len() as u32;
        writer
            .write_all(&tile_idx.to_le_bytes())
            .and_then(|()| writer.write_all(&len.to_le_bytes()))
            .and_then(|()| writer.write_all(lz4_bytes))
            .map_err(|e| EngineError::Io(format!("failed to write AVPT tile record: {e}")))?;
    }
    Ok(())
}

#[cfg(test)]
fn encode_tile_channel_blob(tiles: &[(u32, &[u8])]) -> Result<Vec<u8>, EngineError> {
    let total_payload: usize = tiles.iter().map(|(_, b)| b.len()).sum();
    let mut out = Vec::with_capacity(8 + tiles.len() * 8 + total_payload);
    write_tile_channel_blob(&mut out, tiles)?;
    Ok(out)
}

fn max_tiles_for_dimensions(width: u32, height: u32) -> Result<u32, EngineError> {
    let (tx, ty) = engine_media::tile_grid_dims(width, height);
    tx.checked_mul(ty).ok_or_else(|| {
        EngineError::Io(format!(
            "tile grid dimensions {tx}x{ty} overflow u32 for canvas {width}x{height}"
        ))
    })
}

fn decode_tile_channel_blob(
    bytes: &[u8],
    channel: SnapshotChannel,
    max_tiles: u32,
    out_tiles: &mut BTreeMap<(u32, SnapshotChannel), Vec<u8>>,
) -> Result<(), EngineError> {
    if bytes.len() < 8 {
        return Err(EngineError::Io(format!(
            "truncated tile channel blob for {channel:?}: {} bytes (< 8)",
            bytes.len()
        )));
    }
    if bytes[0..4] != AVPP_TILE_MAGIC {
        return Err(EngineError::Io(format!(
            "invalid tile channel magic for {channel:?} (expected b\"AVPT\")"
        )));
    }
    let count = u32::from_le_bytes([bytes[4], bytes[5], bytes[6], bytes[7]]) as usize;
    if count > max_tiles as usize {
        return Err(EngineError::Io(format!(
            "tile count {count} exceeds canvas tile grid capacity ({max_tiles}) for {channel:?}"
        )));
    }
    let remaining = bytes.len() - 8;
    let min_needed = count.checked_mul(8).ok_or_else(|| {
        EngineError::Io(format!(
            "tile count {count} overflows framing bounds for {channel:?}"
        ))
    })?;
    if remaining < min_needed {
        return Err(EngineError::Io(format!(
            "truncated tile channel blob for {channel:?}: declared {count} tiles, only {remaining} bytes left"
        )));
    }

    let mut offset = 8usize;
    for rec in 0..count {
        if offset + 8 > bytes.len() {
            return Err(EngineError::Io(format!(
                "truncated tile header at record {rec}/{count} for {channel:?}"
            )));
        }
        let tile_idx = u32::from_le_bytes([
            bytes[offset],
            bytes[offset + 1],
            bytes[offset + 2],
            bytes[offset + 3],
        ]);
        if tile_idx >= max_tiles {
            return Err(EngineError::Io(format!(
                "tile_idx {tile_idx} out of bounds for canvas tile grid (max {max_tiles}) in {channel:?}"
            )));
        }
        let payload_len = u32::from_le_bytes([
            bytes[offset + 4],
            bytes[offset + 5],
            bytes[offset + 6],
            bytes[offset + 7],
        ]) as usize;
        offset += 8;

        if payload_len < 4 {
            return Err(EngineError::Io(format!(
                "truncated tile LZ4 payload ({payload_len} bytes < 4) for tile {tile_idx} in {channel:?}"
            )));
        }
        let end = offset.checked_add(payload_len).ok_or_else(|| {
            EngineError::Io(format!(
                "tile payload length overflow for tile {tile_idx} in {channel:?}"
            ))
        })?;
        if end > bytes.len() {
            return Err(EngineError::Io(format!(
                "truncated tile payload for tile {tile_idx} in {channel:?}: expected {payload_len} bytes, only {} remaining",
                bytes.len() - offset
            )));
        }
        let tile_slice = &bytes[offset..end];
        let declared_uncompressed =
            u32::from_le_bytes([tile_slice[0], tile_slice[1], tile_slice[2], tile_slice[3]])
                as usize;
        if declared_uncompressed > crate::snapshot::MAX_SNAPSHOT_TILE_BYTES {
            return Err(EngineError::Io(format!(
                "tile {tile_idx} in {channel:?} declared LZ4 uncompressed size {declared_uncompressed} exceeds limit {}",
                crate::snapshot::MAX_SNAPSHOT_TILE_BYTES
            )));
        }

        let key = (tile_idx, channel);
        if out_tiles.contains_key(&key) {
            return Err(EngineError::Io(format!(
                "duplicate tile entry for tile {tile_idx} in {channel:?}"
            )));
        }
        out_tiles.insert(key, tile_slice.to_vec());
        offset = end;
    }

    if offset != bytes.len() {
        return Err(EngineError::Io(format!(
            "unexpected {} trailing bytes in tile channel blob for {channel:?}",
            bytes.len() - offset
        )));
    }
    Ok(())
}

fn encode_mixing_tray_blob(tray: &MixingTraySnapshot) -> Result<Vec<u8>, EngineError> {
    let header = MixingTrayHeader {
        width: tray.width,
        height: tray.height,
        pigment_set: tray.pigment_set,
        active_recipe: tray.active_recipe,
    };
    let header_json = serde_json::to_vec(&header)
        .map_err(|e| EngineError::Io(format!("failed to serialize mixing tray header: {e}")))?;
    let header_len = u32::try_from(header_json.len())
        .map_err(|_| EngineError::Io("mixing tray header exceeds u32::MAX".to_string()))?;
    let payload_len = u32::try_from(tray.tray_lz4.len())
        .map_err(|_| EngineError::Io("mixing tray payload exceeds u32::MAX".to_string()))?;

    let mut out = Vec::with_capacity(16 + header_json.len() + tray.tray_lz4.len());
    out.extend_from_slice(&AVPP_TRAY_MAGIC);
    out.extend_from_slice(&AVPP_TRAY_FORMAT_VERSION.to_le_bytes());
    out.extend_from_slice(&header_len.to_le_bytes());
    out.extend_from_slice(&payload_len.to_le_bytes());
    out.extend_from_slice(&header_json);
    out.extend_from_slice(&tray.tray_lz4);
    Ok(out)
}

fn decode_mixing_tray_blob(bytes: &[u8]) -> Result<MixingTraySnapshot, EngineError> {
    if bytes.len() < 16 {
        return Err(EngineError::Io(format!(
            "truncated palette/mixing_tray.lz4: {} bytes (< 16)",
            bytes.len()
        )));
    }
    if bytes[0..4] != AVPP_TRAY_MAGIC {
        return Err(EngineError::Io(
            "invalid palette/mixing_tray.lz4 magic (expected b\"AVPM\")".to_string(),
        ));
    }
    let version = u32::from_le_bytes([bytes[4], bytes[5], bytes[6], bytes[7]]);
    if version != AVPP_TRAY_FORMAT_VERSION {
        return Err(EngineError::Io(format!(
            "unsupported mixing tray format version {version} (expected {AVPP_TRAY_FORMAT_VERSION})"
        )));
    }
    let header_len = u32::from_le_bytes([bytes[8], bytes[9], bytes[10], bytes[11]]) as usize;
    let payload_len = u32::from_le_bytes([bytes[12], bytes[13], bytes[14], bytes[15]]) as usize;
    if header_len as u64 > MAX_JSON_ENTRY_BYTES {
        return Err(EngineError::Io(format!(
            "mixing tray header length {header_len} exceeds safety limit"
        )));
    }
    let header_end = 16usize
        .checked_add(header_len)
        .ok_or_else(|| EngineError::Io("mixing tray header length overflow".to_string()))?;
    let total_end = header_end
        .checked_add(payload_len)
        .ok_or_else(|| EngineError::Io("mixing tray payload length overflow".to_string()))?;
    if total_end != bytes.len() {
        return Err(EngineError::Io(format!(
            "mixing tray length mismatch: header+payload expects {total_end} bytes, got {}",
            bytes.len()
        )));
    }

    let header: MixingTrayHeader = serde_json::from_slice(&bytes[16..header_end])
        .map_err(|e| EngineError::Io(format!("invalid mixing tray JSON header: {e}")))?;
    if header.width == 0 || header.height == 0 {
        return Err(EngineError::Io(format!(
            "invalid mixing tray dimensions {}x{}",
            header.width, header.height
        )));
    }
    let tray_lz4 = &bytes[header_end..total_end];
    if !tray_lz4.is_empty() {
        if tray_lz4.len() < 4 {
            return Err(EngineError::Io(format!(
                "truncated mixing tray LZ4 payload ({} bytes < 4)",
                tray_lz4.len()
            )));
        }
        let declared_uncompressed =
            u32::from_le_bytes([tray_lz4[0], tray_lz4[1], tray_lz4[2], tray_lz4[3]]) as u64;
        if declared_uncompressed > engine_media::mixing_tray::TRAY_BUFFER_BYTES {
            return Err(EngineError::Io(format!(
                "mixing tray LZ4 declared uncompressed size {declared_uncompressed} exceeds limit {}",
                engine_media::mixing_tray::TRAY_BUFFER_BYTES
            )));
        }
    }
    Ok(MixingTraySnapshot {
        width: header.width,
        height: header.height,
        pigment_set: header.pigment_set,
        active_recipe: header.active_recipe,
        tray_lz4: tray_lz4.to_vec(),
    })
}

fn read_zip_file_bounded<R: Read>(
    mut file: zip::read::ZipFile<'_, R>,
    entry_name: &str,
    max_entry_bytes: u64,
    remaining_total_bytes: &mut u64,
) -> Result<Vec<u8>, EngineError> {
    if file.compression() != CompressionMethod::Stored {
        return Err(EngineError::Io(format!(
            "entry '{entry_name}' uses unsupported ZIP compression {:?} (ADR-0006 requires STORE)",
            file.compression()
        )));
    }
    let declared_size = file.size();
    if declared_size > max_entry_bytes {
        return Err(EngineError::Io(format!(
            "entry '{entry_name}' declared size {declared_size} exceeds entry limit {max_entry_bytes}"
        )));
    }
    if declared_size > *remaining_total_bytes {
        return Err(EngineError::Io(format!(
            "entry '{entry_name}' declared size {declared_size} exceeds remaining archive byte budget {}",
            *remaining_total_bytes
        )));
    }
    let effective_limit = max_entry_bytes.min(*remaining_total_bytes);
    let cap = (declared_size as usize).min(16 * 1024 * 1024);
    let mut out = Vec::with_capacity(cap);
    let mut limited = (&mut file).take(effective_limit.saturating_add(1));
    limited
        .read_to_end(&mut out)
        .map_err(|e| EngineError::Io(format!("failed to read '{entry_name}': {e}")))?;
    let actual_size = out.len() as u64;
    if actual_size > max_entry_bytes {
        return Err(EngineError::Io(format!(
            "entry '{entry_name}' actual size exceeds entry limit {max_entry_bytes}"
        )));
    }
    if actual_size > *remaining_total_bytes {
        return Err(EngineError::Io(format!(
            "entry '{entry_name}' actual size {actual_size} exceeds remaining archive byte budget {}",
            *remaining_total_bytes
        )));
    }
    *remaining_total_bytes -= actual_size;
    Ok(out)
}

fn read_required_zip_entry(
    zip: &mut ZipArchive<File>,
    entry_name: &str,
    max_entry_bytes: u64,
    remaining_total_bytes: &mut u64,
) -> Result<Vec<u8>, EngineError> {
    let file = zip
        .by_name(entry_name)
        .map_err(|e| EngineError::Io(format!("missing or unreadable '{entry_name}': {e}")))?;
    read_zip_file_bounded(file, entry_name, max_entry_bytes, remaining_total_bytes)
}

fn decode_png_rgba8(png_bytes: &[u8]) -> Result<(u32, u32, Vec<u8>), EngineError> {
    let mut decoder = png::Decoder::new(Cursor::new(png_bytes));
    decoder.set_transformations(
        png::Transformations::EXPAND | png::Transformations::STRIP_16 | png::Transformations::ALPHA,
    );
    let mut reader = decoder
        .read_info()
        .map_err(|e| EngineError::Io(format!("invalid preview.png header: {e}")))?;
    let buf_size = reader.output_buffer_size().ok_or_else(|| {
        EngineError::Io("preview.png output buffer size overflow or invalid".to_string())
    })?;
    if buf_size as u64 > MAX_ARCHIVE_ENTRY_BYTES {
        return Err(EngineError::Io(format!(
            "preview.png decoded size {buf_size} exceeds safety limit"
        )));
    }
    let mut buf = vec![0u8; buf_size];
    let info = reader
        .next_frame(&mut buf)
        .map_err(|e| EngineError::Io(format!("failed to decode preview.png pixels: {e}")))?;
    buf.truncate(info.buffer_size());
    if info.color_type != png::ColorType::Rgba || info.bit_depth != png::BitDepth::Eight {
        return Err(EngineError::Io(format!(
            "preview.png decoded into unsupported pixel layout {:?}/{:?}",
            info.color_type, info.bit_depth
        )));
    }
    Ok((info.width, info.height, buf))
}

/// Apply a single sequential schema upgrade step `v -> v + 1`.
fn migrate_manifest_step(manifest: &mut DocumentManifest) -> Result<(), EngineError> {
    let from = manifest.schema_version;
    // Schema migrations plug in here sequentially so multi-hop upgrades remain deterministic and
    // auditable.
    match from {
        1 => {
            migrate_v1_to_v2(manifest);
            Ok(())
        }
        _ => Err(EngineError::Io(format!(
            "missing .avpp schema migration step from version {from} to {AVPP_SCHEMA_VERSION}"
        ))),
    }
}

/// `v1 -> v2` (ADR-0009): v2 only adds the optional per-layer `tiles_mask.lz4` channel. A v1
/// document has no masking fluid anywhere, which is exactly what an absent mask channel means,
/// so no layer or tile data changes.
fn migrate_v1_to_v2(manifest: &mut DocumentManifest) {
    manifest.schema_version = 2;
}

/// Migrate a deserialized `.avpp` [`DocumentManifest`] to [`AVPP_SCHEMA_VERSION`].
///
/// - Rejects `schema_version < MIN_SUPPORTED_AVPP_SCHEMA_VERSION` (corrupt or unversioned).
/// - Rejects `schema_version > AVPP_SCHEMA_VERSION` with an explicit forward-compatibility error.
/// - Steps supported older versions sequentially up to `AVPP_SCHEMA_VERSION` and normalizes
///   legacy optional/non-finite numeric metadata.
pub fn migrate_manifest(mut manifest: DocumentManifest) -> Result<DocumentManifest, EngineError> {
    if manifest.schema_version < MIN_SUPPORTED_AVPP_SCHEMA_VERSION {
        return Err(EngineError::Io(format!(
            "invalid .avpp schema_version {} (minimum supported is {MIN_SUPPORTED_AVPP_SCHEMA_VERSION})",
            manifest.schema_version
        )));
    }
    if manifest.schema_version > AVPP_SCHEMA_VERSION {
        return Err(EngineError::Io(format!(
            "unsupported newer .avpp schema_version {} (this build supports up to {AVPP_SCHEMA_VERSION}); update AVeryPersonalPainter to open this file",
            manifest.schema_version
        )));
    }

    while manifest.schema_version < AVPP_SCHEMA_VERSION {
        let prev = manifest.schema_version;
        migrate_manifest_step(&mut manifest)?;
        if manifest.schema_version <= prev {
            return Err(EngineError::Io(format!(
                "non-advancing .avpp schema migration at version {prev}"
            )));
        }
    }

    if !manifest.px_per_mm.is_finite() || manifest.px_per_mm <= 0.0 {
        manifest.px_per_mm = manifest.canvas_preset.px_per_mm();
    }
    if !manifest.support_warmth.is_finite() {
        manifest.support_warmth = manifest.support_kind.default_warmth();
    } else {
        manifest.support_warmth = manifest.support_warmth.clamp(0.0, 1.0);
    }
    for layer in &mut manifest.layers {
        if !layer.opacity.is_finite() {
            layer.opacity = 1.0;
        } else {
            layer.opacity = layer.opacity.clamp(0.0, 1.0);
        }
    }

    Ok(manifest)
}

fn validate_manifest_with_limit(
    manifest: &DocumentManifest,
    max_layers: usize,
) -> Result<(), EngineError> {
    if manifest.schema_version != AVPP_SCHEMA_VERSION {
        return Err(EngineError::Io(format!(
            "unsupported .avpp schema_version {} (expected {AVPP_SCHEMA_VERSION})",
            manifest.schema_version
        )));
    }
    if manifest.width == 0 || manifest.height == 0 {
        return Err(EngineError::Io(format!(
            "invalid .avpp canvas dimensions {}x{}",
            manifest.width, manifest.height
        )));
    }
    let (preset_w, preset_h) = manifest.canvas_preset.dimensions();
    if manifest.width != preset_w || manifest.height != preset_h {
        return Err(EngineError::Io(format!(
            ".avpp canvas dimensions {}x{} do not match preset {:?} (expected {}x{})",
            manifest.width, manifest.height, manifest.canvas_preset, preset_w, preset_h
        )));
    }
    if matches!(
        manifest.canvas_preset,
        engine_core::CanvasSizePreset::Custom { .. }
    ) {
        engine_core::validate_custom_canvas_dimensions(manifest.width, manifest.height).map_err(
            |e| {
                EngineError::Io(format!(
                    "invalid .avpp custom canvas dimensions {}x{}: {e}",
                    manifest.width, manifest.height
                ))
            },
        )?;
    }
    if manifest.layers.is_empty() {
        return Err(EngineError::Io(
            ".avpp manifest must contain at least one layer".to_string(),
        ));
    }
    if manifest.layers.len() > max_layers {
        return Err(EngineError::Io(format!(
            ".avpp manifest layer count {} exceeds maximum supported limit ({max_layers})",
            manifest.layers.len()
        )));
    }
    if manifest.active_layer_index >= manifest.layers.len() {
        return Err(EngineError::Io(format!(
            "active_layer_index {} out of bounds for {} layers",
            manifest.active_layer_index,
            manifest.layers.len()
        )));
    }
    let mut seen_ids = HashSet::with_capacity(manifest.layers.len());
    for layer in &manifest.layers {
        if !seen_ids.insert(layer.id) {
            return Err(EngineError::Io(format!(
                "duplicate layer id {} in .avpp manifest",
                layer.id
            )));
        }
    }
    let mut seen_custom_slots = HashSet::with_capacity(2);
    for cp in &manifest.custom_pigments {
        if !(CUSTOM_PIGMENT_SLOT_MIN..=CUSTOM_PIGMENT_SLOT_MAX).contains(&cp.slot) {
            return Err(EngineError::Io(format!(
                "invalid custom pigment slot {} in .avpp manifest (expected {CUSTOM_PIGMENT_SLOT_MIN} or {CUSTOM_PIGMENT_SLOT_MAX})",
                cp.slot
            )));
        }
        if !seen_custom_slots.insert(cp.slot) {
            return Err(EngineError::Io(format!(
                "duplicate custom pigment slot {} in .avpp manifest",
                cp.slot
            )));
        }
    }
    Ok(())
}

fn validate_manifest(manifest: &DocumentManifest) -> Result<(), EngineError> {
    validate_manifest_with_limit(manifest, MAX_LAYERS)
}

/// Save a complete AVeryPersonalPainter document atomically to a single `.avpp` ZIP `STORE` file,
/// streaming `AVPT` tile blobs directly from borrowed slices into the ZIP writer (zero full-doc copy).
pub fn save_avpp_atomic(path: &Path, archive: &AvppArchiveData) -> Result<(), EngineError> {
    validate_manifest(&archive.manifest)?;
    let max_tiles = max_tiles_for_dimensions(archive.manifest.width, archive.manifest.height)?;
    if archive.manifest.layers.len() != archive.layer_archives.len() {
        return Err(EngineError::Io(format!(
            "manifest layer count ({}) does not match layer_archives count ({})",
            archive.manifest.layers.len(),
            archive.layer_archives.len()
        )));
    }
    for (manifest_layer, layer_arch) in archive
        .manifest
        .layers
        .iter()
        .zip(archive.layer_archives.iter())
    {
        if manifest_layer.id != layer_arch.info.id {
            return Err(EngineError::Io(format!(
                "layer id mismatch between manifest ({}) and layer_archives ({})",
                manifest_layer.id, layer_arch.info.id
            )));
        }
    }

    // Validate all metadata & channel indices upfront BEFORE touching disk, holding ONLY borrowed
    // `&[u8]` slices (eliminating the full-document `Vec<u8>` blob copy!).
    let manifest_bytes = serde_json::to_vec_pretty(&archive.manifest)
        .map_err(|e| EngineError::Io(format!("failed to serialize manifest.json: {e}")))?;
    let preview_png = encode_png_rgba8_display_p3(
        archive.preview_width,
        archive.preview_height,
        &archive.preview_rgba8_p3,
    )?;
    let tray_blob = encode_mixing_tray_blob(&archive.mixing_tray)?;

    type ChannelPlan<'a> = (String, Vec<(u32, &'a [u8])>);
    let mut channel_plans: Vec<ChannelPlan<'_>> = Vec::new();
    for layer in &archive.layer_archives {
        let mut by_channel: BTreeMap<SnapshotChannel, Vec<(u32, &[u8])>> = BTreeMap::new();
        for (&(tile_idx, channel), lz4_bytes) in &layer.tiles {
            if tile_idx >= max_tiles {
                return Err(EngineError::Io(format!(
                    "cannot save out-of-range tile_idx {tile_idx} (canvas tile grid max {max_tiles}) in {channel:?}"
                )));
            }
            if lz4_bytes.is_empty() {
                continue;
            }
            by_channel
                .entry(channel)
                .or_default()
                .push((tile_idx, lz4_bytes.as_slice()));
        }
        for (channel, mut records) in by_channel {
            records.sort_unstable_by_key(|(tile_idx, _)| *tile_idx);
            let slug = channel_slug(channel)?;
            let entry_name = format!("layers/{}/tiles_{slug}.lz4", layer.info.id);
            channel_plans.push((entry_name, records));
        }
    }

    write_atomic_with(path, |file| {
        let mut zip = ZipWriter::new(BufWriter::with_capacity(256 * 1024, file));
        let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);

        zip.start_file("manifest.json", stored)
            .map_err(|e| EngineError::Io(format!("zip start manifest.json failed: {e}")))?;
        zip.write_all(&manifest_bytes)
            .map_err(|e| EngineError::Io(format!("zip write manifest.json failed: {e}")))?;

        zip.start_file("preview.png", stored)
            .map_err(|e| EngineError::Io(format!("zip start preview.png failed: {e}")))?;
        zip.write_all(&preview_png)
            .map_err(|e| EngineError::Io(format!("zip write preview.png failed: {e}")))?;

        zip.start_file("palette/mixing_tray.lz4", stored)
            .map_err(|e| EngineError::Io(format!("zip start mixing_tray.lz4 failed: {e}")))?;
        zip.write_all(&tray_blob)
            .map_err(|e| EngineError::Io(format!("zip write mixing_tray.lz4 failed: {e}")))?;

        for (entry_name, records) in &channel_plans {
            zip.start_file(entry_name.as_str(), stored)
                .map_err(|e| EngineError::Io(format!("zip start '{entry_name}' failed: {e}")))?;
            write_tile_channel_blob(&mut zip, records)?;
        }

        let buf = zip
            .finish()
            .map_err(|e| EngineError::Io(format!("zip finish failed: {e}")))?;
        buf.into_inner()
            .map_err(|e| EngineError::Io(format!("zip flush failed: {e}")))
    })
}

/// Stream-save an `.avpp` document atomically (sibling temp + `fsync` + `rename` + dir `fsync`),
/// allowing `WatercolorEngine::save_avpp` to stream one layer at a time directly into `ZipWriter`
/// (borrowing paged layers with zero clone and dropping each resident layer's captured tiles
/// before capturing the next).
pub(crate) fn save_avpp_streaming_atomic<F>(
    path: &Path,
    manifest: &DocumentManifest,
    preview_width: u32,
    preview_height: u32,
    preview_rgba8_p3: &[u8],
    mixing_tray: &MixingTraySnapshot,
    mut stream_layers: F,
) -> Result<(), EngineError>
where
    F: FnMut(
        u32,
        &mut dyn FnMut(u64, SnapshotChannel, &[(u32, &[u8])]) -> Result<(), EngineError>,
    ) -> Result<(), EngineError>,
{
    validate_manifest(manifest)?;
    let max_tiles = max_tiles_for_dimensions(manifest.width, manifest.height)?;
    let manifest_bytes = serde_json::to_vec_pretty(manifest)
        .map_err(|e| EngineError::Io(format!("failed to serialize manifest.json: {e}")))?;
    let preview_png = encode_png_rgba8_display_p3(preview_width, preview_height, preview_rgba8_p3)?;
    let tray_blob = encode_mixing_tray_blob(mixing_tray)?;

    write_atomic_with(path, |file| {
        let mut zip = ZipWriter::new(BufWriter::with_capacity(256 * 1024, file));
        let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);

        zip.start_file("manifest.json", stored)
            .map_err(|e| EngineError::Io(format!("zip start manifest.json failed: {e}")))?;
        zip.write_all(&manifest_bytes)
            .map_err(|e| EngineError::Io(format!("zip write manifest.json failed: {e}")))?;

        zip.start_file("preview.png", stored)
            .map_err(|e| EngineError::Io(format!("zip start preview.png failed: {e}")))?;
        zip.write_all(&preview_png)
            .map_err(|e| EngineError::Io(format!("zip write preview.png failed: {e}")))?;

        zip.start_file("palette/mixing_tray.lz4", stored)
            .map_err(|e| EngineError::Io(format!("zip start mixing_tray.lz4 failed: {e}")))?;
        zip.write_all(&tray_blob)
            .map_err(|e| EngineError::Io(format!("zip write mixing_tray.lz4 failed: {e}")))?;

        {
            let mut write_channel = |layer_id: u64,
                                     channel: SnapshotChannel,
                                     records: &[(u32, &[u8])]|
             -> Result<(), EngineError> {
                if records.is_empty() {
                    return Ok(());
                }
                for &(tile_idx, _) in records {
                    if tile_idx >= max_tiles {
                        return Err(EngineError::Io(format!(
                                "cannot save out-of-range tile_idx {tile_idx} (canvas tile grid max {max_tiles}) in {channel:?}"
                            )));
                    }
                }
                let slug = channel_slug(channel)?;
                let entry_name = format!("layers/{layer_id}/tiles_{slug}.lz4");
                zip.start_file(entry_name.as_str(), stored).map_err(|e| {
                    EngineError::Io(format!("zip start '{entry_name}' failed: {e}"))
                })?;
                write_tile_channel_blob(&mut zip, records)
            };
            stream_layers(max_tiles, &mut write_channel)?;
        }

        let buf = zip
            .finish()
            .map_err(|e| EngineError::Io(format!("zip finish failed: {e}")))?;
        buf.into_inner()
            .map_err(|e| EngineError::Io(format!("zip flush failed: {e}")))
    })
}

/// Load a complete `.avpp` single-file document from disk (including decoded `preview.png`).
pub fn load_avpp(path: &Path) -> Result<AvppArchiveData, EngineError> {
    load_avpp_internal(path, true, ArchiveBudgets::default())
}

/// Load a complete `.avpp` single-file document enforcing explicit [`ArchiveBudgets`].
pub fn load_avpp_with_budgets(
    path: &Path,
    budgets: ArchiveBudgets,
) -> Result<AvppArchiveData, EngineError> {
    load_avpp_internal(path, true, budgets)
}

/// Load a `.avpp` document for engine restoration, validating `preview.png` framing/signature
/// without decoding unused preview thumbnail pixels.
pub fn load_avpp_for_engine(path: &Path) -> Result<AvppArchiveData, EngineError> {
    load_avpp_internal(path, false, ArchiveBudgets::default())
}

fn load_avpp_internal(
    path: &Path,
    decode_preview: bool,
    budgets: ArchiveBudgets,
) -> Result<AvppArchiveData, EngineError> {
    let file = File::open(path)
        .map_err(|e| EngineError::Io(format!("failed to open '{}': {e}", path.display())))?;
    let mut zip = ZipArchive::new(file).map_err(|e| {
        EngineError::Io(format!(
            "invalid .avpp ZIP archive '{}': {e}",
            path.display()
        ))
    })?;

    if zip.len() > budgets.max_entries {
        return Err(EngineError::Io(format!(
            ".avpp archive '{}' contains {} entries, exceeding limit {}",
            path.display(),
            zip.len(),
            budgets.max_entries
        )));
    }

    // Pre-scan archive central directory to enforce global declared uncompressed byte budget
    // BEFORE allocating or reading any large payload.
    let mut declared_total_bytes = 0u64;
    for i in 0..zip.len() {
        let entry = zip
            .by_index(i)
            .map_err(|e| EngineError::Io(format!("failed to inspect zip entry #{i}: {e}")))?;
        declared_total_bytes = declared_total_bytes
            .checked_add(entry.size())
            .ok_or_else(|| {
                EngineError::Io(format!(
                    ".avpp archive '{}' declared total size overflows u64",
                    path.display()
                ))
            })?;
        if declared_total_bytes > budgets.max_total_bytes {
            return Err(EngineError::Io(format!(
                ".avpp archive '{}' declared total size {declared_total_bytes} exceeds global budget {}",
                path.display(),
                budgets.max_total_bytes
            )));
        }
    }

    let mut remaining_total_bytes = budgets.max_total_bytes;

    let manifest_bytes = read_required_zip_entry(
        &mut zip,
        "manifest.json",
        budgets.max_json_entry_bytes,
        &mut remaining_total_bytes,
    )?;
    let raw_manifest: DocumentManifest = serde_json::from_slice(&manifest_bytes)
        .map_err(|e| EngineError::Io(format!("failed to parse manifest.json: {e}")))?;
    let manifest = migrate_manifest(raw_manifest)?;
    validate_manifest_with_limit(&manifest, budgets.max_layers)?;
    let max_tiles = max_tiles_for_dimensions(manifest.width, manifest.height)?;

    let (preview_width, preview_height, preview_rgba8_p3) = if decode_preview {
        let preview_bytes = read_required_zip_entry(
            &mut zip,
            "preview.png",
            budgets.max_entry_bytes,
            &mut remaining_total_bytes,
        )?;
        decode_png_rgba8(&preview_bytes)?
    } else {
        let mut entry = zip
            .by_name("preview.png")
            .map_err(|e| EngineError::Io(format!("missing or unreadable 'preview.png': {e}")))?;
        if entry.compression() != CompressionMethod::Stored {
            return Err(EngineError::Io(format!(
                "entry 'preview.png' uses unsupported ZIP compression {:?} (ADR-0006 requires STORE)",
                entry.compression()
            )));
        }
        let preview_size = entry.size();
        if preview_size > budgets.max_entry_bytes {
            return Err(EngineError::Io(format!(
                "entry 'preview.png' declared size {preview_size} exceeds limit {}",
                budgets.max_entry_bytes
            )));
        }
        if preview_size > remaining_total_bytes {
            return Err(EngineError::Io(format!(
                "entry 'preview.png' declared size {preview_size} exceeds remaining archive byte budget {remaining_total_bytes}"
            )));
        }
        remaining_total_bytes -= preview_size;
        let mut sig = [0u8; 8];
        entry
            .read_exact(&mut sig)
            .map_err(|e| EngineError::Io(format!("truncated 'preview.png': {e}")))?;
        if sig != PNG_SIGNATURE {
            return Err(EngineError::Io(
                "invalid preview.png signature inside .avpp archive".to_string(),
            ));
        }
        (0, 0, Vec::new())
    };

    let tray_bytes = read_required_zip_entry(
        &mut zip,
        "palette/mixing_tray.lz4",
        budgets.max_entry_bytes,
        &mut remaining_total_bytes,
    )?;
    let mixing_tray = decode_mixing_tray_blob(&tray_bytes)?;

    let mut layer_index_by_id: HashMap<u64, usize> = HashMap::with_capacity(manifest.layers.len());
    let mut layer_archives: Vec<LayerTileArchive> = Vec::with_capacity(manifest.layers.len());
    for (idx, info) in manifest.layers.iter().enumerate() {
        layer_index_by_id.insert(info.id, idx);
        layer_archives.push(LayerTileArchive {
            info: info.clone(),
            tiles: BTreeMap::new(),
        });
    }

    let mut seen_channel_entries: HashSet<(u64, SnapshotChannel)> = HashSet::new();
    for i in 0..zip.len() {
        let entry = zip
            .by_index(i)
            .map_err(|e| EngineError::Io(format!("failed to open zip entry #{i}: {e}")))?;
        let name = entry
            .name()
            .map_err(|e| EngineError::Io(format!("invalid UTF-8 zip entry name #{i}: {e}")))?
            .into_owned();
        if !name.starts_with("layers/") || name.ends_with('/') {
            continue;
        }
        let (layer_id, channel) = parse_layer_tile_entry_name(&name)?;
        let &layer_idx = layer_index_by_id.get(&layer_id).ok_or_else(|| {
            EngineError::Io(format!(
                "tile entry '{name}' references unknown layer id {layer_id}"
            ))
        })?;
        if !seen_channel_entries.insert((layer_id, channel)) {
            return Err(EngineError::Io(format!(
                "duplicate channel archive entry '{name}'"
            )));
        }
        let blob = read_zip_file_bounded(
            entry,
            &name,
            budgets.max_entry_bytes,
            &mut remaining_total_bytes,
        )?;
        decode_tile_channel_blob(
            &blob,
            channel,
            max_tiles,
            &mut layer_archives[layer_idx].tiles,
        )?;
    }

    migrate_legacy_fluid_full_tiles(&mut layer_archives)?;

    Ok(AvppArchiveData {
        manifest,
        preview_width,
        preview_height,
        preview_rgba8_p3,
        mixing_tray,
        layer_archives,
    })
}

/// Transparently upgrade legacy pre-Wave-2 32 KiB (`RGBA16F`) `FluidFull` tile payloads into the
/// compact 16 KiB (`RG16F`: `wet_m, evap_e`) `FluidFull` + 32 KiB (`2 x f32`: `free_w, cap_w`)
/// `FluidWaterF32` layout. Zero allocations and O(N) 4-byte prefix check on modern `.avpp` files.
fn migrate_legacy_fluid_full_tiles(
    layer_archives: &mut [LayerTileArchive],
) -> Result<(), EngineError> {
    let legacy_len = engine_media::LEGACY_FLUID_FULL_TILE_BYTES as usize;
    let rg16f_len = engine_media::FLUID_FULL_TILE_BYTES as usize;
    let water_f32_len = engine_media::FLUID_WATER_F32_TILE_BYTES as usize;

    let mut legacy_scratch: Vec<u8> = Vec::new();
    let mut rg16f_scratch: Vec<u8> = Vec::new();
    let mut water_f32_scratch: Vec<u8> = Vec::new();

    for layer in layer_archives {
        let legacy_tiles: Vec<u32> = layer
            .tiles
            .iter()
            .filter_map(|(&(ti, ch), lz4)| {
                if ch == SnapshotChannel::FluidFull && lz4.len() >= 4 {
                    let declared = u32::from_le_bytes([lz4[0], lz4[1], lz4[2], lz4[3]]) as usize;
                    if declared == legacy_len {
                        return Some(ti);
                    }
                }
                None
            })
            .collect();

        if legacy_tiles.is_empty() {
            continue;
        }
        if legacy_scratch.is_empty() {
            legacy_scratch.resize(legacy_len, 0);
            rg16f_scratch.resize(rg16f_len, 0);
            water_f32_scratch.resize(water_f32_len, 0);
        }

        for ti in legacy_tiles {
            let lz4 = layer
                .tiles
                .get(&(ti, SnapshotChannel::FluidFull))
                .expect("collected from layer.tiles");
            let written = lz4_flex::block::decompress_into(&lz4[4..], &mut legacy_scratch)
                .map_err(|e| {
                    EngineError::Io(format!(
                        "legacy FluidFull tile {ti} on layer {} lz4 decompress failed: {e}",
                        layer.info.id
                    ))
                })?;
            if written != legacy_len {
                return Err(EngineError::Io(format!(
                    "legacy FluidFull tile {ti} on layer {} decompressed {written} bytes, expected {legacy_len}",
                    layer.info.id
                )));
            }
            engine_media::split_legacy_fluid_full_tile(
                &legacy_scratch,
                &mut rg16f_scratch,
                &mut water_f32_scratch,
            );
            layer.tiles.insert(
                (ti, SnapshotChannel::FluidFull),
                compress_prepend_size_fast(&rg16f_scratch),
            );
            layer
                .tiles
                .entry((ti, SnapshotChannel::FluidWaterF32))
                .or_insert_with(|| compress_prepend_size_fast(&water_f32_scratch));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tile_channel_blob_framing_roundtrips_and_rejects_corruption() {
        let p1 = lz4_flex::compress_prepend_size(&[1u8; 4096]);
        let p2 = lz4_flex::compress_prepend_size(&[2u8; 4096]);
        let blob = encode_tile_channel_blob(&[(3, &p1), (42, &p2)]).expect("encode blob");
        assert_eq!(&blob[..4], b"AVPT");

        let mut decoded = BTreeMap::new();
        decode_tile_channel_blob(&blob, SnapshotChannel::DryRt, 1024, &mut decoded)
            .expect("decode blob");
        assert_eq!(decoded.len(), 2);
        assert_eq!(decoded[&(3, SnapshotChannel::DryRt)], p1);
        assert_eq!(decoded[&(42, SnapshotChannel::DryRt)], p2);

        // Out-of-range tile_idx (42 >= max_tiles 40) returns clean Err.
        assert!(
            decode_tile_channel_blob(&blob, SnapshotChannel::DryRt, 40, &mut BTreeMap::new())
                .is_err()
        );

        // Truncation, bad magic, inflated count, trailing bytes all return clean Err.
        assert!(decode_tile_channel_blob(
            &blob[..6],
            SnapshotChannel::DryRt,
            1024,
            &mut BTreeMap::new()
        )
        .is_err());
        assert!(decode_tile_channel_blob(
            &blob[..blob.len() - 1],
            SnapshotChannel::DryRt,
            1024,
            &mut BTreeMap::new()
        )
        .is_err());
        let mut bad_magic = blob.clone();
        bad_magic[0] = b'X';
        assert!(decode_tile_channel_blob(
            &bad_magic,
            SnapshotChannel::DryRt,
            1024,
            &mut BTreeMap::new()
        )
        .is_err());
        let mut trailing = blob.clone();
        trailing.push(0x99);
        assert!(decode_tile_channel_blob(
            &trailing,
            SnapshotChannel::DryRt,
            1024,
            &mut BTreeMap::new()
        )
        .is_err());
        let mut huge_count = vec![0u8; 8];
        huge_count[..4].copy_from_slice(b"AVPT");
        huge_count[4..8].copy_from_slice(&u32::MAX.to_le_bytes());
        assert!(decode_tile_channel_blob(
            &huge_count,
            SnapshotChannel::DryRt,
            1024,
            &mut BTreeMap::new()
        )
        .is_err());
    }

    #[test]
    fn mixing_tray_blob_roundtrips_and_rejects_corruption() {
        let tray = MixingTraySnapshot {
            width: 512,
            height: 512,
            pigment_set: PigmentSetKind::EarthBotanical,
            active_recipe: PigmentRecipe::single_slot(4, 0.72, 0.65),
            tray_lz4: lz4_flex::compress_prepend_size(&[9u8; 2048]),
        };
        let blob = encode_mixing_tray_blob(&tray).expect("encode tray");
        assert_eq!(&blob[..4], b"AVPM");
        let rt = decode_mixing_tray_blob(&blob).expect("decode tray");
        assert_eq!(rt, tray);

        assert!(decode_mixing_tray_blob(&blob[..10]).is_err());
        assert!(decode_mixing_tray_blob(&blob[..blob.len() - 1]).is_err());
        let mut bad = blob.clone();
        bad[4] = 99; // invalid version
        assert!(decode_mixing_tray_blob(&bad).is_err());
    }

    #[test]
    fn migrate_manifest_handles_versions_and_normalizes_legacy_numeric_defaults() {
        use engine_core::{
            CanvasSizePreset, LayerBlendMode, LayerInfo, LayerWetState, SupportKind,
        };

        let make_manifest = |schema_version: u32| DocumentManifest {
            schema_version,
            app_version: "0.2.0-beta.1".to_string(),
            canvas_preset: CanvasSizePreset::Canvas2K,
            width: 2048,
            height: 2048,
            px_per_mm: 0.0, // legacy/missing px_per_mm
            support_kind: SupportKind::ColdPressCotton,
            support_warmth: f32::NAN,
            support_seed: 0x51A7_E90D,
            pigment_set: PigmentSetKind::Classic14,
            custom_pigments: Vec::new(),
            active_layer_index: 0,
            layers: vec![LayerInfo {
                id: 1,
                name: "Capa 1".to_string(),
                visible: true,
                opacity: 1.5,
                locked: false,
                wet_state: LayerWetState::Dry,
                has_graphite: false,
                has_paint: false,
                has_mask: false,
                blend_mode: LayerBlendMode::Normal,
            }],
        };

        // schema_version == 0 is rejected as invalid/corrupt.
        assert!(migrate_manifest(make_manifest(0)).is_err());

        // schema_version > AVPP_SCHEMA_VERSION is rejected with explicit forward-version error.
        let future_err = migrate_manifest(make_manifest(AVPP_SCHEMA_VERSION + 1))
            .expect_err("newer schema version must fail");
        assert!(
            future_err.to_string().contains("newer"),
            "unexpected error: {future_err}"
        );

        // Current schema version normalizes non-positive px_per_mm, NaN warmth, and clamped opacity.
        let migrated = migrate_manifest(make_manifest(AVPP_SCHEMA_VERSION))
            .expect("current schema version must migrate cleanly");
        assert_eq!(migrated.schema_version, AVPP_SCHEMA_VERSION);
        assert!(
            (migrated.px_per_mm - CanvasSizePreset::Canvas2K.px_per_mm()).abs() < 1e-5,
            "px_per_mm should be filled from canvas_preset"
        );
        assert!(
            (migrated.support_warmth - SupportKind::ColdPressCotton.default_warmth()).abs() < 1e-5,
            "NaN support_warmth should normalize to support default"
        );
        assert!((migrated.layers[0].opacity - 1.0).abs() < 1e-5);
        validate_manifest(&migrated).expect("migrated manifest must pass validation");

        // v1 documents (pre masking fluid, ADR-0009) step up to the current schema unchanged.
        let from_v1 = migrate_manifest(make_manifest(1)).expect("v1 must migrate to current");
        assert_eq!(from_v1.schema_version, AVPP_SCHEMA_VERSION);
        assert_eq!(from_v1.layers.len(), 1);
        assert_eq!(from_v1.layers[0].id, 1);
        validate_manifest(&from_v1).expect("v1-migrated manifest must pass validation");
    }

    #[test]
    fn mixing_tray_blob_rejects_malicious_lz4_prefix() {
        let mut forged = Vec::new();
        forged.extend_from_slice(&(2u32 * 1024 * 1024 * 1024).to_le_bytes());
        forged.extend_from_slice(&[0u8; 8]);
        let tray = MixingTraySnapshot {
            width: 672,
            height: 672,
            pigment_set: PigmentSetKind::Classic14,
            active_recipe: PigmentRecipe::default(),
            tray_lz4: forged,
        };
        let blob = encode_mixing_tray_blob(&tray).expect("encode envelope");
        let err = decode_mixing_tray_blob(&blob).expect_err("2 GiB tray LZ4 prefix must fail");
        assert!(
            err.to_string().contains("exceeds limit"),
            "unexpected error: {err}"
        );
    }
}
