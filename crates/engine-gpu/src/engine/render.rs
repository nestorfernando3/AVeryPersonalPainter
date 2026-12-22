//! Frame tick (`tick_and_render`), adaptive simulation pacing, sparse 3-level dirty-tile
//! spectral compositing, offscreen RGBA8 readbacks, live GPU brush previews, and telemetry.

use std::sync::Arc;
use std::time::Instant;

use engine_core::{
    recipe_preview_p3, BrushConfig, BrushDynamics, EngineTelemetry, PigmentId, PigmentRecipe,
    ToolKind,
};
use engine_media::{
    MediumModule, TileChannelKind, WatercolorMedium, WatercolorSimParams, SIM_TS_BIT_FLUID_FULL,
    SIM_TS_BIT_FLUID_HALF, SIM_TS_BIT_PIGMENT,
};
use engine_stroke::{
    PointerKind, PressureCurvePreset, StabilizationMode, StrokePhase, StrokePipeline,
    StrokePipelineConfig, StrokeSample,
};
use glam::Vec2;

use crate::compositor::MAX_LEVEL_BAKE_SLOTS;
use crate::engine::{recipe_preview_cache_key, BrushPreviewScratch, OffscreenRgba8Scratch};
use crate::gpu_context::{
    read_buffer_blocking, TS_MASK_COMPOSITE, TS_MASK_FILTER_DIRTY, TS_MASK_FLUID_FULL,
    TS_MASK_FLUID_HALF, TS_MASK_MIPMAP, TS_MASK_PIGMENT, TS_MASK_VIEWPORT,
};
use crate::{DisplayColorSpace, EngineError, RenderMode, WatercolorEngine};

/// RAII guard that temporarily switches the engine to [`RenderMode::StudioPaper`] for image,
/// OpenRaster, `.avpp` preview, and time-lapse exports, and unconditionally restores the
/// previous [`RenderMode`] (recompositing all tiles for the live studio view) on drop — whether
/// the guarded export succeeds, returns `Err`, or unwinds.
pub(crate) struct StudioPaperGuard<'a> {
    engine: &'a mut WatercolorEngine,
    prev_mode: RenderMode,
    recomposite_on_drop: bool,
}

impl<'a> StudioPaperGuard<'a> {
    pub(crate) fn enter(engine: &'a mut WatercolorEngine) -> Self {
        let prev_mode = engine.render_mode;
        if prev_mode != RenderMode::StudioPaper {
            engine.render_mode = RenderMode::StudioPaper;
            engine.active_layer_mut().medium.mark_all_tiles_dirty();
        }
        Self {
            engine,
            prev_mode,
            recomposite_on_drop: true,
        }
    }

    /// Suppress the drop-time recomposite when the caller immediately performs a full
    /// `rebuild_caches_and_recomposite()` right after the guard drops (still restores `render_mode`
    /// and marks all tiles dirty).
    pub(crate) fn skip_drop_recomposite(&mut self) {
        self.recomposite_on_drop = false;
    }
}

impl std::ops::Deref for StudioPaperGuard<'_> {
    type Target = WatercolorEngine;

    fn deref(&self) -> &Self::Target {
        self.engine
    }
}

impl std::ops::DerefMut for StudioPaperGuard<'_> {
    fn deref_mut(&mut self) -> &mut Self::Target {
        self.engine
    }
}

impl Drop for StudioPaperGuard<'_> {
    fn drop(&mut self) {
        if self.prev_mode != RenderMode::StudioPaper {
            self.engine.render_mode = self.prev_mode;
            self.engine.active_layer_mut().medium.mark_all_tiles_dirty();
            if self.recomposite_on_drop {
                self.engine.composite_active_dirty_internal(true);
            }
        }
    }
}

