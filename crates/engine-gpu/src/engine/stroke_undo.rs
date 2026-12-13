//! Engine-level CoW stroke undo capture, tile halo expansion, structural snapshot helpers,
//! and async staging-ring polling/flushing orchestrated over [`crate::stroke_undo::StrokeUndoRecorder`].

use std::collections::BTreeMap;

use engine_core::ToolKind;
use engine_media::{
    MediumModule, CONC_BANK_TILE_BYTES, MIXING_TRAY_SIZE, TILE_FLAG_ACTIVE_WET, UNALLOCATED_SLOT,
};

use crate::engine::LayerState;
use crate::history::UndoHistory;
use crate::snapshot::{
    CompressedTilePayload, MixingTraySnapshot, SnapshotChannel, StructuralStateSnapshot,
    TileChannelKey,
};
use crate::stroke_undo::{to_snapshot_channel, ALL_TILE_CHANNELS};
use crate::WatercolorEngine;

impl WatercolorEngine {
    /// Number of stroke-end CoW undo captures currently in flight in the non-blocking staging ring.
    pub fn pending_async_undo_count(&self) -> usize {
        self.stroke_undo.pending_count()
    }

    /// Cumulative number of stroke-end undo captures finalized from the async staging ring.
    pub fn async_undo_finalized_count(&self) -> u64 {
        self.stroke_undo.finalized_count()
    }

    /// Synchronously flush all pending async stroke-end undo captures into `undo_history`.
    pub fn flush_pending_undo(&mut self) {
        self.flush_pending_async_undo_blocking();
        self.refresh_telemetry(self.target_sim_hz());
    }

    pub(crate) fn capture_structural_snapshot(
        &mut self,
        include_tray: bool,
    ) -> StructuralStateSnapshot {
        let tray = if include_tray {
            let tray_lz4 = self.capture_tray_lz4_cached();
            Some(MixingTraySnapshot {
                width: MIXING_TRAY_SIZE,
                height: MIXING_TRAY_SIZE,
                pigment_set: self.pigment_set,
                active_recipe: self.brush.recipe,
                tray_lz4,
            })
        } else {
            None
        };
        StructuralStateSnapshot {
            support_kind: self.support_kind,
            support_warmth: self.support_warmth,
            active_layer_index: self.layers.active_index(),
            layers: self.layers.iter().map(LayerState::info).collect(),
            tray,
        }
    }

    pub(crate) fn capture_layer_tiles_compressed(
        &self,
        layer_idx: usize,
        tile_indices: &[u32],
    ) -> BTreeMap<TileChannelKey, CompressedTilePayload> {
        let layer = &self.layers[layer_idx];
        let mut reqs = Vec::with_capacity(tile_indices.len() * ALL_TILE_CHANNELS.len());
        for &ti in tile_indices {
            for &ch in &ALL_TILE_CHANNELS {
                reqs.push((ti, ch));
            }
        }
        let captured =
            layer
                .medium
                .tile_pool()
                .capture_tiles_bytes(&self.gpu.device, &self.gpu.queue, &reqs);
        let mut map = BTreeMap::new();
        for ((ti, ch), bytes_opt) in captured {
            let key = TileChannelKey {
                layer_id: layer.id,
                tile_idx: ti,
                channel: to_snapshot_channel(ch),
            };
            let payload = match bytes_opt {
                Some(raw) => CompressedTilePayload::from_raw(&raw),
                None => CompressedTilePayload::empty(),
            };
            map.insert(key, payload);
        }
        map
    }

