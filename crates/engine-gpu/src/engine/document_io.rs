//! Native `.avpp` save/load (atomic save + transactional load) and Display P3 / sRGB image export.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::io::BufWriter;
use std::path::Path;
use std::sync::Arc;

use engine_core::{
    CustomPigmentEntry, ExportFormat, LayerWetState, ProceduralColdPressSupport, SupportDescriptor,
    SUPPORT_TEXTURE_SIZE,
};
use engine_media::tile_pool::MAX_DRY_RT_CAPACITY_TILES;
use engine_media::{
    CeramicMixingTray, MediumModule, SupportGpuResources, TileChannelKind, WatercolorSimParams,
    MIXING_TRAY_SIZE, TILE_FLAG_ACTIVE_WET,
};

use crate::document::write_atomic_with;
use crate::engine::stroke_undo::{
    conc_bank_has_nonzero_pigment, conc_bank_lz4_has_nonzero_pigment, zero_conc_bank_lz4,
};
use crate::engine::{LayerState, PagedLayerArchive};
use crate::export::{
    choose_ora_composite_op_sparse, encode_png_rgba8_srgb_bytes, mapped_f16_p3_tiles_to_srgb_rgb16,
    mapped_f16_p3_to_srgb_rgb16_into, ora_stack_xml, thumbnail_rgba8_from_rgb16, OraCompositeOp,
    OraExportReport, OraLayerEntry, OraZipWriter, SparseRgb16Tiles, ORA_THUMBNAIL_MAX_SIDE,
};
use crate::history::expected_raw_tile_bytes;
use crate::layer_stack::LayerStack;
use crate::snapshot::{
    AvppArchiveData, DocumentManifest, LayerTileArchive, MixingTraySnapshot, SnapshotChannel,
    MAX_SNAPSHOT_TILE_BYTES,
};
use crate::stroke_undo::{from_snapshot_channel, to_snapshot_channel};
use crate::{EngineError, RenderMode, WatercolorEngine};

fn estimate_archive_layer_gpu_vram(tiles: &BTreeMap<(u32, SnapshotChannel), Vec<u8>>) -> u64 {
    let mut bytes = 0u64;
    for &(_, ch) in tiles.keys() {
        bytes += match ch {
            SnapshotChannel::DryRt => 131_072,
            // Double-buffered RG16F FluidFull (16 KiB * 2).
            SnapshotChannel::FluidFull => 32_768,
            // Double-buffered 2 x f32 FluidWaterF32 (32 KiB * 2).
            SnapshotChannel::FluidWaterF32 => 65_536,
            // Double-buffered WetBank (32 KiB * 2).
            SnapshotChannel::WetBank(_) => 65_536,
            SnapshotChannel::SettledBank(_) => 32_768,
            // Double-buffered FluidHalf (8 KiB * 2).
            SnapshotChannel::FluidHalf => 16_384,
            SnapshotChannel::Graphite => 16_384,
            SnapshotChannel::Mask => 4_096,
        };
    }
    bytes
}

fn stream_tile_pairs_by_channel<F>(
    layer_id: u64,
    pairs: &[((u32, TileChannelKind), Vec<u8>)],
    write_channel: &mut F,
) -> Result<(), EngineError>
where
    F: FnMut(u64, SnapshotChannel, &[(u32, &[u8])]) -> Result<(), EngineError> + ?Sized,
{
    let mut by_channel: BTreeMap<SnapshotChannel, Vec<(u32, &[u8])>> = BTreeMap::new();
    for ((tile_idx, ch), lz4_bytes) in pairs {
        if lz4_bytes.is_empty() {
            continue;
        }
        by_channel
            .entry(to_snapshot_channel(*ch))
            .or_default()
            .push((*tile_idx, lz4_bytes.as_slice()));
    }
    for (channel, mut records) in by_channel {
        records.sort_unstable_by_key(|(tile_idx, _)| *tile_idx);
        write_channel(layer_id, channel, &records)?;
    }
    Ok(())
}

