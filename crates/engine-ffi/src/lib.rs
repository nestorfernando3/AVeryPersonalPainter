//! Narrow C ABI facade generated with `cbindgen` for native shells (`apps/macos`).
//! Keeps zero-copy `StrokeSampleC` (40 bytes aligned) ring-buffer ingestion and
//! coarse-grained engine commands per ADR-0001 and Issue #13.

use core::ffi::c_void;
use core::slice;
use std::panic::{catch_unwind, AssertUnwindSafe};

use engine_core::{CanvasSizePreset, EngineTelemetry, LayerWetState, PigmentId, ToolKind};
use engine_gpu::{EngineConfig, RenderMode, ViewportTransform, WatercolorEngine};
use engine_stroke::{
    PointerKind, PressureCurvePreset, StabilizationMode, StrokePhase, StrokeSample,
};

const INITIAL_SCRATCH_SAMPLES_CAPACITY: usize = 1024;
const MAX_STROKE_SAMPLE_BATCH: usize = isize::MAX as usize / core::mem::size_of::<StrokeSampleC>();

/// Opaque handle to the Rust watercolor engine owned by the native host.
pub struct AvppEngine {
    inner: WatercolorEngine,
    scratch_samples: Vec<StrokeSample>,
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

impl From<AvppStrokePhase> for StrokePhase {
    fn from(value: AvppStrokePhase) -> Self {
        match value {
            AvppStrokePhase::Down => Self::Down,
            AvppStrokePhase::Move => Self::Move,
            AvppStrokePhase::Up => Self::Up,
            AvppStrokePhase::Hover => Self::Hover,
            AvppStrokePhase::Cancel => Self::Cancel,
        }
    }
}

impl From<StrokePhase> for AvppStrokePhase {
    fn from(value: StrokePhase) -> Self {
        match value {
            StrokePhase::Down => Self::Down,
            StrokePhase::Move => Self::Move,
            StrokePhase::Up => Self::Up,
            StrokePhase::Hover => Self::Hover,
            StrokePhase::Cancel => Self::Cancel,
        }
    }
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

impl From<AvppPointerKind> for PointerKind {
    fn from(value: AvppPointerKind) -> Self {
        match value {
            AvppPointerKind::Pen => Self::Pen,
            AvppPointerKind::Eraser => Self::Eraser,
            AvppPointerKind::Mouse => Self::Mouse,
            AvppPointerKind::Trackpad => Self::Trackpad,
        }
    }
}

impl From<PointerKind> for AvppPointerKind {
    fn from(value: PointerKind) -> Self {
        match value {
            PointerKind::Pen => Self::Pen,
            PointerKind::Eraser => Self::Eraser,
            PointerKind::Mouse => Self::Mouse,
            PointerKind::Trackpad => Self::Trackpad,
        }
    }
}

/// Tool kind enum for C ABI (all 10 curated v1 studio instruments).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppToolKind {
    WatercolorRound = 0,
    WaterBrush = 1,
    AbsorbentSponge = 2,
    WatercolorMop = 3,
    WatercolorFlat = 4,
    WatercolorLiner = 5,
    Graphite2H = 6,
    Graphite2B = 7,
    Graphite6B = 8,
    KneadedEraser = 9,
}

impl From<AvppToolKind> for ToolKind {
    fn from(value: AvppToolKind) -> Self {
        ToolKind::from_u32(value as u32)
    }
}

impl From<ToolKind> for AvppToolKind {
    fn from(value: ToolKind) -> Self {
        match value {
            ToolKind::WatercolorRound => Self::WatercolorRound,
            ToolKind::WaterBrush => Self::WaterBrush,
            ToolKind::AbsorbentSponge => Self::AbsorbentSponge,
            ToolKind::WatercolorMop => Self::WatercolorMop,
            ToolKind::WatercolorFlat => Self::WatercolorFlat,
            ToolKind::WatercolorLiner => Self::WatercolorLiner,
            ToolKind::Graphite2H => Self::Graphite2H,
            ToolKind::Graphite2B => Self::Graphite2B,
            ToolKind::Graphite6B => Self::Graphite6B,
            ToolKind::KneadedEraser => Self::KneadedEraser,
        }
    }
}

/// Pigment identifier enum for C ABI (all 14 traditional v1 pigments).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppPigmentId {
    UltramarineBlue = 0,
    IndianYellow = 1,
    BurntUmber = 2,
    LemonYellow = 3,
    YellowOchre = 4,
    PyrrolRed = 5,
    AlizarinCrimson = 6,
    CobaltBlue = 7,
    PhthaloBlue = 8,
    ViridianGreen = 9,
    BurntSienna = 10,
    PaynesGrey = 11,
    DioxazineViolet = 12,
    TitaniumWhite = 13,
}

