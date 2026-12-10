//! Native `.avpp` single-file ZIP `STORE` + LZ4 document persistence and Display P3 / sRGB
//! PNG (8/16-bit with embedded Display P3 ICC) + JPEG export (ADR-0006 & Issue #12).

use std::borrow::Cow;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs::{self, File, OpenOptions};
use std::io::{Cursor, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use engine_core::{
    display_p3_icc_profile, gamut_map_linear_p3_oklch, linear_p3_to_oklch, oklch_to_linear_p3,
    ColorP3, ExportFormat, Oklch, PigmentRecipe, PigmentSetKind, MAX_SLOT_BANKS,
};
use jpeg_rusturbo::{ChromaSubsampling, JpegEncoder};
use serde::{Deserialize, Serialize};
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipArchive, ZipWriter};

use crate::snapshot::{
    AvppArchiveData, DocumentManifest, LayerTileArchive, MixingTraySnapshot, SnapshotChannel,
};
use crate::EngineError;

/// Current `.avpp` document schema version (ADR-0006).
pub const AVPP_SCHEMA_VERSION: u32 = 1;
/// 4-byte binary magic prefix for `layers/<layer_id>/tiles_<channel>.lz4` channel blobs.
pub const AVPP_TILE_MAGIC: [u8; 4] = *b"AVPT";
/// 4-byte binary magic prefix for `palette/mixing_tray.lz4`.
pub const AVPP_TRAY_MAGIC: [u8; 4] = *b"AVPM";

const AVPP_TRAY_FORMAT_VERSION: u32 = 1;
const JPEG_EXPORT_QUALITY: u8 = 95;
const MAX_JSON_ENTRY_BYTES: u64 = 32 * 1024 * 1024;
const MAX_ARCHIVE_ENTRY_BYTES: u64 = 512 * 1024 * 1024;

static ATOMIC_TEMP_SEQ: AtomicU64 = AtomicU64::new(0);

/// Exact CIE D65 Linear Display P3 -> Linear sRGB transformation matrix
/// (`M_XYZ_to_sRGB * M_P3_to_XYZ`, rows sum to `1.000000000000`).
#[allow(clippy::excessive_precision)]
const LINEAR_P3_TO_LINEAR_SRGB: [[f64; 3]; 3] = [
    [1.224940176281, -0.224940176281, 0.0],
    [-0.042056954710, 1.042056954710, 0.0],
    [-0.019637554590, -0.078636045551, 1.098273600141],
];

/// Exact inverse CIE D65 Linear sRGB -> Linear Display P3 matrix (used for verification & gamut tests).
#[cfg(test)]
#[allow(clippy::excessive_precision)]
const LINEAR_SRGB_TO_LINEAR_P3: [[f64; 3]; 3] = [
    [0.822461968723, 0.177538031277, 0.0],
    [0.033194198856, 0.966805801144, 0.0],
    [0.017082630721, 0.072397440664, 0.910519928615],
];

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

fn write_atomic_with<F>(target: &Path, write_fn: F) -> Result<(), EngineError>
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
    Ok(())
}

fn write_bytes_atomic(target: &Path, bytes: &[u8]) -> Result<(), EngineError> {
    write_atomic_with(target, |mut file| {
        file.write_all(bytes)
            .map_err(|e| EngineError::Io(format!("failed to write '{}': {e}", target.display())))?;
        Ok(file)
    })
}