    pub(crate) fn capture_all_layer_tiles_compressed(
        &self,
        layer_idx: usize,
    ) -> BTreeMap<TileChannelKey, CompressedTilePayload> {
        let layer = &self.layers[layer_idx];
        if let Some(paged) = layer.paged_out.as_ref() {
            let mut map = BTreeMap::new();
            for ((ti, ch), lz4_bytes) in &paged.tiles_lz4 {
                map.insert(
                    TileChannelKey {
                        layer_id: layer.id,
                        tile_idx: *ti,
                        channel: to_snapshot_channel(*ch),
                    },
                    CompressedTilePayload {
                        lz4_bytes: Some(lz4_bytes.clone()),
                    },
                );
            }
            return map;
        }
        let captured = layer
            .medium
            .tile_pool()
            .capture_layer_tile_bytes(&self.gpu.device, &self.gpu.queue);
        let mut map = BTreeMap::new();
        for ((ti, ch), raw) in captured {
            map.insert(
                TileChannelKey {
                    layer_id: layer.id,
                    tile_idx: ti,
                    channel: to_snapshot_channel(ch),
                },
                CompressedTilePayload::from_raw(&raw),
            );
        }
        map
    }

    pub(crate) fn expand_tiles_with_halo(&self, tiles: &[u32]) -> Vec<u32> {
        let (gw, gh) = self.active_layer().medium.tile_pool().grid_dims();
        if gw == 0 || gh == 0 || tiles.is_empty() {
            return Vec::new();
        }
        let total = (gw as usize).saturating_mul(gh as usize);
        let max_tx = gw - 1;
        let max_ty = gh - 1;
        let mut marked = vec![false; total];
        for &ti in tiles {
            let tx = ti % gw;
            let ty = ti / gw;
            if ty >= gh {
                continue;
            }
            let x0 = tx.saturating_sub(1);
            let y0 = ty.saturating_sub(1);
            let x1 = (tx + 1).min(max_tx);
            let y1 = (ty + 1).min(max_ty);
            for ny in y0..=y1 {
                let row = (ny * gw) as usize;
                for nx in x0..=x1 {
                    marked[row + nx as usize] = true;
                }
            }
        }
        marked
            .into_iter()
            .enumerate()
            .filter_map(|(idx, set)| set.then_some(idx as u32))
            .collect()
    }

    pub(crate) fn encode_before_tiles_for_active_stroke(
        &mut self,
        encoder: &mut wgpu::CommandEncoder,
        tile_indices: &[u32],
    ) {
        let Some(target_layer_id) = self.stroke_undo.active_layer_id() else {
            return;
        };
        let Some(layer_idx) = self.layers.iter().position(|l| l.id == target_layer_id) else {
            return;
        };
        let tiles = self.layers[layer_idx].medium.tile_pool();
        self.stroke_undo
            .encode_before_tiles(&self.gpu.device, encoder, tiles, tile_indices);
    }

    pub(crate) fn enqueue_active_stroke_undo_async(&mut self) {
        let layer_tiles = self.stroke_undo.active_layer_id().and_then(|layer_id| {
            self.layers
                .iter()
                .position(|l| l.id == layer_id)
                .map(|idx| self.layers[idx].medium.tile_pool())
        });
        let gpu = &self.gpu;
        let mut record_err = |msg: String| gpu.record_error(msg);
        self.stroke_undo.enqueue_active_stroke_async(
            &gpu.device,
            &gpu.queue,
            layer_tiles,
            &mut self.undo_history,
            &mut record_err,
        );
    }

    pub(crate) fn poll_pending_async_undo_nonblocking(&mut self) {
        self.stroke_undo
            .poll_nonblocking(&self.gpu.device, &mut self.undo_history);
    }

    /// Synchronously flush ALL in-flight async stroke-end undo captures in FIFO order before any
    /// undo/redo, save/load, export, or layer topology mutation so semantics stay 100% deterministic.
    pub(crate) fn flush_pending_async_undo_blocking(&mut self) {
        if self.stroke_undo.is_active() {
            self.enqueue_active_stroke_undo_async();
        }
        let gpu = &self.gpu;
        let mut record_err = |msg: String| gpu.record_error(msg);
        self.stroke_undo.flush_pending_blocking(
            &gpu.device,
            &mut self.undo_history,
            &mut record_err,
        );
    }

    pub(crate) fn finalize_active_stroke_undo(&mut self) {
        self.flush_pending_async_undo_blocking();
    }