impl From<AvppPigmentId> for PigmentId {
    fn from(value: AvppPigmentId) -> Self {
        PigmentId::from_u32(value as u32)
    }
}

impl From<PigmentId> for AvppPigmentId {
    fn from(value: PigmentId) -> Self {
        match value {
            PigmentId::UltramarineBlue => Self::UltramarineBlue,
            PigmentId::IndianYellow => Self::IndianYellow,
            PigmentId::BurntUmber => Self::BurntUmber,
            PigmentId::LemonYellow => Self::LemonYellow,
            PigmentId::YellowOchre => Self::YellowOchre,
            PigmentId::PyrrolRed => Self::PyrrolRed,
            PigmentId::AlizarinCrimson => Self::AlizarinCrimson,
            PigmentId::CobaltBlue => Self::CobaltBlue,
            PigmentId::PhthaloBlue => Self::PhthaloBlue,
            PigmentId::ViridianGreen => Self::ViridianGreen,
            PigmentId::BurntSienna => Self::BurntSienna,
            PigmentId::PaynesGrey => Self::PaynesGrey,
            PigmentId::DioxazineViolet => Self::DioxazineViolet,
            PigmentId::TitaniumWhite => Self::TitaniumWhite,
        }
    }
}

/// Canvas resolution preset enum for C ABI.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppCanvasPreset {
    Canvas2K = 0,
    Canvas4K = 1,
    CanvasA4Portrait = 2,
    CanvasA4Landscape = 3,
    Canvas3x2Landscape = 4,
}

impl From<AvppCanvasPreset> for CanvasSizePreset {
    fn from(value: AvppCanvasPreset) -> Self {
        CanvasSizePreset::from_u32(value as u32)
    }
}

impl From<CanvasSizePreset> for AvppCanvasPreset {
    fn from(value: CanvasSizePreset) -> Self {
        match value {
            CanvasSizePreset::Canvas2K => Self::Canvas2K,
            CanvasSizePreset::Canvas4K => Self::Canvas4K,
            CanvasSizePreset::CanvasA4Portrait => Self::CanvasA4Portrait,
            CanvasSizePreset::CanvasA4Landscape => Self::CanvasA4Landscape,
            CanvasSizePreset::Canvas3x2Landscape => Self::Canvas3x2Landscape,
        }
    }
}

/// Viewport visualization mode for C ABI.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppRenderMode {
    StudioPaper = 0,
    MoistureMap = 1,
}

impl From<AvppRenderMode> for RenderMode {
    fn from(value: AvppRenderMode) -> Self {
        RenderMode::from_u32(value as u32)
    }
}

impl From<RenderMode> for AvppRenderMode {
    fn from(value: RenderMode) -> Self {
        match value {
            RenderMode::StudioPaper => Self::StudioPaper,
            RenderMode::MoistureMap => Self::MoistureMap,
        }
    }
}

/// Stroke stabilization mode for C ABI.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppStabilizationMode {
    DirectOneEuro = 0,
    SmoothCircular = 1,
}

impl From<AvppStabilizationMode> for StabilizationMode {
    fn from(value: AvppStabilizationMode) -> Self {
        StabilizationMode::from_u32(value as u32)
    }
}

impl From<StabilizationMode> for AvppStabilizationMode {
    fn from(value: StabilizationMode) -> Self {
        match value {
            StabilizationMode::DirectOneEuro => Self::DirectOneEuro,
            StabilizationMode::SmoothCircular => Self::SmoothCircular,
        }
    }
}

/// Global pressure curve preset for C ABI.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppPressurePreset {
    Soft = 0,
    Balanced = 1,
    Firm = 2,
}

impl From<AvppPressurePreset> for PressureCurvePreset {
    fn from(value: AvppPressurePreset) -> Self {
        PressureCurvePreset::from_u32(value as u32)
    }
}

