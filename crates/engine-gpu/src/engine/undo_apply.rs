//! Transactional verified undo/redo state application (validates and decompresses all LZ4
//! tile deltas and structural metadata BEFORE mutating engine state).

use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::Arc;

use engine_media::{
    CeramicMixingTray, DryingMode, LayerMedium, MediumModule, TileChannelKind, WatercolorMedium,
    UNALLOCATED_SLOT,
};

use crate::engine::stroke_undo::conc_bank_has_nonzero_pigment;
use crate::engine::LayerState;
use crate::history::{decompress_tile_delta_checked, expected_raw_tile_bytes};
use crate::snapshot::{
    CompressedTilePayload, StructuralStateSnapshot, TileChannelKey, MAX_SNAPSHOT_TILE_BYTES,
};
use crate::stroke_undo::from_snapshot_channel;
use crate::{EngineError, WatercolorEngine};

/// Above this tile count, Phase 1 validates LZ4 payloads into a small reusable per-thread scratch
/// buffer (~1 MiB total) and Phase 2 streams decompression + GPU upload in 64-tile chunks (~8 MiB
/// peak instead of ~1.2 GiB on 4K full-canvas undo/redo!).
const STREAMING_UNDO_TILE_THRESHOLD: usize = 64;
const STREAMING_UNDO_CHUNK_TILES: usize = 64;

impl WatercolorEngine {
    pub(crate) fn apply_undo_state(
        &mut self,
        target_meta: Option<&StructuralStateSnapshot>,
        target_tiles: &BTreeMap<TileChannelKey, Arc<CompressedTilePayload>>,
    ) -> Result<(), EngineError> {
        self.apply_undo_state_internal(target_meta, target_tiles, true, false)
    }

