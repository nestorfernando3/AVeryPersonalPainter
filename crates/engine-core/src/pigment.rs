//! Curated physical pigment catalog (3 contrasting traditional watercolor pigments)
//! with calibrated 8-band Kubelka-Munk (K, S) spectra and physical behavior metadata.

use bytemuck::{Pod, Zeroable};

use crate::spectral::{
    kubelka_compose_layers, kubelka_munk_layer, mix_kubelka_munk_ks, saunderson_apply,
    saunderson_k2_for_water, spectral_to_linear_p3, ColorP3, Spectral8, SpectralPair,
};
use crate::MAX_PIGMENT_SLOTS;

/// Warm natural cotton paper baseline reflectance spectrum used for pigment swatch previews.
const PREVIEW_PAPER_REFLECTANCE: Spectral8 =
    Spectral8::new([0.905, 0.928, 0.942, 0.952, 0.958, 0.962, 0.960, 0.954]);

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
    /// - Azul Ultramar (`PB29`): strongly granulating, low staining, transparent-leaning deep warm blue.
    /// - Amarillo Indio (`PY110`): low granulation, medium staining, highly transparent luminous golden yellow.
    /// - Tierra Sombra Tostada (`PBr7`): medium granulation, medium-high staining, semi-opaque rich warm dark earth.
    pub fn prototype_triad() -> Self {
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
            // French Ultramarine (PB29): low absorption in violet/blue (418–456 nm),
            // controlled green window (531 nm) for natural olive/leaf greens with yellow,
            // deep yellow/orange absorption (568–643 nm), subtle warm far-red tail (681 nm).
            [0.08, 0.06, 0.52, 0.92, 2.35, 3.10, 2.35, 1.15],
            [0.065, 0.075, 0.055, 0.040, 0.030, 0.030, 0.035, 0.045],
            0.84, // high granulation
            0.22, // low staining (lifts cleanly)
            0.74, // transparent-leaning
            0.88, // heavier flocculating particles
            0.68,
        );

        let indian_yellow = make(
            PigmentId::IndianYellow,
            "Amarillo Indio",
            "PY110",
            // Indian Yellow (PY110): strong absorption in violet/blue/cyan (418–493 nm),
            // glass-clear golden transmission across green/yellow/orange/red (531–681 nm).
            [4.30, 3.70, 1.95, 0.18, 0.04, 0.03, 0.03, 0.04],
            [0.018, 0.020, 0.024, 0.028, 0.034, 0.036, 0.032, 0.026],
            0.12, // minimal granulation
            0.52, // medium staining
            0.93, // highly transparent & luminous
            0.35, // light fine particles
            0.92, // lively wet-in-wet spread
        );

        let burnt_umber = make(
            PigmentId::BurntUmber,
            "Tierra Sombra Tostada",
            "PBr7",
            // Burnt Umber (PBr7): deep absorption across blue/green, warm chestnut red-orange tail,
            // substantially higher scattering S(λ) for semi-opaque body and earthy veil.
            [4.45, 4.15, 3.70, 3.05, 2.15, 1.25, 0.85, 0.72],
            [0.11, 0.13, 0.16, 0.20, 0.26, 0.31, 0.33, 0.30],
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

    /// Evaluate a wet Kubelka-Munk mixture of pigments from weighted `(PigmentId, proportion)` pairs.
    pub fn mix_wet_layer(&self, weights: &[(PigmentId, f32)], thickness: f32) -> SpectralPair {
        let mut terms: Vec<(f32, &Spectral8, &Spectral8)> = Vec::with_capacity(weights.len());
        for &(id, weight) in weights {
            let p = self.get(id);
            terms.push((weight, &p.k, &p.s));
        }
        let (k_mix, s_mix) = mix_kubelka_munk_ks(&terms);
        kubelka_munk_layer(&k_mix, &s_mix, thickness)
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

#[cfg(test)]
mod tests {
    use core::mem::size_of;

    use super::*;
    use crate::spectral::linear_p3_to_oklch;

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
}