    /// Cancel an in-flight stroke (`StrokePhase::Cancel`): discard any queued `pending_dabs`,
    /// revert every GPU tile already mutated during earlier frames of the cancelled stroke
    /// (freeing newly allocated channels via CoW empty sentinels), and leave `self.undo_history`
    /// (both undo and redo stacks) completely untouched.
    pub(crate) fn cancel_active_stroke_and_revert(&mut self) {
        self.pending_dabs.clear();
        self.stroke_pipeline.reset();

        if !self.stroke_undo.is_active() {
            return;
        }

        // Flush any earlier completed strokes into the real undo stack first so they remain in
        // strict FIFO order and are never mixed into the disposable cancel rollback history.
        if self.stroke_undo.pending_count() > 0 {
            let gpu = &self.gpu;
            let mut record_err = |msg: String| gpu.record_error(msg);
            self.stroke_undo.flush_pending_blocking(
                &gpu.device,
                &mut self.undo_history,
                &mut record_err,
            );
        }

        // Resolve the cancelled stroke's CoW delta into a temporary scratch history so
        // `self.undo_history` (including its redo stack) is never modified.
        let mut scratch_history = UndoHistory::new(usize::MAX);
        let layer_tiles = self.stroke_undo.active_layer_id().and_then(|layer_id| {
            self.layers
                .iter()
                .position(|l| l.id == layer_id)
                .map(|idx| self.layers[idx].medium.tile_pool())
        });
        {
            let gpu = &self.gpu;
            let mut record_err = |msg: String| gpu.record_error(msg);
            self.stroke_undo.enqueue_active_stroke_async(
                &gpu.device,
                &gpu.queue,
                layer_tiles,
                &mut scratch_history,
                &mut record_err,
            );
            self.stroke_undo.flush_pending_blocking(
                &gpu.device,
                &mut scratch_history,
                &mut record_err,
            );
        }

        if let Some(delta) = scratch_history.pop_undo() {
            if let Err(err) = self.apply_undo_state(None, &delta.before_tiles) {
                self.record_gpu_error(format!(
                    "failed to revert cancelled stroke '{}': {err}",
                    delta.label
                ));
            }
        }
    }

    /// Mark active-layer tiles touched by wet dabs as carrying real wet/settled pigment so CoW
    /// undo above 64 active tiles captures pigmented washes of any extent without snapshotting
    /// thousands of unpainted clear-water tiles from `wet_entire_support`.
    pub(crate) fn mark_wet_pigment_tiles_on_active(&mut self, touched: &[u32]) {
        if touched.is_empty() || self.brush.tool.is_dry_media() || self.brush.tool.is_masking() {
            return;
        }
        let active_id = self.active_layer().id;
        let is_clear_water_tool = matches!(
            self.brush.tool,
            ToolKind::WaterBrush | ToolKind::AbsorbentSponge
        );
        let seeds: Vec<u32> = if !is_clear_water_tool {
            touched.to_vec()
        } else {
            // Clear water / sponge only mobilizes pigment on tiles that already carry settled
            // or tracked wet pigment.
            let entries = self.active_layer().medium.tile_pool().entries();
            let tracked = self.wet_pigment_tiles.get(&active_id);
            touched
                .iter()
                .copied()
                .filter(|&ti| {
                    tracked.is_some_and(|set| set.contains(&ti))
                        || entries
                            .get(ti as usize)
                            .is_some_and(|e| e.settled_slots.iter().any(|&s| s != UNALLOCATED_SLOT))
                })
                .collect()
        };
        if seeds.is_empty() {
            return;
        }
        let halo = self.expand_tiles_with_halo(&seeds);
        self.wet_pigment_tiles
            .entry(active_id)
            .or_default()
            .extend(halo);
    }

