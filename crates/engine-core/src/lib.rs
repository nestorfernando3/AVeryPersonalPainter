//! Core domain types, 8-band Kubelka-Munk spectral math, 14-pigment catalog,
//! Display P3 / OKLCh colorimetry, NNLS physical sampling, Display P3 ICC profile,
//! declarative tool profiles (20 curated instruments), and 4 cotton support contracts.

#![cfg_attr(not(test), deny(clippy::unwrap_used))]

pub mod icc;
pub mod nnls;
pub mod pigment;
pub mod spectral;
pub mod support;

use serde::{Deserialize, Serialize};

pub use icc::{display_p3_icc_profile, srgb_icc_profile};
pub use nnls::{
    nnls_match_pigments, recipe_preview_p3, upsample_p3_to_pigment_ks,
    upsample_p3_to_smooth_reflectance, SampledRecipeResult,
};
pub use pigment::{
    CustomOpacityLevel, CustomPigmentEntry, PigmentCatalog, PigmentGpuData, PigmentId,
    PigmentProfile, PigmentRecipe, PigmentSetKind,
};
pub use spectral::{
    gamut_map_linear_p3_oklch, kubelka_compose_layers, kubelka_munk_layer,
    linear_p3_encode_transfer, linear_p3_to_oklab, linear_p3_to_oklch, linear_p3_to_srgb_u8,
    mix_kubelka_munk_ks, oklab_to_linear_p3, oklch_to_linear_p3, saunderson_apply,
    saunderson_inverse, saunderson_k2_for_water, spectral_to_linear_p3,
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
/// First pigment slot index reserved for user-defined custom `+` pigments (`14..16`).
pub const CUSTOM_PIGMENT_SLOT_START: usize = 14;
/// Number of user-defined custom `+` pigment slots (`2`, occupying slots `14` and `15`).
pub const CUSTOM_PIGMENT_SLOT_COUNT: usize = 2;
/// Default document-deterministic seed for low-frequency cotton paper macro-noise variation.
pub const PAPER_MACRO_SEED: u32 = 0x51A7_E90D;

const _: () = assert!(CUSTOM_PIGMENT_SLOT_START + CUSTOM_PIGMENT_SLOT_COUNT == MAX_PIGMENT_SLOTS);

/// Medium family for contextual UI controls and stylus eraser routing.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub enum MediumKind {
    #[default]
    Watercolor = 0,
    Graphite = 1,
    /// Masking fluid (liquid latex frisket) reserving paper whites (ADR-0009).
    Masking = 2,
}

/// High-level studio brush category for the visual Atelier Brush Gallery.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub enum ToolCategory {
    #[default]
    Watercolor = 0,
    GouacheInk = 1,
    DryMedia = 2,
    /// Masking fluid applicator and rubber pickup (ADR-0009).
    Masking = 3,
}

impl ToolCategory {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::GouacheInk,
            2 => Self::DryMedia,
            3 => Self::Masking,
            _ => Self::Watercolor,
        }
    }
}

/// Interactive tool mode for the live 512x512 sculpted porcelain mixing table.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub enum MixingTrayToolMode {
    /// Swirl & mix active brush recipe on porcelain with bidirectional pickup.
    #[default]
    MixBrush = 0,
    /// Drop clean glistening water onto porcelain to dilute and expand washes softly.
    WaterDropper = 1,
    /// Wipe a localized porcelain area cleanly back to bright white glaze.
    CleanWipe = 2,
    /// Pure eyedropper pickup without altering the porcelain mixture.
    SampleOnly = 3,
}

impl MixingTrayToolMode {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::WaterDropper,
            2 => Self::CleanWipe,
            3 => Self::SampleOnly,
            _ => Self::MixBrush,
        }
    }
}

/// All 20 curated physical studio instruments in AVeryPersonalPainter:
/// 10 watercolor brushes (`0..=5`, `10..=13`), 3 gouache/ink brushes (`14..=16`),
/// 5 dry graphite/charcoal tools (`6..=9`, `17`), and 2 masking-fluid tools (`18..=19`).
/// IDs `0..=9` are preserved verbatim for `.avpp` compatibility.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub enum ToolKind {
    /// Traditional sable round watercolor brush with balanced reservoir.
    #[default]
    WatercolorRound = 0,
    /// Clean water brush for pre-wetting, softening, blooms, and gentle lifting.
    WaterBrush = 1,
    /// Porous natural sea sponge for lifting puddles, clouds, and soft highlights.
    AbsorbentSponge = 2,
    /// Large soft squirrel wash mop with generous water reservoir for skies and glazes.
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
    /// Kneaded rubber eraser acting exclusively on dry graphite/charcoal (never alters watercolor).
    KneadedEraser = 9,
    /// Almond-tipped filbert watercolor brush for organic petals and soft feathered blends.
    WatercolorFilbert = 10,
    /// Multi-tuft splayed fan brush for foliage, grasses, ripples, and dry feathering.
    WatercolorFan = 11,
    /// Coarse hog/sable dry bristle rake catching cotton paper crests for broken-color texture.
    WatercolorDryBristle = 12,
    /// Organic watercolor splatter & droplet spray creating wet-in-wet blooms and edge darkening.
    WatercolorSplatter = 13,
    /// Creamy, high-body semi-opaque gouache brush for velvety luminous coverage over dry washes.
    GouacheOpaque = 14,
    /// Expressive Eastern Sumi calligraphy brush with dramatic taper and fast flying-white split.
    SumiCalligraphy = 15,
    /// Fine steel dip pen for crisp botanical & architectural ink linework with subtle fiber bite.
    DipPenInk = 16,
    /// Natural willow charcoal stick with deep matte velvety carbon bite into cotton paper tooth.
    WillowCharcoal = 17,
    /// Liquid latex masking fluid reserving paper whites: blocks pigment deposit and water flow
    /// on the active layer until rubbed off (ADR-0009).
    MaskingFluid = 18,
    /// Rubber cement pickup that removes dried masking fluid, revealing the paper or the paint
    /// beneath it without touching any watercolor or graphite (ADR-0009).
    MaskRemover = 19,
}

