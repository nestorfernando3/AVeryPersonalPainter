//! CPU spectral upsampling for custom `+` pigments (`Transparent` / `SemiOpaque` / `Opaque`)
//! and fast non-negative least squares (NNLS) physical sampling onto the active pigment set
//! (ADR-0004 & Issue #9).

use crate::pigment::{CustomOpacityLevel, PigmentCatalog, PigmentProfile, PigmentRecipe};
use crate::spectral::{
    kubelka_compose_layers, kubelka_munk_layer, linear_p3_to_oklch, mix_kubelka_munk_ks,
    saunderson_apply, saunderson_k2_for_water, spectral_to_linear_p3, ColorP3, Spectral8,
    SpectralPair, CANONICAL_BAND_COUNT,
};
use crate::MAX_PIGMENT_SLOTS;

/// Result of physical sampling (`I`) on wet paint, mixing tray, or dried paint (`dry_RT`).
#[derive(Clone, Debug, PartialEq)]
pub struct SampledRecipeResult {
    /// Reconstructed 16-slot pigment recipe ready to load into the brush.
    pub recipe: PigmentRecipe,
    /// Display P3 preview color of the sampled mixture.
    pub preview_p3: ColorP3,
    /// True if sampled directly from wet paint / mixing tray (exact); false if NNLS-approximated from dry.
    pub exact_wet_sample: bool,
    /// True if NNLS error exceeded threshold and a custom synthetic `(K, S)` tone was generated.
    pub used_custom_fallback: bool,
    /// Perceptual error estimate (`0.0` for exact wet sample).
    pub perceptual_delta: f32,
    /// Optional synthetic `(K, S)` if `used_custom_fallback == true`.
    pub fallback_ks: Option<(Spectral8, Spectral8)>,
}

/// Smooth CPU spectral upsampler converting a Linear Display P3 target color + opacity level
/// into 8-band 2-constant Kubelka-Munk `(K(λ), S(λ))` (zero GPU LUT bytes).
pub fn upsample_p3_to_pigment_ks(
    color: ColorP3,
    opacity: CustomOpacityLevel,
) -> (Spectral8, Spectral8) {
    // Baseline smooth Gaussian-lobe reflectance reconstruction + K-M inversion;
    // Worker 1 (`v1-core-stroke`) upgrades this to exact iterative spectral fitting!
    let r = color.r.clamp(0.015, 0.96);
    let g = color.g.clamp(0.015, 0.96);
    let b = color.b.clamp(0.015, 0.96);

    let mut refl = [0.0f32; CANONICAL_BAND_COUNT];
    // Smooth interpolation across B (418-493nm), G (531-568nm), R (606-681nm)
    let weights: [[f32; 3]; CANONICAL_BAND_COUNT] = [
        [0.08, 0.02, 0.90],
        [0.02, 0.08, 0.90],
        [0.02, 0.45, 0.53],
        [0.05, 0.88, 0.07],
        [0.42, 0.56, 0.02],
        [0.82, 0.16, 0.02],
        [0.95, 0.04, 0.01],
        [0.96, 0.03, 0.01],
    ];
    for i in 0..CANONICAL_BAND_COUNT {
        refl[i] = (weights[i][0] * r + weights[i][1] * g + weights[i][2] * b).clamp(0.015, 0.96);
    }

    let s_base = match opacity {
        CustomOpacityLevel::Transparent => 0.035,
        CustomOpacityLevel::SemiOpaque => 0.28,
        CustomOpacityLevel::Opaque => 1.15,
    };

    let mut k_arr = [0.0f32; CANONICAL_BAND_COUNT];
    let mut s_arr = [0.0f32; CANONICAL_BAND_COUNT];
    for i in 0..CANONICAL_BAND_COUNT {
        let ri = refl[i];
        let s_i = s_base * (0.65 + 0.70 * ri);
        let k_i = match opacity {
            CustomOpacityLevel::Transparent => (-ri.ln()).clamp(0.02, 5.5) * 0.95,
            CustomOpacityLevel::SemiOpaque | CustomOpacityLevel::Opaque => {
                let ks = ((1.0 - ri) * (1.0 - ri)) / (2.0 * ri).max(1e-4);
                (ks * s_i).clamp(0.01, 6.0)
            }
        };
        k_arr[i] = k_i;
        s_arr[i] = s_i;
    }
    (Spectral8::new(k_arr), Spectral8::new(s_arr))
}

