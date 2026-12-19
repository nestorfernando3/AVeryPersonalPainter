//! Multi-layer stack management (ADR-0003), LRU/LZ4 inactive-layer VRAM pagination,
//! memory-aware layer cap, polymorphic [`MediumModule`] / [`OpticalDescriptor`] inspection,
//! and spectral merge-down.

use std::collections::BTreeMap;
use std::sync::Arc;

use engine_core::{LayerBlendMode, LayerInfo, OpticalDescriptor, PigmentRecipe};
use engine_media::{
    DryingMode, LayerMedium, MediumKind, MediumModule, SupportGpuResources, TileChannelKind,
    WatercolorMedium, WatercolorSimParams,
};

use crate::engine::{LayerState, PagedLayerArchive};
use crate::snapshot::{CompressedTilePayload, StructuralStateSnapshot, TileChannelKey, UndoDelta};
use crate::stroke_undo::to_snapshot_channel;
use crate::{EngineError, WatercolorEngine};

/// Undo labels for metadata-only layer-property steps (shown as `⌘Z` titles).
pub(crate) const LAYER_UNDO_OPACITY: &str = "Opacidad de capa";
pub(crate) const LAYER_UNDO_VISIBILITY: &str = "Visibilidad de capa";
pub(crate) const LAYER_UNDO_LOCK: &str = "Bloqueo de capa";
pub(crate) const LAYER_UNDO_BLEND: &str = "Modo de capa";
pub(crate) const LAYER_UNDO_RENAME: &str = "Renombrar capa";

/// Window within which consecutive changes of the same property on the same layer coalesce.
pub(crate) const LAYER_PROPS_COALESCE_WINDOW: std::time::Duration =
    std::time::Duration::from_millis(1500);

impl WatercolorEngine {
    /// Estimated total GPU VRAM currently allocated by this engine (bytes):
    /// resident layers' GPU tile slabs + cotton paper support textures + sparse compositor
    /// (composite mip pyramid + sparse below/above level caches + macro-noise + dirty filter)
    /// + ceramic mixing tray + staging ring buffers.
    pub fn estimated_vram_bytes(&self) -> u64 {
        let layers_vram: u64 = self
            .layers
            .iter()
            .map(|l| l.medium.estimated_vram_bytes())
            .sum();
        let active_support_ptr = Arc::as_ptr(&self.support_gpu) as usize;
        let cached_supports_vram: u64 = self
            .support_cache
            .values()
            .filter(|s| Arc::as_ptr(s) as usize != active_support_ptr)
            .map(|s| s.vram_bytes)
            .sum();
        layers_vram
            + self.support_gpu.vram_bytes
            + cached_supports_vram
            + self.compositor.estimated_vram_bytes()
            + self.mixing_tray_vram_bytes()
            + self.stroke_undo.vram_bytes()
    }

    /// Total GPU VRAM currently held by inactive (non-selected) layers (bytes).
    pub fn inactive_layers_vram_bytes(&self) -> u64 {
        let active_idx = self.layers.active_index();
        self.layers
            .iter()
            .enumerate()
            .filter(|&(i, _)| i != active_idx)
            .map(|(_, l)| l.medium.estimated_vram_bytes())
            .sum()
    }

    /// Number of inactive layers currently paginated out to LZ4-compressed CPU RAM.
    pub fn paged_out_layer_count(&self) -> usize {
        self.layers.iter().filter(|l| l.is_paged_out()).count()
    }

    /// Total LZ4-compressed CPU RAM bytes currently held by paginated inactive layers.
    pub fn paged_out_ram_bytes(&self) -> u64 {
        self.layers
            .iter()
            .filter_map(|l| l.paged_out.as_ref().map(|p| p.compressed_bytes))
            .sum()
    }

    /// Returns `true` if layer `idx` is currently paginated out to CPU LZ4 RAM.
    pub fn is_layer_paged_out(&self, idx: usize) -> bool {
        self.layers.get(idx).is_some_and(LayerState::is_paged_out)
    }

    /// Total number of LRU inactive-layer evictions performed by this engine instance.
    pub fn layer_eviction_count(&self) -> u64 {
        self.layer_eviction_count
    }

    /// Total number of on-demand inactive-layer page-ins performed by this engine instance.
    pub fn layer_page_in_count(&self) -> u64 {
        self.layer_page_in_count
    }

    /// Configure the soft GPU VRAM residency budget for inactive layers (bytes) and immediately
    /// run LRU/LZ4 pagination if inactive layers currently exceed `budget_bytes`.
    pub fn set_inactive_layer_vram_budget(&mut self, budget_bytes: u64) {
        self.inactive_layer_vram_budget_bytes = budget_bytes;
        self.enforce_inactive_layer_vram_budget();
        self.refresh_telemetry(self.target_sim_hz());
    }

    /// Configure the memory-aware total VRAM budget ceiling (bytes) used to cap layer creation.
    pub fn set_max_vram_budget(&mut self, budget_bytes: u64) {
        self.max_vram_budget_bytes = budget_bytes;
    }

    /// Memory-aware maximum layer count permitted under the current canvas size & VRAM budget
    /// (bounded above by `crate::document::MAX_LAYERS`, always `>= 1`).
    pub fn effective_max_layers(&self) -> usize {
        let base_overhead = self.support_gpu.vram_bytes
            + self.compositor.estimated_vram_bytes()
            + self.mixing_tray_vram_bytes();
        let per_layer_floor = self.per_layer_metadata_vram_bytes().max(64 * 1024);
        if self.max_vram_budget_bytes <= base_overhead {
            return 1;
        }
        let headroom = self.max_vram_budget_bytes - base_overhead;
        let mem_cap = (headroom / per_layer_floor).max(1) as usize;
        mem_cap.min(crate::document::MAX_LAYERS)
    }