impl WatercolorEngine {
    /// Save the document atomically to `.avpp`, streaming one layer at a time directly into the
    /// ZIP writer (borrowing paginated layers with zero clone and freeing each resident layer's
    /// captured tiles before capturing the next — eliminating 2x-3x peak RAM spikes).
    pub fn save_avpp(&mut self, path: &Path) -> Result<(), EngineError> {
        self.flush_pending_dabs_on_active();
        self.finalize_active_stroke_undo();
        self.commit_mixing_tray_stroke();

        let (cw, ch) = self.config.canvas_preset.dimensions();
        let max_dim = cw.max(ch).max(1) as f32;
        let preview_w = ((cw as f32 / max_dim) * 512.0).round().max(64.0) as u32;
        let preview_h = ((ch as f32 / max_dim) * 512.0).round().max(64.0) as u32;
        let preview_rgba8_p3 = {
            let mut eng = self.enter_studio_paper_guard();
            eng.composite_active_dirty_internal(true);
            eng.render_to_rgba8_display_p3(preview_w, preview_h)?
        };

        let custom_pigments: Vec<CustomPigmentEntry> = self
            .custom_pigments
            .iter()
            .filter_map(Clone::clone)
            .collect();

        let manifest = DocumentManifest {
            schema_version: crate::document::AVPP_SCHEMA_VERSION,
            app_version: env!("CARGO_PKG_VERSION").to_string(),
            canvas_preset: self.config.canvas_preset,
            width: cw,
            height: ch,
            px_per_mm: self.config.canvas_preset.px_per_mm(),
            support_kind: self.support_kind,
            support_warmth: self.support_warmth,
            support_seed: self.config.paper_seed,
            pigment_set: self.pigment_set,
            custom_pigments,
            active_layer_index: self.layers.active_index(),
            layers: self.layers.iter().map(LayerState::info).collect(),
        };

        let tray_lz4 = self.capture_tray_lz4_cached().to_vec();
        let mixing_tray = MixingTraySnapshot {
            width: MIXING_TRAY_SIZE,
            height: MIXING_TRAY_SIZE,
            pigment_set: self.pigment_set,
            active_recipe: self.brush.recipe,
            tray_lz4,
        };

        let gpu = &self.gpu;
        let layers = &self.layers;
        crate::document::save_avpp_streaming_atomic(
            path,
            &manifest,
            preview_w,
            preview_h,
            &preview_rgba8_p3,
            &mixing_tray,
            |_max_tiles, write_channel| {
                for layer in layers {
                    if let Some(paged) = layer.paged_out.as_ref() {
                        stream_tile_pairs_by_channel(layer.id, &paged.tiles_lz4, write_channel)?;
                    } else {
                        let lz4_tiles = layer
                            .medium
                            .tile_pool()
                            .capture_layer_tile_lz4(&gpu.device, &gpu.queue);
                        stream_tile_pairs_by_channel(layer.id, &lz4_tiles, write_channel)?;
                    }
                }
                Ok(())
            },
        )
    }

    /// Capture the complete document (manifest, optional 512px preview, tray, lossless layer tiles)
    /// in memory. Time-lapse replay passes `include_preview = false` to skip the unused GPU preview
    /// render and readback.
    pub(crate) fn capture_archive_data_internal(
        &mut self,
        include_preview: bool,
    ) -> Result<AvppArchiveData, EngineError> {
        self.flush_pending_dabs_on_active();
        self.finalize_active_stroke_undo();
        self.commit_mixing_tray_stroke();

        let (cw, ch) = self.config.canvas_preset.dimensions();
        let (preview_w, preview_h, preview_rgba8_p3) = if include_preview {
            let max_dim = cw.max(ch).max(1) as f32;
            let pw = ((cw as f32 / max_dim) * 512.0).round().max(64.0) as u32;
            let ph = ((ch as f32 / max_dim) * 512.0).round().max(64.0) as u32;
            let bytes = {
                let mut eng = self.enter_studio_paper_guard();
                eng.composite_active_dirty_internal(true);
                eng.render_to_rgba8_display_p3(pw, ph)?
            };
            (pw, ph, bytes)
        } else {
            (0, 0, Vec::new())
        };

        let custom_pigments: Vec<CustomPigmentEntry> = self
            .custom_pigments
            .iter()
            .filter_map(Clone::clone)
            .collect();

        let manifest = DocumentManifest {
            schema_version: crate::document::AVPP_SCHEMA_VERSION,
            app_version: env!("CARGO_PKG_VERSION").to_string(),
            canvas_preset: self.config.canvas_preset,
            width: cw,
            height: ch,
            px_per_mm: self.config.canvas_preset.px_per_mm(),
            support_kind: self.support_kind,
            support_warmth: self.support_warmth,
            support_seed: self.config.paper_seed,
            pigment_set: self.pigment_set,
            custom_pigments,
            active_layer_index: self.layers.active_index(),
            layers: self.layers.iter().map(LayerState::info).collect(),
        };

        let tray_lz4 = self.capture_tray_lz4_cached().to_vec();
        let mixing_tray = MixingTraySnapshot {
            width: MIXING_TRAY_SIZE,
            height: MIXING_TRAY_SIZE,
            pigment_set: self.pigment_set,
            active_recipe: self.brush.recipe,
            tray_lz4,
        };

        let mut layer_archives = Vec::with_capacity(self.layers.len());
        for layer in &self.layers {
            let mut tiles = BTreeMap::new();
            if let Some(paged) = layer.paged_out.as_ref() {
                // Paginated inactive layers already hold lossless LZ4 tiles in RAM — zero GPU page-in needed!
                for ((ti, ch), lz4_bytes) in &paged.tiles_lz4 {
                    tiles.insert((*ti, to_snapshot_channel(*ch)), lz4_bytes.clone());
                }
            } else {
                let lz4_tiles = layer
                    .medium
                    .tile_pool()
                    .capture_layer_tile_lz4(&self.gpu.device, &self.gpu.queue);
                for ((ti, ch), lz4_bytes) in lz4_tiles {
                    tiles.insert((ti, to_snapshot_channel(ch)), lz4_bytes);
                }
            }
            layer_archives.push(LayerTileArchive {
                info: layer.info(),
                tiles,
            });
        }

        let archive = AvppArchiveData {
            manifest,
            preview_width: preview_w,
            preview_height: preview_h,
            preview_rgba8_p3,
            mixing_tray,
            layer_archives,
        };
        Ok(archive)
    }

