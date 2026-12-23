//! C ABI value types, enums, and compile-time layout assertions for `avpp_engine.h`.
//!
//! All `#[repr(u32)]` / `#[repr(u8)]` enums are exported into `avpp_engine.h` for their named
//! discriminant constants, while `extern "C"` entry points accept raw `u32` (or `u8` inside
//! `StrokeSampleC`) and validate via `TryFrom` inside the FFI guard to eliminate enum-by-value UB.

use engine_core::{BrushDynamics, LayerBlendMode, LayerWetState, PigmentRecipe, MAX_PIGMENT_SLOTS};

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

/// Tool kind enum for C ABI (all 20 curated physical studio instruments).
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
    WatercolorFilbert = 10,
    WatercolorFan = 11,
    WatercolorDryBristle = 12,
    WatercolorSplatter = 13,
    GouacheOpaque = 14,
    SumiCalligraphy = 15,
    DipPenInk = 16,
    WillowCharcoal = 17,
    /// Masking fluid (liquid latex): reserves paper whites on the active layer.
    MaskingFluid = 18,
    /// Rubber-cement pickup: lifts masking fluid, revealing what lies beneath.
    MaskRemover = 19,
}

/// Interactive tool mode for the sculpted porcelain mixing table.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppMixingTrayMode {
    MixBrush = 0,
    WaterDropper = 1,
    CleanWipe = 2,
    SampleOnly = 3,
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

/// Canvas resolution preset enum for C ABI.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppCanvasPreset {
    Canvas2K = 0,
    Canvas4K = 1,
    CanvasA4Portrait = 2,
    CanvasA4Landscape = 3,
    Canvas3x2Landscape = 4,
    CanvasA4Portrait300 = 5,
    CanvasA4Landscape300 = 6,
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

/// Curated cotton paper support kind for C ABI (Issue #7).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppSupportKind {
    ColdPressCotton = 0,
    RoughCotton = 1,
    HotPressCotton = 2,
    WarmCreamCotton = 3,
}

/// Neutral studio desk surround theme for C ABI.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppStudioTheme {
    LightStone = 0,
    DarkNeutral = 1,
}

/// Export image format enum for C ABI (ADR-0006 & Issue #12).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppExportFormat {
    Png8DisplayP3 = 0,
    Png16DisplayP3 = 1,
    Png8Srgb = 2,
    JpegDisplayP3 = 3,
    JpegSrgb = 4,
    /// Layered OpenRaster (`.ora`): paper + one PNG per layer + physical merged image (ADR-0008).
    OpenRasterLayers = 5,
    /// Layered Photoshop document (`.psd`) with the same layers as OpenRaster, 8-bit sRGB.
    PhotoshopLayers = 6,
}

/// Result of `engine_export_timelapse_frames` (time-lapse replay of the undo history).
#[repr(C)]
#[derive(Copy, Clone, Debug, Default, PartialEq, Eq)]
pub struct AvppTimelapseResultC {
    /// Chronological PNG frames written (`frame_00000.png` .. `frame_{n-1}.png`).
    pub frame_count: u32,
    pub width: u32,
    pub height: u32,
    /// `1` when the oldest steps had been evicted by the undo RAM budget.
    pub starts_mid_history: u8,
    pub _pad: [u8; 3],
}

/// Progress callback for long exports: `(user_ctx, done, total)`, return `false` to cancel.
/// Invoked synchronously on the thread that called the export.
pub type AvppProgressCallback =
    Option<unsafe extern "C" fn(user_ctx: *mut core::ffi::c_void, done: u32, total: u32) -> bool>;

/// Discrete 3-level optical covering level for custom `+` pigments (Issue #9).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppCustomOpacityLevel {
    Transparent = 0,
    SemiOpaque = 1,
    Opaque = 2,
}

/// Curated factory pigment set selector for C ABI (Issue #7).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppPigmentSetKind {
    Classic14 = 0,
    LimitedTriad = 1,
    EarthBotanical = 2,
}

/// Optical layer blend mode for C ABI (`Normal`, `MultiplyGlaze`, `ScreenLight`).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppLayerBlendMode {
    Normal = 0,
    MultiplyGlaze = 1,
    ScreenLight = 2,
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

/// Safe viewport margins occupied by floating studio chrome (top bar, studio rail) in logical points.
#[repr(C)]
#[derive(Copy, Clone, Debug, Default, PartialEq)]
pub struct AvppSafeInsetsC {
    pub top: f32,
    pub left: f32,
    pub bottom: f32,
    pub right: f32,
}

const _: () = assert!(core::mem::size_of::<AvppSafeInsetsC>() == 16);

/// Brush dynamics parameters passed across the narrow C ABI.
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct AvppBrushDynamicsC {
    pub opacity: f32,
    pub flow: f32,
    pub granulation_boost: f32,
    pub spacing_scale: f32,
    pub jitter: f32,
}

const _: () = assert!(core::mem::size_of::<AvppBrushDynamicsC>() == 20);

impl Default for AvppBrushDynamicsC {
    fn default() -> Self {
        Self::from(BrushDynamics::default())
    }
}

/// Engine telemetry snapshot polled by the macOS HUD and studio rail.
/// `active_recipe_r/g/b` are transfer-encoded Display P3 values in `[0.0, 1.0]`.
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
    pub layer_count: u32,
    pub active_layer_index: u32,
    pub undo_steps: u32,
    pub redo_steps: u32,
    pub undo_ram_bytes: u64,
    pub active_recipe_r: f32,
    pub active_recipe_g: f32,
    pub active_recipe_b: f32,
    pub can_undo: bool,
    pub can_redo: bool,
    pub _pad: [u8; 2],
}