/// Fast CPU Non-Negative Least Squares (NNLS) projection from a dried 8-band reflectance spectrum
/// onto up to 3 physical pigments from `candidates` (ADR-0004: `< 0.2 ms`, fallback to custom `(K, S)`
/// when perceptual error exceeds threshold).
pub fn nnls_match_pigments(
    target_reflectance: &Spectral8,
    paper_reflectance: &Spectral8,
    candidates: &[PigmentProfile],
    fallback_threshold: f32,
) -> SampledRecipeResult {
    let target_p3 = spectral_to_linear_p3(target_reflectance);
    if candidates.is_empty() {
        let ks = upsample_p3_to_pigment_ks(target_p3, CustomOpacityLevel::Transparent);
        return SampledRecipeResult {
            recipe: PigmentRecipe::default(),
            preview_p3: target_p3,
            exact_wet_sample: false,
            used_custom_fallback: true,
            perceptual_delta: 0.0,
            fallback_ks: Some(ks),
        };
    }

    // Target effective optical density ln(paper / target)
    let mut target_od = [0.0f32; CANONICAL_BAND_COUNT];
    for i in 0..CANONICAL_BAND_COUNT {
        let p = paper_reflectance.bands[i].clamp(0.05, 1.0);
        let r = target_reflectance.bands[i].clamp(0.005, p);
        target_od[i] = (p / r).ln().max(0.0);
    }

    // Projected coordinate-descent NNLS in optical-density space (refined further by Worker 1).
    let n = candidates.len().min(MAX_PIGMENT_SLOTS);
    let mut weights = vec![0.0f32; n];
    for _iter in 0..24 {
        for (j, cand) in candidates.iter().take(n).enumerate() {
            let mut num = 0.0f32;
            let mut den = 1e-6f32;
            for b in 0..CANONICAL_BAND_COUNT {
                let mut pred_without = 0.0f32;
                for (m, other) in candidates.iter().take(n).enumerate() {
                    if m != j {
                        pred_without += weights[m] * other.k.bands[b];
                    }
                }
                let residual = target_od[b] - pred_without;
                let a = cand.k.bands[b];
                num += a * residual;
                den += a * a;
            }
            weights[j] = (num / den).clamp(0.0, 2.5);
        }
    }

    // Keep top 3 strongest pigments per ADR-0004.
    let mut ranked: Vec<(usize, f32)> = weights
        .iter()
        .copied()
        .enumerate()
        .filter(|&(_, w)| w > 1e-3)
        .collect();
    ranked.sort_by(|a, b| b.1.total_cmp(&a.1));
    ranked.truncate(3);

    let mut slots = [0.0f32; MAX_PIGMENT_SLOTS];
    let mut total_w = 0.0f32;
    for &(idx, w) in &ranked {
        let slot = candidates[idx].id.as_index();
        if slot < MAX_PIGMENT_SLOTS {
            slots[slot] = w;
            total_w += w;
        }
    }
    if total_w > 1e-5 {
        for s in &mut slots {
            *s /= total_w;
        }
    } else {
        slots[candidates[0].id.as_index().min(MAX_PIGMENT_SLOTS - 1)] = 1.0;
    }

    // Evaluate perceptual OKLab distance between target and matched K-M mixture.
    let mut mix_terms = Vec::new();
    for &(idx, w) in &ranked {
        mix_terms.push((w, &candidates[idx].k, &candidates[idx].s));
    }
    let preview_p3 = if mix_terms.is_empty() {
        target_p3
    } else {
        let (km, sm) = mix_kubelka_munk_ks(&mix_terms);
        let layer = kubelka_munk_layer(&km, &sm, total_w.clamp(0.05, 2.5));
        let over_paper = kubelka_compose_layers(&SpectralPair::opaque(*paper_reflectance), &layer);
        spectral_to_linear_p3(&saunderson_apply(
            &over_paper.r,
            0.03,
            saunderson_k2_for_water(0.0),
        ))
    };

    let lch_t = linear_p3_to_oklch(target_p3);
    let lch_m = linear_p3_to_oklch(preview_p3);
    let da = lch_t.c * lch_t.h.cos() - lch_m.c * lch_m.h.cos();
    let db = lch_t.c * lch_t.h.sin() - lch_m.c * lch_m.h.sin();
    let dl = lch_t.l - lch_m.l;
    // Scaled approximately to CIE ΔE scale (~100 * OKLab Euclidean distance)
    let delta_e_approx = (dl * dl + da * da + db * db).sqrt() * 100.0;

    let used_custom_fallback = delta_e_approx > fallback_threshold;
    let fallback_ks = if used_custom_fallback {
        Some(upsample_p3_to_pigment_ks(
            target_p3,
            CustomOpacityLevel::Transparent,
        ))
    } else {
        None
    };

    SampledRecipeResult {
        recipe: PigmentRecipe {
            slots,
            water: 0.62,
            load: total_w.clamp(0.25, 0.95),
        },
        preview_p3: if used_custom_fallback {
            target_p3
        } else {
            preview_p3
        },
        exact_wet_sample: false,
        used_custom_fallback,
        perceptual_delta: delta_e_approx,
        fallback_ks,
    }
}

/// Convenience helper computing Display P3 preview color of any 16-slot `PigmentRecipe`.
pub fn recipe_preview_p3(
    recipe: &PigmentRecipe,
    catalog: &PigmentCatalog,
    custom_slots: &[crate::pigment::PigmentGpuData],
    paper: &Spectral8,
) -> ColorP3 {
    let table = catalog.to_gpu_slot_table_with_custom(custom_slots);
    let mut k_sum = [0.0f32; CANONICAL_BAND_COUNT];
    let mut s_sum = [0.0f32; CANONICAL_BAND_COUNT];
    let mut w_sum = 0.0f32;
    for (i, &w) in recipe.slots.iter().enumerate() {
        if w > 1e-5 {
            w_sum += w;
            for b in 0..CANONICAL_BAND_COUNT {
                k_sum[b] += w * table[i].k[b];
                s_sum[b] += w * table[i].s[b];
            }
        }
    }
    if w_sum <= 1e-5 {
        return spectral_to_linear_p3(paper);
    }
    for b in 0..CANONICAL_BAND_COUNT {
        k_sum[b] /= w_sum;
        s_sum[b] /= w_sum;
    }
    let thickness = (0.35 + 1.15 * recipe.load) * (1.15 - 0.55 * recipe.water);
    let layer = kubelka_munk_layer(&Spectral8::new(k_sum), &Spectral8::new(s_sum), thickness);
    let over_paper = kubelka_compose_layers(&SpectralPair::opaque(*paper), &layer);
    spectral_to_linear_p3(&saunderson_apply(
        &over_paper.r,
        0.03,
        saunderson_k2_for_water(recipe.water * 0.5),
    ))
}
