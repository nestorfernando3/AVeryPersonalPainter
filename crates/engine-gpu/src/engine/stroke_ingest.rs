//! Stylus/stroke sample ingestion, dab dispatch through [`MediumModule`],
//! brush/tool/viewport/physics setters, wetting, instant drying, and active-layer clearing.

use std::collections::BTreeMap;
use std::sync::Arc;

use engine_core::{
    BrushDynamics, PigmentId, PigmentRecipe, ToolKind, ViewportSafeInsets, MAX_PIGMENT_SLOTS,
};
use engine_media::{DryingMode, MediumModule};
use engine_stroke::{
    PressureCurvePreset, PressureSpline, StabilizationMode, StrokePhase, StrokeSample,
    StrokeSymmetry,
};
use glam::Vec2;

use crate::engine::stroke_undo::diff_layer_tile_maps;
use crate::snapshot::{CompressedTilePayload, TileChannelKey, UndoDelta};
use crate::stroke_undo::{StrokeCaptureScope, WET_MEDIA_CHANNELS, WET_ONLY_CHANNELS};
use crate::{RenderMode, ViewportTransform, WatercolorEngine};

impl WatercolorEngine {
    pub fn set_viewport(&mut self, mut viewport: ViewportTransform) {
        // Preserve engine-tracked safe insets when caller only updates pan/zoom/rotation/flip.
        if viewport.safe_insets == ViewportSafeInsets::default() {
            viewport.safe_insets = self.viewport.safe_insets;
        }
        if self.viewport != viewport {
            self.viewport = viewport;
            self.surface_dirty = true;
        }
    }

    pub fn set_viewport_safe_insets(&mut self, insets: ViewportSafeInsets) {
        let sanitized = insets.sanitized();
        if self.viewport.safe_insets != sanitized {
            self.viewport.safe_insets = sanitized;
            self.surface_dirty = true;
        }
    }

    pub fn viewport(&self) -> ViewportTransform {
        self.viewport
    }

    pub fn set_brush_dynamics(&mut self, dynamics: BrushDynamics) {
        let sanitized = dynamics.sanitized();
        self.brush.dynamics = sanitized;
        self.layers
            .active_mut()
            .medium
            .set_active_dynamics(sanitized);
    }

    pub fn brush_dynamics(&self) -> BrushDynamics {
        self.brush.dynamics
    }

    pub fn set_tool(&mut self, tool: ToolKind) {
        self.brush.tool = tool;
    }

    pub fn set_pigment(&mut self, pigment: PigmentId) {
        self.brush.pigment = pigment;
        let recipe = PigmentRecipe::single(pigment, self.brush.water, self.brush.load);
        self.brush.recipe = recipe;
        self.layers
            .active_mut()
            .medium
            .set_active_recipe(Some(recipe));
        self.refresh_telemetry(self.telemetry.sim_hz.max(30.0));
    }

    pub fn set_pigment_recipe(&mut self, recipe: PigmentRecipe) {
        self.brush.recipe = recipe;
        let dom = recipe.dominant_slot();
        if dom < 14 {
            self.brush.pigment = PigmentId::from_u32(dom as u32);
        }
        self.brush.water = recipe.water.clamp(0.0, 1.0);
        self.brush.load = recipe.load.clamp(0.0, 1.0);
        self.layers
            .active_mut()
            .medium
            .set_active_recipe(Some(recipe));
        self.refresh_telemetry(self.telemetry.sim_hz.max(30.0));
    }

    pub fn active_recipe(&self) -> PigmentRecipe {
        self.brush.recipe
    }

    pub fn set_brush_size(&mut self, size_px: f32) {
        self.brush.size_px = size_px.clamp(2.0, 320.0);
    }

    pub fn set_brush_water(&mut self, water: f32) {
        let w = water.clamp(0.0, 1.0);
        self.brush.water = w;
        self.brush.recipe.water = w;
        let recipe = self.brush.recipe;
        self.layers
            .active_mut()
            .medium
            .set_active_recipe(Some(recipe));
    }