impl From<PressureCurvePreset> for AvppPressurePreset {
    fn from(value: PressureCurvePreset) -> Self {
        match value {
            PressureCurvePreset::Soft => Self::Soft,
            PressureCurvePreset::Balanced => Self::Balanced,
            PressureCurvePreset::Firm => Self::Firm,
        }
    }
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

const _: () = assert!(core::mem::size_of::<ViewportStateC>() == 20);
const _: () = assert!(core::mem::align_of::<ViewportStateC>() == 4);

impl From<ViewportStateC> for ViewportTransform {
    fn from(state: ViewportStateC) -> Self {
        Self {
            pan_x: sanitize_f32(state.pan_x, 0.0),
            pan_y: sanitize_f32(state.pan_y, 0.0),
            zoom: sanitize_f32(state.zoom, 1.0).clamp(0.15, 12.0),
            rotation_rad: sanitize_f32(state.rotation_rad, 0.0),
            flip_x: state.flip_x != 0,
        }
    }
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

const _: () = assert!(core::mem::size_of::<EngineTelemetryC>() == 48);
const _: () = assert!(core::mem::align_of::<EngineTelemetryC>() == 8);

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

#[inline]
fn sanitize_f32(value: f32, fallback: f32) -> f32 {
    if value.is_finite() {
        value
    } else {
        fallback
    }
}

#[inline]
fn sanitize_f64(value: f64, fallback: f64) -> f64 {
    if value.is_finite() {
        value
    } else {
        fallback
    }
}

#[inline]
fn stroke_sample_from_c(s: &StrokeSampleC) -> Option<StrokeSample> {
    if !s.x.is_finite() || !s.y.is_finite() {
        return None;
    }
    Some(StrokeSample {
        x: s.x,
        y: s.y,
        pressure: sanitize_f32(s.pressure, 0.0).clamp(0.0, 1.0),
        altitude: sanitize_f32(s.altitude, core::f32::consts::FRAC_PI_2)
            .clamp(0.0, core::f32::consts::FRAC_PI_2),
        azimuth: sanitize_f32(s.azimuth, 0.0),
        barrel_rotation: sanitize_f32(s.barrel_rotation, 0.0),
        time_sec: sanitize_f64(s.time_sec, 0.0),
        phase: StrokePhase::from_u8(s.phase),
        pointer_kind: PointerKind::from_u8(s.pointer_kind),
        buttons_mask: s.buttons_mask,
    })
}

fn default_dry_telemetry() -> EngineTelemetryC {
    EngineTelemetryC {
        wet_state: LayerWetState::Dry as u32,
        ..Default::default()
    }
}

/// Guard every FFI entry point so Rust panics can never unwind across the C ABI boundary.
fn ffi_guard<R, F>(fn_name: &str, fallback: R, f: F) -> R
where
    F: FnOnce() -> R,
{
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(result) => result,
        Err(payload) => {
            let message = if let Some(s) = payload.downcast_ref::<&str>() {
                *s
            } else if let Some(s) = payload.downcast_ref::<String>() {
                s.as_str()
            } else {
                "non-string panic payload"
            };
            log::error!("FFI panic caught in `{fn_name}`: {message}");
            fallback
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
    ffi_guard("engine_create_metal", core::ptr::null_mut(), || {
        init_logging_once();
        if metal_layer.is_null() {
            log::error!("engine_create_metal received null CAMetalLayer pointer");
            return core::ptr::null_mut();
        }
        let cfg = EngineConfig {
            canvas_preset: CanvasSizePreset::from(canvas_preset),
            surface_width: surface_width.max(1),
            surface_height: surface_height.max(1),
            scale_factor: sanitize_f32(scale_factor, 1.0).max(1.0),
            paper_seed: 0x51A7_E90D,
        };
        match WatercolorEngine::new_with_metal_layer(metal_layer, cfg) {
            Ok(inner) => Box::into_raw(Box::new(AvppEngine {
                inner,
                scratch_samples: Vec::with_capacity(INITIAL_SCRATCH_SAMPLES_CAPACITY),
            })),
            Err(err) => {
                log::error!("engine_create_metal failed: {err}");
                core::ptr::null_mut()
            }
        }
    })
}

/// Destroy an engine instance previously created by `engine_create_metal`.
///
/// # Safety
/// `engine` must be null or a valid pointer returned by `engine_create_metal` and not freed yet.
#[no_mangle]
pub unsafe extern "C" fn engine_destroy(engine: *mut AvppEngine) {
    ffi_guard("engine_destroy", (), || {
        if !engine.is_null() {
            drop(Box::from_raw(engine));
        }
    });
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
    ffi_guard("engine_resize_surface", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.resize_surface(
                width.max(1),
                height.max(1),
                sanitize_f32(scale_factor, 1.0).max(1.0),
            );
        }
    });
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
    ffi_guard("engine_set_canvas_preset", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.set_canvas_preset(CanvasSizePreset::from(preset));
        }
    });
}

