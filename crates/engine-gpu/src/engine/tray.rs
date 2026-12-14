//! Live GPU ceramic mixing tray interactions, well geometry queries, dirty-tracked RGBA8
//! render cache, and dirty-tracked LZ4 snapshot cache for undo/save.

use std::collections::BTreeMap;
use std::sync::Arc;

use engine_core::{MixingTrayToolMode, PigmentRecipe};
use engine_media::{
    snap_logical_point_into_nearest_well, CeramicMixingTray, MIXING_TRAY_SIZE,
    MIXING_TRAY_WELL_CENTERS, MIXING_TRAY_WELL_COUNT,
};

use crate::snapshot::{MixingTraySnapshot, UndoDelta};
use crate::{EngineError, WatercolorEngine};

impl WatercolorEngine {
    pub(crate) fn mixing_tray_vram_bytes(&self) -> u64 {
        self.mixing_tray
            .as_ref()
            .map_or(0, CeramicMixingTray::vram_bytes)
    }

    /// Number of blocking GPU readbacks performed by `render_mixing_tray_rgba8`.
    pub fn tray_render_readback_count(&self) -> u64 {
        self.tray_render_readback_count
    }

    /// Number of blocking GPU readbacks performed for mixing-tray LZ4 snapshots.
    pub fn tray_snapshot_readback_count(&self) -> u64 {
        self.tray_snapshot_readback_count
    }

    pub(crate) fn capture_tray_lz4_cached(&mut self) -> Arc<[u8]> {
        if self.mixing_tray.is_none() {
            // Untouched clean porcelain tray: empty LZ4 slice represents a pristine tray
            // with 0 GPU readbacks and 0 VRAM allocation.
            return Arc::from(&[][..]);
        }
        if !self.tray_snapshot_dirty {
            if let Some(cached) = self.cached_tray_lz4.as_ref() {
                return Arc::clone(cached);
            }
        }
        let lz4_vec = self
            .mixing_tray
            .as_ref()
            .expect("checked is_some above")
            .capture_lz4_snapshot(&self.gpu.device, &self.gpu.queue);
        let shared: Arc<[u8]> = Arc::from(lz4_vec);
        self.tray_snapshot_readback_count = self.tray_snapshot_readback_count.saturating_add(1);
        self.cached_tray_lz4 = Some(Arc::clone(&shared));
        self.cached_tray_snapshot = None;
        self.tray_snapshot_dirty = false;
        shared
    }

    /// Capture a shared `Arc<MixingTraySnapshot>` for undo metadata, reusing the exact same
    /// `Arc` across consecutive snapshots when neither tray pixels nor recipe/pigment-set changed.
    pub(crate) fn capture_tray_snapshot_shared(&mut self) -> Arc<MixingTraySnapshot> {
        if !self.tray_snapshot_dirty {
            if let Some(cached) = self.cached_tray_snapshot.as_ref() {
                if cached.pigment_set == self.pigment_set
                    && cached.active_recipe == self.brush.recipe
                {
                    return Arc::clone(cached);
                }
            }
        }
        let tray_lz4 = self.capture_tray_lz4_cached();
        let snap = Arc::new(MixingTraySnapshot {
            width: MIXING_TRAY_SIZE,
            height: MIXING_TRAY_SIZE,
            pigment_set: self.pigment_set,
            active_recipe: self.brush.recipe,
            tray_lz4: tray_lz4.to_vec(),
        });
        self.cached_tray_snapshot = Some(Arc::clone(&snap));
        snap
    }