impl WatercolorEngine {
    /// Temporarily force [`RenderMode::StudioPaper`] for export/preview work, restoring the
    /// caller's previous [`RenderMode`] and recompositing the live sheet automatically on drop.
    pub(crate) fn enter_studio_paper_guard(&mut self) -> StudioPaperGuard<'_> {
        StudioPaperGuard::enter(self)
    }

    /// VRAM bytes currently consumed exclusively by the compositor's sparse `below`/`above` caches.
    pub fn compositor_level_cache_vram_bytes(&self) -> u64 {
        self.compositor.level_cache_vram_bytes()
    }

    /// Count of allocated sparse tile slots in `(below_cache, above_cache)`.
    pub fn compositor_level_cache_allocated_tiles(&self) -> (u32, u32) {
        self.compositor.level_cache_allocated_tiles()
    }

    /// Read back the exact number of tiles that passed GPU dirty-tile fingerprint filtering
    /// in the most recent `composite_dirty` dispatch.
    pub fn last_filtered_dirty_tile_count(&self) -> Result<u32, EngineError> {
        self.compositor
            .read_last_filtered_dirty_tile_count(&self.gpu.device, &self.gpu.queue)
    }

    /// Number of mipmap levels currently allocated on the GPU composite texture (`<= 6`).
    pub fn composite_mip_count(&self) -> u32 {
        self.compositor.composite_mip_count()
    }

    pub(crate) fn current_effective_scale(&self) -> f32 {
        let (cw, ch) = self.active_layer().medium.tile_pool().canvas_dims();
        let (vw, vh) = self
            .gpu
            .surface_size_or(self.config.surface_width, self.config.surface_height);
        self.viewport.effective_scale_physical(
            Vec2::new(vw as f32, vh as f32),
            Vec2::new(cw as f32, ch as f32),
            self.config.scale_factor,
        )
    }

    pub(crate) fn rebuild_level_caches(&mut self) {
        self.rebuild_single_level_cache(true);
        self.rebuild_single_level_cache(false);
    }

    /// Selectively rebuild ONLY `below_cache` (`is_below = true`) OR `above_cache` (`is_below = false`).
    /// Editing an inactive layer's visibility, opacity, or blend mode only calls this for the
    /// affected side, avoiding rebuilding the untouched half of the layer stack.
    pub(crate) fn rebuild_single_level_cache(&mut self, is_below: bool) {
        let active_idx = self.layers.active_index();
        let indices: Vec<usize> = if is_below {
            (0..active_idx)
                .filter(|&i| self.layers[i].visible && self.layers[i].opacity > 0.001)
                .collect()
        } else {
            ((active_idx + 1)..self.layers.len())
                .filter(|&i| self.layers[i].visible && self.layers[i].opacity > 0.001)
                .collect()
        };
        self.bake_sparse_level_stack(is_below, &indices);
    }

    /// Stream-bake visible layers in `layer_indices` into sparse `below_cache` (`is_below=true`)
    /// or `above_cache` (`is_below=false`). Consecutive resident layers are coalesced into a
    /// SINGLE `CommandEncoder` + `queue.submit()` via dynamic uniform offsets, while paginated
    /// inactive layers are hydrated one at a time and dropped immediately after submission.
    fn bake_sparse_level_stack(&mut self, is_below: bool, layer_indices: &[usize]) {
        let mut union_tiles = Vec::new();
        for &idx in layer_indices {
            union_tiles.extend_from_slice(&self.layers[idx].non_empty_tile_indices());
        }
        union_tiles.sort_unstable();
        union_tiles.dedup();

        let session = self.compositor.begin_level_cache_bake(
            &self.gpu.device,
            &self.gpu.queue,
            is_below,
            &union_tiles,
            layer_indices.len(),
        );
        if let Some(ref sess) = session {
            let mut batch_enc: Option<wgpu::CommandEncoder> = None;
            let mut uniform_slot = 0usize;
            for (pass_idx, &layer_idx) in layer_indices.iter().enumerate() {
                let opacity = self.layers[layer_idx].opacity;
                let blend_mode = self.layers[layer_idx].blend_mode;
                let was_paged_out = self.layers[layer_idx].is_paged_out();
                if was_paged_out {
                    // Flush any accumulated resident batch before transiently hydrating a paged layer
                    // so transient GPU pools are never held simultaneously across layers.
                    if let Some(enc) = batch_enc.take() {
                        self.gpu.queue.submit(Some(enc.finish()));
                        uniform_slot = 0;
                    }
                    let mut restore_err: Option<String> = None;
                    {
                        let layer = &mut self.layers[layer_idx];
                        if let Some(archive) = layer.paged_out.as_ref() {
                            let work: Vec<((u32, TileChannelKind), &[u8])> = archive
                                .tiles_lz4
                                .iter()
                                .map(|(k, v)| (*k, v.as_slice()))
                                .collect();
                            // Temporarily restore tiles onto GPU while keeping `paged_out` intact.
                            if let Err(err) = layer.medium.tile_pool_mut().restore_layer_tile_lz4(
                                &self.gpu.device,
                                &self.gpu.queue,
                                &work,
                            ) {
                                restore_err = Some(format!(
                                    "failed to hydrate paged layer {} ('{}') for {} cache: {err}",
                                    layer.id,
                                    layer.name,
                                    if is_below { "below" } else { "above" }
                                ));
                            }
                        }
                    }
                    if let Some(err) = restore_err {
                        self.record_gpu_error(err);
                    }
                    self.compositor.bake_layer_into_session(
                        &self.gpu.device,
                        &self.gpu.queue,
                        sess,
                        pass_idx,
                        self.layers[layer_idx].medium.as_module(),
                        opacity,
                        blend_mode,
                    );
                    // Release transient GPU pools immediately; Metal retains submitted command buffers.
                    self.layers[layer_idx]
                        .medium
                        .clear_all(&self.gpu.device, &self.gpu.queue);
                } else {
                    if uniform_slot >= MAX_LEVEL_BAKE_SLOTS {
                        if let Some(enc) = batch_enc.take() {
                            self.gpu.queue.submit(Some(enc.finish()));
                        }
                        uniform_slot = 0;
                    }
                    let enc = batch_enc.get_or_insert_with(|| {
                        self.gpu
                            .device
                            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                                label: Some("bake_level_cache_batched"),
                            })
                    });
                    self.compositor.encode_bake_layer_into_session(
                        &self.gpu.device,
                        &self.gpu.queue,
                        enc,
                        sess,
                        pass_idx,
                        uniform_slot,
                        self.layers[layer_idx].medium.as_module(),
                        opacity,
                        blend_mode,
                    );
                    uniform_slot += 1;
                }
            }
            if let Some(enc) = batch_enc.take() {
                self.gpu.queue.submit(Some(enc.finish()));
            }
        }
        self.compositor.finish_level_cache_bake(is_below, session);
    }

    pub(crate) fn composite_active_dirty_internal(&mut self, force_mipmaps: bool) {
        let has_dirty = self.active_layer().medium.tile_pool().has_dirty_tiles();
        let eff_scale = self.current_effective_scale();
        let wants_mips = (force_mipmaps || eff_scale < 0.88)
            && (has_dirty || self.compositor.is_mipmaps_dirty());
        if !has_dirty && !wants_mips {
            return;
        }
        let active_id = self.active_layer().id;
        let active_opacity = if self.active_layer().visible {
            self.active_layer().opacity
        } else {
            0.0
        };
        let active_blend = self.active_layer().blend_mode;
        let render_mode = self.render_mode;
        let mut enc = self
            .gpu
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("composite_active_dirty_now"),
            });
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
        let mip_updated = if force_mipmaps || eff_scale < 0.88 {
            self.compositor
                .ensure_mipmaps_fresh(&self.gpu.queue, &mut enc)
        } else {
            false
        };
        if dirty_dispatched > 0 || mip_updated {
            self.gpu.queue.submit(Some(enc.finish()));
            self.surface_dirty = true;
        }
    }

    pub(crate) fn composite_active_dirty_now(&mut self) {
        self.composite_active_dirty_internal(false);
    }

    /// Composite ONLY the specified tile indices on the active layer (used when an inactive layer's
    /// visibility/opacity/blend changes so untouched blank tiles are skipped completely!).
    pub(crate) fn mark_active_tiles_dirty_and_recomposite(&mut self, tiles: &[u32]) {
        if tiles.is_empty() {
            return;
        }
        let pool = self.active_layer_mut().medium.tile_pool_mut();
        for &ti in tiles {
            pool.mark_tile_dirty(ti);
        }
        self.composite_active_dirty_now();
    }

    pub(crate) fn rebuild_caches_and_recomposite(&mut self) {
        self.rebuild_level_caches();
        self.support_state_gen = self.support_state_gen.wrapping_add(1);
        self.compositor
            .set_optical_state_generations(self.support_state_gen, self.custom_pigment_gen);
        self.active_layer_mut().medium.mark_all_tiles_dirty();
        self.composite_active_dirty_now();
    }

    pub(crate) fn target_sim_hz(&self) -> f32 {
        let active_medium = &self.active_layer().medium;
        if active_medium.tile_pool().total_tiles() >= 3072
            && active_medium.active_tile_fraction() > 0.65
        {
            30.0
        } else {
            60.0
        }
    }

    pub fn tick_and_render(&mut self, dt_sec: f32) -> Result<(), EngineError> {
        let frame_start = Instant::now();
        let dt_clamped = if dt_sec.is_finite() {
            dt_sec.clamp(0.0, 0.05)
        } else {
            1.0 / 60.0
        };

        // 1. Poll async tile-stats & reservoir readback on the SINGLE active layer (ADR-0003),
        //    plus non-blocking completion of any in-flight stroke-end CoW undo staging buffers
        //    and optional GPU timestamp query readbacks!
        self.layers
            .active_mut()
            .medium
            .poll_async_readback(&self.gpu.device, &self.gpu.queue);
        self.poll_pending_async_undo_nonblocking();
        self.gpu.poll_timings_nonblocking();

        let sim_hz = self.target_sim_hz();
        let step_dt = 1.0 / sim_hz;

        let mut encoder: Option<wgpu::CommandEncoder> = None;

        let pending_touched = if !self.pending_dabs.is_empty() {
            Some(
                self.active_layer()
                    .medium
                    .predict_touched_tiles(&self.pending_dabs),
            )
        } else {
            None
        };

        // If a stroke is active in-flight, encode pre-stroke CoW tile copies directly into this
        // frame's CommandEncoder BEFORE mutating GPU pools (ZERO mid-stroke `device.poll` stalls!).
        if let Some(dry_media_only) = self.stroke_undo.active_footprint_only() {
            if let Some(ref touched) = pending_touched {
                if !touched.is_empty() {
                    let enc = encoder.get_or_insert_with(|| {
                        self.gpu
                            .device
                            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                                label: Some("watercolor_frame_encoder"),
                            })
                    });
                    if dry_media_only {
                        self.encode_before_tiles_for_active_stroke(enc, touched);
                    } else {
                        let halo = self.expand_tiles_with_halo(touched);
                        self.encode_before_tiles_for_active_stroke(enc, &halo);
                    }
                }
            }
            if !dry_media_only {
                let active_id = self.active_layer().id;
                let active_tiles = self.active_layer().medium.tile_pool().active_tiles();
                if !active_tiles.is_empty() {
                    let active_to_capture: Vec<u32> = if active_tiles.len() <= 64 {
                        self.expand_tiles_with_halo(active_tiles)
                    } else if let Some(tracked) = self.wet_pigment_tiles.get(&active_id) {
                        // Above 64 active tiles (e.g. a 4K sheet pre-wetted with
                        // `wet_entire_support`, 4096 pure clear-water tiles), capture every active
                        // tile carrying real wet/settled pigment plus its 1-tile halo so wet
                        // paintings of any size undo losslessly without adding >200 MiB per stroke
                        // of clear-water evaporation across thousands of unpainted tiles.
                        let pigmented_active: Vec<u32> = active_tiles
                            .iter()
                            .copied()
                            .filter(|ti| tracked.contains(ti))
                            .collect();
                        self.expand_tiles_with_halo(&pigmented_active)
                    } else {
                        Vec::new()
                    };
                    if !active_to_capture.is_empty() {
                        let enc = encoder.get_or_insert_with(|| {
                            self.gpu.device.create_command_encoder(
                                &wgpu::CommandEncoderDescriptor {
                                    label: Some("watercolor_frame_encoder"),
                                },
                            )
                        });
                        self.encode_before_tiles_for_active_stroke(enc, &active_to_capture);
                    }
                }
            }
        }

        // 2. Apply queued brush dabs into sparse pools + live GPU brush reservoir.
        if !self.pending_dabs.is_empty() {
            self.record_active_custom_slot_usage();
            if let Some(ref touched) = pending_touched {
                self.mark_wet_pigment_tiles_on_active(touched);
            }
            let dabs = core::mem::take(&mut self.pending_dabs);
            let enc = encoder.get_or_insert_with(|| {
                self.gpu
                    .device
                    .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                        label: Some("watercolor_frame_encoder"),
                    })
            });
            self.layers.active_mut().medium.apply_dabs(
                &self.gpu.device,
                &self.gpu.queue,
                enc,
                &dabs,
            );
        }

        let profiling_active = self.gpu.profiling_enabled();
        let mut ts_mask = 0u16;

        // 3. Single Active Simulation Invariant (ADR-0003): ONLY active layer advances physics
        //    via the polymorphic `MediumModule::step_simulation_batch` contract!
        let mut stepped = false;
        if self.active_layer().medium.has_active_wet_tiles() {
            let plan = plan_sim_steps(self.sim_accumulator, dt_clamped, step_dt);
            self.sim_accumulator = plan.accumulator;
            if plan.steps > 0 {
                let prev_active_mask = self.snapshot_active_mask_for_pigment_flow();
                let enc = encoder.get_or_insert_with(|| {
                    self.gpu
                        .device
                        .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                            label: Some("watercolor_frame_encoder"),
                        })
                });
                let sim_ts = self.gpu.sim_timestamp_queries();
                let sim_written = self
                    .layers
                    .active_mut()
                    .medium
                    .step_simulation_batch_with_timestamps(
                        &self.gpu.device,
                        &self.gpu.queue,
                        enc,
                        plan.steps,
                        plan.physical_dt,
                        sim_ts,
                    );
                if (sim_written & SIM_TS_BIT_FLUID_HALF) != 0 {
                    ts_mask |= TS_MASK_FLUID_HALF;
                }
                if (sim_written & SIM_TS_BIT_FLUID_FULL) != 0 {
                    ts_mask |= TS_MASK_FLUID_FULL;
                }
                if (sim_written & SIM_TS_BIT_PIGMENT) != 0 {
                    ts_mask |= TS_MASK_PIGMENT;
                }
                self.update_wet_pigment_tiles_after_sim(prev_active_mask.as_deref());
                stepped = true;
            }
        } else {
            self.sim_accumulator = 0.0;
            let active_id = self.active_layer().id;
            self.wet_pigment_tiles.remove(&active_id);
        }

        let readback_slot = if stepped {
            if let Some(enc) = encoder.as_mut() {
                self.layers
                    .active_mut()
                    .medium
                    .encode_stats_readback_if_due(enc, false)
            } else {
                None
            }
        } else {
            None
        };

        // 4. Incrementally composite ONLY genuinely changed dirty tiles via GPU fingerprint filter
        //    + indirect dispatch + sparse 3-level spectral caches!
        let active_id = self.active_layer().id;
        let active_opacity = if self.active_layer().visible {
            self.active_layer().opacity
        } else {
            0.0
        };
        let active_blend = self.active_layer().blend_mode;
        let eff_scale = self.current_effective_scale();

        let dirty_dispatched = if self.active_layer().medium.tile_pool().has_dirty_tiles() {
            let enc = encoder.get_or_insert_with(|| {
                self.gpu
                    .device
                    .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                        label: Some("watercolor_frame_encoder"),
                    })
            });
            let filter_ts = self.gpu.timestamp_query_ref(6, 7);
            let comp_ts = self.gpu.timestamp_query_ref(0, 1);
            let n = self.compositor.composite_dirty_with_pass_timestamps(
                &self.gpu.device,
                &self.gpu.queue,
                enc,
                self.layers.active_mut().medium.as_module_mut(),
                active_id,
                active_opacity,
                active_blend,
                self.render_mode,
                filter_ts,
                comp_ts,
            );
            if profiling_active && n > 0 {
                ts_mask |= TS_MASK_FILTER_DIRTY | TS_MASK_COMPOSITE;
            }
            n
        } else {
            0
        };

        // Lazy mipmap pyramid update: ONLY regenerate when viewport actually minifies (`eff_scale < 0.88`),
        // avoiding wasted full-4K mip dispatches while painting zoomed-in at 120 Hz!
        let mut mip_updated = false;
        if eff_scale < 0.88 && self.compositor.is_mipmaps_dirty() {
            let enc = encoder.get_or_insert_with(|| {
                self.gpu
                    .device
                    .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                        label: Some("watercolor_frame_encoder"),
                    })
            });
            let mip_ts = self.gpu.timestamp_query_ref(2, 3);
            mip_updated =
                self.compositor
                    .ensure_mipmaps_fresh_with_timestamps(&self.gpu.queue, enc, mip_ts);
            if mip_updated && profiling_active {
                ts_mask |= TS_MASK_MIPMAP;
            }
        }

        if dirty_dispatched > 0 || mip_updated {
            self.surface_dirty = true;
        }

        // 5. Present O(1) viewport quad ONLY when `surface_dirty` or swapchain needs reconfigure!
        //    When idle (dry canvas, no camera/theme/mode changes, no dirty tiles), this skips
        //    CommandEncoder creation, CAMetalLayer drawable acquisition, full-screen quad shading,
        //    and queue.submit() completely (0 GPU work at idle 120 Hz CVDisplayLink!).
        let mut acquired_frame: Option<wgpu::SurfaceTexture> = None;
        let vp_ts_enabled = profiling_active;
        let (cw, ch) = self.layers.active().medium.tile_pool().canvas_dims();
        if let Some(ctx) = self.gpu.surface_ctx.as_mut() {
            if self.surface_dirty || ctx.needs_reconfigure {
                if ctx.needs_reconfigure {
                    ctx.surface.configure(&self.gpu.device, &ctx.config);
                    ctx.needs_reconfigure = false;
                }
                match ctx.surface.get_current_texture() {
                    wgpu::CurrentSurfaceTexture::Success(tex) => {
                        acquired_frame = Some(tex);
                        self.surface_dirty = false;
                    }
                    wgpu::CurrentSurfaceTexture::Suboptimal(tex) => {
                        ctx.needs_reconfigure = true;
                        acquired_frame = Some(tex);
                        self.surface_dirty = true;
                    }
                    wgpu::CurrentSurfaceTexture::Outdated | wgpu::CurrentSurfaceTexture::Lost => {
                        ctx.surface.configure(&self.gpu.device, &ctx.config);
                        ctx.needs_reconfigure = false;
                        self.surface_dirty = true;
                    }
                    wgpu::CurrentSurfaceTexture::Timeout
                    | wgpu::CurrentSurfaceTexture::Occluded => {
                        self.surface_dirty = true;
                    }
                    wgpu::CurrentSurfaceTexture::Validation => {
                        log::warn!("wgpu surface validation warning during get_current_texture");
                        self.surface_dirty = true;
                    }
                }

                if let Some(frame) = acquired_frame.as_ref() {
                    let enc = encoder.get_or_insert_with(|| {
                        self.gpu
                            .device
                            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                                label: Some("watercolor_frame_encoder"),
                            })
                    });
                    let view = frame
                        .texture
                        .create_view(&wgpu::TextureViewDescriptor::default());
                    let is_premultiplied =
                        ctx.config.alpha_mode == wgpu::CompositeAlphaMode::PreMultiplied;
                    let vp_ts = if vp_ts_enabled {
                        self.gpu
                            .profiler
                            .as_ref()
                            .map(|p| (&p.query_set, 4u32, 5u32))
                    } else {
                        None
                    };
                    self.viewport_renderer.render_to_view_configured(
                        &self.gpu.queue,
                        enc,
                        &view,
                        ctx.config.width,
                        ctx.config.height,
                        cw,
                        ch,
                        self.viewport,
                        self.config.scale_factor,
                        self.studio_theme,
                        false,
                        false,
                        ctx.surface_supports_transparent_desk,
                        is_premultiplied,
                        self.display_color_space,
                        true,
                        // Live studio view: show the masking-fluid film (ADR-0009).
                        true,
                        vp_ts,
                    );
                    if vp_ts_enabled {
                        ts_mask |= TS_MASK_VIEWPORT;
                    }
                }
            }
        } else {
            self.surface_dirty = false;
        }

        if let Some(mut enc) = encoder {
            let ts_slot = self.gpu.encode_timestamp_resolve(&mut enc, ts_mask);
            self.gpu.queue.submit(Some(enc.finish()));
            if let Some(slot_idx) = readback_slot {
                self.layers.active_mut().medium.arm_stats_readback(slot_idx);
            }
            if let Some(slot_idx) = ts_slot {
                self.gpu.arm_timestamp_slot(slot_idx);
            }
            if let Some(frame) = acquired_frame {
                self.gpu.queue.present(frame);
            }
        }

        let elapsed_ms = frame_start.elapsed().as_secs_f32() * 1000.0;
        let inst_fps = if dt_clamped > 1e-4 {
            (1.0 / dt_clamped).clamp(1.0, 240.0)
        } else {
            self.ema_fps
        };
        self.ema_fps = 0.88 * self.ema_fps + 0.12 * inst_fps;
        self.ema_frame_ms = 0.85 * self.ema_frame_ms + 0.15 * elapsed_ms;
        self.refresh_telemetry(sim_hz);

        Ok(())
    }

    /// Block until all submitted GPU work has completed (benchmarks and tests only; never call
    /// from an interactive frame path).
    pub fn wait_for_gpu_idle(&self) {
        if let Err(err) = self.gpu.device.poll(wgpu::PollType::wait_indefinitely()) {
            log::warn!("wait_for_gpu_idle: device.poll failed: {err}");
        }
    }

    pub fn step_simulation_headless(&mut self, steps: u32, dt_sec: f32) {
        let step_dt = if dt_sec.is_finite() {
            dt_sec.clamp(0.002, 0.05)
        } else {
            1.0 / 60.0
        };

        self.flush_pending_dabs_on_active();

        let mut remaining = steps;
        while remaining > 0 && self.active_layer().medium.has_active_wet_tiles() {
            let batch = remaining.min(8);
            let prev_active_mask = self.snapshot_active_mask_for_pigment_flow();
            // Drain any completed async readback first so a free staging slot is ready to fuse
            // this batch's stats readback copy directly into the same command encoder.
            self.layers
                .active_mut()
                .medium
                .poll_async_readback(&self.gpu.device, &self.gpu.queue);
            let mut enc = self
                .gpu
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("headless_sim_batch"),
                });
            self.layers.active_mut().medium.step_simulation_batch(
                &self.gpu.device,
                &self.gpu.queue,
                &mut enc,
                batch,
                step_dt,
            );
            let readback_slot = self
                .layers
                .active_mut()
                .medium
                .encode_stats_readback_if_due(&mut enc, true);
            self.gpu.queue.submit(Some(enc.finish()));
            if let Some(slot_idx) = readback_slot {
                self.layers.active_mut().medium.arm_stats_readback(slot_idx);
            }
            self.layers
                .active_mut()
                .medium
                .sync_tile_stats_blocking(&self.gpu.device, &self.gpu.queue);
            self.update_wet_pigment_tiles_after_sim(prev_active_mask.as_deref());
            remaining -= batch;
        }

        self.composite_active_dirty_now();
        if let Err(err) = self.gpu.device.poll(wgpu::PollType::wait_indefinitely()) {
            self.record_gpu_error(format!(
                "device.poll failed during step_simulation_headless: {err}"
            ));
        }
        self.refresh_telemetry(1.0 / step_dt);
    }

    /// Render the active canvas sheet directly to an 8-bit Display P3 / sRGB-transfer RGBA buffer.
    pub fn render_to_rgba8_display_p3(
        &mut self,
        out_width: u32,
        out_height: u32,
    ) -> Result<Vec<u8>, EngineError> {
        self.render_offscreen_rgba8_with_space(
            out_width,
            out_height,
            true,
            DisplayColorSpace::DisplayP3,
        )
    }

    /// Render the active canvas sheet directly to an 8-bit standard sRGB RGBA buffer (converting
    /// Linear Display P3 -> Linear sRGB and clamping so non-P3 displays never oversaturate).
    pub fn render_to_rgba8_srgb(
        &mut self,
        out_width: u32,
        out_height: u32,
    ) -> Result<Vec<u8>, EngineError> {
        self.render_offscreen_rgba8_with_space(out_width, out_height, true, DisplayColorSpace::Srgb)
    }

    /// Render the canvas directly into a caller-owned reusable RGBA8 sRGB buffer (used by
    /// time-lapse export to avoid allocating a fresh RGBA8 `Vec<u8>` on every frame).
    pub(crate) fn render_to_rgba8_srgb_into(
        &mut self,
        out_width: u32,
        out_height: u32,
        out: &mut Vec<u8>,
    ) -> Result<(), EngineError> {
        self.render_offscreen_rgba8_with_space_into(
            out_width,
            out_height,
            true,
            DisplayColorSpace::Srgb,
            out,
        )
    }

    /// Render the full studio viewport (desk surround, safe-inset framing, scale-invariant shadows,
    /// and trilinear mipmapped cotton sheet) offscreen into Display P3 RGBA8 bytes.
    pub fn render_viewport_rgba8_display_p3(
        &mut self,
        out_width: u32,
        out_height: u32,
    ) -> Result<Vec<u8>, EngineError> {
        self.render_offscreen_rgba8_with_space(
            out_width,
            out_height,
            false,
            DisplayColorSpace::DisplayP3,
        )
    }

    #[allow(dead_code)]
    pub(crate) fn render_offscreen_rgba8(
        &mut self,
        out_width: u32,
        out_height: u32,
        direct_canvas_mode: bool,
    ) -> Result<Vec<u8>, EngineError> {
        self.render_offscreen_rgba8_with_space(
            out_width,
            out_height,
            direct_canvas_mode,
            self.display_color_space,
        )
    }

    fn render_offscreen_rgba8_with_space(
        &mut self,
        out_width: u32,
        out_height: u32,
        direct_canvas_mode: bool,
        color_space: DisplayColorSpace,
    ) -> Result<Vec<u8>, EngineError> {
        let mut out = Vec::new();
        self.render_offscreen_rgba8_with_space_into(
            out_width,
            out_height,
            direct_canvas_mode,
            color_space,
            &mut out,
        )?;
        Ok(out)
    }

    fn render_offscreen_rgba8_with_space_into(
        &mut self,
        out_width: u32,
        out_height: u32,
        direct_canvas_mode: bool,
        color_space: DisplayColorSpace,
        out: &mut Vec<u8>,
    ) -> Result<(), EngineError> {
        let w = out_width.max(1);
        let h = out_height.max(1);

        self.flush_pending_dabs_on_active();

        let mut encoder = self
            .gpu
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("render_to_rgba8_offscreen"),
            });

        let active_id = self.active_layer().id;
        let active_opacity = if self.active_layer().visible {
            self.active_layer().opacity
        } else {
            0.0
        };
        let active_blend = self.active_layer().blend_mode;
        self.compositor.composite_dirty(
            &self.gpu.device,
            &self.gpu.queue,
            &mut encoder,
            self.layers.active_mut().medium.as_module_mut(),
            active_id,
            active_opacity,
            active_blend,
            self.render_mode,
        );
        self.compositor
            .ensure_mipmaps_fresh(&self.gpu.queue, &mut encoder);

        let unpadded_bpr = w * 4;
        if self
            .offscreen_rgba8_scratch
            .as_ref()
            .is_none_or(|s| s.width != w || s.height != h)
        {
            self.offscreen_rgba8_scratch = None;
        }
        let (cw, ch) = self.active_layer().medium.tile_pool().canvas_dims();
        let device = &self.gpu.device;
        let scratch = self.offscreen_rgba8_scratch.get_or_insert_with(|| {
            let target_tex = device.create_texture(&wgpu::TextureDescriptor {
                label: Some("offscreen_export_rgba8_srgb"),
                size: wgpu::Extent3d {
                    width: w,
                    height: h,
                    depth_or_array_layers: 1,
                },
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format: wgpu::TextureFormat::Rgba8UnormSrgb,
                usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
                view_formats: &[],
                texture_binding_view_dimension: None,
            });
            let target_view = target_tex.create_view(&wgpu::TextureViewDescriptor::default());
            let align = wgpu::COPY_BYTES_PER_ROW_ALIGNMENT;
            let padded_bpr = unpadded_bpr.div_ceil(align) * align;
            let buf_size = (padded_bpr as u64) * (h as u64);
            let staging = device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("offscreen_export_readback"),
                size: buf_size,
                usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
                mapped_at_creation: false,
            });
            OffscreenRgba8Scratch {
                width: w,
                height: h,
                padded_bpr,
                target_tex,
                target_view,
                staging,
            }
        });
        let padded_bpr = scratch.padded_bpr;

        self.viewport_renderer.render_to_view_configured(
            &self.gpu.queue,
            &mut encoder,
            &scratch.target_view,
            w,
            h,
            cw,
            ch,
            self.viewport,
            self.config.scale_factor,
            self.studio_theme,
            direct_canvas_mode,
            true,
            false,
            false,
            color_space,
            true,
            // Only full-viewport snapshots show the masking film; canvas exports never do.
            !direct_canvas_mode,
            None,
        );

        encoder.copy_texture_to_buffer(
            wgpu::TexelCopyTextureInfo {
                texture: &scratch.target_tex,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            wgpu::TexelCopyBufferInfo {
                buffer: &scratch.staging,
                layout: wgpu::TexelCopyBufferLayout {
                    offset: 0,
                    bytes_per_row: Some(padded_bpr),
                    rows_per_image: Some(h),
                },
            },
            wgpu::Extent3d {
                width: w,
                height: h,
                depth_or_array_layers: 1,
            },
        );

        self.gpu.queue.submit(Some(encoder.finish()));

        let expected_len = (w as usize) * (h as usize) * 4;
        if out.len() != expected_len {
            out.resize(expected_len, 0);
        }
        let res = read_buffer_blocking(
            &self.gpu.device,
            &scratch.staging,
            "offscreen_rgba8",
            |mapped| {
                if padded_bpr == unpadded_bpr {
                    out.copy_from_slice(&mapped[..expected_len]);
                } else {
                    for row in 0..h as usize {
                        let src_start = row * padded_bpr as usize;
                        let dst_start = row * unpadded_bpr as usize;
                        out[dst_start..dst_start + unpadded_bpr as usize]
                            .copy_from_slice(&mapped[src_start..src_start + unpadded_bpr as usize]);
                    }
                }
                Ok(())
            },
        );
        if let Err(ref err) = res {
            self.record_gpu_error(err.to_string());
        }
        res
    }

    /// Render a real-media GPU stroke preview strip (`width * height * 4` Display P3 RGBA8 bytes)
    /// for any of the 20 studio instruments on the active cotton paper support without mutating document state.
    pub fn render_brush_preview_rgba8(
        &self,
        tool: ToolKind,
        width: u32,
        height: u32,
    ) -> Result<Vec<u8>, EngineError> {
        let out_w = width.clamp(64, 512);
        let out_h = height.clamp(24, 256);
        let mut rgba = vec![0u8; (out_w as usize) * (out_h as usize) * 4];
        self.render_brush_preview_rgba8_into(tool, width, height, &mut rgba)?;
        Ok(rgba)
    }

    /// Render a real-media GPU stroke preview strip directly into `dst` (eliminating extra
    /// intermediate `Vec<u8>` copies across FFI).
    pub fn render_brush_preview_rgba8_into(
        &self,
        tool: ToolKind,
        width: u32,
        height: u32,
        dst: &mut [u8],
    ) -> Result<(), EngineError> {
        let out_w = width.clamp(64, 512);
        let out_h = height.clamp(24, 256);

        let (preview_w, preview_h) = if out_w > 256 {
            (448u32, out_h.clamp(96, 128))
        } else if out_h > 64 {
            (256u32, out_h.clamp(64, 128))
        } else {
            (256u32, 64u32)
        };
        let sx = preview_w as f32 / 256.0;
        let sy = preview_h as f32 / 64.0;
        let size_scale = sy;

        let support_ptr = Arc::as_ptr(&self.support_gpu) as usize;
        let mut scratch = self.preview_scratch.borrow_mut().take();
        let mut enc = self
            .gpu
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("brush_preview_fused"),
            });
        let mut medium = match scratch.take() {
            Some(mut s) if s.width == preview_w && s.height == preview_h => {
                s.medium.clear_preserving_pools(&mut enc, &self.gpu.queue);
                if s.support_ptr != support_ptr {
                    s.medium.set_support_gpu(Arc::clone(&self.support_gpu));
                }
                s.medium
            }
            _ => {
                let sim_params = WatercolorSimParams {
                    drying_rate: 1.0,
                    gravity: [0.0, 0.0],
                    paper_px_per_mm: self.support_gpu.descriptor().px_per_mm,
                    paper_seed: self.config.paper_seed as u32,
                    ..WatercolorSimParams::default()
                };
                WatercolorMedium::new_shared(
                    &self.gpu.device,
                    &self.gpu.queue,
                    preview_w,
                    preview_h,
                    Arc::clone(&self.support_gpu),
                    Arc::clone(&self.pigment_uniform_buffer),
                    Arc::clone(&self.pipelines),
                    sim_params,
                )
            }
        };

        let mut stroke_pipe = StrokePipeline::new(StrokePipelineConfig {
            stabilization: StabilizationMode::DirectOneEuro,
            pressure_preset: PressureCurvePreset::Balanced,
            dab_spacing_ratio: 0.16,
        });

        let encode_stroke_and_sim =
            |med: &mut dyn MediumModule,
             pipe: &mut StrokePipeline,
             brush: &BrushConfig,
             samples: &[StrokeSample],
             sim_steps: u32,
             encoder: &mut wgpu::CommandEncoder| {
                pipe.reset();
                let mut dabs = Vec::with_capacity(samples.len() * 3);
                pipe.process_samples(samples, brush, &mut dabs);
                med.set_active_recipe(Some(brush.recipe));
                med.set_active_dynamics(brush.dynamics);
                if !dabs.is_empty() {
                    med.apply_dabs(&self.gpu.device, &self.gpu.queue, encoder, &dabs);
                }
                if sim_steps > 0 {
                    med.step_simulation_batch(
                        &self.gpu.device,
                        &self.gpu.queue,
                        encoder,
                        sim_steps,
                        1.0 / 60.0,
                    );
                }
            };

        #[allow(clippy::too_many_arguments)]
        let build_s_curve = |x0: f32,
                             x1: f32,
                             y_mid: f32,
                             amp: f32,
                             steps: usize,
                             p_start: f32,
                             p_peak: f32,
                             p_end: f32,
                             alt_start: f32,
                             alt_end: f32,
                             az_override: Option<f32>,
                             dt_start: f64,
                             dt_end: f64,
                             t_cursor: &mut f64|
         -> Vec<StrokeSample> {
            let x0s = x0 * sx;
            let x1s = x1 * sx;
            let y_mids = y_mid * sy;
            let amps = amp * sy;
            let mut samples = Vec::with_capacity(steps + 1);
            let n = steps.max(2) as f32;
            for i in 0..=steps {
                let u = i as f32 / n;
                let x = x0s + (x1s - x0s) * u;
                let y = y_mids - amps * (u * core::f32::consts::TAU).sin();
                let dx = x1s - x0s;
                let dy = -amps * core::f32::consts::TAU * (u * core::f32::consts::TAU).cos();
                let azimuth = az_override.unwrap_or_else(|| dy.atan2(dx));
                let bell = (u * core::f32::consts::PI).sin().max(0.0).powf(0.85);
                let edge_p = p_start + (p_end - p_start) * u;
                let pressure = (edge_p + (p_peak - edge_p) * bell).clamp(0.10, 1.0);
                let altitude = alt_start + (alt_end - alt_start) * u;
                let dt = dt_start + (dt_end - dt_start) * (u as f64) * (u as f64);
                *t_cursor += dt;
                let phase = if i == 0 {
                    StrokePhase::Down
                } else if i == steps {
                    StrokePhase::Up
                } else {
                    StrokePhase::Move
                };
                samples.push(StrokeSample {
                    x,
                    y,
                    pressure,
                    altitude,
                    azimuth,
                    barrel_rotation: 0.0,
                    time_sec: *t_cursor,
                    phase,
                    pointer_kind: PointerKind::Pen,
                    buttons_mask: 1,
                });
            }
            samples
        };

        let build_band = |x0: f32,
                          x1: f32,
                          y0: f32,
                          y1: f32,
                          steps: usize,
                          pressure: f32,
                          altitude: f32,
                          az_override: Option<f32>,
                          t_cursor: &mut f64|
         -> Vec<StrokeSample> {
            let x0s = x0 * sx;
            let x1s = x1 * sx;
            let y0s = y0 * sy;
            let y1s = y1 * sy;
            let mut samples = Vec::with_capacity(steps + 1);
            let n = steps.max(2) as f32;
            let az = az_override.unwrap_or_else(|| (y1s - y0s).atan2(x1s - x0s));
            for i in 0..=steps {
                let u = i as f32 / n;
                *t_cursor += 0.012;
                let phase = if i == 0 {
                    StrokePhase::Down
                } else if i == steps {
                    StrokePhase::Up
                } else {
                    StrokePhase::Move
                };
                samples.push(StrokeSample {
                    x: x0s + (x1s - x0s) * u,
                    y: y0s + (y1s - y0s) * u,
                    pressure,
                    altitude,
                    azimuth: az,
                    barrel_rotation: 0.0,
                    time_sec: *t_cursor,
                    phase,
                    pointer_kind: PointerKind::Pen,
                    buttons_mask: 1,
                });
            }
            samples
        };

        let has_active_pigment =
            self.brush.recipe.total_weight() > 0.05 && self.brush.recipe.load > 0.05;
        let make_brush = |tk: ToolKind,
                          default_pigment: PigmentId,
                          size_px: f32,
                          water: f32,
                          load: f32,
                          use_active_tint: bool|
         -> BrushConfig {
            let (pigment, recipe) = if use_active_tint && has_active_pigment {
                let mut r = self.brush.recipe;
                r.water = water;
                r.load = load;
                (self.brush.pigment, r)
            } else {
                (
                    default_pigment,
                    PigmentRecipe::single(default_pigment, water, load),
                )
            };
            BrushConfig {
                tool: tk,
                pigment,
                size_px: size_px * size_scale,
                water,
                load,
                recipe,
                dynamics: BrushDynamics::default(),
            }
        };

        let mut t = 0.0f64;
        match tool {
            ToolKind::WatercolorRound => {
                let b = make_brush(tool, PigmentId::UltramarineBlue, 22.0, 0.74, 0.82, true);
                let s = build_s_curve(
                    24.0, 232.0, 32.0, 13.0, 36, 0.22, 0.95, 0.18, 1.32, 1.15, None, 0.012, 0.012,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 10, &mut enc);
            }
            ToolKind::WatercolorMop => {
                let b = make_brush(tool, PigmentId::CobaltBlue, 36.0, 0.86, 0.70, true);
                let s = build_s_curve(
                    24.0, 232.0, 32.0, 10.0, 34, 0.30, 0.94, 0.24, 1.28, 1.18, None, 0.014, 0.014,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 12, &mut enc);
            }
            ToolKind::WatercolorFlat => {
                let b = make_brush(tool, PigmentId::ViridianGreen, 28.0, 0.62, 0.86, true);
                let s = build_s_curve(
                    24.0,
                    232.0,
                    32.0,
                    12.5,
                    36,
                    0.42,
                    0.94,
                    0.32,
                    0.75,
                    0.75,
                    Some(0.68),
                    0.012,
                    0.012,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 8, &mut enc);
            }
            ToolKind::WatercolorLiner => {
                let b = make_brush(tool, PigmentId::BurntSienna, 12.0, 0.56, 0.92, true);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 15.0, 44, 0.18, 0.95, 0.14, 1.44, 1.38, None, 0.010, 0.010,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 8, &mut enc);
            }
            ToolKind::WatercolorFilbert => {
                let b = make_brush(tool, PigmentId::AlizarinCrimson, 28.0, 0.70, 0.82, true);
                let s = build_s_curve(
                    24.0, 232.0, 32.0, 12.5, 36, 0.26, 0.95, 0.20, 1.24, 1.05, None, 0.012, 0.012,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 10, &mut enc);
            }
            ToolKind::WatercolorFan => {
                let b = make_brush(tool, PigmentId::ViridianGreen, 44.0, 0.44, 0.88, true);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 10.5, 38, 0.46, 0.96, 0.42, 1.30, 1.25, None, 0.012, 0.012,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 6, &mut enc);
            }
            ToolKind::WatercolorDryBristle => {
                let b = make_brush(tool, PigmentId::BurntUmber, 34.0, 0.12, 0.92, true);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 10.5, 38, 0.42, 0.92, 0.34, 0.92, 0.78, None, 0.010, 0.010,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 4, &mut enc);
            }
            ToolKind::WatercolorSplatter => {
                let b = make_brush(tool, PigmentId::PyrrolRed, 42.0, 0.84, 0.88, true);
                let s = build_s_curve(
                    34.0, 222.0, 32.0, 9.0, 24, 0.42, 0.95, 0.38, 1.35, 1.25, None, 0.014, 0.014,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 10, &mut enc);
            }
            ToolKind::WaterBrush => {
                let wash_b = make_brush(
                    ToolKind::WatercolorMop,
                    PigmentId::UltramarineBlue,
                    38.0,
                    0.70,
                    0.88,
                    false,
                );
                let wash_s = build_band(20.0, 236.0, 32.0, 32.0, 26, 0.88, 1.30, None, &mut t);
                encode_stroke_and_sim(
                    &mut medium,
                    &mut stroke_pipe,
                    &wash_b,
                    &wash_s,
                    28,
                    &mut enc,
                );
                self.gpu.queue.submit(Some(enc.finish()));
                enc = self
                    .gpu
                    .device
                    .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                        label: Some("brush_preview_waterbrush_pass2"),
                    });

                let wb = make_brush(
                    ToolKind::WaterBrush,
                    PigmentId::UltramarineBlue,
                    30.0,
                    1.0,
                    0.0,
                    false,
                );
                let ws = build_s_curve(
                    54.0, 202.0, 32.0, 7.0, 32, 0.85, 1.0, 0.78, 1.28, 1.20, None, 0.012, 0.012,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &wb, &ws, 24, &mut enc);
            }
            ToolKind::AbsorbentSponge => {
                let wash_b = make_brush(
                    ToolKind::WatercolorMop,
                    PigmentId::UltramarineBlue,
                    40.0,
                    0.76,
                    0.86,
                    false,
                );
                let wash_s = build_band(20.0, 236.0, 32.0, 32.0, 28, 0.88, 1.30, None, &mut t);
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &wash_b, &wash_s, 8, &mut enc);
                self.gpu.queue.submit(Some(enc.finish()));
                enc = self
                    .gpu
                    .device
                    .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                        label: Some("brush_preview_sponge_pass2"),
                    });

                let sb = make_brush(
                    ToolKind::AbsorbentSponge,
                    PigmentId::UltramarineBlue,
                    34.0,
                    0.0,
                    0.0,
                    false,
                );
                let ss = build_s_curve(
                    52.0, 204.0, 32.0, 8.0, 22, 0.68, 0.94, 0.62, 1.25, 1.25, None, 0.016, 0.016,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &sb, &ss, 4, &mut enc);
            }
            ToolKind::GouacheOpaque => {
                let dom = self.brush.recipe.dominant_slot();
                let under_pigment = if has_active_pigment && matches!(dom, 0 | 7 | 8 | 11 | 12) {
                    PigmentId::YellowOchre
                } else {
                    PigmentId::UltramarineBlue
                };
                let under_b = make_brush(
                    ToolKind::WatercolorMop,
                    under_pigment,
                    38.0,
                    0.72,
                    0.88,
                    false,
                );
                let under_s = build_band(22.0, 142.0, 32.0, 32.0, 20, 0.88, 1.30, None, &mut t);
                encode_stroke_and_sim(
                    &mut medium,
                    &mut stroke_pipe,
                    &under_b,
                    &under_s,
                    8,
                    &mut enc,
                );
                medium.dry_instantly_preview_encoded(
                    &self.gpu.device,
                    &self.gpu.queue,
                    &mut enc,
                    18,
                );
                self.gpu.queue.submit(Some(enc.finish()));
                enc = self
                    .gpu
                    .device
                    .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                        label: Some("brush_preview_gouache_pass2"),
                    });

                let gb = make_brush(
                    ToolKind::GouacheOpaque,
                    PigmentId::YellowOchre,
                    24.0,
                    0.30,
                    0.96,
                    true,
                );
                let gs = build_s_curve(
                    24.0, 232.0, 32.0, 11.0, 38, 0.48, 0.96, 0.40, 1.25, 1.15, None, 0.012, 0.012,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &gb, &gs, 6, &mut enc);
            }
            ToolKind::SumiCalligraphy => {
                let b = make_brush(tool, PigmentId::PaynesGrey, 28.0, 0.58, 0.98, false);
                let s = build_s_curve(
                    24.0, 234.0, 32.0, 13.0, 34, 0.28, 0.98, 0.48, 1.36, 1.02, None, 0.036, 0.0018,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 6, &mut enc);
            }
            ToolKind::DipPenInk => {
                let b = make_brush(tool, PigmentId::PaynesGrey, 7.5, 0.34, 0.98, false);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 15.0, 48, 0.24, 0.92, 0.20, 1.46, 1.42, None, 0.010, 0.010,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 4, &mut enc);
            }
            ToolKind::Graphite2H => {
                let b = make_brush(tool, PigmentId::PaynesGrey, 9.0, 0.0, 0.52, false);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 14.0, 44, 0.28, 0.88, 0.22, 1.42, 1.32, None, 0.010, 0.010,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 0, &mut enc);
            }
            ToolKind::Graphite2B => {
                let b = make_brush(tool, PigmentId::PaynesGrey, 14.0, 0.0, 0.74, false);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 13.5, 42, 0.26, 0.92, 0.22, 1.32, 0.72, None, 0.010, 0.010,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 0, &mut enc);
            }
            ToolKind::Graphite6B => {
                let b = make_brush(tool, PigmentId::PaynesGrey, 22.0, 0.0, 0.92, false);
                let s1 = build_s_curve(
                    22.0, 234.0, 32.0, 12.0, 42, 0.30, 0.98, 0.24, 1.18, 0.38, None, 0.010, 0.010,
                    &mut t,
                );
                let s2 = build_s_curve(
                    44.0, 198.0, 32.0, 10.5, 30, 0.50, 0.98, 0.40, 1.15, 0.55, None, 0.010, 0.010,
                    &mut t,
                );
                let mut dabs = Vec::with_capacity((s1.len() + s2.len()) * 3);
                stroke_pipe.reset();
                stroke_pipe.process_samples(&s1, &b, &mut dabs);
                stroke_pipe.reset();
                stroke_pipe.process_samples(&s2, &b, &mut dabs);
                medium.set_active_recipe(Some(b.recipe));
                medium.set_active_dynamics(b.dynamics);
                if !dabs.is_empty() {
                    medium.apply_dabs(&self.gpu.device, &self.gpu.queue, &mut enc, &dabs);
                }
            }
            ToolKind::WillowCharcoal => {
                let b = make_brush(tool, PigmentId::PaynesGrey, 26.0, 0.0, 0.98, false);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 11.5, 42, 0.36, 0.96, 0.28, 0.68, 0.44, None, 0.010, 0.010,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 0, &mut enc);
            }
            ToolKind::MaskingFluid | ToolKind::MaskRemover => {
                // Reserve an S-curve of masking fluid, then float a wash straight over it: the
                // latex keeps a crisp white line of bare paper inside the wash (ADR-0009).
                let mask_b = make_brush(
                    ToolKind::MaskingFluid,
                    PigmentId::UltramarineBlue,
                    if tool == ToolKind::MaskRemover {
                        18.0
                    } else {
                        12.0
                    },
                    0.0,
                    0.0,
                    false,
                );
                let mask_s = build_s_curve(
                    24.0, 232.0, 32.0, 11.0, 40, 0.70, 0.95, 0.70, 1.40, 1.40, None, 0.012, 0.012,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &mask_b, &mask_s, 0, &mut enc);
                let wash_b = make_brush(
                    ToolKind::WatercolorMop,
                    PigmentId::UltramarineBlue,
                    40.0,
                    0.78,
                    0.80,
                    true,
                );
                let wash_s = build_band(18.0, 238.0, 32.0, 32.0, 26, 0.92, 1.30, None, &mut t);
                encode_stroke_and_sim(
                    &mut medium,
                    &mut stroke_pipe,
                    &wash_b,
                    &wash_s,
                    10,
                    &mut enc,
                );
                if tool == ToolKind::MaskRemover {
                    // Dry the first wash, rub the reserve off the right half and glaze over it:
                    // the freed paper now takes the second wash.
                    medium.dry_instantly_preview_encoded(
                        &self.gpu.device,
                        &self.gpu.queue,
                        &mut enc,
                        18,
                    );
                    self.gpu.queue.submit(Some(enc.finish()));
                    enc = self
                        .gpu
                        .device
                        .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                            label: Some("brush_preview_mask_remover_pass2"),
                        });
                    let rub_b = make_brush(
                        ToolKind::MaskRemover,
                        PigmentId::UltramarineBlue,
                        64.0,
                        0.0,
                        0.0,
                        false,
                    );
                    for _ in 0..2 {
                        let rub_s =
                            build_band(132.0, 238.0, 32.0, 32.0, 24, 0.95, 1.40, None, &mut t);
                        encode_stroke_and_sim(
                            &mut medium,
                            &mut stroke_pipe,
                            &rub_b,
                            &rub_s,
                            0,
                            &mut enc,
                        );
                    }
                    let glaze_b = make_brush(
                        ToolKind::WatercolorMop,
                        PigmentId::AlizarinCrimson,
                        40.0,
                        0.72,
                        0.55,
                        false,
                    );
                    let glaze_s =
                        build_band(132.0, 238.0, 32.0, 32.0, 14, 0.90, 1.30, None, &mut t);
                    encode_stroke_and_sim(
                        &mut medium,
                        &mut stroke_pipe,
                        &glaze_b,
                        &glaze_s,
                        8,
                        &mut enc,
                    );
                }
            }
            ToolKind::KneadedEraser => {
                let g6 = make_brush(
                    ToolKind::Graphite6B,
                    PigmentId::PaynesGrey,
                    36.0,
                    0.0,
                    0.92,
                    false,
                );
                let eb = make_brush(
                    ToolKind::KneadedEraser,
                    PigmentId::PaynesGrey,
                    28.0,
                    0.0,
                    0.0,
                    false,
                );
                let mut dabs = Vec::with_capacity(400);
                for pass_y in [24.0f32, 32.0, 40.0] {
                    let gs = build_band(
                        22.0,
                        234.0,
                        pass_y,
                        pass_y,
                        28,
                        0.82,
                        0.32,
                        Some(0.28),
                        &mut t,
                    );
                    stroke_pipe.reset();
                    stroke_pipe.process_samples(&gs, &g6, &mut dabs);
                }
                for _ in 0..2 {
                    let es = build_band(54.0, 202.0, 46.0, 18.0, 24, 0.78, 1.30, None, &mut t);
                    stroke_pipe.reset();
                    stroke_pipe.process_samples(&es, &eb, &mut dabs);
                }
                medium.set_active_recipe(Some(eb.recipe));
                medium.set_active_dynamics(eb.dynamics);
                if !dabs.is_empty() {
                    medium.apply_dabs(&self.gpu.device, &self.gpu.queue, &mut enc, &dabs);
                }
            }
        }

        self.compositor.encode_standalone_medium_composite_and_copy(
            &self.gpu.device,
            &self.gpu.queue,
            &mut enc,
            &mut medium,
            RenderMode::StudioPaper,
        );
        self.gpu.queue.submit(Some(enc.finish()));
        *self.preview_scratch.borrow_mut() = Some(BrushPreviewScratch {
            width: preview_w,
            height: preview_h,
            support_ptr,
            medium,
        });
        self.compositor
            .finish_standalone_preview_rgba8_into(&self.gpu.device, out_w, out_h, dst)
    }

    pub fn telemetry(&self) -> EngineTelemetry {
        self.telemetry
    }

    pub(crate) fn refresh_telemetry(&mut self, sim_hz: f32) {
        let preview_key = recipe_preview_cache_key(
            &self.brush.recipe,
            self.support_kind,
            self.support_warmth,
            self.custom_pigment_gen,
        );
        let active_recipe_p3 = if preview_key == self.cached_recipe_preview_key {
            self.cached_recipe_preview_p3
        } else {
            let custom = self.custom_gpu_slots();
            let computed = recipe_preview_p3(
                &self.brush.recipe,
                &self.catalog,
                &custom,
                &self.support_gpu.descriptor().paper_reflectance,
            );
            self.cached_recipe_preview_key = preview_key;
            self.cached_recipe_preview_p3 = computed;
            computed
        };

        let active = self.active_layer();
        let (cw, ch) = active.medium.tile_pool().canvas_dims();
        let res = active.medium.reservoir_state();
        let vram_bytes = self.estimated_vram_bytes();
        let pending_undo_steps = self.stroke_undo.pending_count();
        let pending_undo_bytes = self.stroke_undo.pending_estimated_bytes();

        self.telemetry = EngineTelemetry {
            fps: self.ema_fps,
            gpu_frame_ms: self.ema_frame_ms,
            sim_hz,
            active_tiles: active.medium.active_tile_count(),
            total_tiles: active.medium.total_tile_count(),
            vram_bytes,
            wet_state: active.medium.wet_state(),
            canvas_width: cw,
            canvas_height: ch,
            brush_water_remaining: res.water_remaining,
            brush_pigment_remaining: res.pigment_remaining,
            layer_count: self.layers.len() as u32,
            active_layer_index: self.layers.active_index() as u32,
            can_undo: self.undo_history.can_undo() || pending_undo_steps > 0,
            can_redo: self.undo_history.can_redo(),
            undo_steps: (self.undo_history.undo_len() + pending_undo_steps) as u32,
            redo_steps: self.undo_history.redo_len() as u32,
            undo_ram_bytes: self
                .undo_history
                .total_bytes()
                .saturating_add(pending_undo_bytes),
            active_recipe_p3,
        };
    }
}

