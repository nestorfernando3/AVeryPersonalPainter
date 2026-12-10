//! Core domain types, 8-band Kubelka-Munk spectral math, 14-pigment catalog,
//! Display P3 / OKLCh colorimetry, NNLS physical sampling, Display P3 ICC profile,
//! declarative tool profiles (10 curated instruments), and 4 cotton support contracts.

pub mod icc;
pub mod nnls;
pub mod pigment;
pub mod spectral;
pub mod support;

use serde::{Deserialize, Serialize};

pub use icc::display_p3_icc_profile;
pub use nnls::{
    nnls_match_pigments, recipe_preview_p3, upsample_p3_to_pigment_ks, SampledRecipeResult,
};
pub use pigment::{
    CustomOpacityLevel, CustomPigmentEntry, PigmentCatalog, PigmentGpuData, PigmentId,
    PigmentProfile, PigmentRecipe, PigmentSetKind,
};
pub use spectral::{
    gamut_map_linear_p3_oklch, kubelka_compose_layers, kubelka_munk_layer,
    linear_p3_encode_transfer, linear_p3_to_oklch, linear_p3_to_srgb_u8, mix_kubelka_munk_ks,
    oklch_to_linear_p3, saunderson_apply, saunderson_k2_for_water, spectral_to_linear_p3,
    spectral_to_linear_p3_matrix, spectral_to_xyz_matrix, ColorP3, Oklch, Spectral8, SpectralPair,
    BAND_WAVELENGTHS_NM, CANONICAL_BAND_COUNT,
};
pub use support::{
    paper_reflectance_for_warmth, Cc0SupportMap, ProceduralColdPressSupport,
    ProceduralCottonSupport, SupportDescriptor, SupportKind, SupportMap, SupportSample,
    SUPPORT_TEXTURE_SIZE,
};

/// Tile edge length in pixels for sparse multi-slab GPU storage pools (ADR-0005).
pub const TILE_SIZE: u32 = 64;
/// Half-resolution tile edge length for velocity/pressure fluid simulation.
pub const HALF_TILE_SIZE: u32 = 32;
/// Active pigment slots per layer in wet/settled storage (ADR-0004).
pub const MAX_PIGMENT_SLOTS: usize = 16;
/// Number of pigment slots packed per active storage bank (`RGBA16F` = 4 slots).
pub const SLOTS_PER_BANK: usize = 4;
/// Maximum active slot banks per layer (`4 * 4 = 16` slots).
pub const MAX_SLOT_BANKS: usize = 4;

/// Medium family for contextual UI controls and stylus eraser routing.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub enum MediumKind {
    #[default]
    Watercolor = 0,
    Graphite = 1,
}

/// All 10 curated factory painting instruments in AVeryPersonalPainter v1 (Issue #7):
/// 6 watercolor tools (`0..=5`) + 4 dry graphite tools (`6..=9`).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub enum ToolKind {
    /// Traditional round watercolor brush with balanced reservoir.
    #[default]
    WatercolorRound = 0,
    /// Clean water brush for pre-wetting, softening, blooms, and gentle lifting.
    WaterBrush = 1,
    /// Absorbent sponge / thirsty brush for lifting puddles and opening highlights.
    AbsorbentSponge = 2,
    /// Large soft wash mop with generous water reservoir for skies and glazes.
    WatercolorMop = 3,
    /// Flat chisel brush oriented by azimuth/stroke direction for crisp edges.
    WatercolorFlat = 4,
    /// Fine calligraphic rigger/liner for expressive tapered linework.
    WatercolorLiner = 5,
    /// Hard 2H graphite pencil for delicate underdrawings beneath watercolor.
    Graphite2H = 6,
    /// Expressive 2B drawing pencil with balanced bite and shading.
    Graphite2B = 7,
    /// Soft dark 6B graphite pencil with rich side-shading and satin burnish (`bruñido`).
    Graphite6B = 8,
    /// Kneaded rubber eraser acting exclusively on dry graphite (never alters watercolor).
    KneadedEraser = 9,
}

