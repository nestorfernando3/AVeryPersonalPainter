//! wgpu v31 engine runtime, sparse storage tile pools, 3-level spectral Display P3
//! compositor, and 60–120 fps viewport presenter.

mod compositor;
pub mod document;
pub mod history;
pub mod snapshot;
mod viewport;

use core::ffi::c_void;
use std::path::Path;
use std::time::Instant;

use engine_core::{
    BrushConfig, CanvasSizePreset, ColorP3, CustomOpacityLevel, EngineTelemetry, ExportFormat,
    LayerInfo, LayerWetState, PigmentCatalog, PigmentGpuData, PigmentId, PigmentRecipe,
    ProceduralColdPressSupport, SampledRecipeResult, StudioTheme, SupportDescriptor, SupportKind,
    ToolKind, SUPPORT_TEXTURE_SIZE,
};
use engine_media::{
    tile_grid_dims, DryingMode, MediumModule, WatercolorMedium, WatercolorSimParams,
};
use engine_stroke::{
    FootprintDab, PressureCurvePreset, PressureSpline, StabilizationMode, StrokePipeline,
    StrokePipelineConfig, StrokeSample,
};
use glam::Vec2;
use half::f16;
use thiserror::Error;

use crate::compositor::SpectralCompositor;
use crate::viewport::ViewportRenderer;

/// Display visualization mode for the canvas viewport.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum RenderMode {
    /// Natural studio paper + oblique lighting + wet specular sheen.
    #[default]
    StudioPaper = 0,
    /// On-demand auxiliary moisture heat/overlay map.
    MoistureMap = 1,
}

impl RenderMode {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::MoistureMap,
            _ => Self::StudioPaper,
        }
    }
}

/// Camera transform for smooth 60–120 fps pan, zoom, free rotation, and horizontal flip.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct ViewportTransform {
    pub pan_x: f32,
    pub pan_y: f32,
    pub zoom: f32,
    pub rotation_rad: f32,
    pub flip_x: bool,
}

impl Default for ViewportTransform {
    fn default() -> Self {
        Self {
            pan_x: 0.0,
            pan_y: 0.0,
            zoom: 1.0,
            rotation_rad: 0.0,
            flip_x: false,
        }
    }
}

impl ViewportTransform {
    /// Exact screen-to-canvas inverse transform matching `viewport.wgsl` and macOS `CanvasNSView`.
    pub fn screen_to_canvas(self, screen_px: Vec2, view_size: Vec2, canvas_size: Vec2) -> Vec2 {
        let fit_scale =
            0.90 * (view_size.x / canvas_size.x.max(1.0)).min(view_size.y / canvas_size.y.max(1.0));
        let eff_scale = (fit_scale * self.zoom.max(0.05)).max(1e-4);
        let mut d = (screen_px - view_size * 0.5) / eff_scale;
        if self.flip_x {
            d.x = -d.x;
        }
        let (s, c) = self.rotation_rad.sin_cos();
        let r = Vec2::new(d.x * c + d.y * s, -d.x * s + d.y * c);
        canvas_size * 0.5 + r - Vec2::new(self.pan_x, self.pan_y)
    }
}

/// Initialization configuration for [`WatercolorEngine`].
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct EngineConfig {
    pub canvas_preset: CanvasSizePreset,
    pub surface_width: u32,
    pub surface_height: u32,
    pub scale_factor: f32,
    pub paper_seed: u64,
}

impl Default for EngineConfig {
    fn default() -> Self {
        Self {
            canvas_preset: CanvasSizePreset::Canvas2K,
            surface_width: 1440,
            surface_height: 900,
            scale_factor: 2.0,
            paper_seed: 0x51A7_E90D,
        }
    }
}