/// Scheduling decision for one `tick_and_render` frame of the active wet layer.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) struct SimStepPlan {
    /// Simulation steps to encode this frame.
    pub steps: u32,
    /// Accumulator carried to the next frame (seconds).
    pub accumulator: f32,
    /// Physical time advanced by EACH step (seconds); always `<= MAX_SIM_SUBSTEP_DT`, so every
    /// step costs exactly one CFL substep.
    pub physical_dt: f32,
}

/// Maximum steps per frame while the frame loop keeps up with the simulation cadence.
pub(crate) const MAX_SIM_STEPS_PER_FRAME: u32 = 3;

/// Plans the simulation steps for one frame.
///
/// * **Cost-bounded degradation.** When `target_sim_hz` lowers the cadence (e.g. 30 Hz on a
///   heavily wet 4K sheet), each step still advances only `MAX_SIM_SUBSTEP_DT` of physical time.
///   Passing the full cadence period (1/30 s) would make `compute_cfl_substeps` split it into two
///   1/60 s substeps and cancel the saving. Under load the wash therefore evolves in gentle slow
///   motion (half speed at 30 Hz) instead of costing the same GPU time as 60 Hz.
/// * **No spiral of death.** When the frame interval exceeds 1.5 cadence periods the loop is
///   falling behind: at most one step is encoded and the accumulated debt is dropped, so a slow
///   frame never schedules extra GPU work for the next one.
pub(crate) fn plan_sim_steps(accumulator: f32, dt_sec: f32, cadence_step_dt: f32) -> SimStepPlan {
    let cadence = if cadence_step_dt.is_finite() && cadence_step_dt > 0.0 {
        cadence_step_dt
    } else {
        engine_media::MAX_SIM_SUBSTEP_DT
    };
    let dt = if dt_sec.is_finite() {
        dt_sec.max(0.0)
    } else {
        0.0
    };
    let physical_dt = cadence.min(engine_media::MAX_SIM_SUBSTEP_DT);

    if dt > cadence * 1.5 {
        return SimStepPlan {
            steps: 1,
            accumulator: 0.0,
            physical_dt,
        };
    }

    let acc = (accumulator.max(0.0) + dt).min(cadence * MAX_SIM_STEPS_PER_FRAME as f32);
    let steps = ((acc / cadence).floor() as u32).min(MAX_SIM_STEPS_PER_FRAME);
    SimStepPlan {
        steps,
        accumulator: (acc - cadence * steps as f32).max(0.0),
        physical_dt,
    }
}