    pub fn set_brush_load(&mut self, load: f32) {
        let l = load.clamp(0.0, 1.0);
        self.brush.load = l;
        self.brush.recipe.load = l;
        let recipe = self.brush.recipe;
        self.layers
            .active_mut()
            .medium
            .set_active_recipe(Some(recipe));
    }

    pub fn rinse_brush(&mut self) {
        self.brush.load = 0.0;
        self.brush.water = 0.78;
        self.brush.recipe = PigmentRecipe {
            slots: [0.0; MAX_PIGMENT_SLOTS],
            water: 0.78,
            load: 0.0,
        };
        let recipe = self.brush.recipe;
        let active = self.layers.active_mut();
        active.medium.set_active_recipe(Some(recipe));
        active.medium.reset_reservoir_for_rinse(&self.gpu.queue);
        self.refresh_telemetry(self.telemetry.sim_hz.max(30.0));
    }

    pub fn set_stabilization(&mut self, mode: StabilizationMode) {
        self.stroke_pipeline.set_stabilization(mode);
    }

    pub fn set_pressure_preset(&mut self, preset: PressureCurvePreset) {
        self.stroke_pipeline.set_pressure_preset(preset);
    }

    pub fn set_pressure_spline(
        &mut self,
        p1_x: f32,
        p1_y: f32,
        p2_x: f32,
        p2_y: f32,
        deadzone: f32,
    ) {
        self.stroke_pipeline.set_pressure_spline(PressureSpline {
            p1_x,
            p1_y,
            p2_x,
            p2_y,
            deadzone,
        });
    }

    /// Mirror or repeat every following stroke around the centre of the sheet.
    pub fn set_symmetry(&mut self, symmetry: StrokeSymmetry) {
        self.symmetry = symmetry;
    }

    pub fn symmetry(&self) -> StrokeSymmetry {
        self.symmetry
    }

    fn ingest_sample(&mut self, sample: &StrokeSample) {
        let first_new = self.pending_dabs.len();
        self.stroke_pipeline.process_samples(
            core::slice::from_ref(sample),
            &self.brush,
            &mut self.pending_dabs,
        );
        let (width, height) = self.config.canvas_preset.dimensions();
        self.symmetry.expand(
            &mut self.pending_dabs,
            first_new,
            Vec2::new(width as f32, height as f32) * 0.5,
        );
    }

    pub fn set_gravity(&mut self, tilt_x: f32, tilt_y: f32) {
        let g = Vec2::new(tilt_x, tilt_y).clamp(Vec2::splat(-1.0), Vec2::splat(1.0));
        self.gravity = g;
        self.layers.active_mut().medium.set_gravity(g.x, g.y);
    }

    pub fn set_drying_paused(&mut self, paused: bool) {
        self.drying_paused = paused;
        self.active_layer_mut().medium.set_drying_mode(if paused {
            DryingMode::Paused
        } else {
            DryingMode::Normal
        });
        self.telemetry.wet_state = self.active_layer().medium.wet_state();
    }

    pub fn set_drying_speed(&mut self, speed: f32) {
        let clamped = if speed.is_finite() {
            speed.clamp(0.25, 3.0)
        } else {
            1.0
        };
        self.drying_speed = clamped;
        for layer in &mut self.layers {
            layer.medium.set_drying_speed(clamped);
        }
    }

    pub fn set_render_mode(&mut self, mode: RenderMode) {
        if self.render_mode != mode {
            self.render_mode = mode;
            self.active_layer_mut().medium.mark_all_tiles_dirty();
            self.surface_dirty = true;
        }
    }