    pub(crate) fn apply_undo_state_internal(
        &mut self,
        target_meta: Option<&StructuralStateSnapshot>,
        target_tiles: &BTreeMap<TileChannelKey, Arc<CompressedTilePayload>>,
        apply_tray: bool,
        skip_pre_validation: bool,
    ) -> Result<(), EngineError> {
        // Phase 1: Validate ALL tile deltas and structural metadata BEFORE mutating ANY engine
        // state so a corrupted undo/redo step aborts cleanly with zero partial corruption.
        let (gw, gh) = self.active_layer().medium.tile_pool().grid_dims();
        let total_tiles = gw.saturating_mul(gh);

        if let Some(meta) = target_meta {
            if meta.layers.is_empty() {
                return Err(EngineError::Io(
                    "corrupted undo/redo structural snapshot: empty layer stack".to_string(),
                ));
            }
        }

        let decoded_tray: Option<Option<Vec<u8>>> = if apply_tray {
            match target_meta.and_then(|m| m.tray.as_ref()) {
                Some(tray) => Some(
                    CeramicMixingTray::decode_lz4_snapshot(&tray.tray_lz4)
                        .map_err(EngineError::Io)?,
                ),
                None => None,
            }
        } else {
            None
        };

        let use_streaming = target_tiles.len() > STREAMING_UNDO_TILE_THRESHOLD;
        let mut pre_decoded_per_layer: BTreeMap<u64, Vec<engine_media::CapturedTileEntry>> =
            BTreeMap::new();
        let mut streaming_per_layer: BTreeMap<u64, Vec<(TileChannelKey, &CompressedTilePayload)>> =
            BTreeMap::new();

        if use_streaming {
            // Phase 1 streaming validation: parallel LZ4 decompress into reusable 128 KiB/thread
            // scratch buffers (~1 MiB total) — ZERO 1.2 GiB RAM spike!
            // Disposable time-lapse replay skips redundant double-decompression (Phase 2 still
            // checks every tile and returns `Err` cleanly without touching the live engine).
            let work: Vec<(TileChannelKey, &CompressedTilePayload)> =
                target_tiles.iter().map(|(&k, v)| (k, v.as_ref())).collect();
            if skip_pre_validation {
                for &(k, _) in &work {
                    if k.tile_idx >= total_tiles {
                        return Err(EngineError::Io(format!(
                            "corrupted undo tile_idx {} out of bounds (max {total_tiles})",
                            k.tile_idx
                        )));
                    }
                }
            } else {
                let threads = std::thread::available_parallelism()
                    .map(|n| n.get())
                    .unwrap_or(4)
                    .min(8)
                    .min(work.len());
                let chunk_size = work.len().div_ceil(threads);
                std::thread::scope(|scope| -> Result<(), EngineError> {
                    let handles: Vec<_> = work
                        .chunks(chunk_size)
                        .map(|chunk| {
                            scope.spawn(move || -> Result<(), EngineError> {
                                let mut scratch = vec![0u8; MAX_SNAPSHOT_TILE_BYTES];
                                for &(k, payload) in chunk {
                                    if k.tile_idx >= total_tiles {
                                        return Err(EngineError::Io(format!(
                                            "corrupted undo tile_idx {} out of bounds (max {total_tiles})",
                                            k.tile_idx
                                        )));
                                    }
                                    let expected = expected_raw_tile_bytes(k.channel);
                                    payload
                                        .validate_exact_into_scratch(expected, &mut scratch)
                                        .map_err(EngineError::Io)?;
                                }
                                Ok(())
                            })
                        })
                        .collect();
                    for h in handles {
                        h.join().map_err(|_| {
                            EngineError::Io("undo tile validation worker panicked".to_string())
                        })??;
                    }
                    Ok(())
                })?;
            }
            for (k, payload) in work {
                streaming_per_layer
                    .entry(k.layer_id)
                    .or_default()
                    .push((k, payload));
            }
        } else if target_tiles.len() >= 16 {
            let work: Vec<(TileChannelKey, &CompressedTilePayload)> =
                target_tiles.iter().map(|(&k, v)| (k, v.as_ref())).collect();
            let threads = std::thread::available_parallelism()
                .map(|n| n.get())
                .unwrap_or(4)
                .min(8)
                .min(work.len());
            let chunk_size = work.len().div_ceil(threads);
            let decoded_all: Vec<(TileChannelKey, Option<Vec<u8>>)> = std::thread::scope(
                |scope| -> Result<Vec<_>, EngineError> {
                    let handles: Vec<_> = work
                        .chunks(chunk_size)
                        .map(|chunk| {
                            scope.spawn(move || -> Result<Vec<_>, EngineError> {
                                let mut local = Vec::with_capacity(chunk.len());
                                for &(k, payload) in chunk {
                                    if k.tile_idx >= total_tiles {
                                        return Err(EngineError::Io(format!(
                                            "corrupted undo tile_idx {} out of bounds (max {total_tiles})",
                                            k.tile_idx
                                        )));
                                    }
                                    let decompressed =
                                        decompress_tile_delta_checked(k.channel, payload)?;
                                    local.push((k, decompressed));
                                }
                                Ok(local)
                            })
                        })
                        .collect();
                    let mut combined = Vec::with_capacity(work.len());
                    for h in handles {
                        let part = h.join().map_err(|_| {
                            EngineError::Io("undo tile decompression worker panicked".to_string())
                        })??;
                        combined.extend(part);
                    }
                    Ok(combined)
                },
            )?;
            for (key, decompressed) in decoded_all {
                pre_decoded_per_layer
                    .entry(key.layer_id)
                    .or_default()
                    .push((
                        (key.tile_idx, from_snapshot_channel(key.channel)),
                        decompressed,
                    ));
            }
        } else {
            for (&key, payload) in target_tiles {
                if key.tile_idx >= total_tiles {
                    return Err(EngineError::Io(format!(
                        "corrupted undo tile_idx {} out of bounds (max {total_tiles})",
                        key.tile_idx
                    )));
                }
                let decompressed = decompress_tile_delta_checked(key.channel, payload)?;
                pre_decoded_per_layer
                    .entry(key.layer_id)
                    .or_default()
                    .push((
                        (key.tile_idx, from_snapshot_channel(key.channel)),
                        decompressed,
                    ));
            }
        }

        // Phase 2: All tile deltas and metadata validated — apply atomically.
        self.pending_dabs.clear();
        self.stroke_pipeline.reset();
        self.stroke_undo.clear_active_stroke();
        self.pending_tray_undo = None;
        self.sim_accumulator = 0.0;

        let mut rebuild_caches = false;
        let mut support_changed = false;
        if let Some(meta) = target_meta {
            if meta.support_kind != self.support_kind
                || (meta.support_warmth - self.support_warmth).abs() > 1e-4
            {
                self.apply_support_internal(meta.support_kind, meta.support_warmth);
                support_changed = true;
            }
            if let (Some(tray), Some(tray_opt)) = (meta.tray.as_ref(), decoded_tray) {
                match tray_opt {
                    Some(raw) => {
                        let queue = &self.gpu.queue;
                        let device = &self.gpu.device;
                        let pigment_buf = &self.pigment_uniform_buffer;
                        let gpu_tray = self.mixing_tray.get_or_insert_with(|| {
                            CeramicMixingTray::new(device, Arc::clone(pigment_buf))
                        });
                        if let Err(err) = gpu_tray.upload_raw_snapshot(queue, &raw) {
                            log::error!("unexpected tray upload mismatch during undo/redo: {err}");
                        }
                    }
                    None => {
                        if let Some(gpu_tray) = self.mixing_tray.as_mut() {
                            gpu_tray.clear(&self.gpu.device, &self.gpu.queue);
                        }
                    }
                }
                self.tray_render_dirty = true;
                self.tray_snapshot_dirty = true;
                self.cached_tray_rgba8 = None;
                self.cached_tray_lz4 = None;
                self.cached_tray_snapshot = None;
                self.pigment_set = tray.pigment_set;
                self.set_pigment_recipe(tray.active_recipe);
            }

            // Detect whether any visual layer topology/appearance actually changed (so undoing
            // mixing-tray strokes, layer rename, or layer lock skips 100% of GPU cache rebuilds!).
            let layer_visual_changed = meta.active_layer_index != self.layers.active_index()
                || meta.layers.len() != self.layers.len()
                || meta.layers.iter().zip(self.layers.iter()).any(|(info, l)| {
                    info.id != l.id
                        || info.visible != l.visible
                        || (info.opacity - l.opacity).abs() > 1e-4
                        || info.blend_mode != l.blend_mode
                });

            // Reconstruct exact layer list order, metadata, and IDs while preserving GPU layers
            // and enforcing LayerStack's non-empty invariant!
            let (cw, ch) = self.config.canvas_preset.dimensions();
            let sim_params = self.current_sim_params();
            let recipe = self.brush.recipe;
            let dynamics = self.brush.dynamics;
            let drying_paused = self.drying_paused;
            let new_epoch = self.layer_lru_epoch.saturating_add(1);
            self.layer_lru_epoch = new_epoch;
            let device = &self.gpu.device;
            let queue = &self.gpu.queue;
            let support_gpu = &self.support_gpu;
            let pigment_uniform_buffer = &self.pigment_uniform_buffer;
            let pipelines = &self.pipelines;

            self.layers
                .reconcile_by_key(
                    &meta.layers,
                    meta.active_layer_index,
                    |l| l.id,
                    |info| info.id,
                    |layer, info| {
                        layer.name = info.name.clone();
                        layer.visible = info.visible;
                        layer.opacity = info.opacity;
                        layer.locked = info.locked;
                        layer.blend_mode = info.blend_mode;
                    },
                    |info| {
                        let mut medium = LayerMedium::watercolor(WatercolorMedium::new_shared(
                            device,
                            queue,
                            cw,
                            ch,
                            Arc::clone(support_gpu),
                            Arc::clone(pigment_uniform_buffer),
                            Arc::clone(pipelines),
                            sim_params,
                        ));
                        medium.set_active_recipe(Some(recipe));
                        medium.set_active_dynamics(dynamics);
                        medium.set_drying_mode(if drying_paused {
                            DryingMode::Paused
                        } else {
                            DryingMode::Normal
                        });
                        LayerState {
                            id: info.id,
                            name: info.name.clone(),
                            visible: info.visible,
                            opacity: info.opacity,
                            locked: info.locked,
                            blend_mode: info.blend_mode,
                            medium,
                            last_used_epoch: new_epoch,
                            custom_slots_dirty_mask: 0,
                            paged_out: None,
                        }
                    },
                )
                .map_err(|e| EngineError::Io(format!("undo layer reconciliation failed: {e}")))?;
            let live_ids: HashSet<u64> = self.layers.iter().map(|l| l.id).collect();
            self.wet_pigment_tiles.retain(|id, _| live_ids.contains(id));
            if layer_visual_changed {
                rebuild_caches = true;
            }
        }

        let active_idx = self.layers.active_index();
        self.ensure_layer_resident(active_idx)?;
        let mut any_tile_restored = false;
        let mut any_dry_rt_restored = false;

        if use_streaming {
            for (layer_id, layer_work) in streaming_per_layer {
                let Some(idx) = self.layers.position(|l| l.id == layer_id) else {
                    continue;
                };
                self.ensure_layer_resident(idx)?;
                any_tile_restored = true;
                let mut restored_bank3 = false;
                let mut nonzero_pigment_tiles: HashSet<u32> = HashSet::new();
                let mut zero_or_freed_banks: HashMap<u32, u8> = HashMap::new();

                for chunk in layer_work.chunks(STREAMING_UNDO_CHUNK_TILES) {
                    let threads = std::thread::available_parallelism()
                        .map(|n| n.get())
                        .unwrap_or(4)
                        .min(8)
                        .min(chunk.len());
                    let sub_size = chunk.len().div_ceil(threads);
                    let decoded_chunk: Vec<engine_media::CapturedTileEntry> =
                        std::thread::scope(|scope| -> Result<Vec<_>, EngineError> {
                            let handles: Vec<_> = chunk
                                .chunks(sub_size)
                                .map(|sub| {
                                    scope.spawn(move || -> Result<Vec<_>, EngineError> {
                                        let mut local = Vec::with_capacity(sub.len());
                                        for &(k, payload) in sub {
                                            let raw =
                                                decompress_tile_delta_checked(k.channel, payload)?;
                                            local.push((
                                                (k.tile_idx, from_snapshot_channel(k.channel)),
                                                raw,
                                            ));
                                        }
                                        Ok(local)
                                    })
                                })
                                .collect();
                            let mut out = Vec::with_capacity(chunk.len());
                            for h in handles {
                                let part = h.join().map_err(|_| {
                                    EngineError::Io(
                                        "streaming undo tile worker panicked".to_string(),
                                    )
                                })??;
                                out.extend(part);
                            }
                            Ok(out)
                        })?;

                    for &((ti, ch), ref payload) in &decoded_chunk {
                        if ch == TileChannelKind::DryRt {
                            any_dry_rt_restored = true;
                        }
                        if payload.is_some()
                            && matches!(
                                ch,
                                TileChannelKind::WetBank(3) | TileChannelKind::SettledBank(3)
                            )
                        {
                            restored_bank3 = true;
                        }
                        let bank_bit = match ch {
                            TileChannelKind::WetBank(b) => Some(1u8 << b),
                            TileChannelKind::SettledBank(b) => Some(1u8 << (b + 4)),
                            _ => None,
                        };
                        if let Some(bit) = bank_bit {
                            if payload
                                .as_deref()
                                .is_some_and(conc_bank_has_nonzero_pigment)
                            {
                                nonzero_pigment_tiles.insert(ti);
                            } else {
                                *zero_or_freed_banks.entry(ti).or_insert(0) |= bit;
                            }
                        }
                    }

                    let borrowed: Vec<engine_media::RestoreTileEntry<'_>> = decoded_chunk
                        .iter()
                        .map(|(k, v)| (*k, v.as_deref()))
                        .collect();
                    self.layers[idx].medium.tile_pool_mut().restore_tiles_bytes(
                        &self.gpu.device,
                        &self.gpu.queue,
                        &borrowed,
                    );
                }

                self.finish_layer_tile_restore_bookkeeping(
                    layer_id,
                    idx,
                    restored_bank3,
                    nonzero_pigment_tiles,
                    zero_or_freed_banks,
                );
                if idx != active_idx {
                    rebuild_caches = true;
                }
            }
        } else {
            for (layer_id, entries) in pre_decoded_per_layer {
                if let Some(idx) = self.layers.position(|l| l.id == layer_id) {
                    self.ensure_layer_resident(idx)?;
                    any_tile_restored = true;
                    let mut restored_bank3 = false;
                    let mut nonzero_pigment_tiles: HashSet<u32> = HashSet::new();
                    let mut zero_or_freed_banks: HashMap<u32, u8> = HashMap::new();
                    for &((ti, ch), ref payload) in &entries {
                        if ch == TileChannelKind::DryRt {
                            any_dry_rt_restored = true;
                        }
                        if payload.is_some()
                            && matches!(
                                ch,
                                TileChannelKind::WetBank(3) | TileChannelKind::SettledBank(3)
                            )
                        {
                            restored_bank3 = true;
                        }
                        let bank_bit = match ch {
                            TileChannelKind::WetBank(b) => Some(1u8 << b),
                            TileChannelKind::SettledBank(b) => Some(1u8 << (b + 4)),
                            _ => None,
                        };
                        if let Some(bit) = bank_bit {
                            if payload
                                .as_deref()
                                .is_some_and(conc_bank_has_nonzero_pigment)
                            {
                                nonzero_pigment_tiles.insert(ti);
                            } else {
                                *zero_or_freed_banks.entry(ti).or_insert(0) |= bit;
                            }
                        }
                    }
                    let borrowed: Vec<engine_media::RestoreTileEntry<'_>> =
                        entries.iter().map(|(k, v)| (*k, v.as_deref())).collect();
                    self.layers[idx].medium.tile_pool_mut().restore_tiles_bytes(
                        &self.gpu.device,
                        &self.gpu.queue,
                        &borrowed,
                    );
                    self.finish_layer_tile_restore_bookkeeping(
                        layer_id,
                        idx,
                        restored_bank3,
                        nonzero_pigment_tiles,
                        zero_or_freed_banks,
                    );
                    if idx != active_idx {
                        rebuild_caches = true;
                    }
                }
            }
        }

        if any_dry_rt_restored {
            self.compositor.bump_dry_rt_gen();
        }
        self.sync_active_layer_controls();
        if rebuild_caches {
            self.compositor.invalidate_bind_group();
            self.rebuild_caches_and_recomposite();
        } else if any_tile_restored || support_changed {
            self.compositor.invalidate_bind_group();
            self.composite_active_dirty_now();
        }
        self.enforce_inactive_layer_vram_budget();
        self.refresh_telemetry(self.target_sim_hz());
        Ok(())
    }