    pub fn deposit_pigment_on_mixing_tray(
        &mut self,
        slot: u32,
        x: f32,
        y: f32,
        water: f32,
        load: f32,
    ) {
        self.flush_pending_async_undo_blocking();
        if self.pending_tray_undo.is_some() {
            self.commit_mixing_tray_stroke();
        }
        let before_meta = self.capture_structural_snapshot(true);
        let picked = {
            let device = &self.gpu.device;
            let queue = &self.gpu.queue;
            let pigment_buf = &self.pigment_uniform_buffer;
            let tray = self
                .mixing_tray
                .get_or_insert_with(|| CeramicMixingTray::new(device, Arc::clone(pigment_buf)));
            tray.deposit_pigment_dollop(device, queue, slot, x, y, water, load)
        };
        self.tray_render_dirty = true;
        self.tray_snapshot_dirty = true;
        self.cached_tray_snapshot = None;
        self.set_pigment_recipe(picked);
        let after_meta = self.capture_structural_snapshot(true);
        self.undo_history.push(UndoDelta {
            label: "Depositar pigmento en porcelana".to_string(),
            before_tiles: BTreeMap::new(),
            after_tiles: BTreeMap::new(),
            before_meta: Some(before_meta),
            after_meta: Some(after_meta),
        });
        self.refresh_telemetry(self.target_sim_hz());
    }

    pub fn mixing_tray_dimension() -> u32 {
        MIXING_TRAY_SIZE
    }

    /// Exact logical `[0..512]` `(x, y)` centers for all 5 sculpted porcelain mixing wells
    /// (4 upper mixing cups + 1 wide lower wash terrace), guaranteed strictly inside each basin.
    pub fn mixing_tray_well_centers() -> [[f32; 2]; MIXING_TRAY_WELL_COUNT] {
        MIXING_TRAY_WELL_CENTERS
    }

    /// Snap any logical `[0..512]` mixing tray coordinate cleanly inside the nearest porcelain well.
    /// Returns `([snapped_x, snapped_y], well_id)`.
    pub fn snap_mixing_tray_point(x: f32, y: f32) -> ([f32; 2], u32) {
        snap_logical_point_into_nearest_well(x, y)
    }

    pub fn mixing_tray_brush_radius_norm(pressure: f32, mode: MixingTrayToolMode) -> f32 {
        CeramicMixingTray::brush_radius_normalized(pressure, mode)
    }

    pub fn stroke_mixing_tray(
        &mut self,
        x: f32,
        y: f32,
        prev_x: f32,
        prev_y: f32,
        pressure: f32,
        is_start: bool,
    ) {
        self.stroke_mixing_tray_with_mode(
            x,
            y,
            prev_x,
            prev_y,
            pressure,
            is_start,
            MixingTrayToolMode::MixBrush,
        );
    }

    #[allow(clippy::too_many_arguments)]
    pub fn stroke_mixing_tray_with_mode(
        &mut self,
        x: f32,
        y: f32,
        prev_x: f32,
        prev_y: f32,
        pressure: f32,
        is_start: bool,
        mode: MixingTrayToolMode,
    ) {
        if mode == MixingTrayToolMode::SampleOnly && self.mixing_tray.is_none() {
            return;
        }
        if is_start && mode != MixingTrayToolMode::SampleOnly {
            self.flush_pending_async_undo_blocking();
            if self.pending_tray_undo.is_some() {
                self.commit_mixing_tray_stroke();
            }
            self.pending_tray_undo = Some(self.capture_structural_snapshot(true));
        }
        let picked = {
            let device = &self.gpu.device;
            let queue = &self.gpu.queue;
            let pigment_buf = &self.pigment_uniform_buffer;
            let recipe = self.brush.recipe;
            let tray = self
                .mixing_tray
                .get_or_insert_with(|| CeramicMixingTray::new(device, Arc::clone(pigment_buf)));
            tray.stroke_with_mode(
                device, queue, x, y, prev_x, prev_y, pressure, is_start, mode, &recipe,
            )
        };
        if mode != MixingTrayToolMode::SampleOnly {
            self.tray_render_dirty = true;
            self.tray_snapshot_dirty = true;
            self.cached_tray_snapshot = None;
        }
        if matches!(
            mode,
            MixingTrayToolMode::MixBrush | MixingTrayToolMode::SampleOnly
        ) {
            self.set_pigment_recipe(picked);
        }
    }