    pub(crate) fn record_active_custom_slot_usage(&mut self) {
        let mut mask = 0u8;
        if self.brush.recipe.slots[14] > 1e-6 {
            mask |= 1 << 0;
        }
        if self.brush.recipe.slots[15] > 1e-6 {
            mask |= 1 << 1;
        }
        if mask != 0 && !self.brush.tool.is_dry_media() {
            self.active_layer_mut().custom_slots_dirty_mask |= mask;
        }
    }

    pub(crate) fn flush_pending_dabs_on_active(&mut self) {
        if self.pending_dabs.is_empty() {
            return;
        }
        self.record_active_custom_slot_usage();
        let dabs = core::mem::take(&mut self.pending_dabs);
        let touched = self.active_layer().medium.predict_touched_tiles(&dabs);

        let mut enc = self
            .gpu
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("flush_pending_dabs"),
            });
        self.encode_before_tiles_for_active_stroke(&mut enc, &touched);
        self.mark_wet_pigment_tiles_on_active(&touched);
        self.layers.active_mut().medium.apply_dabs(
            &self.gpu.device,
            &self.gpu.queue,
            &mut enc,
            &dabs,
        );
        self.gpu.queue.submit(Some(enc.finish()));
    }

    /// CoW undo capture scope for a stroke with the current tool on the active layer:
    /// - Dry graphite / masking fluid on a dry layer snapshot only their 1 channel.
    /// - Wet media tools skip immutable `Graphite` & `Mask` (`WetMedia`, 11 channels).
    /// - Dry graphite / masking fluid used while the layer is still wet snapshot all 13 channels.
    fn stroke_capture_scope(&self) -> StrokeCaptureScope {
        let wet = self.active_layer().medium.has_active_wet_tiles();
        if self.brush.tool.is_masking() {
            if wet {
                StrokeCaptureScope::AllChannels
            } else {
                StrokeCaptureScope::MaskOnly
            }
        } else if self.brush.tool.is_dry_media() {
            if wet {
                StrokeCaptureScope::AllChannels
            } else {
                StrokeCaptureScope::GraphiteOnly
            }
        } else {
            StrokeCaptureScope::WetMedia
        }
    }

    pub fn push_stroke_samples(&mut self, samples: &[StrokeSample]) {
        if samples.is_empty() || self.active_layer().locked {
            return;
        }
        // Process sample-by-sample around Down/Up/Cancel boundaries so single-call strokes
        // and multi-frame streaming strokes both record exact CoW LZ4 Undo deltas!
        for sample in samples {
            match sample.phase {
                StrokePhase::Hover => continue,
                StrokePhase::Cancel => {
                    self.ingest_sample(sample);
                    self.cancel_active_stroke_and_revert();
                    continue;
                }
                StrokePhase::Down => {
                    if self.stroke_undo.is_active() {
                        self.flush_pending_dabs_on_active();
                        self.enqueue_active_stroke_undo_async();
                    }
                    let label = if self.brush.tool.is_dry_media() || self.brush.tool.is_masking() {
                        format!("Trazo {}", self.brush.tool.profile().name)
                    } else {
                        format!("Pincelada {}", self.brush.tool.profile().name)
                    };
                    let scope = self.stroke_capture_scope();
                    let layer_id = self.active_layer().id;
                    self.stroke_undo.begin_stroke(layer_id, label, scope);
                    self.ingest_sample(sample);
                }
                StrokePhase::Move => {
                    if !self.stroke_undo.is_active() {
                        let scope = self.stroke_capture_scope();
                        let layer_id = self.active_layer().id;
                        self.stroke_undo
                            .begin_stroke(layer_id, "Trazo".to_string(), scope);
                    }
                    self.ingest_sample(sample);
                }
                StrokePhase::Up => {
                    self.ingest_sample(sample);
                    // Coalesce pen-up `apply_dabs` + `cow_after_tile_capture` + `composite_dirty`
                    // + `ensure_mipmaps_fresh` into ONE CommandEncoder and ONE `queue.submit()`!
                    let mut enc =
                        self.gpu
                            .device
                            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                                label: Some("stroke_pen_up_coalesced"),
                            });
                    let mut encoded_any = false;

                    if !self.pending_dabs.is_empty() {
                        self.record_active_custom_slot_usage();
                        let dabs = core::mem::take(&mut self.pending_dabs);
                        let touched = self.active_layer().medium.predict_touched_tiles(&dabs);
                        if self.stroke_undo.active_footprint_only() == Some(false) {
                            let halo = self.expand_tiles_with_halo(&touched);
                            self.encode_before_tiles_for_active_stroke(&mut enc, &halo);
                        } else {
                            self.encode_before_tiles_for_active_stroke(&mut enc, &touched);
                        }
                        self.mark_wet_pigment_tiles_on_active(&touched);
                        self.layers.active_mut().medium.apply_dabs(
                            &self.gpu.device,
                            &self.gpu.queue,
                            &mut enc,
                            &dabs,
                        );
                        encoded_any = true;
                    }

                    let prepared_undo = self.encode_active_stroke_after_tiles(&mut enc);
                    if prepared_undo.is_some() {
                        encoded_any = true;
                    }

                    let has_dirty = self.active_layer().medium.tile_pool().has_dirty_tiles();
                    let active_id = self.active_layer().id;
                    let active_opacity = if self.active_layer().visible {
                        self.active_layer().opacity
                    } else {
                        0.0
                    };
                    let active_blend = self.active_layer().blend_mode;
                    let render_mode = self.render_mode;
                    let dirty_dispatched = if has_dirty {
                        self.compositor.composite_dirty(
                            &self.gpu.device,
                            &self.gpu.queue,
                            &mut enc,
                            self.layers.active_mut().medium.as_module_mut(),
                            active_id,
                            active_opacity,
                            active_blend,
                            render_mode,
                        )
                    } else {
                        0
                    };
                    let mip_updated = self
                        .compositor
                        .ensure_mipmaps_fresh(&self.gpu.queue, &mut enc);
                    if dirty_dispatched > 0 || mip_updated {
                        encoded_any = true;
                        self.surface_dirty = true;
                    }

                    if encoded_any {
                        self.gpu.queue.submit(Some(enc.finish()));
                    }
                    if let Some(prep) = prepared_undo {
                        // Arm `map_async` immediately after the single coalesced submit!
                        self.arm_and_enqueue_prepared_stroke(prep);
                    }
                    self.refresh_telemetry(self.target_sim_hz());
                }
            }
        }
    }

    pub fn wet_entire_support(&mut self, amount: f32) {
        if self.active_layer().locked {
            return;
        }
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();
        let active_idx = self.layers.active_index();
        let active_id = self.layers[active_idx].id;
        // Skip immutable `DryRt`, `Graphite`, and `Mask` channels on `wet_entire_support`!
        let before_tiles =
            self.capture_layer_channels_compressed(active_idx, None, &WET_ONLY_CHANNELS);
        // Any tiles already holding settled/wet pigment before `wet_entire_support` are now
        // mobilized in water, while freshly wetted blank clear-water tiles stay untracked.
        self.mark_rewetted_pigment_tiles_from_snapshot(active_id, &before_tiles);

        let mut enc = self
            .gpu
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("wet_entire_support"),
            });
        self.layers.active_mut().medium.wet_entire_support(
            &self.gpu.device,
            &self.gpu.queue,
            &mut enc,
            amount,
        );
        self.gpu.queue.submit(Some(enc.finish()));
        self.composite_active_dirty_now();

        let after_tiles =
            self.capture_layer_channels_compressed(active_idx, None, &WET_ONLY_CHANNELS);
        let (diff_before, diff_after) = diff_layer_tile_maps(before_tiles, after_tiles);
        if !diff_before.is_empty() {
            self.undo_history.push(UndoDelta {
                label: "Humedecer soporte".to_string(),
                before_tiles: diff_before,
                after_tiles: diff_after,
                before_meta: None,
                after_meta: None,
            });
        }
        self.refresh_telemetry(self.target_sim_hz());
    }

    pub fn dry_instantly(&mut self) {
        if self.active_layer().locked {
            return;
        }
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();
        let wet_tiles: Vec<u32> = self
            .active_layer()
            .medium
            .tile_pool()
            .active_tiles()
            .to_vec();
        let active_id = self.active_layer().id;
        if wet_tiles.is_empty() {
            self.layers
                .active_mut()
                .medium
                .dry_instantly(&self.gpu.device, &self.gpu.queue);
            self.compositor.bump_dry_rt_gen();
            self.wet_pigment_tiles.remove(&active_id);
            self.refresh_telemetry(60.0);
            return;
        }

        let active_idx = self.layers.active_index();
        // Parallel zero-copy capture skipping immutable `Graphite` & `Mask` channels!
        let before_tiles = self.capture_layer_channels_compressed(
            active_idx,
            Some(&wet_tiles),
            &WET_MEDIA_CHANNELS,
        );

        self.layers
            .active_mut()
            .medium
            .dry_instantly(&self.gpu.device, &self.gpu.queue);
        self.compositor.bump_dry_rt_gen();
        self.wet_pigment_tiles.remove(&active_id);
        self.sim_accumulator = 0.0;
        self.composite_active_dirty_now();

        const POST_DRY_CHANNELS: [engine_media::TileChannelKind; 5] = [
            engine_media::TileChannelKind::DryRt,
            engine_media::TileChannelKind::SettledBank(0),
            engine_media::TileChannelKind::SettledBank(1),
            engine_media::TileChannelKind::SettledBank(2),
            engine_media::TileChannelKind::SettledBank(3),
        ];
        let after_tiles = self.capture_layer_channels_compressed(
            active_idx,
            Some(&wet_tiles),
            &POST_DRY_CHANNELS,
        );
        let (diff_before, diff_after) = diff_layer_tile_maps(before_tiles, after_tiles);
        if !diff_before.is_empty() {
            self.undo_history.push(UndoDelta {
                label: "Secar al instante".to_string(),
                before_tiles: diff_before,
                after_tiles: diff_after,
                before_meta: None,
                after_meta: None,
            });
        }
        self.refresh_telemetry(60.0);
    }

    pub fn clear_canvas(&mut self) {
        if self.active_layer().locked {
            return;
        }
        self.pending_dabs.clear();
        self.stroke_pipeline.reset();
        self.stroke_undo.clear_active_stroke();
        self.flush_pending_async_undo_blocking();
        self.pending_tray_undo = None;
        self.sim_accumulator = 0.0;

        let active_id = self.active_layer().id;
        let before_tiles = self.capture_all_layer_tiles_compressed(self.layers.active_index());
        self.layers
            .active_mut()
            .medium
            .clear_all(&self.gpu.device, &self.gpu.queue);
        self.wet_pigment_tiles.remove(&active_id);
        self.active_layer_mut().custom_slots_dirty_mask = 0;
        self.compositor.bump_dry_rt_gen();
        self.compositor.invalidate_bind_group();
        self.composite_active_dirty_now();

        if !before_tiles.is_empty() {
            let after_tiles: BTreeMap<TileChannelKey, Arc<CompressedTilePayload>> = before_tiles
                .keys()
                .map(|&k| (k, CompressedTilePayload::empty_arc()))
                .collect();
            self.undo_history.push(UndoDelta {
                label: "Limpiar capa".to_string(),
                before_tiles,
                after_tiles,
                before_meta: None,
                after_meta: None,
            });
        }
        self.refresh_telemetry(60.0);
    }

    /// Expose active-layer active bank count for verification/diagnostics.
    pub fn active_layer_wet_banks_mask(&self) -> u8 {
        self.active_layer()
            .medium
            .tile_pool()
            .active_wet_banks_mask()
    }

    /// Expose active-layer graphite tile count for verification/diagnostics.
    pub fn active_layer_graphite_tiles(&self) -> u32 {
        self.active_layer().medium.tile_stats().graphite_tiles
    }

    /// Expose active-layer masking-fluid tile count for verification/diagnostics (ADR-0009).
    pub fn active_layer_mask_tiles(&self) -> u32 {
        self.active_layer().medium.tile_stats().mask_tiles
    }

    /// Read the full physical state (water, wet/settled pigment, dry RT, graphite, mask) of one
    /// active-layer pixel, flushing pending dabs first. Diagnostics and headless tests only.
    pub fn probe_active_layer_pixel(
        &mut self,
        x: u32,
        y: u32,
    ) -> engine_media::PixelPhysicalReadback {
        self.flush_pending_dabs_on_active();
        self.active_layer().medium.tile_pool().read_pixel_physical(
            &self.gpu.device,
            &self.gpu.queue,
            x,
            y,
        )
    }
}

