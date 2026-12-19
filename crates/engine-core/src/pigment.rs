//! Curated physical pigment catalog (14 traditional v1 watercolor pigments + 2 custom slots = 16)
//! with 8-band Kubelka-Munk `(K(λ), S(λ))` spectra and physical behavior metadata.
//!
//! ## Spectral Provenance & Calibration Methodology
//!
//! All 14 factory `(K, S)` profiles are clean-room 8-band analytical Kubelka-Munk parameterizations
//! evaluated at the 8 canonical 37.5 nm bands (`418.75..681.25 nm`, see `BAND_WAVELENGTHS_NM`),
//! calibrated against published Colour Index (C.I.) pigment spectrophotometric curves and
//! watercolor optical characterization principles:
//! - Okumura, Y. (2005), *Developing a Spectral and Colorimetric Database of Artist Paint Materials*,
//!   M.S. Thesis, Munsell Color Science Laboratory, Rochester Institute of Technology (RIT).
//! - Berns, R. S., Krueger, J., & Swicklik, M. (2002); Mohammadi, M., Nezamabadi, M., Berns, R. S.,
//!   & Taplin, L. A. (2005), Kubelka-Munk two-constant pigment modeling for artist paints.
//! - MacEvoy, B., *Handprint Guide to Watercolor Pigments* (spectrophotometric reflectance curves,
//!   staining, granulation, and masstone/undertone reference observations).
//!
//! Each pigment's `K(λ)` and `S(λ)` were verified for:
//! 1. **Spectral band-shape fidelity:** dominant reflectance windows, ligand-field / charge-transfer
//!    / Q-band absorption peaks (`PB29` 600 nm `S₃⁻` band + deep-red tail, `PB28` Co²⁺ triple band,
//!    `PB15:3` steep 610–670 nm Q-band, `PY43` goethite ~650 nm shoulder, `PV23` dual 420/680 nm
//!    transmission windows, `PW6` rutile TiO₂ Mie scattering peak ~500–540 nm).
//! 2. **Undertone-to-masstone monotonicity & hue stability:** smooth darkening (`R(d₁) ≥ R(d₂)` for
//!    `d₁ < d₂` on absorbing pigments) and continuous OKLCh hue trajectories across 37.5 nm band
//!    integration without metameric inversion on narrow-band organic absorbers (`PB15:3`, `PR177`,
//!    `PV23`).
//! 3. **Subtractive mixing accuracy:** verified against classic watercolor pairings (`PB29 + PY110`
//!    leaf green, `PB15:3 + PY3` spring emerald, `PR177 + PB29` purple, `PR254 + PY110` vermilion,
//!    `PBr7 Burnt Sienna + PB29` neutral grey, and `PW6` opaque cover over `Payne's Grey`).
//!
//! Because 8 uniform 37.5 nm bands smooth sub-20 nm spectral shoulders (especially on narrow-band
//! phthalocyanine `PB15:3` and dioxazine `PV23`), band-averaged `K(λ)` values represent effective
//! CIE 1931 2° D65 band-integrated coefficients rather than raw 1 nm spectrophotometer samples.
//! Custom `+` pigments in slots `14..16` (`CUSTOM_PIGMENT_SLOT_START..`) are synthesized via
//! smooth P3 spectral upsampling (`upsample_p3_to_pigment_ks`) and matched with NNLS (`nnls.rs`).

use bytemuck::{Pod, Zeroable};
use serde::{Deserialize, Serialize};

use crate::spectral::{
    kubelka_compose_layers, kubelka_munk_layer, saunderson_apply, saunderson_k2_for_water,
    spectral_to_linear_p3, ColorP3, Spectral8, SpectralPair, CANONICAL_BAND_COUNT,
};
use crate::{CUSTOM_PIGMENT_SLOT_COUNT, CUSTOM_PIGMENT_SLOT_START, MAX_PIGMENT_SLOTS};

/// Warm natural cotton paper baseline reflectance spectrum used for pigment swatch previews.
const PREVIEW_PAPER_REFLECTANCE: Spectral8 =
    Spectral8::new([0.905, 0.928, 0.942, 0.952, 0.958, 0.962, 0.960, 0.954]);

/// Traditional watercolor pigments available in the v1 curated factory studio (14 pigments).
/// First 3 indices (`0..=2`) preserve exact backward compatibility with the prototype triad.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub enum PigmentId {
    /// Azul Ultramar (PB29) — granulating, low staining, deep warm blue.
    #[default]
    UltramarineBlue = 0,
    /// Amarillo Indio (PY110) — transparent, luminous warm golden yellow.
    IndianYellow = 1,
    /// Tierra Sombra Tostada (PBr7) — semi-opaque warm dark earth.
    BurntUmber = 2,
    /// Amarillo Limón (PY3) — cool bright transparent yellow.
    LemonYellow = 3,
    /// Ocre Amarillo (PY43) — warm semi-opaque granulating yellow earth.
    YellowOchre = 4,
    /// Rojo Pirrol (PR254) — luminous warm bright scarlet red.
    PyrrolRed = 5,
    /// Carmín de Alizarina (PR177) — deep cool high-staining crimson.
    AlizarinCrimson = 6,
    /// Azul Cobalto (PB28) — balanced classic granulating mid-blue.
    CobaltBlue = 7,
    /// Azul Ftalo (PB15:3) — intensely staining transparent cool cyan-blue.
    PhthaloBlue = 8,
    /// Verde Viridian (PG18) — cool transparent granulating emerald green.
    ViridianGreen = 9,
    /// Siena Tostada (PBr7) — warm granulating transparent orange-brown earth.
    BurntSienna = 10,
    /// Gris de Payne (PB29+PBk9) — cool luminous blue-slate shadow wash.
    PaynesGrey = 11,
    /// Violeta Dioxazina (PV23) — rich staining transparent deep violet.
    DioxazineViolet = 12,
    /// Blanco de Titanio (PW6) — opaque gouache highlight & pastel mixer (high scattering S).
    TitaniumWhite = 13,
}

/// Curated factory pigment sets offered in the physical palette (Issue #7).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub enum PigmentSetKind {
    #[default]
    Classic14 = 0,
    LimitedTriad = 1,
    EarthBotanical = 2,
}