    /// Commit any pending interactive mixing-tray stroke snapshot into the document Undo history.
    pub fn commit_mixing_tray_stroke(&mut self) {
        if let Some(before_meta) = self.pending_tray_undo.take() {
            self.flush_pending_async_undo_blocking();
            let after_meta = self.capture_structural_snapshot(true);
            self.undo_history.push(UndoDelta {
                label: "Mezcla en porcelana".to_string(),
                before_tiles: BTreeMap::new(),
                after_tiles: BTreeMap::new(),
                before_meta: Some(before_meta),
                after_meta: Some(after_meta),
            });
            self.refresh_telemetry(self.target_sim_hz());
        }
    }

    pub fn sample_mixing_tray(&mut self, x: f32, y: f32) -> PigmentRecipe {
        let Some(tray) = self.mixing_tray.as_ref() else {
            return self.brush.recipe;
        };
        let sampled = tray.sample(&self.gpu.device, &self.gpu.queue, x, y, &self.brush.recipe);
        self.set_pigment_recipe(sampled);
        sampled
    }

    pub fn clear_mixing_tray(&mut self) {
        self.flush_pending_async_undo_blocking();
        if self.pending_tray_undo.is_some() {
            self.commit_mixing_tray_stroke();
        }
        let before_meta = self.capture_structural_snapshot(true);
        if let Some(tray) = self.mixing_tray.as_mut() {
            tray.clear(&self.gpu.device, &self.gpu.queue);
        }
        self.tray_render_dirty = true;
        self.tray_snapshot_dirty = true;
        self.cached_tray_snapshot = None;
        let after_meta = self.capture_structural_snapshot(true);
        self.undo_history.push(UndoDelta {
            label: "Limpiar bandeja de mezcla".to_string(),
            before_tiles: BTreeMap::new(),
            after_tiles: BTreeMap::new(),
            before_meta: Some(before_meta),
            after_meta: Some(after_meta),
        });
        self.refresh_telemetry(self.telemetry.sim_hz.max(30.0));
    }

    /// Render the ceramic mixing tray and return a borrowed RGBA8 slice (zero-clone cache hit,
    /// reusing `cached_tray_rgba8` in place via `render_rgba8_into` to eliminate 1.8 MiB heap
    /// allocations per dirty render and zero extra copy across FFI).
    pub fn render_mixing_tray_rgba8_slice(&mut self) -> Result<&[u8], EngineError> {
        if self.tray_render_dirty || self.cached_tray_rgba8.is_none() {
            let buf = self.cached_tray_rgba8.get_or_insert_with(Vec::new);
            let device = &self.gpu.device;
            let queue = &self.gpu.queue;
            let pigment_buf = &self.pigment_uniform_buffer;
            let tray = self
                .mixing_tray
                .get_or_insert_with(|| CeramicMixingTray::new(device, Arc::clone(pigment_buf)));
            if let Err(err) = tray.render_rgba8_into(device, queue, buf) {
                self.cached_tray_rgba8 = None;
                return Err(EngineError::Readback(err));
            }
            self.tray_render_readback_count = self.tray_render_readback_count.saturating_add(1);
            self.tray_render_dirty = false;
        }
        Ok(self
            .cached_tray_rgba8
            .as_deref()
            .expect("cached_tray_rgba8 populated above"))
    }

    pub fn render_mixing_tray_rgba8(&mut self) -> Result<Vec<u8>, EngineError> {
        self.render_mixing_tray_rgba8_slice().map(|s| s.to_vec())
    }
}

#[cfg(test)]
mod tests {
    use engine_core::{MixingTrayToolMode, PigmentId};
    use engine_media::{snap_logical_point_into_nearest_well, MIXING_TRAY_WELL_CENTERS};

    use crate::{EngineConfig, WatercolorEngine};

    #[test]
    fn mixing_tray_divider_drop_snaps_into_nearest_well_with_positive_gpu_concentration() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");

        let divider_coords = [
            (132.0f32, 128.0f32),
            (256.0, 128.0),
            (380.0, 128.0),
            (256.0, 250.0),
        ];