impl ToolKind {
    pub const ALL: [ToolKind; 20] = [
        ToolKind::WatercolorRound,
        ToolKind::WatercolorMop,
        ToolKind::WatercolorFlat,
        ToolKind::WatercolorLiner,
        ToolKind::WatercolorFilbert,
        ToolKind::WatercolorFan,
        ToolKind::WatercolorDryBristle,
        ToolKind::WatercolorSplatter,
        ToolKind::WaterBrush,
        ToolKind::AbsorbentSponge,
        ToolKind::GouacheOpaque,
        ToolKind::SumiCalligraphy,
        ToolKind::DipPenInk,
        ToolKind::Graphite2H,
        ToolKind::Graphite2B,
        ToolKind::Graphite6B,
        ToolKind::WillowCharcoal,
        ToolKind::KneadedEraser,
        ToolKind::MaskingFluid,
        ToolKind::MaskRemover,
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
            10 => Self::WatercolorFilbert,
            11 => Self::WatercolorFan,
            12 => Self::WatercolorDryBristle,
            13 => Self::WatercolorSplatter,
            14 => Self::GouacheOpaque,
            15 => Self::SumiCalligraphy,
            16 => Self::DipPenInk,
            17 => Self::WillowCharcoal,
            18 => Self::MaskingFluid,
            19 => Self::MaskRemover,
            _ => Self::WatercolorRound,
        }
    }

    pub const fn medium(self) -> MediumKind {
        match self {
            Self::Graphite2H
            | Self::Graphite2B
            | Self::Graphite6B
            | Self::WillowCharcoal
            | Self::KneadedEraser => MediumKind::Graphite,
            Self::MaskingFluid | Self::MaskRemover => MediumKind::Masking,
            _ => MediumKind::Watercolor,
        }
    }

    pub const fn category(self) -> ToolCategory {
        match self {
            Self::GouacheOpaque | Self::SumiCalligraphy | Self::DipPenInk => {
                ToolCategory::GouacheInk
            }
            Self::Graphite2H
            | Self::Graphite2B
            | Self::Graphite6B
            | Self::WillowCharcoal
            | Self::KneadedEraser => ToolCategory::DryMedia,
            Self::MaskingFluid | Self::MaskRemover => ToolCategory::Masking,
            _ => ToolCategory::Watercolor,
        }
    }

    pub const fn is_dry_media(self) -> bool {
        matches!(self.medium(), MediumKind::Graphite)
    }

    /// `true` for the two masking-fluid instruments (apply or remove the reserve, ADR-0009).
    pub const fn is_masking(self) -> bool {
        matches!(self.medium(), MediumKind::Masking)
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
    pub subtitle: &'static str,
    pub medium: MediumKind,
    pub category: ToolCategory,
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
    /// Graphite/charcoal composition `(carbon, clay, wax)` summing to ~1.0 (zero for wet media).
    pub graphite_mix: [f32; 3],
    /// Burnishing rate (`bruñido`) on paper crests (`0.0..1.0`).
    pub burnish_rate: f32,
    /// Edge crispness / hardness (`0.0 = soft mop`, `1.0 = sharp dip pen/2H`).
    pub hardness: f32,
}