    pub(crate) fn per_layer_metadata_vram_bytes(&self) -> u64 {
        let total_tiles = self.active_layer().medium.total_tile_count().max(1) as u64;
        // Each layer keeps a tile_table (64 B/tile) + active/dirty lists (8 B/tile).
        total_tiles * 72
    }

    pub(crate) fn touch_layer(&mut self, idx: usize) {
        self.layer_lru_epoch = self.layer_lru_epoch.saturating_add(1);
        let epoch = self.layer_lru_epoch;
        if let Some(layer) = self.layers.get_mut(idx) {
            layer.last_used_epoch = epoch;
        }
    }

    /// Evict an inactive layer's GPU tile pools into LZ4-compressed CPU RAM to reclaim VRAM.
    pub(crate) fn page_out_layer(&mut self, idx: usize) -> bool {
        if idx == self.layers.active_index() || idx >= self.layers.len() {
            return false;
        }
        if self.layers[idx].is_paged_out() {
            return false;
        }
        let non_empty_tiles = self.layers[idx].medium.tile_pool().non_empty_tile_indices();
        if non_empty_tiles.is_empty() {
            return false;
        }

        let wet_state = self.layers[idx].medium.wet_state();
        let medium_kind = self.layers[idx].medium.kind();
        let optical_descriptor = self.layers[idx].medium.optical_descriptor();
        let has_graphite = self.layers[idx].medium.tile_pool().has_any_graphite();
        let has_paint = self.layers[idx].medium.tile_pool().has_any_paint();
        let has_mask = self.layers[idx].medium.tile_pool().has_any_mask();
        let has_bank3_wet_or_settled = self.layers[idx].has_bank3_wet_or_settled();
        let tiles_lz4 = self.layers[idx]
            .medium
            .tile_pool()
            .capture_layer_tile_lz4(&self.gpu.device, &self.gpu.queue);
        let compressed_bytes: u64 = tiles_lz4.iter().map(|(_, b)| b.len() as u64).sum();

        // Drop all GPU slab pools for this inactive layer via the `MediumModule` contract!
        self.layers[idx]
            .medium
            .clear_all(&self.gpu.device, &self.gpu.queue);
        self.layers[idx].paged_out = Some(PagedLayerArchive {
            tiles_lz4,
            non_empty_tiles,
            wet_state,
            medium_kind,
            optical_descriptor,
            has_graphite,
            has_paint,
            has_mask,
            has_bank3_wet_or_settled,
            compressed_bytes,
        });
        self.layer_eviction_count = self.layer_eviction_count.saturating_add(1);
        self.compositor.invalidate_bind_group();
        true
    }

    /// Transparently page a paginated layer back into GPU tile pools on demand.
    pub(crate) fn ensure_layer_resident(&mut self, idx: usize) -> Result<(), EngineError> {
        if idx >= self.layers.len() {
            return Ok(());
        }
        if let Some(archive) = self.layers[idx].paged_out.take() {
            let work: Vec<((u32, TileChannelKind), &[u8])> = archive
                .tiles_lz4
                .iter()
                .map(|(k, v)| (*k, v.as_slice()))
                .collect();
            if let Err(err) = self.layers[idx]
                .medium
                .tile_pool_mut()
                .restore_layer_tile_lz4(&self.gpu.device, &self.gpu.queue, &work)
            {
                // Restore archive on error so no user layer data is ever lost.
                self.layers[idx].paged_out = Some(archive);
                return Err(EngineError::Io(format!(
                    "failed to page layer {idx} back into GPU VRAM: {err}"
                )));
            }
            let active_idx = self.layers.active_index();
            self.layers[idx].medium.set_kind(archive.medium_kind);
            self.layers[idx]
                .medium
                .set_paused_inactive(idx != active_idx);
            self.layers[idx].medium.refresh_wet_state();
            self.layer_page_in_count = self.layer_page_in_count.saturating_add(1);
            self.compositor.invalidate_bind_group();
        }
        self.touch_layer(idx);
        Ok(())
    }

    /// Enforce `inactive_layer_vram_budget_bytes` by evicting inactive painted layers to LZ4 CPU
    /// RAM until resident inactive GPU memory fits within budget, strictly prioritizing hidden
    /// layers before visible inactive layers (then LRU within each group).
    pub(crate) fn enforce_inactive_layer_vram_budget(&mut self) {
        let active_idx = self.layers.active_index();
        while self.inactive_layers_vram_bytes() > self.inactive_layer_vram_budget_bytes {
            let victim = self
                .layers
                .iter()
                .enumerate()
                .filter(|&(i, l)| {
                    i != active_idx
                        && !l.is_paged_out()
                        && !l.medium.tile_pool().non_empty_tile_indices().is_empty()
                })
                .min_by_key(|&(_, l)| (l.visible, l.last_used_epoch))
                .map(|(i, _)| i);
            let Some(victim_idx) = victim else {
                break;
            };
            if !self.page_out_layer(victim_idx) {
                break;
            }
        }
    }