const _: () = assert!(core::mem::size_of::<EngineTelemetryC>() == 88);
const _: () = assert!(core::mem::align_of::<EngineTelemetryC>() == 8);

/// Fixed-size layer metadata snapshot for the Layers popover.
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct AvppLayerInfoC {
    pub id: u64,
    pub opacity: f32,
    pub wet_state: u32,
    pub visible: bool,
    pub locked: bool,
    pub has_graphite: bool,
    pub has_paint: bool,
    pub valid: bool,
    pub blend_mode: u8,
    pub has_mask: bool,
    pub _pad: [u8; 1],
    pub name: [u8; 64],
}

const _: () = assert!(core::mem::size_of::<AvppLayerInfoC>() == 88);
const _: () = assert!(core::mem::align_of::<AvppLayerInfoC>() == 8);

impl Default for AvppLayerInfoC {
    fn default() -> Self {
        Self {
            id: 0,
            opacity: 1.0,
            wet_state: LayerWetState::Dry as u32,
            visible: false,
            locked: false,
            has_graphite: false,
            has_paint: false,
            valid: false,
            blend_mode: LayerBlendMode::Normal as u8,
            has_mask: false,
            _pad: [0; 1],
            name: [0; 64],
        }
    }
}

const _: () = assert!(MAX_PIGMENT_SLOTS == 16);

/// 16-slot physical pigment recipe exchanged with the palette, mixing tray, and sampler.
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct AvppRecipeC {
    pub slots: [f32; 16],
    pub water: f32,
    pub load: f32,
}

const _: () = assert!(core::mem::size_of::<AvppRecipeC>() == 72);
const _: () = assert!(core::mem::align_of::<AvppRecipeC>() == 4);

impl Default for AvppRecipeC {
    fn default() -> Self {
        Self::from(PigmentRecipe::default())
    }
}

/// Result of physical sampling (`I`) on canvas wet paint or dried pigment.
/// `preview_r/g/b` are transfer-encoded Display P3 values in `[0.0, 1.0]`.
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct AvppSampledRecipeC {
    pub recipe: AvppRecipeC,
    pub preview_r: f32,
    pub preview_g: f32,
    pub preview_b: f32,
    pub perceptual_delta: f32,
    pub exact_wet_sample: bool,
    pub used_custom_fallback: bool,
    pub _pad: [u8; 2],
}

const _: () = assert!(core::mem::size_of::<AvppSampledRecipeC>() == 92);
const _: () = assert!(core::mem::align_of::<AvppSampledRecipeC>() == 4);

impl Default for AvppSampledRecipeC {
    fn default() -> Self {
        Self {
            recipe: AvppRecipeC::default(),
            preview_r: 0.95,
            preview_g: 0.94,
            preview_b: 0.92,
            perceptual_delta: 0.0,
            exact_wet_sample: false,
            used_custom_fallback: false,
            _pad: [0; 2],
        }
    }
}

/// Physical and colorimetric metadata for one curated traditional pigment (indices `0..14`).
/// `preview_r/g/b` are transfer-encoded Display P3 values in `[0.0, 1.0]`.
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct AvppPigmentMetaC {
    pub id: u32,
    pub preview_r: f32,
    pub preview_g: f32,
    pub preview_b: f32,
    pub granulation: f32,
    pub staining: f32,
    pub transparency: f32,
    pub valid: bool,
    pub _pad: [u8; 3],
    pub name: [u8; 64],
    pub code: [u8; 16],
}

const _: () = assert!(core::mem::size_of::<AvppPigmentMetaC>() == 112);
const _: () = assert!(core::mem::align_of::<AvppPigmentMetaC>() == 4);

impl Default for AvppPigmentMetaC {
    fn default() -> Self {
        Self {
            id: 0,
            preview_r: 0.0,
            preview_g: 0.0,
            preview_b: 0.0,
            granulation: 0.0,
            staining: 0.0,
            transparency: 0.0,
            valid: false,
            _pad: [0; 3],
            name: [0; 64],
            code: [0; 16],
        }
    }
}

/// Physical and colorimetric metadata for one custom document pigment slot (`14` or `15`).
/// `preview_r/g/b` are transfer-encoded Display P3 values in `[0.0, 1.0]`.
/// `opacity` holds an `AvppCustomOpacityLevel` discriminant (`0 = Transparent`, `1 = SemiOpaque`, `2 = Opaque`).
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct AvppCustomPigmentMetaC {
    pub slot: u32,
    pub preview_r: f32,
    pub preview_g: f32,
    pub preview_b: f32,
    pub opacity: u32,
    pub granulation: f32,
    pub staining: f32,
    pub transparency: f32,
    pub defined: bool,
    pub _pad: [u8; 3],
    pub name: [u8; 64],
}

const _: () = assert!(core::mem::size_of::<AvppCustomPigmentMetaC>() == 100);
const _: () = assert!(core::mem::align_of::<AvppCustomPigmentMetaC>() == 4);

impl Default for AvppCustomPigmentMetaC {
    fn default() -> Self {
        Self {
            slot: 0,
            preview_r: 0.0,
            preview_g: 0.0,
            preview_b: 0.0,
            opacity: AvppCustomOpacityLevel::SemiOpaque as u32,
            granulation: 0.0,
            staining: 0.0,
            transparency: 0.0,
            defined: false,
            _pad: [0; 3],
            name: [0; 64],
        }
    }
}