impl PigmentSetKind {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::LimitedTriad,
            2 => Self::EarthBotanical,
            _ => Self::Classic14,
        }
    }

    pub fn pigment_ids(self) -> &'static [PigmentId] {
        match self {
            Self::Classic14 => &PigmentId::ALL_V1,
            Self::LimitedTriad => &[
                PigmentId::UltramarineBlue,
                PigmentId::IndianYellow,
                PigmentId::AlizarinCrimson,
                PigmentId::BurntUmber,
            ],
            Self::EarthBotanical => &[
                PigmentId::YellowOchre,
                PigmentId::BurntSienna,
                PigmentId::BurntUmber,
                PigmentId::ViridianGreen,
                PigmentId::IndianYellow,
                PigmentId::UltramarineBlue,
                PigmentId::AlizarinCrimson,
                PigmentId::PaynesGrey,
            ],
        }
    }
}

/// Discreet 3-level opacity selector for custom `+` pigments (Issue #9).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub enum CustomOpacityLevel {
    #[default]
    Transparent = 0,
    SemiOpaque = 1,
    Opaque = 2,
}

impl CustomOpacityLevel {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::SemiOpaque,
            2 => Self::Opaque,
            _ => Self::Transparent,
        }
    }
}

/// Serializable custom `+` pigment stored in the document manifest (slots 14..15).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct CustomPigmentEntry {
    pub slot: u32,
    pub name: String,
    pub k: Spectral8,
    pub s: Spectral8,
    pub opacity: CustomOpacityLevel,
    pub preview_p3: ColorP3,
}

impl CustomPigmentEntry {
    pub fn to_gpu_data(&self) -> PigmentGpuData {
        let (granulation, staining, transparency, density_weight) = match self.opacity {
            CustomOpacityLevel::Transparent => (0.18, 0.55, 0.90, 0.42),
            CustomOpacityLevel::SemiOpaque => (0.42, 0.58, 0.50, 0.70),
            CustomOpacityLevel::Opaque => (0.30, 0.50, 0.14, 0.85),
        };
        PigmentGpuData {
            k: self.k.bands,
            s: self.s.bands,
            phys_a: [granulation, staining, transparency, density_weight],
            phys_b: [0.74, 0.0, 0.0, 0.0],
        }
    }
}

impl PigmentId {
    /// Original 3-pigment validation triad (kept for backward compatibility).
    pub const ALL: [PigmentId; 3] = [
        PigmentId::UltramarineBlue,
        PigmentId::IndianYellow,
        PigmentId::BurntUmber,
    ];

    /// Full 14-pigment v1 curated studio collection.
    pub const ALL_V1: [PigmentId; 14] = [
        PigmentId::UltramarineBlue,
        PigmentId::IndianYellow,
        PigmentId::BurntUmber,
        PigmentId::LemonYellow,
        PigmentId::YellowOchre,
        PigmentId::PyrrolRed,
        PigmentId::AlizarinCrimson,
        PigmentId::CobaltBlue,
        PigmentId::PhthaloBlue,
        PigmentId::ViridianGreen,
        PigmentId::BurntSienna,
        PigmentId::PaynesGrey,
        PigmentId::DioxazineViolet,
        PigmentId::TitaniumWhite,
    ];

    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::IndianYellow,
            2 => Self::BurntUmber,
            3 => Self::LemonYellow,
            4 => Self::YellowOchre,
            5 => Self::PyrrolRed,
            6 => Self::AlizarinCrimson,
            7 => Self::CobaltBlue,
            8 => Self::PhthaloBlue,
            9 => Self::ViridianGreen,
            10 => Self::BurntSienna,
            11 => Self::PaynesGrey,
            12 => Self::DioxazineViolet,
            13 => Self::TitaniumWhite,
            _ => Self::UltramarineBlue,
        }
    }

    pub const fn as_index(self) -> usize {
        self as usize
    }
}

/// Complete physical & spectral profile of one watercolor pigment.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct PigmentProfile {
    pub id: PigmentId,
    pub name: &'static str,
    pub code: &'static str,
    /// 8-band Kubelka-Munk absorption spectrum `K(λ)`.
    pub k: Spectral8,
    /// 8-band Kubelka-Munk scattering spectrum `S(λ)`.
    pub s: Spectral8,
    /// Granulation tendency in `[0.0, 1.0]` (settling into paper valleys).
    pub granulation: f32,
    /// Staining strength in `[0.0, 1.0]` (resistance to rewetting and lifting).
    pub staining: f32,
    /// Optical transparency in `[0.0, 1.0]` (`1.0` = glass-clear glaze, `0.0` = opaque).
    pub transparency: f32,
    /// Particle density weight affecting sedimentation & pooling.
    pub density_weight: f32,
    /// Lateral wet-in-wet diffusion mobility.
    pub diffusion_rate: f32,
    /// Precomputed Display P3 swatch preview for UI pills.
    pub preview_p3: ColorP3,
}

/// GPU-uploadable uniform/storage representation of a pigment slot (96 bytes, 16-byte aligned).
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq, Pod, Zeroable)]
pub struct PigmentGpuData {
    pub k: [f32; 8],
    pub s: [f32; 8],
    /// `[granulation, staining, transparency, density_weight]`
    pub phys_a: [f32; 4],
    /// `[diffusion_rate, 0.0, 0.0, 0.0]`
    pub phys_b: [f32; 4],
}

impl Default for PigmentGpuData {
    fn default() -> Self {
        Self::zeroed()
    }
}

impl From<&PigmentProfile> for PigmentGpuData {
    fn from(p: &PigmentProfile) -> Self {
        Self {
            k: p.k.bands,
            s: p.s.bands,
            phys_a: [p.granulation, p.staining, p.transparency, p.density_weight],
            phys_b: [p.diffusion_rate, 0.0, 0.0, 0.0],
        }
    }
}

/// Pigment recipe holding concentration proportions across active slots and water ratio.
#[derive(Copy, Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct PigmentRecipe {
    pub slots: [f32; MAX_PIGMENT_SLOTS],
    pub water: f32,
    pub load: f32,
}

impl PigmentRecipe {
    pub fn single(id: PigmentId, water: f32, load: f32) -> Self {
        let mut slots = [0.0; MAX_PIGMENT_SLOTS];
        slots[id.as_index().min(MAX_PIGMENT_SLOTS - 1)] = 1.0;
        Self {
            slots,
            water: water.clamp(0.0, 1.0),
            load: load.clamp(0.0, 1.0),
        }
    }

