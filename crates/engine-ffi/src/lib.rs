//! Narrow C ABI facade generated with `cbindgen` for native shells (`apps/macos`).
//! Keeps zero-copy `StrokeSampleC` (40 bytes aligned) ring-buffer ingestion and
//! coarse-grained engine commands per ADR-0001 and Issue #13.

use core::ffi::c_void;
use core::slice;

use engine_core::{CanvasSizePreset, EngineTelemetry, LayerWetState, PigmentId, ToolKind};
use engine_gpu::{EngineConfig, RenderMode, ViewportTransform, WatercolorEngine};
use engine_stroke::{
    PointerKind, PressureCurvePreset, StabilizationMode, StrokePhase, StrokeSample,
};

/// Opaque handle to the Rust watercolor engine owned by the native host.
pub struct AvppEngine {
    inner: WatercolorEngine,
}

/// Phase enum for C ABI (`StrokeSampleC::phase`).
#[repr(u8)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppStrokePhase {
    Down = 0,
    Move = 1,
    Up = 2,
    Hover = 3,
    Cancel = 4,
}

/// Pointer kind enum for C ABI (`StrokeSampleC::pointer_kind`).
#[repr(u8)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppPointerKind {
    Pen = 0,
    Eraser = 1,
    Mouse = 2,
    Trackpad = 3,
}

/// Tool kind enum for C ABI.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppToolKind {
    WatercolorRound = 0,
    WaterBrush = 1,
    AbsorbentSponge = 2,
}

/// Pigment identifier enum for C ABI.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppPigmentId {
    UltramarineBlue = 0,
    IndianYellow = 1,
    BurntUmber = 2,
}

/// Canvas resolution preset enum for C ABI.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppCanvasPreset {
    Canvas2K = 0,
    Canvas4K = 1,
}

/// Viewport visualization mode for C ABI.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppRenderMode {
    StudioPaper = 0,
    MoistureMap = 1,
}

/// Stroke stabilization mode for C ABI.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppStabilizationMode {
    DirectOneEuro = 0,
    SmoothCircular = 1,
}

/// Global pressure curve preset for C ABI.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppPressurePreset {
    Soft = 0,
    Balanced = 1,
    Firm = 2,
}

/// Zero-copy 40-byte aligned stylus/mouse sample matching Issue #13 contract.
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct StrokeSampleC {
    pub x: f32,
    pub y: f32,
    pub pressure: f32,
    pub altitude: f32,
    pub azimuth: f32,
    pub barrel_rotation: f32,
    pub time_sec: f64,
    pub phase: u8,
    pub pointer_kind: u8,
    pub buttons_mask: u16,
    pub _reserved: u32,
}

const _: () = assert!(core::mem::size_of::<StrokeSampleC>() == 40);
const _: () = assert!(core::mem::align_of::<StrokeSampleC>() == 8);

/// Viewport camera state passed from Swift to Rust.
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct ViewportStateC {
    pub pan_x: f32,
    pub pan_y: f32,
    pub zoom: f32,
    pub rotation_rad: f32,
    pub flip_x: u8,
    pub _pad: [u8; 3],
}

/// Engine telemetry snapshot polled by the macOS HUD.
#[repr(C)]
#[derive(Copy, Clone, Debug, Default, PartialEq)]
pub struct EngineTelemetryC {
    pub fps: f32,
    pub gpu_frame_ms: f32,
    pub sim_hz: f32,
    pub active_tiles: u32,
    pub total_tiles: u32,
    pub wet_state: u32,
    pub canvas_width: u32,
    pub canvas_height: u32,
    pub vram_bytes: u64,
    pub brush_water_remaining: f32,
    pub brush_pigment_remaining: f32,
}

impl From<EngineTelemetry> for EngineTelemetryC {
    fn from(t: EngineTelemetry) -> Self {
        Self {
            fps: t.fps,
            gpu_frame_ms: t.gpu_frame_ms,
            sim_hz: t.sim_hz,
            active_tiles: t.active_tiles,
            total_tiles: t.total_tiles,
            wet_state: t.wet_state as u32,
            canvas_width: t.canvas_width,
            canvas_height: t.canvas_height,
            vram_bytes: t.vram_bytes,
            brush_water_remaining: t.brush_water_remaining,
            brush_pigment_remaining: t.brush_pigment_remaining,
        }
    }
}

