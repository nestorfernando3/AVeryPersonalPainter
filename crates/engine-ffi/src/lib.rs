//! Narrow C ABI facade generated with `cbindgen` for native shells (`apps/macos`).
//! Keeps zero-copy `StrokeSampleC` (40 bytes aligned) ring-buffer ingestion and
//! coarse-grained engine commands per ADR-0001 through ADR-0006 and Issue #13.

use core::ffi::{c_char, c_void, CStr};
use core::slice;
use std::borrow::Cow;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::PathBuf;

use engine_core::{
    linear_p3_encode_transfer, BrushDynamics, CanvasSizePreset, ColorP3, CustomOpacityLevel,
    EngineTelemetry, ExportFormat, LayerBlendMode, LayerInfo, LayerWetState, MixingTrayToolMode,
    PigmentCatalog, PigmentId, PigmentRecipe, PigmentSetKind, SampledRecipeResult, StudioTheme,
    SupportKind, ToolKind, ViewportSafeInsets, MAX_PIGMENT_SLOTS,
};
use engine_gpu::{EngineConfig, RenderMode, ViewportTransform, WatercolorEngine};
use engine_media::MIXING_TRAY_SIZE;
use engine_stroke::{
    PointerKind, PressureCurvePreset, StabilizationMode, StrokePhase, StrokeSample,
};

const INITIAL_SCRATCH_SAMPLES_CAPACITY: usize = 1024;
const MAX_STROKE_SAMPLE_BATCH: usize = isize::MAX as usize / core::mem::size_of::<StrokeSampleC>();
/// Expected RGBA8 byte length for the Retina sculpted porcelain mixing tray preview buffer (`672*672*4`).
pub const MIXING_TRAY_RGBA8_BYTES: usize =
    (MIXING_TRAY_SIZE as usize) * (MIXING_TRAY_SIZE as usize) * 4;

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

/// Tool kind enum for C ABI (all 18 curated physical studio instruments).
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
            ToolKind::WatercolorFilbert => Self::WatercolorFilbert,
            ToolKind::WatercolorFan => Self::WatercolorFan,
            ToolKind::WatercolorDryBristle => Self::WatercolorDryBristle,
            ToolKind::WatercolorSplatter => Self::WatercolorSplatter,
            ToolKind::GouacheOpaque => Self::GouacheOpaque,
            ToolKind::SumiCalligraphy => Self::SumiCalligraphy,
            ToolKind::DipPenInk => Self::DipPenInk,
            ToolKind::WillowCharcoal => Self::WillowCharcoal,
        }
    }
}

/// Interactive tool mode for the 512x512 sculpted ceramic mixing table.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppMixingTrayMode {
    MixBrush = 0,
    WaterDropper = 1,
    CleanWipe = 2,
    SampleOnly = 3,
}

impl From<AvppMixingTrayMode> for MixingTrayToolMode {
    fn from(value: AvppMixingTrayMode) -> Self {
        MixingTrayToolMode::from_u32(value as u32)
    }
}

impl From<MixingTrayToolMode> for AvppMixingTrayMode {
    fn from(value: MixingTrayToolMode) -> Self {
        match value {
            MixingTrayToolMode::MixBrush => Self::MixBrush,
            MixingTrayToolMode::WaterDropper => Self::WaterDropper,
            MixingTrayToolMode::CleanWipe => Self::CleanWipe,
            MixingTrayToolMode::SampleOnly => Self::SampleOnly,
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

/// Curated cotton paper support kind for C ABI (Issue #7).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppSupportKind {
    ColdPressCotton = 0,
    RoughCotton = 1,
    HotPressCotton = 2,
    WarmCreamCotton = 3,
}

impl From<AvppSupportKind> for SupportKind {
    fn from(value: AvppSupportKind) -> Self {
        SupportKind::from_u32(value as u32)
    }
}

impl From<SupportKind> for AvppSupportKind {
    fn from(value: SupportKind) -> Self {
        match value {
            SupportKind::ColdPressCotton => Self::ColdPressCotton,
            SupportKind::RoughCotton => Self::RoughCotton,
            SupportKind::HotPressCotton => Self::HotPressCotton,
            SupportKind::WarmCreamCotton => Self::WarmCreamCotton,
        }
    }
}

/// Neutral studio desk surround theme for C ABI.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppStudioTheme {
    LightStone = 0,
    DarkNeutral = 1,
}

impl From<AvppStudioTheme> for StudioTheme {
    fn from(value: AvppStudioTheme) -> Self {
        StudioTheme::from_u32(value as u32)
    }
}

impl From<StudioTheme> for AvppStudioTheme {
    fn from(value: StudioTheme) -> Self {
        match value {
            StudioTheme::LightStone => Self::LightStone,
            StudioTheme::DarkNeutral => Self::DarkNeutral,
        }
    }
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
}

impl From<AvppExportFormat> for ExportFormat {
    fn from(value: AvppExportFormat) -> Self {
        ExportFormat::from_u32(value as u32)
    }
}

impl From<ExportFormat> for AvppExportFormat {
    fn from(value: ExportFormat) -> Self {
        match value {
            ExportFormat::Png8DisplayP3 => Self::Png8DisplayP3,
            ExportFormat::Png16DisplayP3 => Self::Png16DisplayP3,
            ExportFormat::Png8Srgb => Self::Png8Srgb,
            ExportFormat::JpegDisplayP3 => Self::JpegDisplayP3,
            ExportFormat::JpegSrgb => Self::JpegSrgb,
        }
    }
}

/// Discreet 3-level optical covering level for custom `+` pigments (Issue #9).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppCustomOpacityLevel {
    Transparent = 0,
    SemiOpaque = 1,
    Opaque = 2,
}

impl From<AvppCustomOpacityLevel> for CustomOpacityLevel {
    fn from(value: AvppCustomOpacityLevel) -> Self {
        CustomOpacityLevel::from_u32(value as u32)
    }
}

impl From<CustomOpacityLevel> for AvppCustomOpacityLevel {
    fn from(value: CustomOpacityLevel) -> Self {
        match value {
            CustomOpacityLevel::Transparent => Self::Transparent,
            CustomOpacityLevel::SemiOpaque => Self::SemiOpaque,
            CustomOpacityLevel::Opaque => Self::Opaque,
        }
    }
}

/// Curated factory pigment set selector for C ABI (Issue #7).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppPigmentSetKind {
    Classic14 = 0,
    LimitedTriad = 1,
    EarthBotanical = 2,
}

impl From<AvppPigmentSetKind> for PigmentSetKind {
    fn from(value: AvppPigmentSetKind) -> Self {
        PigmentSetKind::from_u32(value as u32)
    }
}

impl From<PigmentSetKind> for AvppPigmentSetKind {
    fn from(value: PigmentSetKind) -> Self {
        match value {
            PigmentSetKind::Classic14 => Self::Classic14,
            PigmentSetKind::LimitedTriad => Self::LimitedTriad,
            PigmentSetKind::EarthBotanical => Self::EarthBotanical,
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
            safe_insets: ViewportSafeInsets::default(),
        }
    }
}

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

impl From<AvppSafeInsetsC> for ViewportSafeInsets {
    fn from(v: AvppSafeInsetsC) -> Self {
        Self {
            top: sanitize_f32(v.top, 0.0),
            left: sanitize_f32(v.left, 0.0),
            bottom: sanitize_f32(v.bottom, 0.0),
            right: sanitize_f32(v.right, 0.0),
        }
        .sanitized()
    }
}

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

impl From<BrushDynamics> for AvppBrushDynamicsC {
    fn from(d: BrushDynamics) -> Self {
        Self {
            opacity: d.opacity,
            flow: d.flow,
            granulation_boost: d.granulation_boost,
            spacing_scale: d.spacing_scale,
            jitter: d.jitter,
        }
    }
}

impl From<AvppBrushDynamicsC> for BrushDynamics {
    fn from(d: AvppBrushDynamicsC) -> Self {
        Self {
            opacity: sanitize_f32(d.opacity, 1.0),
            flow: sanitize_f32(d.flow, 1.0),
            granulation_boost: sanitize_f32(d.granulation_boost, 0.0),
            spacing_scale: sanitize_f32(d.spacing_scale, 1.0),
            jitter: sanitize_f32(d.jitter, 0.0),
        }
        .sanitized()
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

impl From<EngineTelemetry> for EngineTelemetryC {
    fn from(t: EngineTelemetry) -> Self {
        let [r, g, b] = linear_p3_encode_transfer(t.active_recipe_p3);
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
            layer_count: t.layer_count,
            active_layer_index: t.active_layer_index,
            undo_steps: t.undo_steps,
            redo_steps: t.redo_steps,
            undo_ram_bytes: t.undo_ram_bytes,
            active_recipe_r: r,
            active_recipe_g: g,
            active_recipe_b: b,
            can_undo: t.can_undo,
            can_redo: t.can_redo,
            _pad: [0; 2],
        }
    }
}

/// Optical layer blend mode for C ABI (`Normal`, `MultiplyGlaze`, `ScreenLight`).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppLayerBlendMode {
    Normal = 0,
    MultiplyGlaze = 1,
    ScreenLight = 2,
}

impl From<AvppLayerBlendMode> for LayerBlendMode {
    fn from(v: AvppLayerBlendMode) -> Self {
        LayerBlendMode::from_u32(v as u32)
    }
}

impl From<LayerBlendMode> for AvppLayerBlendMode {
    fn from(v: LayerBlendMode) -> Self {
        match v {
            LayerBlendMode::Normal => Self::Normal,
            LayerBlendMode::MultiplyGlaze => Self::MultiplyGlaze,
            LayerBlendMode::ScreenLight => Self::ScreenLight,
        }
    }
}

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
    pub _pad: [u8; 2],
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
            _pad: [0; 2],
            name: [0; 64],
        }
    }
}