    pub fn single_slot(slot: usize, water: f32, load: f32) -> Self {
        let mut slots = [0.0; MAX_PIGMENT_SLOTS];
        if slot < MAX_PIGMENT_SLOTS {
            slots[slot] = 1.0;
        }
        Self {
            slots,
            water: water.clamp(0.0, 1.0),
            load: load.clamp(0.0, 1.0),
        }
    }

    pub fn dominant_slot(&self) -> usize {
        let mut best_idx = 0usize;
        let mut best_val = 0.0f32;
        for (i, &w) in self.slots.iter().enumerate() {
            if w > best_val {
                best_val = w;
                best_idx = i;
            }
        }
        best_idx
    }

    pub fn total_weight(&self) -> f32 {
        self.slots.iter().copied().filter(|w| *w > 0.0).sum()
    }
}

impl Default for PigmentRecipe {
    fn default() -> Self {
        let mut slots = [0.0; MAX_PIGMENT_SLOTS];
        slots[0] = 1.0;
        Self {
            slots,
            water: 0.65,
            load: 0.72,
        }
    }
}

/// Built-in calibrated catalog of the 14 traditional v1 watercolor pigments.
#[derive(Clone, Debug)]
pub struct PigmentCatalog {
    pigments: [PigmentProfile; 14],
}

impl Default for PigmentCatalog {
    fn default() -> Self {
        Self::v1_full()
    }
}

impl PigmentCatalog {
    /// Backward-compatible constructor returning the full catalog (first 3 slots are the triad).
    pub fn prototype_triad() -> Self {
        Self::v1_full()
    }

    /// Full 14-pigment v1 traditional studio catalog with calibrated 8-band K-M spectra.
    pub fn v1_full() -> Self {
        let paper_pair = SpectralPair::opaque(PREVIEW_PAPER_REFLECTANCE);
        let dry_k2 = saunderson_k2_for_water(0.0);

        let make = |id,
                    name,
                    code,
                    k: [f32; 8],
                    s: [f32; 8],
                    granulation,
                    staining,
                    transparency,
                    density_weight,
                    diffusion_rate| {
            let k_spec = Spectral8::new(k);
            let s_spec = Spectral8::new(s);
            let layer = kubelka_munk_layer(&k_spec, &s_spec, 1.0);
            let over_paper = kubelka_compose_layers(&paper_pair, &layer);
            let preview_p3 = spectral_to_linear_p3(&saunderson_apply(&over_paper.r, 0.03, dry_k2));
            PigmentProfile {
                id,
                name,
                code,
                k: k_spec,
                s: s_spec,
                granulation,
                staining,
                transparency,
                density_weight,
                diffusion_rate,
                preview_p3,
            }
        };

        let ultramarine = make(
            PigmentId::UltramarineBlue,
            "Azul Ultramar",
            "PB29",
            [0.08, 0.06, 0.52, 0.92, 2.35, 3.10, 2.35, 1.15],
            [0.065, 0.075, 0.055, 0.040, 0.030, 0.030, 0.035, 0.045],
            0.84,
            0.22,
            0.74,
            0.88,
            0.68,
        );
        let indian_yellow = make(
            PigmentId::IndianYellow,
            "Amarillo Indio",
            "PY110",
            [4.30, 3.70, 1.95, 0.18, 0.04, 0.03, 0.03, 0.04],
            [0.018, 0.020, 0.024, 0.028, 0.034, 0.036, 0.032, 0.026],
            0.12,
            0.52,
            0.93,
            0.35,
            0.92,
        );
        let burnt_umber = make(
            PigmentId::BurntUmber,
            "Tierra Sombra Tostada",
            "PBr7",
            [4.45, 4.15, 3.70, 3.05, 2.15, 1.25, 0.85, 0.72],
            [0.11, 0.13, 0.16, 0.20, 0.26, 0.31, 0.33, 0.30],
            0.50,
            0.66,
            0.40,
            0.78,
            0.58,
        );
        let lemon_yellow = make(
            PigmentId::LemonYellow,
            "Amarillo Limón",
            "PY3",
            [4.10, 3.40, 0.85, 0.05, 0.03, 0.04, 0.05, 0.06],
            [0.05, 0.06, 0.08, 0.11, 0.12, 0.11, 0.10, 0.09],
            0.10,
            0.38,
            0.82,
            0.36,
            0.86,
        );
        let yellow_ochre = make(
            PigmentId::YellowOchre,
            "Ocre Amarillo",
            "PY43",
            [3.85, 3.30, 2.25, 0.95, 0.36, 0.22, 0.24, 0.28],
            [0.14, 0.18, 0.24, 0.34, 0.46, 0.50, 0.46, 0.40],
            0.62,
            0.32,
            0.44,
            0.82,
            0.56,
        );
        let pyrrol_red = make(
            PigmentId::PyrrolRed,
            "Rojo Pirrol",
            "PR254",
            [3.70, 3.95, 3.85, 3.20, 1.48, 0.12, 0.05, 0.04],
            [0.04, 0.04, 0.05, 0.07, 0.12, 0.18, 0.20, 0.18],
            0.18,
            0.72,
            0.68,
            0.52,
            0.80,
        );
        let alizarin_crimson = make(
            PigmentId::AlizarinCrimson,
            "Carmín de Alizarina",
            "PR177",
            [1.25, 2.25, 3.65, 3.90, 2.85, 0.52, 0.07, 0.05],
            [0.025, 0.025, 0.022, 0.022, 0.028, 0.038, 0.042, 0.038],
            0.14,
            0.88,
            0.88,
            0.40,
            0.88,
        );
        let cobalt_blue = make(
            PigmentId::CobaltBlue,
            "Azul Cobalto",
            "PB28",
            [0.16, 0.10, 0.28, 0.78, 1.95, 2.45, 1.90, 0.95],
            [0.14, 0.16, 0.14, 0.10, 0.08, 0.07, 0.08, 0.10],
            0.76,
            0.26,
            0.66,
            0.84,
            0.66,
        );
        let phthalo_blue = make(
            PigmentId::PhthaloBlue,
            "Azul Ftalo",
            "PB15:3",
            [0.46, 0.11, 0.13, 0.76, 2.95, 4.45, 4.65, 4.05],
            [0.020, 0.025, 0.025, 0.020, 0.015, 0.014, 0.014, 0.015],
            0.08,
            0.94,
            0.94,
            0.32,
            0.95,
        );
        let viridian_green = make(
            PigmentId::ViridianGreen,
            "Verde Viridian",
            "PG18",
            [1.45, 0.68, 0.24, 0.18, 0.82, 2.35, 3.10, 2.65],
            [0.05, 0.06, 0.08, 0.08, 0.05, 0.04, 0.04, 0.04],
            0.78,
            0.30,
            0.78,
            0.80,
            0.66,
        );
        let burnt_sienna = make(
            PigmentId::BurntSienna,
            "Siena Tostada",
            "PBr7",
            [3.55, 2.95, 2.48, 1.88, 0.88, 0.44, 0.30, 0.26],
            [0.06, 0.07, 0.09, 0.12, 0.17, 0.20, 0.21, 0.19],
            0.64,
            0.42,
            0.72,
            0.76,
            0.72,
        );
        let paynes_grey = make(
            PigmentId::PaynesGrey,
            "Gris de Payne",
            "PB29+PBk9",
            [1.55, 1.40, 1.75, 2.25, 2.85, 3.25, 3.15, 2.80],
            [0.05, 0.06, 0.05, 0.045, 0.04, 0.04, 0.04, 0.045],
            0.42,
            0.70,
            0.62,
            0.65,
            0.74,
        );
        let dioxazine_violet = make(
            PigmentId::DioxazineViolet,
            "Violeta Dioxazina",
            "PV23",
            [0.24, 0.65, 2.15, 3.65, 3.85, 2.65, 0.95, 0.36],
            [0.03, 0.025, 0.02, 0.018, 0.018, 0.022, 0.028, 0.03],
            0.22,
            0.90,
            0.86,
            0.44,
            0.86,
        );
        let titanium_white = make(
            PigmentId::TitaniumWhite,
            "Blanco de Titanio",
            "PW6",
            [0.020, 0.015, 0.012, 0.010, 0.010, 0.010, 0.012, 0.015],
            [2.25, 2.55, 2.75, 2.85, 2.82, 2.74, 2.62, 2.48],
            0.28,
            0.24,
            0.08,
            0.86,
            0.52,
        );

        Self {
            pigments: [
                ultramarine,
                indian_yellow,
                burnt_umber,
                lemon_yellow,
                yellow_ochre,
                pyrrol_red,
                alizarin_crimson,
                cobalt_blue,
                phthalo_blue,
                viridian_green,
                burnt_sienna,
                paynes_grey,
                dioxazine_violet,
                titanium_white,
            ],
        }
    }