    pub(crate) fn evict_all_evictable_inactive_layers(&mut self) {
        let active_idx = self.layers.active_index();
        loop {
            let victim = self
                .layers
                .iter()
                .enumerate()
                .filter(|&(i, l)| {
                    i != active_idx
                        && !l.is_paged_out()
                        && !l.medium.tile_pool().non_empty_tile_indices().is_empty()
                })
                .min_by_key(|&(_, l)| (l.visible, l.last_used_epoch))
                .map(|(i, _)| i);
            let Some(victim_idx) = victim else {
                break;
            };
            if !self.page_out_layer(victim_idx) {
                break;
            }
        }
    }

    #[inline]
    pub(crate) fn active_layer(&self) -> &LayerState {
        self.layers.active()
    }

    #[inline]
    pub(crate) fn active_layer_mut(&mut self) -> &mut LayerState {
        self.layers.active_mut()
    }

    pub(crate) fn create_layer_with_params(
        &self,
        id: u64,
        name: String,
        canvas_dims: (u32, u32),
        support_gpu: Arc<SupportGpuResources>,
        sim_params: WatercolorSimParams,
        recipe: PigmentRecipe,
    ) -> LayerState {
        let (cw, ch) = canvas_dims;
        let mut medium = LayerMedium::watercolor(WatercolorMedium::new_shared(
            &self.gpu.device,
            &self.gpu.queue,
            cw,
            ch,
            support_gpu,
            Arc::clone(&self.pigment_uniform_buffer),
            Arc::clone(&self.pipelines),
            sim_params,
        ));
        medium.set_active_recipe(Some(recipe));
        medium.set_active_dynamics(self.brush.dynamics);
        medium.set_drying_mode(if self.drying_paused {
            DryingMode::Paused
        } else {
            DryingMode::Normal
        });
        LayerState {
            id,
            name,
            visible: true,
            opacity: 1.0,
            locked: false,
            blend_mode: LayerBlendMode::Normal,
            medium,
            last_used_epoch: self.layer_lru_epoch.saturating_add(1),
            custom_slots_dirty_mask: 0,
            paged_out: None,
        }
    }

    pub(crate) fn create_fresh_layer(&self, id: u64, name: String) -> LayerState {
        self.create_layer_with_params(
            id,
            name,
            self.config.canvas_preset.dimensions(),
            Arc::clone(&self.support_gpu),
            self.current_sim_params(),
            self.brush.recipe,
        )
    }

    pub fn layer_count(&self) -> usize {
        self.layers.len()
    }

    pub fn active_layer_index(&self) -> usize {
        self.layers.active_index()
    }

    pub fn layer_info(&self, idx: usize) -> Option<LayerInfo> {
        self.layers.get(idx).map(LayerState::info)
    }

    /// Primary [`MediumKind`] associated with layer `idx` via the [`MediumModule`] contract.
    pub fn layer_medium_kind(&self, idx: usize) -> Option<MediumKind> {
        self.layers.get(idx).map(LayerState::medium_kind)
    }

    /// Configure the [`MediumKind`] optical profile on layer `idx` and refresh compositing if active.
    pub fn set_layer_medium_kind(&mut self, idx: usize, kind: MediumKind) -> bool {
        let Some(layer) = self.layers.get_mut(idx) else {
            return false;
        };
        if let Some(paged) = layer.paged_out.as_mut() {
            paged.medium_kind = kind;
            paged.optical_descriptor =
                kind.optical_descriptor_for_state(paged.wet_state, paged.has_graphite, 0.0);
        } else {
            layer.medium.set_kind(kind);
        }
        if idx == self.layers.active_index() {
            self.active_layer_mut().medium.mark_all_tiles_dirty();
            self.composite_active_dirty_now();
        }
        true
    }

    /// Query the live ADR-0005 [`OpticalDescriptor`] emitted by layer `idx`'s [`MediumModule`].
    pub fn layer_optical_descriptor(&self, idx: usize) -> Option<OpticalDescriptor> {
        self.layers.get(idx).map(LayerState::optical_descriptor)
    }

    /// Query the live ADR-0005 [`OpticalDescriptor`] emitted by the active layer's [`MediumModule`].
    pub fn active_layer_optical_descriptor(&self) -> OpticalDescriptor {
        self.active_layer().optical_descriptor()
    }

    pub fn add_layer(&mut self, name: &str) -> usize {
        if self.layers.len() >= crate::document::MAX_LAYERS {
            log::warn!(
                "add_layer rejected: layer stack already at maximum limit ({})",
                crate::document::MAX_LAYERS
            );
            return usize::MAX;
        }
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();

        let min_new = self.per_layer_metadata_vram_bytes();
        if self.estimated_vram_bytes().saturating_add(min_new) > self.max_vram_budget_bytes
            || self.layers.len() >= self.effective_max_layers()
        {
            self.evict_all_evictable_inactive_layers();
        }
        if self.estimated_vram_bytes().saturating_add(min_new) > self.max_vram_budget_bytes
            || self.layers.len() >= self.effective_max_layers()
        {
            log::warn!(
                "add_layer rejected: memory-aware layer cap reached (layers={}, effective_max={}, est_vram={} B, max_budget={} B)",
                self.layers.len(),
                self.effective_max_layers(),
                self.estimated_vram_bytes(),
                self.max_vram_budget_bytes
            );
            return usize::MAX;
        }

        let before_meta = self.capture_structural_snapshot(false);

        let id = self.next_layer_id;
        self.next_layer_id += 1;
        let clean_name = if name.trim().is_empty() {
            format!("Capa {}", self.layers.len() + 1)
        } else {
            name.trim().to_string()
        };
        let prev_active_tiles = self.active_layer().non_empty_tile_indices();
        let new_layer = self.create_fresh_layer(id, clean_name);
        let insert_idx = self.layers.insert_above_active(new_layer);
        self.touch_layer(insert_idx);
        self.sync_active_layer_controls();
        // Adding a blank layer above active leaves `above_cache` intact and only shifts the
        // previous active layer into `below_cache` (0 GPU work if previous active was blank!).
        if !prev_active_tiles.is_empty() {
            self.rebuild_single_level_cache(true);
            self.mark_active_tiles_dirty_and_recomposite(&prev_active_tiles);
        }
        self.enforce_inactive_layer_vram_budget();

        let after_meta = self.capture_structural_snapshot(false);
        self.undo_history.push(UndoDelta {
            label: "Nueva capa".to_string(),
            before_tiles: BTreeMap::new(),
            after_tiles: BTreeMap::new(),
            before_meta: Some(before_meta),
            after_meta: Some(after_meta),
        });
        self.refresh_telemetry(self.target_sim_hz());
        insert_idx
    }

