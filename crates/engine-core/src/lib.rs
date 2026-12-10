//! Core domain types, 8-band Kubelka-Munk spectral math, pigment catalog,
//! Display P3 / OKLCh colorimetry, and physical support map contracts.

pub mod pigment;
pub mod spectral;
pub mod support;

pub use pigment::{PigmentCatalog, PigmentGpuData, PigmentId, PigmentProfile, PigmentRecipe};
pub use spectral::{
    gamut_map_linear_p3_oklch, kubelka_compose_layers, kubelka_munk_layer,
    linear_p3_encode_transfer, linear_p3_to_oklch, linear_p3_to_srgb_u8, mix_kubelka_munk_ks,
    oklch_to_linear_p3, saunderson_apply, saunderson_k2_for_water, spectral_to_linear_p3,
    spectral_to_linear_p3_matrix, spectral_to_xyz_matrix, ColorP3, Oklch, Spectral8, SpectralPair,
    BAND_WAVELENGTHS_NM, CANONICAL_BAND_COUNT,
};
pub use support::{
    Cc0SupportMap, ProceduralColdPressSupport, SupportDescriptor, SupportKind, SupportMap,
    SupportSample, SUPPORT_TEXTURE_SIZE,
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

/// Curated painting instruments available in the prototype.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum ToolKind {
    /// Traditional round watercolor brush with pigment + water reservoir.
    #[default]
    WatercolorRound = 0,
    /// Clean water brush for pre-wetting, softening, and lifting.
    WaterBrush = 1,
    /// Absorbent sponge / thirsty brush (also activated when flipping stylus to eraser).
    AbsorbentSponge = 2,
}

impl ToolKind {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::WaterBrush,
            2 => Self::AbsorbentSponge,
            _ => Self::WatercolorRound,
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
}

impl Default for BrushConfig {
    fn default() -> Self {
        Self {
            tool: ToolKind::WatercolorRound,
            pigment: PigmentId::UltramarineBlue,
            size_px: 48.0,
            water: 0.65,
            load: 0.72,
        }
    }
}

/// Canvas resolution presets validated by ticket #11 (2K / 4K).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum CanvasSizePreset {
    #[default]
    Canvas2K = 0,
    Canvas4K = 1,
}

impl CanvasSizePreset {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::Canvas4K,
            _ => Self::Canvas2K,
        }
    }

    pub fn dimensions(self) -> (u32, u32) {
        match self {
            Self::Canvas2K => (2048, 2048),
            Self::Canvas4K => (4096, 4096),
        }
    }

    /// Physical pixel density (`px/mm`) assuming a standard ~260 mm studio sheet.
    pub fn px_per_mm(self) -> f32 {
        let (w, _) = self.dimensions();
        w as f32 / 260.0
    }
}

/// Explicit physical state of a wet layer (ADR-0003 / ADR-0006).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum LayerWetState {
    #[default]
    Dry = 0,
    WetActive = 1,
    WetPaused = 2,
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
}