    /// Snapshot the active layer's currently-active tile mask before `step_simulation_batch` when
    /// tracking flow expansion from pigmented tiles into newly activated neighbor tiles.
    /// Returns `None` when no pigmented tiles are tracked or the entire grid is already active
    /// (zero cost on 4K `wet_entire_support`).
    pub(crate) fn snapshot_active_mask_for_pigment_flow(&self) -> Option<Vec<bool>> {
        let active_id = self.active_layer().id;
        if self
            .wet_pigment_tiles
            .get(&active_id)
            .is_none_or(|set| set.is_empty())
        {
            return None;
        }
        let pool = self.active_layer().medium.tile_pool();
        let (gw, gh) = pool.grid_dims();
        let total = (gw as usize).saturating_mul(gh as usize);
        let active_tiles = pool.active_tiles();
        if total == 0 || active_tiles.len() >= total {
            return None;
        }
        let mut mask = vec![false; total];
        for &ti in active_tiles {
            if let Some(slot) = mask.get_mut(ti as usize) {
                *slot = true;
            }
        }
        Some(mask)
    }

    /// Propagate `wet_pigment_tiles` across a 1-tile neighbor hop into any tile newly activated by
    /// capillary/advection flow during `step_simulation_batch`, and prune the layer set if all
    /// wet tiles retired.
    pub(crate) fn update_wet_pigment_tiles_after_sim(&mut self, prev_active_mask: Option<&[bool]>) {
        let active_id = self.active_layer().id;
        let pool = self.active_layer().medium.tile_pool();
        let active_tiles = pool.active_tiles();
        if active_tiles.is_empty() {
            self.wet_pigment_tiles.remove(&active_id);
            return;
        }
        let Some(prev_mask) = prev_active_mask else {
            return;
        };
        let (gw, gh) = pool.grid_dims();
        if gw == 0 || gh == 0 {
            return;
        }
        let max_tx = gw - 1;
        let max_ty = gh - 1;
        let Some(tracked) = self.wet_pigment_tiles.get(&active_id) else {
            return;
        };
        let mut newly_pigmented = Vec::new();
        for &ti in active_tiles {
            if prev_mask.get(ti as usize).copied().unwrap_or(false) || tracked.contains(&ti) {
                continue;
            }
            let tx = ti % gw;
            let ty = ti / gw;
            if ty >= gh {
                continue;
            }
            let mut touches_pigment = false;
            'neighbors: for ny in ty.saturating_sub(1)..=(ty + 1).min(max_ty) {
                for nx in tx.saturating_sub(1)..=(tx + 1).min(max_tx) {
                    if tracked.contains(&(ny * gw + nx)) {
                        touches_pigment = true;
                        break 'neighbors;
                    }
                }
            }
            if touches_pigment {
                newly_pigmented.push(ti);
            }
        }
        if !newly_pigmented.is_empty() {
            self.wet_pigment_tiles
                .entry(active_id)
                .or_default()
                .extend(newly_pigmented);
        }
    }

    /// Record tiles from a pre-`wet_entire_support` snapshot that already held genuine non-zero
    /// `WetBank`/`SettledBank` pigment (ignoring all-zero banks from earlier `wet_entire_support`).
    pub(crate) fn mark_rewetted_pigment_tiles_from_snapshot(
        &mut self,
        layer_id: u64,
        before_tiles: &BTreeMap<TileChannelKey, CompressedTilePayload>,
    ) {
        if before_tiles.is_empty() {
            return;
        }
        let zero_lz4 = zero_conc_bank_lz4();
        let mut seeds = Vec::new();
        for (key, payload) in before_tiles {
            if key.layer_id != layer_id {
                continue;
            }
            if !matches!(
                key.channel,
                SnapshotChannel::WetBank(_) | SnapshotChannel::SettledBank(_)
            ) {
                continue;
            }
            if let Some(lz4) = payload.lz4_bytes.as_deref() {
                if conc_bank_lz4_has_nonzero_pigment(lz4, &zero_lz4) {
                    seeds.push(key.tile_idx);
                }
            }
        }
        if !seeds.is_empty() {
            let halo = self.expand_tiles_with_halo(&seeds);
            self.wet_pigment_tiles
                .entry(layer_id)
                .or_default()
                .extend(halo);
        }
    }

    /// Prune tiles that are no longer active wet from `wet_pigment_tiles[layer_id]`.
    pub(crate) fn prune_inactive_wet_pigment_tiles(&mut self, layer_id: u64, layer_idx: usize) {
        let entries = self.layers[layer_idx].medium.tile_pool().entries();
        if let Some(set) = self.wet_pigment_tiles.get_mut(&layer_id) {
            set.retain(|&ti| {
                entries
                    .get(ti as usize)
                    .is_some_and(|e| (e.flags & TILE_FLAG_ACTIVE_WET) != 0)
            });
            if set.is_empty() {
                self.wet_pigment_tiles.remove(&layer_id);
            }
        }
    }
}