impl ToolProfile {
    pub const fn for_tool(kind: ToolKind) -> Self {
        match kind {
            ToolKind::WatercolorRound => Self {
                kind,
                name: "Pincel Redondo",
                subtitle: "Marta natural · punta fina y vientre equilibrado",
                medium: MediumKind::Watercolor,
                category: ToolCategory::Watercolor,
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
                subtitle: "Pelo de ardilla · gran carga para cielos y lavados",
                medium: MediumKind::Watercolor,
                category: ToolCategory::Watercolor,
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
                name: "Pincel Plano",
                subtitle: "Cincel angular · aristas nítidas y arquitectura",
                medium: MediumKind::Watercolor,
                category: ToolCategory::Watercolor,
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
                subtitle: "Rigger largo · líneas finas y detalles botánicos",
                medium: MediumKind::Watercolor,
                category: ToolCategory::Watercolor,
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
            ToolKind::WatercolorFilbert => Self {
                kind,
                name: "Lengua de Gato",
                subtitle: "Punta almendrada · pétalos y veladuras suaves",
                medium: MediumKind::Watercolor,
                category: ToolCategory::Watercolor,
                default_size_px: 56.0,
                min_size_px: 10.0,
                max_size_px: 260.0,
                default_water: 0.68,
                default_load: 0.68,
                base_aspect: 1.85,
                reservoir_capacity: 1.25,
                spacing_ratio: 0.16,
                graphite_mix: [0.0, 0.0, 0.0],
                burnish_rate: 0.0,
                hardness: 0.42,
            },
            ToolKind::WatercolorFan => Self {
                kind,
                name: "Abanico",
                subtitle: "Cerdas separadas · follaje, hierba y reflejos",
                medium: MediumKind::Watercolor,
                category: ToolCategory::Watercolor,
                default_size_px: 92.0,
                min_size_px: 22.0,
                max_size_px: 300.0,
                default_water: 0.48,
                default_load: 0.78,
                base_aspect: 3.6,
                reservoir_capacity: 0.85,
                spacing_ratio: 0.13,
                graphite_mix: [0.0, 0.0, 0.0],
                burnish_rate: 0.0,
                hardness: 0.65,
            },
            ToolKind::WatercolorDryBristle => Self {
                kind,
                name: "Cerda Seca",
                subtitle: "Pincel seco rugoso · atrapa las crestas del algodón",
                medium: MediumKind::Watercolor,
                category: ToolCategory::Watercolor,
                default_size_px: 68.0,
                min_size_px: 14.0,
                max_size_px: 280.0,
                default_water: 0.14,
                default_load: 0.82,
                base_aspect: 2.1,
                reservoir_capacity: 0.72,
                spacing_ratio: 0.15,
                graphite_mix: [0.0, 0.0, 0.0],
                burnish_rate: 0.0,
                hardness: 0.72,
            },
            ToolKind::WatercolorSplatter => Self {
                kind,
                name: "Salpicadura",
                subtitle: "Gotas y rocío húmedo · textura orgánica libre",
                medium: MediumKind::Watercolor,
                category: ToolCategory::Watercolor,
                default_size_px: 96.0,
                min_size_px: 24.0,
                max_size_px: 320.0,
                default_water: 0.82,
                default_load: 0.76,
                base_aspect: 1.0,
                reservoir_capacity: 1.60,
                spacing_ratio: 0.55,
                graphite_mix: [0.0, 0.0, 0.0],
                burnish_rate: 0.0,
                hardness: 0.60,
            },
            ToolKind::WaterBrush => Self {
                kind,
                name: "Pincel de Agua",
                subtitle: "Agua limpia · rehumedece, funde y crea floraciones",
                medium: MediumKind::Watercolor,
                category: ToolCategory::Watercolor,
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
                name: "Esponja Porosa",
                subtitle: "Esponja marina · levanta charcos, nubes y luces",
                medium: MediumKind::Watercolor,
                category: ToolCategory::Watercolor,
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
            ToolKind::GouacheOpaque => Self {
                kind,
                name: "Gouache Cubriente",
                subtitle: "Cuerpo cremoso y mate · cubre sobre veladuras secas",
                medium: MediumKind::Watercolor,
                category: ToolCategory::GouacheInk,
                default_size_px: 52.0,
                min_size_px: 8.0,
                max_size_px: 260.0,
                default_water: 0.32,
                default_load: 0.94,
                base_aspect: 1.35,
                reservoir_capacity: 1.10,
                spacing_ratio: 0.14,
                graphite_mix: [0.0, 0.0, 0.0],
                burnish_rate: 0.0,
                hardness: 0.78,
            },
            ToolKind::SumiCalligraphy => Self {
                kind,
                name: "Pincel Sumi",
                subtitle: "Tinta oriental · gran contraste y barrido seco veloz",
                medium: MediumKind::Watercolor,
                category: ToolCategory::GouacheInk,
                default_size_px: 38.0,
                min_size_px: 6.0,
                max_size_px: 220.0,
                default_water: 0.56,
                default_load: 0.96,
                base_aspect: 1.25,
                reservoir_capacity: 0.88,
                spacing_ratio: 0.12,
                graphite_mix: [0.0, 0.0, 0.0],
                burnish_rate: 0.0,
                hardness: 0.82,
            },
            ToolKind::DipPenInk => Self {
                kind,
                name: "Plumilla de Tinta",
                subtitle: "Acero fino · trazo nítido con mordida capilar sutil",
                medium: MediumKind::Watercolor,
                category: ToolCategory::GouacheInk,
                default_size_px: 9.0,
                min_size_px: 2.0,
                max_size_px: 36.0,
                default_water: 0.36,
                default_load: 0.98,
                base_aspect: 1.30,
                reservoir_capacity: 0.55,
                spacing_ratio: 0.12,
                graphite_mix: [0.0, 0.0, 0.0],
                burnish_rate: 0.0,
                hardness: 0.96,
            },
            ToolKind::Graphite2H => Self {
                kind,
                name: "Lápiz 2H",
                subtitle: "Mina dura · encaje fino bajo veladuras de acuarela",
                medium: MediumKind::Graphite,
                category: ToolCategory::DryMedia,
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
                subtitle: "Grafito equilibrado · sombreado expresivo y grano",
                medium: MediumKind::Graphite,
                category: ToolCategory::DryMedia,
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
                subtitle: "Mina blanda oscura · bruñido satinado al presionar",
                medium: MediumKind::Graphite,
                category: ToolCategory::DryMedia,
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
            ToolKind::WillowCharcoal => Self {
                kind,
                name: "Carboncillo Natural",
                subtitle: "Sauce carbonizado · negro mate aterciopelado y grano",
                medium: MediumKind::Graphite,
                category: ToolCategory::DryMedia,
                default_size_px: 26.0,
                min_size_px: 5.0,
                max_size_px: 160.0,
                default_water: 0.0,
                default_load: 0.98,
                base_aspect: 1.25,
                reservoir_capacity: 1.0,
                spacing_ratio: 0.16,
                graphite_mix: [0.96, 0.02, 0.02],
                burnish_rate: 0.0,
                hardness: 0.18,
            },
            ToolKind::KneadedEraser => Self {
                kind,
                name: "Borrador Moldeable",
                subtitle: "Goma maleable · levanta solo grafito y carboncillo",
                medium: MediumKind::Graphite,
                category: ToolCategory::DryMedia,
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
            ToolKind::MaskingFluid => Self {
                kind,
                name: "Fluido de Enmascarar",
                subtitle: "Látex líquido · reserva los blancos del papel",
                medium: MediumKind::Masking,
                category: ToolCategory::Masking,
                default_size_px: 22.0,
                min_size_px: 3.0,
                max_size_px: 180.0,
                default_water: 0.0,
                default_load: 0.0,
                base_aspect: 1.0,
                reservoir_capacity: 1.0,
                spacing_ratio: 0.12,
                graphite_mix: [0.0, 0.0, 0.0],
                burnish_rate: 0.0,
                hardness: 0.82,
            },
            ToolKind::MaskRemover => Self {
                kind,
                name: "Goma de Enmascarar",
                subtitle: "Crepé de caucho · retira la reserva y deja ver el papel",
                medium: MediumKind::Masking,
                category: ToolCategory::Masking,
                default_size_px: 40.0,
                min_size_px: 6.0,
                max_size_px: 220.0,
                default_water: 0.0,
                default_load: 0.0,
                base_aspect: 1.0,
                reservoir_capacity: 1.0,
                spacing_ratio: 0.18,
                graphite_mix: [0.0, 0.0, 0.0],
                burnish_rate: 0.0,
                hardness: 0.70,
            },
        }
    }
}

/// Fine-grained brush dynamics configurable from the compact Brush Dynamics popover.
#[derive(Copy, Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct BrushDynamics {
    /// Optical body / opacity multiplier in `[0.05, 1.0]` (controls Gouache body & glaze strength).
    pub opacity: f32,
    /// Pigment and water transfer flow multiplier in `[0.10, 1.0]`.
    pub flow: f32,
    /// Extra valley granulation boost in `[0.0, 1.0]`.
    pub granulation_boost: f32,
    /// Arc-length dab spacing multiplier in `[0.40, 2.50]`.
    pub spacing_scale: f32,
    /// Organic positional/size/angle scatter jitter in `[0.0, 1.0]`.
    pub jitter: f32,
}

impl Default for BrushDynamics {
    fn default() -> Self {
        Self {
            opacity: 1.0,
            flow: 1.0,
            granulation_boost: 0.0,
            spacing_scale: 1.0,
            jitter: 0.0,
        }
    }
}

impl BrushDynamics {
    pub fn sanitized(self) -> Self {
        let f = |v: f32, fallback: f32, lo: f32, hi: f32| {
            if v.is_finite() {
                v.clamp(lo, hi)
            } else {
                fallback
            }
        };
        Self {
            opacity: f(self.opacity, 1.0, 0.05, 1.0),
            flow: f(self.flow, 1.0, 0.10, 1.0),
            granulation_boost: f(self.granulation_boost, 0.0, 0.0, 1.0),
            spacing_scale: f(self.spacing_scale, 1.0, 0.40, 2.50),
            jitter: f(self.jitter, 0.0, 0.0, 1.0),
        }
    }
}

/// Safe viewport margins occupied by floating studio chrome (top bar, left/right rail),
/// allowing the cotton sheet to center gracefully in the unobstructed desk area.
#[derive(Copy, Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct ViewportSafeInsets {
    pub top: f32,
    pub left: f32,
    pub bottom: f32,
    pub right: f32,
}

impl ViewportSafeInsets {
    pub fn sanitized(self) -> Self {
        let f = |v: f32| {
            if v.is_finite() {
                v.clamp(0.0, 2000.0)
            } else {
                0.0
            }
        };
        Self {
            top: f(self.top),
            left: f(self.left),
            bottom: f(self.bottom),
            right: f(self.right),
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
    /// Per-brush dynamics (opacity/body, flow, granulation boost, spacing scale, organic jitter).
    pub dynamics: BrushDynamics,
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
            dynamics: BrushDynamics::default(),
        }
    }
}

/// Minimum side length in pixels for a custom canvas (`8` tiles).
pub const CUSTOM_CANVAS_MIN_SIDE: u32 = 512;
/// Maximum side length in pixels for a custom canvas (`128` tiles).
pub const CUSTOM_CANVAS_MAX_SIDE: u32 = 8192;
/// Maximum total `64x64` tiles permitted on a single canvas (`4096` tiles = 16,777,216 px).
pub const CUSTOM_CANVAS_MAX_TILES: u32 = 4096;
/// Required pixel alignment for canvas width and height (`TILE_SIZE = 64`).
pub const CANVAS_TILE_ALIGN: u32 = TILE_SIZE;

/// Validate custom canvas dimensions against studio bounds (`[512, 8192]`, multiple of `64`,
/// and `(w / 64) * (h / 64) <= 4096`).
pub fn validate_custom_canvas_dimensions(
    width: u32,
    height: u32,
) -> Result<(u32, u32), &'static str> {
    if !(CUSTOM_CANVAS_MIN_SIDE..=CUSTOM_CANVAS_MAX_SIDE).contains(&width)
        || !(CUSTOM_CANVAS_MIN_SIDE..=CUSTOM_CANVAS_MAX_SIDE).contains(&height)
    {
        return Err("custom canvas dimensions must be between 512 and 8192 px");
    }
    if !width.is_multiple_of(CANVAS_TILE_ALIGN) || !height.is_multiple_of(CANVAS_TILE_ALIGN) {
        return Err("custom canvas dimensions must be multiples of 64 px");
    }
    let tiles = (width / CANVAS_TILE_ALIGN).saturating_mul(height / CANVAS_TILE_ALIGN);
    if tiles == 0 || tiles > CUSTOM_CANVAS_MAX_TILES {
        return Err("custom canvas dimensions exceed 4096 tiles (16,777,216 px) budget");
    }
    Ok((width, height))
}

/// Clamp `width` and `height` to `[512, 8192]`, round each to the nearest `64 px` multiple,
/// and validate that the resulting tile count fits within `CUSTOM_CANVAS_MAX_TILES` (`4096`).
pub fn snap_custom_canvas_dimensions(width: u32, height: u32) -> Result<(u32, u32), &'static str> {
    let snap_side = |v: u32| -> u32 {
        let clamped = v.clamp(CUSTOM_CANVAS_MIN_SIDE, CUSTOM_CANVAS_MAX_SIDE);
        ((clamped + CANVAS_TILE_ALIGN / 2) / CANVAS_TILE_ALIGN) * CANVAS_TILE_ALIGN
    };
    let sw = snap_side(width);
    let sh = snap_side(height);
    validate_custom_canvas_dimensions(sw, sh)
}