    pub fn duplicate_layer(&mut self, idx: usize) -> Option<usize> {
        if idx >= self.layers.len() || self.layers.len() >= crate::document::MAX_LAYERS {
            return None;
        }
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();

        let min_new = self.per_layer_metadata_vram_bytes();
        if self.estimated_vram_bytes().saturating_add(min_new) > self.max_vram_budget_bytes
            || self.layers.len() >= self.effective_max_layers()
        {
            self.evict_all_evictable_inactive_layers();
        }
        if self.estimated_vram_bytes().saturating_add(min_new) > self.max_vram_budget_bytes
            || self.layers.len() >= self.effective_max_layers()
        {
            log::warn!(
                "duplicate_layer rejected: memory-aware layer cap reached (layers={}, effective_max={}, est_vram={} B, max_budget={} B)",
                self.layers.len(),
                self.effective_max_layers(),
                self.estimated_vram_bytes(),
                self.max_vram_budget_bytes
            );
            return None;
        }

        let before_meta = self.capture_structural_snapshot(false);

        let id = self.next_layer_id;
        self.next_layer_id += 1;
        let src_info = self.layers[idx].info();
        let src_kind = self.layers[idx].medium_kind();
        let src_custom_mask = self.layers[idx].custom_slots_dirty_mask;
        let mut dup = self.create_fresh_layer(id, format!("{} copia", src_info.name));
        dup.visible = src_info.visible;
        dup.opacity = src_info.opacity;
        dup.blend_mode = src_info.blend_mode;
        dup.locked = false;
        dup.custom_slots_dirty_mask = src_custom_mask;
        dup.medium.set_kind(src_kind);

        let mut precomputed_after_tiles: Option<
            BTreeMap<TileChannelKey, Arc<CompressedTilePayload>>,
        > = None;
        if let Some(paged) = self.layers[idx].paged_out.as_ref() {
            // Copy LZ4 payloads directly for undo `after_tiles` instead of uploading to GPU and
            // reading back + re-compressing on CPU!
            let mut map = BTreeMap::new();
            for ((ti, ch), lz4_bytes) in &paged.tiles_lz4 {
                map.insert(
                    TileChannelKey {
                        layer_id: id,
                        tile_idx: *ti,
                        channel: to_snapshot_channel(*ch),
                    },
                    Arc::new(CompressedTilePayload {
                        lz4_bytes: Some(lz4_bytes.clone()),
                    }),
                );
            }
            precomputed_after_tiles = Some(map);

            let work: Vec<((u32, TileChannelKind), &[u8])> = paged
                .tiles_lz4
                .iter()
                .map(|(k, v)| (*k, v.as_slice()))
                .collect();
            if let Err(err) = dup.medium.tile_pool_mut().restore_layer_tile_lz4(
                &self.gpu.device,
                &self.gpu.queue,
                &work,
            ) {
                self.record_gpu_error(format!(
                    "duplicate_layer failed restoring paged layer {idx}: {err}"
                ));
                return None;
            }
            dup.medium.refresh_wet_state();
        } else {
            let mut enc = self
                .gpu
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("duplicate_layer_gpu_clone"),
                });
            self.layers[idx].medium.clone_layer_state(
                &self.gpu.device,
                &self.gpu.queue,
                &mut enc,
                dup.medium.as_module_mut(),
            );
            self.gpu.queue.submit(Some(enc.finish()));
        }

        let insert_idx = self.layers.insert_at(idx + 1, dup, true);
        if let Some(tracked) = self.wet_pigment_tiles.get(&src_info.id).cloned() {
            self.wet_pigment_tiles.insert(id, tracked);
        }
        self.touch_layer(insert_idx);
        self.sync_active_layer_controls();
        self.rebuild_caches_and_recomposite();
        self.enforce_inactive_layer_vram_budget();

        let after_tiles = precomputed_after_tiles
            .unwrap_or_else(|| self.capture_all_layer_tiles_compressed(insert_idx));
        let after_meta = self.capture_structural_snapshot(false);
        self.undo_history.push(UndoDelta {
            label: "Duplicar capa".to_string(),
            before_tiles: BTreeMap::new(),
            after_tiles,
            before_meta: Some(before_meta),
            after_meta: Some(after_meta),
        });
        self.refresh_telemetry(self.target_sim_hz());
        Some(insert_idx)
    }

    pub fn delete_layer(&mut self, idx: usize) -> bool {
        if self.layers.len() <= 1 || idx >= self.layers.len() {
            return false;
        }
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();
        let before_meta = self.capture_structural_snapshot(false);
        let before_tiles = self.capture_all_layer_tiles_compressed(idx);

        let removed_id = self.layers[idx].id;
        if self.layers.remove(idx).is_none() {
            return false;
        }
        self.wet_pigment_tiles.remove(&removed_id);
        let active_idx = self.layers.active_index();
        if let Err(err) = self.ensure_layer_resident(active_idx) {
            self.record_gpu_error(err.to_string());
        }
        self.sync_active_layer_controls();
        self.rebuild_caches_and_recomposite();
        self.enforce_inactive_layer_vram_budget();

        let after_meta = self.capture_structural_snapshot(false);
        self.undo_history.push(UndoDelta {
            label: "Eliminar capa".to_string(),
            before_tiles,
            after_tiles: BTreeMap::new(),
            before_meta: Some(before_meta),
            after_meta: Some(after_meta),
        });
        self.refresh_telemetry(self.target_sim_hz());
        true
    }

    pub fn select_layer(&mut self, idx: usize) -> bool {
        if idx >= self.layers.len() {
            return false;
        }
        if idx == self.layers.active_index() {
            return true;
        }
        self.flush_pending_dabs_on_active();
        self.finalize_active_stroke_undo();
        if let Err(err) = self.ensure_layer_resident(idx) {
            self.record_gpu_error(err.to_string());
            return false;
        }
        self.layers.select(idx);
        self.touch_layer(idx);
        self.sync_active_layer_controls();
        self.rebuild_caches_and_recomposite();
        self.enforce_inactive_layer_vram_budget();
        self.refresh_telemetry(self.target_sim_hz());
        true
    }

    pub fn move_layer(&mut self, from: usize, to: usize) -> bool {
        if from >= self.layers.len() || to >= self.layers.len() || from == to {
            return false;
        }
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();
        let before_meta = self.capture_structural_snapshot(false);

        if !self.layers.move_item(from, to) {
            return false;
        }
        self.sync_active_layer_controls();
        self.rebuild_caches_and_recomposite();
        self.enforce_inactive_layer_vram_budget();

        let after_meta = self.capture_structural_snapshot(false);
        self.undo_history.push(UndoDelta {
            label: "Reordenar capa".to_string(),
            before_tiles: BTreeMap::new(),
            after_tiles: BTreeMap::new(),
            before_meta: Some(before_meta),
            after_meta: Some(after_meta),
        });
        self.refresh_telemetry(self.target_sim_hz());
        true
    }

    pub fn set_layer_visibility(&mut self, idx: usize, visible: bool) {
        let Some(layer) = self.layers.get(idx) else {
            return;
        };
        if layer.visible == visible {
            return;
        }
        let before_meta = self.begin_layer_props_change();
        let affected_tiles = match self.layers.get_mut(idx) {
            Some(layer) => {
                layer.visible = visible;
                layer.non_empty_tile_indices()
            }
            None => return,
        };
        let active_idx = self.layers.active_index();
        if idx == active_idx {
            self.mark_active_tiles_dirty_and_recomposite(&affected_tiles);
        } else {
            self.rebuild_single_level_cache(idx < active_idx);
            self.mark_active_tiles_dirty_and_recomposite(&affected_tiles);
            if !visible {
                self.enforce_inactive_layer_vram_budget();
            }
        }
        self.record_layer_props_undo(LAYER_UNDO_VISIBILITY, idx, before_meta);
    }

    pub fn set_layer_opacity(&mut self, idx: usize, opacity: f32) {
        let op = if opacity.is_finite() {
            opacity.clamp(0.0, 1.0)
        } else {
            1.0
        };
        let Some(layer) = self.layers.get(idx) else {
            return;
        };
        if (layer.opacity - op).abs() < 1e-4 {
            return;
        }
        let before_meta = self.begin_layer_props_change();
        let (is_visible, affected_tiles) = match self.layers.get_mut(idx) {
            Some(layer) => {
                layer.opacity = op;
                (layer.visible, layer.non_empty_tile_indices())
            }
            None => return,
        };
        if is_visible && !affected_tiles.is_empty() {
            let active_idx = self.layers.active_index();
            if idx == active_idx {
                self.mark_active_tiles_dirty_and_recomposite(&affected_tiles);
            } else {
                self.rebuild_single_level_cache(idx < active_idx);
                self.mark_active_tiles_dirty_and_recomposite(&affected_tiles);
            }
        }
        self.record_layer_props_undo(LAYER_UNDO_OPACITY, idx, before_meta);
    }

    pub fn set_layer_locked(&mut self, idx: usize, locked: bool) {
        match self.layers.get(idx) {
            Some(layer) if layer.locked != locked => {}
            _ => return,
        }
        let before_meta = self.begin_layer_props_change();
        if let Some(layer) = self.layers.get_mut(idx) {
            layer.locked = locked;
        }
        self.record_layer_props_undo(LAYER_UNDO_LOCK, idx, before_meta);
    }

    pub fn set_layer_blend_mode(&mut self, idx: usize, blend_mode: LayerBlendMode) -> bool {
        let Some(layer) = self.layers.get(idx) else {
            return false;
        };
        if layer.blend_mode == blend_mode {
            return true;
        }
        let before_meta = self.begin_layer_props_change();
        let (is_visible, affected_tiles) = match self.layers.get_mut(idx) {
            Some(layer) => {
                layer.blend_mode = blend_mode;
                (layer.visible, layer.non_empty_tile_indices())
            }
            None => return false,
        };
        if is_visible && !affected_tiles.is_empty() {
            let active_idx = self.layers.active_index();
            if idx == active_idx {
                self.mark_active_tiles_dirty_and_recomposite(&affected_tiles);
            } else {
                self.rebuild_single_level_cache(idx < active_idx);
                self.mark_active_tiles_dirty_and_recomposite(&affected_tiles);
            }
        }
        self.record_layer_props_undo(LAYER_UNDO_BLEND, idx, before_meta);
        true
    }

    pub fn rename_layer(&mut self, idx: usize, name: &str) {
        let trimmed = name.trim();
        match self.layers.get(idx) {
            Some(layer) if !trimmed.is_empty() && layer.name != trimmed => {}
            _ => return,
        }
        let before_meta = self.begin_layer_props_change();
        if let Some(layer) = self.layers.get_mut(idx) {
            layer.name = trimmed.to_string();
        }
        self.record_layer_props_undo(LAYER_UNDO_RENAME, idx, before_meta);
    }

    /// Snapshot the layer stack before a property change (opacity, visibility, lock, blend, name).
    /// Pending dabs and async undo are flushed so the property step lands after the last stroke.
    fn begin_layer_props_change(&mut self) -> StructuralStateSnapshot {
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();
        self.capture_structural_snapshot(false)
    }

    /// Push a metadata-only undo step for a layer-property change. Consecutive changes of the
    /// same property on the same layer within [`LAYER_PROPS_COALESCE_WINDOW`] (a slider drag)
    /// amend the previous step instead of flooding the history.
    fn record_layer_props_undo(
        &mut self,
        label: &'static str,
        idx: usize,
        before_meta: StructuralStateSnapshot,
    ) {
        let Some(layer_id) = self.layers.get(idx).map(|l| l.id) else {
            return;
        };
        let after_meta = self.capture_structural_snapshot(false);
        let now = std::time::Instant::now();
        let coalesce = matches!(
            self.last_layer_props_undo,
            Some((prev_label, prev_id, at))
                if prev_label == label
                    && prev_id == layer_id
                    && now.duration_since(at) <= LAYER_PROPS_COALESCE_WINDOW
        ) && self.undo_history.peek_undo_label() == Some(label)
            && self.undo_history.redo_is_empty();
        if !(coalesce && self.undo_history.amend_top_after_meta(after_meta.clone())) {
            self.undo_history.push(UndoDelta {
                label: label.to_string(),
                before_tiles: BTreeMap::new(),
                after_tiles: BTreeMap::new(),
                before_meta: Some(before_meta),
                after_meta: Some(after_meta),
            });
        }
        self.last_layer_props_undo = Some((label, layer_id, now));
        self.refresh_telemetry(self.target_sim_hz());
    }

    pub fn merge_layer_down(&mut self, idx: usize) -> bool {
        if idx == 0 || idx >= self.layers.len() {
            return false;
        }
        if self.layers[idx].locked || self.layers[idx - 1].locked {
            return false;
        }
        self.flush_pending_dabs_on_active();
        self.finalize_active_stroke_undo();

        let before_meta = self.capture_structural_snapshot(false);
        let before_bottom_tiles = self.capture_all_layer_tiles_compressed(idx - 1);
        let before_top_tiles = self.capture_all_layer_tiles_compressed(idx);

        // Transparently page both layers back into VRAM before GPU Kubelka merge.
        if let Err(err) = self.ensure_layer_resident(idx) {
            self.record_gpu_error(err.to_string());
            return false;
        }
        if let Err(err) = self.ensure_layer_resident(idx - 1) {
            self.record_gpu_error(err.to_string());
            return false;
        }

        // ADR-0003: Run dry_instantly + full settled->dry_RT consolidation on BOTH layers before merging!
        self.layers[idx]
            .medium
            .consolidate_settled_into_dry_rt(&self.gpu.device, &self.gpu.queue);
        self.layers[idx].custom_slots_dirty_mask = 0;
        self.layers[idx - 1]
            .medium
            .consolidate_settled_into_dry_rt(&self.gpu.device, &self.gpu.queue);
        self.layers[idx - 1].custom_slots_dirty_mask = 0;
        self.compositor.bump_dry_rt_gen();

        let top_opacity = if self.layers[idx].visible {
            self.layers[idx].opacity
        } else {
            0.0
        };
        let top_blend_mode = self.layers[idx].blend_mode;
        if top_opacity > 0.001 {
            if let Some((bottom_layer, top_layer)) = self.layers.split_adjacent_pair_mut(idx) {
                self.compositor.merge_layer_down_gpu(
                    &self.gpu.device,
                    &self.gpu.queue,
                    bottom_layer.medium.as_module_mut(),
                    top_layer.medium.as_module(),
                    top_opacity,
                    top_blend_mode,
                );
            }
        }

        let top_id = self.layers[idx].id;
        let bottom_id = self.layers[idx - 1].id;
        self.layers.remove(idx);
        self.wet_pigment_tiles.remove(&top_id);
        self.wet_pigment_tiles.remove(&bottom_id);
        self.layers.select(idx - 1);
        self.touch_layer(idx - 1);
        self.sync_active_layer_controls();
        self.rebuild_caches_and_recomposite();
        self.enforce_inactive_layer_vram_budget();

        let after_bottom_tiles =
            self.capture_all_layer_tiles_compressed(self.layers.active_index());
        let (mut before_tiles, after_tiles) = crate::engine::stroke_undo::diff_layer_tile_maps(
            before_bottom_tiles,
            after_bottom_tiles,
        );
        before_tiles.extend(before_top_tiles);
        let after_meta = self.capture_structural_snapshot(false);
        self.undo_history.push(UndoDelta {
            label: "Fusionar hacia abajo".to_string(),
            before_tiles,
            after_tiles,
            before_meta: Some(before_meta),
            after_meta: Some(after_meta),
        });
        self.refresh_telemetry(self.target_sim_hz());
        true
    }
}