impl ToolKind {
    pub const ALL: [ToolKind; 10] = [
        ToolKind::WatercolorRound,
        ToolKind::WatercolorMop,
        ToolKind::WatercolorFlat,
        ToolKind::WatercolorLiner,
        ToolKind::WaterBrush,
        ToolKind::AbsorbentSponge,
        ToolKind::Graphite2H,
        ToolKind::Graphite2B,
        ToolKind::Graphite6B,
        ToolKind::KneadedEraser,
    ];

    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::WaterBrush,
            2 => Self::AbsorbentSponge,
            3 => Self::WatercolorMop,
            4 => Self::WatercolorFlat,
            5 => Self::WatercolorLiner,
            6 => Self::Graphite2H,
            7 => Self::Graphite2B,
            8 => Self::Graphite6B,
            9 => Self::KneadedEraser,
            _ => Self::WatercolorRound,
        }
    }

    pub const fn medium(self) -> MediumKind {
        match self {
            Self::Graphite2H | Self::Graphite2B | Self::Graphite6B | Self::KneadedEraser => {
                MediumKind::Graphite
            }
            _ => MediumKind::Watercolor,
        }
    }

    pub const fn is_dry_media(self) -> bool {
        matches!(self.medium(), MediumKind::Graphite)
    }

    pub const fn is_clean_water_or_sponge(self) -> bool {
        matches!(self, Self::WaterBrush | Self::AbsorbentSponge)
    }

    pub fn profile(self) -> ToolProfile {
        ToolProfile::for_tool(self)
    }
}

/// Declarative physical profile for each curated studio instrument (ADR-0005).
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct ToolProfile {
    pub kind: ToolKind,
    pub name: &'static str,
    pub medium: MediumKind,
    pub default_size_px: f32,
    pub min_size_px: f32,
    pub max_size_px: f32,
    pub default_water: f32,
    pub default_load: f32,
    /// Footprint aspect ratio (`major / minor` at upright angle).
    pub base_aspect: f32,
    /// Relative reservoir volume (controls depletion rate along long strokes).
    pub reservoir_capacity: f32,
    /// Dab arc-length spacing ratio relative to radius.
    pub spacing_ratio: f32,
    /// Graphite pencil composition `(graphite, clay, wax)` summing to ~1.0 (zero for watercolor).
    pub graphite_mix: [f32; 3],
    /// Burnishing rate (`bruñido`) on paper crests (`0.0..1.0`).
    pub burnish_rate: f32,
    /// Edge crispness / hardness (`0.0 = soft mop`, `1.0 = sharp liner/2H`).
    pub hardness: f32,
}