#[cfg(test)]
mod tests {
    use engine_core::{CanvasSizePreset, PigmentId, StudioTheme, ToolKind, ViewportSafeInsets};
    use engine_media::MediumModule;
    use engine_stroke::{PointerKind, StrokePhase, StrokeSample};

    use crate::engine::test_helpers::helper_mean_luma_rect;
    use crate::gpu_context::read_buffer_blocking;
    use crate::{EngineConfig, ViewportTransform, WatercolorEngine};

    #[test]
    fn degraded_cadence_costs_one_cfl_substep_per_step() {
        use super::plan_sim_steps;
        use engine_media::{compute_cfl_substeps, MAX_SIM_SUBSTEP_DT};

        // 30 Hz cadence: one step every other 60 Hz frame, each step a single CFL substep.
        let cadence = 1.0 / 30.0;
        let mut acc = 0.0;
        let mut substeps = 0;
        for _ in 0..60 {
            let plan = plan_sim_steps(acc, 1.0 / 60.0, cadence);
            acc = plan.accumulator;
            assert!(plan.physical_dt <= MAX_SIM_SUBSTEP_DT * 1.0001);
            substeps += plan.steps * compute_cfl_substeps(plan.physical_dt).0;
        }
        // One second of 60 Hz frames: ~30 substeps (half the 60 Hz cost), never 60.
        assert!(
            (29..=31).contains(&substeps),
            "substeps per second = {substeps}"
        );

        // Nominal 60 Hz cadence keeps real-time physics: ~60 single substeps per second.
        let mut acc = 0.0;
        let mut substeps = 0;
        for _ in 0..60 {
            let plan = plan_sim_steps(acc, 1.0 / 60.0, 1.0 / 60.0);
            acc = plan.accumulator;
            substeps += plan.steps * compute_cfl_substeps(plan.physical_dt).0;
        }
        assert!(
            (59..=61).contains(&substeps),
            "substeps per second = {substeps}"
        );
    }