    /// Original 3-pigment slice accessor (preserves backward compatibility).
    pub fn pigments(&self) -> &[PigmentProfile; 3] {
        const FALLBACK_PROFILE: PigmentProfile = PigmentProfile {
            id: PigmentId::UltramarineBlue,
            name: "Fallback",
            code: "FB",
            k: Spectral8::ZERO,
            s: Spectral8::ZERO,
            granulation: 0.0,
            staining: 0.0,
            transparency: 1.0,
            density_weight: 0.5,
            diffusion_rate: 0.5,
            preview_p3: ColorP3 {
                r: 0.0,
                g: 0.0,
                b: 0.0,
            },
        };
        const FALLBACK_TRIAD: [PigmentProfile; 3] = [FALLBACK_PROFILE; 3];
        self.pigments
            .get(..3)
            .and_then(|s| s.try_into().ok())
            .unwrap_or(&FALLBACK_TRIAD)
    }

    /// Full 14-pigment v1 studio collection.
    pub fn all_pigments(&self) -> &[PigmentProfile; 14] {
        &self.pigments
    }

    pub fn set_profiles(&self, set: PigmentSetKind) -> Vec<PigmentProfile> {
        set.pigment_ids().iter().map(|&id| *self.get(id)).collect()
    }

    pub fn get(&self, id: PigmentId) -> &PigmentProfile {
        &self.pigments[id.as_index()]
    }

    /// Evaluate a wet Kubelka-Munk mixture of pigments from weighted `(PigmentId, proportion)` pairs.
    pub fn mix_wet_layer(&self, weights: &[(PigmentId, f32)], thickness: f32) -> SpectralPair {
        let mut k_mix = [0.0f32; CANONICAL_BAND_COUNT];
        let mut s_mix = [0.0f32; CANONICAL_BAND_COUNT];
        for &(id, weight) in weights {
            if !weight.is_finite() || weight <= 0.0 {
                continue;
            }
            let p = self.get(id);
            for band in 0..CANONICAL_BAND_COUNT {
                let kb = p.k.bands[band];
                let sb = p.s.bands[band];
                k_mix[band] += weight * if kb.is_nan() || kb <= 0.0 { 0.0 } else { kb };
                s_mix[band] += weight * if sb.is_nan() || sb <= 0.0 { 0.0 } else { sb };
            }
        }
        kubelka_munk_layer(&Spectral8::new(k_mix), &Spectral8::new(s_mix), thickness)
    }

    /// Build the full 16-slot GPU pigment table (slots 0..14 populated with traditional pigments).
    pub fn to_gpu_slot_table(&self) -> [PigmentGpuData; MAX_PIGMENT_SLOTS] {
        self.to_gpu_slot_table_with_custom(&[])
    }

    /// Build the 16-slot GPU pigment table with up to 2 custom `+` pigments in slots 14..16.
    pub fn to_gpu_slot_table_with_custom(
        &self,
        custom_slots: &[PigmentGpuData],
    ) -> [PigmentGpuData; MAX_PIGMENT_SLOTS] {
        let mut table = [PigmentGpuData::default(); MAX_PIGMENT_SLOTS];
        for (i, p) in self.pigments.iter().enumerate() {
            table[i] = PigmentGpuData::from(p);
        }
        for (offset, custom) in custom_slots
            .iter()
            .take(CUSTOM_PIGMENT_SLOT_COUNT)
            .enumerate()
        {
            table[CUSTOM_PIGMENT_SLOT_START + offset] = *custom;
        }
        table
    }
}

#[cfg(test)]
mod tests {
    use core::mem::size_of;