        for (i, &(x, y)) in divider_coords.iter().enumerate() {
            engine.clear_mixing_tray();
            let ([sx, sy], well_id) = snap_logical_point_into_nearest_well(x, y);
            engine.deposit_pigment_on_mixing_tray(PigmentId::PyrrolRed as u32, x, y, 0.76, 0.90);
            let conc_snapped = engine.mixing_tray.as_ref().unwrap().sample_total_concentration_at(
                &engine.gpu.device,
                &engine.gpu.queue,
                sx,
                sy,
            );
            let conc_divider = engine.mixing_tray.as_ref().unwrap().sample_total_concentration_at(
                &engine.gpu.device,
                &engine.gpu.queue,
                x,
                y,
            );
            assert!(
                conc_snapped > 0.05,
                "case {i}: divider drop ({x}, {y}) -> snapped ({sx:.1}, {sy:.1}) well {well_id} must deposit pigment conc > 0.05, got {conc_snapped:.4}"
            );
            assert!(
                conc_divider < 1e-4,
                "case {i}: raised porcelain divider crest at ({x}, {y}) must stay spotless (conc={conc_divider:.4})"
            );
        }
    }

    #[test]
    fn mixing_tray_deposit_and_stroke_undo_redo_restore_clean_porcelain() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");

        let clean_rgba = engine
            .render_mixing_tray_rgba8()
            .expect("render clean porcelain tray");
        let [cx, cy] = MIXING_TRAY_WELL_CENTERS[0];

        engine.deposit_pigment_on_mixing_tray(PigmentId::PyrrolRed as u32, cx, cy, 0.78, 0.90);
        assert!(engine.can_undo());
        assert_eq!(engine.telemetry().undo_steps, 1);
        let conc_after_deposit = engine.mixing_tray.as_ref().unwrap().sample_total_concentration_at(
            &engine.gpu.device,
            &engine.gpu.queue,
            cx,
            cy,
        );
        assert!(
            conc_after_deposit > 0.15,
            "expected positive pigment concentration after deposit, got {conc_after_deposit}"
        );
        let after_deposit_rgba = engine
            .render_mixing_tray_rgba8()
            .expect("render post-deposit tray");
        assert_ne!(after_deposit_rgba, clean_rgba);

        let [tx, ty] = MIXING_TRAY_WELL_CENTERS[4];
        engine.set_pigment(PigmentId::UltramarineBlue);
        engine.stroke_mixing_tray_with_mode(
            tx - 30.0,
            ty,
            tx - 30.0,
            ty,
            0.85,
            true,
            MixingTrayToolMode::MixBrush,
        );
        engine.stroke_mixing_tray_with_mode(
            tx + 30.0,
            ty,
            tx - 30.0,
            ty,
            0.85,
            false,
            MixingTrayToolMode::MixBrush,
        );
        engine.commit_mixing_tray_stroke();
        assert_eq!(engine.telemetry().undo_steps, 2);
        let after_stroke_rgba = engine
            .render_mixing_tray_rgba8()
            .expect("render post-stroke tray");
        assert_ne!(after_stroke_rgba, after_deposit_rgba);

        assert!(engine.undo());
        let after_undo1_rgba = engine
            .render_mixing_tray_rgba8()
            .expect("render after first undo");
        assert_eq!(
            after_undo1_rgba, after_deposit_rgba,
            "first undo must restore exact pre-stroke dollop state"
        );

        assert!(engine.undo());
        let after_undo2_rgba = engine
            .render_mixing_tray_rgba8()
            .expect("render after second undo");
        assert_eq!(
            after_undo2_rgba, clean_rgba,
            "second undo must restore pristine clean white porcelain"
        );
        let conc_clean = engine.mixing_tray.as_ref().unwrap().sample_total_concentration_at(
            &engine.gpu.device,
            &engine.gpu.queue,
            cx,
            cy,
        );
        assert!(
            conc_clean < 1e-4,
            "undone porcelain must have 0 concentration"
        );

        assert!(engine.redo());
        assert_eq!(
            engine.render_mixing_tray_rgba8().unwrap(),
            after_deposit_rgba
        );
        assert!(engine.redo());
        assert_eq!(
            engine.render_mixing_tray_rgba8().unwrap(),
            after_stroke_rgba
        );
    }

    #[test]
    fn clean_wipe_reaches_porcelain_inner_wall_without_ghost_ring_or_cross_well_bleed() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");

        engine.set_pigment(PigmentId::UltramarineBlue);
        engine.set_brush_water(0.78);
        engine.set_brush_load(0.90);
        for i in 0..=8 {
            let y = 96.0 + i as f32 * 8.0;
            engine.stroke_mixing_tray_with_mode(
                114.0,
                y,
                114.0,
                if i == 0 { y } else { y - 8.0 },
                0.90,
                i == 0,
                MixingTrayToolMode::MixBrush,
            );
        }
        engine.commit_mixing_tray_stroke();

        engine.deposit_pigment_on_mixing_tray(
            PigmentId::PyrrolRed as u32,
            168.0,
            128.0,
            0.78,
            0.90,
        );

        let before_rim_conc = engine.mixing_tray.as_ref().unwrap().sample_total_concentration_at(
            &engine.gpu.device,
            &engine.gpu.queue,
            118.0,
            128.0,
        );
        assert!(
            before_rim_conc > 0.10,
            "Well 0 near-wall rim must start pigmented before CleanWipe, got {before_rim_conc}"
        );

        for pass in 0..2 {
            for i in 0..=10 {
                let y = 88.0 + i as f32 * 8.0;
                let x = if pass == 0 { 123.5 } else { 116.0 };
                engine.stroke_mixing_tray_with_mode(
                    x,
                    y,
                    x,
                    if i == 0 { y } else { y - 8.0 },
                    0.95,
                    i == 0,
                    MixingTrayToolMode::CleanWipe,
                );
            }
            engine.commit_mixing_tray_stroke();
        }

        let after_rim_conc = engine.mixing_tray.as_ref().unwrap().sample_total_concentration_at(
            &engine.gpu.device,
            &engine.gpu.queue,
            118.0,
            128.0,
        );
        let after_wall_conc = engine.mixing_tray.as_ref().unwrap().sample_total_concentration_at(
            &engine.gpu.device,
            &engine.gpu.queue,
            121.0,
            128.0,
        );
        let neighbor_well1_conc = engine.mixing_tray.as_ref().unwrap().sample_total_concentration_at(
            &engine.gpu.device,
            &engine.gpu.queue,
            168.0,
            128.0,
        );
        assert!(
            after_rim_conc < 0.005 && after_wall_conc < 0.005,
            "CleanWipe must wipe cleanly up to Well 0 inner wall with zero ghost ring (rim={after_rim_conc:.4}, wall={after_wall_conc:.4})"
        );
        assert!(
            neighbor_well1_conc > 0.15,
            "CleanWipe on Well 0 inner wall must NEVER bleed across divider into Well 1 (conc={neighbor_well1_conc:.4})"
        );
    }

    #[test]
    fn sample_only_does_not_lazily_allocate_tray_and_dirty_renders_reuse_rgba8_buffer() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
        assert!(engine.mixing_tray.is_none());
        let before_recipe = engine.active_recipe();

        engine.stroke_mixing_tray_with_mode(
            80.0,
            128.0,
            80.0,
            128.0,
            0.8,
            true,
            MixingTrayToolMode::SampleOnly,
        );
        assert!(
            engine.mixing_tray.is_none(),
            "SampleOnly on pristine engine must not lazily allocate CeramicMixingTray"
        );
        assert_eq!(engine.active_recipe(), before_recipe);

        let first_ptr = engine
            .render_mixing_tray_rgba8_slice()
            .expect("first render")
            .as_ptr();
        let w = MIXING_TRAY_WELL_CENTERS[0];
        engine.deposit_pigment_on_mixing_tray(PigmentId::PyrrolRed as u32, w[0], w[1], 0.8, 0.9);
        let second_ptr = engine
            .render_mixing_tray_rgba8_slice()
            .expect("second dirty render")
            .as_ptr();
        assert_eq!(
            first_ptr, second_ptr,
            "dirty mixing tray renders must reuse cached_tray_rgba8 in place via render_rgba8_into"
        );
    }
}