    #[test]
    fn slow_frames_never_accumulate_simulation_debt() {
        use super::plan_sim_steps;

        // A 50 ms hitch at 60 Hz cadence: one step, debt dropped.
        let plan = plan_sim_steps(0.0, 0.05, 1.0 / 60.0);
        assert_eq!(plan.steps, 1);
        assert_eq!(plan.accumulator, 0.0);

        // Sustained overload never schedules more than one step per frame.
        let mut acc = 0.0;
        for _ in 0..20 {
            let plan = plan_sim_steps(acc, 0.06, 1.0 / 30.0);
            assert!(plan.steps <= 1);
            acc = plan.accumulator;
        }

        // Moderate jitter (within 1.5 periods) is still caught up, bounded by the per-frame cap.
        let plan = plan_sim_steps(1.0 / 60.0, 1.0 / 45.0, 1.0 / 60.0);
        assert!(plan.steps >= 2 && plan.steps <= super::MAX_SIM_STEPS_PER_FRAME);

        // Non-finite inputs are inert.
        let plan = plan_sim_steps(0.0, f32::NAN, 1.0 / 60.0);
        assert_eq!(plan.steps, 0);
    }

    #[test]
    fn headless_studio_viewport_renders_both_themes_and_paper() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");

        let light_rgba = engine
            .render_offscreen_rgba8(320, 200, false)
            .expect("light viewport render");
        let light_corner = &light_rgba[0..4];
        assert!(
            light_corner[0] > 180 && light_corner[0] < 235,
            "LightStone corner desk={light_corner:?}"
        );
        let center_idx = (100 * 320 + 160) * 4;
        let center = &light_rgba[center_idx..center_idx + 4];
        assert!(
            center[0] > 215 && center[1] > 215 && center[2] > 205,
            "center paper={center:?}"
        );