    use super::*;
    use crate::spectral::{linear_p3_to_oklch, Oklch};

    fn render_over_paper(layer: &SpectralPair, water: f32) -> ColorP3 {
        let paper = SpectralPair::opaque(PREVIEW_PAPER_REFLECTANCE);
        let composed = kubelka_compose_layers(&paper, layer);
        let k2 = saunderson_k2_for_water(water);
        spectral_to_linear_p3(&saunderson_apply(&composed.r, 0.03, k2))
    }

    #[test]
    fn gpu_pigment_layout_is_96_bytes_and_catalog_metadata_matches() {
        assert_eq!(size_of::<PigmentGpuData>(), 96);

        let catalog = PigmentCatalog::prototype_triad();
        let pb29 = catalog.get(PigmentId::UltramarineBlue);
        let py110 = catalog.get(PigmentId::IndianYellow);
        let pbr7 = catalog.get(PigmentId::BurntUmber);

        assert_eq!(pb29.code, "PB29");
        assert_eq!(py110.code, "PY110");
        assert_eq!(pbr7.code, "PBr7");

        // Granulation ordering: PB29 (high) > PBr7 (medium) > PY110 (low).
        assert!(pb29.granulation > 0.75);
        assert!(pbr7.granulation > 0.40 && pbr7.granulation < 0.65);
        assert!(py110.granulation < 0.20);

        // Staining ordering: PBr7 (med-high) > PY110 (medium) > PB29 (low).
        assert!(pbr7.staining > py110.staining && py110.staining > pb29.staining);

        // Transparency ordering: PY110 (very high) > PB29 (transparent-leaning) > PBr7 (semi-opaque).
        assert!(py110.transparency > 0.88);
        assert!(pb29.transparency > pbr7.transparency);
        assert!(pbr7.transparency <= 0.45);

        // Individual swatches are distinct, chromatic, and true to their hues.
        assert!(pb29.preview_p3.b > pb29.preview_p3.g * 3.0);
        assert!(pb29.preview_p3.b > pb29.preview_p3.r * 5.0);
        assert!(
            py110.preview_p3.r > 0.85 && py110.preview_p3.g > 0.55 && py110.preview_p3.b < 0.15
        );
        assert!(pbr7.preview_p3.r > pbr7.preview_p3.g && pbr7.preview_p3.g > pbr7.preview_p3.b);
    }

    #[test]
    fn wet_50_50_ultramarine_and_indian_yellow_mixes_into_rich_natural_green() {
        let catalog = PigmentCatalog::prototype_triad();
        for &d in &[0.6f32, 1.0, 1.5] {
            let mix_layer = catalog.mix_wet_layer(
                &[
                    (PigmentId::UltramarineBlue, 0.5),
                    (PigmentId::IndianYellow, 0.5),
                ],
                d,
            );
            let p3 = render_over_paper(&mix_layer, 0.0);
            assert!(
                p3.g > p3.r * 1.8 && p3.g > p3.b * 1.8,
                "50/50 PB29+PY110 at d={d} must be clearly GREEN in Linear P3, got {p3:?}"
            );
            let lch = linear_p3_to_oklch(p3);
            let hue_deg = lch.h.to_degrees().rem_euclid(360.0);
            assert!(
                lch.c > 0.08,
                "50/50 green must not be muddy/grey (chroma={})",
                lch.c
            );
            assert!(
                (120.0..=165.0).contains(&hue_deg),
                "50/50 green OKLCh hue should be natural olive/leaf green (120..165 deg), got {hue_deg:.1} deg"
            );
        }
    }

    #[test]
    fn glazing_indian_yellow_over_dried_ultramarine_produces_luminous_green() {
        let catalog = PigmentCatalog::prototype_triad();
        let pb29 = catalog.get(PigmentId::UltramarineBlue);
        let py110 = catalog.get(PigmentId::IndianYellow);

        let dry_blue = kubelka_munk_layer(&pb29.k, &pb29.s, 0.9);
        let yellow_glaze = kubelka_munk_layer(&py110.k, &py110.s, 0.9);

        let paper = SpectralPair::opaque(PREVIEW_PAPER_REFLECTANCE);
        let base_on_paper = kubelka_compose_layers(&paper, &dry_blue);
        let glazed_on_paper = kubelka_compose_layers(&base_on_paper, &yellow_glaze);
        let p3 = spectral_to_linear_p3(&saunderson_apply(
            &glazed_on_paper.r,
            0.03,
            saunderson_k2_for_water(0.0),
        ));

        assert!(
            p3.g > p3.r * 1.5 && p3.g > p3.b * 2.0,
            "Indian Yellow glaze over dried Ultramarine must yield translucent green, got {p3:?}"
        );
        let lch = linear_p3_to_oklch(p3);
        assert!(
            lch.l > 0.35 && lch.c > 0.06,
            "glaze should stay luminous and chromatic: {lch:?}"
        );

        // Also check the reverse glazing order (Ultramarine glazed over dried Indian Yellow).
        let yellow_base = kubelka_compose_layers(&paper, &yellow_glaze);
        let blue_over_yellow = kubelka_compose_layers(&yellow_base, &dry_blue);
        let p3_rev = spectral_to_linear_p3(&saunderson_apply(
            &blue_over_yellow.r,
            0.03,
            saunderson_k2_for_water(0.0),
        ));
        assert!(
            p3_rev.g > p3_rev.r && p3_rev.g > p3_rev.b,
            "Ultramarine glaze over dried Indian Yellow should also read green, got {p3_rev:?}"
        );
    }

    #[test]
    fn burnt_umber_is_more_opaque_and_higher_scattering_than_indian_yellow() {
        let catalog = PigmentCatalog::prototype_triad();
        let py110 = catalog.get(PigmentId::IndianYellow);
        let pbr7 = catalog.get(PigmentId::BurntUmber);

        assert!(
            pbr7.s.mean() > py110.s.mean() * 4.0,
            "Burnt Umber mean S ({}) should be much higher than Indian Yellow ({})",
            pbr7.s.mean(),
            py110.s.mean()
        );
        for band in 0..8 {
            assert!(
                pbr7.s.bands[band] > py110.s.bands[band] * 3.0,
                "Burnt Umber S[{band}] should exceed Indian Yellow S[{band}]"
            );
        }

        let py_layer = kubelka_munk_layer(&py110.k, &py110.s, 1.0);
        let umber_layer = kubelka_munk_layer(&pbr7.k, &pbr7.s, 1.0);
        assert!(
            umber_layer.t.mean() < py_layer.t.mean() * 0.35,
            "Burnt Umber mean transmittance ({}) must be clearly lower than Indian Yellow ({})",
            umber_layer.t.mean(),
            py_layer.t.mean()
        );
    }