impl From<LayerInfo> for AvppLayerInfoC {
    fn from(info: LayerInfo) -> Self {
        Self {
            id: info.id,
            opacity: sanitize_f32(info.opacity, 1.0).clamp(0.0, 1.0),
            wet_state: info.wet_state as u32,
            visible: info.visible,
            locked: info.locked,
            has_graphite: info.has_graphite,
            has_paint: info.has_paint,
            valid: true,
            blend_mode: info.blend_mode as u8,
            _pad: [0; 2],
            name: write_utf8_fixed(&info.name),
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

impl From<PigmentRecipe> for AvppRecipeC {
    fn from(recipe: PigmentRecipe) -> Self {
        let mut slots = [0.0f32; MAX_PIGMENT_SLOTS];
        for (dst, &src) in slots.iter_mut().zip(recipe.slots.iter()) {
            *dst = sanitize_f32(src, 0.0).max(0.0);
        }
        Self {
            slots,
            water: sanitize_f32(recipe.water, 0.65).clamp(0.0, 1.0),
            load: sanitize_f32(recipe.load, 0.72).clamp(0.0, 1.0),
        }
    }
}

impl From<AvppRecipeC> for PigmentRecipe {
    fn from(recipe: AvppRecipeC) -> Self {
        let mut slots = [0.0f32; MAX_PIGMENT_SLOTS];
        for (dst, &src) in slots.iter_mut().zip(recipe.slots.iter()) {
            *dst = sanitize_f32(src, 0.0).max(0.0);
        }
        Self {
            slots,
            water: sanitize_f32(recipe.water, 0.65).clamp(0.0, 1.0),
            load: sanitize_f32(recipe.load, 0.72).clamp(0.0, 1.0),
        }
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

impl From<SampledRecipeResult> for AvppSampledRecipeC {
    fn from(sampled: SampledRecipeResult) -> Self {
        let [r, g, b] = linear_p3_encode_transfer(sampled.preview_p3);
        Self {
            recipe: AvppRecipeC::from(sampled.recipe),
            preview_r: r,
            preview_g: g,
            preview_b: b,
            perceptual_delta: sanitize_f32(sampled.perceptual_delta, 0.0).max(0.0),
            exact_wet_sample: sampled.exact_wet_sample,
            used_custom_fallback: sampled.used_custom_fallback,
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
fn decode_srgb_transfer_channel(value: f32) -> f32 {
    let x = sanitize_f32(value, 0.0).clamp(0.0, 1.0);
    if x <= 0.04045 {
        x / 12.92
    } else {
        ((x + 0.055) / 1.055).powf(2.4)
    }
}

#[inline]
fn decode_p3_transfer_to_linear(r: f32, g: f32, b: f32) -> ColorP3 {
    ColorP3 {
        r: decode_srgb_transfer_channel(r),
        g: decode_srgb_transfer_channel(g),
        b: decode_srgb_transfer_channel(b),
    }
}

fn write_utf8_fixed<const N: usize>(src: &str) -> [u8; N] {
    let mut buf = [0u8; N];
    if N <= 1 {
        return buf;
    }
    let max_bytes = N - 1;
    let mut end = src.len().min(max_bytes);
    while end > 0 && !src.is_char_boundary(end) {
        end -= 1;
    }
    buf[..end].copy_from_slice(&src.as_bytes()[..end]);
    buf[end] = 0;
    buf
}

unsafe fn read_c_str_lossy<'a>(ptr: *const c_char) -> Option<Cow<'a, str>> {
    if ptr.is_null() {
        return None;
    }
    Some(CStr::from_ptr(ptr).to_string_lossy())
}

#[cfg(unix)]
unsafe fn read_c_path(ptr: *const c_char) -> Option<PathBuf> {
    use std::ffi::OsStr;
    use std::os::unix::ffi::OsStrExt;
    if ptr.is_null() {
        return None;
    }
    let bytes = CStr::from_ptr(ptr).to_bytes();
    if bytes.is_empty() {
        return None;
    }
    Some(PathBuf::from(OsStr::from_bytes(bytes)))
}

#[cfg(not(unix))]
unsafe fn read_c_path(ptr: *const c_char) -> Option<PathBuf> {
    let s = read_c_str_lossy(ptr)?;
    if s.is_empty() {
        return None;
    }
    Some(PathBuf::from(s.as_ref()))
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

/// Switch canvas resolution preset (`2K`, `4K`, `A4`, `3:2`).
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

/// Query static metadata for one of the 14 traditional factory pigments (`index` in `0..14`).
#[no_mangle]
pub extern "C" fn engine_get_pigment_meta(index: u32) -> AvppPigmentMetaC {
    ffi_guard(
        "engine_get_pigment_meta",
        AvppPigmentMetaC::default(),
        || {
            let catalog = PigmentCatalog::v1_full();
            let all = catalog.all_pigments();
            let Some(profile) = all.get(index as usize) else {
                return AvppPigmentMetaC::default();
            };
            let [r, g, b] = linear_p3_encode_transfer(profile.preview_p3);
            AvppPigmentMetaC {
                id: profile.id as u32,
                preview_r: r,
                preview_g: g,
                preview_b: b,
                granulation: profile.granulation,
                staining: profile.staining,
                transparency: profile.transparency,
                valid: true,
                _pad: [0; 3],
                name: write_utf8_fixed(profile.name),
                code: write_utf8_fixed(profile.code),
            }
        },
    )
}

/// Set the full 16-slot active pigment recipe, water ratio, and pigment load.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_pigment_recipe(engine: *mut AvppEngine, recipe: AvppRecipeC) {
    ffi_guard("engine_set_pigment_recipe", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.set_pigment_recipe(PigmentRecipe::from(recipe));
        }
    });
}

/// Query the active 16-slot pigment recipe.
///
/// # Safety
/// `engine` must be null or a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_get_pigment_recipe(engine: *const AvppEngine) -> AvppRecipeC {
    ffi_guard(
        "engine_get_pigment_recipe",
        AvppRecipeC::default(),
        || match engine.as_ref() {
            Some(eng) => AvppRecipeC::from(eng.inner.active_recipe()),
            None => AvppRecipeC::default(),
        },
    )
}

/// Define a custom `+` pigment in slot `14` or `15` from transfer-encoded Display P3 RGB `[0..1]`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`, and `name_utf8` must be null or a valid
/// null-terminated C string.
#[no_mangle]
pub unsafe extern "C" fn engine_set_custom_pigment(
    engine: *mut AvppEngine,
    slot: u32,
    r: f32,
    g: f32,
    b: f32,
    opacity: AvppCustomOpacityLevel,
    name_utf8: *const c_char,
) -> bool {
    ffi_guard("engine_set_custom_pigment", false, || {
        let Some(eng) = engine.as_mut() else {
            return false;
        };
        if !(14..16).contains(&slot) {
            return false;
        }
        let color_p3 = decode_p3_transfer_to_linear(r, g, b);
        let name = read_c_str_lossy(name_utf8)
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(Cow::Borrowed("Personalizado"));
        match eng.inner.set_custom_pigment(
            slot as usize,
            color_p3,
            CustomOpacityLevel::from(opacity),
            name.as_ref(),
        ) {
            Ok(_) => true,
            Err(err) => {
                log::warn!("engine_set_custom_pigment failed: {err}");
                false
            }
        }
    })
}

/// Rinse the brush in the water jar (clears pigment load to `0`, hydrates cleanly).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_rinse_brush(engine: *mut AvppEngine) {
    ffi_guard("engine_rinse_brush", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.rinse_brush();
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

/// Set custom monotone cubic Bezier pressure spline control points and deadzone.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_pressure_spline(
    engine: *mut AvppEngine,
    p1x: f32,
    p1y: f32,
    p2x: f32,
    p2y: f32,
    deadzone: f32,
) {
    ffi_guard("engine_set_pressure_spline", (), || {
        if let Some(eng) = engine.as_mut() {
            let x1 = sanitize_f32(p1x, 0.33).clamp(0.02, 0.90);
            let y1 = sanitize_f32(p1y, 0.33).clamp(0.0, 1.0);
            let x2 = sanitize_f32(p2x, 0.66).clamp(x1 + 0.02, 0.98);
            let y2 = sanitize_f32(p2y, 0.66).clamp(0.0, 1.0);
            let dz = sanitize_f32(deadzone, 0.02).clamp(0.0, 0.20);
            eng.inner.set_pressure_spline(x1, y1, x2, y2, dz);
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

/// Set continuous evaporation speed multiplier in `[0.4, 2.5]`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_drying_speed(engine: *mut AvppEngine, speed: f32) {
    ffi_guard("engine_set_drying_speed", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner
                .set_drying_speed(sanitize_f32(speed, 1.0).clamp(0.4, 2.5));
        }
    });
}

/// Set neutral studio desk surround theme (`LightStone` / `DarkNeutral`).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_studio_theme(engine: *mut AvppEngine, theme: AvppStudioTheme) {
    ffi_guard("engine_set_studio_theme", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.set_studio_theme(StudioTheme::from(theme));
        }
    });
}

/// Switch physical cotton paper support and paper warmth (`0.0..1.0`).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_support(
    engine: *mut AvppEngine,
    kind: AvppSupportKind,
    warmth: f32,
) {
    ffi_guard("engine_set_support", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.set_support(
                SupportKind::from(kind),
                sanitize_f32(warmth, 0.35).clamp(0.0, 1.0),
            );
        }
    });
}