/// Update camera viewport transform (pan, zoom, rotation, horizontal flip).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_viewport(engine: *mut AvppEngine, state: ViewportStateC) {
    ffi_guard("engine_set_viewport", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.set_viewport(ViewportTransform::from(state));
        }
    });
}

/// Select the active painting instrument.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_tool(engine: *mut AvppEngine, tool: AvppToolKind) {
    ffi_guard("engine_set_tool", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.set_tool(ToolKind::from(tool));
        }
    });
}

/// Select the active traditional pigment.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_pigment(engine: *mut AvppEngine, pigment: AvppPigmentId) {
    ffi_guard("engine_set_pigment", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.set_pigment(PigmentId::from(pigment));
        }
    });
}

/// Set brush diameter in canvas pixels.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_brush_size(engine: *mut AvppEngine, size_px: f32) {
    ffi_guard("engine_set_brush_size", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.set_brush_size(sanitize_f32(size_px, 48.0));
        }
    });
}

/// Set brush water/humidity level in `[0.0, 1.0]`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_brush_water(engine: *mut AvppEngine, water: f32) {
    ffi_guard("engine_set_brush_water", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.set_brush_water(sanitize_f32(water, 0.65));
        }
    });
}

/// Set brush pigment load in `[0.0, 1.0]`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_brush_load(engine: *mut AvppEngine, load: f32) {
    ffi_guard("engine_set_brush_load", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.set_brush_load(sanitize_f32(load, 0.72));
        }
    });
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
    ffi_guard("engine_set_stabilization", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.set_stabilization(StabilizationMode::from(mode));
        }
    });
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
    ffi_guard("engine_set_pressure_preset", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner
                .set_pressure_preset(PressureCurvePreset::from(preset));
        }
    });
}

/// Set board tilt/gravity vector in `[-1.0, 1.0] x [-1.0, 1.0]`. `(0, 0)` is flat `0°`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_gravity(engine: *mut AvppEngine, tilt_x: f32, tilt_y: f32) {
    ffi_guard("engine_set_gravity", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner
                .set_gravity(sanitize_f32(tilt_x, 0.0), sanitize_f32(tilt_y, 0.0));
        }
    });
}

/// Pause or resume continuous evaporation while keeping fluid motion alive.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_drying_paused(engine: *mut AvppEngine, paused: bool) {
    ffi_guard("engine_set_drying_paused", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.set_drying_paused(paused);
        }
    });
}

/// Toggle viewport rendering between Studio Paper and auxiliary Moisture Map.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_render_mode(engine: *mut AvppEngine, mode: AvppRenderMode) {
    ffi_guard("engine_set_render_mode", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.set_render_mode(RenderMode::from(mode));
        }
    });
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
    ffi_guard("engine_push_stroke_samples", (), || {
        let Some(eng) = engine.as_mut() else {
            return;
        };
        if samples.is_null() || count == 0 || count > MAX_STROKE_SAMPLE_BATCH {
            return;
        }
        let raw = slice::from_raw_parts(samples, count);
        eng.scratch_samples.clear();
        if eng.scratch_samples.capacity() < count {
            eng.scratch_samples
                .reserve(count - eng.scratch_samples.len());
        }
        for s in raw {
            if let Some(converted) = stroke_sample_from_c(s) {
                eng.scratch_samples.push(converted);
            }
        }
        if !eng.scratch_samples.is_empty() {
            eng.inner.push_stroke_samples(&eng.scratch_samples);
        }
    });
}

/// Pre-wet the entire support uniformly with clean water.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_wet_entire_support(engine: *mut AvppEngine, amount: f32) {
    ffi_guard("engine_wet_entire_support", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner
                .wet_entire_support(sanitize_f32(amount, 0.5).clamp(0.0, 1.0));
        }
    });
}

/// Execute accelerated physical drying burst + clean transition to dry state.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_dry_instantly(engine: *mut AvppEngine) {
    ffi_guard("engine_dry_instantly", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.dry_instantly();
        }
    });
}