#[cfg(test)]
mod tests {
    use engine_core::{LayerWetState, PigmentId, ToolKind};
    use engine_media::MediumModule;
    use engine_stroke::{PointerKind, StrokePhase, StrokeSample};

    use crate::engine::test_helpers::{
        helper_mean_luma_rect, helper_stroke_line, sum_layer_wet_and_settled_mass,
    };
    use crate::{EngineConfig, WatercolorEngine};

    #[test]
    fn drying_pause_and_sponge_lifting_work_physically() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");

        engine.set_tool(ToolKind::WatercolorRound);
        engine.set_pigment(PigmentId::UltramarineBlue);
        engine.set_brush_size(120.0);
        engine.set_brush_water(0.80);
        engine.set_brush_load(0.85);
        engine.set_drying_paused(true);

        let mut samples = Vec::new();
        for i in 0..=12 {
            let t = i as f32 / 12.0;
            samples.push(StrokeSample {
                x: 800.0 + 400.0 * t,
                y: 1024.0,
                pressure: 0.85,
                altitude: 1.2,
                azimuth: 0.0,
                barrel_rotation: 0.0,
                time_sec: i as f64 * 0.01,
                phase: if i == 0 {
                    StrokePhase::Down
                } else if i == 12 {
                    StrokePhase::Up
                } else {
                    StrokePhase::Move
                },
                pointer_kind: PointerKind::Pen,
                buttons_mask: 1,
            });
        }
        engine.push_stroke_samples(&samples);
        engine.step_simulation_headless(40, 1.0 / 60.0);
        assert_eq!(engine.telemetry().wet_state, LayerWetState::WetPaused);
        assert!(engine.telemetry().active_tiles > 0);