/// Query the active physical paper support kind.
///
/// # Safety
/// `engine` must be null or a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_get_support_kind(engine: *const AvppEngine) -> AvppSupportKind {
    ffi_guard(
        "engine_get_support_kind",
        AvppSupportKind::ColdPressCotton,
        || match engine.as_ref() {
            Some(eng) => AvppSupportKind::from(eng.inner.support_kind()),
            None => AvppSupportKind::ColdPressCotton,
        },
    )
}

/// Query the active paper warmth in `[0.0, 1.0]`.
///
/// # Safety
/// `engine` must be null or a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_get_support_warmth(engine: *const AvppEngine) -> f32 {
    ffi_guard("engine_get_support_warmth", 0.35, || {
        match engine.as_ref() {
            Some(eng) => sanitize_f32(eng.inner.support_warmth(), 0.35).clamp(0.0, 1.0),
            None => 0.35,
        }
    })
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

/// Clear all wet and dry paint on the active layer/sheet.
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

// ---- Multi-layer wet/dry API (ADR-0003 & Issue #12) ----

/// Return the current number of layers in the document.
///
/// # Safety
/// `engine` must be null or a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_layer_count(engine: *const AvppEngine) -> u32 {
    ffi_guard("engine_layer_count", 0, || match engine.as_ref() {
        Some(eng) => eng.inner.layer_count() as u32,
        None => 0,
    })
}

/// Return the active layer index (`0` = bottom layer).
///
/// # Safety
/// `engine` must be null or a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_active_layer_index(engine: *const AvppEngine) -> u32 {
    ffi_guard("engine_active_layer_index", 0, || match engine.as_ref() {
        Some(eng) => eng.inner.active_layer_index() as u32,
        None => 0,
    })
}

/// Query metadata for layer at `index`. Returns `valid = false` if out of bounds or `engine` is null.
///
/// # Safety
/// `engine` must be null or a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_get_layer_info(
    engine: *const AvppEngine,
    index: u32,
) -> AvppLayerInfoC {
    ffi_guard("engine_get_layer_info", AvppLayerInfoC::default(), || {
        let Some(eng) = engine.as_ref() else {
            return AvppLayerInfoC::default();
        };
        match eng.inner.layer_info(index as usize) {
            Some(info) => AvppLayerInfoC::from(info),
            None => AvppLayerInfoC::default(),
        }
    })
}

/// Add a new layer above the active layer. Returns the new layer index, or `u32::MAX` if `engine` is null.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`, and `name_utf8` must be null or a valid C string.
#[no_mangle]
pub unsafe extern "C" fn engine_add_layer(
    engine: *mut AvppEngine,
    name_utf8: *const c_char,
) -> u32 {
    ffi_guard("engine_add_layer", u32::MAX, || {
        let Some(eng) = engine.as_mut() else {
            return u32::MAX;
        };
        let name = read_c_str_lossy(name_utf8)
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(Cow::Borrowed("Nueva capa"));
        eng.inner.add_layer(name.as_ref()) as u32
    })
}

/// Duplicate layer at `index`. Returns new layer index (`>= 0`) or `-1` on failure.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_duplicate_layer(engine: *mut AvppEngine, index: u32) -> i32 {
    ffi_guard("engine_duplicate_layer", -1, || {
        let Some(eng) = engine.as_mut() else {
            return -1;
        };
        match eng.inner.duplicate_layer(index as usize) {
            Some(new_idx) => i32::try_from(new_idx).unwrap_or(-1),
            None => -1,
        }
    })
}

/// Delete layer at `index`. Returns `true` if removed.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_delete_layer(engine: *mut AvppEngine, index: u32) -> bool {
    ffi_guard("engine_delete_layer", false, || match engine.as_mut() {
        Some(eng) => eng.inner.delete_layer(index as usize),
        None => false,
    })
}

/// Select layer at `index` as the sole active simulation layer (ADR-0003).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_select_layer(engine: *mut AvppEngine, index: u32) -> bool {
    ffi_guard("engine_select_layer", false, || match engine.as_mut() {
        Some(eng) => eng.inner.select_layer(index as usize),
        None => false,
    })
}

/// Move a layer from `from_index` to `to_index`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_move_layer(
    engine: *mut AvppEngine,
    from_index: u32,
    to_index: u32,
) -> bool {
    ffi_guard("engine_move_layer", false, || match engine.as_mut() {
        Some(eng) => eng.inner.move_layer(from_index as usize, to_index as usize),
        None => false,
    })
}

/// Set layer visibility flag.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_layer_visibility(
    engine: *mut AvppEngine,
    index: u32,
    visible: bool,
) {
    ffi_guard("engine_set_layer_visibility", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.set_layer_visibility(index as usize, visible);
        }
    });
}

/// Set layer Kubelka optical glaze intensity in `[0.0, 1.0]`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_layer_opacity(
    engine: *mut AvppEngine,
    index: u32,
    opacity: f32,
) {
    ffi_guard("engine_set_layer_opacity", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner
                .set_layer_opacity(index as usize, sanitize_f32(opacity, 1.0).clamp(0.0, 1.0));
        }
    });
}

/// Lock or unlock layer at `index` against further strokes.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_layer_locked(
    engine: *mut AvppEngine,
    index: u32,
    locked: bool,
) {
    ffi_guard("engine_set_layer_locked", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.set_layer_locked(index as usize, locked);
        }
    });
}

/// Rename layer at `index`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`, and `name_utf8` must be null or a valid C string.
#[no_mangle]
pub unsafe extern "C" fn engine_rename_layer(
    engine: *mut AvppEngine,
    index: u32,
    name_utf8: *const c_char,
) {
    ffi_guard("engine_rename_layer", (), || {
        let Some(eng) = engine.as_mut() else {
            return;
        };
        if let Some(name) = read_c_str_lossy(name_utf8) {
            let trimmed = name.trim();
            if !trimmed.is_empty() {
                eng.inner.rename_layer(index as usize, trimmed);
            }
        }
    });
}

/// Merge layer at `index` down onto `index - 1` (automatically executes instant dry if wet per ADR-0003).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_merge_layer_down(engine: *mut AvppEngine, index: u32) -> bool {
    ffi_guard("engine_merge_layer_down", false, || match engine.as_mut() {
        Some(eng) => eng.inner.merge_layer_down(index as usize),
        None => false,
    })
}

// ---- Ceramic Mixing Tray & Physical Sampling API (Issue #7 & #9) ----

/// Stroke on the 512x512 ceramic mixing tray using tray pixel coordinates in `[0.0, 512.0]`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_stroke_mixing_tray(
    engine: *mut AvppEngine,
    x: f32,
    y: f32,
    prev_x: f32,
    prev_y: f32,
    pressure: f32,
    is_start: bool,
) {
    ffi_guard("engine_stroke_mixing_tray", (), || {
        if let Some(eng) = engine.as_mut() {
            let cx = sanitize_f32(x, 256.0).clamp(0.0, 512.0);
            let cy = sanitize_f32(y, 256.0).clamp(0.0, 512.0);
            let px = sanitize_f32(prev_x, cx).clamp(0.0, 512.0);
            let py = sanitize_f32(prev_y, cy).clamp(0.0, 512.0);
            let p = sanitize_f32(pressure, 0.6).clamp(0.0, 1.0);
            eng.inner.stroke_mixing_tray(cx, cy, px, py, p, is_start);
        }
    });
}

/// Stroke the 512x512 sculpted porcelain mixing tray with an explicit interactive mode
/// (`MixBrush`, `WaterDropper`, `CleanWipe`, or `SampleOnly`).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_stroke_mixing_tray_mode(
    engine: *mut AvppEngine,
    x: f32,
    y: f32,
    prev_x: f32,
    prev_y: f32,
    pressure: f32,
    is_start: bool,
    mode: AvppMixingTrayMode,
) {
    ffi_guard("engine_stroke_mixing_tray_mode", (), || {
        if let Some(eng) = engine.as_mut() {
            let cx = sanitize_f32(x, 256.0).clamp(0.0, 512.0);
            let cy = sanitize_f32(y, 256.0).clamp(0.0, 512.0);
            let px = sanitize_f32(prev_x, cx).clamp(0.0, 512.0);
            let py = sanitize_f32(prev_y, cy).clamp(0.0, 512.0);
            let p = sanitize_f32(pressure, 0.6).clamp(0.0, 1.0);
            eng.inner
                .stroke_mixing_tray_with_mode(cx, cy, px, py, p, is_start, mode.into());
        }
    });
}

/// Set safe viewport margins (in logical points) reserved by floating studio chrome.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_viewport_safe_insets(
    engine: *mut AvppEngine,
    insets: AvppSafeInsetsC,
) {
    ffi_guard("engine_set_viewport_safe_insets", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.set_viewport_safe_insets(insets.into());
        }
    });
}

/// Update active brush dynamics (opacity/body, flow, granulation boost, spacing scale, jitter).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_brush_dynamics(
    engine: *mut AvppEngine,
    dynamics: AvppBrushDynamicsC,
) {
    ffi_guard("engine_set_brush_dynamics", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.set_brush_dynamics(dynamics.into());
        }
    });
}

/// Query active brush dynamics.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_get_brush_dynamics(
    engine: *const AvppEngine,
) -> AvppBrushDynamicsC {
    ffi_guard(
        "engine_get_brush_dynamics",
        AvppBrushDynamicsC::default(),
        || {
            engine
                .as_ref()
                .map(|eng| AvppBrushDynamicsC::from(eng.inner.brush_dynamics()))
                .unwrap_or_default()
        },
    )
}

/// Return the native Retina pixel width/height (`672`) of the sculpted porcelain mixing tray texture.
#[no_mangle]
pub extern "C" fn engine_mixing_tray_size() -> u32 {
    WatercolorEngine::mixing_tray_dimension()
}