fn init_logging_once() {
    static INIT: std::sync::Once = std::sync::Once::new();
    INIT.call_once(|| {
        let _ = env_logger::Builder::from_env(
            env_logger::Env::default().default_filter_or("info,wgpu_core=warn,wgpu_hal=warn"),
        )
        .try_init();
    });
}

/// Create a new engine attached to a `CAMetalLayer` pointer (`*mut c_void`).
/// Returns null on failure.
///
/// # Safety
/// `metal_layer` must be a valid `CAMetalLayer` pointer that outlives the returned engine.
#[no_mangle]
pub unsafe extern "C" fn engine_create_metal(
    metal_layer: *mut c_void,
    surface_width: u32,
    surface_height: u32,
    scale_factor: f32,
    canvas_preset: AvppCanvasPreset,
) -> *mut AvppEngine {
    init_logging_once();
    let cfg = EngineConfig {
        canvas_preset: CanvasSizePreset::from_u32(canvas_preset as u32),
        surface_width: surface_width.max(1),
        surface_height: surface_height.max(1),
        scale_factor: scale_factor.max(1.0),
        paper_seed: 0x51A7_E90D,
    };
    match WatercolorEngine::new_with_metal_layer(metal_layer, cfg) {
        Ok(inner) => Box::into_raw(Box::new(AvppEngine { inner })),
        Err(err) => {
            log::error!("engine_create_metal failed: {err}");
            core::ptr::null_mut()
        }
    }
}

/// Destroy an engine instance previously created by `engine_create_metal`.
///
/// # Safety
/// `engine` must be null or a valid pointer returned by `engine_create_metal` and not freed yet.
#[no_mangle]
pub unsafe extern "C" fn engine_destroy(engine: *mut AvppEngine) {
    if !engine.is_null() {
        drop(Box::from_raw(engine));
    }
}

/// Notify the engine that the host `CAMetalLayer` drawable size changed.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_resize_surface(
    engine: *mut AvppEngine,
    width: u32,
    height: u32,
    scale_factor: f32,
) {
    if let Some(eng) = engine.as_mut() {
        eng.inner.resize_surface(width, height, scale_factor);
    }
}

/// Switch between 2K (2048x2048) and 4K (4096x4096) canvas presets.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_canvas_preset(
    engine: *mut AvppEngine,
    preset: AvppCanvasPreset,
) {
    if let Some(eng) = engine.as_mut() {
        eng.inner
            .set_canvas_preset(CanvasSizePreset::from_u32(preset as u32));
    }
}

/// Update camera viewport transform (pan, zoom, rotation, horizontal flip).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_viewport(engine: *mut AvppEngine, state: ViewportStateC) {
    if let Some(eng) = engine.as_mut() {
        eng.inner.set_viewport(ViewportTransform {
            pan_x: state.pan_x,
            pan_y: state.pan_y,
            zoom: state.zoom.clamp(0.15, 12.0),
            rotation_rad: state.rotation_rad,
            flip_x: state.flip_x != 0,
        });
    }
}

/// Select the active painting instrument.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_tool(engine: *mut AvppEngine, tool: AvppToolKind) {
    if let Some(eng) = engine.as_mut() {
        eng.inner.set_tool(ToolKind::from_u32(tool as u32));
    }
}

/// Select the active traditional pigment.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_pigment(engine: *mut AvppEngine, pigment: AvppPigmentId) {
    if let Some(eng) = engine.as_mut() {
        eng.inner.set_pigment(PigmentId::from_u32(pigment as u32));
    }
}

/// Set brush diameter in canvas pixels.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_brush_size(engine: *mut AvppEngine, size_px: f32) {
    if let Some(eng) = engine.as_mut() {
        eng.inner.set_brush_size(size_px);
    }
}

/// Set brush water/humidity level in `[0.0, 1.0]`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_brush_water(engine: *mut AvppEngine, water: f32) {
    if let Some(eng) = engine.as_mut() {
        eng.inner.set_brush_water(water);
    }
}

/// Set brush pigment load in `[0.0, 1.0]`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_brush_load(engine: *mut AvppEngine, load: f32) {
    if let Some(eng) = engine.as_mut() {
        eng.inner.set_brush_load(load);
    }
}