    fn finish_layer_tile_restore_bookkeeping(
        &mut self,
        layer_id: u64,
        idx: usize,
        restored_bank3: bool,
        nonzero_pigment_tiles: HashSet<u32>,
        zero_or_freed_banks: HashMap<u32, u8>,
    ) {
        if restored_bank3 {
            self.layers[idx].custom_slots_dirty_mask |= 0b11;
        } else if !self.layers[idx].has_bank3_wet_or_settled() {
            self.layers[idx].custom_slots_dirty_mask = 0;
        }
        self.layers[idx].medium.refresh_wet_state();
        if !nonzero_pigment_tiles.is_empty() {
            self.wet_pigment_tiles
                .entry(layer_id)
                .or_default()
                .extend(nonzero_pigment_tiles.iter().copied());
        }
        if let Some(tracked) = self.wet_pigment_tiles.get_mut(&layer_id) {
            let pool_entries = self.layers[idx].medium.tile_pool().entries();
            for (ti, cleared_mask) in zero_or_freed_banks {
                if nonzero_pigment_tiles.contains(&ti) {
                    continue;
                }
                let mut alloc_mask = 0u8;
                if let Some(e) = pool_entries.get(ti as usize) {
                    for b in 0..4u8 {
                        if e.wet_conc_slots[b as usize] != UNALLOCATED_SLOT {
                            alloc_mask |= 1u8 << b;
                        }
                        if e.settled_slots[b as usize] != UNALLOCATED_SLOT {
                            alloc_mask |= 1u8 << (b + 4);
                        }
                    }
                }
                // Remove tile if every remaining allocated pigment bank on this tile was
                // explicitly restored to zero or freed.
                if (alloc_mask & !cleared_mask) == 0 {
                    tracked.remove(&ti);
                }
            }
        }
        self.prune_inactive_wet_pigment_tiles(layer_id, idx);
    }