/// Errors returned by GPU initialization or rendering.
#[derive(Debug, Error)]
pub enum EngineError {
    #[error("no compatible wgpu adapter found")]
    NoAdapter,
    #[error("failed to request wgpu device: {0}")]
    RequestDevice(#[from] wgpu::RequestDeviceError),
    #[error("failed to create wgpu surface: {0}")]
    CreateSurface(#[from] wgpu::CreateSurfaceError),
    #[error("invalid null CAMetalLayer pointer")]
    NullLayerPointer,
    #[error("failed to read back rendered frame: {0}")]
    Readback(String),
    #[error("document or image I/O error: {0}")]
    Io(String),
}

struct SurfaceContext {
    surface: wgpu::Surface<'static>,
    config: wgpu::SurfaceConfiguration,
    needs_reconfigure: bool,
}

/// Main GPU watercolor painting engine (wgpu v31 sparse storage pools, WGSL hybrid solver,
/// live GPU brush reservoir, 3-level spectral Display P3 compositor, and 60–120 fps viewport).
pub struct WatercolorEngine {
    config: EngineConfig,
    brush: BrushConfig,
    viewport: ViewportTransform,
    render_mode: RenderMode,
    stroke_pipeline: StrokePipeline,
    pending_dabs: Vec<FootprintDab>,
    gravity: Vec2,
    drying_paused: bool,
    telemetry: EngineTelemetry,

    // wgpu v31 runtime & pipelines
    _instance: wgpu::Instance,
    device: wgpu::Device,
    queue: wgpu::Queue,
    surface_ctx: Option<SurfaceContext>,
    medium: WatercolorMedium,
    compositor: SpectralCompositor,
    viewport_renderer: ViewportRenderer,
    sim_accumulator: f32,
    ema_fps: f32,
    ema_frame_ms: f32,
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
        config.surface_width = config.surface_width.max(1);
        config.surface_height = config.surface_height.max(1);
        config.scale_factor = config.scale_factor.max(1.0);

        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle());

        let surface = if let Some(layer_ptr) = metal_layer_ptr {
            // SAFETY: Caller guarantees `layer_ptr` is a live `CAMetalLayer` pointer outliving `WatercolorEngine`.
            let s = unsafe {
                instance
                    .create_surface_unsafe(wgpu::SurfaceTargetUnsafe::CoreAnimationLayer(layer_ptr))
            }?;
            Some(s)
        } else {
            None
        };

        let adapter = pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions {
            power_preference: wgpu::PowerPreference::HighPerformance,
            compatible_surface: surface.as_ref(),
            force_fallback_adapter: false,
            apply_limit_buckets: false,
        }))
        .map_err(|_| EngineError::NoAdapter)?;

        let optional_features = adapter.features() & wgpu::Features::TEXTURE_FORMAT_16BIT_NORM;
        let (device, queue) =
            pollster::block_on(adapter.request_device(&wgpu::DeviceDescriptor {
                label: Some("avpp_watercolor_device"),
                required_features: optional_features,
                required_limits: adapter.limits(),
                experimental_features: wgpu::ExperimentalFeatures::disabled(),
                memory_hints: wgpu::MemoryHints::Performance,
                trace: wgpu::Trace::Off,
                ..Default::default()
            }))?;

        let surface_ctx = if let Some(surface) = surface {
            let caps = surface.get_capabilities(&adapter);
            let format = if caps.formats.contains(&wgpu::TextureFormat::Bgra8UnormSrgb) {
                wgpu::TextureFormat::Bgra8UnormSrgb
            } else {
                caps.formats
                    .iter()
                    .copied()
                    .find(|f| {
                        matches!(
                            f,
                            wgpu::TextureFormat::Bgra8UnormSrgb
                                | wgpu::TextureFormat::Rgba8UnormSrgb
                        )
                    })
                    .unwrap_or(caps.formats[0])
            };
            let color_space = if caps
                .color_spaces(format)
                .contains(wgpu::SurfaceColorSpaces::DISPLAY_P3)
            {
                wgpu::SurfaceColorSpace::DisplayP3
            } else {
                wgpu::SurfaceColorSpace::Auto
            };
            let alpha_mode = caps
                .alpha_modes
                .first()
                .copied()
                .unwrap_or(wgpu::CompositeAlphaMode::Auto);
            let present_mode = if caps.present_modes.contains(&wgpu::PresentMode::Fifo) {
                wgpu::PresentMode::Fifo
            } else {
                caps.present_modes[0]
            };
            let surf_cfg = wgpu::SurfaceConfiguration {
                usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
                format,
                width: config.surface_width,
                height: config.surface_height,
                present_mode,
                desired_maximum_frame_latency: 2,
                alpha_mode,
                view_formats: vec![],
                color_space,
            };
            surface.configure(&device, &surf_cfg);
            Some(SurfaceContext {
                surface,
                config: surf_cfg,
                needs_reconfigure: false,
            })
        } else {
            None
        };

        let (cw, ch) = config.canvas_preset.dimensions();
        let px_per_mm = config.canvas_preset.px_per_mm();
        let support_desc = SupportDescriptor::cold_press_cotton(px_per_mm, config.paper_seed);
        let support_map = ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, support_desc);
        let catalog = PigmentCatalog::prototype_triad();

        let sim_params = WatercolorSimParams {
            paper_px_per_mm: px_per_mm,
            paper_seed: config.paper_seed as u32,
            ..WatercolorSimParams::default()
        };

        let mut medium =
            WatercolorMedium::new(&device, &queue, cw, ch, &support_map, &catalog, sim_params);
        let mut compositor = SpectralCompositor::new(&device, cw, ch);

        let surface_format = surface_ctx
            .as_ref()
            .map(|c| c.config.format)
            .unwrap_or(wgpu::TextureFormat::Bgra8UnormSrgb);
        let mut viewport_renderer = ViewportRenderer::new(&device, surface_format);
        viewport_renderer.bind_composite(&device, compositor.composite_view());

        // Perform initial full-sheet clean paper composite so the very first frame is crisp cotton paper.
        {
            let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("initial_paper_composite"),
            });
            compositor.composite_dirty(
                &device,
                &queue,
                &mut enc,
                &mut medium,
                RenderMode::StudioPaper,
            );
            queue.submit(Some(enc.finish()));
        }

        let (tx, ty) = tile_grid_dims(cw, ch);
        let vram_bytes = medium.estimated_vram_bytes() + compositor.vram_bytes();
        log::info!(
            "Initialized WatercolorEngine ({}x{}, adapter={:?}, vram={:.1} MiB, rgba16f_px_bytes={})",
            cw,
            ch,
            adapter.get_info().name,
            vram_bytes as f64 / (1024.0 * 1024.0),
            4 * core::mem::size_of::<f16>(),
        );

        Ok(Self {
            config,
            brush: BrushConfig::default(),
            viewport: ViewportTransform::default(),
            render_mode: RenderMode::StudioPaper,
            stroke_pipeline: StrokePipeline::new(StrokePipelineConfig::default()),
            pending_dabs: Vec::new(),
            gravity: Vec2::ZERO,
            drying_paused: false,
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
                ..Default::default()
            },
            _instance: instance,
            device,
            queue,
            surface_ctx,
            medium,
            compositor,
            viewport_renderer,
            sim_accumulator: 0.0,
            ema_fps: 120.0,
            ema_frame_ms: 0.0,
        })
    }

    pub fn resize_surface(&mut self, width: u32, height: u32, scale_factor: f32) {
        self.config.surface_width = width.max(1);
        self.config.surface_height = height.max(1);
        self.config.scale_factor = scale_factor.max(1.0);
        if let Some(ctx) = self.surface_ctx.as_mut() {
            if ctx.config.width != self.config.surface_width
                || ctx.config.height != self.config.surface_height
            {
                ctx.config.width = self.config.surface_width;
                ctx.config.height = self.config.surface_height;
                ctx.surface.configure(&self.device, &ctx.config);
                ctx.needs_reconfigure = false;
                self.viewport_renderer
                    .ensure_surface_format(&self.device, ctx.config.format);
            }
        }
    }

    pub fn set_canvas_preset(&mut self, preset: CanvasSizePreset) {
        if self.config.canvas_preset == preset {
            return;
        }
        self.config.canvas_preset = preset;
        let (cw, ch) = preset.dimensions();
        let px_per_mm = preset.px_per_mm();
        let support_desc = SupportDescriptor::cold_press_cotton(px_per_mm, self.config.paper_seed);
        let support_map = ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, support_desc);

        self.pending_dabs.clear();
        self.stroke_pipeline.reset();
        self.sim_accumulator = 0.0;

        self.medium
            .reset_for_canvas(&self.device, &self.queue, cw, ch, &support_map);
        self.medium.set_gravity(self.gravity.x, self.gravity.y);
        self.medium.set_drying_mode(if self.drying_paused {
            DryingMode::Paused
        } else {
            DryingMode::Normal
        });

        self.compositor.resize_canvas(&self.device, cw, ch);
        self.viewport_renderer
            .bind_composite(&self.device, self.compositor.composite_view());

        let mut enc = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("preset_change_composite"),
            });
        self.compositor.composite_dirty(
            &self.device,
            &self.queue,
            &mut enc,
            &mut self.medium,
            self.render_mode,
        );
        self.queue.submit(Some(enc.finish()));
        self.refresh_telemetry(60.0);
    }

    pub fn set_viewport(&mut self, viewport: ViewportTransform) {
        self.viewport = viewport;
    }

    pub fn viewport(&self) -> ViewportTransform {
        self.viewport
    }

    pub fn set_tool(&mut self, tool: ToolKind) {
        self.brush.tool = tool;
    }

    pub fn set_pigment(&mut self, pigment: PigmentId) {
        self.brush.pigment = pigment;
    }

    pub fn set_brush_size(&mut self, size_px: f32) {
        self.brush.size_px = size_px.clamp(4.0, 320.0);
    }

    pub fn set_brush_water(&mut self, water: f32) {
        self.brush.water = water.clamp(0.0, 1.0);
    }

    pub fn set_brush_load(&mut self, load: f32) {
        self.brush.load = load.clamp(0.0, 1.0);
    }

    pub fn set_stabilization(&mut self, mode: StabilizationMode) {
        self.stroke_pipeline.set_stabilization(mode);
    }

    pub fn set_pressure_preset(&mut self, preset: PressureCurvePreset) {
        self.stroke_pipeline.set_pressure_preset(preset);
    }

    pub fn set_gravity(&mut self, tilt_x: f32, tilt_y: f32) {
        self.gravity = Vec2::new(tilt_x, tilt_y).clamp(Vec2::splat(-1.0), Vec2::splat(1.0));
        self.medium.set_gravity(self.gravity.x, self.gravity.y);
    }

    pub fn set_drying_paused(&mut self, paused: bool) {
        self.drying_paused = paused;
        self.medium.set_drying_mode(if paused {
            DryingMode::Paused
        } else {
            DryingMode::Normal
        });
        self.telemetry.wet_state = self.medium.wet_state();
    }

    pub fn set_render_mode(&mut self, mode: RenderMode) {
        if self.render_mode != mode {
            self.render_mode = mode;
            self.medium.mark_all_tiles_dirty();
        }
    }

    pub fn push_stroke_samples(&mut self, samples: &[StrokeSample]) {
        self.stroke_pipeline
            .process_samples(samples, &self.brush, &mut self.pending_dabs);
    }

    pub fn wet_entire_support(&mut self, amount: f32) {
        let mut enc = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("wet_entire_support"),
            });
        self.medium
            .wet_entire_support(&self.device, &self.queue, &mut enc, amount);
        self.compositor.composite_dirty(
            &self.device,
            &self.queue,
            &mut enc,
            &mut self.medium,
            self.render_mode,
        );
        self.queue.submit(Some(enc.finish()));
        self.refresh_telemetry(self.target_sim_hz());
    }

    pub fn dry_instantly(&mut self) {
        // Apply any queued dabs first so instant dry settles the artist's latest stroke cleanly!
        if !self.pending_dabs.is_empty() {
            let dabs = core::mem::take(&mut self.pending_dabs);
            let mut enc = self
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("pre_dry_dabs"),
                });
            self.medium
                .apply_dabs(&self.device, &self.queue, &mut enc, &dabs);
            self.queue.submit(Some(enc.finish()));
        }

        self.medium.dry_instantly(&self.device, &self.queue);
        self.sim_accumulator = 0.0;

        // Re-composite dried tiles immediately so wet specular sheen fades cleanly.
        let mut enc = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("post_dry_composite"),
            });
        self.compositor.composite_dirty(
            &self.device,
            &self.queue,
            &mut enc,
            &mut self.medium,
            self.render_mode,
        );
        self.queue.submit(Some(enc.finish()));
        self.refresh_telemetry(60.0);
    }

    pub fn clear_canvas(&mut self) {
        self.pending_dabs.clear();
        self.stroke_pipeline.reset();
        self.sim_accumulator = 0.0;
        self.medium.clear_with_device(&self.device, &self.queue);
        self.compositor.invalidate_bind_group();

        let mut enc = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("clear_canvas_composite"),
            });
        self.compositor.composite_dirty(
            &self.device,
            &self.queue,
            &mut enc,
            &mut self.medium,
            self.render_mode,
        );
        self.queue.submit(Some(enc.finish()));
        self.refresh_telemetry(60.0);
    }

    fn target_sim_hz(&self) -> f32 {
        if self.config.canvas_preset == CanvasSizePreset::Canvas4K
            && self.medium.active_tile_fraction() > 0.65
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

        // 1. Poll any completed async tile-stats & reservoir readback (non-blocking, zero stall!).
        self.medium.poll_async_readback(&self.device, &self.queue);

        let sim_hz = self.target_sim_hz();
        let step_dt = 1.0 / sim_hz;

        let mut encoder = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("watercolor_frame_encoder"),
            });

        // 2. Apply queued brush dabs into sparse pools + live GPU brush reservoir.
        if !self.pending_dabs.is_empty() {
            let dabs = core::mem::take(&mut self.pending_dabs);
            self.medium
                .apply_dabs(&self.device, &self.queue, &mut encoder, &dabs);
        }

        // 3. Decoupled fixed-timestep physics clock (60 Hz nominal, auto 30 Hz on heavy 4K washes).
        let mut stepped = false;
        if self.medium.active_tile_count() > 0 {
            self.sim_accumulator = (self.sim_accumulator + dt_clamped).min(step_dt * 3.0);
            let mut substeps = 0u32;
            while self.sim_accumulator >= step_dt && substeps < 3 {
                self.medium
                    .step_simulation(&self.device, &self.queue, &mut encoder, step_dt);
                self.sim_accumulator -= step_dt;
                substeps += 1;
                stepped = true;
            }
        } else {
            self.sim_accumulator = 0.0;
        }

        // Schedule non-blocking tile-stats + reservoir readback periodically.
        let readback_slot = if stepped {
            self.medium
                .encode_stats_readback_if_due(&mut encoder, false)
        } else {
            None
        };

        // 4. Incrementally composite ONLY dirty tiles into Linear Display P3 texture.
        self.compositor.composite_dirty(
            &self.device,
            &self.queue,
            &mut encoder,
            &mut self.medium,
            self.render_mode,
        );

        // 5. Present O(1) viewport quad if attached to a live `CAMetalLayer` surface.
        let mut acquired_frame: Option<wgpu::SurfaceTexture> = None;
        if let Some(ctx) = self.surface_ctx.as_mut() {
            if ctx.needs_reconfigure {
                ctx.surface.configure(&self.device, &ctx.config);
                ctx.needs_reconfigure = false;
            }
            match ctx.surface.get_current_texture() {
                wgpu::CurrentSurfaceTexture::Success(tex) => {
                    acquired_frame = Some(tex);
                }
                wgpu::CurrentSurfaceTexture::Suboptimal(tex) => {
                    ctx.needs_reconfigure = true;
                    acquired_frame = Some(tex);
                }
                wgpu::CurrentSurfaceTexture::Outdated | wgpu::CurrentSurfaceTexture::Lost => {
                    ctx.surface.configure(&self.device, &ctx.config);
                    ctx.needs_reconfigure = false;
                }
                wgpu::CurrentSurfaceTexture::Timeout | wgpu::CurrentSurfaceTexture::Occluded => {}
                wgpu::CurrentSurfaceTexture::Validation => {
                    log::warn!("wgpu surface validation warning during get_current_texture");
                }
            }

            if let Some(frame) = acquired_frame.as_ref() {
                let view = frame
                    .texture
                    .create_view(&wgpu::TextureViewDescriptor::default());
                let (cw, ch) = self.medium.tiles().canvas_dims();
                self.viewport_renderer.render_to_view(
                    &self.queue,
                    &mut encoder,
                    &view,
                    ctx.config.width,
                    ctx.config.height,
                    cw,
                    ch,
                    self.viewport,
                    self.config.scale_factor,
                    false,
                    false,
                );
            }
        }

        self.queue.submit(Some(encoder.finish()));

        if let Some(slot_idx) = readback_slot {
            self.medium.arm_stats_readback(slot_idx);
        }
        if let Some(frame) = acquired_frame {
            self.queue.present(frame);
        }

        // Update EMA frame timing & live telemetry.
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

    pub fn step_simulation_headless(&mut self, steps: u32, dt_sec: f32) {
        let step_dt = if dt_sec.is_finite() {
            dt_sec.clamp(0.002, 0.05)
        } else {
            1.0 / 60.0
        };

        if !self.pending_dabs.is_empty() {
            let dabs = core::mem::take(&mut self.pending_dabs);
            let mut enc = self
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("headless_apply_dabs"),
                });
            self.medium
                .apply_dabs(&self.device, &self.queue, &mut enc, &dabs);
            self.queue.submit(Some(enc.finish()));
        }

        // Step in compact batches, syncing sparse frontier expansion & dry retirement every 8 steps.
        let mut remaining = steps;
        while remaining > 0 && self.medium.active_tile_count() > 0 {
            let batch = remaining.min(8);
            let mut enc = self
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("headless_sim_batch"),
                });
            for _ in 0..batch {
                self.medium
                    .step_simulation(&self.device, &self.queue, &mut enc, step_dt);
            }
            self.queue.submit(Some(enc.finish()));
            self.medium
                .sync_tile_stats_blocking(&self.device, &self.queue);
            remaining -= batch;
        }

        // Composite all dirty tiles so headless readback reflects the exact updated state.
        let mut enc = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("headless_post_sim_composite"),
            });
        self.compositor.composite_dirty(
            &self.device,
            &self.queue,
            &mut enc,
            &mut self.medium,
            self.render_mode,
        );
        self.queue.submit(Some(enc.finish()));
        let _ = self.device.poll(wgpu::PollType::wait_indefinitely());

        self.refresh_telemetry(1.0 / step_dt);
    }

    /// Render the active canvas sheet directly to an 8-bit Display P3 / sRGB-transfer RGBA buffer.
    pub fn render_to_rgba8_display_p3(
        &mut self,
        out_width: u32,
        out_height: u32,
    ) -> Result<Vec<u8>, EngineError> {
        self.render_offscreen_rgba8(out_width, out_height, true)
    }

    /// Render using either direct 1:1 canvas mapping or the full interactive studio viewport transform.
    fn render_offscreen_rgba8(
        &mut self,
        out_width: u32,
        out_height: u32,
        direct_canvas_mode: bool,
    ) -> Result<Vec<u8>, EngineError> {
        let w = out_width.max(1);
        let h = out_height.max(1);

        let mut encoder = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("render_to_rgba8_display_p3"),
            });

        if !self.pending_dabs.is_empty() {
            let dabs = core::mem::take(&mut self.pending_dabs);
            self.medium
                .apply_dabs(&self.device, &self.queue, &mut encoder, &dabs);
        }

        self.compositor.composite_dirty(
            &self.device,
            &self.queue,
            &mut encoder,
            &mut self.medium,
            self.render_mode,
        );

        let target_tex = self.device.create_texture(&wgpu::TextureDescriptor {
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

        let (cw, ch) = self.medium.tiles().canvas_dims();
        self.viewport_renderer.render_to_view(
            &self.queue,
            &mut encoder,
            &target_view,
            w,
            h,
            cw,
            ch,
            self.viewport,
            self.config.scale_factor,
            direct_canvas_mode,
            true,
        );

        let unpadded_bpr = w * 4;
        let align = wgpu::COPY_BYTES_PER_ROW_ALIGNMENT;
        let padded_bpr = unpadded_bpr.div_ceil(align) * align;
        let buf_size = (padded_bpr as u64) * (h as u64);

        let staging = self.device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("offscreen_export_readback"),
            size: buf_size,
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

        self.queue.submit(Some(encoder.finish()));

        let (tx, rx) = std::sync::mpsc::channel();
        staging
            .slice(..)
            .map_async(wgpu::MapMode::Read, move |res| {
                let _ = tx.send(res);
            });
        let _ = self.device.poll(wgpu::PollType::wait_indefinitely());

        match rx.recv() {
            Ok(Ok(())) => {}
            Ok(Err(e)) => return Err(EngineError::Readback(format!("map_async failed: {e}"))),
            Err(e) => {
                return Err(EngineError::Readback(format!(
                    "readback channel error: {e}"
                )))
            }
        }

        let mapped = staging
            .slice(..)
            .get_mapped_range()
            .map_err(|e| EngineError::Readback(format!("get_mapped_range failed: {e}")))?;

        let mut out = vec![0u8; (w as usize) * (h as usize) * 4];
        for row in 0..h as usize {
            let src_start = row * padded_bpr as usize;
            let dst_start = row * unpadded_bpr as usize;
            out[dst_start..dst_start + unpadded_bpr as usize]
                .copy_from_slice(&mapped[src_start..src_start + unpadded_bpr as usize]);
        }
        drop(mapped);
        staging.unmap();

        Ok(out)
    }

    pub fn telemetry(&self) -> EngineTelemetry {
        self.telemetry
    }

    fn refresh_telemetry(&mut self, sim_hz: f32) {
        let (cw, ch) = self.medium.tiles().canvas_dims();
        let res = self.medium.reservoir_state();
        self.telemetry = EngineTelemetry {
            fps: self.ema_fps,
            gpu_frame_ms: self.ema_frame_ms,
            sim_hz,
            active_tiles: self.medium.active_tile_count(),
            total_tiles: self.medium.total_tile_count(),
            vram_bytes: self.medium.estimated_vram_bytes() + self.compositor.vram_bytes(),
            wet_state: self.medium.wet_state(),
            canvas_width: cw,
            canvas_height: ch,
            brush_water_remaining: res.water_remaining,
            brush_pigment_remaining: res.pigment_remaining,
            layer_count: 1,
            active_layer_index: 0,
            can_undo: false,
            can_redo: false,
            undo_steps: 0,
            redo_steps: 0,
            undo_ram_bytes: 0,
            active_recipe_p3: PigmentCatalog::default().get(self.brush.pigment).preview_p3,
        };
    }

    // ---- Frozen v1 Studio Public API (implemented by v1-media-gpu & v1-doc-history) ----

    pub fn set_pigment_recipe(&mut self, recipe: PigmentRecipe) {
        self.brush.recipe = recipe;
        self.brush.pigment = PigmentId::from_u32(recipe.dominant_slot() as u32);
        self.brush.water = recipe.water.clamp(0.0, 1.0);
        self.brush.load = recipe.load.clamp(0.0, 1.0);
    }

    pub fn active_recipe(&self) -> PigmentRecipe {
        self.brush.recipe
    }

    pub fn set_custom_pigment(
        &mut self,
        _slot: usize,
        color_p3: ColorP3,
        opacity: CustomOpacityLevel,
        _name: &str,
    ) -> Result<PigmentGpuData, EngineError> {
        let (k, s) = engine_core::upsample_p3_to_pigment_ks(color_p3, opacity);
        let entry = engine_core::CustomPigmentEntry {
            slot: 14,
            name: "Personalizado".to_string(),
            k,
            s,
            opacity,
            preview_p3: color_p3,
        };
        Ok(entry.to_gpu_data())
    }

    pub fn rinse_brush(&mut self) {
        self.brush.load = 0.0;
        self.brush.water = 0.78;
        self.brush.recipe = PigmentRecipe {
            slots: [0.0; engine_core::MAX_PIGMENT_SLOTS],
            water: 0.78,
            load: 0.0,
        };
    }

    pub fn set_drying_speed(&mut self, _speed: f32) {}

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

    pub fn set_studio_theme(&mut self, _theme: StudioTheme) {}

    pub fn set_support(&mut self, _kind: SupportKind, _warmth: f32) {}

    pub fn support_kind(&self) -> SupportKind {
        SupportKind::ColdPressCotton
    }

    pub fn support_warmth(&self) -> f32 {
        0.35
    }

    pub fn layer_count(&self) -> usize {
        1
    }

    pub fn active_layer_index(&self) -> usize {
        0
    }

    pub fn layer_info(&self, idx: usize) -> Option<LayerInfo> {
        if idx == 0 {
            Some(LayerInfo {
                id: 1,
                name: "Capa 1".to_string(),
                visible: true,
                opacity: 1.0,
                locked: false,
                wet_state: self.medium.wet_state(),
                has_graphite: false,
                has_paint: self.medium.active_tile_count() > 0,
            })
        } else {
            None
        }
    }

    pub fn add_layer(&mut self, _name: &str) -> usize {
        0
    }

    pub fn duplicate_layer(&mut self, _idx: usize) -> Option<usize> {
        None
    }

    pub fn delete_layer(&mut self, _idx: usize) -> bool {
        false
    }

    pub fn select_layer(&mut self, idx: usize) -> bool {
        idx == 0
    }

    pub fn move_layer(&mut self, _from: usize, _to: usize) -> bool {
        false
    }

    pub fn set_layer_visibility(&mut self, _idx: usize, _visible: bool) {}

    pub fn set_layer_opacity(&mut self, _idx: usize, _opacity: f32) {}

    pub fn set_layer_locked(&mut self, _idx: usize, _locked: bool) {}

    pub fn rename_layer(&mut self, _idx: usize, _name: &str) {}

    pub fn merge_layer_down(&mut self, _idx: usize) -> bool {
        false
    }

    pub fn stroke_mixing_tray(
        &mut self,
        _x: f32,
        _y: f32,
        _prev_x: f32,
        _prev_y: f32,
        _pressure: f32,
        _is_start: bool,
    ) {
    }

    pub fn sample_mixing_tray(&mut self, _x: f32, _y: f32) -> PigmentRecipe {
        self.brush.recipe
    }

    pub fn clear_mixing_tray(&mut self) {}

    pub fn render_mixing_tray_rgba8(&mut self) -> Result<Vec<u8>, EngineError> {
        Ok(vec![246u8; 512 * 512 * 4])
    }

    pub fn sample_canvas_physical(&mut self, _x: f32, _y: f32) -> SampledRecipeResult {
        SampledRecipeResult {
            recipe: self.brush.recipe,
            preview_p3: PigmentCatalog::default().get(self.brush.pigment).preview_p3,
            exact_wet_sample: false,
            used_custom_fallback: false,
            perceptual_delta: 0.0,
            fallback_ks: None,
        }
    }

    pub fn undo(&mut self) -> bool {
        false
    }

    pub fn redo(&mut self) -> bool {
        false
    }

    pub fn can_undo(&self) -> bool {
        false
    }

    pub fn can_redo(&self) -> bool {
        false
    }

    pub fn save_avpp(&mut self, path: &Path) -> Result<(), EngineError> {
        let _ = path;
        Err(EngineError::Io("save_avpp stub".to_string()))
    }

    pub fn load_avpp(&mut self, path: &Path) -> Result<(), EngineError> {
        let _ = path;
        Err(EngineError::Io("load_avpp stub".to_string()))
    }

    pub fn export_image(&mut self, path: &Path, format: ExportFormat) -> Result<(), EngineError> {
        let _ = (path, format);
        Err(EngineError::Io("export_image stub".to_string()))
    }

    pub fn new_document(&mut self, preset: CanvasSizePreset, _support: SupportKind, _warmth: f32) {
        self.set_canvas_preset(preset);
        self.clear_canvas();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn viewport_transform_roundtrip_alignment() {
        let view = Vec2::new(1440.0, 900.0);
        let canvas = Vec2::new(2048.0, 2048.0);
        let vt = ViewportTransform::default();
        let center = vt.screen_to_canvas(view * 0.5, view, canvas);
        assert!((center.x - 1024.0).abs() < 1e-3);
        assert!((center.y - 1024.0).abs() < 1e-3);

        let vt_flip = ViewportTransform {
            pan_x: 100.0,
            pan_y: -50.0,
            zoom: 2.0,
            rotation_rad: core::f32::consts::FRAC_PI_2,
            flip_x: true,
        };
        let c2 = vt_flip.screen_to_canvas(view * 0.5, view, canvas);
        assert!((c2.x - (1024.0 - 100.0)).abs() < 1e-3);
        assert!((c2.y - (1024.0 + 50.0)).abs() < 1e-3);
    }

    #[test]
    fn headless_studio_viewport_renders_desk_and_paper() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
        let rgba = engine
            .render_offscreen_rgba8(320, 200, false)
            .expect("viewport render");
        // Top-left corner (0, 0) should be warm neutral studio desk (dark gray ~60..85 sRGB).
        let corner = &rgba[0..4];
        assert!(corner[0] > 35 && corner[0] < 105, "corner desk={corner:?}");
        // Center pixel (160, 100) should be warm cotton paper (> 220 sRGB).
        let center_idx = (100 * 320 + 160) * 4;
        let center = &rgba[center_idx..center_idx + 4];
        assert!(
            center[0] > 215 && center[1] > 215 && center[2] > 205,
            "center paper={center:?}"
        );
    }

    #[test]
    fn preset_switch_2k_4k_and_clear_work_cleanly() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
        assert_eq!(engine.telemetry().canvas_width, 2048);
        assert_eq!(engine.telemetry().total_tiles, 1024);

        engine.set_canvas_preset(CanvasSizePreset::Canvas4K);
        assert_eq!(engine.telemetry().canvas_width, 4096);
        assert_eq!(engine.telemetry().total_tiles, 4096);
        assert!(engine.telemetry().vram_bytes > 100 * 1024 * 1024);

        engine.wet_entire_support(0.6);
        assert_eq!(engine.telemetry().wet_state, LayerWetState::WetActive);
        assert_eq!(engine.telemetry().active_tiles, 4096);
        // Active wet fraction is 100% > 65% in 4K -> adaptive 30 Hz physics clock!
        assert!((engine.telemetry().sim_hz - 30.0).abs() < 0.1);

        engine.clear_canvas();
        assert_eq!(engine.telemetry().active_tiles, 0);
        assert_eq!(engine.telemetry().wet_state, LayerWetState::Dry);
    }

    #[test]
    fn drying_pause_and_sponge_lifting_work_physically() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");

        // Paint Ultramarine stroke and pause drying -> stays WetPaused while fluid evolves.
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
                    engine_stroke::StrokePhase::Down
                } else if i == 12 {
                    engine_stroke::StrokePhase::Up
                } else {
                    engine_stroke::StrokePhase::Move
                },
                pointer_kind: engine_stroke::PointerKind::Pen,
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

        // Lift center with AbsorbentSponge (stylus eraser) -> measurably lighter!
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
                    engine_stroke::StrokePhase::Down
                } else if i == 10 {
                    engine_stroke::StrokePhase::Up
                } else {
                    engine_stroke::StrokePhase::Move
                },
                pointer_kind: engine_stroke::PointerKind::Eraser,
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
}