    /// Transactionally load an `.avpp` document from `path`.
    ///
    /// Decodes and validates the entire archive, custom pigments, mixing tray LZ4 buffer, and all
    /// sparse layer tile pools into local temporaries FIRST, and ONLY swaps into `self` once every
    /// fallible step succeeds. On any error, the previously open document, layers, tray, and undo
    /// history remain completely intact and renderable.
    pub fn load_avpp(&mut self, path: &Path) -> Result<(), EngineError> {
        let archive = crate::document::load_avpp_for_engine(path)?;
        self.apply_archive_data(archive)
    }

    /// Transactionally replace the open document with an already decoded archive.
    pub(crate) fn apply_archive_data(
        &mut self,
        archive: AvppArchiveData,
    ) -> Result<(), EngineError> {
        let m = &archive.manifest;
        if let engine_core::CanvasSizePreset::Custom { width, height } = m.canvas_preset {
            engine_core::validate_custom_canvas_dimensions(width, height).map_err(|e| {
                EngineError::Io(format!(
                    "invalid custom canvas dimensions {width}x{height}: {e}"
                ))
            })?;
        }

        // 1. Strictly validate custom `+` pigments (slots 14..=15) without mutating `self`.
        let mut new_custom_pigments: [Option<CustomPigmentEntry>; 2] = [None, None];
        for cp in &m.custom_pigments {
            let idx = match cp.slot {
                crate::document::CUSTOM_PIGMENT_SLOT_MIN => 0usize,
                crate::document::CUSTOM_PIGMENT_SLOT_MAX => 1usize,
                other => {
                    return Err(EngineError::Io(format!(
                        "invalid custom pigment slot {other} in .avpp manifest (expected 14 or 15)"
                    )));
                }
            };
            if new_custom_pigments[idx].is_some() {
                return Err(EngineError::Io(format!(
                    "duplicate custom pigment slot {} in .avpp manifest",
                    cp.slot
                )));
            }
            new_custom_pigments[idx] = Some(cp.clone());
        }

        // 2. Decode & validate ceramic mixing tray LZ4 purely on CPU without touching GPU tray buffers.
        let decoded_tray = CeramicMixingTray::decode_lz4_snapshot(&archive.mixing_tray.tray_lz4)
            .map_err(EngineError::Io)?;

        // 3. Prepare local support GPU resources without mutating cached GPU uniforms yet.
        let (cw, ch) = m.canvas_preset.dimensions();
        let support_warmth = if m.support_warmth.is_finite() {
            m.support_warmth.clamp(0.0, 1.0)
        } else {
            m.support_kind.default_warmth()
        };
        let support_desc = SupportDescriptor::for_kind(
            m.support_kind,
            m.canvas_preset.px_per_mm(),
            support_warmth,
            m.support_seed,
        );
        let support_key = (m.support_kind, m.support_seed);
        let (new_support_gpu, support_was_cached) = if let Some(cached) =
            self.support_cache.get(&support_key)
        {
            (Arc::clone(cached), true)
        } else {
            let support_map =
                ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, support_desc.clone());
            let uploaded = Arc::new(SupportGpuResources::upload(
                &self.gpu.device,
                &self.gpu.queue,
                &support_map,
            ));
            (uploaded, false)
        };

        // 4. Build all restored layers: keep active + within-budget visible inactive layers on GPU,
        //    and populate hidden or over-budget inactive layers directly as `PagedLayerArchive`
        //    after parallel bounded CPU LZ4 validation (zero GPU upload-then-readback round-trip!).
        let load_sim_params = WatercolorSimParams {
            drying_rate: self.drying_speed,
            gravity: [self.gravity.x, self.gravity.y],
            paper_px_per_mm: m.canvas_preset.px_per_mm(),
            paper_seed: m.support_seed as u32,
            ..WatercolorSimParams::default()
        };
        let (gw, gh) = engine_media::tile_grid_dims(cw, ch);
        let total_tiles = gw.saturating_mul(gh);
        let active_layer_idx = m.active_layer_index;
        let active_recipe = archive.mixing_tray.active_recipe;
        let mut restored_layers = Vec::with_capacity(archive.layer_archives.len());
        let mut restored_wet_pigment_tiles: HashMap<u64, HashSet<u32>> = HashMap::new();
        let zero_bank_lz4 = zero_conc_bank_lz4();
        let mut inactive_vram_used = 0u64;
        let mut max_id = 0u64;

