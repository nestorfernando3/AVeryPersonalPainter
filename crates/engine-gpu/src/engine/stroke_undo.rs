//! Engine-level CoW stroke undo capture, tile halo expansion, structural snapshot helpers,
//! and async staging-ring polling/flushing orchestrated over [`crate::stroke_undo::StrokeUndoRecorder`].

use std::collections::{BTreeMap, HashSet};

use engine_media::{MediumModule, MIXING_TRAY_SIZE};

use crate::engine::LayerState;
use crate::snapshot::{
    CompressedTilePayload, MixingTraySnapshot, StructuralStateSnapshot, TileChannelKey,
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
        let max_tx = gw - 1;
        let max_ty = gh - 1;
        let mut halo = HashSet::with_capacity(tiles.len().saturating_mul(2));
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
                for nx in x0..=x1 {
                    halo.insert(ny * gw + nx);
                }
            }
        }
        let mut out: Vec<u32> = halo.into_iter().collect();
        out.sort_unstable();
        out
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
}