    pub fn undo(&mut self) -> bool {
        self.flush_pending_dabs_on_active();
        self.finalize_active_stroke_undo();
        self.commit_mixing_tray_stroke();
        let Some(delta) = self.undo_history.pop_undo() else {
            return false;
        };
        if let Err(err) = self.apply_undo_state(delta.before_meta.as_ref(), &delta.before_tiles) {
            log::error!(
                "undo step '{}' aborted due to corrupted delta: {err}",
                delta.label
            );
            self.undo_history.push_undo_without_clearing_redo(delta);
            self.refresh_telemetry(self.target_sim_hz());
            return false;
        }
        self.undo_history.push_redo(delta);
        self.refresh_telemetry(self.target_sim_hz());
        true
    }

    pub fn redo(&mut self) -> bool {
        self.flush_pending_dabs_on_active();
        self.finalize_active_stroke_undo();
        self.commit_mixing_tray_stroke();
        let Some(delta) = self.undo_history.pop_redo() else {
            return false;
        };
        if let Err(err) = self.apply_undo_state(delta.after_meta.as_ref(), &delta.after_tiles) {
            log::error!(
                "redo step '{}' aborted due to corrupted delta: {err}",
                delta.label
            );
            self.undo_history.push_redo(delta);
            self.refresh_telemetry(self.target_sim_hz());
            return false;
        }
        self.undo_history.push_undo_without_clearing_redo(delta);
        self.refresh_telemetry(self.target_sim_hz());
        true
    }