/// Clear all wet and dry paint on the active sheet.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_clear_canvas(engine: *mut AvppEngine) {
    ffi_guard("engine_clear_canvas", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.clear_canvas();
        }
    });
}

/// Step the decoupled physics clock and present one viewport frame.
/// Returns `true` on success, `false` if a non-fatal surface error occurred.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_tick_and_render(engine: *mut AvppEngine, dt_sec: f32) -> bool {
    ffi_guard("engine_tick_and_render", false, || {
        let Some(eng) = engine.as_mut() else {
            return false;
        };
        let dt = sanitize_f32(dt_sec, 1.0 / 60.0).clamp(0.0, 0.1);
        match eng.inner.tick_and_render(dt) {
            Ok(()) => true,
            Err(err) => {
                log::warn!("engine_tick_and_render error: {err}");
                false
            }
        }
    })
}

/// Query the latest engine telemetry snapshot for the HUD.
///
/// # Safety
/// `engine` must be null or a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_get_telemetry(engine: *const AvppEngine) -> EngineTelemetryC {
    ffi_guard(
        "engine_get_telemetry",
        default_dry_telemetry(),
        || match engine.as_ref() {
            Some(eng) => EngineTelemetryC::from(eng.inner.telemetry()),
            None => default_dry_telemetry(),
        },
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use core::mem::{align_of, offset_of, size_of};

    #[test]
    fn c_abi_struct_sizes_alignments_and_offsets() {
        assert_eq!(size_of::<StrokeSampleC>(), 40);
        assert_eq!(align_of::<StrokeSampleC>(), 8);
        assert_eq!(offset_of!(StrokeSampleC, x), 0);
        assert_eq!(offset_of!(StrokeSampleC, y), 4);
        assert_eq!(offset_of!(StrokeSampleC, pressure), 8);
        assert_eq!(offset_of!(StrokeSampleC, altitude), 12);
        assert_eq!(offset_of!(StrokeSampleC, azimuth), 16);
        assert_eq!(offset_of!(StrokeSampleC, barrel_rotation), 20);
        assert_eq!(offset_of!(StrokeSampleC, time_sec), 24);
        assert_eq!(offset_of!(StrokeSampleC, phase), 32);
        assert_eq!(offset_of!(StrokeSampleC, pointer_kind), 33);
        assert_eq!(offset_of!(StrokeSampleC, buttons_mask), 34);
        assert_eq!(offset_of!(StrokeSampleC, _reserved), 36);

        assert_eq!(size_of::<ViewportStateC>(), 20);
        assert_eq!(align_of::<ViewportStateC>(), 4);
        assert_eq!(offset_of!(ViewportStateC, pan_x), 0);
        assert_eq!(offset_of!(ViewportStateC, pan_y), 4);
        assert_eq!(offset_of!(ViewportStateC, zoom), 8);
        assert_eq!(offset_of!(ViewportStateC, rotation_rad), 12);
        assert_eq!(offset_of!(ViewportStateC, flip_x), 16);
        assert_eq!(offset_of!(ViewportStateC, _pad), 17);

        assert_eq!(size_of::<EngineTelemetryC>(), 48);
        assert_eq!(align_of::<EngineTelemetryC>(), 8);
        assert_eq!(offset_of!(EngineTelemetryC, fps), 0);
        assert_eq!(offset_of!(EngineTelemetryC, gpu_frame_ms), 4);
        assert_eq!(offset_of!(EngineTelemetryC, sim_hz), 8);
        assert_eq!(offset_of!(EngineTelemetryC, active_tiles), 12);
        assert_eq!(offset_of!(EngineTelemetryC, total_tiles), 16);
        assert_eq!(offset_of!(EngineTelemetryC, wet_state), 20);
        assert_eq!(offset_of!(EngineTelemetryC, canvas_width), 24);
        assert_eq!(offset_of!(EngineTelemetryC, canvas_height), 28);
        assert_eq!(offset_of!(EngineTelemetryC, vram_bytes), 32);
        assert_eq!(offset_of!(EngineTelemetryC, brush_water_remaining), 40);
        assert_eq!(offset_of!(EngineTelemetryC, brush_pigment_remaining), 44);
    }

    #[test]
    fn enum_conversions_roundtrip_all_variants() {
        for (c_val, r_val) in [
            (AvppStrokePhase::Down, StrokePhase::Down),
            (AvppStrokePhase::Move, StrokePhase::Move),
            (AvppStrokePhase::Up, StrokePhase::Up),
            (AvppStrokePhase::Hover, StrokePhase::Hover),
            (AvppStrokePhase::Cancel, StrokePhase::Cancel),
        ] {
            assert_eq!(StrokePhase::from(c_val), r_val);
            assert_eq!(AvppStrokePhase::from(r_val), c_val);
            assert_eq!(StrokePhase::from_u8(c_val as u8), r_val);
        }
        assert_eq!(StrokePhase::from_u8(255), StrokePhase::Cancel);

        for (c_val, r_val) in [
            (AvppPointerKind::Pen, PointerKind::Pen),
            (AvppPointerKind::Eraser, PointerKind::Eraser),
            (AvppPointerKind::Mouse, PointerKind::Mouse),
            (AvppPointerKind::Trackpad, PointerKind::Trackpad),
        ] {
            assert_eq!(PointerKind::from(c_val), r_val);
            assert_eq!(AvppPointerKind::from(r_val), c_val);
            assert_eq!(PointerKind::from_u8(c_val as u8), r_val);
        }
        assert_eq!(PointerKind::from_u8(99), PointerKind::Trackpad);

        for (c_val, r_val) in [
            (AvppToolKind::WatercolorRound, ToolKind::WatercolorRound),
            (AvppToolKind::WaterBrush, ToolKind::WaterBrush),
            (AvppToolKind::AbsorbentSponge, ToolKind::AbsorbentSponge),
        ] {
            assert_eq!(ToolKind::from(c_val), r_val);
            assert_eq!(AvppToolKind::from(r_val), c_val);
        }

        for (c_val, r_val) in [
            (AvppPigmentId::UltramarineBlue, PigmentId::UltramarineBlue),
            (AvppPigmentId::IndianYellow, PigmentId::IndianYellow),
            (AvppPigmentId::BurntUmber, PigmentId::BurntUmber),
        ] {
            assert_eq!(PigmentId::from(c_val), r_val);
            assert_eq!(AvppPigmentId::from(r_val), c_val);
        }

        for (c_val, r_val) in [
            (AvppCanvasPreset::Canvas2K, CanvasSizePreset::Canvas2K),
            (AvppCanvasPreset::Canvas4K, CanvasSizePreset::Canvas4K),
        ] {
            assert_eq!(CanvasSizePreset::from(c_val), r_val);
            assert_eq!(AvppCanvasPreset::from(r_val), c_val);
        }

        for (c_val, r_val) in [
            (AvppRenderMode::StudioPaper, RenderMode::StudioPaper),
            (AvppRenderMode::MoistureMap, RenderMode::MoistureMap),
        ] {
            assert_eq!(RenderMode::from(c_val), r_val);
            assert_eq!(AvppRenderMode::from(r_val), c_val);
        }

        for (c_val, r_val) in [
            (
                AvppStabilizationMode::DirectOneEuro,
                StabilizationMode::DirectOneEuro,
            ),
            (
                AvppStabilizationMode::SmoothCircular,
                StabilizationMode::SmoothCircular,
            ),
        ] {
            assert_eq!(StabilizationMode::from(c_val), r_val);
            assert_eq!(AvppStabilizationMode::from(r_val), c_val);
        }

        for (c_val, r_val) in [
            (AvppPressurePreset::Soft, PressureCurvePreset::Soft),
            (AvppPressurePreset::Balanced, PressureCurvePreset::Balanced),
            (AvppPressurePreset::Firm, PressureCurvePreset::Firm),
        ] {
            assert_eq!(PressureCurvePreset::from(c_val), r_val);
            assert_eq!(AvppPressurePreset::from(r_val), c_val);
        }
    }

    #[test]
    fn sample_and_viewport_conversion_sanitizes_non_finite_values() {
        let bad_xy = StrokeSampleC {
            x: f32::NAN,
            y: 100.0,
            pressure: 0.5,
            altitude: 1.0,
            azimuth: 0.0,
            barrel_rotation: 0.0,
            time_sec: 1.0,
            phase: AvppStrokePhase::Move as u8,
            pointer_kind: AvppPointerKind::Pen as u8,
            buttons_mask: 1,
            _reserved: 0,
        };
        assert!(stroke_sample_from_c(&bad_xy).is_none());

        let dirty_fields = StrokeSampleC {
            x: 512.0,
            y: 256.0,
            pressure: 4.5,
            altitude: f32::INFINITY,
            azimuth: f32::NEG_INFINITY,
            barrel_rotation: f32::NAN,
            time_sec: f64::NAN,
            phase: AvppStrokePhase::Down as u8,
            pointer_kind: AvppPointerKind::Eraser as u8,
            buttons_mask: 2,
            _reserved: 0,
        };
        let converted = stroke_sample_from_c(&dirty_fields).expect("finite x/y must convert");
        assert_eq!(converted.x, 512.0);
        assert_eq!(converted.y, 256.0);
        assert_eq!(converted.pressure, 1.0);
        assert!((converted.altitude - core::f32::consts::FRAC_PI_2).abs() < 1e-6);
        assert_eq!(converted.azimuth, 0.0);
        assert_eq!(converted.barrel_rotation, 0.0);
        assert_eq!(converted.time_sec, 0.0);
        assert_eq!(converted.phase, StrokePhase::Down);
        assert_eq!(converted.pointer_kind, PointerKind::Eraser);

        let dirty_vp = ViewportTransform::from(ViewportStateC {
            pan_x: f32::NAN,
            pan_y: f32::INFINITY,
            zoom: f32::NAN,
            rotation_rad: f32::NEG_INFINITY,
            flip_x: 1,
            _pad: [0; 3],
        });
        assert_eq!(dirty_vp.pan_x, 0.0);
        assert_eq!(dirty_vp.pan_y, 0.0);
        assert_eq!(dirty_vp.zoom, 1.0);
        assert_eq!(dirty_vp.rotation_rad, 0.0);
        assert!(dirty_vp.flip_x);
    }

    #[test]
    fn ffi_guard_catches_panics_and_returns_fallback() {
        let str_panic: i32 = ffi_guard("test_str_panic", -1, || panic!("simulated str panic"));
        assert_eq!(str_panic, -1);

        let string_panic: bool = ffi_guard("test_string_panic", false, || {
            panic!("simulated {}", "owned panic")
        });
        assert!(!string_panic);

        let ok_value: u32 = ffi_guard("test_ok", 0, || 42);
        assert_eq!(ok_value, 42);
    }

    #[test]
    fn null_pointer_safety_across_all_ffi_entry_points() {
        unsafe {
            let created = engine_create_metal(
                core::ptr::null_mut(),
                1280,
                800,
                2.0,
                AvppCanvasPreset::Canvas2K,
            );
            assert!(created.is_null());

            let null_eng: *mut AvppEngine = core::ptr::null_mut();
            engine_resize_surface(null_eng, 1920, 1080, 2.0);
            engine_set_canvas_preset(null_eng, AvppCanvasPreset::Canvas4K);
            engine_set_viewport(
                null_eng,
                ViewportStateC {
                    pan_x: 10.0,
                    pan_y: -20.0,
                    zoom: 1.5,
                    rotation_rad: 0.25,
                    flip_x: 0,
                    _pad: [0; 3],
                },
            );
            engine_set_tool(null_eng, AvppToolKind::WaterBrush);
            engine_set_pigment(null_eng, AvppPigmentId::IndianYellow);
            engine_set_brush_size(null_eng, 64.0);
            engine_set_brush_water(null_eng, 0.8);
            engine_set_brush_load(null_eng, 0.5);
            engine_set_stabilization(null_eng, AvppStabilizationMode::SmoothCircular);
            engine_set_pressure_preset(null_eng, AvppPressurePreset::Soft);
            engine_set_gravity(null_eng, 0.2, 0.4);
            engine_set_drying_paused(null_eng, true);
            engine_set_render_mode(null_eng, AvppRenderMode::MoistureMap);

            let sample = StrokeSampleC {
                x: 100.0,
                y: 200.0,
                pressure: 0.5,
                altitude: 1.2,
                azimuth: 0.5,
                barrel_rotation: 0.0,
                time_sec: 1.0,
                phase: AvppStrokePhase::Down as u8,
                pointer_kind: AvppPointerKind::Pen as u8,
                buttons_mask: 1,
                _reserved: 0,
            };
            engine_push_stroke_samples(null_eng, &sample, 1);
            engine_push_stroke_samples(null_eng, core::ptr::null(), 0);
            engine_push_stroke_samples(null_eng, &sample, usize::MAX);

            engine_wet_entire_support(null_eng, 0.6);
            engine_dry_instantly(null_eng);
            engine_clear_canvas(null_eng);
            assert!(!engine_tick_and_render(null_eng, 1.0 / 60.0));

            let telemetry = engine_get_telemetry(null_eng);
            assert_eq!(telemetry.wet_state, LayerWetState::Dry as u32);
            assert_eq!(telemetry.active_tiles, 0);
            assert_eq!(telemetry.canvas_width, 0);

            engine_destroy(null_eng);
        }
    }

    #[test]
    fn headless_engine_ffi_commands_and_batch_ingestion() {
        let inner =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless engine");
        let eng = Box::into_raw(Box::new(AvppEngine {
            inner,
            scratch_samples: Vec::with_capacity(INITIAL_SCRATCH_SAMPLES_CAPACITY),
        }));

        unsafe {
            engine_resize_surface(eng, 1600, 1000, 2.0);
            engine_set_tool(eng, AvppToolKind::WatercolorRound);
            engine_set_pigment(eng, AvppPigmentId::BurntUmber);
            engine_set_brush_size(eng, 72.0);
            engine_set_brush_water(eng, 0.75);
            engine_set_brush_load(eng, 0.85);
            engine_set_stabilization(eng, AvppStabilizationMode::DirectOneEuro);
            engine_set_pressure_preset(eng, AvppPressurePreset::Firm);
            engine_set_gravity(eng, 0.1, 0.35);
            engine_set_drying_paused(eng, false);
            engine_set_render_mode(eng, AvppRenderMode::StudioPaper);
            engine_set_viewport(
                eng,
                ViewportStateC {
                    pan_x: 12.0,
                    pan_y: -8.0,
                    zoom: 1.25,
                    rotation_rad: 0.1,
                    flip_x: 1,
                    _pad: [0; 3],
                },
            );

            // Push a batch containing valid samples plus one NaN sample to verify filtering
            let batch = [
                StrokeSampleC {
                    x: 400.0,
                    y: 400.0,
                    pressure: 0.55,
                    altitude: 1.2,
                    azimuth: 0.3,
                    barrel_rotation: 0.0,
                    time_sec: 1.000,
                    phase: AvppStrokePhase::Down as u8,
                    pointer_kind: AvppPointerKind::Pen as u8,
                    buttons_mask: 1,
                    _reserved: 0,
                },
                StrokeSampleC {
                    x: f32::NAN,
                    y: 420.0,
                    pressure: 0.60,
                    altitude: 1.2,
                    azimuth: 0.3,
                    barrel_rotation: 0.0,
                    time_sec: 1.005,
                    phase: AvppStrokePhase::Move as u8,
                    pointer_kind: AvppPointerKind::Pen as u8,
                    buttons_mask: 1,
                    _reserved: 0,
                },
                StrokeSampleC {
                    x: 460.0,
                    y: 440.0,
                    pressure: 0.65,
                    altitude: 1.1,
                    azimuth: 0.35,
                    barrel_rotation: 0.0,
                    time_sec: 1.010,
                    phase: AvppStrokePhase::Up as u8,
                    pointer_kind: AvppPointerKind::Pen as u8,
                    buttons_mask: 0,
                    _reserved: 0,
                },
            ];
            engine_push_stroke_samples(eng, batch.as_ptr(), batch.len());
            engine_push_stroke_samples(eng, core::ptr::null(), 3);
            engine_push_stroke_samples(eng, batch.as_ptr(), 0);
            engine_push_stroke_samples(eng, batch.as_ptr(), usize::MAX);

            engine_wet_entire_support(eng, 0.5);
            engine_dry_instantly(eng);
            let t_dry = engine_get_telemetry(eng);
            assert_eq!(t_dry.canvas_width, 2048);
            assert_eq!(t_dry.canvas_height, 2048);
            assert_eq!(t_dry.wet_state, LayerWetState::Dry as u32);

            engine_set_canvas_preset(eng, AvppCanvasPreset::Canvas4K);
            let t_4k = engine_get_telemetry(eng);
            assert_eq!(t_4k.canvas_width, 4096);
            assert_eq!(t_4k.canvas_height, 4096);

            engine_clear_canvas(eng);
            let _ = engine_tick_and_render(eng, 1.0 / 60.0);
            engine_destroy(eng);
        }
    }
}