#[cfg(test)]
mod tests {
    use engine_core::{LayerBlendMode, PigmentId, ToolKind};

    use crate::engine::test_helpers::{helper_mean_luma_rect, helper_stroke_line};
    use crate::{EngineConfig, WatercolorEngine};

    #[test]
    fn layer_blend_modes_normal_multiply_glaze_screen_light_and_merge_down() {
        let setup_two_layer_engine = || -> WatercolorEngine {
            let mut engine =
                WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
            let mut t = 0.0f64;

            engine.set_tool(ToolKind::WatercolorMop);
            engine.set_pigment(PigmentId::UltramarineBlue);
            engine.set_brush_size(220.0);
            engine.set_brush_water(0.74);
            engine.set_brush_load(0.90);
            helper_stroke_line(
                &mut engine,
                [760.0, 1024.0],
                [1288.0, 1024.0],
                20,
                0.90,
                1.25,
                &mut t,
            );
            engine.step_simulation_headless(12, 1.0 / 60.0);
            engine.dry_instantly();

            engine.add_layer("Veladura / Luz");
            engine.set_tool(ToolKind::GouacheOpaque);
            engine.set_pigment(PigmentId::YellowOchre);
            engine.set_brush_size(200.0);
            engine.set_brush_water(0.32);
            engine.set_brush_load(0.94);
            helper_stroke_line(
                &mut engine,
                [760.0, 1024.0],
                [1288.0, 1024.0],
                20,
                0.90,
                1.25,
                &mut t,
            );
            engine.step_simulation_headless(6, 1.0 / 60.0);
            engine.dry_instantly();
            engine
        };

        let mut engine = setup_two_layer_engine();

        assert!(engine.set_layer_blend_mode(1, LayerBlendMode::Normal));
        let rgba_normal = engine.render_to_rgba8_display_p3(512, 512).unwrap();
        let luma_normal = helper_mean_luma_rect(&rgba_normal, 512, 512, 232, 244, 280, 268);

        assert!(engine.set_layer_blend_mode(1, LayerBlendMode::MultiplyGlaze));
        let rgba_multiply = engine.render_to_rgba8_display_p3(512, 512).unwrap();
        let luma_multiply = helper_mean_luma_rect(&rgba_multiply, 512, 512, 232, 244, 280, 268);

        assert!(engine.set_layer_blend_mode(1, LayerBlendMode::ScreenLight));
        let rgba_screen = engine.render_to_rgba8_display_p3(512, 512).unwrap();
        let luma_screen = helper_mean_luma_rect(&rgba_screen, 512, 512, 232, 244, 280, 268);

        assert!(
            luma_multiply < luma_normal - 18.0,
            "MultiplyGlaze ({luma_multiply:.1}) must richly deepen shadows below Normal ({luma_normal:.1})"
        );
        assert!(
            luma_screen > luma_normal + 18.0,
            "ScreenLight ({luma_screen:.1}) must luminously lift highlights above Normal ({luma_normal:.1})"
        );
        for (tag, buf) in [
            ("Normal", &rgba_normal),
            ("MultiplyGlaze", &rgba_multiply),
            ("ScreenLight", &rgba_screen),
        ] {
            for px in buf.as_chunks::<4>().0 {
                assert_eq!(px[3], 255, "{tag}: alpha must remain opaque 255");
            }
        }

        assert!(engine.select_layer(0));
        assert!(engine.set_layer_blend_mode(1, LayerBlendMode::MultiplyGlaze));
        let above_multiply_luma = helper_mean_luma_rect(
            &engine.render_to_rgba8_display_p3(512, 512).unwrap(),
            512,
            512,
            232,
            244,
            280,
            268,
        );
        assert!(engine.set_layer_blend_mode(1, LayerBlendMode::ScreenLight));
        let above_screen_luma = helper_mean_luma_rect(
            &engine.render_to_rgba8_display_p3(512, 512).unwrap(),
            512,
            512,
            232,
            244,
            280,
            268,
        );
        assert!(
            above_multiply_luma < luma_normal - 15.0,
            "above_cache_RT MultiplyGlaze ({above_multiply_luma:.1}) must deepen below Normal ({luma_normal:.1})"
        );
        assert!(
            above_screen_luma > luma_normal + 15.0,
            "above_cache_RT ScreenLight ({above_screen_luma:.1}) must lift above Normal ({luma_normal:.1})"
        );

        {
            let mut eng_mul = setup_two_layer_engine();
            assert!(eng_mul.set_layer_blend_mode(1, LayerBlendMode::MultiplyGlaze));
            let pre_luma = helper_mean_luma_rect(
                &eng_mul.render_to_rgba8_display_p3(512, 512).unwrap(),
                512,
                512,
                232,
                244,
                280,
                268,
            );
            assert!(eng_mul.merge_layer_down(1));
            assert_eq!(eng_mul.layer_count(), 1);
            let post_luma = helper_mean_luma_rect(
                &eng_mul.render_to_rgba8_display_p3(512, 512).unwrap(),
                512,
                512,
                232,
                244,
                280,
                268,
            );
            assert!(
                (post_luma - pre_luma).abs() < 8.0,
                "merge_layer_down(MultiplyGlaze) must preserve blended look (pre={pre_luma:.1}, post={post_luma:.1})"
            );
        }

        {
            let mut eng_scr = setup_two_layer_engine();
            assert!(eng_scr.set_layer_blend_mode(1, LayerBlendMode::ScreenLight));
            let pre_luma = helper_mean_luma_rect(
                &eng_scr.render_to_rgba8_display_p3(512, 512).unwrap(),
                512,
                512,
                232,
                244,
                280,
                268,
            );
            assert!(eng_scr.merge_layer_down(1));
            assert_eq!(eng_scr.layer_count(), 1);
            let post_luma = helper_mean_luma_rect(
                &eng_scr.render_to_rgba8_display_p3(512, 512).unwrap(),
                512,
                512,
                232,
                244,
                280,
                268,
            );
            assert!(
                (post_luma - pre_luma).abs() < 8.0,
                "merge_layer_down(ScreenLight) must preserve blended look (pre={pre_luma:.1}, post={post_luma:.1})"
            );
        }
    }

