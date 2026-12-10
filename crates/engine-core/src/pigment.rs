//! Curated physical pigment catalog (3 contrasting traditional watercolor pigments)
//! with calibrated 8-band Kubelka-Munk (K, S) spectra and physical behavior metadata.

use bytemuck::{Pod, Zeroable};

use crate::spectral::{
    kubelka_munk_layer, saunderson_apply, spectral_to_linear_p3, ColorP3, Spectral8,
};
use crate::MAX_PIGMENT_SLOTS;

/// The 3 contrasting traditional watercolor pigments in the ticket #11 prototype.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum PigmentId {
    /// Azul Ultramar (PB29) — granulating, low staining, deep warm blue.
    #[default]
    UltramarineBlue = 0,
    /// Amarillo Indio (PY110/PY153) — transparent, luminous golden yellow.
    IndianYellow = 1,
    /// Tierra Sombra Tostada (PBr7) — semi-opaque warm dark earth.
    BurntUmber = 2,
}

impl PigmentId {
    pub const ALL: [PigmentId; 3] = [
        PigmentId::UltramarineBlue,
        PigmentId::IndianYellow,
        PigmentId::BurntUmber,
    ];

    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::IndianYellow,
            2 => Self::BurntUmber,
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
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct PigmentRecipe {
    pub slots: [f32; MAX_PIGMENT_SLOTS],
    pub water: f32,
    pub load: f32,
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

/// Built-in calibrated catalog of the 3 prototype watercolor pigments.
#[derive(Clone, Debug)]
pub struct PigmentCatalog {
    pigments: [PigmentProfile; 3],
}

impl Default for PigmentCatalog {
    fn default() -> Self {
        Self::prototype_triad()
    }
}

impl PigmentCatalog {
    /// Calibrated 3-pigment traditional triad:
    /// - Azul Ultramar (`PB29`): strongly granulating, low staining, transparent-leaning blue.
    /// - Amarillo Indio (`PY110`): highly transparent, luminous warm golden yellow.
    /// - Tierra Sombra Tostada (`PBr7`): semi-opaque earthy brown with higher scattering.
    pub fn prototype_triad() -> Self {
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
            let paper = Spectral8::new([0.91, 0.93, 0.94, 0.95, 0.955, 0.96, 0.96, 0.955]);
            let mut refl = [0.0f32; 8];
            for i in 0..8 {
                let denom = (1.0 - paper.bands[i] * layer.r.bands[i]).max(1e-5);
                refl[i] = layer.r.bands[i]
                    + (layer.t.bands[i] * layer.t.bands[i] * paper.bands[i]) / denom;
            }
            let preview_p3 =
                spectral_to_linear_p3(&saunderson_apply(&Spectral8::new(refl), 0.03, 0.06));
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
            // Low absorption in violet/blue (418–493 nm), strong absorption in yellow/orange/red
            [0.14, 0.08, 0.34, 1.35, 2.75, 3.15, 2.55, 1.45],
            [0.24, 0.28, 0.20, 0.11, 0.07, 0.06, 0.08, 0.12],
            0.84, // high granulation
            0.22, // low staining (lifts cleanly)
            0.74, // transparent
            0.88, // heavier flocculating particles
            0.68,
        );

        let indian_yellow = make(
            PigmentId::IndianYellow,
            "Amarillo Indio",
            "PY110",
            // Strong absorption in violet/blue, glass-clear in green/yellow/orange/red
            [3.85, 3.20, 1.15, 0.14, 0.04, 0.03, 0.03, 0.04],
            [0.03, 0.04, 0.04, 0.05, 0.06, 0.06, 0.05, 0.04],
            0.12, // minimal granulation
            0.54, // medium staining
            0.93, // highly transparent & luminous
            0.35, // light fine particles
            0.92, // lively wet-in-wet spread
        );

        let burnt_umber = make(
            PigmentId::BurntUmber,
            "Tierra Sombra Tostada",
            "PBr7",
            // Strong broad absorption in blue/green, moderate warm red-orange tail
            [3.60, 3.35, 2.95, 2.45, 1.85, 1.25, 0.92, 0.78],
            [0.22, 0.26, 0.30, 0.34, 0.42, 0.48, 0.50, 0.46],
            0.50, // medium granulation
            0.66, // medium-high staining
            0.40, // semi-opaque earth
            0.78, // earthy settling weight
            0.58,
        );

        Self {
            pigments: [ultramarine, indian_yellow, burnt_umber],
        }
    }

    pub fn pigments(&self) -> &[PigmentProfile; 3] {
        &self.pigments
    }

    pub fn get(&self, id: PigmentId) -> &PigmentProfile {
        &self.pigments[id.as_index()]
    }

    /// Build the full 16-slot GPU pigment table (first 3 populated with the triad).
    pub fn to_gpu_slot_table(&self) -> [PigmentGpuData; MAX_PIGMENT_SLOTS] {
        let mut table = [PigmentGpuData::default(); MAX_PIGMENT_SLOTS];
        for (i, p) in self.pigments.iter().enumerate() {
            table[i] = PigmentGpuData::from(p);
        }
        table
    }
}