        engine.set_studio_theme(StudioTheme::DarkNeutral);
        let dark_rgba = engine
            .render_offscreen_rgba8(320, 200, false)
            .expect("dark viewport render");
        let dark_corner = &dark_rgba[0..4];
        assert!(
            dark_corner[0] > 35 && dark_corner[0] < 105,
            "DarkNeutral corner desk={dark_corner:?}"
        );
    }

    #[test]
    fn viewport_studio_north_light_stays_screen_fixed_under_rotation_and_flip() {
        let mut engine = WatercolorEngine::new_headless(EngineConfig {
            canvas_preset: CanvasSizePreset::Canvas2K,
            surface_width: 640,
            surface_height: 480,
            scale_factor: 1.0,
            paper_seed: 0x51A7_E90D,
        })
        .expect("headless GPU init");
        engine.set_studio_theme(StudioTheme::DarkNeutral);

        let cases = [
            ("identity", 0.0f32, false),
            ("rot_90", core::f32::consts::FRAC_PI_2, false),
            ("flip_x", 0.0f32, true),
            ("rot_90_flip_x", core::f32::consts::FRAC_PI_2, true),
        ];

        for (label, rot, flip_x) in cases {
            engine.set_viewport(ViewportTransform {
                pan_x: 0.0,
                pan_y: 0.0,
                zoom: 0.72,
                rotation_rad: rot,
                flip_x,
                safe_insets: ViewportSafeInsets::default(),
            });
            let rgba = engine
                .render_viewport_rgba8_display_p3(640, 480)
                .expect("render viewport");

            let left_desk = helper_mean_luma_rect(&rgba, 640, 480, 146, 180, 156, 300);
            let right_desk = helper_mean_luma_rect(&rgba, 640, 480, 484, 180, 494, 300);
            let top_desk = helper_mean_luma_rect(&rgba, 640, 480, 260, 64, 380, 74);
            let bottom_desk = helper_mean_luma_rect(&rgba, 640, 480, 260, 404, 380, 414);

            assert!(
                right_desk < left_desk - 4.0,
                "[{label}] drop shadow must fall to screen RIGHT (right={right_desk:.2} < left={left_desk:.2})"
            );
            assert!(
                bottom_desk < top_desk - 8.0,
                "[{label}] drop shadow must fall to screen BOTTOM (bottom={bottom_desk:.2} < top={top_desk:.2})"
            );
        }
    }

    #[test]
    fn lazy_mipmaps_skip_zoomed_in_strokes_and_regenerate_on_minify_or_stroke_end() {
        let mut engine = WatercolorEngine::new_headless(EngineConfig {
            canvas_preset: CanvasSizePreset::Canvas2K,
            surface_width: 1440,
            surface_height: 900,
            scale_factor: 1.0,
            paper_seed: 0x51A7_E90D,
        })
        .expect("headless GPU init");

        engine.set_viewport(ViewportTransform {
            zoom: 3.0,
            ..ViewportTransform::default()
        });
        assert!(engine.current_effective_scale() >= 0.88);
        let regen_start = engine.compositor.mipmap_regen_count();

        engine.set_tool(ToolKind::WatercolorRound);
        engine.set_pigment(PigmentId::UltramarineBlue);
        engine.push_stroke_samples(&[
            StrokeSample {
                x: 900.0,
                y: 1024.0,
                pressure: 0.8,
                altitude: 1.2,
                azimuth: 0.0,
                barrel_rotation: 0.0,
                time_sec: 0.01,
                phase: StrokePhase::Down,
                pointer_kind: PointerKind::Pen,
                buttons_mask: 1,
            },
            StrokeSample {
                x: 960.0,
                y: 1024.0,
                pressure: 0.8,
                altitude: 1.2,
                azimuth: 0.0,
                barrel_rotation: 0.0,
                time_sec: 0.02,
                phase: StrokePhase::Move,
                pointer_kind: PointerKind::Pen,
                buttons_mask: 1,
            },
        ]);
        for _ in 0..3 {
            engine.tick_and_render(1.0 / 60.0).expect("zoomed-in tick");
        }
        assert!(
            engine.compositor.mipmaps_dirty(),
            "zoomed-in painting must defer mipmap regeneration (mipmaps_dirty == true)"
        );
        assert_eq!(
            engine.compositor.mipmap_regen_count(),
            regen_start,
            "zoomed-in painting must perform ZERO mipmap regeneration dispatches"
        );

        engine.set_viewport(ViewportTransform {
            zoom: 0.8,
            ..ViewportTransform::default()
        });
        assert!(engine.current_effective_scale() < 0.88);
        engine.tick_and_render(1.0 / 60.0).expect("zoomed-out tick");
        assert!(
            !engine.compositor.mipmaps_dirty(),
            "zoomed-out presentation must regenerate mipmaps cleanly"
        );
        assert_eq!(engine.compositor.mipmap_regen_count(), regen_start + 1);

        engine.set_viewport(ViewportTransform {
            zoom: 3.0,
            ..ViewportTransform::default()
        });
        engine.push_stroke_samples(&[StrokeSample {
            x: 1020.0,
            y: 1024.0,
            pressure: 0.8,
            altitude: 1.2,
            azimuth: 0.0,
            barrel_rotation: 0.0,
            time_sec: 0.03,
            phase: StrokePhase::Move,
            pointer_kind: PointerKind::Pen,
            buttons_mask: 1,
        }]);
        engine
            .tick_and_render(1.0 / 60.0)
            .expect("zoomed-in move tick");
        assert!(engine.compositor.mipmaps_dirty());
        assert_eq!(engine.compositor.mipmap_regen_count(), regen_start + 1);

        engine.push_stroke_samples(&[StrokeSample {
            x: 1050.0,
            y: 1024.0,
            pressure: 0.8,
            altitude: 1.2,
            azimuth: 0.0,
            barrel_rotation: 0.0,
            time_sec: 0.04,
            phase: StrokePhase::Up,
            pointer_kind: PointerKind::Pen,
            buttons_mask: 0,
        }]);
        assert!(
            !engine.compositor.mipmaps_dirty(),
            "stroke end (StrokePhase::Up) must refresh deferred mipmaps cleanly"
        );
        assert_eq!(engine.compositor.mipmap_regen_count(), regen_start + 2);
    }

    #[test]
    fn transparent_desk_live_surface_keeps_cotton_sheet_opaque_and_surround_clear() {
        let mut engine = WatercolorEngine::new_headless(EngineConfig {
            canvas_preset: CanvasSizePreset::Canvas2K,
            surface_width: 640,
            surface_height: 480,
            scale_factor: 1.0,
            paper_seed: 0x51A7_E90D,
        })
        .expect("headless GPU init");
        engine.set_studio_theme(StudioTheme::LightStone);
        engine.set_viewport(ViewportTransform {
            pan_x: 0.0,
            pan_y: 0.0,
            zoom: 0.72,
            rotation_rad: 0.0,
            flip_x: false,
            safe_insets: ViewportSafeInsets::default(),
        });

        let opaque_rgba = engine
            .render_viewport_rgba8_display_p3(640, 480)
            .expect("opaque viewport render");
        assert_eq!(
            opaque_rgba[3], 255,
            "offscreen export corner must stay opaque"
        );
        assert!(
            opaque_rgba[0] > 180 && opaque_rgba[1] > 180 && opaque_rgba[2] > 170,
            "offscreen LightStone desk corner must remain warm stone"
        );

        let render_live_surface_bgra = |eng: &WatercolorEngine, is_premul: bool| -> Vec<u8> {
            let (w, h) = (640u32, 480u32);
            let target_tex = eng.gpu.device.create_texture(&wgpu::TextureDescriptor {
                label: Some("test_transparent_surface_bgra8_srgb"),
                size: wgpu::Extent3d {
                    width: w,
                    height: h,
                    depth_or_array_layers: 1,
                },
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format: wgpu::TextureFormat::Bgra8UnormSrgb,
                usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
                view_formats: &[],
                texture_binding_view_dimension: None,
            });
            let target_view = target_tex.create_view(&wgpu::TextureViewDescriptor::default());
            let mut encoder =
                eng.gpu
                    .device
                    .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                        label: Some("test_transparent_viewport"),
                    });
            let (cw, ch) = eng.active_layer().medium.tile_pool().canvas_dims();
            eng.viewport_renderer.render_to_view(
                &eng.gpu.queue,
                &mut encoder,
                &target_view,
                w,
                h,
                cw,
                ch,
                eng.viewport,
                eng.config.scale_factor,
                eng.studio_theme,
                false,
                false,
                true,
                is_premul,
            );
            let unpadded_bpr = w * 4;
            let align = wgpu::COPY_BYTES_PER_ROW_ALIGNMENT;
            let padded_bpr = unpadded_bpr.div_ceil(align) * align;
            let staging = eng.gpu.device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("test_transparent_readback"),
                size: (padded_bpr as u64) * (h as u64),
                usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
                mapped_at_creation: false,
            });
            encoder.copy_texture_to_buffer(
                wgpu::TexelCopyTextureInfo {
                    texture: &target_tex,
                    mip_level: 0,
                    origin: wgpu::Origin3d::ZERO,
                    aspect: wgpu::TextureAspect::All,
                },
                wgpu::TexelCopyBufferInfo {
                    buffer: &staging,
                    layout: wgpu::TexelCopyBufferLayout {
                        offset: 0,
                        bytes_per_row: Some(padded_bpr),
                        rows_per_image: Some(h),
                    },
                },
                wgpu::Extent3d {
                    width: w,
                    height: h,
                    depth_or_array_layers: 1,
                },
            );
            eng.gpu.queue.submit(Some(encoder.finish()));
            read_buffer_blocking(
                &eng.gpu.device,
                &staging,
                "transparent surface readback",
                |mapped: &[u8]| {
                    let mut out = vec![0u8; (w * h * 4) as usize];
                    for row in 0..h as usize {
                        let src = row * padded_bpr as usize;
                        let dst = row * unpadded_bpr as usize;
                        out[dst..dst + unpadded_bpr as usize]
                            .copy_from_slice(&mapped[src..src + unpadded_bpr as usize]);
                    }
                    Ok(out)
                },
            )
            .expect("read back transparent surface")
        };

        for is_premul in [true, false] {
            let bgra = render_live_surface_bgra(&engine, is_premul);

            for &(x, y) in &[(8usize, 8usize), (630, 8), (8, 470), (630, 470)] {
                let i = (y * 640 + x) * 4;
                assert_eq!(
                    &bgra[i..i + 4],
                    &[0, 0, 0, 0],
                    "is_premul={is_premul}: desk pixel ({x},{y}) must be fully transparent"
                );
            }

            let sample_alpha = |x: usize, y: usize| -> u8 { bgra[(y * 640 + x) * 4 + 3] };
            let se_bottom_a = sample_alpha(320, 404);
            let nw_top_a = sample_alpha(320, 72);
            assert!(
                (20..=185).contains(&se_bottom_a),
                "is_premul={is_premul}: SE drop shadow alpha={se_bottom_a} must be translucent"
            );
            assert!(
                se_bottom_a > nw_top_a + 15,
                "is_premul={is_premul}: drop shadow must fall toward bottom/right (se={se_bottom_a}, nw={nw_top_a})"
            );

            for y in (100usize..380).step_by(7) {
                for x in (180usize..460).step_by(7) {
                    let i = (y * 640 + x) * 4;
                    assert_eq!(
                        bgra[i + 3],
                        255,
                        "is_premul={is_premul}: cotton sheet interior ({x},{y}) must be 100% opaque"
                    );
                    assert_eq!(
                        [bgra[i + 2], bgra[i + 1], bgra[i]],
                        [opaque_rgba[i], opaque_rgba[i + 1], opaque_rgba[i + 2]],
                        "is_premul={is_premul}: cotton sheet RGB at ({x},{y}) must match Display P3 opaque render"
                    );
                }
            }
        }
    }

    #[test]
    fn bake_sparse_level_stack_records_gpu_error_when_paged_layer_lz4_is_corrupted() {
        use crate::engine::test_helpers::helper_stroke_line;

        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
        let mut t = 0.0f64;

        // Paint on Layer 0, add Layer 1, and page out Layer 0 under a strict inactive VRAM budget.
        engine.set_tool(ToolKind::WatercolorRound);
        engine.set_pigment(PigmentId::UltramarineBlue);
        engine.set_brush_size(96.0);
        engine.set_brush_water(0.70);
        engine.set_brush_load(0.85);
        helper_stroke_line(
            &mut engine,
            [600.0, 600.0],
            [820.0, 600.0],
            10,
            0.85,
            1.2,
            &mut t,
        );
        engine.step_simulation_headless(4, 1.0 / 60.0);
        engine.dry_instantly();

        let top = engine.add_layer("Superior");
        assert_eq!(top, 1);
        engine.set_inactive_layer_vram_budget(1);
        assert!(
            engine.is_layer_paged_out(0),
            "precondition: inactive Layer 0 must be paged out to CPU LZ4 archive"
        );
        assert!(
            engine.last_gpu_error().is_none(),
            "precondition: no GPU error before injecting LZ4 corruption"
        );

        // Corrupt the first paged LZ4 tile payload in Layer 0's archive (< 4-byte length prefix).
        let paged = engine.layers[0]
            .paged_out
            .as_mut()
            .expect("layer 0 paged archive");
        assert!(
            !paged.tiles_lz4.is_empty(),
            "precondition: paged archive must contain tiles"
        );
        paged.tiles_lz4[0].1 = vec![0xDE, 0xAD];

        // Rebuilding level caches hydrates Layer 0 into `below_cache` via `restore_layer_tile_lz4`.
        engine.rebuild_level_caches();

        let err = engine
            .last_gpu_error()
            .expect("corrupted paged LZ4 tile in bake_sparse_level_stack must record a GPU error");
        assert!(
            err.contains("below") || err.contains("truncated") || err.contains("paged"),
            "unexpected recorded GPU error message: {err}"
        );
    }

    #[test]
    fn target_sim_hz_adapts_by_total_tile_budget_including_large_custom_canvases() {
        let mut custom_large = WatercolorEngine::new_headless(EngineConfig {
            canvas_preset: engine_core::CanvasSizePreset::Custom {
                width: 4096,
                height: 3072,
            },
            ..EngineConfig::default()
        })
        .expect("headless custom 4096x3072 init");
        assert_eq!(
            custom_large.active_layer().medium.tile_pool().total_tiles(),
            3072
        );
        assert_eq!(custom_large.target_sim_hz(), 60.0);
        custom_large.wet_entire_support(0.6);
        assert_eq!(custom_large.target_sim_hz(), 30.0);

        let mut standard_2k =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless 2K init");
        standard_2k.wet_entire_support(0.6);
        assert_eq!(standard_2k.target_sim_hz(), 60.0);
    }
}