/// Return the exact normalized mixing tray brush radius (`radius / tray_width`) matching WGSL.
#[no_mangle]
pub extern "C" fn engine_mixing_tray_brush_radius_norm(
    pressure: f32,
    mode: AvppMixingTrayMode,
) -> f32 {
    WatercolorEngine::mixing_tray_brush_radius_norm(sanitize_f32(pressure, 0.68), mode.into())
}

/// Deposit a fresh luminous dollop of pigment `slot (0..15)` directly into a porcelain mixing well
/// at logical coordinate `(x, y)` in `[0.0, 512.0]`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_deposit_pigment_on_tray(
    engine: *mut AvppEngine,
    slot: u32,
    x: f32,
    y: f32,
    water: f32,
    load: f32,
) {
    ffi_guard("engine_deposit_pigment_on_tray", (), || {
        if let Some(eng) = engine.as_mut() {
            let cx = sanitize_f32(x, 256.0).clamp(0.0, 512.0);
            let cy = sanitize_f32(y, 256.0).clamp(0.0, 512.0);
            let w = sanitize_f32(water, 0.65).clamp(0.05, 1.0);
            let l = sanitize_f32(load, 0.80).clamp(0.10, 1.0);
            eng.inner.deposit_pigment_on_mixing_tray(slot, cx, cy, w, l);
        }
    });
}

/// Write exact logical `[0..512]` `(x, y)` centers for all 5 sculpted porcelain mixing wells
/// (`[x0, y0, x1, y1, ..., x4, y4]`) into `out_xy` (at least `max_wells * 2` floats).
/// Returns the number of wells written (5 when `out_xy` is non-null and `max_wells >= 5`, or 5 total count if `out_xy` is null).
///
/// # Safety
/// If `out_xy` is non-null, it must point to at least `max_wells * 2` writable `f32` values.
#[no_mangle]
pub unsafe extern "C" fn engine_mixing_tray_well_centers(out_xy: *mut f32, max_wells: u32) -> u32 {
    ffi_guard("engine_mixing_tray_well_centers", 0, || {
        let centers = WatercolorEngine::mixing_tray_well_centers();
        if out_xy.is_null() {
            return centers.len() as u32;
        }
        let n = (max_wells as usize).min(centers.len());
        let dst = slice::from_raw_parts_mut(out_xy, n * 2);
        for (i, c) in centers.iter().take(n).enumerate() {
            dst[i * 2] = c[0];
            dst[i * 2 + 1] = c[1];
        }
        n as u32
    })
}

/// Snap any logical `[0..512]` mixing tray coordinate cleanly inside the nearest porcelain well,
/// returning `well_id` (`0..=4`) and writing the snapped `(x, y)` to `out_x` / `out_y`.
///
/// # Safety
/// `out_x` and `out_y`, when non-null, must be valid writable `f32` pointers.
#[no_mangle]
pub unsafe extern "C" fn engine_mixing_tray_snap_point(
    x: f32,
    y: f32,
    out_x: *mut f32,
    out_y: *mut f32,
) -> u32 {
    ffi_guard("engine_mixing_tray_snap_point", 0, || {
        let ([sx, sy], well_id) = WatercolorEngine::snap_mixing_tray_point(
            sanitize_f32(x, 256.0),
            sanitize_f32(y, 256.0),
        );
        if !out_x.is_null() {
            *out_x = sx;
        }
        if !out_y.is_null() {
            *out_y = sy;
        }
        well_id
    })
}

/// Commit an in-progress mixing tray stroke into the document Undo history.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_commit_mixing_tray_stroke(engine: *mut AvppEngine) {
    ffi_guard("engine_commit_mixing_tray_stroke", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.commit_mixing_tray_stroke();
        }
    });
}

/// Set the optical blend mode (`Normal`, `MultiplyGlaze`, `ScreenLight`) of layer `index`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_layer_blend_mode(
    engine: *mut AvppEngine,
    index: u32,
    mode: AvppLayerBlendMode,
) -> bool {
    ffi_guard("engine_set_layer_blend_mode", false, || {
        engine
            .as_mut()
            .is_some_and(|eng| eng.inner.set_layer_blend_mode(index as usize, mode.into()))
    })
}

/// Render an authentic GPU real-media stroke preview strip (`width * height * 4` RGBA8 bytes)
/// for any of the 18 studio brushes on natural cotton paper.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`, and `out_buf` must point to at least
/// `buf_len` writable bytes (`buf_len >= width * height * 4`).
#[no_mangle]
pub unsafe extern "C" fn engine_render_brush_preview_rgba8(
    engine: *mut AvppEngine,
    tool: AvppToolKind,
    width: u32,
    height: u32,
    out_buf: *mut u8,
    buf_len: usize,
) -> bool {
    ffi_guard("engine_render_brush_preview_rgba8", false, || {
        let Some(eng) = engine.as_ref() else {
            return false;
        };
        let w = width.clamp(64, 512);
        let h = height.clamp(24, 256);
        let expected = (w as usize) * (h as usize) * 4;
        if out_buf.is_null() || buf_len < expected {
            return false;
        }
        match eng.inner.render_brush_preview_rgba8(tool.into(), w, h) {
            Ok(bytes) if bytes.len() == expected => {
                let dst = slice::from_raw_parts_mut(out_buf, expected);
                dst.copy_from_slice(&bytes);
                true
            }
            Ok(bytes) => {
                log::warn!(
                    "engine_render_brush_preview_rgba8 unexpected byte length: {} (expected {})",
                    bytes.len(),
                    expected
                );
                false
            }
            Err(err) => {
                log::warn!("engine_render_brush_preview_rgba8 failed: {err}");
                false
            }
        }
    })
}

/// Sample the physical pigment recipe from tray pixel coordinates `[0.0, 512.0]` on the mixing tray.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_sample_mixing_tray(
    engine: *mut AvppEngine,
    x: f32,
    y: f32,
) -> AvppRecipeC {
    ffi_guard("engine_sample_mixing_tray", AvppRecipeC::default(), || {
        let Some(eng) = engine.as_mut() else {
            return AvppRecipeC::default();
        };
        let cx = sanitize_f32(x, 256.0).clamp(0.0, 512.0);
        let cy = sanitize_f32(y, 256.0).clamp(0.0, 512.0);
        AvppRecipeC::from(eng.inner.sample_mixing_tray(cx, cy))
    })
}

/// Wipe the ceramic mixing tray clean.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_clear_mixing_tray(engine: *mut AvppEngine) {
    ffi_guard("engine_clear_mixing_tray", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.inner.clear_mixing_tray();
        }
    });
}

/// Render the 512x512 ceramic mixing tray into a caller-allocated RGBA8 buffer (`512 * 512 * 4` bytes).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`, and `out_buf` must point to at least `buf_len`
/// writable bytes (`buf_len >= 512 * 512 * 4`).
#[no_mangle]
pub unsafe extern "C" fn engine_render_mixing_tray_rgba8(
    engine: *mut AvppEngine,
    out_buf: *mut u8,
    buf_len: usize,
) -> bool {
    ffi_guard("engine_render_mixing_tray_rgba8", false, || {
        let Some(eng) = engine.as_mut() else {
            return false;
        };
        if out_buf.is_null() || buf_len < MIXING_TRAY_RGBA8_BYTES {
            return false;
        }
        match eng.inner.render_mixing_tray_rgba8() {
            Ok(bytes) if bytes.len() == MIXING_TRAY_RGBA8_BYTES => {
                let dst = slice::from_raw_parts_mut(out_buf, MIXING_TRAY_RGBA8_BYTES);
                dst.copy_from_slice(&bytes);
                true
            }
            Ok(bytes) => {
                log::warn!(
                    "engine_render_mixing_tray_rgba8 unexpected byte length: {}",
                    bytes.len()
                );
                false
            }
            Err(err) => {
                log::warn!("engine_render_mixing_tray_rgba8 failed: {err}");
                false
            }
        }
    })
}

/// Perform physical sampling (`I`) at canvas coordinates `(x, y)` in pixels.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_sample_canvas_physical(
    engine: *mut AvppEngine,
    x: f32,
    y: f32,
) -> AvppSampledRecipeC {
    ffi_guard(
        "engine_sample_canvas_physical",
        AvppSampledRecipeC::default(),
        || {
            let Some(eng) = engine.as_mut() else {
                return AvppSampledRecipeC::default();
            };
            let cx = sanitize_f32(x, 0.0).max(0.0);
            let cy = sanitize_f32(y, 0.0).max(0.0);
            AvppSampledRecipeC::from(eng.inner.sample_canvas_physical(cx, cy))
        },
    )
}

// ---- Undo / Redo & Native .avpp Document / Export API (ADR-0006) ----

/// Undo the last discrete artist action. Returns `true` if state changed.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_undo(engine: *mut AvppEngine) -> bool {
    ffi_guard("engine_undo", false, || match engine.as_mut() {
        Some(eng) => eng.inner.undo(),
        None => false,
    })
}

/// Redo the last undone artist action. Returns `true` if state changed.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_redo(engine: *mut AvppEngine) -> bool {
    ffi_guard("engine_redo", false, || match engine.as_mut() {
        Some(eng) => eng.inner.redo(),
        None => false,
    })
}

/// Create a fresh document sheet with the chosen canvas preset, paper support, and warmth.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_new_document(
    engine: *mut AvppEngine,
    preset: AvppCanvasPreset,
    support: AvppSupportKind,
    warmth: f32,
) {
    ffi_guard("engine_new_document", (), || {
        if let Some(eng) = engine.as_mut() {
            eng.scratch_samples.clear();
            eng.inner.new_document(
                CanvasSizePreset::from(preset),
                SupportKind::from(support),
                sanitize_f32(warmth, 0.35).clamp(0.0, 1.0),
            );
        }
    });
}