    #[test]
    fn merge_layer_down_undo_redo_preserves_exact_tile_pool_stats() {
        use engine_media::MediumModule;

        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
        let mut t = 0.0f64;

        // Bottom layer: wet+settled wash (no DryRt), plus graphite and masking fluid.
        engine.set_tool(ToolKind::WatercolorRound);
        engine.set_pigment(PigmentId::UltramarineBlue);
        engine.set_brush_size(110.0);
        engine.set_brush_water(0.75);
        engine.set_brush_load(0.85);
        helper_stroke_line(
            &mut engine,
            [320.0, 320.0],
            [520.0, 320.0],
            12,
            0.85,
            1.2,
            &mut t,
        );
        engine.step_simulation_headless(8, 1.0 / 60.0);

        engine.set_tool(ToolKind::Graphite6B);
        engine.set_brush_size(48.0);
        helper_stroke_line(
            &mut engine,
            [320.0, 900.0],
            [520.0, 900.0],
            12,
            0.90,
            1.2,
            &mut t,
        );

        engine.set_tool(ToolKind::MaskingFluid);
        engine.set_brush_size(64.0);
        helper_stroke_line(
            &mut engine,
            [320.0, 1450.0],
            [520.0, 1450.0],
            12,
            0.95,
            1.2,
            &mut t,
        );

        // Top layer: disjoint wash + disjoint graphite + disjoint mask.
        let top = engine.add_layer("Superior");
        assert_eq!(top, 1);
        engine.set_tool(ToolKind::WatercolorRound);
        engine.set_pigment(PigmentId::AlizarinCrimson);
        engine.set_brush_size(110.0);
        engine.set_brush_water(0.70);
        engine.set_brush_load(0.85);
        helper_stroke_line(
            &mut engine,
            [1350.0, 320.0],
            [1600.0, 320.0],
            12,
            0.85,
            1.2,
            &mut t,
        );
        engine.step_simulation_headless(6, 1.0 / 60.0);
        engine.dry_instantly();

        engine.set_tool(ToolKind::Graphite6B);
        engine.set_brush_size(48.0);
        helper_stroke_line(
            &mut engine,
            [1350.0, 900.0],
            [1600.0, 900.0],
            12,
            0.90,
            1.2,
            &mut t,
        );
        engine.flush_pending_undo();

        let pre_l0 = engine.layers[0].medium.tile_stats();
        let pre_l1 = engine.layers[1].medium.tile_stats();
        assert_eq!(pre_l0.dry_rt_tiles, 0);
        assert!(pre_l0.settled_tiles > 0 && pre_l0.active_wet_tiles > 0);
        assert!(pre_l0.graphite_tiles > 0 && pre_l0.mask_tiles > 0);

        assert!(engine.merge_layer_down(1));
        let post_merge = engine.layers[0].medium.tile_stats();
        assert!(post_merge.dry_rt_tiles > 0);
        assert_eq!(post_merge.settled_tiles, 0);
        assert_eq!(post_merge.active_wet_tiles, 0);
        assert!(post_merge.graphite_tiles > pre_l0.graphite_tiles);
        assert_eq!(post_merge.mask_tiles, pre_l0.mask_tiles);

        assert!(engine.undo());
        let undo_l0 = engine.layers[0].medium.tile_stats();
        let undo_l1 = engine.layers[1].medium.tile_stats();
        assert_eq!(undo_l0.dry_rt_tiles, pre_l0.dry_rt_tiles);
        assert_eq!(undo_l0.settled_tiles, pre_l0.settled_tiles);
        assert_eq!(undo_l0.active_wet_tiles, pre_l0.active_wet_tiles);
        assert_eq!(undo_l0.graphite_tiles, pre_l0.graphite_tiles);
        assert_eq!(undo_l0.mask_tiles, pre_l0.mask_tiles);
        assert_eq!(undo_l1.dry_rt_tiles, pre_l1.dry_rt_tiles);
        assert_eq!(undo_l1.settled_tiles, pre_l1.settled_tiles);
        assert_eq!(undo_l1.graphite_tiles, pre_l1.graphite_tiles);
        assert_eq!(undo_l1.mask_tiles, pre_l1.mask_tiles);

        assert!(engine.redo());
        let redo_l0 = engine.layers[0].medium.tile_stats();
        assert_eq!(redo_l0.dry_rt_tiles, post_merge.dry_rt_tiles);
        assert_eq!(redo_l0.settled_tiles, post_merge.settled_tiles);
        assert_eq!(redo_l0.active_wet_tiles, post_merge.active_wet_tiles);
        assert_eq!(redo_l0.graphite_tiles, post_merge.graphite_tiles);
        assert_eq!(redo_l0.mask_tiles, post_merge.mask_tiles);
    }
}
