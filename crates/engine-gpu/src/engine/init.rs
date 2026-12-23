//! Engine initialization, surface lifecycle, document reset, support switching,
//! GPU error/profiler telemetry, and shared layer-control synchronization.

use core::ffi::c_void;
use std::collections::{BTreeMap, HashMap};
use std::sync::Arc;

use engine_core::{
    recipe_preview_p3, validate_custom_canvas_dimensions, BrushConfig, CanvasSizePreset,
    EngineTelemetry, LayerBlendMode, LayerWetState, PigmentCatalog, PigmentSetKind,
    ProceduralColdPressSupport, StudioTheme, SupportDescriptor, SupportKind, SUPPORT_TEXTURE_SIZE,
};
use engine_media::{
    create_pigment_table_buffer, tile_grid_dims, DryingMode, LayerMedium, MediumModule,
    SupportGpuResources, WatercolorMedium, WatercolorPipelines, WatercolorSimParams,
};
use engine_stroke::{StrokePipeline, StrokePipelineConfig, StrokeSymmetry};
use glam::Vec2;
use half::f16;

use crate::compositor::SpectralCompositor;
use crate::engine::{recipe_preview_cache_key, LayerState};
use crate::gpu_context::{GpuContext, GpuPassTimings};
use crate::history::UndoHistory;
use crate::layer_stack::LayerStack;
use crate::snapshot::UndoDelta;
use crate::stroke_undo::StrokeUndoRecorder;
use crate::viewport::ViewportRenderer;
use crate::{
    DisplayColorSpace, EngineConfig, EngineError, RenderMode, ViewportTransform, WatercolorEngine,
    DEFAULT_INACTIVE_LAYER_VRAM_BUDGET_BYTES, DEFAULT_MAX_TOTAL_VRAM_BUDGET_BYTES,
};

const SUPPORT_UNDO_LABEL: &str = "Cambiar soporte";
const SUPPORT_WARMTH_UNDO_LABEL: &str = "Calidez del papel";
const MAX_SUPPORT_CACHE_ENTRIES: usize = 4;

fn validate_preset_bounds(preset: CanvasSizePreset) -> Result<(u32, u32), EngineError> {
    if let CanvasSizePreset::Custom { width, height } = preset {
        validate_custom_canvas_dimensions(width, height).map_err(|e| {
            EngineError::Io(format!(
                "invalid custom canvas dimensions {width}x{height}: {e}"
            ))
        })
    } else {
        Ok(preset.dimensions())
    }
}

impl WatercolorEngine {
    /// Initialize a headless GPU watercolor engine (used for testing, validation, and offline export).
    pub fn new_headless(config: EngineConfig) -> Result<Self, EngineError> {
        Self::init_internal(None, config)
    }

    /// Create an engine attached to a macOS `CAMetalLayer` pointer (`SurfaceTargetUnsafe::CoreAnimationLayer`).
    ///
    /// # Safety
    /// `layer_ptr` must be a valid, live `CAMetalLayer` pointer that outlives this engine.
    pub unsafe fn new_with_metal_layer(
        layer_ptr: *mut c_void,
        config: EngineConfig,
    ) -> Result<Self, EngineError> {
        if layer_ptr.is_null() {
            return Err(EngineError::NullLayerPointer);
        }
        Self::init_internal(Some(layer_ptr), config)
    }

    fn init_internal(
        metal_layer_ptr: Option<*mut c_void>,
        mut config: EngineConfig,
    ) -> Result<Self, EngineError> {
        let (cw, ch) = validate_preset_bounds(config.canvas_preset)?;
        config.surface_width = config.surface_width.max(1);
        config.surface_height = config.surface_height.max(1);
        config.scale_factor = config.scale_factor.max(1.0);

        // Kick off CPU procedural paper generation immediately on a background thread so its
        // ~21 ms synthesis overlaps 100% with wgpu/Metal adapter, device, and pipeline compilation!
        let px_per_mm = config.canvas_preset.px_per_mm();
        let support_kind = SupportKind::ColdPressCotton;
        let support_warmth = support_kind.default_warmth();
        let support_desc =
            SupportDescriptor::for_kind(support_kind, px_per_mm, support_warmth, config.paper_seed);
        let paper_desc = support_desc.clone();
        let paper_thread = std::thread::spawn(move || {
            ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, paper_desc)
        });