/// Precomputed LZ4 payload of an all-zero 32 KiB `WetBank`/`SettledBank` tile so clear-water
/// tiles preallocated by `wet_entire_support` skip decompression in O(1).
pub(crate) fn zero_conc_bank_lz4() -> Vec<u8> {
    lz4_flex::compress_prepend_size(&vec![0u8; CONC_BANK_TILE_BYTES as usize])
}

/// Returns `true` if a raw `f16` concentration bank tile contains any non-zero pigment mass
/// (ignoring signed zero `-0.0` bit patterns).
pub(crate) fn conc_bank_has_nonzero_pigment(raw: &[u8]) -> bool {
    let (chunks, rem) = raw.as_chunks::<8>();
    for c in chunks {
        let w = u64::from_ne_bytes(*c);
        if (w & 0x7FFF_7FFF_7FFF_7FFF) != 0 {
            return true;
        }
    }
    for c in rem.as_chunks::<2>().0 {
        let h = u16::from_le_bytes(*c);
        if (h & 0x7FFF) != 0 {
            return true;
        }
    }
    false
}

/// Returns `true` if an LZ4-compressed `WetBank`/`SettledBank` tile contains any non-zero pigment,
/// short-circuiting immediately when the payload matches `zero_bank_lz4`.
pub(crate) fn conc_bank_lz4_has_nonzero_pigment(lz4_bytes: &[u8], zero_bank_lz4: &[u8]) -> bool {
    if lz4_bytes == zero_bank_lz4 {
        return false;
    }
    match lz4_flex::decompress_size_prepended(lz4_bytes) {
        Ok(raw) => conc_bank_has_nonzero_pigment(&raw),
        Err(_) => false,
    }
}