    #[test]
    fn wet_to_dry_saunderson_shift_is_subtle_monotonic_and_continuous() {
        let catalog = PigmentCatalog::prototype_triad();
        let steps = 20;

        for id in PigmentId::ALL {
            let p = catalog.get(id);
            let layer = kubelka_munk_layer(&p.k, &p.s, 1.0);
            let mut prev_lch = linear_p3_to_oklch(render_over_paper(&layer, 1.0));
            let start_lch = prev_lch;

            for step in 1..=steps {
                let water = 1.0 - (step as f32 / steps as f32);
                let lch = linear_p3_to_oklch(render_over_paper(&layer, water));
                assert!(
                    lch.l >= prev_lch.l - 1e-5,
                    "{id:?} lightness should monotonically increase on drying: step {step}, {} -> {}",
                    prev_lch.l,
                    lch.l
                );
                let mut dh = (lch.h - prev_lch.h).abs();
                if dh > core::f32::consts::PI {
                    dh = core::f32::consts::TAU - dh;
                }
                assert!(
                    dh < 0.02,
                    "{id:?} chromatic discontinuity between adjacent drying steps: dh={dh} rad"
                );
                prev_lch = lch;
            }

            let total_dl = prev_lch.l - start_lch.l;
            assert!(
                total_dl > 0.008 && total_dl < 0.06,
                "{id:?} total wet->dry lightness shift should be subtle and clearly positive, got {total_dl}"
            );
        }
    }

    #[test]
    fn all_14_v1_pigments_have_valid_codes_metadata_and_smooth_drying() {
        let catalog = PigmentCatalog::v1_full();
        assert_eq!(catalog.all_pigments().len(), 14);

        let expected: [(PigmentId, &str); 14] = [
            (PigmentId::UltramarineBlue, "PB29"),
            (PigmentId::IndianYellow, "PY110"),
            (PigmentId::BurntUmber, "PBr7"),
            (PigmentId::LemonYellow, "PY3"),
            (PigmentId::YellowOchre, "PY43"),
            (PigmentId::PyrrolRed, "PR254"),
            (PigmentId::AlizarinCrimson, "PR177"),
            (PigmentId::CobaltBlue, "PB28"),
            (PigmentId::PhthaloBlue, "PB15:3"),
            (PigmentId::ViridianGreen, "PG18"),
            (PigmentId::BurntSienna, "PBr7"),
            (PigmentId::PaynesGrey, "PB29+PBk9"),
            (PigmentId::DioxazineViolet, "PV23"),
            (PigmentId::TitaniumWhite, "PW6"),
        ];

        for (idx, (id, code)) in expected.into_iter().enumerate() {
            assert_eq!(id.as_index(), idx);
            assert_eq!(PigmentId::from_u32(idx as u32), id);
            let p = catalog.get(id);
            assert_eq!(p.id, id);
            assert_eq!(p.code, code);
            assert!(!p.name.is_empty());
            assert!((0.0..=1.0).contains(&p.granulation));
            assert!((0.0..=1.0).contains(&p.staining));
            assert!((0.0..=1.0).contains(&p.transparency));
            assert!(
                p.preview_p3.r.is_finite()
                    && p.preview_p3.g.is_finite()
                    && p.preview_p3.b.is_finite()
            );

            // All K and S bands are strictly finite and positive.
            for b in 0..8 {
                assert!(p.k.bands[b].is_finite() && p.k.bands[b] > 0.0);
                assert!(p.s.bands[b].is_finite() && p.s.bands[b] > 0.0);
            }

            // Smooth monotonic drying across every v1 pigment.
            let layer = kubelka_munk_layer(&p.k, &p.s, 1.0);
            let wet_l = linear_p3_to_oklch(render_over_paper(&layer, 1.0)).l;
            let dry_l = linear_p3_to_oklch(render_over_paper(&layer, 0.0)).l;
            assert!(
                dry_l > wet_l,
                "{id:?} must lighten subtly when drying ({wet_l} -> {dry_l})"
            );
        }

        // Cool vs warm pairs: LemonYellow cooler than IndianYellow; Alizarin cooler than PyrrolRed;
        // PhthaloBlue more cyan & higher-staining than granulating UltramarineBlue.
        let ly = linear_p3_to_oklch(catalog.get(PigmentId::LemonYellow).preview_p3);
        let iy = linear_p3_to_oklch(catalog.get(PigmentId::IndianYellow).preview_p3);
        assert!(ly.h.to_degrees().rem_euclid(360.0) > iy.h.to_degrees().rem_euclid(360.0) + 5.0);

        let pr = linear_p3_to_oklch(catalog.get(PigmentId::PyrrolRed).preview_p3);
        let ac = linear_p3_to_oklch(catalog.get(PigmentId::AlizarinCrimson).preview_p3);
        assert!(pr.h.to_degrees().rem_euclid(360.0) > ac.h.to_degrees().rem_euclid(360.0) + 8.0);

        assert!(
            catalog.get(PigmentId::PhthaloBlue).staining
                > catalog.get(PigmentId::UltramarineBlue).staining + 0.5
        );
        assert!(
            catalog.get(PigmentId::UltramarineBlue).granulation
                > catalog.get(PigmentId::PhthaloBlue).granulation + 0.5
        );
    }

