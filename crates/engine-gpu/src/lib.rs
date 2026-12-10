//! wgpu v31 engine runtime, multi-layer independent wet layers (ADR-0003),
//! 16-slot watercolor & insoluble graphite/eraser, 512x512 GPU ceramic mixing tray,
//! true 3-level spectral Display P3 compositor, CoW LZ4 undo/redo, physical sampling,
//! `.avpp` persistence, and 60–120 fps viewport presenter.

mod compositor;
pub mod document;
pub mod history;
pub mod snapshot;
mod viewport;

use core::ffi::c_void;
use std::collections::{BTreeMap, HashMap};
use std::path::Path;
use std::sync::Arc;
use std::time::Instant;

use engine_core::{
    kubelka_compose_layers, linear_p3_encode_transfer, nnls_match_pigments, recipe_preview_p3,
    saunderson_apply, saunderson_k2_for_water, BrushConfig, BrushDynamics, CanvasSizePreset,
    ColorP3, CustomOpacityLevel, CustomPigmentEntry, EngineTelemetry, ExportFormat, LayerBlendMode,
    LayerInfo, LayerWetState, MixingTrayToolMode, PigmentCatalog, PigmentGpuData, PigmentId,
    PigmentRecipe, PigmentSetKind, ProceduralColdPressSupport, SampledRecipeResult, Spectral8,
    SpectralPair, StudioTheme, SupportDescriptor, SupportKind, ToolKind, ViewportSafeInsets,
    MAX_PIGMENT_SLOTS, SUPPORT_TEXTURE_SIZE,
};
use engine_media::{
    create_pigment_table_buffer, snap_logical_point_into_nearest_well, tile_grid_dims,
    write_pigment_table_buffer, CeramicMixingTray, DryingMode, MediumModule, SupportGpuResources,
    TileChannelKind, WatercolorMedium, WatercolorPipelines, WatercolorSimParams, MIXING_TRAY_SIZE,
    MIXING_TRAY_WELL_CENTERS, MIXING_TRAY_WELL_COUNT,
};
use engine_stroke::{
    FootprintDab, PressureCurvePreset, PressureSpline, StabilizationMode, StrokePhase,
    StrokePipeline, StrokePipelineConfig, StrokeSample,
};
use glam::Vec2;
use half::f16;
use thiserror::Error;

use crate::compositor::SpectralCompositor;
use crate::history::UndoHistory;
use crate::snapshot::{
    AvppArchiveData, CompressedTilePayload, DocumentManifest, LayerTileArchive, MixingTraySnapshot,
    SnapshotChannel, StructuralStateSnapshot, TileChannelKey, UndoDelta,
};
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

/// Camera transform for smooth 60–120 fps pan, zoom, free rotation, horizontal flip,
/// and optional safe margins for floating studio chrome.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct ViewportTransform {
    pub pan_x: f32,
    pub pan_y: f32,
    pub zoom: f32,
    pub rotation_rad: f32,
    pub flip_x: bool,
    pub safe_insets: ViewportSafeInsets,
}

impl Default for ViewportTransform {
    fn default() -> Self {
        Self {
            pan_x: 0.0,
            pan_y: 0.0,
            zoom: 1.0,
            rotation_rad: 0.0,
            flip_x: false,
            safe_insets: ViewportSafeInsets::default(),
        }
    }
}