/// Compute symmetric CoW undo/redo tile deltas for a surviving layer whose allocated
/// `(tile_idx, channel)` set may have both gained new slots (`after \ before`) and released old
/// slots (`before \ after`).
///
/// - Keys present only in `after` receive [`CompressedTilePayload::empty()`] in `before` so
///   `undo()` explicitly frees the newly allocated channel.
/// - Keys present only in `before` receive [`CompressedTilePayload::empty()`] in `after` so
///   `redo()` explicitly frees the released channel.
/// - Keys present in both maps with identical payloads are omitted to keep undo RAM compact.
pub(crate) fn diff_layer_tile_maps(
    before: BTreeMap<TileChannelKey, CompressedTilePayload>,
    after: BTreeMap<TileChannelKey, CompressedTilePayload>,
) -> (
    BTreeMap<TileChannelKey, CompressedTilePayload>,
    BTreeMap<TileChannelKey, CompressedTilePayload>,
) {
    let mut diff_before = BTreeMap::new();
    let mut diff_after = BTreeMap::new();
    let mut after_remaining = after;
    for (key, before_payload) in before {
        match after_remaining.remove(&key) {
            Some(after_payload) => {
                if before_payload != after_payload {
                    diff_before.insert(key, before_payload);
                    diff_after.insert(key, after_payload);
                }
            }
            None => {
                diff_before.insert(key, before_payload);
                diff_after.insert(key, CompressedTilePayload::empty());
            }
        }
    }
    for (key, after_payload) in after_remaining {
        diff_before.insert(key, CompressedTilePayload::empty());
        diff_after.insert(key, after_payload);
    }
    (diff_before, diff_after)
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;

    use crate::snapshot::{CompressedTilePayload, SnapshotChannel, TileChannelKey};

    use super::diff_layer_tile_maps;

    fn key(layer_id: u64, tile_idx: u32, channel: SnapshotChannel) -> TileChannelKey {
        TileChannelKey {
            layer_id,
            tile_idx,
            channel,
        }
    }

    fn payload(tag: u8) -> CompressedTilePayload {
        CompressedTilePayload {
            lz4_bytes: Some(vec![tag, tag.wrapping_add(1)]),
        }
    }

    #[test]
    fn diff_layer_tile_maps_emits_symmetric_empty_sentinels_and_omits_unchanged() {
        let k_freed = key(1, 0, SnapshotChannel::SettledBank(0));
        let k_added_dry = key(1, 5, SnapshotChannel::DryRt);
        let k_added_graphite = key(1, 7, SnapshotChannel::Graphite);
        let k_modified = key(1, 2, SnapshotChannel::DryRt);
        let k_unchanged_mask = key(1, 3, SnapshotChannel::Mask);

        let before = BTreeMap::from([
            (k_freed, payload(10)),
            (k_modified, payload(20)),
            (k_unchanged_mask, payload(30)),
        ]);
        let after = BTreeMap::from([
            (k_added_dry, payload(40)),
            (k_added_graphite, payload(50)),
            (k_modified, payload(21)),
            (k_unchanged_mask, payload(30)),
        ]);

        let (diff_before, diff_after) = diff_layer_tile_maps(before, after);

        // Unchanged channel is omitted on both sides.
        assert!(!diff_before.contains_key(&k_unchanged_mask));
        assert!(!diff_after.contains_key(&k_unchanged_mask));

        // Freed channel (before \ after) gets an empty sentinel in after for redo().
        assert_eq!(diff_before.get(&k_freed), Some(&payload(10)));
        assert_eq!(
            diff_after.get(&k_freed),
            Some(&CompressedTilePayload::empty())
        );

        // Newly allocated channels (after \ before) get empty sentinels in before for undo().
        assert_eq!(
            diff_before.get(&k_added_dry),
            Some(&CompressedTilePayload::empty())
        );
        assert_eq!(diff_after.get(&k_added_dry), Some(&payload(40)));
        assert_eq!(
            diff_before.get(&k_added_graphite),
            Some(&CompressedTilePayload::empty())
        );
        assert_eq!(diff_after.get(&k_added_graphite), Some(&payload(50)));

        // Modified channel carries both before and after payloads.
        assert_eq!(diff_before.get(&k_modified), Some(&payload(20)));
        assert_eq!(diff_after.get(&k_modified), Some(&payload(21)));
    }

    #[test]
    fn conc_bank_nonzero_detector_ignores_positive_and_negative_zero_and_detects_pigment() {
        use engine_media::CONC_BANK_TILE_BYTES;

        use super::{
            conc_bank_has_nonzero_pigment, conc_bank_lz4_has_nonzero_pigment, zero_conc_bank_lz4,
        };

        let zero_lz4 = zero_conc_bank_lz4();
        assert!(!conc_bank_lz4_has_nonzero_pigment(&zero_lz4, &zero_lz4));

        // All signed negative zero (-0.0 = 0x8000 in f16) must still report zero pigment.
        let mut neg_zero = vec![0u8; CONC_BANK_TILE_BYTES as usize];
        for pair in neg_zero.as_chunks_mut::<2>().0 {
            *pair = 0x8000u16.to_le_bytes();
        }
        assert!(!conc_bank_has_nonzero_pigment(&neg_zero));
        let neg_zero_lz4 = lz4_flex::compress_prepend_size(&neg_zero);
        assert!(!conc_bank_lz4_has_nonzero_pigment(&neg_zero_lz4, &zero_lz4));

        // A single non-zero f16 pixel (0.25 = 0x3400) must be detected.
        let mut with_pigment = vec![0u8; CONC_BANK_TILE_BYTES as usize];
        with_pigment[1024..1026].copy_from_slice(&0x3400u16.to_le_bytes());
        assert!(conc_bank_has_nonzero_pigment(&with_pigment));
        let pigment_lz4 = lz4_flex::compress_prepend_size(&with_pigment);
        assert!(conc_bank_lz4_has_nonzero_pigment(&pigment_lz4, &zero_lz4));
    }
}