    #[test]
    fn classic_watercolor_mixtures_match_traditional_subtractive_physics() {
        let catalog = PigmentCatalog::v1_full();

        // 1. Phthalo Blue + Lemon Yellow -> bright vivid spring/emerald green.
        let spring_green = render_over_paper(
            &catalog.mix_wet_layer(
                &[(PigmentId::PhthaloBlue, 0.5), (PigmentId::LemonYellow, 0.5)],
                1.0,
            ),
            0.0,
        );
        let sg_lch = linear_p3_to_oklch(spring_green);
        let sg_hue = sg_lch.h.to_degrees().rem_euclid(360.0);
        assert!(
            spring_green.g > spring_green.r * 3.0 && spring_green.g > spring_green.b * 2.0,
            "PB15:3 + PY3 must produce vivid green, got {spring_green:?}"
        );
        assert!(
            sg_lch.c > 0.16 && sg_lch.l > 0.52 && (140.0..=175.0).contains(&sg_hue),
            "PB15:3 + PY3 should be bright vivid spring/emerald green: {sg_lch:?} (hue={sg_hue:.1})"
        );

        // 2. Alizarin Crimson + Ultramarine -> deep luminous purple.
        let purple = render_over_paper(
            &catalog.mix_wet_layer(
                &[
                    (PigmentId::AlizarinCrimson, 0.5),
                    (PigmentId::UltramarineBlue, 0.5),
                ],
                1.0,
            ),
            0.0,
        );
        let purp_lch = linear_p3_to_oklch(purple);
        let purp_hue = purp_lch.h.to_degrees().rem_euclid(360.0);
        assert!(
            purple.r > purple.g * 1.8 && purple.b > purple.g * 2.5,
            "PR177 + PB29 must suppress green to form purple, got {purple:?}"
        );
        assert!(
            purp_lch.c > 0.08 && (285.0..=335.0).contains(&purp_hue),
            "PR177 + PB29 should be deep luminous purple: {purp_lch:?} (hue={purp_hue:.1})"
        );

        // 3. Pyrrol Red + Indian Yellow -> warm vermilion orange.
        let orange = render_over_paper(
            &catalog.mix_wet_layer(
                &[(PigmentId::PyrrolRed, 0.5), (PigmentId::IndianYellow, 0.5)],
                1.0,
            ),
            0.0,
        );
        let org_lch = linear_p3_to_oklch(orange);
        let org_hue = org_lch.h.to_degrees().rem_euclid(360.0);
        assert!(
            orange.r > 0.70 && orange.g > 0.14 && orange.r > orange.g * 2.5 && orange.b < 0.06,
            "PR254 + PY110 must produce warm vermilion orange, got {orange:?}"
        );
        assert!(
            org_lch.c > 0.16 && (38.0..=62.0).contains(&org_hue),
            "PR254 + PY110 should be warm vermilion orange: {org_lch:?} (hue={org_hue:.1})"
        );

        // 4. Burnt Sienna + Ultramarine -> classic balanced neutral grey!
        let grey = render_over_paper(
            &catalog.mix_wet_layer(
                &[
                    (PigmentId::BurntSienna, 0.5),
                    (PigmentId::UltramarineBlue, 0.5),
                ],
                1.0,
            ),
            0.0,
        );
        let grey_lch = linear_p3_to_oklch(grey);
        assert!(
            grey_lch.c < 0.025 && grey_lch.l > 0.35 && grey_lch.l < 0.55,
            "PBr7 Burnt Sienna + PB29 Ultramarine must neutralize into balanced grey, got {grey:?} ({grey_lch:?})"
        );
    }

    #[test]
    fn titanium_white_is_genuinely_opaque_and_covers_dark_washes() {
        let catalog = PigmentCatalog::v1_full();
        let pw6 = catalog.get(PigmentId::TitaniumWhite);
        assert_eq!(pw6.code, "PW6");
        assert!(pw6.transparency < 0.15);
        for (band, &s_val) in pw6.s.bands.iter().enumerate() {
            assert!(
                s_val > 1.5,
                "PW6 scattering S[{band}]={s_val} must exceed 1.5"
            );
        }

        let pw6_layer = kubelka_munk_layer(&pw6.k, &pw6.s, 1.0);
        assert!(
            pw6_layer.t.mean() < 0.32,
            "PW6 must have low transmittance T, got {}",
            pw6_layer.t.mean()
        );

        // Paint PW6 over a dark Payne's Grey wash: must recover bright opaque coverage.
        let paynes = catalog.get(PigmentId::PaynesGrey);
        let dark_wash = kubelka_munk_layer(&paynes.k, &paynes.s, 1.5);
        let paper = SpectralPair::opaque(PREVIEW_PAPER_REFLECTANCE);
        let dark_base = kubelka_compose_layers(&paper, &dark_wash);
        let dark_p3 = spectral_to_linear_p3(&saunderson_apply(
            &dark_base.r,
            0.03,
            saunderson_k2_for_water(0.0),
        ));
        let white_over_dark = kubelka_compose_layers(&dark_base, &pw6_layer);
        let covered_p3 = spectral_to_linear_p3(&saunderson_apply(
            &white_over_dark.r,
            0.03,
            saunderson_k2_for_water(0.0),
        ));

        assert!(dark_p3.r < 0.08 && dark_p3.g < 0.08 && dark_p3.b < 0.12);
        assert!(
            covered_p3.r > 0.65 && covered_p3.g > 0.65 && covered_p3.b > 0.62,
            "PW6 must cover dark washes brightly and opaquely, got {covered_p3:?}"
        );
    }