impl ToolProfile {
    pub const fn for_tool(kind: ToolKind) -> Self {
        match kind {
            ToolKind::WatercolorRound => Self {
                kind,
                name: "Redondo",
                medium: MediumKind::Watercolor,
                default_size_px: 48.0,
                min_size_px: 6.0,
                max_size_px: 260.0,
                default_water: 0.65,
                default_load: 0.72,
                base_aspect: 1.0,
                reservoir_capacity: 1.0,
                spacing_ratio: 0.18,
                graphite_mix: [0.0, 0.0, 0.0],
                burnish_rate: 0.0,
                hardness: 0.48,
            },
            ToolKind::WatercolorMop => Self {
                kind,
                name: "Mopa / Aguada",
                medium: MediumKind::Watercolor,
                default_size_px: 120.0,
                min_size_px: 24.0,
                max_size_px: 320.0,
                default_water: 0.84,
                default_load: 0.58,
                base_aspect: 1.08,
                reservoir_capacity: 2.35,
                spacing_ratio: 0.20,
                graphite_mix: [0.0, 0.0, 0.0],
                burnish_rate: 0.0,
                hardness: 0.25,
            },
            ToolKind::WatercolorFlat => Self {
                kind,
                name: "Plano",
                medium: MediumKind::Watercolor,
                default_size_px: 64.0,
                min_size_px: 10.0,
                max_size_px: 280.0,
                default_water: 0.58,
                default_load: 0.76,
                base_aspect: 3.2,
                reservoir_capacity: 1.15,
                spacing_ratio: 0.14,
                graphite_mix: [0.0, 0.0, 0.0],
                burnish_rate: 0.0,
                hardness: 0.80,
            },
            ToolKind::WatercolorLiner => Self {
                kind,
                name: "Delineador",
                medium: MediumKind::Watercolor,
                default_size_px: 14.0,
                min_size_px: 3.0,
                max_size_px: 72.0,
                default_water: 0.54,
                default_load: 0.86,
                base_aspect: 1.15,
                reservoir_capacity: 0.65,
                spacing_ratio: 0.14,
                graphite_mix: [0.0, 0.0, 0.0],
                burnish_rate: 0.0,
                hardness: 0.88,
            },
            ToolKind::WaterBrush => Self {
                kind,
                name: "Pincel de Agua",
                medium: MediumKind::Watercolor,
                default_size_px: 60.0,
                min_size_px: 8.0,
                max_size_px: 300.0,
                default_water: 0.78,
                default_load: 0.0,
                base_aspect: 1.0,
                reservoir_capacity: 1.6,
                spacing_ratio: 0.18,
                graphite_mix: [0.0, 0.0, 0.0],
                burnish_rate: 0.0,
                hardness: 0.35,
            },
            ToolKind::AbsorbentSponge => Self {
                kind,
                name: "Esponja Secante",
                medium: MediumKind::Watercolor,
                default_size_px: 84.0,
                min_size_px: 14.0,
                max_size_px: 300.0,
                default_water: 0.0,
                default_load: 0.0,
                base_aspect: 1.12,
                reservoir_capacity: 1.4,
                spacing_ratio: 0.22,
                graphite_mix: [0.0, 0.0, 0.0],
                burnish_rate: 0.0,
                hardness: 0.30,
            },
            ToolKind::Graphite2H => Self {
                kind,
                name: "Lápiz 2H",
                medium: MediumKind::Graphite,
                default_size_px: 6.0,
                min_size_px: 2.0,
                max_size_px: 48.0,
                default_water: 0.0,
                default_load: 0.52,
                base_aspect: 1.0,
                reservoir_capacity: 1.0,
                spacing_ratio: 0.20,
                graphite_mix: [0.48, 0.44, 0.08],
                burnish_rate: 0.10,
                hardness: 0.90,
            },
            ToolKind::Graphite2B => Self {
                kind,
                name: "Lápiz 2B",
                medium: MediumKind::Graphite,
                default_size_px: 10.0,
                min_size_px: 2.5,
                max_size_px: 72.0,
                default_water: 0.0,
                default_load: 0.74,
                base_aspect: 1.0,
                reservoir_capacity: 1.0,
                spacing_ratio: 0.18,
                graphite_mix: [0.70, 0.22, 0.08],
                burnish_rate: 0.32,
                hardness: 0.58,
            },
            ToolKind::Graphite6B => Self {
                kind,
                name: "Lápiz 6B",
                medium: MediumKind::Graphite,
                default_size_px: 18.0,
                min_size_px: 3.0,
                max_size_px: 110.0,
                default_water: 0.0,
                default_load: 0.92,
                base_aspect: 1.05,
                reservoir_capacity: 1.0,
                spacing_ratio: 0.16,
                graphite_mix: [0.84, 0.08, 0.08],
                burnish_rate: 0.74,
                hardness: 0.24,
            },
            ToolKind::KneadedEraser => Self {
                kind,
                name: "Borrador Moldeable",
                medium: MediumKind::Graphite,
                default_size_px: 36.0,
                min_size_px: 6.0,
                max_size_px: 160.0,
                default_water: 0.0,
                default_load: 0.0,
                base_aspect: 1.15,
                reservoir_capacity: 1.0,
                spacing_ratio: 0.20,
                graphite_mix: [0.0, 0.0, 0.0],
                burnish_rate: 0.0,
                hardness: 0.35,
            },
        }
    }
}

/// Active brush parameters controlled by the studio UI.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct BrushConfig {
    pub tool: ToolKind,
    pub pigment: PigmentId,
    /// Nominal brush diameter in canvas pixels.
    pub size_px: f32,
    /// Water / humidity ratio in `[0.0, 1.0]`.
    pub water: f32,
    /// Pigment load in `[0.0, 1.0]`.
    pub load: f32,
    /// Full 16-slot active pigment recipe (synchronized with single-pan taps, mixing tray, & `I` sampling).
    pub recipe: PigmentRecipe,
}

impl Default for BrushConfig {
    fn default() -> Self {
        Self {
            tool: ToolKind::WatercolorRound,
            pigment: PigmentId::UltramarineBlue,
            size_px: 48.0,
            water: 0.65,
            load: 0.72,
            recipe: PigmentRecipe::single(PigmentId::UltramarineBlue, 0.65, 0.72),
        }
    }
}