/// Save the full physical document as a native `.avpp` archive at `path_utf8`.
///
/// # Safety
/// `engine` must be valid and `path_utf8` must be null or a valid null-terminated UTF-8 path.
#[no_mangle]
pub unsafe extern "C" fn engine_save_avpp(
    engine: *mut AvppEngine,
    path_utf8: *const c_char,
) -> bool {
    ffi_guard("engine_save_avpp", false, || {
        let Some(eng) = engine.as_mut() else {
            return false;
        };
        let Some(path) = read_c_path(path_utf8) else {
            return false;
        };
        match eng.inner.save_avpp(&path) {
            Ok(()) => true,
            Err(err) => {
                log::warn!("engine_save_avpp failed for `{}`: {err}", path.display());
                false
            }
        }
    })
}

/// Load a native `.avpp` archive from `path_utf8`, restoring layers, support, and mixing tray.
///
/// # Safety
/// `engine` must be valid and `path_utf8` must be null or a valid null-terminated UTF-8 path.
#[no_mangle]
pub unsafe extern "C" fn engine_load_avpp(
    engine: *mut AvppEngine,
    path_utf8: *const c_char,
) -> bool {
    ffi_guard("engine_load_avpp", false, || {
        let Some(eng) = engine.as_mut() else {
            return false;
        };
        let Some(path) = read_c_path(path_utf8) else {
            return false;
        };
        match eng.inner.load_avpp(&path) {
            Ok(()) => true,
            Err(err) => {
                log::warn!("engine_load_avpp failed for `{}`: {err}", path.display());
                false
            }
        }
    })
}