        let before = engine
            .render_to_rgba8_display_p3(512, 512)
            .expect("before sponge");
        let idx = (256 * 512 + 256) * 4;
        let luma_before = 0.229 * before[idx] as f32
            + 0.6917 * before[idx + 1] as f32
            + 0.0793 * before[idx + 2] as f32;

        engine.set_tool(ToolKind::AbsorbentSponge);
        engine.set_brush_size(110.0);
        let mut sponge = Vec::new();
        for i in 0..=10 {
            let t = i as f32 / 10.0;
            sponge.push(StrokeSample {
                x: 980.0 + 90.0 * t,
                y: 1024.0,
                pressure: 0.90,
                altitude: 1.2,
                azimuth: 0.0,
                barrel_rotation: 0.0,
                time_sec: 1.0 + i as f64 * 0.01,
                phase: if i == 0 {
                    StrokePhase::Down
                } else if i == 10 {
                    StrokePhase::Up
                } else {
                    StrokePhase::Move
                },
                pointer_kind: PointerKind::Eraser,
                buttons_mask: 1,
            });
        }
        engine.push_stroke_samples(&sponge);
        engine.step_simulation_headless(8, 1.0 / 60.0);

        let after = engine
            .render_to_rgba8_display_p3(512, 512)
            .expect("after sponge");
        let luma_after = 0.229 * after[idx] as f32
            + 0.6917 * after[idx + 1] as f32
            + 0.0793 * after[idx + 2] as f32;
        assert!(
            luma_after > luma_before + 15.0,
            "sponge should visibly lift low-staining Ultramarine (before={luma_before:.1}, after={luma_after:.1})"
        );