/// Canvas resolution presets available in v1 studio (all exact multiples of `TILE_SIZE = 64`).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub enum CanvasSizePreset {
    #[default]
    Canvas2K = 0,
    Canvas4K = 1,
    CanvasA4Portrait = 2,
    CanvasA4Landscape = 3,
    Canvas3x2Landscape = 4,
}

impl CanvasSizePreset {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::Canvas4K,
            2 => Self::CanvasA4Portrait,
            3 => Self::CanvasA4Landscape,
            4 => Self::Canvas3x2Landscape,
            _ => Self::Canvas2K,
        }
    }

    pub fn dimensions(self) -> (u32, u32) {
        match self {
            Self::Canvas2K => (2048, 2048),
            Self::Canvas4K => (4096, 4096),
            Self::CanvasA4Portrait => (2048, 2880),
            Self::CanvasA4Landscape => (2880, 2048),
            Self::Canvas3x2Landscape => (3072, 2048),
        }
    }

    /// Physical pixel density (`px/mm`) assuming a ~260 mm studio sheet short/reference edge.
    pub fn px_per_mm(self) -> f32 {
        let (w, h) = self.dimensions();
        w.max(h) as f32 / 260.0
    }
}

/// Neutral studio desk surround theme (Issue #7: warm stone light or neutral dark).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub enum StudioTheme {
    #[default]
    LightStone = 0,
    DarkNeutral = 1,
}

impl StudioTheme {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::DarkNeutral,
            _ => Self::LightStone,
        }
    }
}

/// Export formats supported in v1 (ADR-0006 & Issue #12).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub enum ExportFormat {
    #[default]
    Png8DisplayP3 = 0,
    Png16DisplayP3 = 1,
    Png8Srgb = 2,
    JpegDisplayP3 = 3,
    JpegSrgb = 4,
}

impl ExportFormat {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::Png16DisplayP3,
            2 => Self::Png8Srgb,
            3 => Self::JpegDisplayP3,
            4 => Self::JpegSrgb,
            _ => Self::Png8DisplayP3,
        }
    }
}

/// Explicit physical state of a wet layer (ADR-0003 / ADR-0006).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub enum LayerWetState {
    #[default]
    Dry = 0,
    WetActive = 1,
    WetPaused = 2,
}

/// Public layer metadata exposed to the Layers popover and `.avpp` manifest.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct LayerInfo {
    pub id: u64,
    pub name: String,
    pub visible: bool,
    /// Kubelka optical glaze intensity in `[0.0, 1.0]`.
    pub opacity: f32,
    pub locked: bool,
    pub wet_state: LayerWetState,
    pub has_graphite: bool,
    pub has_paint: bool,
}

/// Unified optical surface descriptor emitted by `MediumModule` implementations (ADR-0005).
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct OpticalDescriptor {
    pub r: Spectral8,
    pub t: Spectral8,
    pub normal_delta: [f32; 2],
    pub gloss_k2: f32,
    pub specular_mask: f32,
}

impl Default for OpticalDescriptor {
    fn default() -> Self {
        Self {
            r: Spectral8::ZERO,
            t: Spectral8::ONE,
            normal_delta: [0.0, 0.0],
            gloss_k2: 0.05,
            specular_mask: 0.0,
        }
    }
}

/// Live telemetry snapshot exposed to the macOS HUD.
#[derive(Copy, Clone, Debug, Default, PartialEq)]
pub struct EngineTelemetry {
    pub fps: f32,
    pub gpu_frame_ms: f32,
    pub sim_hz: f32,
    pub active_tiles: u32,
    pub total_tiles: u32,
    pub vram_bytes: u64,
    pub wet_state: LayerWetState,
    pub canvas_width: u32,
    pub canvas_height: u32,
    pub brush_water_remaining: f32,
    pub brush_pigment_remaining: f32,
    pub layer_count: u32,
    pub active_layer_index: u32,
    pub can_undo: bool,
    pub can_redo: bool,
    pub undo_steps: u32,
    pub redo_steps: u32,
    pub undo_ram_bytes: u64,
    pub active_recipe_p3: ColorP3,
}