        // SAFETY: `new_with_metal_layer` guarantees a valid live `CAMetalLayer` pointer when `Some`.
        let gpu = unsafe {
            GpuContext::new(metal_layer_ptr, config.surface_width, config.surface_height)
        }?;

        let catalog = PigmentCatalog::v1_full();
        let gpu_slots = catalog.to_gpu_slot_table();
        let pigment_uniform_buffer =
            create_pigment_table_buffer(&gpu.device, &gpu.queue, &gpu_slots);
        let surface_format = gpu.surface_format();
        let display_color_space = gpu.initial_display_color_space();

        // Compile independent WGSL/Metal pipeline groups in parallel across threads while the
        // background paper thread finishes synthesizing the 1024x1024 cotton sheet!
        // `CeramicMixingTray` (~44.8 MiB VRAM) is allocated lazily on first tray interaction,
        // render, or non-empty tray restore so startup, idle, and timelapse replay pay 0 B!
        let paper_seed_u32 = config.paper_seed as u32;
        let device_ref = &gpu.device;
        let queue_ref = &gpu.queue;
        let (pipelines, mut compositor, mut viewport_renderer) = std::thread::scope(|scope| {
            let comp_handle = scope
                .spawn(|| SpectralCompositor::new(device_ref, queue_ref, cw, ch, paper_seed_u32));
            let vp_handle = scope.spawn(|| ViewportRenderer::new(device_ref, surface_format));
            let pipes = Arc::new(WatercolorPipelines::new(device_ref, queue_ref));
            // A panicking init thread surfaces as a typed error instead of unwinding through FFI.
            let comp = comp_handle.join().map_err(|_| {
                EngineError::Io("compositor pipeline initialization thread panicked".to_string())
            })?;
            let vp = vp_handle.join().map_err(|_| {
                EngineError::Io("viewport pipeline initialization thread panicked".to_string())
            })?;
            Ok::<_, EngineError>((pipes, comp, vp))
        })?;
        viewport_renderer.bind_composite(&gpu.device, compositor.composite_view());