/// Export the composed painting with paper grain to PNG (8/16-bit) or JPEG in Display P3 / sRGB.
///
/// # Safety
/// `engine` must be valid and `path_utf8` must be null or a valid null-terminated UTF-8 path.
#[no_mangle]
pub unsafe extern "C" fn engine_export_image(
    engine: *mut AvppEngine,
    path_utf8: *const c_char,
    format: AvppExportFormat,
) -> bool {
    ffi_guard("engine_export_image", false, || {
        let Some(eng) = engine.as_mut() else {
            return false;
        };
        let Some(path) = read_c_path(path_utf8) else {
            return false;
        };
        match eng.inner.export_image(&path, ExportFormat::from(format)) {
            Ok(()) => true,
            Err(err) => {
                log::warn!("engine_export_image failed for `{}`: {err}", path.display());
                false
            }
        }
    })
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
    use std::ffi::CString;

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

        assert_eq!(size_of::<EngineTelemetryC>(), 88);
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
        assert_eq!(offset_of!(EngineTelemetryC, layer_count), 48);
        assert_eq!(offset_of!(EngineTelemetryC, active_layer_index), 52);
        assert_eq!(offset_of!(EngineTelemetryC, undo_steps), 56);
        assert_eq!(offset_of!(EngineTelemetryC, redo_steps), 60);
        assert_eq!(offset_of!(EngineTelemetryC, undo_ram_bytes), 64);
        assert_eq!(offset_of!(EngineTelemetryC, active_recipe_r), 72);
        assert_eq!(offset_of!(EngineTelemetryC, active_recipe_g), 76);
        assert_eq!(offset_of!(EngineTelemetryC, active_recipe_b), 80);
        assert_eq!(offset_of!(EngineTelemetryC, can_undo), 84);
        assert_eq!(offset_of!(EngineTelemetryC, can_redo), 85);

        assert_eq!(size_of::<AvppLayerInfoC>(), 88);
        assert_eq!(align_of::<AvppLayerInfoC>(), 8);
        assert_eq!(offset_of!(AvppLayerInfoC, id), 0);
        assert_eq!(offset_of!(AvppLayerInfoC, opacity), 8);
        assert_eq!(offset_of!(AvppLayerInfoC, wet_state), 12);
        assert_eq!(offset_of!(AvppLayerInfoC, visible), 16);
        assert_eq!(offset_of!(AvppLayerInfoC, locked), 17);
        assert_eq!(offset_of!(AvppLayerInfoC, has_graphite), 18);
        assert_eq!(offset_of!(AvppLayerInfoC, has_paint), 19);
        assert_eq!(offset_of!(AvppLayerInfoC, valid), 20);
        assert_eq!(offset_of!(AvppLayerInfoC, blend_mode), 21);
        assert_eq!(offset_of!(AvppLayerInfoC, name), 24);

        assert_eq!(size_of::<AvppRecipeC>(), 72);
        assert_eq!(align_of::<AvppRecipeC>(), 4);
        assert_eq!(offset_of!(AvppRecipeC, slots), 0);
        assert_eq!(offset_of!(AvppRecipeC, water), 64);
        assert_eq!(offset_of!(AvppRecipeC, load), 68);

        assert_eq!(size_of::<AvppSampledRecipeC>(), 92);
        assert_eq!(align_of::<AvppSampledRecipeC>(), 4);
        assert_eq!(offset_of!(AvppSampledRecipeC, recipe), 0);
        assert_eq!(offset_of!(AvppSampledRecipeC, preview_r), 72);
        assert_eq!(offset_of!(AvppSampledRecipeC, preview_g), 76);
        assert_eq!(offset_of!(AvppSampledRecipeC, preview_b), 80);
        assert_eq!(offset_of!(AvppSampledRecipeC, perceptual_delta), 84);
        assert_eq!(offset_of!(AvppSampledRecipeC, exact_wet_sample), 88);
        assert_eq!(offset_of!(AvppSampledRecipeC, used_custom_fallback), 89);

        assert_eq!(size_of::<AvppPigmentMetaC>(), 112);
        assert_eq!(align_of::<AvppPigmentMetaC>(), 4);
        assert_eq!(offset_of!(AvppPigmentMetaC, id), 0);
        assert_eq!(offset_of!(AvppPigmentMetaC, preview_r), 4);
        assert_eq!(offset_of!(AvppPigmentMetaC, preview_g), 8);
        assert_eq!(offset_of!(AvppPigmentMetaC, preview_b), 12);
        assert_eq!(offset_of!(AvppPigmentMetaC, granulation), 16);
        assert_eq!(offset_of!(AvppPigmentMetaC, staining), 20);
        assert_eq!(offset_of!(AvppPigmentMetaC, transparency), 24);
        assert_eq!(offset_of!(AvppPigmentMetaC, valid), 28);
        assert_eq!(offset_of!(AvppPigmentMetaC, name), 32);
        assert_eq!(offset_of!(AvppPigmentMetaC, code), 96);

        assert_eq!(size_of::<AvppSafeInsetsC>(), 16);
        assert_eq!(align_of::<AvppSafeInsetsC>(), 4);
        assert_eq!(offset_of!(AvppSafeInsetsC, top), 0);
        assert_eq!(offset_of!(AvppSafeInsetsC, left), 4);
        assert_eq!(offset_of!(AvppSafeInsetsC, bottom), 8);
        assert_eq!(offset_of!(AvppSafeInsetsC, right), 12);

        assert_eq!(size_of::<AvppBrushDynamicsC>(), 20);
        assert_eq!(align_of::<AvppBrushDynamicsC>(), 4);
        assert_eq!(offset_of!(AvppBrushDynamicsC, opacity), 0);
        assert_eq!(offset_of!(AvppBrushDynamicsC, flow), 4);
        assert_eq!(offset_of!(AvppBrushDynamicsC, granulation_boost), 8);
        assert_eq!(offset_of!(AvppBrushDynamicsC, spacing_scale), 12);
        assert_eq!(offset_of!(AvppBrushDynamicsC, jitter), 16);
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
            (AvppToolKind::WatercolorMop, ToolKind::WatercolorMop),
            (AvppToolKind::WatercolorFlat, ToolKind::WatercolorFlat),
            (AvppToolKind::WatercolorLiner, ToolKind::WatercolorLiner),
            (AvppToolKind::Graphite2H, ToolKind::Graphite2H),
            (AvppToolKind::Graphite2B, ToolKind::Graphite2B),
            (AvppToolKind::Graphite6B, ToolKind::Graphite6B),
            (AvppToolKind::KneadedEraser, ToolKind::KneadedEraser),
            (AvppToolKind::WatercolorFilbert, ToolKind::WatercolorFilbert),
            (AvppToolKind::WatercolorFan, ToolKind::WatercolorFan),
            (
                AvppToolKind::WatercolorDryBristle,
                ToolKind::WatercolorDryBristle,
            ),
            (
                AvppToolKind::WatercolorSplatter,
                ToolKind::WatercolorSplatter,
            ),
            (AvppToolKind::GouacheOpaque, ToolKind::GouacheOpaque),
            (AvppToolKind::SumiCalligraphy, ToolKind::SumiCalligraphy),
            (AvppToolKind::DipPenInk, ToolKind::DipPenInk),
            (AvppToolKind::WillowCharcoal, ToolKind::WillowCharcoal),
        ] {
            assert_eq!(ToolKind::from(c_val), r_val);
            assert_eq!(AvppToolKind::from(r_val), c_val);
            assert_eq!(ToolKind::from_u32(c_val as u32), r_val);
        }

        for (c_val, r_val) in [
            (AvppMixingTrayMode::MixBrush, MixingTrayToolMode::MixBrush),
            (
                AvppMixingTrayMode::WaterDropper,
                MixingTrayToolMode::WaterDropper,
            ),
            (AvppMixingTrayMode::CleanWipe, MixingTrayToolMode::CleanWipe),
            (
                AvppMixingTrayMode::SampleOnly,
                MixingTrayToolMode::SampleOnly,
            ),
        ] {
            assert_eq!(MixingTrayToolMode::from(c_val), r_val);
            assert_eq!(AvppMixingTrayMode::from(r_val), c_val);
            assert_eq!(MixingTrayToolMode::from_u32(c_val as u32), r_val);
        }

        for (c_val, r_val) in [
            (AvppPigmentId::UltramarineBlue, PigmentId::UltramarineBlue),
            (AvppPigmentId::IndianYellow, PigmentId::IndianYellow),
            (AvppPigmentId::BurntUmber, PigmentId::BurntUmber),
            (AvppPigmentId::LemonYellow, PigmentId::LemonYellow),
            (AvppPigmentId::YellowOchre, PigmentId::YellowOchre),
            (AvppPigmentId::PyrrolRed, PigmentId::PyrrolRed),
            (AvppPigmentId::AlizarinCrimson, PigmentId::AlizarinCrimson),
            (AvppPigmentId::CobaltBlue, PigmentId::CobaltBlue),
            (AvppPigmentId::PhthaloBlue, PigmentId::PhthaloBlue),
            (AvppPigmentId::ViridianGreen, PigmentId::ViridianGreen),
            (AvppPigmentId::BurntSienna, PigmentId::BurntSienna),
            (AvppPigmentId::PaynesGrey, PigmentId::PaynesGrey),
            (AvppPigmentId::DioxazineViolet, PigmentId::DioxazineViolet),
            (AvppPigmentId::TitaniumWhite, PigmentId::TitaniumWhite),
        ] {
            assert_eq!(PigmentId::from(c_val), r_val);
            assert_eq!(AvppPigmentId::from(r_val), c_val);
        }

        for (c_val, r_val) in [
            (AvppCanvasPreset::Canvas2K, CanvasSizePreset::Canvas2K),
            (AvppCanvasPreset::Canvas4K, CanvasSizePreset::Canvas4K),
            (
                AvppCanvasPreset::CanvasA4Portrait,
                CanvasSizePreset::CanvasA4Portrait,
            ),
            (
                AvppCanvasPreset::CanvasA4Landscape,
                CanvasSizePreset::CanvasA4Landscape,
            ),
            (
                AvppCanvasPreset::Canvas3x2Landscape,
                CanvasSizePreset::Canvas3x2Landscape,
            ),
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

        for (c_val, r_val) in [
            (
                AvppSupportKind::ColdPressCotton,
                SupportKind::ColdPressCotton,
            ),
            (AvppSupportKind::RoughCotton, SupportKind::RoughCotton),
            (AvppSupportKind::HotPressCotton, SupportKind::HotPressCotton),
            (
                AvppSupportKind::WarmCreamCotton,
                SupportKind::WarmCreamCotton,
            ),
        ] {
            assert_eq!(SupportKind::from(c_val), r_val);
            assert_eq!(AvppSupportKind::from(r_val), c_val);
        }

        for (c_val, r_val) in [
            (AvppStudioTheme::LightStone, StudioTheme::LightStone),
            (AvppStudioTheme::DarkNeutral, StudioTheme::DarkNeutral),
        ] {
            assert_eq!(StudioTheme::from(c_val), r_val);
            assert_eq!(AvppStudioTheme::from(r_val), c_val);
        }

        for (c_val, r_val) in [
            (AvppExportFormat::Png8DisplayP3, ExportFormat::Png8DisplayP3),
            (
                AvppExportFormat::Png16DisplayP3,
                ExportFormat::Png16DisplayP3,
            ),
            (AvppExportFormat::Png8Srgb, ExportFormat::Png8Srgb),
            (AvppExportFormat::JpegDisplayP3, ExportFormat::JpegDisplayP3),
            (AvppExportFormat::JpegSrgb, ExportFormat::JpegSrgb),
        ] {
            assert_eq!(ExportFormat::from(c_val), r_val);
            assert_eq!(AvppExportFormat::from(r_val), c_val);
        }

        for (c_val, r_val) in [
            (
                AvppCustomOpacityLevel::Transparent,
                CustomOpacityLevel::Transparent,
            ),
            (
                AvppCustomOpacityLevel::SemiOpaque,
                CustomOpacityLevel::SemiOpaque,
            ),
            (AvppCustomOpacityLevel::Opaque, CustomOpacityLevel::Opaque),
        ] {
            assert_eq!(CustomOpacityLevel::from(c_val), r_val);
            assert_eq!(AvppCustomOpacityLevel::from(r_val), c_val);
        }

        for (c_val, r_val) in [
            (AvppPigmentSetKind::Classic14, PigmentSetKind::Classic14),
            (
                AvppPigmentSetKind::LimitedTriad,
                PigmentSetKind::LimitedTriad,
            ),
            (
                AvppPigmentSetKind::EarthBotanical,
                PigmentSetKind::EarthBotanical,
            ),
        ] {
            assert_eq!(PigmentSetKind::from(c_val), r_val);
            assert_eq!(AvppPigmentSetKind::from(r_val), c_val);
        }

        for (c_val, r_val) in [
            (AvppLayerBlendMode::Normal, LayerBlendMode::Normal),
            (
                AvppLayerBlendMode::MultiplyGlaze,
                LayerBlendMode::MultiplyGlaze,
            ),
            (AvppLayerBlendMode::ScreenLight, LayerBlendMode::ScreenLight),
        ] {
            assert_eq!(LayerBlendMode::from(c_val), r_val);
            assert_eq!(AvppLayerBlendMode::from(r_val), c_val);
        }
    }

    #[test]
    fn utf8_fixed_truncation_preserves_multibyte_boundaries() {
        // Spanish accented string longer than 16 bytes
        let long_spanish =
            "Veladura húmeda de Carmín de Alizarina y Azul Ultramar profundo sobre algodón";
        let buf: [u8; 16] = write_utf8_fixed(long_spanish);
        assert_eq!(buf[15], 0);
        let cstr = CStr::from_bytes_until_nul(&buf).expect("must be nul-terminated");
        let parsed = cstr.to_str().expect("must remain valid UTF-8");
        assert!(!parsed.is_empty());
        assert!(long_spanish.starts_with(parsed));

        let exact_empty: [u8; 8] = write_utf8_fixed("");
        assert_eq!(exact_empty, [0u8; 8]);
    }

    #[test]
    fn pigment_metadata_covers_all_14_pigments_and_rejects_out_of_bounds() {
        for idx in 0..14u32 {
            let meta = engine_get_pigment_meta(idx);
            assert!(meta.valid, "pigment {idx} must be valid");
            assert_eq!(meta.id, idx);
            let name = CStr::from_bytes_until_nul(&meta.name)
                .unwrap()
                .to_str()
                .unwrap();
            let code = CStr::from_bytes_until_nul(&meta.code)
                .unwrap()
                .to_str()
                .unwrap();
            assert!(!name.is_empty());
            assert!(!code.is_empty());
            assert!((0.0..=1.0).contains(&meta.preview_r));
            assert!((0.0..=1.0).contains(&meta.preview_g));
            assert!((0.0..=1.0).contains(&meta.preview_b));
            assert!((0.0..=1.0).contains(&meta.granulation));
            assert!((0.0..=1.0).contains(&meta.staining));
            assert!((0.0..=1.0).contains(&meta.transparency));
        }

        let pb29 = engine_get_pigment_meta(0);
        assert_eq!(
            CStr::from_bytes_until_nul(&pb29.code)
                .unwrap()
                .to_str()
                .unwrap(),
            "PB29"
        );
        assert!(pb29.preview_b > pb29.preview_r);

        let oob = engine_get_pigment_meta(14);
        assert!(!oob.valid);
        let oob2 = engine_get_pigment_meta(999);
        assert!(!oob2.valid);
    }

    #[test]
    fn p3_transfer_encode_decode_roundtrip() {
        let linear = ColorP3 {
            r: 0.12,
            g: 0.45,
            b: 0.82,
        };
        let encoded = linear_p3_encode_transfer(linear);
        let decoded = decode_p3_transfer_to_linear(encoded[0], encoded[1], encoded[2]);
        assert!((decoded.r - linear.r).abs() < 1e-4);
        assert!((decoded.g - linear.g).abs() < 1e-4);
        assert!((decoded.b - linear.b).abs() < 1e-4);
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
            engine_set_pigment_recipe(null_eng, AvppRecipeC::default());
            let _ = engine_get_pigment_recipe(null_eng);
            assert!(!engine_set_custom_pigment(
                null_eng,
                14,
                0.5,
                0.2,
                0.8,
                AvppCustomOpacityLevel::Transparent,
                core::ptr::null()
            ));
            engine_rinse_brush(null_eng);
            engine_set_brush_size(null_eng, 64.0);
            engine_set_brush_water(null_eng, 0.8);
            engine_set_brush_load(null_eng, 0.5);
            engine_set_stabilization(null_eng, AvppStabilizationMode::SmoothCircular);
            engine_set_pressure_preset(null_eng, AvppPressurePreset::Soft);
            engine_set_pressure_spline(null_eng, 0.3, 0.4, 0.7, 0.8, 0.02);
            engine_set_gravity(null_eng, 0.2, 0.4);
            engine_set_drying_paused(null_eng, true);
            engine_set_drying_speed(null_eng, 1.5);
            engine_set_studio_theme(null_eng, AvppStudioTheme::DarkNeutral);
            engine_set_support(null_eng, AvppSupportKind::RoughCotton, 0.5);
            assert_eq!(
                engine_get_support_kind(null_eng),
                AvppSupportKind::ColdPressCotton
            );
            assert!((engine_get_support_warmth(null_eng) - 0.35).abs() < 1e-6);
            engine_set_render_mode(null_eng, AvppRenderMode::MoistureMap);

            assert_eq!(engine_layer_count(null_eng), 0);
            assert_eq!(engine_active_layer_index(null_eng), 0);
            assert!(!engine_get_layer_info(null_eng, 0).valid);
            assert_eq!(engine_add_layer(null_eng, core::ptr::null()), u32::MAX);
            assert_eq!(engine_duplicate_layer(null_eng, 0), -1);
            assert!(!engine_delete_layer(null_eng, 0));
            assert!(!engine_select_layer(null_eng, 0));
            assert!(!engine_move_layer(null_eng, 0, 1));
            engine_set_layer_visibility(null_eng, 0, false);
            engine_set_layer_opacity(null_eng, 0, 0.5);
            engine_set_layer_locked(null_eng, 0, true);
            assert!(!engine_set_layer_blend_mode(
                null_eng,
                0,
                AvppLayerBlendMode::MultiplyGlaze
            ));
            engine_rename_layer(null_eng, 0, core::ptr::null());
            assert!(!engine_merge_layer_down(null_eng, 1));

            assert_eq!(engine_mixing_tray_well_centers(core::ptr::null_mut(), 0), 5);
            let snapped_well = engine_mixing_tray_snap_point(
                132.0,
                128.0,
                core::ptr::null_mut(),
                core::ptr::null_mut(),
            );
            assert!(snapped_well < 5);
            engine_commit_mixing_tray_stroke(null_eng);

            engine_stroke_mixing_tray(null_eng, 0.5, 0.5, 0.4, 0.4, 0.6, true);
            engine_stroke_mixing_tray_mode(
                null_eng,
                128.0,
                128.0,
                120.0,
                120.0,
                0.7,
                true,
                AvppMixingTrayMode::WaterDropper,
            );
            engine_set_viewport_safe_insets(
                null_eng,
                AvppSafeInsetsC {
                    top: 56.0,
                    left: 272.0,
                    bottom: 16.0,
                    right: 16.0,
                },
            );
            engine_set_brush_dynamics(
                null_eng,
                AvppBrushDynamicsC {
                    opacity: 0.75,
                    flow: 0.80,
                    granulation_boost: 0.45,
                    spacing_scale: 1.25,
                    jitter: 0.30,
                },
            );
            let default_dyn = engine_get_brush_dynamics(null_eng);
            assert_eq!(default_dyn, AvppBrushDynamicsC::default());
            engine_deposit_pigment_on_tray(null_eng, 0, 256.0, 256.0, 0.70, 0.85);
            assert!(!engine_render_brush_preview_rgba8(
                null_eng,
                AvppToolKind::WatercolorRound,
                160,
                48,
                core::ptr::null_mut(),
                0
            ));
            let _ = engine_sample_mixing_tray(null_eng, 0.5, 0.5);
            engine_clear_mixing_tray(null_eng);
            assert!(!engine_render_mixing_tray_rgba8(
                null_eng,
                core::ptr::null_mut(),
                0
            ));

            let _ = engine_sample_canvas_physical(null_eng, 100.0, 100.0);
            assert!(!engine_undo(null_eng));
            assert!(!engine_redo(null_eng));
            engine_new_document(
                null_eng,
                AvppCanvasPreset::CanvasA4Portrait,
                AvppSupportKind::HotPressCotton,
                0.2,
            );
            assert!(!engine_save_avpp(null_eng, core::ptr::null()));
            assert!(!engine_load_avpp(null_eng, core::ptr::null()));
            assert!(!engine_export_image(
                null_eng,
                core::ptr::null(),
                AvppExportFormat::Png8DisplayP3
            ));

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
    fn headless_engine_ffi_commands_and_v1_endpoints() {
        let inner =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless engine");
        let eng = Box::into_raw(Box::new(AvppEngine {
            inner,
            scratch_samples: Vec::with_capacity(INITIAL_SCRATCH_SAMPLES_CAPACITY),
        }));

        unsafe {
            engine_resize_surface(eng, 1600, 1000, 2.0);
            engine_set_tool(eng, AvppToolKind::WatercolorMop);
            engine_set_pigment(eng, AvppPigmentId::PhthaloBlue);
            engine_set_brush_size(eng, 72.0);
            engine_set_brush_water(eng, 0.75);
            engine_set_brush_load(eng, 0.85);
            engine_set_stabilization(eng, AvppStabilizationMode::DirectOneEuro);
            engine_set_pressure_preset(eng, AvppPressurePreset::Firm);
            engine_set_pressure_spline(eng, 0.25, 0.40, 0.70, 0.82, 0.03);
            engine_set_gravity(eng, 0.1, 0.35);
            engine_set_drying_paused(eng, false);
            engine_set_drying_speed(eng, 1.4);
            engine_set_studio_theme(eng, AvppStudioTheme::DarkNeutral);
            engine_set_support(eng, AvppSupportKind::WarmCreamCotton, 0.78);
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

            // Recipe roundtrip & rinse
            let mut recipe = AvppRecipeC {
                slots: [0.0; MAX_PIGMENT_SLOTS],
                water: 0.62,
                load: 0.81,
            };
            recipe.slots[0] = 0.6;
            recipe.slots[1] = 0.4;
            engine_set_pigment_recipe(eng, recipe);
            let got_recipe = engine_get_pigment_recipe(eng);
            assert!((got_recipe.slots[0] - 0.6).abs() < 1e-5);
            assert!((got_recipe.slots[1] - 0.4).abs() < 1e-5);
            assert!((got_recipe.water - 0.62).abs() < 1e-5);
            assert!((got_recipe.load - 0.81).abs() < 1e-5);

            // Custom pigment validation & assignment
            let custom_name = CString::new("Añil Cálido").unwrap();
            assert!(!engine_set_custom_pigment(
                eng,
                3,
                0.2,
                0.3,
                0.7,
                AvppCustomOpacityLevel::Transparent,
                custom_name.as_ptr()
            ));
            assert!(engine_set_custom_pigment(
                eng,
                14,
                0.2,
                0.3,
                0.7,
                AvppCustomOpacityLevel::SemiOpaque,
                custom_name.as_ptr()
            ));

            engine_rinse_brush(eng);
            let rinsed = engine_get_pigment_recipe(eng);
            assert_eq!(rinsed.load, 0.0);

            // Layer queries & mutations
            assert!(engine_layer_count(eng) >= 1);
            let layer0 = engine_get_layer_info(eng, 0);
            assert!(layer0.valid);
            assert!(layer0.id >= 1);
            let oob_layer = engine_get_layer_info(eng, 999);
            assert!(!oob_layer.valid);
            let layer_name = CString::new("Veladura cielo").unwrap();
            let _ = engine_add_layer(eng, layer_name.as_ptr());
            let _ = engine_duplicate_layer(eng, 0);
            let _ = engine_select_layer(eng, 0);
            let _ = engine_move_layer(eng, 0, 0);
            engine_set_layer_visibility(eng, 0, true);
            engine_set_layer_opacity(eng, 0, 0.9);
            engine_set_layer_locked(eng, 0, false);
            engine_rename_layer(eng, 0, layer_name.as_ptr());
            let _ = engine_merge_layer_down(eng, 1);
            let _ = engine_delete_layer(eng, 99);

            // Mixing tray (legacy + all 4 interactive modes), Retina 672px size, radius & direct deposit
            assert_eq!(engine_mixing_tray_size(), 672);
            let r_low = engine_mixing_tray_brush_radius_norm(0.15, AvppMixingTrayMode::MixBrush);
            let r_high = engine_mixing_tray_brush_radius_norm(0.95, AvppMixingTrayMode::MixBrush);
            assert!(r_low > 0.0 && r_high > r_low && r_high < 0.25);
            let r_sample =
                engine_mixing_tray_brush_radius_norm(0.80, AvppMixingTrayMode::SampleOnly);
            let r_wipe = engine_mixing_tray_brush_radius_norm(0.80, AvppMixingTrayMode::CleanWipe);
            assert!(r_sample > 0.0 && r_wipe > r_sample);
            let r_nan =
                engine_mixing_tray_brush_radius_norm(f32::NAN, AvppMixingTrayMode::WaterDropper);
            assert!(r_nan.is_finite() && r_nan > 0.0);

            // Safe viewport insets & brush dynamics roundtrip + clamping
            engine_set_viewport_safe_insets(
                eng,
                AvppSafeInsetsC {
                    top: 56.0,
                    left: 272.0,
                    bottom: 16.0,
                    right: 16.0,
                },
            );
            engine_set_viewport_safe_insets(
                eng,
                AvppSafeInsetsC {
                    top: f32::NAN,
                    left: -12.0,
                    bottom: 9999.0,
                    right: 16.0,
                },
            );

            engine_set_brush_dynamics(
                eng,
                AvppBrushDynamicsC {
                    opacity: 0.72,
                    flow: 0.64,
                    granulation_boost: 0.55,
                    spacing_scale: 1.45,
                    jitter: 0.35,
                },
            );
            let got_dyn = engine_get_brush_dynamics(eng);
            assert!((got_dyn.opacity - 0.72).abs() < 1e-5);
            assert!((got_dyn.flow - 0.64).abs() < 1e-5);
            assert!((got_dyn.granulation_boost - 0.55).abs() < 1e-5);
            assert!((got_dyn.spacing_scale - 1.45).abs() < 1e-5);
            assert!((got_dyn.jitter - 0.35).abs() < 1e-5);

            // Out-of-bounds / NaN dynamics sanitize cleanly
            engine_set_brush_dynamics(
                eng,
                AvppBrushDynamicsC {
                    opacity: -5.0,
                    flow: 9.0,
                    granulation_boost: f32::NAN,
                    spacing_scale: 99.0,
                    jitter: f32::INFINITY,
                },
            );
            let clamped_dyn = engine_get_brush_dynamics(eng);
            assert!((clamped_dyn.opacity - 0.05).abs() < 1e-5);
            assert!((clamped_dyn.flow - 1.0).abs() < 1e-5);
            assert!((clamped_dyn.granulation_boost - 0.0).abs() < 1e-5);
            assert!((clamped_dyn.spacing_scale - 2.5).abs() < 1e-5);
            assert!((clamped_dyn.jitter - 0.0).abs() < 1e-5);
            engine_set_brush_dynamics(eng, AvppBrushDynamicsC::default());

            // Direct pan-to-well deposit populates slot & updates porcelain tray
            engine_deposit_pigment_on_tray(eng, 5, 160.0, 180.0, 0.68, 0.84);
            let deposited = engine_get_pigment_recipe(eng);
            assert!(
                deposited.slots[5] > 0.1,
                "deposited pigment slot must be active"
            );

            engine_stroke_mixing_tray(eng, 220.0, 256.0, 180.0, 256.0, 0.7, true);
            for mode in [
                AvppMixingTrayMode::MixBrush,
                AvppMixingTrayMode::WaterDropper,
                AvppMixingTrayMode::CleanWipe,
                AvppMixingTrayMode::SampleOnly,
            ] {
                engine_stroke_mixing_tray_mode(eng, 240.0, 260.0, 220.0, 256.0, 0.65, true, mode);
            }
            let _ = engine_sample_mixing_tray(eng, 220.0, 256.0);
            let mut tray_buf = vec![0u8; MIXING_TRAY_RGBA8_BYTES];
            assert!(!engine_render_mixing_tray_rgba8(
                eng,
                tray_buf.as_mut_ptr(),
                1024
            ));
            assert!(engine_render_mixing_tray_rgba8(
                eng,
                tray_buf.as_mut_ptr(),
                tray_buf.len()
            ));
            engine_clear_mixing_tray(eng);

            // Live brush preview RGBA8 across all 18 instruments + buffer bounds guards
            let preview_w = 160u32;
            let preview_h = 48u32;
            let preview_bytes = (preview_w as usize) * (preview_h as usize) * 4;
            let mut preview_buf = vec![0u8; preview_bytes];
            assert!(!engine_render_brush_preview_rgba8(
                eng,
                AvppToolKind::WatercolorRound,
                preview_w,
                preview_h,
                core::ptr::null_mut(),
                preview_bytes
            ));
            assert!(!engine_render_brush_preview_rgba8(
                eng,
                AvppToolKind::WatercolorRound,
                preview_w,
                preview_h,
                preview_buf.as_mut_ptr(),
                preview_bytes - 1
            ));
            for tool in ToolKind::ALL {
                let c_tool = AvppToolKind::from(tool);
                preview_buf.fill(0);
                assert!(
                    engine_render_brush_preview_rgba8(
                        eng,
                        c_tool,
                        preview_w,
                        preview_h,
                        preview_buf.as_mut_ptr(),
                        preview_buf.len()
                    ),
                    "brush preview must succeed for {tool:?}"
                );
                assert!(
                    preview_buf.as_chunks::<4>().0.iter().all(|px| px[3] == 255),
                    "brush preview alpha must be opaque for {tool:?}"
                );
            }

            // Physical sampling, undo/redo, documents/export null/empty paths
            let sampled = engine_sample_canvas_physical(eng, 512.0, 512.0);
            assert!((0.0..=1.0).contains(&sampled.preview_r));
            let _ = engine_undo(eng);
            let _ = engine_redo(eng);
            let empty_c = CString::new("").unwrap();
            assert!(!engine_save_avpp(eng, empty_c.as_ptr()));
            assert!(!engine_load_avpp(eng, empty_c.as_ptr()));
            assert!(!engine_export_image(
                eng,
                empty_c.as_ptr(),
                AvppExportFormat::Png16DisplayP3
            ));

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
            assert!(t_dry.layer_count >= 1);

            engine_new_document(
                eng,
                AvppCanvasPreset::CanvasA4Portrait,
                AvppSupportKind::ColdPressCotton,
                0.35,
            );
            let t_a4 = engine_get_telemetry(eng);
            assert_eq!(t_a4.canvas_width, 2048);
            assert_eq!(t_a4.canvas_height, 2880);

            engine_set_canvas_preset(eng, AvppCanvasPreset::Canvas4K);
            let t_4k = engine_get_telemetry(eng);
            assert_eq!(t_4k.canvas_width, 4096);
            assert_eq!(t_4k.canvas_height, 4096);

            engine_clear_canvas(eng);
            let _ = engine_tick_and_render(eng, 1.0 / 60.0);
            engine_destroy(eng);
        }
    }

    #[test]
    fn mixing_tray_well_centers_and_snap_point_ffi() {
        unsafe {
            // Query total well count with null output buffer.
            assert_eq!(engine_mixing_tray_well_centers(core::ptr::null_mut(), 0), 5);

            // Query partial buffer respects max_wells.
            let mut partial = [0.0f32; 4];
            assert_eq!(engine_mixing_tray_well_centers(partial.as_mut_ptr(), 2), 2);
            assert!((partial[0] - 72.96).abs() < 1e-2);
            assert!((partial[1] - 128.0).abs() < 1e-2);
            assert!((partial[2] - 190.72).abs() < 1e-2);
            assert!((partial[3] - 128.0).abs() < 1e-2);

            // Query all 5 sculpted porcelain well centers.
            let mut coords = [0.0f32; 16];
            let written = engine_mixing_tray_well_centers(coords.as_mut_ptr(), 8);
            assert_eq!(written, 5);
            let expected = [
                (72.96f32, 128.0f32),
                (190.72, 128.0),
                (321.28, 128.0),
                (439.04, 128.0),
                (256.0, 373.76),
            ];
            for (i, (ex, ey)) in expected.iter().enumerate() {
                let cx = coords[i * 2];
                let cy = coords[i * 2 + 1];
                assert!(
                    (cx - ex).abs() < 1e-2 && (cy - ey).abs() < 1e-2,
                    "well {i} center ({cx}, {cy}) != expected ({ex}, {ey})"
                );
                // Center itself snaps cleanly to its own well id.
                let mut sx = 0.0f32;
                let mut sy = 0.0f32;
                let well_id = engine_mixing_tray_snap_point(cx, cy, &mut sx, &mut sy);
                assert_eq!(well_id, i as u32);
                assert!((sx - cx).abs() < 1e-2 && (sy - cy).abs() < 1e-2);
            }

            // Legacy divider coordinates must snap strictly off dividers into valid wells (< 5).
            for (dx, dy) in [
                (132.0f32, 128.0f32),
                (256.0, 128.0),
                (380.0, 128.0),
                (256.0, 250.0),
                (0.0, 0.0),
                (512.0, 512.0),
                (f32::NAN, f32::INFINITY),
            ] {
                let mut sx = -1.0f32;
                let mut sy = -1.0f32;
                let well_id = engine_mixing_tray_snap_point(dx, dy, &mut sx, &mut sy);
                assert!(
                    well_id < 5,
                    "({dx}, {dy}) snapped to invalid well {well_id}"
                );
                assert!(sx.is_finite() && (0.0..=512.0).contains(&sx));
                assert!(sy.is_finite() && (0.0..=512.0).contains(&sy));
            }
        }
    }

    #[test]
    fn layer_blend_mode_and_commit_mixing_tray_stroke_ffi() {
        let inner =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless engine");
        let eng = Box::into_raw(Box::new(AvppEngine {
            inner,
            scratch_samples: Vec::with_capacity(INITIAL_SCRATCH_SAMPLES_CAPACITY),
        }));

        unsafe {
            // Default layer 0 blend mode is Normal (0).
            let info0 = engine_get_layer_info(eng, 0);
            assert!(info0.valid);
            assert_eq!(info0.blend_mode, AvppLayerBlendMode::Normal as u8);

            // Roundtrip MultiplyGlaze -> ScreenLight -> Normal via C ABI.
            assert!(engine_set_layer_blend_mode(
                eng,
                0,
                AvppLayerBlendMode::MultiplyGlaze
            ));
            assert_eq!(
                engine_get_layer_info(eng, 0).blend_mode,
                AvppLayerBlendMode::MultiplyGlaze as u8
            );

            assert!(engine_set_layer_blend_mode(
                eng,
                0,
                AvppLayerBlendMode::ScreenLight
            ));
            assert_eq!(
                engine_get_layer_info(eng, 0).blend_mode,
                AvppLayerBlendMode::ScreenLight as u8
            );

            assert!(engine_set_layer_blend_mode(
                eng,
                0,
                AvppLayerBlendMode::Normal
            ));
            assert_eq!(
                engine_get_layer_info(eng, 0).blend_mode,
                AvppLayerBlendMode::Normal as u8
            );

            // Out-of-bounds layer index returns false cleanly.
            assert!(!engine_set_layer_blend_mode(
                eng,
                99,
                AvppLayerBlendMode::MultiplyGlaze
            ));

            // Mixing tray stroke + commit C ABI executes cleanly on snapped well coordinates.
            let mut sx = 0.0f32;
            let mut sy = 0.0f32;
            let well_id = engine_mixing_tray_snap_point(132.0, 128.0, &mut sx, &mut sy);
            assert!(well_id < 5);
            engine_deposit_pigment_on_tray(eng, 0, sx, sy, 0.72, 0.85);
            engine_stroke_mixing_tray_mode(
                eng,
                sx + 6.0,
                sy + 4.0,
                sx,
                sy,
                0.70,
                true,
                AvppMixingTrayMode::MixBrush,
            );
            engine_commit_mixing_tray_stroke(eng);

            engine_destroy(eng);
        }
    }
}