/// Canvas resolution presets available in studio (all exact multiples of `TILE_SIZE = 64`).
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub enum CanvasSizePreset {
    #[default]
    Canvas2K,
    Canvas4K,
    CanvasA4Portrait,
    CanvasA4Landscape,
    Canvas3x2Landscape,
    /// A4 portrait at ~302 ppp (210 × 297 mm, exact multiple of 64 px) for print.
    CanvasA4Portrait300,
    /// A4 landscape at ~302 ppp for print.
    CanvasA4Landscape300,
    /// User-defined custom dimensions (validated against `[512, 8192]`, `64 px` aligned, `<= 4096` tiles).
    Custom {
        width: u32,
        height: u32,
    },
}

impl CanvasSizePreset {
    pub const fn preset_code(self) -> u32 {
        match self {
            Self::Canvas2K => 0,
            Self::Canvas4K => 1,
            Self::CanvasA4Portrait => 2,
            Self::CanvasA4Landscape => 3,
            Self::Canvas3x2Landscape => 4,
            Self::CanvasA4Portrait300 => 5,
            Self::CanvasA4Landscape300 => 6,
            Self::Custom { .. } => 7,
        }
    }

    pub const fn from_preset_code(code: u32) -> Option<Self> {
        match code {
            0 => Some(Self::Canvas2K),
            1 => Some(Self::Canvas4K),
            2 => Some(Self::CanvasA4Portrait),
            3 => Some(Self::CanvasA4Landscape),
            4 => Some(Self::Canvas3x2Landscape),
            5 => Some(Self::CanvasA4Portrait300),
            6 => Some(Self::CanvasA4Landscape300),
            _ => None,
        }
    }