        for (layer_idx, la) in archive.layer_archives.into_iter().enumerate() {
            max_id = max_id.max(la.info.id);
            let mut layer = self.create_layer_with_params(
                la.info.id,
                la.info.name.clone(),
                (cw, ch),
                Arc::clone(&new_support_gpu),
                load_sim_params,
                active_recipe,
            );
            layer.visible = la.info.visible;
            layer.opacity = if la.info.opacity.is_finite() {
                la.info.opacity.clamp(0.0, 1.0)
            } else {
                1.0
            };
            layer.locked = la.info.locked;
            layer.blend_mode = la.info.blend_mode;

            let is_active = layer_idx == active_layer_idx;
            let has_bank3_tiles = la.tiles.keys().any(|&(_, ch)| {
                matches!(
                    ch,
                    SnapshotChannel::WetBank(3) | SnapshotChannel::SettledBank(3)
                )
            });
            if has_bank3_tiles {
                layer.custom_slots_dirty_mask = 0b11;
            }

            let est_vram = estimate_archive_layer_gpu_vram(&la.tiles);
            let load_directly_paged = !is_active
                && !la.tiles.is_empty()
                && (!layer.visible
                    || inactive_vram_used.saturating_add(est_vram)
                        > self.inactive_layer_vram_budget_bytes);

            if load_directly_paged {
                // Validate every tile boundedly on CPU (preserving 100% transactional rollback)
                // and build `PagedLayerArchive` + `wet_pigment_tiles` in a single pass.
                let mut dry_rt_count = 0u32;
                let mut has_any_wet = false;
                let mut has_graphite = false;
                let mut has_paint = false;
                let mut has_mask = false;
                let mut active_wet_tiles: HashSet<u32> = HashSet::new();
                let mut non_empty_set: HashSet<u32> = HashSet::new();
                let mut compressed_bytes = 0u64;

                for (&(ti, ch), lz4) in &la.tiles {
                    if ti >= total_tiles {
                        return Err(EngineError::Io(format!(
                            "tile_idx {ti} out of bounds for layer tile grid (len {total_tiles})"
                        )));
                    }
                    non_empty_set.insert(ti);
                    compressed_bytes = compressed_bytes.saturating_add(lz4.len() as u64);
                    match ch {
                        SnapshotChannel::DryRt => {
                            dry_rt_count += 1;
                            has_paint = true;
                        }
                        SnapshotChannel::Graphite => {
                            has_graphite = true;
                        }
                        SnapshotChannel::SettledBank(_) => {
                            has_paint = true;
                        }
                        SnapshotChannel::FluidFull
                        | SnapshotChannel::FluidWaterF32
                        | SnapshotChannel::FluidHalf
                        | SnapshotChannel::WetBank(_) => {
                            has_any_wet = true;
                            has_paint = true;
                            active_wet_tiles.insert(ti);
                        }
                        SnapshotChannel::Mask => {
                            has_mask = true;
                        }
                    }
                }
                if dry_rt_count > MAX_DRY_RT_CAPACITY_TILES {
                    return Err(EngineError::Io(format!(
                        "layer archive requires {dry_rt_count} DryRt tiles, exceeding pool capacity {MAX_DRY_RT_CAPACITY_TILES}"
                    )));
                }

                // Parallel bounded LZ4 validation + single-pass wet pigment detection (zero GPU upload!).
                let work: Vec<(u32, SnapshotChannel, &[u8])> = la
                    .tiles
                    .iter()
                    .map(|(&(ti, ch), v)| (ti, ch, v.as_slice()))
                    .collect();
                let threads = std::thread::available_parallelism()
                    .map(|n| n.get())
                    .unwrap_or(4)
                    .min(8)
                    .min(work.len().max(1));
                let chunk_size = work.len().div_ceil(threads);
                let active_wet_ref = &active_wet_tiles;
                let zero_ref = zero_bank_lz4;
                let layer_pigment_tiles: HashSet<u32> = std::thread::scope(
                    |scope| -> Result<HashSet<u32>, EngineError> {
                        let handles: Vec<_> = work
                            .chunks(chunk_size)
                            .map(|chunk| {
                                scope.spawn(move || -> Result<Vec<u32>, EngineError> {
                                    let mut scratch = vec![0u8; MAX_SNAPSHOT_TILE_BYTES];
                                    let mut pigment_hits = Vec::new();
                                    for &(ti, ch, lz4) in chunk {
                                        let expected = expected_raw_tile_bytes(ch);
                                        if lz4.len() < 4 {
                                            return Err(EngineError::Io(
                                                "truncated LZ4 tile payload (< 4 byte length prefix)"
                                                    .to_string(),
                                            ));
                                        }
                                        let declared = u32::from_le_bytes([
                                            lz4[0], lz4[1], lz4[2], lz4[3],
                                        ])
                                            as usize;
                                        if declared != expected {
                                            return Err(EngineError::Io(format!(
                                                "LZ4 tile size mismatch for ({ti}, {ch:?}): declared {declared}, expected {expected}"
                                            )));
                                        }
                                        let written = lz4_flex::block::decompress_into(
                                            &lz4[4..],
                                            &mut scratch[..expected],
                                        )
                                        .map_err(|e| {
                                            EngineError::Io(format!(
                                                "layer tile ({ti}, {ch:?}) lz4 decompress: {e}"
                                            ))
                                        })?;
                                        if written != expected {
                                            return Err(EngineError::Io(format!(
                                                "layer tile ({ti}, {ch:?}) decompressed {written} bytes, expected {expected}"
                                            )));
                                        }
                                        if matches!(
                                            ch,
                                            SnapshotChannel::WetBank(_)
                                                | SnapshotChannel::SettledBank(_)
                                        ) && active_wet_ref.contains(&ti)
                                            && lz4 != zero_ref
                                            && conc_bank_has_nonzero_pigment(&scratch[..expected])
                                        {
                                            pigment_hits.push(ti);
                                        }
                                    }
                                    Ok(pigment_hits)
                                })
                            })
                            .collect();
                        let mut merged = HashSet::new();
                        for h in handles {
                            let hits = h.join().map_err(|_| {
                                EngineError::Io(
                                    "paged layer LZ4 validation thread panicked".to_string(),
                                )
                            })??;
                            merged.extend(hits);
                        }
                        Ok(merged)
                    },
                )?;

                if !layer_pigment_tiles.is_empty() {
                    restored_wet_pigment_tiles.insert(la.info.id, layer_pigment_tiles);
                }

                let mut non_empty_tiles: Vec<u32> = non_empty_set.into_iter().collect();
                non_empty_tiles.sort_unstable();
                let tiles_lz4: Vec<((u32, TileChannelKind), Vec<u8>)> = la
                    .tiles
                    .into_iter()
                    .map(|((ti, ch), v)| ((ti, from_snapshot_channel(ch)), v))
                    .collect();
                let medium_kind = layer.medium.kind();
                let optical_descriptor = layer.medium.optical_descriptor();
                layer.paged_out = Some(PagedLayerArchive {
                    tiles_lz4,
                    non_empty_tiles,
                    wet_state: if has_any_wet {
                        LayerWetState::WetPaused
                    } else {
                        LayerWetState::Dry
                    },
                    medium_kind,
                    optical_descriptor,
                    has_graphite,
                    has_paint,
                    has_mask,
                    has_bank3_wet_or_settled: has_bank3_tiles,
                    compressed_bytes,
                });
            } else {
                let work: Vec<((u32, TileChannelKind), &[u8])> = la
                    .tiles
                    .iter()
                    .map(|(&(ti, ch), v)| ((ti, from_snapshot_channel(ch)), v.as_slice()))
                    .collect();
                layer
                    .medium
                    .tile_pool_mut()
                    .restore_layer_tile_lz4(&self.gpu.device, &self.gpu.queue, &work)
                    .map_err(EngineError::Io)?;
                layer.medium.refresh_wet_state();
                if !is_active {
                    inactive_vram_used =
                        inactive_vram_used.saturating_add(layer.medium.estimated_vram_bytes());
                }
                // Reconstruct `wet_pigment_tiles` for active wet tiles that hold real non-zero
                // pigment (ignoring all-zero banks preallocated by `wet_entire_support`).
                let pool_entries = layer.medium.tile_pool().entries();
                let mut layer_pigment_tiles = HashSet::new();
                for (&(ti, ch), lz4) in &la.tiles {
                    if !matches!(
                        ch,
                        SnapshotChannel::WetBank(_) | SnapshotChannel::SettledBank(_)
                    ) {
                        continue;
                    }
                    if pool_entries
                        .get(ti as usize)
                        .is_some_and(|e| (e.flags & TILE_FLAG_ACTIVE_WET) != 0)
                        && conc_bank_lz4_has_nonzero_pigment(lz4, zero_bank_lz4)
                    {
                        layer_pigment_tiles.insert(ti);
                    }
                }
                if !layer_pigment_tiles.is_empty() {
                    restored_wet_pigment_tiles.insert(la.info.id, layer_pigment_tiles);
                }
            }
            restored_layers.push(layer);
        }