impl ViewportTransform {
    /// Exact screen-to-canvas inverse transform matching `viewport.wgsl` and macOS `CanvasNSView`.
    pub fn screen_to_canvas(self, screen_px: Vec2, view_size: Vec2, canvas_size: Vec2) -> Vec2 {
        let insets = self.safe_insets.sanitized();
        let safe_w = (view_size.x - insets.left - insets.right).max(64.0);
        let safe_h = (view_size.y - insets.top - insets.bottom).max(64.0);
        let safe_center = Vec2::new(insets.left + safe_w * 0.5, insets.top + safe_h * 0.5);
        let fit_scale =
            0.90 * (safe_w / canvas_size.x.max(1.0)).min(safe_h / canvas_size.y.max(1.0));
        let eff_scale = (fit_scale * self.zoom.max(0.05)).max(1e-4);
        let mut d = (screen_px - safe_center) / eff_scale;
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

struct LayerState {
    id: u64,
    name: String,
    visible: bool,
    opacity: f32,
    locked: bool,
    blend_mode: LayerBlendMode,
    medium: WatercolorMedium,
}

impl LayerState {
    fn info(&self) -> LayerInfo {
        LayerInfo {
            id: self.id,
            name: self.name.clone(),
            visible: self.visible,
            opacity: self.opacity,
            locked: self.locked,
            blend_mode: self.blend_mode,
            wet_state: self.medium.wet_state(),
            has_graphite: self.medium.tiles().has_any_graphite(),
            has_paint: self.medium.tiles().has_any_paint(),
        }
    }
}

struct ActiveStrokeUndo {
    layer_id: u64,
    label: String,
    captured_tiles: std::collections::HashSet<u32>,
    before_tiles: BTreeMap<TileChannelKey, CompressedTilePayload>,
}

const ALL_TILE_CHANNELS: [TileChannelKind; 12] = [
    TileChannelKind::DryRt,
    TileChannelKind::SettledBank(0),
    TileChannelKind::SettledBank(1),
    TileChannelKind::SettledBank(2),
    TileChannelKind::SettledBank(3),
    TileChannelKind::Graphite,
    TileChannelKind::FluidHalf,
    TileChannelKind::FluidFull,
    TileChannelKind::WetBank(0),
    TileChannelKind::WetBank(1),
    TileChannelKind::WetBank(2),
    TileChannelKind::WetBank(3),
];

fn to_snapshot_channel(ch: TileChannelKind) -> SnapshotChannel {
    match ch {
        TileChannelKind::DryRt => SnapshotChannel::DryRt,
        TileChannelKind::SettledBank(b) => SnapshotChannel::SettledBank(b),
        TileChannelKind::Graphite => SnapshotChannel::Graphite,
        TileChannelKind::FluidHalf => SnapshotChannel::FluidHalf,
        TileChannelKind::FluidFull => SnapshotChannel::FluidFull,
        TileChannelKind::WetBank(b) => SnapshotChannel::WetBank(b),
    }
}

fn from_snapshot_channel(ch: SnapshotChannel) -> TileChannelKind {
    match ch {
        SnapshotChannel::DryRt => TileChannelKind::DryRt,
        SnapshotChannel::SettledBank(b) => TileChannelKind::SettledBank(b),
        SnapshotChannel::Graphite => TileChannelKind::Graphite,
        SnapshotChannel::FluidHalf => TileChannelKind::FluidHalf,
        SnapshotChannel::FluidFull => TileChannelKind::FluidFull,
        SnapshotChannel::WetBank(b) => TileChannelKind::WetBank(b),
    }
}

/// Main GPU watercolor & mixed-media studio engine (wgpu v31 sparse storage pools,
/// 16-slot WGSL hybrid solver, insoluble graphite/eraser, independent wet layers with
/// 3-level spectral Display P3 cache, 512x512 ceramic mixing tray, CoW LZ4 undo/redo,
/// physical sampling, `.avpp` I/O, and 60–120 fps viewport).
pub struct WatercolorEngine {
    config: EngineConfig,
    brush: BrushConfig,
    viewport: ViewportTransform,
    render_mode: RenderMode,
    studio_theme: StudioTheme,
    stroke_pipeline: StrokePipeline,
    pending_dabs: Vec<FootprintDab>,
    gravity: Vec2,
    drying_paused: bool,
    drying_speed: f32,
    support_kind: SupportKind,
    support_warmth: f32,
    pigment_set: PigmentSetKind,
    catalog: PigmentCatalog,
    custom_pigments: [Option<CustomPigmentEntry>; 2],
    telemetry: EngineTelemetry,

    // wgpu v31 runtime & shared resources
    _instance: wgpu::Instance,
    device: wgpu::Device,
    queue: wgpu::Queue,
    surface_ctx: Option<SurfaceContext>,
    support_gpu: Arc<SupportGpuResources>,
    pigment_uniform_buffer: Arc<wgpu::Buffer>,
    pipelines: Arc<WatercolorPipelines>,

    // Multi-layer stack (bottom = 0 .. top = len-1), single active simulation invariant (ADR-0003)
    layers: Vec<LayerState>,
    active_layer_index: usize,
    next_layer_id: u64,

    // Live 512x512 GPU ceramic mixing tray & CoW LZ4 Undo/Redo
    mixing_tray: CeramicMixingTray,
    pending_tray_undo: Option<StructuralStateSnapshot>,
    undo_history: UndoHistory,
    active_stroke_undo: Option<ActiveStrokeUndo>,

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
        let support_kind = SupportKind::ColdPressCotton;
        let support_warmth = support_kind.default_warmth();
        let support_desc =
            SupportDescriptor::for_kind(support_kind, px_per_mm, support_warmth, config.paper_seed);
        let support_map = ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, support_desc);
        let support_gpu = Arc::new(SupportGpuResources::upload(&device, &queue, &support_map));

        let catalog = PigmentCatalog::v1_full();
        let gpu_slots = catalog.to_gpu_slot_table();
        let pigment_uniform_buffer = create_pigment_table_buffer(&device, &queue, &gpu_slots);
        let pipelines = Arc::new(WatercolorPipelines::new(&device, &queue));

        let sim_params = WatercolorSimParams {
            paper_px_per_mm: px_per_mm,
            paper_seed: config.paper_seed as u32,
            ..WatercolorSimParams::default()
        };

        let brush = BrushConfig::default();
        let mut layer0_medium = WatercolorMedium::new_shared(
            &device,
            &queue,
            cw,
            ch,
            Arc::clone(&support_gpu),
            Arc::clone(&pigment_uniform_buffer),
            Arc::clone(&pipelines),
            sim_params,
        );
        layer0_medium.set_active_recipe(Some(brush.recipe));
        layer0_medium.set_active_dynamics(brush.dynamics);

        let mixing_tray = CeramicMixingTray::new(&device, Arc::clone(&pigment_uniform_buffer));
        let mut compositor = SpectralCompositor::new(&device, cw, ch);

        let surface_format = surface_ctx
            .as_ref()
            .map(|c| c.config.format)
            .unwrap_or(wgpu::TextureFormat::Bgra8UnormSrgb);
        let mut viewport_renderer = ViewportRenderer::new(&device, surface_format);
        viewport_renderer.bind_composite(&device, compositor.composite_view());

        {
            let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("initial_paper_composite"),
            });
            compositor.composite_dirty(
                &device,
                &queue,
                &mut enc,
                &mut layer0_medium,
                1,
                1.0,
                RenderMode::StudioPaper,
            );
            queue.submit(Some(enc.finish()));
        }

        let (tx, ty) = tile_grid_dims(cw, ch);
        let vram_bytes = layer0_medium.estimated_vram_bytes()
            + support_gpu.vram_bytes
            + compositor.vram_bytes()
            + mixing_tray.vram_bytes();
        log::info!(
            "Initialized WatercolorEngine v1 ({}x{}, adapter={:?}, vram={:.1} MiB, rgba16f_px_bytes={})",
            cw,
            ch,
            adapter.get_info().name,
            vram_bytes as f64 / (1024.0 * 1024.0),
            4 * core::mem::size_of::<f16>(),
        );

        let layers = vec![LayerState {
            id: 1,
            name: "Capa 1".to_string(),
            visible: true,
            opacity: 1.0,
            locked: false,
            blend_mode: LayerBlendMode::Normal,
            medium: layer0_medium,
        }];

        let active_recipe_p3 = recipe_preview_p3(
            &brush.recipe,
            &catalog,
            &[],
            &support_gpu.descriptor.paper_reflectance,
        );

        Ok(Self {
            config,
            brush,
            viewport: ViewportTransform::default(),
            render_mode: RenderMode::StudioPaper,
            studio_theme: StudioTheme::LightStone,
            stroke_pipeline: StrokePipeline::new(StrokePipelineConfig::default()),
            pending_dabs: Vec::new(),
            gravity: Vec2::ZERO,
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
            _instance: instance,
            device,
            queue,
            surface_ctx,
            support_gpu,
            pigment_uniform_buffer,
            pipelines,
            layers,
            active_layer_index: 0,
            next_layer_id: 2,
            mixing_tray,
            pending_tray_undo: None,
            undo_history: UndoHistory::default(),
            active_stroke_undo: None,
            compositor,
            viewport_renderer,
            sim_accumulator: 0.0,
            ema_fps: 120.0,
            ema_frame_ms: 0.0,
        })
    }

    #[inline]
    fn active_layer(&self) -> &LayerState {
        &self.layers[self.active_layer_index]
    }

    #[inline]
    fn active_layer_mut(&mut self) -> &mut LayerState {
        &mut self.layers[self.active_layer_index]
    }

    fn custom_gpu_slots(&self) -> [PigmentGpuData; 2] {
        [
            self.custom_pigments[0]
                .as_ref()
                .map(CustomPigmentEntry::to_gpu_data)
                .unwrap_or_default(),
            self.custom_pigments[1]
                .as_ref()
                .map(CustomPigmentEntry::to_gpu_data)
                .unwrap_or_default(),
        ]
    }

    fn upload_pigment_table(&self) {
        let custom = self.custom_gpu_slots();
        let table = self.catalog.to_gpu_slot_table_with_custom(&custom);
        write_pigment_table_buffer(&self.queue, &self.pigment_uniform_buffer, &table);
    }

    fn current_sim_params(&self) -> WatercolorSimParams {
        WatercolorSimParams {
            drying_rate: self.drying_speed,
            gravity: [self.gravity.x, self.gravity.y],
            paper_px_per_mm: self.config.canvas_preset.px_per_mm(),
            paper_seed: self.config.paper_seed as u32,
            ..WatercolorSimParams::default()
        }
    }

    fn create_fresh_layer(&self, id: u64, name: String) -> LayerState {
        let (cw, ch) = self.config.canvas_preset.dimensions();
        let mut medium = WatercolorMedium::new_shared(
            &self.device,
            &self.queue,
            cw,
            ch,
            Arc::clone(&self.support_gpu),
            Arc::clone(&self.pigment_uniform_buffer),
            Arc::clone(&self.pipelines),
            self.current_sim_params(),
        );
        medium.set_active_recipe(Some(self.brush.recipe));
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
        }
    }

    fn sync_active_layer_controls(&mut self) {
        let gravity = self.gravity;
        let drying_mode = if self.drying_paused {
            DryingMode::Paused
        } else {
            DryingMode::Normal
        };
        let speed = self.drying_speed;
        let recipe = self.brush.recipe;
        let dynamics = self.brush.dynamics;
        for (i, layer) in self.layers.iter_mut().enumerate() {
            layer
                .medium
                .set_paused_inactive(i != self.active_layer_index);
            layer.medium.set_drying_speed(speed);
        }
        let active = self.active_layer_mut();
        active.medium.set_gravity(gravity.x, gravity.y);
        active.medium.set_drying_mode(drying_mode);
        active.medium.set_active_recipe(Some(recipe));
        active.medium.set_active_dynamics(dynamics);
    }

    fn rebuild_level_caches(&mut self) {
        let idx = self.active_layer_index;
        let below: Vec<(&WatercolorMedium, f32)> = self.layers[..idx]
            .iter()
            .filter(|l| l.visible && l.opacity > 0.001)
            .map(|l| (&l.medium, l.opacity))
            .collect();
        let above: Vec<(&WatercolorMedium, f32)> = self.layers[idx + 1..]
            .iter()
            .filter(|l| l.visible && l.opacity > 0.001)
            .map(|l| (&l.medium, l.opacity))
            .collect();
        self.compositor
            .rebuild_level_caches(&self.device, &self.queue, &below, &above);
    }

    fn composite_active_dirty_now(&mut self) {
        let active_id = self.active_layer().id;
        let active_opacity = if self.active_layer().visible {
            self.active_layer().opacity
        } else {
            0.0
        };
        let render_mode = self.render_mode;
        let mut enc = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("composite_active_dirty_now"),
            });
        self.compositor.composite_dirty(
            &self.device,
            &self.queue,
            &mut enc,
            &mut self.layers[self.active_layer_index].medium,
            active_id,
            active_opacity,
            render_mode,
        );
        self.queue.submit(Some(enc.finish()));
    }

    fn rebuild_caches_and_recomposite(&mut self) {
        self.rebuild_level_caches();
        self.active_layer_mut().medium.mark_all_tiles_dirty();
        self.composite_active_dirty_now();
    }

    fn capture_structural_snapshot(&self, include_tray: bool) -> StructuralStateSnapshot {
        StructuralStateSnapshot {
            support_kind: self.support_kind,
            support_warmth: self.support_warmth,
            active_layer_index: self.active_layer_index,
            layers: self.layers.iter().map(LayerState::info).collect(),
            tray: if include_tray {
                Some(MixingTraySnapshot {
                    width: MIXING_TRAY_SIZE,
                    height: MIXING_TRAY_SIZE,
                    pigment_set: self.pigment_set,
                    active_recipe: self.brush.recipe,
                    tray_lz4: self
                        .mixing_tray
                        .capture_lz4_snapshot(&self.device, &self.queue),
                })
            } else {
                None
            },
        }
    }

    fn capture_layer_tiles_compressed(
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
        let captured = layer
            .medium
            .tiles()
            .capture_tiles_bytes(&self.device, &self.queue, &reqs);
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

    fn capture_all_layer_tiles_compressed(
        &self,
        layer_idx: usize,
    ) -> BTreeMap<TileChannelKey, CompressedTilePayload> {
        let layer = &self.layers[layer_idx];
        let captured = layer
            .medium
            .tiles()
            .capture_layer_tile_bytes(&self.device, &self.queue);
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

    fn expand_tiles_with_halo(&self, tiles: &[u32]) -> Vec<u32> {
        let (gw, gh) = self.active_layer().medium.tiles().grid_dims();
        if gw == 0 || gh == 0 || tiles.is_empty() {
            return Vec::new();
        }
        let max_tx = gw - 1;
        let max_ty = gh - 1;
        let mut halo = std::collections::HashSet::with_capacity(tiles.len().saturating_mul(2));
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

    fn capture_before_tiles_for_active_stroke(&mut self, tile_indices: &[u32]) {
        let Some(active_undo) = self.active_stroke_undo.as_ref() else {
            return;
        };
        let target_layer_id = active_undo.layer_id;
        let Some(layer_idx) = self.layers.iter().position(|l| l.id == target_layer_id) else {
            return;
        };
        let mut new_tiles: Vec<u32> = Vec::new();
        for &ti in tile_indices {
            if !active_undo.captured_tiles.contains(&ti) {
                new_tiles.push(ti);
            }
        }
        if new_tiles.is_empty() {
            return;
        }
        new_tiles.sort_unstable();
        new_tiles.dedup();

        let captured = self.capture_layer_tiles_compressed(layer_idx, &new_tiles);
        if let Some(active_undo) = self.active_stroke_undo.as_mut() {
            for ti in new_tiles {
                active_undo.captured_tiles.insert(ti);
            }
            for (k, v) in captured {
                active_undo.before_tiles.entry(k).or_insert(v);
            }
        }
    }

    fn flush_pending_dabs_on_active(&mut self) {
        if self.pending_dabs.is_empty() {
            return;
        }
        let dabs = core::mem::take(&mut self.pending_dabs);
        let touched = self.active_layer().medium.predict_touched_tiles(&dabs);
        self.capture_before_tiles_for_active_stroke(&touched);

        let mut enc = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("flush_pending_dabs"),
            });
        self.layers[self.active_layer_index].medium.apply_dabs(
            &self.device,
            &self.queue,
            &mut enc,
            &dabs,
        );
        self.queue.submit(Some(enc.finish()));
    }

    fn finalize_active_stroke_undo(&mut self) {
        let Some(active_undo) = self.active_stroke_undo.take() else {
            return;
        };
        if active_undo.captured_tiles.is_empty() {
            return;
        }
        let Some(layer_idx) = self
            .layers
            .iter()
            .position(|l| l.id == active_undo.layer_id)
        else {
            return;
        };
        let mut tiles: Vec<u32> = active_undo.captured_tiles.into_iter().collect();
        tiles.sort_unstable();
        let after_tiles = self.capture_layer_tiles_compressed(layer_idx, &tiles);

        // Trim unchanged empty-to-empty pairs to keep CoW LZ4 memory super lean!
        let mut trimmed_before = BTreeMap::new();
        let mut trimmed_after = BTreeMap::new();
        for (key, b_val) in active_undo.before_tiles {
            let a_val = after_tiles
                .get(&key)
                .cloned()
                .unwrap_or_else(CompressedTilePayload::empty);
            if b_val != a_val {
                trimmed_before.insert(key, b_val);
                trimmed_after.insert(key, a_val);
            }
        }
        if !trimmed_before.is_empty() {
            self.undo_history.push(UndoDelta {
                label: active_undo.label,
                before_tiles: trimmed_before,
                after_tiles: trimmed_after,
                before_meta: None,
                after_meta: None,
            });
        }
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
        self.reset_document_internal(
            preset,
            self.support_kind,
            self.support_warmth,
            self.config.paper_seed,
        );
    }

    fn reset_document_internal(
        &mut self,
        preset: CanvasSizePreset,
        support: SupportKind,
        warmth: f32,
        seed: u64,
    ) {
        self.config.canvas_preset = preset;
        self.config.paper_seed = seed;
        self.support_kind = support;
        self.support_warmth = warmth.clamp(0.0, 1.0);

        let (cw, ch) = preset.dimensions();
        let px_per_mm = preset.px_per_mm();
        let support_desc =
            SupportDescriptor::for_kind(self.support_kind, px_per_mm, self.support_warmth, seed);
        let support_map = ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, support_desc);
        self.support_gpu = Arc::new(SupportGpuResources::upload(
            &self.device,
            &self.queue,
            &support_map,
        ));

        self.pending_dabs.clear();
        self.stroke_pipeline.reset();
        self.active_stroke_undo = None;
        self.pending_tray_undo = None;
        self.undo_history.clear();
        self.sim_accumulator = 0.0;

        self.layers.clear();
        self.next_layer_id = 2;
        self.active_layer_index = 0;
        let layer0 = self.create_fresh_layer(1, "Capa 1".to_string());
        self.layers.push(layer0);
        self.sync_active_layer_controls();

        self.compositor.resize_canvas(&self.device, cw, ch);
        self.viewport_renderer
            .bind_composite(&self.device, self.compositor.composite_view());

        self.rebuild_caches_and_recomposite();
        self.refresh_telemetry(60.0);
    }

    pub fn set_viewport(&mut self, mut viewport: ViewportTransform) {
        // Preserve engine-tracked safe insets when caller only updates pan/zoom/rotation/flip.
        if viewport.safe_insets == ViewportSafeInsets::default() {
            viewport.safe_insets = self.viewport.safe_insets;
        }
        self.viewport = viewport;
    }

    pub fn set_viewport_safe_insets(&mut self, insets: ViewportSafeInsets) {
        self.viewport.safe_insets = insets.sanitized();
    }

    pub fn set_brush_dynamics(&mut self, dynamics: BrushDynamics) {
        let sanitized = dynamics.sanitized();
        self.brush.dynamics = sanitized;
        self.layers[self.active_layer_index]
            .medium
            .set_active_dynamics(sanitized);
    }

    pub fn brush_dynamics(&self) -> BrushDynamics {
        self.brush.dynamics
    }

    pub fn deposit_pigment_on_mixing_tray(
        &mut self,
        slot: u32,
        x: f32,
        y: f32,
        water: f32,
        load: f32,
    ) {
        let picked = self.mixing_tray.deposit_pigment_dollop(
            &self.device,
            &self.queue,
            slot,
            x,
            y,
            water,
            load,
        );
        self.set_pigment_recipe(picked);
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

    pub fn viewport(&self) -> ViewportTransform {
        self.viewport
    }

    pub fn set_tool(&mut self, tool: ToolKind) {
        self.brush.tool = tool;
    }

    pub fn set_pigment(&mut self, pigment: PigmentId) {
        self.brush.pigment = pigment;
        let recipe = PigmentRecipe::single(pigment, self.brush.water, self.brush.load);
        self.brush.recipe = recipe;
        self.layers[self.active_layer_index]
            .medium
            .set_active_recipe(Some(recipe));
        self.refresh_telemetry(self.telemetry.sim_hz.max(30.0));
    }

    pub fn set_brush_size(&mut self, size_px: f32) {
        self.brush.size_px = size_px.clamp(2.0, 320.0);
    }

    pub fn set_brush_water(&mut self, water: f32) {
        let w = water.clamp(0.0, 1.0);
        self.brush.water = w;
        self.brush.recipe.water = w;
        let recipe = self.brush.recipe;
        self.layers[self.active_layer_index]
            .medium
            .set_active_recipe(Some(recipe));
    }

    pub fn set_brush_load(&mut self, load: f32) {
        let l = load.clamp(0.0, 1.0);
        self.brush.load = l;
        self.brush.recipe.load = l;
        let recipe = self.brush.recipe;
        self.layers[self.active_layer_index]
            .medium
            .set_active_recipe(Some(recipe));
    }

    pub fn set_stabilization(&mut self, mode: StabilizationMode) {
        self.stroke_pipeline.set_stabilization(mode);
    }

    pub fn set_pressure_preset(&mut self, preset: PressureCurvePreset) {
        self.stroke_pipeline.set_pressure_preset(preset);
    }

    pub fn set_gravity(&mut self, tilt_x: f32, tilt_y: f32) {
        let g = Vec2::new(tilt_x, tilt_y).clamp(Vec2::splat(-1.0), Vec2::splat(1.0));
        self.gravity = g;
        self.layers[self.active_layer_index]
            .medium
            .set_gravity(g.x, g.y);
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

    pub fn set_render_mode(&mut self, mode: RenderMode) {
        if self.render_mode != mode {
            self.render_mode = mode;
            self.active_layer_mut().medium.mark_all_tiles_dirty();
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
                    self.stroke_pipeline.process_samples(
                        &[*sample],
                        &self.brush,
                        &mut self.pending_dabs,
                    );
                    self.active_stroke_undo = None;
                    continue;
                }
                StrokePhase::Down => {
                    if self.active_stroke_undo.is_some() {
                        self.flush_pending_dabs_on_active();
                        self.finalize_active_stroke_undo();
                    }
                    let label = if self.brush.tool.is_dry_media() {
                        format!("Trazo {}", self.brush.tool.profile().name)
                    } else {
                        format!("Pincelada {}", self.brush.tool.profile().name)
                    };
                    self.active_stroke_undo = Some(ActiveStrokeUndo {
                        layer_id: self.active_layer().id,
                        label,
                        captured_tiles: std::collections::HashSet::new(),
                        before_tiles: BTreeMap::new(),
                    });
                    self.stroke_pipeline.process_samples(
                        &[*sample],
                        &self.brush,
                        &mut self.pending_dabs,
                    );
                }
                StrokePhase::Move => {
                    if self.active_stroke_undo.is_none() {
                        self.active_stroke_undo = Some(ActiveStrokeUndo {
                            layer_id: self.active_layer().id,
                            label: "Trazo".to_string(),
                            captured_tiles: std::collections::HashSet::new(),
                            before_tiles: BTreeMap::new(),
                        });
                    }
                    self.stroke_pipeline.process_samples(
                        &[*sample],
                        &self.brush,
                        &mut self.pending_dabs,
                    );
                }
                StrokePhase::Up => {
                    self.stroke_pipeline.process_samples(
                        &[*sample],
                        &self.brush,
                        &mut self.pending_dabs,
                    );
                    self.flush_pending_dabs_on_active();
                    self.finalize_active_stroke_undo();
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
        let before_tiles = self.capture_all_layer_tiles_compressed(self.active_layer_index);

        let mut enc = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("wet_entire_support"),
            });
        self.layers[self.active_layer_index]
            .medium
            .wet_entire_support(&self.device, &self.queue, &mut enc, amount);
        self.queue.submit(Some(enc.finish()));
        self.composite_active_dirty_now();

        let after_tiles = self.capture_all_layer_tiles_compressed(self.active_layer_index);
        let mut diff_before = BTreeMap::new();
        let mut diff_after = BTreeMap::new();
        for (k, a_val) in after_tiles {
            let b_val = before_tiles
                .get(&k)
                .cloned()
                .unwrap_or_else(CompressedTilePayload::empty);
            if b_val != a_val {
                diff_before.insert(k, b_val);
                diff_after.insert(k, a_val);
            }
        }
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
        let wet_tiles: Vec<u32> = self.active_layer().medium.tiles().active_tiles().to_vec();
        if wet_tiles.is_empty() {
            self.layers[self.active_layer_index]
                .medium
                .dry_instantly(&self.device, &self.queue);
            self.refresh_telemetry(60.0);
            return;
        }

        let before_tiles = self.capture_layer_tiles_compressed(self.active_layer_index, &wet_tiles);

        self.layers[self.active_layer_index]
            .medium
            .dry_instantly(&self.device, &self.queue);
        self.sim_accumulator = 0.0;
        self.composite_active_dirty_now();

        let after_tiles = self.capture_layer_tiles_compressed(self.active_layer_index, &wet_tiles);
        let mut diff_before = BTreeMap::new();
        let mut diff_after = BTreeMap::new();
        for (k, b_val) in before_tiles {
            let a_val = after_tiles
                .get(&k)
                .cloned()
                .unwrap_or_else(CompressedTilePayload::empty);
            if b_val != a_val {
                diff_before.insert(k, b_val);
                diff_after.insert(k, a_val);
            }
        }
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
        self.active_stroke_undo = None;
        self.pending_tray_undo = None;
        self.sim_accumulator = 0.0;

        let before_tiles = self.capture_all_layer_tiles_compressed(self.active_layer_index);
        self.layers[self.active_layer_index]
            .medium
            .clear_with_device(&self.device, &self.queue);
        self.compositor.invalidate_bind_group();
        self.composite_active_dirty_now();

        if !before_tiles.is_empty() {
            let after_tiles: BTreeMap<TileChannelKey, CompressedTilePayload> = before_tiles
                .keys()
                .map(|&k| (k, CompressedTilePayload::empty()))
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

    fn target_sim_hz(&self) -> f32 {
        if self.config.canvas_preset == CanvasSizePreset::Canvas4K
            && self.active_layer().medium.active_tile_fraction() > 0.65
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

        // 1. Poll async tile-stats & reservoir readback on the SINGLE active layer (ADR-0003).
        self.layers[self.active_layer_index]
            .medium
            .poll_async_readback(&self.device, &self.queue);

        // If a stroke is active in-flight, capture pre-stroke tiles before mutating GPU pools!
        if self.active_stroke_undo.is_some() {
            if !self.pending_dabs.is_empty() {
                let touched = self
                    .active_layer()
                    .medium
                    .predict_touched_tiles(&self.pending_dabs);
                let halo = self.expand_tiles_with_halo(&touched);
                self.capture_before_tiles_for_active_stroke(&halo);
            }
            let active_count = self.active_layer().medium.active_tile_count();
            if active_count > 0 && active_count <= 64 {
                let active_list = self.active_layer().medium.tiles().active_tiles().to_vec();
                self.capture_before_tiles_for_active_stroke(&active_list);
            }
        }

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
            self.layers[self.active_layer_index].medium.apply_dabs(
                &self.device,
                &self.queue,
                &mut encoder,
                &dabs,
            );
        }

        // 3. Single Active Simulation Invariant (ADR-0003): ONLY active layer advances physics!
        let mut stepped = false;
        if self.active_layer().medium.active_tile_count() > 0 {
            self.sim_accumulator = (self.sim_accumulator + dt_clamped).min(step_dt * 3.0);
            let mut substeps = 0u32;
            while self.sim_accumulator >= step_dt && substeps < 3 {
                self.layers[self.active_layer_index].medium.step_simulation(
                    &self.device,
                    &self.queue,
                    &mut encoder,
                    step_dt,
                );
                self.sim_accumulator -= step_dt;
                substeps += 1;
                stepped = true;
            }
        } else {
            self.sim_accumulator = 0.0;
        }

        let readback_slot = if stepped {
            self.layers[self.active_layer_index]
                .medium
                .encode_stats_readback_if_due(&mut encoder, false)
        } else {
            None
        };

        // 4. Incrementally composite ONLY dirty tiles via 3-level spectral cache!
        let active_id = self.active_layer().id;
        let active_opacity = if self.active_layer().visible {
            self.active_layer().opacity
        } else {
            0.0
        };
        self.compositor.composite_dirty(
            &self.device,
            &self.queue,
            &mut encoder,
            &mut self.layers[self.active_layer_index].medium,
            active_id,
            active_opacity,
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
                let (cw, ch) = self.layers[self.active_layer_index]
                    .medium
                    .tiles()
                    .canvas_dims();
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
                    self.studio_theme,
                    false,
                    false,
                );
            }
        }

        self.queue.submit(Some(encoder.finish()));

        if let Some(slot_idx) = readback_slot {
            self.layers[self.active_layer_index]
                .medium
                .arm_stats_readback(slot_idx);
        }
        if let Some(frame) = acquired_frame {
            self.queue.present(frame);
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

    pub fn step_simulation_headless(&mut self, steps: u32, dt_sec: f32) {
        let step_dt = if dt_sec.is_finite() {
            dt_sec.clamp(0.002, 0.05)
        } else {
            1.0 / 60.0
        };

        self.flush_pending_dabs_on_active();

        let mut remaining = steps;
        while remaining > 0 && self.active_layer().medium.active_tile_count() > 0 {
            let batch = remaining.min(8);
            let mut enc = self
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("headless_sim_batch"),
                });
            for _ in 0..batch {
                self.layers[self.active_layer_index].medium.step_simulation(
                    &self.device,
                    &self.queue,
                    &mut enc,
                    step_dt,
                );
            }
            self.queue.submit(Some(enc.finish()));
            self.layers[self.active_layer_index]
                .medium
                .sync_tile_stats_blocking(&self.device, &self.queue);
            remaining -= batch;
        }

        self.composite_active_dirty_now();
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

    /// Render the full studio viewport (desk surround, safe-inset framing, scale-invariant shadows,
    /// and trilinear mipmapped cotton sheet) offscreen into Display P3 RGBA8 bytes.
    pub fn render_viewport_rgba8_display_p3(
        &mut self,
        out_width: u32,
        out_height: u32,
    ) -> Result<Vec<u8>, EngineError> {
        self.render_offscreen_rgba8(out_width, out_height, false)
    }

    /// Number of mipmap levels currently allocated on the GPU composite texture (`<= 6`).
    pub fn composite_mip_count(&self) -> u32 {
        self.compositor.composite_mip_count()
    }

    fn render_offscreen_rgba8(
        &mut self,
        out_width: u32,
        out_height: u32,
        direct_canvas_mode: bool,
    ) -> Result<Vec<u8>, EngineError> {
        let w = out_width.max(1);
        let h = out_height.max(1);

        self.flush_pending_dabs_on_active();

        let mut encoder = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("render_to_rgba8_display_p3"),
            });

        let active_id = self.active_layer().id;
        let active_opacity = if self.active_layer().visible {
            self.active_layer().opacity
        } else {
            0.0
        };
        self.compositor.composite_dirty(
            &self.device,
            &self.queue,
            &mut encoder,
            &mut self.layers[self.active_layer_index].medium,
            active_id,
            active_opacity,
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

        let (cw, ch) = self.active_layer().medium.tiles().canvas_dims();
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
            self.studio_theme,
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
        let active = self.active_layer();
        let (cw, ch) = active.medium.tiles().canvas_dims();
        let res = active.medium.reservoir_state();
        let layers_vram: u64 = self
            .layers
            .iter()
            .map(|l| l.medium.estimated_vram_bytes())
            .sum();
        let vram_bytes = layers_vram
            + self.support_gpu.vram_bytes
            + self.compositor.vram_bytes()
            + self.mixing_tray.vram_bytes();
        let custom = self.custom_gpu_slots();
        let active_recipe_p3 = recipe_preview_p3(
            &self.brush.recipe,
            &self.catalog,
            &custom,
            &self.support_gpu.descriptor.paper_reflectance,
        );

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
            active_layer_index: self.active_layer_index as u32,
            can_undo: self.undo_history.can_undo(),
            can_redo: self.undo_history.can_redo(),
            undo_steps: self.undo_history.undo_len() as u32,
            redo_steps: self.undo_history.redo_len() as u32,
            undo_ram_bytes: self.undo_history.total_bytes(),
            active_recipe_p3,
        };
    }

    // ---- Complete v1 Studio Public API ----

    pub fn set_pigment_recipe(&mut self, recipe: PigmentRecipe) {
        self.brush.recipe = recipe;
        let dom = recipe.dominant_slot();
        if dom < 14 {
            self.brush.pigment = PigmentId::from_u32(dom as u32);
        }
        self.brush.water = recipe.water.clamp(0.0, 1.0);
        self.brush.load = recipe.load.clamp(0.0, 1.0);
        self.layers[self.active_layer_index]
            .medium
            .set_active_recipe(Some(recipe));
        self.refresh_telemetry(self.telemetry.sim_hz.max(30.0));
    }

    pub fn active_recipe(&self) -> PigmentRecipe {
        self.brush.recipe
    }

    pub fn set_custom_pigment(
        &mut self,
        slot: usize,
        color_p3: ColorP3,
        opacity: CustomOpacityLevel,
        name: &str,
    ) -> Result<PigmentGpuData, EngineError> {
        let target_slot = if slot >= 15 { 15 } else { 14 };
        let (k, s) = engine_core::upsample_p3_to_pigment_ks(color_p3, opacity);
        let clean_name = if name.trim().is_empty() {
            if target_slot == 14 {
                "Personalizado 1".to_string()
            } else {
                "Personalizado 2".to_string()
            }
        } else {
            name.trim().to_string()
        };
        let entry = CustomPigmentEntry {
            slot: target_slot as u32,
            name: clean_name,
            k,
            s,
            opacity,
            preview_p3: color_p3,
        };
        let gpu_data = entry.to_gpu_data();
        self.custom_pigments[target_slot - 14] = Some(entry);
        self.upload_pigment_table();

        // Automatically load the newly created custom pigment into the active brush recipe!
        let recipe =
            PigmentRecipe::single_slot(target_slot, self.brush.water, self.brush.load.max(0.65));
        self.set_pigment_recipe(recipe);
        self.active_layer_mut().medium.mark_all_tiles_dirty();
        Ok(gpu_data)
    }

    pub fn rinse_brush(&mut self) {
        self.brush.load = 0.0;
        self.brush.water = 0.78;
        self.brush.recipe = PigmentRecipe {
            slots: [0.0; MAX_PIGMENT_SLOTS],
            water: 0.78,
            load: 0.0,
        };
        let q = &self.queue;
        let active = &mut self.layers[self.active_layer_index];
        active.medium.set_active_recipe(Some(self.brush.recipe));
        active.medium.reset_reservoir_for_rinse(q);
        self.refresh_telemetry(self.telemetry.sim_hz.max(30.0));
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

    pub fn set_studio_theme(&mut self, theme: StudioTheme) {
        self.studio_theme = theme;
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
        let before_meta = self.capture_structural_snapshot(false);
        self.apply_support_internal(kind, w);
        let after_meta = self.capture_structural_snapshot(false);
        self.undo_history.push(UndoDelta {
            label: "Cambiar soporte".to_string(),
            before_tiles: BTreeMap::new(),
            after_tiles: BTreeMap::new(),
            before_meta: Some(before_meta),
            after_meta: Some(after_meta),
        });
        self.refresh_telemetry(self.telemetry.sim_hz.max(30.0));
    }

    fn apply_support_internal(&mut self, kind: SupportKind, warmth: f32) {
        let w = warmth.clamp(0.0, 1.0);
        let px_per_mm = self.config.canvas_preset.px_per_mm();
        let desc = SupportDescriptor::for_kind(kind, px_per_mm, w, self.config.paper_seed);

        if kind == self.support_kind {
            // Fast live warmth slider update: rewrites uniform buffer in <0.01ms without regenerating 1024² maps!
            self.support_warmth = w;
            self.support_gpu
                .write_descriptor_uniform(&self.queue, &desc);
            if let Some(mut_gpu) = Arc::get_mut(&mut self.support_gpu) {
                mut_gpu.descriptor = desc;
            } else {
                // Shared Arc across layers: upload lightweight descriptor mirror cleanly when multi-layer.
                let support_map = ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, desc);
                self.support_gpu = Arc::new(SupportGpuResources::upload(
                    &self.device,
                    &self.queue,
                    &support_map,
                ));
                for layer in &mut self.layers {
                    layer.medium.set_support_gpu(Arc::clone(&self.support_gpu));
                }
            }
        } else {
            self.support_kind = kind;
            self.support_warmth = w;
            let support_map = ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, desc);
            self.support_gpu = Arc::new(SupportGpuResources::upload(
                &self.device,
                &self.queue,
                &support_map,
            ));
            for layer in &mut self.layers {
                layer.medium.set_support_gpu(Arc::clone(&self.support_gpu));
            }
        }
        self.compositor.invalidate_bind_group();
        self.active_layer_mut().medium.mark_all_tiles_dirty();
        self.composite_active_dirty_now();
    }

    pub fn support_kind(&self) -> SupportKind {
        self.support_kind
    }

    pub fn support_warmth(&self) -> f32 {
        self.support_warmth
    }

    pub fn layer_count(&self) -> usize {
        self.layers.len()
    }

    pub fn active_layer_index(&self) -> usize {
        self.active_layer_index
    }

    pub fn layer_info(&self, idx: usize) -> Option<LayerInfo> {
        self.layers.get(idx).map(LayerState::info)
    }

    pub fn add_layer(&mut self, name: &str) -> usize {
        self.flush_pending_dabs_on_active();
        let before_meta = self.capture_structural_snapshot(false);

        let id = self.next_layer_id;
        self.next_layer_id += 1;
        let clean_name = if name.trim().is_empty() {
            format!("Capa {}", self.layers.len() + 1)
        } else {
            name.trim().to_string()
        };
        let insert_idx = (self.active_layer_index + 1).min(self.layers.len());
        let new_layer = self.create_fresh_layer(id, clean_name);
        self.layers.insert(insert_idx, new_layer);
        self.active_layer_index = insert_idx;
        self.sync_active_layer_controls();
        self.rebuild_caches_and_recomposite();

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
        if idx >= self.layers.len() {
            return None;
        }
        self.flush_pending_dabs_on_active();
        let before_meta = self.capture_structural_snapshot(false);

        let id = self.next_layer_id;
        self.next_layer_id += 1;
        let src_info = self.layers[idx].info();
        let mut dup = self.create_fresh_layer(id, format!("{} copia", src_info.name));
        dup.visible = src_info.visible;
        dup.opacity = src_info.opacity;
        dup.blend_mode = src_info.blend_mode;
        dup.locked = false;

        {
            let mut enc = self
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("duplicate_layer_gpu_clone"),
                });
            self.layers[idx].medium.tiles().clone_gpu_tiles_into(
                &self.device,
                &self.queue,
                &mut enc,
                dup.medium.tiles_mut(),
            );
            self.queue.submit(Some(enc.finish()));
            dup.medium.refresh_wet_state();
        }

        let insert_idx = idx + 1;
        self.layers.insert(insert_idx, dup);
        self.active_layer_index = insert_idx;
        self.sync_active_layer_controls();
        self.rebuild_caches_and_recomposite();

        let after_tiles = self.capture_all_layer_tiles_compressed(insert_idx);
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
        let before_meta = self.capture_structural_snapshot(false);
        let before_tiles = self.capture_all_layer_tiles_compressed(idx);

        self.layers.remove(idx);
        if self.active_layer_index >= self.layers.len() {
            self.active_layer_index = self.layers.len() - 1;
        } else if idx < self.active_layer_index {
            self.active_layer_index -= 1;
        }
        self.sync_active_layer_controls();
        self.rebuild_caches_and_recomposite();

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
        if idx == self.active_layer_index {
            return true;
        }
        self.flush_pending_dabs_on_active();
        self.finalize_active_stroke_undo();
        self.active_layer_index = idx;
        self.sync_active_layer_controls();
        self.rebuild_caches_and_recomposite();
        self.refresh_telemetry(self.target_sim_hz());
        true
    }

    pub fn move_layer(&mut self, from: usize, to: usize) -> bool {
        if from >= self.layers.len() || to >= self.layers.len() || from == to {
            return false;
        }
        self.flush_pending_dabs_on_active();
        let before_meta = self.capture_structural_snapshot(false);
        let active_id = self.active_layer().id;

        let layer = self.layers.remove(from);
        self.layers.insert(to, layer);
        self.active_layer_index = self
            .layers
            .iter()
            .position(|l| l.id == active_id)
            .unwrap_or(0);
        self.sync_active_layer_controls();
        self.rebuild_caches_and_recomposite();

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
        let Some(layer) = self.layers.get_mut(idx) else {
            return;
        };
        if layer.visible == visible {
            return;
        }
        layer.visible = visible;
        if idx == self.active_layer_index {
            self.active_layer_mut().medium.mark_all_tiles_dirty();
            self.composite_active_dirty_now();
        } else {
            self.rebuild_caches_and_recomposite();
        }
    }

    pub fn set_layer_opacity(&mut self, idx: usize, opacity: f32) {
        let op = if opacity.is_finite() {
            opacity.clamp(0.0, 1.0)
        } else {
            1.0
        };
        let Some(layer) = self.layers.get_mut(idx) else {
            return;
        };
        if (layer.opacity - op).abs() < 1e-4 {
            return;
        }
        layer.opacity = op;
        if idx == self.active_layer_index {
            self.active_layer_mut().medium.mark_all_tiles_dirty();
            self.composite_active_dirty_now();
        } else {
            self.rebuild_caches_and_recomposite();
        }
    }

    pub fn set_layer_locked(&mut self, idx: usize, locked: bool) {
        if let Some(layer) = self.layers.get_mut(idx) {
            layer.locked = locked;
        }
    }

    pub fn set_layer_blend_mode(&mut self, idx: usize, blend_mode: LayerBlendMode) -> bool {
        let Some(layer) = self.layers.get_mut(idx) else {
            return false;
        };
        if layer.blend_mode == blend_mode {
            return true;
        }
        layer.blend_mode = blend_mode;
        if idx == self.active_layer_index {
            self.active_layer_mut().medium.mark_all_tiles_dirty();
            self.composite_active_dirty_now();
        } else {
            self.rebuild_caches_and_recomposite();
        }
        true
    }

    pub fn rename_layer(&mut self, idx: usize, name: &str) {
        if let Some(layer) = self.layers.get_mut(idx) {
            let trimmed = name.trim();
            if !trimmed.is_empty() {
                layer.name = trimmed.to_string();
            }
        }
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
        let mut before_tiles = self.capture_all_layer_tiles_compressed(idx - 1);
        before_tiles.extend(self.capture_all_layer_tiles_compressed(idx));

        // ADR-0003: Run dry_instantly + full settled->dry_RT consolidation on BOTH layers before merging!
        self.layers[idx]
            .medium
            .consolidate_settled_into_dry_rt(&self.device, &self.queue);
        self.layers[idx - 1]
            .medium
            .consolidate_settled_into_dry_rt(&self.device, &self.queue);

        let top_opacity = if self.layers[idx].visible {
            self.layers[idx].opacity
        } else {
            0.0
        };
        if top_opacity > 0.001 {
            let (left, right) = self.layers.split_at_mut(idx);
            let bottom = &mut left[idx - 1].medium;
            let top = &right[0].medium;
            self.compositor.merge_layer_down_gpu(
                &self.device,
                &self.queue,
                bottom,
                top,
                top_opacity,
            );
        }

        self.layers.remove(idx);
        self.active_layer_index = idx - 1;
        self.sync_active_layer_controls();
        self.rebuild_caches_and_recomposite();

        let after_tiles = self.capture_all_layer_tiles_compressed(self.active_layer_index);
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
        let picked = self.mixing_tray.stroke_with_mode(
            &self.device,
            &self.queue,
            x,
            y,
            prev_x,
            prev_y,
            pressure,
            is_start,
            mode,
            &self.brush.recipe,
        );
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

    /// Render a real-media GPU stroke preview strip (`width * height * 4` Display P3 RGBA8 bytes)
    /// for any of the 18 studio instruments on the active cotton paper support without mutating document state.
    /// - Watercolor & Gouache instruments tint naturally with `self.brush.recipe` when pigmented,
    ///   falling back to curated studio defaults when clean/unpigmented.
    /// - Retina requests (`width > 256`) render natively at `448x96` internally for zero upscaling softness!
    pub fn render_brush_preview_rgba8(
        &self,
        tool: ToolKind,
        width: u32,
        height: u32,
    ) -> Result<Vec<u8>, EngineError> {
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

        let sim_params = WatercolorSimParams {
            drying_rate: 1.0,
            gravity: [0.0, 0.0],
            paper_px_per_mm: self.support_gpu.descriptor.px_per_mm,
            paper_seed: self.config.paper_seed as u32,
            ..WatercolorSimParams::default()
        };

        let mut medium = WatercolorMedium::new_shared(
            &self.device,
            &self.queue,
            preview_w,
            preview_h,
            Arc::clone(&self.support_gpu),
            Arc::clone(&self.pigment_uniform_buffer),
            Arc::clone(&self.pipelines),
            sim_params,
        );

        let mut stroke_pipe = StrokePipeline::new(StrokePipelineConfig {
            stabilization: StabilizationMode::DirectOneEuro,
            pressure_preset: PressureCurvePreset::Balanced,
            dab_spacing_ratio: 0.16,
        });

        let apply_and_step = |med: &mut WatercolorMedium,
                              pipe: &mut StrokePipeline,
                              brush: &BrushConfig,
                              samples: &[StrokeSample],
                              sim_steps: u32| {
            pipe.reset();
            let mut dabs = Vec::with_capacity(samples.len() * 3);
            pipe.process_samples(samples, brush, &mut dabs);
            med.set_active_recipe(Some(brush.recipe));
            med.set_active_dynamics(brush.dynamics);
            let mut enc = self
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("brush_preview_stroke_and_sim"),
                });
            if !dabs.is_empty() {
                med.apply_dabs(&self.device, &self.queue, &mut enc, &dabs);
            }
            for _ in 0..sim_steps {
                med.step_simulation(&self.device, &self.queue, &mut enc, 1.0 / 60.0);
            }
            self.queue.submit(Some(enc.finish()));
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
                    pointer_kind: engine_stroke::PointerKind::Pen,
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
                    pointer_kind: engine_stroke::PointerKind::Pen,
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
                apply_and_step(&mut medium, &mut stroke_pipe, &b, &s, 10);
            }
            ToolKind::WatercolorMop => {
                let b = make_brush(tool, PigmentId::CobaltBlue, 36.0, 0.86, 0.70, true);
                let s = build_s_curve(
                    24.0, 232.0, 32.0, 10.0, 34, 0.30, 0.94, 0.24, 1.28, 1.18, None, 0.014, 0.014,
                    &mut t,
                );
                apply_and_step(&mut medium, &mut stroke_pipe, &b, &s, 12);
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
                apply_and_step(&mut medium, &mut stroke_pipe, &b, &s, 8);
            }
            ToolKind::WatercolorLiner => {
                let b = make_brush(tool, PigmentId::BurntSienna, 12.0, 0.56, 0.92, true);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 15.0, 44, 0.18, 0.95, 0.14, 1.44, 1.38, None, 0.010, 0.010,
                    &mut t,
                );
                apply_and_step(&mut medium, &mut stroke_pipe, &b, &s, 8);
            }
            ToolKind::WatercolorFilbert => {
                let b = make_brush(tool, PigmentId::AlizarinCrimson, 28.0, 0.70, 0.82, true);
                let s = build_s_curve(
                    24.0, 232.0, 32.0, 12.5, 36, 0.26, 0.95, 0.20, 1.24, 1.05, None, 0.012, 0.012,
                    &mut t,
                );
                apply_and_step(&mut medium, &mut stroke_pipe, &b, &s, 10);
            }
            ToolKind::WatercolorFan => {
                let b = make_brush(tool, PigmentId::ViridianGreen, 44.0, 0.44, 0.88, true);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 10.5, 38, 0.46, 0.96, 0.42, 1.30, 1.25, None, 0.012, 0.012,
                    &mut t,
                );
                apply_and_step(&mut medium, &mut stroke_pipe, &b, &s, 6);
            }
            ToolKind::WatercolorDryBristle => {
                let b = make_brush(tool, PigmentId::BurntUmber, 34.0, 0.12, 0.92, true);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 10.5, 38, 0.42, 0.92, 0.34, 0.92, 0.78, None, 0.010, 0.010,
                    &mut t,
                );
                apply_and_step(&mut medium, &mut stroke_pipe, &b, &s, 4);
            }
            ToolKind::WatercolorSplatter => {
                let b = make_brush(tool, PigmentId::PyrrolRed, 42.0, 0.84, 0.88, true);
                let s = build_s_curve(
                    34.0, 222.0, 32.0, 9.0, 24, 0.42, 0.95, 0.38, 1.35, 1.25, None, 0.014, 0.014,
                    &mut t,
                );
                apply_and_step(&mut medium, &mut stroke_pipe, &b, &s, 10);
            }
            ToolKind::WaterBrush => {
                // Iconic contrast setup: semi-wet Ultramarine wash -> luminous WaterBrush bloom!
                let wash_b = make_brush(
                    ToolKind::WatercolorMop,
                    PigmentId::UltramarineBlue,
                    38.0,
                    0.70,
                    0.88,
                    false,
                );
                let wash_s = build_band(20.0, 236.0, 32.0, 32.0, 26, 0.88, 1.30, None, &mut t);
                apply_and_step(&mut medium, &mut stroke_pipe, &wash_b, &wash_s, 28);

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
                apply_and_step(&mut medium, &mut stroke_pipe, &wb, &ws, 24);
            }
            ToolKind::AbsorbentSponge => {
                // Iconic contrast setup: rich Ultramarine wash -> porous sea-sponge lift!
                let wash_b = make_brush(
                    ToolKind::WatercolorMop,
                    PigmentId::UltramarineBlue,
                    40.0,
                    0.76,
                    0.86,
                    false,
                );
                let wash_s = build_band(20.0, 236.0, 32.0, 32.0, 28, 0.88, 1.30, None, &mut t);
                apply_and_step(&mut medium, &mut stroke_pipe, &wash_b, &wash_s, 8);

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
                apply_and_step(&mut medium, &mut stroke_pipe, &sb, &ss, 4);
            }
            ToolKind::GouacheOpaque => {
                // Pick contrasting dried underwash so active-tinted gouache always reads clearly!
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
                apply_and_step(&mut medium, &mut stroke_pipe, &under_b, &under_s, 8);
                medium.dry_instantly(&self.device, &self.queue);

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
                apply_and_step(&mut medium, &mut stroke_pipe, &gb, &gs, 6);
            }
            ToolKind::SumiCalligraphy => {
                // Expressive Eastern ink: plush dark slow start -> fast flying-white ("feibai") split across right half!
                let b = make_brush(tool, PigmentId::PaynesGrey, 28.0, 0.58, 0.98, false);
                let s = build_s_curve(
                    24.0, 234.0, 32.0, 13.0, 34, 0.28, 0.98, 0.48, 1.36, 1.02, None, 0.036, 0.0018,
                    &mut t,
                );
                apply_and_step(&mut medium, &mut stroke_pipe, &b, &s, 6);
            }
            ToolKind::DipPenInk => {
                let b = make_brush(tool, PigmentId::PaynesGrey, 7.5, 0.34, 0.98, false);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 15.0, 48, 0.24, 0.92, 0.20, 1.46, 1.42, None, 0.010, 0.010,
                    &mut t,
                );
                apply_and_step(&mut medium, &mut stroke_pipe, &b, &s, 4);
            }
            ToolKind::Graphite2H => {
                let b = make_brush(tool, PigmentId::PaynesGrey, 9.0, 0.0, 0.52, false);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 14.0, 44, 0.28, 0.88, 0.22, 1.42, 1.32, None, 0.010, 0.010,
                    &mut t,
                );
                apply_and_step(&mut medium, &mut stroke_pipe, &b, &s, 0);
            }
            ToolKind::Graphite2B => {
                let b = make_brush(tool, PigmentId::PaynesGrey, 14.0, 0.0, 0.74, false);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 13.5, 42, 0.26, 0.92, 0.22, 1.32, 0.72, None, 0.010, 0.010,
                    &mut t,
                );
                apply_and_step(&mut medium, &mut stroke_pipe, &b, &s, 0);
            }
            ToolKind::Graphite6B => {
                let b = make_brush(tool, PigmentId::PaynesGrey, 22.0, 0.0, 0.92, false);
                let s1 = build_s_curve(
                    22.0, 234.0, 32.0, 12.0, 42, 0.30, 0.98, 0.24, 1.18, 0.38, None, 0.010, 0.010,
                    &mut t,
                );
                apply_and_step(&mut medium, &mut stroke_pipe, &b, &s1, 0);
                // Second burnished core pass for authentic satin 6B lead sheen
                let s2 = build_s_curve(
                    44.0, 198.0, 32.0, 10.5, 30, 0.50, 0.98, 0.40, 1.15, 0.55, None, 0.010, 0.010,
                    &mut t,
                );
                apply_and_step(&mut medium, &mut stroke_pipe, &b, &s2, 0);
            }
            ToolKind::WillowCharcoal => {
                let b = make_brush(tool, PigmentId::PaynesGrey, 26.0, 0.0, 0.98, false);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 11.5, 42, 0.36, 0.96, 0.28, 0.68, 0.44, None, 0.010, 0.010,
                    &mut t,
                );
                apply_and_step(&mut medium, &mut stroke_pipe, &b, &s, 0);
            }
            ToolKind::KneadedEraser => {
                // Broad tilted 6B graphite shading band -> tactile kneaded eraser lifts soft cotton diagonal!
                let g6 = make_brush(
                    ToolKind::Graphite6B,
                    PigmentId::PaynesGrey,
                    36.0,
                    0.0,
                    0.92,
                    false,
                );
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
                    apply_and_step(&mut medium, &mut stroke_pipe, &g6, &gs, 0);
                }
                let eb = make_brush(
                    ToolKind::KneadedEraser,
                    PigmentId::PaynesGrey,
                    28.0,
                    0.0,
                    0.0,
                    false,
                );
                for _ in 0..2 {
                    let es = build_band(54.0, 202.0, 46.0, 18.0, 24, 0.78, 1.30, None, &mut t);
                    apply_and_step(&mut medium, &mut stroke_pipe, &eb, &es, 0);
                }
            }
        }

        let linear_p3 = self.compositor.render_standalone_medium_linear_p3(
            &self.device,
            &self.queue,
            &mut medium,
            RenderMode::StudioPaper,
        )?;

        let mut rgba = vec![0u8; (out_w as usize) * (out_h as usize) * 4];
        if out_w == preview_w && out_h == preview_h {
            for (dst, src) in rgba
                .as_chunks_mut::<4>()
                .0
                .iter_mut()
                .zip(linear_p3.as_chunks::<4>().0.iter())
            {
                let enc = linear_p3_encode_transfer(ColorP3 {
                    r: src[0],
                    g: src[1],
                    b: src[2],
                });
                dst[0] = (enc[0].clamp(0.0, 1.0) * 255.0 + 0.5) as u8;
                dst[1] = (enc[1].clamp(0.0, 1.0) * 255.0 + 0.5) as u8;
                dst[2] = (enc[2].clamp(0.0, 1.0) * 255.0 + 0.5) as u8;
                dst[3] = 255;
            }
        } else {
            // Colorimetrically exact bilinear resampling in linear Display P3 space!
            let src_w = preview_w as usize;
            let src_h = preview_h as usize;
            let sx_scale = src_w as f32 / out_w as f32;
            let sy_scale = src_h as f32 / out_h as f32;
            for oy in 0..out_h as usize {
                let fy = ((oy as f32 + 0.5) * sy_scale - 0.5).clamp(0.0, (src_h - 1) as f32);
                let y0 = fy.floor() as usize;
                let y1 = (y0 + 1).min(src_h - 1);
                let wy = fy - y0 as f32;
                for ox in 0..out_w as usize {
                    let fx = ((ox as f32 + 0.5) * sx_scale - 0.5).clamp(0.0, (src_w - 1) as f32);
                    let x0 = fx.floor() as usize;
                    let x1 = (x0 + 1).min(src_w - 1);
                    let wx = fx - x0 as f32;

                    let i00 = (y0 * src_w + x0) * 4;
                    let i10 = (y0 * src_w + x1) * 4;
                    let i01 = (y1 * src_w + x0) * 4;
                    let i11 = (y1 * src_w + x1) * 4;

                    let mut c = [0.0f32; 3];
                    for ch in 0..3 {
                        let top = linear_p3[i00 + ch] * (1.0 - wx) + linear_p3[i10 + ch] * wx;
                        let bot = linear_p3[i01 + ch] * (1.0 - wx) + linear_p3[i11 + ch] * wx;
                        c[ch] = top * (1.0 - wy) + bot * wy;
                    }
                    let enc = linear_p3_encode_transfer(ColorP3 {
                        r: c[0],
                        g: c[1],
                        b: c[2],
                    });
                    let dst_idx = (oy * (out_w as usize) + ox) * 4;
                    rgba[dst_idx] = (enc[0].clamp(0.0, 1.0) * 255.0 + 0.5) as u8;
                    rgba[dst_idx + 1] = (enc[1].clamp(0.0, 1.0) * 255.0 + 0.5) as u8;
                    rgba[dst_idx + 2] = (enc[2].clamp(0.0, 1.0) * 255.0 + 0.5) as u8;
                    rgba[dst_idx + 3] = 255;
                }
            }
        }
        Ok(rgba)
    }

    pub fn sample_mixing_tray(&mut self, x: f32, y: f32) -> PigmentRecipe {
        let sampled = self
            .mixing_tray
            .sample(&self.device, &self.queue, x, y, &self.brush.recipe);
        self.set_pigment_recipe(sampled);
        sampled
    }

    pub fn clear_mixing_tray(&mut self) {
        let before_meta = self.capture_structural_snapshot(true);
        self.mixing_tray.clear(&self.device, &self.queue);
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

    pub fn render_mixing_tray_rgba8(&mut self) -> Result<Vec<u8>, EngineError> {
        self.mixing_tray
            .render_rgba8(&self.device, &self.queue)
            .map_err(EngineError::Readback)
    }

    pub fn sample_canvas_physical(&mut self, x: f32, y: f32) -> SampledRecipeResult {
        self.flush_pending_dabs_on_active();
        let (cw, ch) = self.active_layer().medium.tiles().canvas_dims();
        let px = if x.is_finite() {
            (x.floor() as i32).clamp(0, cw.saturating_sub(1) as i32) as u32
        } else {
            cw / 2
        };
        let py = if y.is_finite() {
            (y.floor() as i32).clamp(0, ch.saturating_sub(1) as i32) as u32
        } else {
            ch / 2
        };

        let paper_refl = self.support_gpu.descriptor.paper_reflectance;
        let custom_slots = self.custom_gpu_slots();

        // 1. Check active layer first for exact wet or liftable settled pigment concentrations!
        let active_read = self.active_layer().medium.tiles().read_pixel_physical(
            &self.device,
            &self.queue,
            px,
            py,
        );
        let mut combined_conc = [0.0f32; MAX_PIGMENT_SLOTS];
        let mut conc_sum = 0.0f32;
        for i in 0..MAX_PIGMENT_SLOTS {
            let v = active_read.wet_conc[i] + active_read.settled_conc[i];
            combined_conc[i] = v;
            conc_sum += v;
        }
        // Only treat as exact wet sample if there is significant wet/settled pigment and no heavy dry layer obscuring it,
        // OR if active wet fluid is present!
        if conc_sum > 0.02 && (!active_read.has_dry_rt || active_read.free_water > 0.01) {
            let mut slots = [0.0f32; MAX_PIGMENT_SLOTS];
            for (dst, &v) in slots.iter_mut().zip(combined_conc.iter()) {
                *dst = v / conc_sum;
            }
            let recipe = PigmentRecipe {
                slots,
                water: (active_read.free_water * 0.85 + active_read.cap_water * 0.45)
                    .clamp(0.35, 0.95),
                load: (conc_sum / 1.1).clamp(0.25, 0.98),
            };
            let preview_p3 = recipe_preview_p3(&recipe, &self.catalog, &custom_slots, &paper_refl);
            self.set_pigment_recipe(recipe);
            return SampledRecipeResult {
                recipe,
                preview_p3,
                exact_wet_sample: true,
                used_custom_fallback: false,
                perceptual_delta: 0.0,
                fallback_ks: None,
            };
        }

        // 2. Otherwise compose 8-band dried reflectance across all visible layers and run CPU NNLS (< 0.2 ms)!
        let mut stack = SpectralPair::CLEAR;
        let mut any_paint = false;
        let gpu_table = self.catalog.to_gpu_slot_table_with_custom(&custom_slots);
        for layer in &self.layers {
            if !layer.visible || layer.opacity <= 0.001 {
                continue;
            }
            let r = layer
                .medium
                .tiles()
                .read_pixel_physical(&self.device, &self.queue, px, py);
            let mut layer_pair = SpectralPair::CLEAR;
            if r.has_dry_rt {
                layer_pair = SpectralPair {
                    r: Spectral8::new(r.dry_r),
                    t: Spectral8::new(r.dry_t),
                };
                any_paint = true;
            }
            let mut k_sum = [0.0f32; 8];
            let mut s_sum = [0.0f32; 8];
            let mut w_tot = 0.0f32;
            for i in 0..MAX_PIGMENT_SLOTS {
                let c = r.wet_conc[i] + r.settled_conc[i];
                if c > 1e-5 {
                    w_tot += c;
                    for b in 0..8 {
                        k_sum[b] += c * gpu_table[i].k[b];
                        s_sum[b] += c * gpu_table[i].s[b];
                    }
                }
            }
            if w_tot > 1e-4 {
                let ws_pair = engine_core::kubelka_munk_layer(
                    &Spectral8::new(k_sum),
                    &Spectral8::new(s_sum),
                    1.0,
                );
                layer_pair = kubelka_compose_layers(&layer_pair, &ws_pair);
                any_paint = true;
            }
            if layer.opacity < 0.999 {
                let a = layer.opacity.clamp(0.0, 1.0);
                for b in 0..8 {
                    layer_pair.r.bands[b] *= a;
                    layer_pair.t.bands[b] = 1.0 - a + a * layer_pair.t.bands[b];
                }
            }
            stack = kubelka_compose_layers(&stack, &layer_pair);
        }

        if !any_paint {
            // Bare paper sampled -> return current brush recipe unchanged without fallback noise.
            let preview_p3 = recipe_preview_p3(
                &self.brush.recipe,
                &self.catalog,
                &custom_slots,
                &paper_refl,
            );
            return SampledRecipeResult {
                recipe: self.brush.recipe,
                preview_p3,
                exact_wet_sample: false,
                used_custom_fallback: false,
                perceptual_delta: 0.0,
                fallback_ks: None,
            };
        }

        let over_paper = kubelka_compose_layers(&SpectralPair::opaque(paper_refl), &stack);
        let dry_refl = saunderson_apply(&over_paper.r, 0.03, saunderson_k2_for_water(0.0));
        let mut matched =
            nnls_match_pigments(&dry_refl, &paper_refl, self.catalog.all_pigments(), 2.0);

        if matched.used_custom_fallback {
            if let Some((fk, fs)) = matched.fallback_ks {
                let entry = CustomPigmentEntry {
                    slot: 15,
                    name: "Muestra".to_string(),
                    k: fk,
                    s: fs,
                    opacity: CustomOpacityLevel::Transparent,
                    preview_p3: matched.preview_p3,
                };
                self.custom_pigments[1] = Some(entry);
                self.upload_pigment_table();
                matched.recipe =
                    PigmentRecipe::single_slot(15, matched.recipe.water, matched.recipe.load);
            }
        }
        self.set_pigment_recipe(matched.recipe);
        matched
    }

    fn apply_undo_state(
        &mut self,
        target_meta: Option<&StructuralStateSnapshot>,
        target_tiles: &BTreeMap<TileChannelKey, CompressedTilePayload>,
    ) {
        self.pending_dabs.clear();
        self.stroke_pipeline.reset();
        self.active_stroke_undo = None;
        self.pending_tray_undo = None;
        self.sim_accumulator = 0.0;

        let mut rebuild_caches = false;
        if let Some(meta) = target_meta {
            if meta.support_kind != self.support_kind
                || (meta.support_warmth - self.support_warmth).abs() > 1e-4
            {
                self.apply_support_internal(meta.support_kind, meta.support_warmth);
            }
            if let Some(tray) = meta.tray.as_ref() {
                let _ = self.mixing_tray.restore_lz4_snapshot(
                    &self.device,
                    &self.queue,
                    &tray.tray_lz4,
                );
                self.pigment_set = tray.pigment_set;
                self.set_pigment_recipe(tray.active_recipe);
            }

            // Reconstruct exact layer list order, metadata, and IDs while preserving GPU layers!
            let mut existing: HashMap<u64, LayerState> =
                self.layers.drain(..).map(|l| (l.id, l)).collect();
            let mut rebuilt = Vec::with_capacity(meta.layers.len().max(1));
            for info in &meta.layers {
                let mut layer = existing
                    .remove(&info.id)
                    .unwrap_or_else(|| self.create_fresh_layer(info.id, info.name.clone()));
                layer.name = info.name.clone();
                layer.visible = info.visible;
                layer.opacity = info.opacity;
                layer.locked = info.locked;
                layer.blend_mode = info.blend_mode;
                rebuilt.push(layer);
            }
            if rebuilt.is_empty() {
                rebuilt.push(self.create_fresh_layer(1, "Capa 1".to_string()));
            }
            self.layers = rebuilt;
            self.active_layer_index = meta.active_layer_index.min(self.layers.len() - 1);
            rebuild_caches = true;
        }

        // Group tile payloads by `layer_id` and batch-restore each affected layer!
        let mut per_layer: BTreeMap<u64, Vec<engine_media::CapturedTileEntry>> = BTreeMap::new();
        for (key, payload) in target_tiles {
            if let Ok(decompressed) = payload.decompress() {
                per_layer.entry(key.layer_id).or_default().push((
                    (key.tile_idx, from_snapshot_channel(key.channel)),
                    decompressed,
                ));
            }
        }
        for (layer_id, entries) in per_layer {
            if let Some(idx) = self.layers.iter().position(|l| l.id == layer_id) {
                let borrowed: Vec<engine_media::RestoreTileEntry<'_>> =
                    entries.iter().map(|(k, v)| (*k, v.as_deref())).collect();
                self.layers[idx].medium.tiles_mut().restore_tiles_bytes(
                    &self.device,
                    &self.queue,
                    &borrowed,
                );
                self.layers[idx].medium.refresh_wet_state();
                if idx != self.active_layer_index {
                    rebuild_caches = true;
                }
            }
        }

        self.sync_active_layer_controls();
        self.compositor.invalidate_bind_group();
        if rebuild_caches {
            self.rebuild_caches_and_recomposite();
        } else {
            self.composite_active_dirty_now();
        }
        self.refresh_telemetry(self.target_sim_hz());
    }

    pub fn undo(&mut self) -> bool {
        self.flush_pending_dabs_on_active();
        self.finalize_active_stroke_undo();
        let Some(delta) = self.undo_history.pop_undo() else {
            return false;
        };
        self.apply_undo_state(delta.before_meta.as_ref(), &delta.before_tiles);
        self.undo_history.push_redo(delta);
        self.refresh_telemetry(self.target_sim_hz());
        true
    }

    pub fn redo(&mut self) -> bool {
        self.flush_pending_dabs_on_active();
        self.finalize_active_stroke_undo();
        let Some(delta) = self.undo_history.pop_redo() else {
            return false;
        };
        self.apply_undo_state(delta.after_meta.as_ref(), &delta.after_tiles);
        self.undo_history.push_undo_without_clearing_redo(delta);
        self.refresh_telemetry(self.target_sim_hz());
        true
    }

    pub fn can_undo(&self) -> bool {
        self.undo_history.can_undo()
    }

    pub fn can_redo(&self) -> bool {
        self.undo_history.can_redo()
    }

    pub fn save_avpp(&mut self, path: &Path) -> Result<(), EngineError> {
        self.flush_pending_dabs_on_active();
        self.finalize_active_stroke_undo();
        self.composite_active_dirty_now();

        let (cw, ch) = self.config.canvas_preset.dimensions();
        let max_dim = cw.max(ch).max(1) as f32;
        let preview_w = ((cw as f32 / max_dim) * 512.0).round().max(64.0) as u32;
        let preview_h = ((ch as f32 / max_dim) * 512.0).round().max(64.0) as u32;
        let preview_rgba8_p3 = self.render_to_rgba8_display_p3(preview_w, preview_h)?;

        let custom_pigments: Vec<CustomPigmentEntry> = self
            .custom_pigments
            .iter()
            .filter_map(Clone::clone)
            .collect();

        let manifest = DocumentManifest {
            schema_version: 1,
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
            active_layer_index: self.active_layer_index,
            layers: self.layers.iter().map(LayerState::info).collect(),
        };

        let mixing_tray = MixingTraySnapshot {
            width: MIXING_TRAY_SIZE,
            height: MIXING_TRAY_SIZE,
            pigment_set: self.pigment_set,
            active_recipe: self.brush.recipe,
            tray_lz4: self
                .mixing_tray
                .capture_lz4_snapshot(&self.device, &self.queue),
        };

        let mut layer_archives = Vec::with_capacity(self.layers.len());
        for layer in &self.layers {
            let raw_tiles = layer
                .medium
                .tiles()
                .capture_layer_tile_bytes(&self.device, &self.queue);
            let mut tiles = BTreeMap::new();
            for ((ti, ch), raw) in raw_tiles {
                tiles.insert(
                    (ti, to_snapshot_channel(ch)),
                    lz4_flex::compress_prepend_size(&raw),
                );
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
        crate::document::save_avpp_atomic(path, &archive)
    }

    pub fn load_avpp(&mut self, path: &Path) -> Result<(), EngineError> {
        let archive = crate::document::load_avpp(path)?;
        let m = &archive.manifest;

        self.reset_document_internal(
            m.canvas_preset,
            m.support_kind,
            m.support_warmth,
            m.support_seed,
        );
        self.pigment_set = m.pigment_set;

        // Restore custom `+` pigments (slots 14..15).
        self.custom_pigments = [None, None];
        for cp in &m.custom_pigments {
            if cp.slot == 14 {
                self.custom_pigments[0] = Some(cp.clone());
            } else if cp.slot == 15 {
                self.custom_pigments[1] = Some(cp.clone());
            }
        }
        self.upload_pigment_table();

        // Restore 512x512 ceramic mixing tray & active recipe.
        self.mixing_tray
            .restore_lz4_snapshot(&self.device, &self.queue, &archive.mixing_tray.tray_lz4)
            .map_err(EngineError::Io)?;
        self.set_pigment_recipe(archive.mixing_tray.active_recipe);

        // Restore full multi-layer stack & sparse LZ4 tile payloads.
        let mut restored_layers = Vec::with_capacity(archive.layer_archives.len().max(1));
        let mut max_id = 0u64;
        for la in &archive.layer_archives {
            max_id = max_id.max(la.info.id);
            let mut layer = self.create_fresh_layer(la.info.id, la.info.name.clone());
            layer.visible = la.info.visible;
            layer.opacity = la.info.opacity.clamp(0.0, 1.0);
            layer.locked = la.info.locked;
            layer.blend_mode = la.info.blend_mode;

            let mut decoded = Vec::with_capacity(la.tiles.len());
            for (&(ti, ch), lz4_bytes) in &la.tiles {
                let raw = lz4_flex::decompress_size_prepended(lz4_bytes)
                    .map_err(|e| EngineError::Io(format!("layer tile lz4 decompress: {e}")))?;
                decoded.push(((ti, from_snapshot_channel(ch)), raw));
            }
            layer
                .medium
                .tiles_mut()
                .restore_layer_tile_bytes(&self.device, &self.queue, &decoded);
            layer.medium.refresh_wet_state();
            restored_layers.push(layer);
        }

        if restored_layers.is_empty() {
            restored_layers.push(self.create_fresh_layer(1, "Capa 1".to_string()));
            max_id = 1;
        }
        self.layers = restored_layers;
        self.next_layer_id = max_id + 1;
        self.active_layer_index = m.active_layer_index.min(self.layers.len() - 1);
        self.sync_active_layer_controls();
        self.undo_history.clear();
        self.rebuild_caches_and_recomposite();
        self.refresh_telemetry(self.target_sim_hz());
        Ok(())
    }

    pub fn export_image(&mut self, path: &Path, format: ExportFormat) -> Result<(), EngineError> {
        self.flush_pending_dabs_on_active();
        self.composite_active_dirty_now();
        let (cw, ch) = self.config.canvas_preset.dimensions();
        let linear_p3 = self
            .compositor
            .readback_linear_p3_f32(&self.device, &self.queue)?;
        crate::document::export_linear_p3_image(path, cw, ch, &linear_p3, format)
    }

    pub fn new_document(&mut self, preset: CanvasSizePreset, support: SupportKind, warmth: f32) {
        self.mixing_tray.clear(&self.device, &self.queue);
        self.custom_pigments = [None, None];
        self.upload_pigment_table();
        self.reset_document_internal(preset, support, warmth, self.config.paper_seed);
    }

    /// Expose active-layer active bank count for verification/diagnostics.
    pub fn active_layer_wet_banks_mask(&self) -> u8 {
        self.active_layer().medium.tiles().active_wet_banks_mask()
    }

    /// Expose active-layer graphite tile count for verification/diagnostics.
    pub fn active_layer_graphite_tiles(&self) -> u32 {
        self.active_layer().medium.tile_stats().graphite_tiles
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
            safe_insets: ViewportSafeInsets::default(),
        };
        let c2 = vt_flip.screen_to_canvas(view * 0.5, view, canvas);
        assert!((c2.x - (1024.0 - 100.0)).abs() < 1e-3);
        assert!((c2.y - (1024.0 + 50.0)).abs() < 1e-3);
    }

    #[test]
    fn headless_studio_viewport_renders_both_themes_and_paper() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");

        // Default LightStone theme: warm stone desk (~185..230 sRGB), lighter cotton paper in center (>220).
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

        // DarkNeutral theme: calm dark desk (~35..105 sRGB).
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
        assert!((engine.telemetry().sim_hz - 30.0).abs() < 0.1);

        engine.clear_canvas();
        assert_eq!(engine.telemetry().active_tiles, 0);
        assert_eq!(engine.telemetry().wet_state, LayerWetState::Dry);
    }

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
