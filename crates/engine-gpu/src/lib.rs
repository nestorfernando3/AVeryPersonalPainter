//! wgpu v31 engine runtime, sparse storage tile pools, 3-level spectral Display P3
//! compositor, and 60–120 fps viewport presenter.

use core::ffi::c_void;

use engine_core::{
    BrushConfig, CanvasSizePreset, EngineTelemetry, LayerWetState, PigmentId, ToolKind,
};
use engine_media::tile_grid_dims;
use engine_stroke::{
    FootprintDab, PressureCurvePreset, StabilizationMode, StrokePipeline, StrokePipelineConfig,
    StrokeSample,
};
use thiserror::Error;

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
}

/// Main GPU watercolor painting engine (Phase 1 frozen API contract; Worker B implements
/// the full wgpu v31 sparse storage pools, WGSL hybrid solver, GPU reservoir, and 3-level compositor).
pub struct WatercolorEngine {
    config: EngineConfig,
    brush: BrushConfig,
    viewport: ViewportTransform,
    render_mode: RenderMode,
    stroke_pipeline: StrokePipeline,
    pending_dabs: Vec<FootprintDab>,
    gravity: [f32; 2],
    drying_paused: bool,
    telemetry: EngineTelemetry,
}

impl WatercolorEngine {
    pub fn new_headless(config: EngineConfig) -> Result<Self, EngineError> {
        Ok(Self::new_stub(config))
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
        Ok(Self::new_stub(config))
    }

    fn new_stub(config: EngineConfig) -> Self {
        let (cw, ch) = config.canvas_preset.dimensions();
        let (tx, ty) = tile_grid_dims(cw, ch);
        Self {
            config,
            brush: BrushConfig::default(),
            viewport: ViewportTransform::default(),
            render_mode: RenderMode::StudioPaper,
            stroke_pipeline: StrokePipeline::new(StrokePipelineConfig::default()),
            pending_dabs: Vec::new(),
            gravity: [0.0, 0.0],
            drying_paused: false,
            telemetry: EngineTelemetry {
                fps: 120.0,
                gpu_frame_ms: 0.0,
                sim_hz: 60.0,
                active_tiles: 0,
                total_tiles: tx * ty,
                vram_bytes: 0,
                wet_state: LayerWetState::Dry,
                canvas_width: cw,
                canvas_height: ch,
                brush_water_remaining: 1.0,
                brush_pigment_remaining: 1.0,
            },
        }
    }

    pub fn resize_surface(&mut self, width: u32, height: u32, scale_factor: f32) {
        self.config.surface_width = width.max(1);
        self.config.surface_height = height.max(1);
        self.config.scale_factor = scale_factor.max(1.0);
    }

    pub fn set_canvas_preset(&mut self, preset: CanvasSizePreset) {
        self.config.canvas_preset = preset;
        let (cw, ch) = preset.dimensions();
        let (tx, ty) = tile_grid_dims(cw, ch);
        self.telemetry.canvas_width = cw;
        self.telemetry.canvas_height = ch;
        self.telemetry.total_tiles = tx * ty;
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
        self.gravity = [tilt_x.clamp(-1.0, 1.0), tilt_y.clamp(-1.0, 1.0)];
    }

    pub fn set_drying_paused(&mut self, paused: bool) {
        self.drying_paused = paused;
    }

    pub fn set_render_mode(&mut self, mode: RenderMode) {
        self.render_mode = mode;
    }

    pub fn push_stroke_samples(&mut self, samples: &[StrokeSample]) {
        self.stroke_pipeline
            .process_samples(samples, &self.brush, &mut self.pending_dabs);
    }

    pub fn wet_entire_support(&mut self, _amount: f32) {
        self.telemetry.wet_state = LayerWetState::WetActive;
    }

    pub fn dry_instantly(&mut self) {
        self.telemetry.wet_state = LayerWetState::Dry;
    }

    pub fn clear_canvas(&mut self) {
        self.pending_dabs.clear();
        self.stroke_pipeline.reset();
        self.telemetry.active_tiles = 0;
        self.telemetry.wet_state = LayerWetState::Dry;
    }

    pub fn tick_and_render(&mut self, _dt_sec: f32) -> Result<(), EngineError> {
        self.pending_dabs.clear();
        Ok(())
    }

    pub fn step_simulation_headless(&mut self, _steps: u32, _dt_sec: f32) {
        self.pending_dabs.clear();
    }

    pub fn render_to_rgba8_display_p3(
        &mut self,
        out_width: u32,
        out_height: u32,
    ) -> Result<Vec<u8>, EngineError> {
        let len = (out_width as usize)
            .saturating_mul(out_height as usize)
            .saturating_mul(4);
        Ok(vec![244u8; len])
    }

    pub fn telemetry(&self) -> EngineTelemetry {
        self.telemetry
    }
}