        let new_layer_stack = LayerStack::try_from_vec(restored_layers, m.active_layer_index)
            .map_err(|e| EngineError::Io(format!("invalid restored layer stack: {e}")))?;

        // 5. Infallible transactional commit — every fallible operation has already succeeded!
        self.flush_pending_async_undo_blocking();
        self.config.canvas_preset = m.canvas_preset;
        self.config.paper_seed = m.support_seed;
        self.support_kind = m.support_kind;
        self.support_warmth = support_warmth;
        self.support_state_gen = self.support_state_gen.wrapping_add(1);
        if support_was_cached {
            new_support_gpu.write_descriptor_uniform(&self.gpu.queue, &support_desc);
        } else {
            self.insert_support_cache_bounded(support_key, Arc::clone(&new_support_gpu));
        }
        self.support_gpu = new_support_gpu;

        self.pending_dabs.clear();
        self.stroke_pipeline.reset();
        self.stroke_undo.clear_active_stroke();
        self.wet_pigment_tiles = restored_wet_pigment_tiles;
        self.pending_tray_undo = None;
        self.undo_history.clear();
        self.sim_accumulator = 0.0;

        self.compositor.resize_canvas(&self.gpu.device, cw, ch);
        self.compositor
            .ensure_paper_macro_noise_seed(&self.gpu.queue, m.support_seed as u32);
        self.viewport_renderer
            .bind_composite(&self.gpu.device, self.compositor.composite_view());

        self.pigment_set = m.pigment_set;
        self.custom_pigments = new_custom_pigments;
        self.custom_pigment_gen = self.custom_pigment_gen.wrapping_add(1);
        self.upload_pigment_table();
        self.compositor
            .set_optical_state_generations(self.support_state_gen, self.custom_pigment_gen);
        self.compositor.bump_dry_rt_gen();

        match decoded_tray {
            Some(raw) => {
                let device = &self.gpu.device;
                let queue = &self.gpu.queue;
                let pigment_buf = &self.pigment_uniform_buffer;
                let gpu_tray = self
                    .mixing_tray
                    .get_or_insert_with(|| CeramicMixingTray::new(device, Arc::clone(pigment_buf)));
                if let Err(err) = gpu_tray.upload_raw_snapshot(queue, &raw) {
                    log::error!("unexpected tray upload mismatch after decode: {err}");
                    gpu_tray.clear(device, queue);
                }
            }
            None => {
                // Document has a pristine clean tray — drop GPU tray allocation to save ~44.8 MiB!
                self.mixing_tray = None;
            }
        }
        self.tray_render_dirty = true;
        self.tray_snapshot_dirty = true;
        self.cached_tray_rgba8 = None;
        self.cached_tray_lz4 = None;
        self.cached_tray_snapshot = None;
        self.surface_dirty = true;