    #[test]
    fn curated_pigment_sets_and_16_slot_gpu_table_with_custom_pigments() {
        let catalog = PigmentCatalog::v1_full();

        let classic = catalog.set_profiles(PigmentSetKind::Classic14);
        assert_eq!(classic.len(), 14);
        assert_eq!(PigmentSetKind::Classic14.pigment_ids(), &PigmentId::ALL_V1);

        let triad = catalog.set_profiles(PigmentSetKind::LimitedTriad);
        assert_eq!(
            triad.iter().map(|p| p.id).collect::<Vec<_>>(),
            vec![
                PigmentId::UltramarineBlue,
                PigmentId::IndianYellow,
                PigmentId::AlizarinCrimson,
                PigmentId::BurntUmber,
            ]
        );

        let earth = catalog.set_profiles(PigmentSetKind::EarthBotanical);
        assert_eq!(
            earth.iter().map(|p| p.id).collect::<Vec<_>>(),
            vec![
                PigmentId::YellowOchre,
                PigmentId::BurntSienna,
                PigmentId::BurntUmber,
                PigmentId::ViridianGreen,
                PigmentId::IndianYellow,
                PigmentId::UltramarineBlue,
                PigmentId::AlizarinCrimson,
                PigmentId::PaynesGrey,
            ]
        );

        // GPU slot table populates slots 0..14 from catalog and up to 2 custom pigments in 14..16.
        let c14 = CustomPigmentEntry {
            slot: 14,
            name: "Magenta".to_string(),
            k: Spectral8::new([0.4, 1.2, 2.5, 3.8, 3.1, 0.8, 0.2, 0.1]),
            s: Spectral8::new([0.03; 8]),
            opacity: CustomOpacityLevel::Transparent,
            preview_p3: ColorP3 {
                r: 0.72,
                g: 0.08,
                b: 0.55,
            },
        }
        .to_gpu_data();
        let c15 = CustomPigmentEntry {
            slot: 15,
            name: "Gouache Mint".to_string(),
            k: Spectral8::new([1.2, 0.6, 0.2, 0.15, 0.4, 1.5, 2.1, 2.0]),
            s: Spectral8::new([1.8; 8]),
            opacity: CustomOpacityLevel::Opaque,
            preview_p3: ColorP3 {
                r: 0.25,
                g: 0.78,
                b: 0.62,
            },
        }
        .to_gpu_data();
        let extra_ignored = PigmentGpuData {
            k: [9.0; 8],
            ..PigmentGpuData::default()
        };

        let table = catalog.to_gpu_slot_table_with_custom(&[c14, c15, extra_ignored]);
        assert_eq!(table.len(), MAX_PIGMENT_SLOTS);
        for (i, id) in PigmentId::ALL_V1.iter().enumerate() {
            assert_eq!(table[i], PigmentGpuData::from(catalog.get(*id)));
        }
        assert_eq!(table[14], c14);
        assert_eq!(table[15], c15);

        let table_default = catalog.to_gpu_slot_table();
        assert_eq!(
            table_default[CUSTOM_PIGMENT_SLOT_START],
            PigmentGpuData::default()
        );
        assert_eq!(
            table_default[CUSTOM_PIGMENT_SLOT_START + 1],
            PigmentGpuData::default()
        );
    }

    #[test]
    fn spectral_ks_calibration_audit_monotonicity_undertone_masstone_and_narrow_band() {
        let catalog = PigmentCatalog::v1_full();
        let paper = SpectralPair::opaque(PREVIEW_PAPER_REFLECTANCE);
        let dry_k2 = saunderson_k2_for_water(0.0);

        for p in catalog.all_pigments() {
            let mut prev_mean_r = 1.0f32;
            let mut lch_samples = [Oklch::default(); 3];
            let thicknesses = [0.25f32, 1.0, 2.5];

            for (idx, &d) in thicknesses.iter().enumerate() {
                let layer = kubelka_munk_layer(&p.k, &p.s, d);
                // Energy conservation on every band: R >= 0, T >= 0, R + T <= 1.
                for b in 0..8 {
                    assert!(
                        layer.r.bands[b] >= 0.0
                            && layer.t.bands[b] >= 0.0
                            && layer.r.bands[b] + layer.t.bands[b] <= 1.0 + 1e-5,
                        "{} ({}) violated energy conservation at d={d}, band={b}",
                        p.name,
                        p.code
                    );
                }
                let over = kubelka_compose_layers(&paper, &layer);
                let refl = saunderson_apply(&over.r, 0.03, dry_k2);
                let mean_r = refl.mean();
                // Every chromatic pigment (all except PW6) must darken monotonically with thickness.
                if p.id != PigmentId::TitaniumWhite {
                    assert!(
                        mean_r <= prev_mean_r + 1e-5,
                        "{} ({}) mean reflectance not monotonic at d={d}: {prev_mean_r} -> {mean_r}",
                        p.name,
                        p.code
                    );
                }
                prev_mean_r = mean_r;
                lch_samples[idx] = linear_p3_to_oklch(spectral_to_linear_p3(&refl));
            }

            let h0 = lch_samples[0].h.to_degrees().rem_euclid(360.0);
            let h1 = lch_samples[1].h.to_degrees().rem_euclid(360.0);
            let h2 = lch_samples[2].h.to_degrees().rem_euclid(360.0);
            let mut dh_01 = (h1 - h0).abs();
            if dh_01 > 180.0 {
                dh_01 = 360.0 - dh_01;
            }
            let mut dh_12 = (h2 - h1).abs();
            if dh_12 > 180.0 {
                dh_12 = 360.0 - dh_12;
            }
            // Undertone -> midtone -> masstone hue drift should remain physically continuous
            // (no abrupt metameric hue inversion across 37.5 nm bands).
            if p.id != PigmentId::TitaniumWhite && lch_samples[1].c > 0.04 {
                assert!(
                    dh_01 < 32.0 && dh_12 < 35.0,
                    "{} ({}) excessive hue shift undertone->mid->masstone: dh=({dh_01:.1}, {dh_12:.1})",
                    p.name,
                    p.code
                );
            }
        }

        // Verify narrow-band organic absorbers (PB15:3, PR177, PV23) retain distinct spectral peaks/troughs.
        let pb15 = catalog.get(PigmentId::PhthaloBlue);
        assert!(
            pb15.k.bands[5] > pb15.k.bands[1] * 25.0 && pb15.k.bands[6] > pb15.k.bands[2] * 25.0,
            "PB15:3 must exhibit steep Q-band red absorption vs blue-cyan window"
        );
        let pv23 = catalog.get(PigmentId::DioxazineViolet);
        assert!(
            pv23.k.bands[3] > pv23.k.bands[0] * 10.0 && pv23.k.bands[4] > pv23.k.bands[7] * 8.0,
            "PV23 must exhibit dual violet/deep-red transmission around green-yellow absorption peak"
        );
        let pr177 = catalog.get(PigmentId::AlizarinCrimson);
        assert!(
            pr177.k.bands[3] > pr177.k.bands[0] * 2.5 && pr177.k.bands[3] > pr177.k.bands[6] * 40.0,
            "PR177 must absorb green strongly while preserving cool violet undertone & deep red"
        );
    }

    #[test]
    fn legacy_triad_accessor_matches_first_three_catalog_pigments() {
        let catalog = PigmentCatalog::v1_full();
        let triad = catalog.pigments();
        assert_eq!(triad[0].id, PigmentId::UltramarineBlue);
        assert_eq!(triad[1].id, PigmentId::IndianYellow);
        assert_eq!(triad[2].id, PigmentId::BurntUmber);
    }
}