        let support_map = paper_thread.join().unwrap_or_else(|_| {
            ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, support_desc)
        });
        let support_gpu = Arc::new(SupportGpuResources::upload(
            &gpu.device,
            &gpu.queue,
            &support_map,
        ));
        let mut support_cache = HashMap::with_capacity(4);
        support_cache.insert((support_kind, config.paper_seed), Arc::clone(&support_gpu));

        let sim_params = WatercolorSimParams {
            paper_px_per_mm: px_per_mm,
            paper_seed: config.paper_seed as u32,
            ..WatercolorSimParams::default()
        };

        let brush = BrushConfig::default();
        let mut layer0_medium = LayerMedium::watercolor(WatercolorMedium::new_shared(
            &gpu.device,
            &gpu.queue,
            cw,
            ch,
            Arc::clone(&support_gpu),
            Arc::clone(&pigment_uniform_buffer),
            Arc::clone(&pipelines),
            sim_params,
        ));
        layer0_medium.set_active_recipe(Some(brush.recipe));
        layer0_medium.set_active_dynamics(brush.dynamics);

        {
            let mut enc = gpu
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("initial_paper_composite"),
                });
            compositor.composite_dirty(
                &gpu.device,
                &gpu.queue,
                &mut enc,
                layer0_medium.as_module_mut(),
                1,
                1.0,
                LayerBlendMode::Normal,
                RenderMode::StudioPaper,
            );
            compositor.ensure_mipmaps_fresh(&gpu.queue, &mut enc);
            gpu.queue.submit(Some(enc.finish()));
        }

        let (tx, ty) = tile_grid_dims(cw, ch);
        let vram_bytes = layer0_medium.estimated_vram_bytes()
            + support_gpu.vram_bytes
            + compositor.estimated_vram_bytes();
        log::info!(
            "Initialized WatercolorEngine v1 ({}x{}, adapter={:?}, vram={:.1} MiB, rgba16f_px_bytes={})",
            cw,
            ch,
            gpu.adapter_name,
            vram_bytes as f64 / (1024.0 * 1024.0),
            4 * core::mem::size_of::<f16>(),
        );

        let layers = LayerStack::new(LayerState {
            id: 1,
            name: "Capa 1".to_string(),
            visible: true,
            opacity: 1.0,
            locked: false,
            blend_mode: LayerBlendMode::Normal,
            medium: layer0_medium,
            last_used_epoch: 1,
            custom_slots_dirty_mask: 0,
            paged_out: None,
        });

        let active_recipe_p3 = recipe_preview_p3(
            &brush.recipe,
            &catalog,
            &[],
            &support_gpu.descriptor().paper_reflectance,
        );
        let cached_recipe_preview_key =
            recipe_preview_cache_key(&brush.recipe, support_kind, support_warmth, 0);

        Ok(Self {
            config,
            brush,
            viewport: ViewportTransform::default(),
            render_mode: RenderMode::StudioPaper,
            studio_theme: StudioTheme::LightStone,
            display_color_space,
            stroke_pipeline: StrokePipeline::new(StrokePipelineConfig::default()),
            pending_dabs: Vec::new(),
            gravity: Vec2::ZERO,
            symmetry: StrokeSymmetry::Off,
            drying_paused: false,
            drying_speed: 1.0,
            support_kind,
            support_warmth,
            pigment_set: PigmentSetKind::Classic14,
            catalog,
            custom_pigments: [None, None],
            telemetry: EngineTelemetry {
                fps: 120.0,
                gpu_frame_ms: 0.0,
                sim_hz: 60.0,
                active_tiles: 0,
                total_tiles: tx * ty,
                vram_bytes,
                wet_state: LayerWetState::Dry,
                canvas_width: cw,
                canvas_height: ch,
                brush_water_remaining: 1.0,
                brush_pigment_remaining: 1.0,
                layer_count: 1,
                active_layer_index: 0,
                can_undo: false,
                can_redo: false,
                undo_steps: 0,
                redo_steps: 0,
                undo_ram_bytes: 0,
                active_recipe_p3,
            },
            gpu,
            support_gpu,
            support_cache,
            pigment_uniform_buffer,
            pipelines,
            preview_scratch: std::cell::RefCell::new(None),
            support_state_gen: 1,
            custom_pigment_gen: 0,
            cached_recipe_preview_key,
            cached_recipe_preview_p3: active_recipe_p3,
            layers,
            next_layer_id: 2,
            layer_lru_epoch: 1,
            inactive_layer_vram_budget_bytes: DEFAULT_INACTIVE_LAYER_VRAM_BUDGET_BYTES,
            max_vram_budget_bytes: DEFAULT_MAX_TOTAL_VRAM_BUDGET_BYTES,
            layer_eviction_count: 0,
            layer_page_in_count: 0,
            mixing_tray: None,
            tray_render_dirty: true,
            cached_tray_rgba8: None,
            tray_snapshot_dirty: true,
            cached_tray_lz4: None,
            cached_tray_snapshot: None,
            tray_render_readback_count: 0,
            tray_snapshot_readback_count: 0,
            pending_tray_undo: None,
            undo_history: UndoHistory::default(),
            stroke_undo: StrokeUndoRecorder::new(),
            wet_pigment_tiles: HashMap::new(),
            compositor,
            viewport_renderer,
            offscreen_rgba8_scratch: None,
            surface_dirty: true,
            sim_accumulator: 0.0,
            last_layer_props_undo: None,
            last_support_undo: None,
            ema_fps: 120.0,
            ema_frame_ms: 0.0,
        })
    }

    /// Returns `true` if the underlying wgpu GPU device has been lost or destroyed.
    pub fn is_device_lost(&self) -> bool {
        self.gpu.is_device_lost()
    }

    /// Returns the most recent uncaptured wgpu GPU error or device-lost diagnostic message, if any.
    pub fn last_gpu_error(&self) -> Option<String> {
        self.gpu.last_error()
    }

    pub(crate) fn record_gpu_error(&self, msg: String) {
        self.gpu.record_error(msg);
    }

    /// Set the target display color space (`DisplayP3` vs `Srgb`) for viewport presentation.
    pub fn set_display_color_space(&mut self, color_space: DisplayColorSpace) {
        if self.display_color_space != color_space {
            self.display_color_space = color_space;
            self.surface_dirty = true;
        }
    }

    /// Current target display color space for viewport presentation.
    pub fn display_color_space(&self) -> DisplayColorSpace {
        self.display_color_space
    }

    /// Returns `true` if the active GPU adapter/device supports `wgpu::Features::TIMESTAMP_QUERY`.
    pub fn supports_gpu_timestamps(&self) -> bool {
        self.gpu.supports_timestamps()
    }

    /// Enable or disable optional GPU pass timestamp profiling (`wgpu::Features::TIMESTAMP_QUERY`).
    /// Returns `true` if GPU timestamp profiling is active after the call (always `false` on
    /// adapters that do not expose `TIMESTAMP_QUERY`).
    pub fn set_gpu_profiling_enabled(&mut self, enabled: bool) -> bool {
        self.gpu.set_profiling_enabled(enabled)
    }

    /// Whether optional GPU timestamp profiling is currently enabled.
    pub fn gpu_profiling_enabled(&self) -> bool {
        self.gpu.profiling_enabled()
    }

    /// Most recently measured GPU pass timings (zeros if profiling is disabled or unsupported).
    pub fn last_gpu_pass_timings(&self) -> GpuPassTimings {
        self.gpu.last_pass_timings()
    }

    /// Flush any in-flight GPU timestamp readbacks synchronously and return updated timings.
    pub fn flush_gpu_timings(&mut self) -> GpuPassTimings {
        self.gpu.flush_timings()
    }

    pub(crate) fn current_sim_params(&self) -> WatercolorSimParams {
        WatercolorSimParams {
            drying_rate: self.drying_speed,
            gravity: [self.gravity.x, self.gravity.y],
            paper_px_per_mm: self.config.canvas_preset.px_per_mm(),
            paper_seed: self.config.paper_seed as u32,
            ..WatercolorSimParams::default()
        }
    }

    pub(crate) fn sync_active_layer_controls(&mut self) {
        let gravity = self.gravity;
        let drying_mode = if self.drying_paused {
            DryingMode::Paused
        } else {
            DryingMode::Normal
        };
        let speed = self.drying_speed;
        let recipe = self.brush.recipe;
        let dynamics = self.brush.dynamics;
        let active_idx = self.layers.active_index();
        for (i, layer) in self.layers.iter_mut().enumerate() {
            layer.medium.set_paused_inactive(i != active_idx);
            layer.medium.set_drying_speed(speed);
        }
        let active = self.active_layer_mut();
        active.medium.set_gravity(gravity.x, gravity.y);
        active.medium.set_drying_mode(drying_mode);
        active.medium.set_active_recipe(Some(recipe));
        active.medium.set_active_dynamics(dynamics);
    }

    pub fn resize_surface(&mut self, width: u32, height: u32, scale_factor: f32) {
        self.config.surface_width = width.max(1);
        self.config.surface_height = height.max(1);
        self.config.scale_factor = scale_factor.max(1.0);
        if let Some(format) = self
            .gpu
            .resize_surface(self.config.surface_width, self.config.surface_height)
        {
            self.viewport_renderer
                .ensure_surface_format(&self.gpu.device, format);
        }
        self.surface_dirty = true;
    }

    pub fn set_canvas_preset(&mut self, preset: CanvasSizePreset) -> Result<(), EngineError> {
        validate_preset_bounds(preset)?;
        if self.config.canvas_preset == preset {
            return Ok(());
        }
        self.reset_document_internal(
            preset,
            self.support_kind,
            self.support_warmth,
            self.config.paper_seed,
        )
    }

    pub(crate) fn reset_document_internal(
        &mut self,
        preset: CanvasSizePreset,
        support: SupportKind,
        warmth: f32,
        seed: u64,
    ) -> Result<(), EngineError> {
        let (cw, ch) = validate_preset_bounds(preset)?;
        self.flush_pending_async_undo_blocking();
        self.config.canvas_preset = preset;
        self.config.paper_seed = seed;
        self.support_kind = support;
        self.support_warmth = warmth.clamp(0.0, 1.0);
        self.support_state_gen = self.support_state_gen.wrapping_add(1);

        let px_per_mm = preset.px_per_mm();
        let support_desc =
            SupportDescriptor::for_kind(self.support_kind, px_per_mm, self.support_warmth, seed);
        self.support_gpu = self.get_or_upload_support_gpu(support_desc);

        self.pending_dabs.clear();
        self.stroke_pipeline.reset();
        self.stroke_undo.clear_active_stroke();
        self.wet_pigment_tiles.clear();
        self.pending_tray_undo = None;
        self.undo_history.clear();
        self.last_layer_props_undo = None;
        self.last_support_undo = None;
        self.sim_accumulator = 0.0;
        self.surface_dirty = true;

        self.compositor.resize_canvas(&self.gpu.device, cw, ch);
        self.compositor
            .ensure_paper_macro_noise_seed(&self.gpu.queue, seed as u32);
        self.compositor
            .set_optical_state_generations(self.support_state_gen, self.custom_pigment_gen);
        self.viewport_renderer
            .bind_composite(&self.gpu.device, self.compositor.composite_view());

        self.next_layer_id = 2;
        self.layer_lru_epoch = self.layer_lru_epoch.saturating_add(1);
        let layer0 = self.create_fresh_layer(1, "Capa 1".to_string());
        self.layers.replace(LayerStack::new(layer0));
        self.sync_active_layer_controls();

        self.rebuild_caches_and_recomposite();
        self.refresh_telemetry(60.0);
        Ok(())
    }

    pub fn new_document(
        &mut self,
        preset: CanvasSizePreset,
        support: SupportKind,
        warmth: f32,
    ) -> Result<(), EngineError> {
        validate_preset_bounds(preset)?;
        self.flush_pending_async_undo_blocking();
        // Drop the ceramic mixing tray completely so a fresh document reclaims ~44.8 MiB VRAM
        // until the user opens/interacts with the mixing tray again.
        self.mixing_tray = None;
        self.tray_render_dirty = true;
        self.tray_snapshot_dirty = true;
        self.cached_tray_rgba8 = None;
        self.cached_tray_lz4 = None;
        self.cached_tray_snapshot = None;
        self.offscreen_rgba8_scratch = None;
        self.custom_pigments = [None, None];
        self.custom_pigment_gen = self.custom_pigment_gen.wrapping_add(1);
        self.upload_pigment_table();
        self.reset_document_internal(preset, support, warmth, self.config.paper_seed)
    }

    pub fn set_studio_theme(&mut self, theme: StudioTheme) {
        if self.studio_theme != theme {
            self.studio_theme = theme;
            self.surface_dirty = true;
        }
    }

    pub fn set_support(&mut self, kind: SupportKind, warmth: f32) {
        let w = if warmth.is_finite() {
            warmth.clamp(0.0, 1.0)
        } else {
            kind.default_warmth()
        };
        if self.support_kind == kind && (self.support_warmth - w).abs() < 1e-4 {
            return;
        }
        let is_warmth_only = self.support_kind == kind;
        self.flush_pending_async_undo_blocking();
        let before_meta = self.capture_structural_snapshot(false);
        self.apply_support_internal(kind, w);
        let after_meta = self.capture_structural_snapshot(false);
        if is_warmth_only {
            let now = std::time::Instant::now();
            let coalesce = matches!(
                self.last_support_undo,
                Some((prev_kind, at))
                    if prev_kind == kind
                        && now.duration_since(at) <= crate::engine::layers::LAYER_PROPS_COALESCE_WINDOW
            ) && self.undo_history.peek_undo_label()
                == Some(SUPPORT_WARMTH_UNDO_LABEL)
                && self.undo_history.redo_is_empty();
            if !(coalesce && self.undo_history.amend_top_after_meta(after_meta.clone())) {
                self.undo_history.push(UndoDelta {
                    label: SUPPORT_WARMTH_UNDO_LABEL.to_string(),
                    before_tiles: BTreeMap::new(),
                    after_tiles: BTreeMap::new(),
                    before_meta: Some(before_meta),
                    after_meta: Some(after_meta),
                });
            }
            self.last_support_undo = Some((kind, now));
        } else {
            self.last_support_undo = None;
            self.undo_history.push(UndoDelta {
                label: SUPPORT_UNDO_LABEL.to_string(),
                before_tiles: BTreeMap::new(),
                after_tiles: BTreeMap::new(),
                before_meta: Some(before_meta),
                after_meta: Some(after_meta),
            });
        }
        self.refresh_telemetry(self.telemetry.sim_hz.max(30.0));
    }

    pub(crate) fn insert_support_cache_bounded(
        &mut self,
        key: (SupportKind, u64),
        res: Arc<SupportGpuResources>,
    ) {
        if !self.support_cache.contains_key(&key)
            && self.support_cache.len() >= MAX_SUPPORT_CACHE_ENTRIES
        {
            let active_key = (self.support_kind, self.config.paper_seed);
            if let Some(evict_key) = self
                .support_cache
                .keys()
                .copied()
                .find(|&k| k != active_key && k != key)
            {
                self.support_cache.remove(&evict_key);
            } else {
                self.support_cache.clear();
            }
        }
        self.support_cache.insert(key, res);
    }

    pub(crate) fn get_or_upload_support_gpu(
        &mut self,
        desc: SupportDescriptor,
    ) -> Arc<SupportGpuResources> {
        let key = (desc.kind, desc.seed);
        if let Some(cached) = self.support_cache.get(&key) {
            cached.write_descriptor_uniform(&self.gpu.queue, &desc);
            return Arc::clone(cached);
        }
        let support_map = ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, desc);
        let uploaded = Arc::new(SupportGpuResources::upload(
            &self.gpu.device,
            &self.gpu.queue,
            &support_map,
        ));
        self.insert_support_cache_bounded(key, Arc::clone(&uploaded));
        uploaded
    }

    pub(crate) fn apply_support_internal(&mut self, kind: SupportKind, warmth: f32) {
        let w = warmth.clamp(0.0, 1.0);
        let px_per_mm = self.config.canvas_preset.px_per_mm();
        let desc = SupportDescriptor::for_kind(kind, px_per_mm, w, self.config.paper_seed);

        let is_warmth_only = kind == self.support_kind;
        if is_warmth_only {
            // Live warmth slider fast path: rewrites the shared 64-byte uniform buffer and
            // interior-mutable descriptor in <0.01ms without regenerating 1024² maps or BindGroups!
            self.support_warmth = w;
            self.support_gpu
                .write_descriptor_uniform(&self.gpu.queue, &desc);
        } else {
            self.support_kind = kind;
            self.support_warmth = w;
            self.support_gpu = self.get_or_upload_support_gpu(desc);
            for layer in &mut self.layers {
                layer.medium.set_support_gpu(Arc::clone(&self.support_gpu));
            }
            self.compositor.invalidate_bind_group();
        }
        self.support_state_gen = self.support_state_gen.wrapping_add(1);
        self.compositor
            .set_optical_state_generations(self.support_state_gen, self.custom_pigment_gen);
        self.active_layer_mut().medium.mark_all_tiles_dirty();
        self.surface_dirty = true;
        // Defer synchronous recomposite for live warmth drags so rapid slider events coalesce onto
        // the next `tick_and_render`, `render_offscreen_rgba8`, or `export_image` pass; full
        // support swaps still recomposite immediately.
        if !is_warmth_only {
            self.composite_active_dirty_now();
        }
    }

    pub fn support_kind(&self) -> SupportKind {
        self.support_kind
    }

    pub fn support_warmth(&self) -> f32 {
        self.support_warmth
    }
}