    /// Committed undo steps currently retained (excludes a stroke still being staged).
    pub fn undo_step_count(&self) -> usize {
        self.undo_history.undo_len()
    }

    /// Committed redo steps currently retained.
    pub fn redo_step_count(&self) -> usize {
        self.undo_history.redo_len()
    }

    pub fn can_undo(&self) -> bool {
        self.undo_history.can_undo() || self.stroke_undo.pending_count() > 0
    }

    pub fn can_redo(&self) -> bool {
        self.undo_history.can_redo()
    }

    /// Configure the CoW LZ4 undo history RAM budget ceiling (bytes) and immediately enforce
    /// FIFO eviction on oldest undo entries (always retaining at least the newest step).
    pub fn set_undo_budget_bytes(&mut self, budget_bytes: usize) {
        self.undo_history.set_budget_bytes(budget_bytes);
        self.refresh_telemetry(self.target_sim_hz());
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;

    use engine_core::{PigmentId, ToolKind};
    use engine_media::{MediumModule, TileChannelKind};

    use crate::engine::test_helpers::helper_stroke_line;
    use crate::snapshot::{CompressedTilePayload, SnapshotChannel, TileChannelKey};
    use crate::{EngineConfig, WatercolorEngine};

    #[test]
    fn corrupted_undo_and_redo_deltas_abort_without_partial_tile_corruption() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
        engine.set_tool(ToolKind::WatercolorMop);
        engine.set_pigment(PigmentId::UltramarineBlue);
        engine.set_brush_size(180.0);
        engine.set_brush_water(0.75);
        engine.set_brush_load(0.90);

        let mut t = 0.0f64;
        helper_stroke_line(
            &mut engine,
            [200.0, 1024.0],
            [1800.0, 1024.0],
            40,
            0.90,
            1.25,
            &mut t,
        );
        engine.dry_instantly();
        assert!(engine.can_undo());

        engine.set_tool(ToolKind::Graphite6B);
        engine.set_brush_size(64.0);
        helper_stroke_line(
            &mut engine,
            [400.0, 500.0],
            [700.0, 500.0],
            12,
            0.85,
            0.90,
            &mut t,
        );
        engine.flush_pending_undo();
        assert!(engine.undo_history.undo_len() >= 2);

        let canvas_before_seq = engine
            .render_to_rgba8_display_p3(256, 256)
            .expect("snapshot before seq undo");
        let undo_len_before = engine.undo_history.undo_len();
        let mut seq_delta = engine.undo_history.pop_undo().expect("pop seq delta");
        assert!(
            seq_delta.before_tiles.len() >= 2,
            "expected multi-tile graphite stroke delta, got {}",
            seq_delta.before_tiles.len()
        );
        let (&corrupt_key, _) = seq_delta.before_tiles.iter().last().unwrap();
        let original_payload = seq_delta.before_tiles.get(&corrupt_key).unwrap().clone();
        let mut forged = Vec::new();
        forged.extend_from_slice(&(2u32 * 1024 * 1024 * 1024).to_le_bytes());
        forged.extend_from_slice(&[0xDE, 0xAD, 0xBE, 0xEF]);
        seq_delta.before_tiles.insert(
            corrupt_key,
            Arc::new(CompressedTilePayload {
                lz4_bytes: Some(forged),
            }),
        );
        engine
            .undo_history
            .push_undo_without_clearing_redo(seq_delta);

        assert!(
            !engine.undo(),
            "undo with corrupted 2 GiB LZ4 prefix must abort and return false"
        );
        assert!(
            !engine.can_redo(),
            "aborted undo must not push onto redo stack"
        );
        assert_eq!(
            engine.undo_history.undo_len(),
            undo_len_before,
            "aborted undo must leave undo stack length unchanged"
        );
        let canvas_after_failed_seq = engine
            .render_to_rgba8_display_p3(256, 256)
            .expect("snapshot after failed seq undo");
        assert_eq!(
            canvas_after_failed_seq, canvas_before_seq,
            "aborted undo must not partially corrupt ANY tile on canvas"
        );
        engine
            .tick_and_render(1.0 / 60.0)
            .expect("tick_and_render after aborted undo");

        let mut fixed_delta = engine.undo_history.pop_undo().expect("pop seq delta");
        fixed_delta
            .before_tiles
            .insert(corrupt_key, original_payload);
        let (&after_corrupt_key, _) = fixed_delta.after_tiles.iter().last().unwrap();
        fixed_delta.after_tiles.insert(
            after_corrupt_key,
            Arc::new(CompressedTilePayload::from_raw(&[0xAAu8; 64])),
        );
        engine
            .undo_history
            .push_undo_without_clearing_redo(fixed_delta);

        assert!(engine.undo(), "valid undo must succeed");
        let canvas_after_valid_undo = engine
            .render_to_rgba8_display_p3(256, 256)
            .expect("snapshot after valid undo");
        assert_ne!(
            canvas_after_valid_undo, canvas_before_seq,
            "valid undo must visibly revert the graphite stroke"
        );

        assert!(
            !engine.redo(),
            "redo with mismatched decompressed tile length must abort and return false"
        );
        let canvas_after_failed_redo = engine
            .render_to_rgba8_display_p3(256, 256)
            .expect("snapshot after failed redo");
        assert_eq!(
            canvas_after_failed_redo, canvas_after_valid_undo,
            "aborted redo must leave canvas completely unchanged"
        );

        let canvas_before_par = engine
            .render_to_rgba8_display_p3(256, 256)
            .expect("snapshot before parallel undo");
        let mut par_delta = engine.undo_history.pop_undo().expect("pop dry/wet delta");
        let layer_id = engine.active_layer().id;
        let valid_tile = Arc::new(CompressedTilePayload::from_raw(&vec![0u8; 8192]));
        for ti in 0..18u32 {
            par_delta
                .before_tiles
                .entry(TileChannelKey {
                    layer_id,
                    tile_idx: ti,
                    channel: SnapshotChannel::FluidHalf,
                })
                .or_insert_with(|| Arc::clone(&valid_tile));
        }
        assert!(par_delta.before_tiles.len() >= 16);
        let (&par_corrupt_key, _) = par_delta.before_tiles.iter().last().unwrap();
        par_delta.before_tiles.insert(
            par_corrupt_key,
            Arc::new(CompressedTilePayload {
                lz4_bytes: Some(vec![0x00, 0x20, 0x00, 0x00, 0xFF, 0xFF, 0xFF]),
            }),
        );
        engine
            .undo_history
            .push_undo_without_clearing_redo(par_delta);

        assert!(
            !engine.undo(),
            "parallel undo with one corrupt tile among >=16 entries must abort and return false"
        );
        let canvas_after_failed_par = engine
            .render_to_rgba8_display_p3(256, 256)
            .expect("snapshot after failed parallel undo");
        assert_eq!(
            canvas_after_failed_par, canvas_before_par,
            "aborted parallel undo must leave canvas bit-for-bit intact"
        );
    }