fn checked_rgba_len(width: u32, height: u32, bytes_per_pixel: usize) -> Result<usize, EngineError> {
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
        SnapshotChannel::FluidHalf => Ok("fluid_half".to_string()),
        SnapshotChannel::FluidFull => Ok("fluid_full".to_string()),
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
        "fluid_half" => Ok(SnapshotChannel::FluidHalf),
        "fluid_full" => Ok(SnapshotChannel::FluidFull),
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

fn encode_tile_channel_blob(tiles: &[(u32, &[u8])]) -> Result<Vec<u8>, EngineError> {
    let count = u32::try_from(tiles.len())
        .map_err(|_| EngineError::Io("tile count exceeds u32::MAX".to_string()))?;
    let total_payload: usize = tiles.iter().map(|(_, b)| b.len()).sum();
    let mut out = Vec::with_capacity(8 + tiles.len() * 8 + total_payload);
    out.extend_from_slice(&AVPP_TILE_MAGIC);
    out.extend_from_slice(&count.to_le_bytes());
    for &(tile_idx, lz4_bytes) in tiles {
        let len = u32::try_from(lz4_bytes.len())
            .map_err(|_| EngineError::Io("tile LZ4 payload exceeds u32::MAX".to_string()))?;
        out.extend_from_slice(&tile_idx.to_le_bytes());
        out.extend_from_slice(&len.to_le_bytes());
        out.extend_from_slice(lz4_bytes);
    }
    Ok(out)
}

fn decode_tile_channel_blob(
    bytes: &[u8],
    channel: SnapshotChannel,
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
        let payload_len = u32::from_le_bytes([
            bytes[offset + 4],
            bytes[offset + 5],
            bytes[offset + 6],
            bytes[offset + 7],
        ]) as usize;
        offset += 8;

        if payload_len == 0 {
            return Err(EngineError::Io(format!(
                "empty tile payload for tile {tile_idx} in {channel:?}"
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

        let key = (tile_idx, channel);
        if out_tiles.contains_key(&key) {
            return Err(EngineError::Io(format!(
                "duplicate tile entry for tile {tile_idx} in {channel:?}"
            )));
        }
        out_tiles.insert(key, bytes[offset..end].to_vec());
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
    Ok(MixingTraySnapshot {
        width: header.width,
        height: header.height,
        pigment_set: header.pigment_set,
        active_recipe: header.active_recipe,
        tray_lz4: bytes[header_end..total_end].to_vec(),
    })
}

fn read_zip_file_bounded<R: Read>(
    mut file: zip::read::ZipFile<'_, R>,
    entry_name: &str,
    max_bytes: u64,
) -> Result<Vec<u8>, EngineError> {
    if file.compression() != CompressionMethod::Stored {
        return Err(EngineError::Io(format!(
            "entry '{entry_name}' uses unsupported ZIP compression {:?} (ADR-0006 requires STORE)",
            file.compression()
        )));
    }
    let declared_size = file.size();
    if declared_size > max_bytes {
        return Err(EngineError::Io(format!(
            "entry '{entry_name}' declared size {declared_size} exceeds limit {max_bytes}"
        )));
    }
    let cap = (declared_size as usize).min(16 * 1024 * 1024);
    let mut out = Vec::with_capacity(cap);
    let mut limited = (&mut file).take(max_bytes.saturating_add(1));
    limited
        .read_to_end(&mut out)
        .map_err(|e| EngineError::Io(format!("failed to read '{entry_name}': {e}")))?;
    if out.len() as u64 > max_bytes {
        return Err(EngineError::Io(format!(
            "entry '{entry_name}' actual size exceeds limit {max_bytes}"
        )));
    }
    Ok(out)
}

fn read_required_zip_entry(
    zip: &mut ZipArchive<File>,
    entry_name: &str,
    max_bytes: u64,
) -> Result<Vec<u8>, EngineError> {
    let file = zip
        .by_name(entry_name)
        .map_err(|e| EngineError::Io(format!("missing or unreadable '{entry_name}': {e}")))?;
    read_zip_file_bounded(file, entry_name, max_bytes)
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

/// Encode Display P3 RGBA8 pixels into a PNG byte buffer with embedded Display P3 ICC profile.
pub fn encode_png_rgba8_display_p3(
    width: u32,
    height: u32,
    rgba8_p3: &[u8],
) -> Result<Vec<u8>, EngineError> {
    let expected = checked_rgba_len(width, height, 4)?;
    if rgba8_p3.len() != expected {
        return Err(EngineError::Io(format!(
            "Display P3 RGBA8 buffer size mismatch: expected {expected} bytes for {width}x{height}, got {}",
            rgba8_p3.len()
        )));
    }

    let icc = display_p3_icc_profile();
    let mut info = png::Info::with_size(width, height);
    info.color_type = png::ColorType::Rgba;
    info.bit_depth = png::BitDepth::Eight;
    info.icc_profile = Some(Cow::Owned(icc));

    let mut out = Vec::new();
    let mut encoder = png::Encoder::with_info(&mut out, info)
        .map_err(|e| EngineError::Io(format!("PNG8 Display P3 encoder init failed: {e}")))?;
    encoder.set_compression(png::Compression::Balanced);
    let mut writer = encoder
        .write_header()
        .map_err(|e| EngineError::Io(format!("PNG8 Display P3 header write failed: {e}")))?;
    writer
        .write_image_data(rgba8_p3)
        .map_err(|e| EngineError::Io(format!("PNG8 Display P3 image write failed: {e}")))?;
    writer
        .finish()
        .map_err(|e| EngineError::Io(format!("PNG8 Display P3 finish failed: {e}")))?;
    Ok(out)
}

/// Encode Display P3 RGBA16 (big-endian channel bytes) into a 16-bit PNG with embedded Display P3 ICC profile.
pub fn encode_png_rgba16_display_p3(
    width: u32,
    height: u32,
    rgba16_be_p3: &[u8],
) -> Result<Vec<u8>, EngineError> {
    let expected = checked_rgba_len(width, height, 8)?;
    if rgba16_be_p3.len() != expected {
        return Err(EngineError::Io(format!(
            "Display P3 RGBA16 buffer size mismatch: expected {expected} bytes for {width}x{height}, got {}",
            rgba16_be_p3.len()
        )));
    }

    let icc = display_p3_icc_profile();
    let mut info = png::Info::with_size(width, height);
    info.color_type = png::ColorType::Rgba;
    info.bit_depth = png::BitDepth::Sixteen;
    info.icc_profile = Some(Cow::Owned(icc));

    let mut out = Vec::new();
    let mut encoder = png::Encoder::with_info(&mut out, info)
        .map_err(|e| EngineError::Io(format!("PNG16 Display P3 encoder init failed: {e}")))?;
    encoder.set_compression(png::Compression::Balanced);
    let mut writer = encoder
        .write_header()
        .map_err(|e| EngineError::Io(format!("PNG16 Display P3 header write failed: {e}")))?;
    writer
        .write_image_data(rgba16_be_p3)
        .map_err(|e| EngineError::Io(format!("PNG16 Display P3 image write failed: {e}")))?;
    writer
        .finish()
        .map_err(|e| EngineError::Io(format!("PNG16 Display P3 finish failed: {e}")))?;
    Ok(out)
}

fn encode_png_rgba8_srgb(
    width: u32,
    height: u32,
    rgba8_srgb: &[u8],
) -> Result<Vec<u8>, EngineError> {
    let expected = checked_rgba_len(width, height, 4)?;
    if rgba8_srgb.len() != expected {
        return Err(EngineError::Io(format!(
            "sRGB RGBA8 buffer size mismatch: expected {expected} bytes for {width}x{height}, got {}",
            rgba8_srgb.len()
        )));
    }

    let mut out = Vec::new();
    let mut encoder = png::Encoder::new(&mut out, width, height);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    encoder.set_source_srgb(png::SrgbRenderingIntent::Perceptual);
    encoder.set_compression(png::Compression::Balanced);

    let mut writer = encoder
        .write_header()
        .map_err(|e| EngineError::Io(format!("PNG8 sRGB header write failed: {e}")))?;
    writer
        .write_image_data(rgba8_srgb)
        .map_err(|e| EngineError::Io(format!("PNG8 sRGB image write failed: {e}")))?;
    writer
        .finish()
        .map_err(|e| EngineError::Io(format!("PNG8 sRGB finish failed: {e}")))?;
    Ok(out)
}

fn validate_manifest(manifest: &DocumentManifest) -> Result<(), EngineError> {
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
    if !manifest.layers.is_empty() && manifest.active_layer_index >= manifest.layers.len() {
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
    Ok(())
}

/// Save a complete AVeryPersonalPainter document atomically to a single `.avpp` ZIP `STORE` file.
pub fn save_avpp_atomic(path: &Path, archive: &AvppArchiveData) -> Result<(), EngineError> {
    validate_manifest(&archive.manifest)?;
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

    // Prepare all in-memory payloads before touching disk so validation errors never create files.
    let manifest_bytes = serde_json::to_vec_pretty(&archive.manifest)
        .map_err(|e| EngineError::Io(format!("failed to serialize manifest.json: {e}")))?;
    let preview_png = encode_png_rgba8_display_p3(
        archive.preview_width,
        archive.preview_height,
        &archive.preview_rgba8_p3,
    )?;
    let tray_blob = encode_mixing_tray_blob(&archive.mixing_tray)?;

    // Build deterministic per-layer, per-channel binary tile blobs (`AVPT`).
    let mut channel_entries: Vec<(String, Vec<u8>)> = Vec::new();
    for layer in &archive.layer_archives {
        let mut by_channel: BTreeMap<SnapshotChannel, Vec<(u32, &[u8])>> = BTreeMap::new();
        for (&(tile_idx, channel), lz4_bytes) in &layer.tiles {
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
            let blob = encode_tile_channel_blob(&records)?;
            channel_entries.push((entry_name, blob));
        }
    }

    write_atomic_with(path, |file| {
        let mut zip = ZipWriter::new(file);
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

        for (entry_name, blob) in &channel_entries {
            zip.start_file(entry_name.as_str(), stored)
                .map_err(|e| EngineError::Io(format!("zip start '{entry_name}' failed: {e}")))?;
            zip.write_all(blob)
                .map_err(|e| EngineError::Io(format!("zip write '{entry_name}' failed: {e}")))?;
        }

        zip.finish()
            .map_err(|e| EngineError::Io(format!("zip finish failed: {e}")))
    })
}

/// Load a complete `.avpp` single-file document from disk.
pub fn load_avpp(path: &Path) -> Result<AvppArchiveData, EngineError> {
    let file = File::open(path)
        .map_err(|e| EngineError::Io(format!("failed to open '{}': {e}", path.display())))?;
    let mut zip = ZipArchive::new(file).map_err(|e| {
        EngineError::Io(format!(
            "invalid .avpp ZIP archive '{}': {e}",
            path.display()
        ))
    })?;

    let manifest_bytes = read_required_zip_entry(&mut zip, "manifest.json", MAX_JSON_ENTRY_BYTES)?;
    let manifest: DocumentManifest = serde_json::from_slice(&manifest_bytes)
        .map_err(|e| EngineError::Io(format!("failed to parse manifest.json: {e}")))?;
    validate_manifest(&manifest)?;

    let preview_bytes = read_required_zip_entry(&mut zip, "preview.png", MAX_ARCHIVE_ENTRY_BYTES)?;
    let (preview_width, preview_height, preview_rgba8_p3) = decode_png_rgba8(&preview_bytes)?;

    let tray_bytes =
        read_required_zip_entry(&mut zip, "palette/mixing_tray.lz4", MAX_ARCHIVE_ENTRY_BYTES)?;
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
        let blob = read_zip_file_bounded(entry, &name, MAX_ARCHIVE_ENTRY_BYTES)?;
        decode_tile_channel_blob(&blob, channel, &mut layer_archives[layer_idx].tiles)?;
    }

    Ok(AvppArchiveData {
        manifest,
        preview_width,
        preview_height,
        preview_rgba8_p3,
        mixing_tray,
        layer_archives,
    })
}

/// Convert Linear Display P3 to unclamped Linear sRGB via the exact D65 primary transform.
#[inline]
pub fn linear_p3_to_linear_srgb(c: ColorP3) -> [f32; 3] {
    let r = if c.r.is_finite() { c.r as f64 } else { 0.0 };
    let g = if c.g.is_finite() { c.g as f64 } else { 0.0 };
    let b = if c.b.is_finite() { c.b as f64 } else { 0.0 };
    [
        (LINEAR_P3_TO_LINEAR_SRGB[0][0] * r
            + LINEAR_P3_TO_LINEAR_SRGB[0][1] * g
            + LINEAR_P3_TO_LINEAR_SRGB[0][2] * b) as f32,
        (LINEAR_P3_TO_LINEAR_SRGB[1][0] * r
            + LINEAR_P3_TO_LINEAR_SRGB[1][1] * g
            + LINEAR_P3_TO_LINEAR_SRGB[1][2] * b) as f32,
        (LINEAR_P3_TO_LINEAR_SRGB[2][0] * r
            + LINEAR_P3_TO_LINEAR_SRGB[2][1] * g
            + LINEAR_P3_TO_LINEAR_SRGB[2][2] * b) as f32,
    ]
}

#[inline]
fn in_unit_rgb(rgb: [f32; 3]) -> bool {
    rgb[0].is_finite()
        && rgb[1].is_finite()
        && rgb[2].is_finite()
        && rgb[0] >= 0.0
        && rgb[1] >= 0.0
        && rgb[2] >= 0.0
        && rgb[0] <= 1.0
        && rgb[1] <= 1.0
        && rgb[2] <= 1.0
}

/// Convert Linear Display P3 into `[0, 1]^3` Linear sRGB with perceptual OKLCh chroma compression.
///
/// Colors already inside sRGB are converted exactly with zero distortion. Out-of-sRGB Display P3
/// colors (vivid reds, greens, cyans) preserve their perceptual OKLCh lightness `L` and hue `h`
/// while smoothly compressing chroma onto the sRGB gamut boundary.
pub fn gamut_map_linear_p3_to_linear_srgb_oklch(c: ColorP3) -> [f32; 3] {
    if !c.r.is_finite() || !c.g.is_finite() || !c.b.is_finite() {
        return [0.0, 0.0, 0.0];
    }

    let direct = linear_p3_to_linear_srgb(c);
    if in_unit_rgb(direct) {
        return direct;
    }

    let lch = linear_p3_to_oklch(c);
    if !lch.l.is_finite() || lch.l <= 0.0 {
        return [0.0, 0.0, 0.0];
    }
    if lch.l >= 1.0 {
        return [1.0, 1.0, 1.0];
    }

    let mut lo = 0.0f32;
    let mut hi = lch.c.max(0.0);
    for _ in 0..18 {
        let mid = 0.5 * (lo + hi);
        let probe_p3 = oklch_to_linear_p3(Oklch {
            l: lch.l,
            c: mid,
            h: lch.h,
        });
        let probe_srgb = linear_p3_to_linear_srgb(probe_p3);
        if in_unit_rgb(probe_srgb) {
            lo = mid;
        } else {
            hi = mid;
        }
    }

    let mapped_p3 = oklch_to_linear_p3(Oklch {
        l: lch.l,
        c: lo,
        h: lch.h,
    });
    let mapped_srgb = linear_p3_to_linear_srgb(mapped_p3);
    [
        mapped_srgb[0].clamp(0.0, 1.0),
        mapped_srgb[1].clamp(0.0, 1.0),
        mapped_srgb[2].clamp(0.0, 1.0),
    ]
}

#[inline]
fn srgb_oetf_f64(linear: f64) -> f64 {
    let x = if linear.is_finite() {
        linear.clamp(0.0, 1.0)
    } else {
        0.0
    };
    if x <= 0.003_130_8 {
        12.92 * x
    } else {
        1.055 * x.powf(1.0 / 2.4) - 0.055
    }
}

#[inline]
fn unit_f32_to_u8(v: f32) -> u8 {
    let x = if v.is_finite() {
        v.clamp(0.0, 1.0)
    } else {
        0.0
    };
    (x * 255.0 + 0.5) as u8
}

#[inline]
fn linear_to_oetf_u8(v: f32) -> u8 {
    (srgb_oetf_f64(v as f64) * 255.0).round().clamp(0.0, 255.0) as u8
}

#[inline]
fn linear_to_oetf_u16(v: f32) -> u16 {
    (srgb_oetf_f64(v as f64) * 65535.0)
        .round()
        .clamp(0.0, 65535.0) as u16
}

#[inline]
fn unit_f32_to_u16(v: f32) -> u16 {
    let x = if v.is_finite() {
        (v as f64).clamp(0.0, 1.0)
    } else {
        0.0
    };
    (x * 65535.0).round().clamp(0.0, 65535.0) as u16
}

/// Export Linear Display P3 RGBA16F/f32 canvas pixels (`width * height * 4` linear f32)
/// to PNG (8/16-bit Display P3 with ICC or perceptual OKLCh->sRGB) or JPEG (Display P3 / sRGB).
pub fn export_linear_p3_image(
    path: &Path,
    width: u32,
    height: u32,
    linear_p3_rgba: &[f32],
    format: ExportFormat,
) -> Result<(), EngineError> {
    let expected_floats = checked_rgba_len(width, height, 4)?;
    if linear_p3_rgba.len() != expected_floats {
        return Err(EngineError::Io(format!(
            "linear_p3_rgba buffer size mismatch: expected {expected_floats} floats for {width}x{height}, got {}",
            linear_p3_rgba.len()
        )));
    }
    let pixel_count = (width as usize) * (height as usize);
    let (pixels, _) = linear_p3_rgba.as_chunks::<4>();

    let encoded = match format {
        ExportFormat::Png8DisplayP3 => {
            let mut rgba8 = Vec::with_capacity(pixel_count * 4);
            for px in pixels {
                let p3 = gamut_map_linear_p3_oklch(ColorP3 {
                    r: px[0],
                    g: px[1],
                    b: px[2],
                });
                rgba8.push(linear_to_oetf_u8(p3.r));
                rgba8.push(linear_to_oetf_u8(p3.g));
                rgba8.push(linear_to_oetf_u8(p3.b));
                rgba8.push(unit_f32_to_u8(px[3]));
            }
            encode_png_rgba8_display_p3(width, height, &rgba8)?
        }
        ExportFormat::Png16DisplayP3 => {
            let mut rgba16_be = Vec::with_capacity(pixel_count * 8);
            for px in pixels {
                let p3 = gamut_map_linear_p3_oklch(ColorP3 {
                    r: px[0],
                    g: px[1],
                    b: px[2],
                });
                rgba16_be.extend_from_slice(&linear_to_oetf_u16(p3.r).to_be_bytes());
                rgba16_be.extend_from_slice(&linear_to_oetf_u16(p3.g).to_be_bytes());
                rgba16_be.extend_from_slice(&linear_to_oetf_u16(p3.b).to_be_bytes());
                rgba16_be.extend_from_slice(&unit_f32_to_u16(px[3]).to_be_bytes());
            }
            encode_png_rgba16_display_p3(width, height, &rgba16_be)?
        }
        ExportFormat::Png8Srgb => {
            let mut rgba8 = Vec::with_capacity(pixel_count * 4);
            for px in pixels {
                let srgb = gamut_map_linear_p3_to_linear_srgb_oklch(ColorP3 {
                    r: px[0],
                    g: px[1],
                    b: px[2],
                });
                rgba8.push(linear_to_oetf_u8(srgb[0]));
                rgba8.push(linear_to_oetf_u8(srgb[1]));
                rgba8.push(linear_to_oetf_u8(srgb[2]));
                rgba8.push(unit_f32_to_u8(px[3]));
            }
            encode_png_rgba8_srgb(width, height, &rgba8)?
        }
        ExportFormat::JpegDisplayP3 => {
            let mut rgb8 = Vec::with_capacity(pixel_count * 3);
            for px in pixels {
                let p3 = gamut_map_linear_p3_oklch(ColorP3 {
                    r: px[0],
                    g: px[1],
                    b: px[2],
                });
                rgb8.push(linear_to_oetf_u8(p3.r));
                rgb8.push(linear_to_oetf_u8(p3.g));
                rgb8.push(linear_to_oetf_u8(p3.b));
            }
            let mut jpeg_bytes = Vec::new();
            let mut enc = JpegEncoder::new_with_quality(&mut jpeg_bytes, JPEG_EXPORT_QUALITY);
            enc.set_subsampling(ChromaSubsampling::Yuv444);
            enc.set_icc_profile(Some(display_p3_icc_profile()));
            enc.encode_rgb(&rgb8, width, height)
                .map_err(|e| EngineError::Io(format!("JPEG Display P3 encode failed: {e}")))?;
            jpeg_bytes
        }
        ExportFormat::JpegSrgb => {
            let mut rgb8 = Vec::with_capacity(pixel_count * 3);
            for px in pixels {
                let srgb = gamut_map_linear_p3_to_linear_srgb_oklch(ColorP3 {
                    r: px[0],
                    g: px[1],
                    b: px[2],
                });
                rgb8.push(linear_to_oetf_u8(srgb[0]));
                rgb8.push(linear_to_oetf_u8(srgb[1]));
                rgb8.push(linear_to_oetf_u8(srgb[2]));
            }
            let mut jpeg_bytes = Vec::new();
            let mut enc = JpegEncoder::new_with_quality(&mut jpeg_bytes, JPEG_EXPORT_QUALITY);
            enc.set_subsampling(ChromaSubsampling::Yuv444);
            enc.encode_rgb(&rgb8, width, height)
                .map_err(|e| EngineError::Io(format!("JPEG sRGB encode failed: {e}")))?;
            jpeg_bytes
        }
    };

    write_bytes_atomic(path, &encoded)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn linear_srgb_to_linear_p3(rgb: [f32; 3]) -> ColorP3 {
        let r = rgb[0] as f64;
        let g = rgb[1] as f64;
        let b = rgb[2] as f64;
        ColorP3 {
            r: (LINEAR_SRGB_TO_LINEAR_P3[0][0] * r
                + LINEAR_SRGB_TO_LINEAR_P3[0][1] * g
                + LINEAR_SRGB_TO_LINEAR_P3[0][2] * b) as f32,
            g: (LINEAR_SRGB_TO_LINEAR_P3[1][0] * r
                + LINEAR_SRGB_TO_LINEAR_P3[1][1] * g
                + LINEAR_SRGB_TO_LINEAR_P3[1][2] * b) as f32,
            b: (LINEAR_SRGB_TO_LINEAR_P3[2][0] * r
                + LINEAR_SRGB_TO_LINEAR_P3[2][1] * g
                + LINEAR_SRGB_TO_LINEAR_P3[2][2] * b) as f32,
        }
    }

    #[test]
    fn encode_png_rgba8_display_p3_embeds_exact_icc_and_decodes_losslessly() {
        let width = 8u32;
        let height = 4u32;
        let mut rgba = Vec::with_capacity((width * height * 4) as usize);
        for y in 0..height {
            for x in 0..width {
                rgba.extend_from_slice(&[(x * 32) as u8, (y * 64) as u8, 200, 255]);
            }
        }

        let png_bytes =
            encode_png_rgba8_display_p3(width, height, &rgba).expect("encode Display P3 PNG8");
        assert_eq!(&png_bytes[..8], &[137, 80, 78, 71, 13, 10, 26, 10]);

        let decoder = png::Decoder::new(Cursor::new(&png_bytes));
        let mut reader = decoder.read_info().expect("read png header");
        let icc = reader
            .info()
            .icc_profile
            .as_deref()
            .expect("Display P3 iCCP chunk must be present");
        assert_eq!(icc, display_p3_icc_profile().as_slice());
        assert_eq!(reader.info().color_type, png::ColorType::Rgba);
        assert_eq!(reader.info().bit_depth, png::BitDepth::Eight);

        let mut decoded = vec![0u8; reader.output_buffer_size().unwrap()];
        let out = reader.next_frame(&mut decoded).expect("decode pixels");
        assert_eq!(&decoded[..out.buffer_size()], rgba.as_slice());
    }

    #[test]
    fn oklch_srgb_gamut_mapping_preserves_in_gamut_and_hue_for_p3_primaries() {
        // Neutrals and D65 white map identically to sRGB.
        for v in [0.0f32, 0.18, 0.5, 1.0] {
            let mapped = gamut_map_linear_p3_to_linear_srgb_oklch(ColorP3 { r: v, g: v, b: v });
            for ch in mapped {
                assert!(
                    (ch - v).abs() < 1e-5,
                    "neutral {v} drifted to {mapped:?} in sRGB"
                );
            }
        }

        // Vivid out-of-sRGB Display P3 colors preserve lightness and hue while reducing chroma.
        let wide_gamut_p3 = [
            ColorP3 {
                r: 1.0,
                g: 0.0,
                b: 0.0,
            },
            ColorP3 {
                r: 0.0,
                g: 1.0,
                b: 0.0,
            },
            ColorP3 {
                r: 0.0,
                g: 0.85,
                b: 0.90,
            },
            ColorP3 {
                r: 0.96,
                g: 0.12,
                b: 0.72,
            },
        ];
        for p3 in wide_gamut_p3 {
            let direct = linear_p3_to_linear_srgb(p3);
            assert!(
                !in_unit_rgb(direct),
                "test fixture {p3:?} should be out-of-sRGB (direct={direct:?})"
            );

            let mapped_srgb = gamut_map_linear_p3_to_linear_srgb_oklch(p3);
            assert!(in_unit_rgb(mapped_srgb), "mapped={mapped_srgb:?}");

            let orig_lch = linear_p3_to_oklch(p3);
            let mapped_lch = linear_p3_to_oklch(linear_srgb_to_linear_p3(mapped_srgb));
            assert!(
                (mapped_lch.l - orig_lch.l).abs() < 1e-3,
                "lightness shifted for {p3:?}: orig={}, mapped={}",
                orig_lch.l,
                mapped_lch.l
            );
            let mut dh = (mapped_lch.h - orig_lch.h).abs();
            if dh > core::f32::consts::PI {
                dh = core::f32::consts::TAU - dh;
            }
            assert!(
                dh < 2e-3,
                "OKLCh hue shifted for {p3:?}: dh={dh} rad (orig={}, mapped={})",
                orig_lch.h,
                mapped_lch.h
            );
            assert!(
                mapped_lch.c > 0.0 && mapped_lch.c < orig_lch.c,
                "chroma should compress smoothly inside sRGB: orig={}, mapped={}",
                orig_lch.c,
                mapped_lch.c
            );
        }

        // Non-finite pixels never produce NaN/Inf.
        let safe = gamut_map_linear_p3_to_linear_srgb_oklch(ColorP3 {
            r: f32::NAN,
            g: f32::INFINITY,
            b: -f32::INFINITY,
        });
        assert!(in_unit_rgb(safe));
    }

    #[test]
    fn tile_channel_blob_framing_roundtrips_and_rejects_corruption() {
        let p1 = lz4_flex::compress_prepend_size(&[1u8; 4096]);
        let p2 = lz4_flex::compress_prepend_size(&[2u8; 4096]);
        let blob = encode_tile_channel_blob(&[(3, &p1), (42, &p2)]).expect("encode blob");
        assert_eq!(&blob[..4], b"AVPT");

        let mut decoded = BTreeMap::new();
        decode_tile_channel_blob(&blob, SnapshotChannel::DryRt, &mut decoded).expect("decode blob");
        assert_eq!(decoded.len(), 2);
        assert_eq!(decoded[&(3, SnapshotChannel::DryRt)], p1);
        assert_eq!(decoded[&(42, SnapshotChannel::DryRt)], p2);

        // Truncation, bad magic, inflated count, trailing bytes all return clean Err.
        assert!(
            decode_tile_channel_blob(&blob[..6], SnapshotChannel::DryRt, &mut BTreeMap::new())
                .is_err()
        );
        assert!(decode_tile_channel_blob(
            &blob[..blob.len() - 1],
            SnapshotChannel::DryRt,
            &mut BTreeMap::new()
        )
        .is_err());
        let mut bad_magic = blob.clone();
        bad_magic[0] = b'X';
        assert!(
            decode_tile_channel_blob(&bad_magic, SnapshotChannel::DryRt, &mut BTreeMap::new())
                .is_err()
        );
        let mut trailing = blob.clone();
        trailing.push(0x99);
        assert!(
            decode_tile_channel_blob(&trailing, SnapshotChannel::DryRt, &mut BTreeMap::new())
                .is_err()
        );
        let mut huge_count = vec![0u8; 8];
        huge_count[..4].copy_from_slice(b"AVPT");
        huge_count[4..8].copy_from_slice(&u32::MAX.to_le_bytes());
        assert!(decode_tile_channel_blob(
            &huge_count,
            SnapshotChannel::DryRt,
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
}