    pub fn from_u32(v: u32) -> Self {
        Self::from_preset_code(v).unwrap_or(Self::Canvas2K)
    }

    pub fn dimensions(self) -> (u32, u32) {
        match self {
            Self::Canvas2K => (2048, 2048),
            Self::Canvas4K => (4096, 4096),
            Self::CanvasA4Portrait => (2048, 2880),
            Self::CanvasA4Landscape => (2880, 2048),
            Self::Canvas3x2Landscape => (3072, 2048),
            Self::CanvasA4Portrait300 => (2496, 3520),
            Self::CanvasA4Landscape300 => (3520, 2496),
            Self::Custom { width, height } => (width, height),
        }
    }

    /// Physical pixel density (`px/mm`) assuming a ~260 mm studio sheet short/reference edge.
    pub fn px_per_mm(self) -> f32 {
        match self {
            Self::Custom { width, height } => {
                if width.max(height) <= 3072 {
                    12.0
                } else {
                    16.0
                }
            }
            _ => {
                let (w, h) = self.dimensions();
                w.max(h) as f32 / 260.0
            }
        }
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
    /// Layered OpenRaster (`.ora`) archive: one sRGB PNG per layer derived as a multiplicative
    /// (or screen) filter over the real paper, plus the physical merged image (ADR-0008).
    OpenRasterLayers = 5,
    /// Layered Photoshop document (`.psd`): the same layers as OpenRaster, 8-bit sRGB.
    PhotoshopLayers = 6,
}

impl ExportFormat {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::Png16DisplayP3,
            2 => Self::Png8Srgb,
            3 => Self::JpegDisplayP3,
            4 => Self::JpegSrgb,
            5 => Self::OpenRasterLayers,
            6 => Self::PhotoshopLayers,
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

/// Optical layer blend mode for studio watercolor & mixed-media compositing.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub enum LayerBlendMode {
    /// Standard Kubelka-Munk physical stratified glazing (`Normal`).
    #[default]
    Normal = 0,
    /// Pure subtractive translucent wash darkening (`Multiplicar / Veladura`).
    MultiplyGlaze = 1,
    /// Luminous lift / screen highlight (`Pantalla / Luz`).
    ScreenLight = 2,
}

impl LayerBlendMode {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::MultiplyGlaze,
            2 => Self::ScreenLight,
            _ => Self::Normal,
        }
    }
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
    #[serde(default)]
    pub has_mask: bool,
    #[serde(default)]
    pub blend_mode: LayerBlendMode,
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

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use super::*;

    #[test]
    fn all_20_tools_roundtrip_discriminants_and_fallback_cleanly() {
        assert_eq!(ToolKind::ALL.len(), 20);

        let mut seen_ids = HashSet::new();
        for tool in ToolKind::ALL {
            let raw = tool as u32;
            assert!(
                raw < 20,
                "ToolKind::{tool:?} discriminant {raw} out of expected 0..=19 range"
            );
            assert!(
                seen_ids.insert(raw),
                "duplicate ToolKind discriminant {raw} for {tool:?}"
            );
            assert_eq!(
                ToolKind::from_u32(raw),
                tool,
                "ToolKind::from_u32({raw}) roundtrip failed"
            );
        }

        // Verify frozen .avpp compatibility IDs (0..=9) and atelier extension IDs (10..=17).
        let expected: [(u32, ToolKind); 18] = [
            (0, ToolKind::WatercolorRound),
            (1, ToolKind::WaterBrush),
            (2, ToolKind::AbsorbentSponge),
            (3, ToolKind::WatercolorMop),
            (4, ToolKind::WatercolorFlat),
            (5, ToolKind::WatercolorLiner),
            (6, ToolKind::Graphite2H),
            (7, ToolKind::Graphite2B),
            (8, ToolKind::Graphite6B),
            (9, ToolKind::KneadedEraser),
            (10, ToolKind::WatercolorFilbert),
            (11, ToolKind::WatercolorFan),
            (12, ToolKind::WatercolorDryBristle),
            (13, ToolKind::WatercolorSplatter),
            (14, ToolKind::GouacheOpaque),
            (15, ToolKind::SumiCalligraphy),
            (16, ToolKind::DipPenInk),
            (17, ToolKind::WillowCharcoal),
        ];
        for (id, kind) in expected {
            assert_eq!(kind as u32, id);
            assert_eq!(ToolKind::from_u32(id), kind);
        }

        // Out-of-range discriminants safely fall back to default WatercolorRound.
        assert_eq!(ToolKind::from_u32(18), ToolKind::MaskingFluid);
        assert_eq!(ToolKind::from_u32(19), ToolKind::MaskRemover);
        assert_eq!(ToolKind::from_u32(20), ToolKind::WatercolorRound);
        assert_eq!(ToolKind::from_u32(999), ToolKind::WatercolorRound);
        assert_eq!(ToolKind::from_u32(u32::MAX), ToolKind::WatercolorRound);
    }

    #[test]
    fn tool_categories_and_medium_routing_match_atelier_counts() {
        let mut watercolor_cat = 0usize;
        let mut gouache_ink_cat = 0usize;
        let mut dry_media_cat = 0usize;
        let mut masking_cat = 0usize;
        let mut masking_medium = 0usize;
        let mut dry_medium = 0usize;
        let mut wet_medium = 0usize;
        let mut clean_water_or_sponge = 0usize;

        for tool in ToolKind::ALL {
            match tool.category() {
                ToolCategory::Watercolor => watercolor_cat += 1,
                ToolCategory::GouacheInk => gouache_ink_cat += 1,
                ToolCategory::DryMedia => dry_media_cat += 1,
                ToolCategory::Masking => masking_cat += 1,
            }
            match tool.medium() {
                MediumKind::Graphite => {
                    assert!(tool.is_dry_media());
                    dry_medium += 1;
                }
                MediumKind::Watercolor => {
                    assert!(!tool.is_dry_media());
                    wet_medium += 1;
                }
                MediumKind::Masking => {
                    assert!(tool.is_masking());
                    assert!(!tool.is_dry_media());
                    masking_medium += 1;
                }
            }
            if tool.is_clean_water_or_sponge() {
                clean_water_or_sponge += 1;
            }
        }

        assert_eq!(watercolor_cat, 10, "expected 10 Watercolor tools");
        assert_eq!(gouache_ink_cat, 3, "expected 3 GouacheInk tools");
        assert_eq!(dry_media_cat, 5, "expected 5 DryMedia tools");
        assert_eq!(masking_cat, 2, "expected 2 Masking tools");
        assert_eq!(masking_medium, 2, "expected 2 masking-fluid instruments");
        assert_eq!(dry_medium, 5, "expected 5 dry-media instruments");
        assert_eq!(wet_medium, 13, "expected 13 wet-media instruments");
        assert_eq!(clean_water_or_sponge, 2);

        // Verify ToolCategory::from_u32 roundtrips and fallback.
        assert_eq!(ToolCategory::from_u32(0), ToolCategory::Watercolor);
        assert_eq!(ToolCategory::from_u32(1), ToolCategory::GouacheInk);
        assert_eq!(ToolCategory::from_u32(2), ToolCategory::DryMedia);
        assert_eq!(ToolCategory::from_u32(3), ToolCategory::Masking);
        assert_eq!(ToolCategory::from_u32(4), ToolCategory::Watercolor);
        assert_eq!(ToolCategory::from_u32(u32::MAX), ToolCategory::Watercolor);
    }

    #[test]
    fn all_20_tool_profiles_have_valid_bounds_metadata_and_physical_invariants() {
        let mut seen_names = HashSet::new();

        for tool in ToolKind::ALL {
            let p = tool.profile();
            assert_eq!(p.kind, tool);
            assert_eq!(p.medium, tool.medium());
            assert_eq!(p.category, tool.category());

            assert!(!p.name.trim().is_empty(), "{tool:?} missing Spanish name");
            assert!(
                !p.subtitle.trim().is_empty(),
                "{tool:?} missing Spanish subtitle"
            );
            assert!(
                seen_names.insert(p.name),
                "duplicate ToolProfile name '{}' on {tool:?}",
                p.name
            );

            assert!(p.min_size_px.is_finite() && p.min_size_px > 0.0);
            assert!(p.default_size_px.is_finite());
            assert!(p.max_size_px.is_finite());
            assert!(
                p.min_size_px < p.default_size_px && p.default_size_px < p.max_size_px,
                "{tool:?} invalid size bounds: min={}, default={}, max={}",
                p.min_size_px,
                p.default_size_px,
                p.max_size_px
            );

            assert!((0.0..=1.0).contains(&p.default_water));
            assert!((0.0..=1.0).contains(&p.default_load));
            assert!(p.base_aspect.is_finite() && p.base_aspect >= 1.0);
            assert!(p.reservoir_capacity.is_finite() && p.reservoir_capacity > 0.0);
            assert!(p.spacing_ratio.is_finite() && p.spacing_ratio > 0.0 && p.spacing_ratio <= 1.0);
            assert!((0.0..=1.0).contains(&p.burnish_rate));
            assert!((0.0..=1.0).contains(&p.hardness));

            if tool.is_dry_media() {
                assert_eq!(
                    p.default_water, 0.0,
                    "dry tool {tool:?} must have zero default water"
                );
                if tool == ToolKind::KneadedEraser {
                    assert_eq!(p.default_load, 0.0);
                    assert_eq!(p.graphite_mix, [0.0, 0.0, 0.0]);
                    assert_eq!(p.burnish_rate, 0.0);
                } else {
                    let mix_sum: f32 = p.graphite_mix.iter().sum();
                    assert!(
                        (mix_sum - 1.0).abs() < 1e-4,
                        "{tool:?} graphite_mix should sum to ~1.0, got {mix_sum}"
                    );
                }
            } else {
                assert_eq!(p.graphite_mix, [0.0, 0.0, 0.0]);
                assert_eq!(p.burnish_rate, 0.0);
            }
        }

        // Spot-check signature physical identities of the new instruments.
        let fan = ToolKind::WatercolorFan.profile();
        assert!(fan.base_aspect >= 3.0);

        let dip_pen = ToolKind::DipPenInk.profile();
        assert!(dip_pen.default_size_px <= 10.0);
        assert!(dip_pen.hardness >= 0.90);

        let charcoal = ToolKind::WillowCharcoal.profile();
        assert_eq!(charcoal.burnish_rate, 0.0);
        assert_eq!(charcoal.default_water, 0.0);
        assert!(charcoal.graphite_mix[0] >= 0.90);
        assert!(charcoal.default_load > ToolKind::Graphite6B.profile().default_load);
    }

    #[test]
    fn mixing_tray_tool_mode_roundtrips_and_falls_back_cleanly() {
        let modes = [
            (0u32, MixingTrayToolMode::MixBrush),
            (1u32, MixingTrayToolMode::WaterDropper),
            (2u32, MixingTrayToolMode::CleanWipe),
            (3u32, MixingTrayToolMode::SampleOnly),
        ];
        for (raw, mode) in modes {
            assert_eq!(mode as u32, raw);
            assert_eq!(MixingTrayToolMode::from_u32(raw), mode);
        }
        assert_eq!(
            MixingTrayToolMode::from_u32(4),
            MixingTrayToolMode::MixBrush
        );
        assert_eq!(
            MixingTrayToolMode::from_u32(u32::MAX),
            MixingTrayToolMode::MixBrush
        );
    }

    #[test]
    fn brush_dynamics_sanitized_clamps_bounds_and_recovers_non_finite_values() {
        let def = BrushDynamics::default();
        assert_eq!(def.opacity, 1.0);
        assert_eq!(def.flow, 1.0);
        assert_eq!(def.granulation_boost, 0.0);
        assert_eq!(def.spacing_scale, 1.0);
        assert_eq!(def.jitter, 0.0);
        assert_eq!(BrushConfig::default().dynamics, def);
        assert_eq!(def.sanitized(), def);

        // In-range values pass through untouched.
        let mid = BrushDynamics {
            opacity: 0.62,
            flow: 0.45,
            granulation_boost: 0.75,
            spacing_scale: 1.85,
            jitter: 0.35,
        };
        assert_eq!(mid.sanitized(), mid);

        // Below-minimum clamping.
        let low = BrushDynamics {
            opacity: -0.5,
            flow: 0.0,
            granulation_boost: -1.0,
            spacing_scale: 0.05,
            jitter: -0.25,
        }
        .sanitized();
        assert_eq!(low.opacity, 0.05);
        assert_eq!(low.flow, 0.10);
        assert_eq!(low.granulation_boost, 0.0);
        assert_eq!(low.spacing_scale, 0.40);
        assert_eq!(low.jitter, 0.0);

        // Above-maximum clamping.
        let high = BrushDynamics {
            opacity: 4.0,
            flow: 1.8,
            granulation_boost: 2.5,
            spacing_scale: 9.0,
            jitter: 3.0,
        }
        .sanitized();
        assert_eq!(high.opacity, 1.0);
        assert_eq!(high.flow, 1.0);
        assert_eq!(high.granulation_boost, 1.0);
        assert_eq!(high.spacing_scale, 2.50);
        assert_eq!(high.jitter, 1.0);

        // Non-finite values (NaN / +Inf / -Inf) fall back cleanly to defaults.
        for bad in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
            let clean = BrushDynamics {
                opacity: bad,
                flow: bad,
                granulation_boost: bad,
                spacing_scale: bad,
                jitter: bad,
            }
            .sanitized();
            assert_eq!(clean, def);
        }
    }

    #[test]
    fn viewport_safe_insets_sanitized_clamps_bounds_and_recovers_non_finite_values() {
        let def = ViewportSafeInsets::default();
        assert_eq!(def.top, 0.0);
        assert_eq!(def.left, 0.0);
        assert_eq!(def.bottom, 0.0);
        assert_eq!(def.right, 0.0);
        assert_eq!(def.sanitized(), def);

        let valid = ViewportSafeInsets {
            top: 56.0,
            left: 280.0,
            bottom: 16.0,
            right: 320.0,
        };
        assert_eq!(valid.sanitized(), valid);

        let clamped = ViewportSafeInsets {
            top: -12.0,
            left: 2500.0,
            bottom: f32::NAN,
            right: f32::INFINITY,
        }
        .sanitized();
        assert_eq!(clamped.top, 0.0);
        assert_eq!(clamped.left, 2000.0);
        assert_eq!(clamped.bottom, 0.0);
        assert_eq!(clamped.right, 0.0);

        let neg_inf = ViewportSafeInsets {
            top: f32::NEG_INFINITY,
            left: f32::NAN,
            bottom: -0.0,
            right: 2000.0,
        }
        .sanitized();
        assert_eq!(neg_inf.top, 0.0);
        assert_eq!(neg_inf.left, 0.0);
        assert_eq!(neg_inf.bottom, 0.0);
        assert_eq!(neg_inf.right, 2000.0);
    }

    #[test]
    fn custom_canvas_dimensions_validate_snap_and_serde_backwards_compat() {
        assert_eq!(CUSTOM_CANVAS_MIN_SIDE, 512);
        assert_eq!(CUSTOM_CANVAS_MAX_SIDE, 8192);
        assert_eq!(CUSTOM_CANVAS_MAX_TILES, 4096);
        assert_eq!(CANVAS_TILE_ALIGN, 64);

        // Exact valid bounds and 4096-tile extremes.
        assert_eq!(validate_custom_canvas_dimensions(512, 512), Ok((512, 512)));
        assert_eq!(
            validate_custom_canvas_dimensions(4096, 4096),
            Ok((4096, 4096))
        );
        assert_eq!(
            validate_custom_canvas_dimensions(8192, 2048),
            Ok((8192, 2048))
        );
        assert_eq!(
            validate_custom_canvas_dimensions(2048, 8192),
            Ok((2048, 8192))
        );

        // Out-of-bounds, unaligned, and over-tile-budget rejections.
        assert!(validate_custom_canvas_dimensions(0, 2048).is_err());
        assert!(validate_custom_canvas_dimensions(448, 2048).is_err());
        assert!(validate_custom_canvas_dimensions(8256, 512).is_err());
        assert!(validate_custom_canvas_dimensions(2049, 2048).is_err());
        assert!(validate_custom_canvas_dimensions(8192, 2112).is_err());
        assert!(validate_custom_canvas_dimensions(8192, 8192).is_err());

        // Snapping behavior.
        assert_eq!(snap_custom_canvas_dimensions(100, 100), Ok((512, 512)));
        assert_eq!(snap_custom_canvas_dimensions(2500, 1900), Ok((2496, 1920)));
        assert_eq!(snap_custom_canvas_dimensions(9000, 2000), Ok((8192, 1984)));
        assert!(snap_custom_canvas_dimensions(8192, 4096).is_err());

        // Preset codes and px_per_mm.
        for code in 0..=6u32 {
            let p = CanvasSizePreset::from_preset_code(code).expect("standard code");
            assert_eq!(p.preset_code(), code);
            assert_eq!(CanvasSizePreset::from_u32(code), p);
        }
        assert!(CanvasSizePreset::from_preset_code(7).is_none());
        let custom_sm = CanvasSizePreset::Custom {
            width: 2560,
            height: 1920,
        };
        assert_eq!(custom_sm.preset_code(), 7);
        assert_eq!(custom_sm.dimensions(), (2560, 1920));
        assert_eq!(custom_sm.px_per_mm(), 12.0);
        let custom_lg = CanvasSizePreset::Custom {
            width: 5120,
            height: 3072,
        };
        assert_eq!(custom_lg.px_per_mm(), 16.0);
    }
}