    #[test]
    fn restore_layer_tile_lz4_rejects_out_of_range_tile_idx_without_wiping_layer() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
        let mut t = 0.0f64;
        engine.set_tool(ToolKind::Graphite6B);
        engine.set_brush_size(80.0);
        helper_stroke_line(
            &mut engine,
            [900.0, 1024.0],
            [1150.0, 1024.0],
            12,
            0.90,
            1.0,
            &mut t,
        );
        let graphite_before = engine.active_layer_graphite_tiles();
        assert!(graphite_before > 0);

        let total_tiles = engine.active_layer().medium.total_tile_count();
        let valid_graphite_lz4 =
            lz4_flex::compress_prepend_size(&vec![0u8; engine_media::GRAPHITE_TILE_BYTES as usize]);
        let res = engine
            .layers
            .active_mut()
            .medium
            .tile_pool_mut()
            .restore_layer_tile_lz4(
                &engine.gpu.device,
                &engine.gpu.queue,
                &[(
                    (total_tiles, TileChannelKind::Graphite),
                    valid_graphite_lz4.as_slice(),
                )],
            );
        assert!(
            res.is_err(),
            "out-of-range tile_idx {total_tiles} must return Err instead of silently continuing"
        );
        assert_eq!(
            engine.active_layer_graphite_tiles(),
            graphite_before,
            "failed restore_layer_tile_lz4 must leave existing layer tiles intact"
        );
    }
}