        self.layers.replace(new_layer_stack);
        self.next_layer_id = max_id.saturating_add(1);
        let active_idx = self.layers.active_index();
        self.touch_layer(active_idx);
        self.sync_active_layer_controls();
        self.set_pigment_recipe(archive.mixing_tray.active_recipe);
        self.rebuild_caches_and_recomposite();
        self.enforce_inactive_layer_vram_budget();
        self.refresh_telemetry(self.target_sim_hz());
        Ok(())
    }

    pub fn export_image(&mut self, path: &Path, format: ExportFormat) -> Result<(), EngineError> {
        if format == ExportFormat::OpenRasterLayers {
            return self.export_openraster(path).map(|_| ());
        }
        if format == ExportFormat::PhotoshopLayers {
            return self.export_psd(path).map(|_| ());
        }
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();
        // Phase 1: Composite mip 0 ONLY (skip unused 5-level mipmaps) and read/compress from the
        // mapped GPU staging buffer, then immediately unmap & free the 128 MiB staging buffer
        // BEFORE running JPEG encoding and atomic disk `fsync`!
        let prepared = {
            let mut eng = self.enter_studio_paper_guard();
            eng.composite_active_dirty_internal(false);
            eng.compositor.with_composite_f16_mapped(
                &eng.gpu.device,
                &eng.gpu.queue,
                |cw, ch, padded_bpr, bytes| {
                    crate::export::prepare_rgba16f_p3_export(cw, ch, bytes, padded_bpr, format)
                },
            )?
        };
        crate::export::finish_rgba16f_p3_export(path, prepared)
    }

    /// Export the document as a layered OpenRaster archive (ADR-0008).
    ///
    /// Uses an O(N) incremental bottom-to-top sparse `below_cache` stack, single reused readback
    /// staging buffer, blank/zero-opacity layer short-circuit, and streaming PNG compression
    /// directly into the ORA ZIP writer. The open document, its undo history, layer visibility,
    /// and on-screen composite are left completely untouched.
    pub fn export_openraster(&mut self, path: &Path) -> Result<OraExportReport, EngineError> {
        self.with_layered_export(|eng, original_visibility| {
            let mut report = OraExportReport::default();
            write_atomic_with(path, |file| {
                let mut ora = OraZipWriter::new(BufWriter::with_capacity(256 * 1024, file))?;
                (report, _) = eng.write_openraster_entries(&mut ora, original_visibility)?;
                let buf = ora.finish()?;
                buf.into_inner()
                    .map_err(|e| EngineError::Io(format!("ORA flush failed: {e}")))
            })?;
            Ok(report)
        })
    }

    /// Export the document as a layered Photoshop file with the layers of the OpenRaster export.
    pub fn export_psd(&mut self, path: &Path) -> Result<OraExportReport, EngineError> {
        let (report, entries, archive) = self.with_layered_export(|eng, original_visibility| {
            let mut ora = OraZipWriter::new(std::io::Cursor::new(Vec::new()))?;
            let (report, entries) = eng.write_openraster_entries(&mut ora, original_visibility)?;
            Ok((report, entries, ora.finish()?))
        })?;
        write_atomic_with(path, |file| {
            let mut out = BufWriter::with_capacity(256 * 1024, file);
            crate::psd::write_psd_from_ora(archive, &entries, &mut out)?;
            out.into_inner()
                .map_err(|e| EngineError::Io(format!("PSD flush failed: {e}")))
        })?;
        Ok(report)
    }

    /// Run a layer-by-layer export and leave the open document exactly as it was.
    fn with_layered_export<T>(
        &mut self,
        export: impl FnOnce(&mut Self, &[bool]) -> Result<T, EngineError>,
    ) -> Result<T, EngineError> {
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();

        let original_visibility: Vec<bool> = (0..self.layers.len())
            .map(|i| self.layers[i].visible)
            .collect();
        let result = {
            let mut eng = self.enter_studio_paper_guard();
            // Only mip 0 is read back during export — skip regenerating unused 5-level mipmaps.
            eng.composite_active_dirty_internal(false);
            let res = export(&mut eng, &original_visibility);
            // `rebuild_caches_and_recomposite()` runs immediately after drop on both Ok and Err.
            eng.skip_drop_recomposite();
            res
        };
        self.compositor.release_level_scratch();
        self.rebuild_caches_and_recomposite();
        result
    }

    fn read_composite_srgb_rgb16_with_staging_into(
        &self,
        staging: &wgpu::Buffer,
        padded_bpr: u32,
        out: &mut Vec<u16>,
    ) -> Result<(u32, u32), EngineError> {
        self.compositor.with_composite_f16_mapped_using(
            &self.gpu.device,
            &self.gpu.queue,
            staging,
            padded_bpr,
            |cw, ch, bpr, bytes| {
                mapped_f16_p3_to_srgb_rgb16_into(cw, ch, bytes, bpr, out)?;
                Ok((cw, ch))
            },
        )
    }

    fn read_composite_srgb_rgb16_tiles_with_staging(
        &self,
        staging: &wgpu::Buffer,
        padded_bpr: u32,
        dirty_tiles: &[u32],
    ) -> Result<SparseRgb16Tiles, EngineError> {
        let (cw, ch) = self.compositor.canvas_dims();
        let gw = cw.div_ceil(64).max(1);
        let mut min_ty = u32::MAX;
        let mut max_ty = 0u32;
        for &ti in dirty_tiles {
            let ty = ti / gw;
            min_ty = min_ty.min(ty);
            max_ty = max_ty.max(ty);
        }
        if dirty_tiles.is_empty() || min_ty > max_ty {
            return mapped_f16_p3_tiles_to_srgb_rgb16(cw, ch, 0, &[], padded_bpr, &[]);
        }
        let y_start = (min_ty * 64).min(ch);
        let y_end = ((max_ty + 1) * 64).min(ch);
        self.compositor.with_composite_f16_rows_mapped_using(
            &self.gpu.device,
            &self.gpu.queue,
            staging,
            padded_bpr,
            y_start,
            y_end,
            |w, h, ys, bpr, bytes| {
                mapped_f16_p3_tiles_to_srgb_rgb16(w, h, ys, bytes, bpr, dirty_tiles)
            },
        )
    }

    fn write_openraster_entries<W: std::io::Write + std::io::Seek>(
        &mut self,
        ora: &mut OraZipWriter<W>,
        original_visibility: &[bool],
    ) -> Result<(OraExportReport, Vec<OraLayerEntry>), EngineError> {
        let mut report = OraExportReport::default();
        let (staging, padded_bpr) = self
            .compositor
            .create_composite_readback_staging(&self.gpu.device);

        // 1. True physical composite (document state as the user sees it), reusing its buffer
        //    immediately afterward for `backdrop` so bare-paper readback costs 0 extra allocations.
        let mut backdrop = Vec::new();
        let (w, h) =
            self.read_composite_srgb_rgb16_with_staging_into(&staging, padded_bpr, &mut backdrop)?;
        ora.add_opaque_rgb16_png("mergedimage.png", w, h, &backdrop)?;
        let (tw, th, thumb) = thumbnail_rgba8_from_rgb16(w, h, &backdrop, ORA_THUMBNAIL_MAX_SIDE);
        ora.add(
            "Thumbnails/thumbnail.png",
            &encode_png_rgba8_srgb_bytes(tw, th, &thumb)?,
        )?;

        let layer_count = self.layers.len();
        let layer_non_empty_tiles: Vec<Vec<u32>> = (0..layer_count)
            .map(|i| self.layers[i].non_empty_tile_indices())
            .collect();
        let layer_is_effective: Vec<bool> = (0..layer_count)
            .map(|i| !layer_non_empty_tiles[i].is_empty() && self.layers[i].opacity > 0.001)
            .collect();

        // Determine for each layer whether ANY layer above it is effective (non-empty & opacity > 0).
        let mut has_more_effective_after = vec![false; layer_count];
        let mut any_after = false;
        for i in (0..layer_count).rev() {
            has_more_effective_after[i] = any_after;
            any_after |= layer_is_effective[i];
        }

        // Precompute union of painted tiles across ALL visible effective layers (for incremental
        // bare-paper patching) AND the subset needed in `below_cache` (layers with an effective
        // layer above them).
        let mut all_visible_painted_tiles: Vec<u32> = Vec::new();
        let mut visible_union_tiles: Vec<u32> = Vec::new();
        for i in 0..layer_count {
            if original_visibility.get(i).copied().unwrap_or(true) && layer_is_effective[i] {
                all_visible_painted_tiles.extend_from_slice(&layer_non_empty_tiles[i]);
                if has_more_effective_after[i] {
                    visible_union_tiles.extend_from_slice(&layer_non_empty_tiles[i]);
                }
            }
        }
        all_visible_painted_tiles.sort_unstable();
        all_visible_painted_tiles.dedup();
        visible_union_tiles.sort_unstable();
        visible_union_tiles.dedup();
        self.compositor.prepare_incremental_below_cache(
            &self.gpu.device,
            &self.gpu.queue,
            &visible_union_tiles,
        );

        // 2. Bare paper: every tile outside `all_visible_painted_tiles` already holds exact bare
        //    paper in both `composite_texture` and `backdrop`! Re-composite, read back, convert,
        //    and patch ONLY `all_visible_painted_tiles`.
        if !all_visible_painted_tiles.is_empty() {
            let active_id = self.active_layer().id;
            let active_blend = self.active_layer().blend_mode;
            {
                let pool = self.active_layer_mut().medium.tile_pool_mut();
                for &ti in &all_visible_painted_tiles {
                    pool.mark_tile_dirty(ti);
                }
            }
            let mut enc = self
                .gpu
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("ora_bare_paper_composite"),
                });
            let dispatched = self.compositor.composite_dirty(
                &self.gpu.device,
                &self.gpu.queue,
                &mut enc,
                self.layers.active_mut().medium.as_module_mut(),
                active_id,
                0.0,
                active_blend,
                RenderMode::StudioPaper,
            );
            if dispatched > 0 {
                self.gpu.queue.submit(Some(enc.finish()));
            }
            let paper_patch = self.read_composite_srgb_rgb16_tiles_with_staging(
                &staging,
                padded_bpr,
                &all_visible_painted_tiles,
            )?;
            paper_patch.patch_into(&mut backdrop);
        }
        ora.add_opaque_rgb16_png("data/paper.png", w, h, &backdrop)?;

        // 3. Each layer bottom-to-top in O(N) total GPU bakes and O(painted_tiles) CPU work:
        //    - Empty / zero-opacity layers emit a transparent PNG in O(1) (0 GPU / pixel work).
        //    - Non-empty layers composite ONLY their painted tiles (+ tiles dirtied by a preceding
        //      hidden layer), read back ONLY the dirty row band, convert ONLY painted tiles into a
        //      compact `SparseRgb16Tiles` (no 96 MiB `target` buffer!), derive the filter PNG with
        //      O(1) clean zero-rows, and patch visible tiles directly into `backdrop`.
        let mut entries = Vec::with_capacity(layer_count + 1);
        entries.push(OraLayerEntry {
            name: "Paper".to_string(),
            src: "data/paper.png".to_string(),
            visible: true,
            op: OraCompositeOp::SrcOver,
            locked: true,
        });

        let mut below_has_layers = false;
        let mut dirty_from_prev_hidden: Vec<u32> = Vec::new();
        for i in 0..layer_count {
            let (name, id, opacity, blend_mode) = {
                let layer = &self.layers[i];
                (
                    layer.name.clone(),
                    layer.id,
                    layer.opacity,
                    layer.blend_mode,
                )
            };
            let visible = original_visibility.get(i).copied().unwrap_or(true);
            let src = format!("data/layer_{i:03}_{id}.png");

            if !layer_is_effective[i] {
                ora.add_transparent_rgba16_png(&src, w, h)?;
                report.layer_count += 1;
                entries.push(OraLayerEntry {
                    name,
                    src,
                    visible,
                    op: OraCompositeOp::Multiply,
                    locked: false,
                });
                continue;
            }

            let was_paged_out = self.layers[i].is_paged_out();
            if was_paged_out {
                let mut restore_err: Option<EngineError> = None;
                {
                    let layer = &mut self.layers[i];
                    if let Some(archive) = layer.paged_out.as_ref() {
                        let work: Vec<((u32, TileChannelKind), &[u8])> = archive
                            .tiles_lz4
                            .iter()
                            .map(|(k, v)| (*k, v.as_slice()))
                            .collect();
                        if let Err(err) = layer.medium.tile_pool_mut().restore_layer_tile_lz4(
                            &self.gpu.device,
                            &self.gpu.queue,
                            &work,
                        ) {
                            restore_err = Some(EngineError::Io(format!(
                                "failed to hydrate paged layer {} ('{}') for OpenRaster export: {err}",
                                layer.id, layer.name
                            )));
                        }
                    }
                }
                if let Some(err) = restore_err {
                    return Err(err);
                }
            }

            let will_append = visible && has_more_effective_after[i];
            {
                let pool = self.layers[i].medium.tile_pool_mut();
                for &ti in &layer_non_empty_tiles[i] {
                    pool.mark_tile_dirty(ti);
                }
                for &ti in &dirty_from_prev_hidden {
                    pool.mark_tile_dirty(ti);
                }
            }
            {
                let mut enc =
                    self.gpu
                        .device
                        .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                            label: Some("ora_layer_composite_and_append"),
                        });
                self.compositor.composite_dirty(
                    &self.gpu.device,
                    &self.gpu.queue,
                    &mut enc,
                    self.layers[i].medium.as_module_mut(),
                    id,
                    opacity,
                    blend_mode,
                    RenderMode::StudioPaper,
                );
                if will_append {
                    self.compositor.encode_append_layer_to_below_cache(
                        &self.gpu.device,
                        &self.gpu.queue,
                        &mut enc,
                        self.layers[i].medium.as_module(),
                        opacity,
                        blend_mode,
                        below_has_layers,
                    );
                }
                self.gpu.queue.submit(Some(enc.finish()));
            }
            if will_append {
                self.compositor
                    .commit_incremental_below_cache_append(below_has_layers);
                below_has_layers = true;
            }
            if was_paged_out {
                self.layers[i]
                    .medium
                    .clear_all(&self.gpu.device, &self.gpu.queue);
            }

            let sparse_target = self.read_composite_srgb_rgb16_tiles_with_staging(
                &staging,
                padded_bpr,
                &layer_non_empty_tiles[i],
            )?;
            let op = choose_ora_composite_op_sparse(&backdrop, &sparse_target);
            let clipped =
                ora.add_filter_layer_png_sparse(&src, w, h, &backdrop, &sparse_target, op)?;
            report.clipped_pixels += clipped;
            report.layer_count += 1;
            entries.push(OraLayerEntry {
                name,
                src,
                visible,
                op,
                locked: false,
            });
            if visible {
                sparse_target.patch_into(&mut backdrop);
                dirty_from_prev_hidden.clear();
            } else {
                dirty_from_prev_hidden.clear();
                dirty_from_prev_hidden.extend_from_slice(&layer_non_empty_tiles[i]);
            }
        }

        entries.reverse();
        ora.add("stack.xml", ora_stack_xml(w, h, &entries).as_bytes())?;
        Ok((report, entries))
    }
}