#[cfg(test)]
mod tests {
    use engine_core::{CanvasSizePreset, LayerWetState};

    use crate::{EngineConfig, WatercolorEngine};

    #[test]
    fn preset_switch_2k_4k_and_clear_work_cleanly() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
        assert_eq!(engine.telemetry().canvas_width, 2048);
        assert_eq!(engine.telemetry().total_tiles, 1024);

        engine
            .set_canvas_preset(CanvasSizePreset::Canvas4K)
            .expect("switch to 4K preset");
        assert_eq!(engine.telemetry().canvas_width, 4096);
        assert_eq!(engine.telemetry().total_tiles, 4096);
        assert!(engine.telemetry().vram_bytes > 100 * 1024 * 1024);

        engine.wet_entire_support(0.6);
        assert_eq!(engine.telemetry().wet_state, LayerWetState::WetActive);
        assert_eq!(engine.telemetry().active_tiles, 4096);
        assert!((engine.telemetry().sim_hz - 30.0).abs() < 0.1);

        engine.clear_canvas();
        assert_eq!(engine.telemetry().active_tiles, 0);
        assert_eq!(engine.telemetry().wet_state, LayerWetState::Dry);
    }

    #[test]
    fn custom_canvas_dimensions_validate_before_gpu_alloc_and_switch_cleanly() {
        for bad in [(100, 100), (513, 512), (8192, 8192), (0, 2048)] {
            let err = WatercolorEngine::new_headless(EngineConfig {
                canvas_preset: CanvasSizePreset::Custom {
                    width: bad.0,
                    height: bad.1,
                },
                ..EngineConfig::default()
            });
            assert!(
                err.is_err(),
                "invalid custom dims {:?} must return Err before GPU allocation",
                bad
            );
        }

        let mut engine = WatercolorEngine::new_headless(EngineConfig {
            canvas_preset: CanvasSizePreset::Custom {
                width: 2560,
                height: 1920,
            },
            ..EngineConfig::default()
        })
        .expect("valid custom 2560x1920 headless init");
        assert_eq!(engine.telemetry().canvas_width, 2560);
        assert_eq!(engine.telemetry().canvas_height, 1920);
        assert_eq!(engine.telemetry().total_tiles, (2560 / 64) * (1920 / 64));

        // Invalid preset switch or new_document must fail cleanly and leave active document intact.
        assert!(engine
            .set_canvas_preset(CanvasSizePreset::Custom {
                width: 8192,
                height: 4096,
            })
            .is_err());
        assert!(engine
            .new_document(
                CanvasSizePreset::Custom {
                    width: 600,
                    height: 600,
                },
                engine_core::SupportKind::RoughCotton,
                0.5,
            )
            .is_err());
        assert_eq!(engine.telemetry().canvas_width, 2560);
        assert_eq!(engine.telemetry().canvas_height, 1920);

        engine
            .new_document(
                CanvasSizePreset::Custom {
                    width: 512,
                    height: 512,
                },
                engine_core::SupportKind::HotPressCotton,
                0.4,
            )
            .expect("valid 512x512 custom new_document");
        assert_eq!(engine.telemetry().canvas_width, 512);
        assert_eq!(engine.telemetry().canvas_height, 512);
        assert_eq!(engine.telemetry().total_tiles, 64);
    }
}