/// Set stroke stabilization mode (Direct 1€ Filter vs. Smooth Circular).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_stabilization(
    engine: *mut AvppEngine,
    mode: AvppStabilizationMode,
) {
    if let Some(eng) = engine.as_mut() {
        eng.inner
            .set_stabilization(StabilizationMode::from_u32(mode as u32));
    }
}

/// Set global pressure curve preset.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_pressure_preset(
    engine: *mut AvppEngine,
    preset: AvppPressurePreset,
) {
    if let Some(eng) = engine.as_mut() {
        eng.inner
            .set_pressure_preset(PressureCurvePreset::from_u32(preset as u32));
    }
}

/// Set board tilt/gravity vector in `[-1.0, 1.0] x [-1.0, 1.0]`. `(0, 0)` is flat `0°`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_gravity(engine: *mut AvppEngine, tilt_x: f32, tilt_y: f32) {
    if let Some(eng) = engine.as_mut() {
        eng.inner.set_gravity(tilt_x, tilt_y);
    }
}

/// Pause or resume continuous evaporation while keeping fluid motion alive.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_drying_paused(engine: *mut AvppEngine, paused: bool) {
    if let Some(eng) = engine.as_mut() {
        eng.inner.set_drying_paused(paused);
    }
}

/// Toggle viewport rendering between Studio Paper and auxiliary Moisture Map.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_render_mode(engine: *mut AvppEngine, mode: AvppRenderMode) {
    if let Some(eng) = engine.as_mut() {
        eng.inner.set_render_mode(RenderMode::from_u32(mode as u32));
    }
}

/// Push a contiguous batch of raw stroke samples drained from the Swift ring buffer.
///
/// # Safety
/// `engine` must be valid, and `samples` must point to at least `count` valid `StrokeSampleC` items.
#[no_mangle]
pub unsafe extern "C" fn engine_push_stroke_samples(
    engine: *mut AvppEngine,
    samples: *const StrokeSampleC,
    count: usize,
) {
    let Some(eng) = engine.as_mut() else {
        return;
    };
    if samples.is_null() || count == 0 {
        return;
    }
    let raw = slice::from_raw_parts(samples, count);
    let mut converted = Vec::with_capacity(count);
    for s in raw {
        converted.push(StrokeSample {
            x: s.x,
            y: s.y,
            pressure: s.pressure,
            altitude: s.altitude,
            azimuth: s.azimuth,
            barrel_rotation: s.barrel_rotation,
            time_sec: s.time_sec,
            phase: StrokePhase::from_u8(s.phase),
            pointer_kind: PointerKind::from_u8(s.pointer_kind),
            buttons_mask: s.buttons_mask,
        });
    }
    eng.inner.push_stroke_samples(&converted);
}

/// Pre-wet the entire support uniformly with clean water.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_wet_entire_support(engine: *mut AvppEngine, amount: f32) {
    if let Some(eng) = engine.as_mut() {
        eng.inner.wet_entire_support(amount);
    }
}

/// Execute accelerated physical drying burst + clean transition to dry state.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_dry_instantly(engine: *mut AvppEngine) {
    if let Some(eng) = engine.as_mut() {
        eng.inner.dry_instantly();
    }
}

/// Clear all wet and dry paint on the active sheet.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_clear_canvas(engine: *mut AvppEngine) {
    if let Some(eng) = engine.as_mut() {
        eng.inner.clear_canvas();
    }
}

/// Step the decoupled physics clock and present one viewport frame.
/// Returns `true` on success, `false` if a non-fatal surface error occurred.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_tick_and_render(engine: *mut AvppEngine, dt_sec: f32) -> bool {
    let Some(eng) = engine.as_mut() else {
        return false;
    };
    match eng.inner.tick_and_render(dt_sec) {
        Ok(()) => true,
        Err(err) => {
            log::warn!("engine_tick_and_render error: {err}");
            false
        }
    }
}

/// Query the latest engine telemetry snapshot for the HUD.
///
/// # Safety
/// `engine` must be null or a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_get_telemetry(engine: *const AvppEngine) -> EngineTelemetryC {
    match engine.as_ref() {
        Some(eng) => EngineTelemetryC::from(eng.inner.telemetry()),
        None => EngineTelemetryC {
            wet_state: LayerWetState::Dry as u32,
            ..Default::default()
        },
    }
}