        engine.set_drying_paused(false);
        assert_eq!(engine.telemetry().wet_state, LayerWetState::WetActive);
        engine.dry_instantly();
        assert_eq!(engine.telemetry().wet_state, LayerWetState::Dry);
        assert_eq!(engine.telemetry().active_tiles, 0);
    }

    #[test]
    fn water_brush_strictly_conserves_total_pigment_mass_when_rewetting_settled_only_tile() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
        let mut t = 0.0f64;

        engine.set_tool(ToolKind::WatercolorRound);
        engine.set_brush_size(140.0);
        engine.set_brush_water(0.76);
        engine.set_brush_load(0.88);
        engine.set_pigment(PigmentId::UltramarineBlue);
        helper_stroke_line(
            &mut engine,
            [920.0, 1024.0],
            [1128.0, 1024.0],
            16,
            0.88,
            1.25,
            &mut t,
        );
        engine.set_pigment(PigmentId::PhthaloBlue);
        helper_stroke_line(
            &mut engine,
            [1024.0, 920.0],
            [1024.0, 1128.0],
            16,
            0.88,
            1.25,
            &mut t,
        );
        engine.step_simulation_headless(12, 1.0 / 60.0);
        engine.dry_instantly();

        assert_eq!(engine.telemetry().active_tiles, 0);
        let (wet_before, settled_before) = sum_layer_wet_and_settled_mass(&engine, 0);
        assert!(
            wet_before < 1e-3,
            "dried tile must have zero wet mass before rewetting, got {wet_before}"
        );
        assert!(
            settled_before > 50.0,
            "dried tile must retain substantial liftable settled pigment mass, got {settled_before}"
        );

        engine.set_tool(ToolKind::WaterBrush);
        engine.set_brush_size(150.0);
        engine.set_brush_water(0.95);
        helper_stroke_line(
            &mut engine,
            [960.0, 1024.0],
            [1088.0, 1024.0],
            14,
            0.90,
            1.28,
            &mut t,
        );

        let (wet_after_dab, settled_after_dab) = sum_layer_wet_and_settled_mass(&engine, 0);
        let mass_after_dab = wet_after_dab + settled_after_dab;
        let rel_err_dab = (mass_after_dab - settled_before).abs() / settled_before;
        assert!(
            wet_after_dab > 10.0 && settled_after_dab < settled_before - 10.0,
            "WaterBrush must visibly resuspend settled pigment into wet_conc (wet={wet_after_dab:.2}, settled={settled_after_dab:.2} vs before={settled_before:.2})"
        );
        assert!(
            rel_err_dab < 0.005,
            "WaterBrush must strictly conserve total pigment mass (before={settled_before:.3}, after={mass_after_dab:.3}, rel_err={rel_err_dab:.5})"
        );

        engine.step_simulation_headless(15, 1.0 / 60.0);
        let (wet_after_sim, settled_after_sim) = sum_layer_wet_and_settled_mass(&engine, 0);
        let mass_after_sim = wet_after_sim + settled_after_sim;
        let rel_err_sim = (mass_after_sim - settled_before).abs() / settled_before;
        assert!(
            rel_err_sim < 0.01,
            "post-WaterBrush transport must preserve total pigment mass (before={settled_before:.3}, after_sim={mass_after_sim:.3}, rel_err={rel_err_sim:.5})"
        );
    }

    #[test]
    fn kneaded_eraser_soft_lift_vs_high_pressure_pinch_lift() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
        let mut t = 0.0f64;

        engine.set_tool(ToolKind::WillowCharcoal);
        engine.set_brush_size(140.0);
        for _ in 0..3 {
            helper_stroke_line(
                &mut engine,
                [560.0, 1024.0],
                [720.0, 1024.0],
                18,
                0.90,
                0.70,
                &mut t,
            );
            helper_stroke_line(
                &mut engine,
                [1328.0, 1024.0],
                [1488.0, 1024.0],
                18,
                0.90,
                0.70,
                &mut t,
            );
        }

        let d_left_before = engine.layers[0]
            .medium
            .tile_pool()
            .read_pixel_physical(&engine.gpu.device, &engine.gpu.queue, 640, 1024)
            .graphite_density;
        let d_right_before = engine.layers[0]
            .medium
            .tile_pool()
            .read_pixel_physical(&engine.gpu.device, &engine.gpu.queue, 1408, 1024)
            .graphite_density;
        assert!(
            d_left_before > 1.2 && d_right_before > 1.2,
            "initial charcoal patches must be dense (left={d_left_before:.2}, right={d_right_before:.2})"
        );

        engine.set_tool(ToolKind::KneadedEraser);
        engine.set_brush_size(140.0);
        for (x, p) in [(640.0f32, 0.50f32), (1408.0f32, 0.96f32)] {
            t += 0.10;
            engine.push_stroke_samples(&[
                StrokeSample {
                    x,
                    y: 1024.0,
                    pressure: p,
                    altitude: 1.30,
                    azimuth: 0.0,
                    barrel_rotation: 0.0,
                    time_sec: t,
                    phase: StrokePhase::Down,
                    pointer_kind: PointerKind::Pen,
                    buttons_mask: 1,
                },
                StrokeSample {
                    x,
                    y: 1024.0,
                    pressure: p,
                    altitude: 1.30,
                    azimuth: 0.0,
                    barrel_rotation: 0.0,
                    time_sec: t + 0.016,
                    phase: StrokePhase::Up,
                    pointer_kind: PointerKind::Pen,
                    buttons_mask: 0,
                },
            ]);
        }

        let d_left_after = engine.layers[0]
            .medium
            .tile_pool()
            .read_pixel_physical(&engine.gpu.device, &engine.gpu.queue, 640, 1024)
            .graphite_density;
        let d_right_after = engine.layers[0]
            .medium
            .tile_pool()
            .read_pixel_physical(&engine.gpu.device, &engine.gpu.queue, 1408, 1024)
            .graphite_density;

        let soft_removed_frac = (d_left_before - d_left_after) / d_left_before;
        let pinch_removed_frac = (d_right_before - d_right_after) / d_right_before;

        assert!(
            (0.10..=0.35).contains(&soft_removed_frac),
            "normal-pressure p=0.50 tap must perform gentle ~18-26% soft lift, removed={:.1}% (before={d_left_before:.2} -> after={d_left_after:.2})",
            soft_removed_frac * 100.0
        );
        assert!(
            pinch_removed_frac >= 0.78,
            "high-pressure p=0.96 pinch lift must carve crisp specular highlight (>=78% lift), removed={:.1}% (before={d_right_before:.2} -> after={d_right_after:.2})",
            pinch_removed_frac * 100.0
        );

        let rgba = engine
            .render_to_rgba8_display_p3(512, 512)
            .expect("render kneaded eraser comparison");
        let soft_luma = helper_mean_luma_rect(&rgba, 512, 512, 156, 252, 164, 260);
        let pinch_luma = helper_mean_luma_rect(&rgba, 512, 512, 348, 252, 356, 260);
        assert!(
            pinch_luma > soft_luma + 40.0,
            "high-pressure pinch highlight ({pinch_luma:.1}) must be dramatically brighter than soft lift ({soft_luma:.1})"
        );
    }
}
