//! CPU spectral upsampling for custom `+` pigments (`Transparent` / `SemiOpaque` / `Opaque`)
//! via projected damped Gauss-Newton optimization, and fast Lawson-Hanson active-set
//! Non-Negative Least Squares (NNLS) + nonlinear Kubelka-Munk reflectance refinement
//! onto the active pigment set (ADR-0004 & Issue #9).

use std::sync::OnceLock;

use crate::pigment::{CustomOpacityLevel, PigmentCatalog, PigmentProfile, PigmentRecipe};
use crate::spectral::{
    gamut_map_linear_p3_oklch, kubelka_compose_layers, kubelka_munk_layer, linear_p3_to_oklab,
    mix_kubelka_munk_ks, saunderson_apply, saunderson_inverse, saunderson_k2_for_water,
    spectral_to_linear_p3, spectral_to_linear_p3_matrix, ColorP3, Spectral8, SpectralPair,
    CANONICAL_BAND_COUNT,
};
use crate::{CUSTOM_PIGMENT_SLOT_START, MAX_PIGMENT_SLOTS};

/// Baseline warm cotton paper reflectance spectrum matching `PigmentCatalog` previews.
const CANONICAL_PAPER_REFLECTANCE: [f64; CANONICAL_BAND_COUNT] =
    [0.905, 0.928, 0.942, 0.952, 0.958, 0.962, 0.960, 0.954];

/// Dry surface Fresnel & internal Saunderson parameters used for custom-pigment K-M inversion
/// and dry physical NNLS sampling (matching GPU `composite_dirty_tiles.wgsl` and `sampling.rs`).
const DRY_SAUNDERSON_K1: f32 = 0.03;
const CUSTOM_DRY_K1: f64 = 0.03;
const CUSTOM_DRY_K2: f64 = 0.06;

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

struct UpsampleHessianCache {
    m: [[f64; CANONICAL_BAND_COUNT]; 3],
    h: [[f64; CANONICAL_BAND_COUNT]; CANONICAL_BAND_COUNT],
}

fn upsample_hessian_cache() -> &'static UpsampleHessianCache {
    static CACHE: OnceLock<UpsampleHessianCache> = OnceLock::new();
    CACHE.get_or_init(|| {
        let m_f32 = spectral_to_linear_p3_matrix();
        let mut m = [[0.0f64; CANONICAL_BAND_COUNT]; 3];
        for row in 0..3 {
            for col in 0..CANONICAL_BAND_COUNT {
                m[row][col] = m_f32[row][col] as f64;
            }
        }

        // Exact 8x8 SPD Hessian H = M^T M + λ₁ D₁^T D₁ + λ₂ D₂^T D₂.
        let lambda1 = 1.5e-4f64;
        let lambda2 = 8.0e-5f64;
        let mut h = [[0.0f64; CANONICAL_BAND_COUNT]; CANONICAL_BAND_COUNT];
        for i in 0..CANONICAL_BAND_COUNT {
            for row in &m {
                for j in 0..CANONICAL_BAND_COUNT {
                    h[i][j] += row[i] * row[j];
                }
            }
        }
        // First-difference smoothness penalty: Σ (r_{i+1} - r_i)^2
        for i in 0..(CANONICAL_BAND_COUNT - 1) {
            h[i][i] += lambda1;
            h[i + 1][i + 1] += lambda1;
            h[i][i + 1] -= lambda1;
            h[i + 1][i] -= lambda1;
        }
        // Second-difference curvature penalty: Σ (r_i - 2 r_{i+1} + r_{i+2})^2
        for i in 0..(CANONICAL_BAND_COUNT - 2) {
            let idx = [i, i + 1, i + 2];
            let coeff = [1.0, -2.0, 1.0];
            for a in 0..3 {
                for b in 0..3 {
                    h[idx[a]][idx[b]] += lambda2 * coeff[a] * coeff[b];
                }
            }
        }
        UpsampleHessianCache { m, h }
    })
}

/// Optimize a maximally smooth physical 8-band reflectance `r ∈ [0.001, 0.999]^8` whose
/// CIE 1931 2° D65 -> Linear Display P3 projection matches `color` via active-set projected
/// damped Gauss-Newton on the strictly convex regularized least-squares objective:
/// `0.5 * ||M r - c||^2 + 0.5 * λ₁ ||D₁ r||^2 + 0.5 * λ₂ ||D₂ r||^2`.
pub fn upsample_p3_to_smooth_reflectance(color: ColorP3) -> Spectral8 {
    let mapped = gamut_map_linear_p3_oklch(color);
    let target = [mapped.r as f64, mapped.g as f64, mapped.b as f64];

    let cache = upsample_hessian_cache();
    let m = &cache.m;
    let h = &cache.h;
    let mut g0 = [0.0f64; CANONICAL_BAND_COUNT];
    for i in 0..CANONICAL_BAND_COUNT {
        for ch in 0..3 {
            g0[i] += m[ch][i] * target[ch];
        }
    }

    const R_MIN: f64 = 0.001;
    const R_MAX: f64 = 0.999;

    // Warm start using smooth spectral lobe interpolation.
    const INIT_W: [[f64; 3]; CANONICAL_BAND_COUNT] = [
        [0.05, 0.02, 0.93],
        [0.02, 0.06, 0.92],
        [0.02, 0.42, 0.56],
        [0.04, 0.90, 0.06],
        [0.42, 0.56, 0.02],
        [0.84, 0.14, 0.02],
        [0.96, 0.03, 0.01],
        [0.97, 0.02, 0.01],
    ];
    let mut r = [0.0f64; CANONICAL_BAND_COUNT];
    for i in 0..CANONICAL_BAND_COUNT {
        r[i] = (INIT_W[i][0] * target[0] + INIT_W[i][1] * target[1] + INIT_W[i][2] * target[2])
            .clamp(R_MIN, R_MAX);
    }

    let eval_energy = |x: &[f64; CANONICAL_BAND_COUNT]| -> f64 {
        let mut quad = 0.0f64;
        let mut lin = 0.0f64;
        for i in 0..CANONICAL_BAND_COUNT {
            lin += g0[i] * x[i];
            let mut hx_i = 0.0f64;
            for j in 0..CANONICAL_BAND_COUNT {
                hx_i += h[i][j] * x[j];
            }
            quad += x[i] * hx_i;
        }
        0.5 * quad - lin
    };

    let mut cur_e = eval_energy(&r);

    // Projected active-set damped Gauss-Newton iterations.
    for _ in 0..24 {
        let mut grad = [0.0f64; CANONICAL_BAND_COUNT];
        for i in 0..CANONICAL_BAND_COUNT {
            let mut acc = -g0[i];
            for j in 0..CANONICAL_BAND_COUNT {
                acc += h[i][j] * r[j];
            }
            grad[i] = acc;
        }

        // Free set: indices not pinned against a box constraint by an outward gradient.
        let mut free_idx = [0usize; CANONICAL_BAND_COUNT];
        let mut free_len = 0usize;
        let mut max_proj_grad = 0.0f64;
        for i in 0..CANONICAL_BAND_COUNT {
            let pinned_lo = r[i] <= R_MIN + 1e-12 && grad[i] >= 0.0;
            let pinned_hi = r[i] >= R_MAX - 1e-12 && grad[i] <= 0.0;
            if !pinned_lo && !pinned_hi {
                free_idx[free_len] = i;
                free_len += 1;
                max_proj_grad = max_proj_grad.max(grad[i].abs());
            }
        }
        if free_len == 0 || max_proj_grad < 1e-9 {
            break;
        }

        // Build reduced SPD sub-system (H_ff + μ I) delta_f = -grad_f.
        let mut a_sub = [[0.0f64; CANONICAL_BAND_COUNT]; CANONICAL_BAND_COUNT];
        let mut b_sub = [0.0f64; CANONICAL_BAND_COUNT];
        for r_i in 0..free_len {
            let gi = free_idx[r_i];
            b_sub[r_i] = -grad[gi];
            for c_j in 0..free_len {
                let gj = free_idx[c_j];
                a_sub[r_i][c_j] = h[gi][gj];
            }
            a_sub[r_i][r_i] += 1e-10;
        }

        let mut delta_sub = [0.0f64; CANONICAL_BAND_COUNT];
        if !solve_spd_cholesky(&a_sub, &b_sub, free_len, &mut delta_sub) {
            // Fallback to steepest descent on free set if numerically ill-conditioned.
            delta_sub[..free_len].copy_from_slice(&b_sub[..free_len]);
        }

        let mut step = [0.0f64; CANONICAL_BAND_COUNT];
        for r_i in 0..free_len {
            step[free_idx[r_i]] = delta_sub[r_i];
        }

        // Projected backtracking line search guaranteeing strict descent.
        let mut alpha = 1.0f64;
        let mut accepted = false;
        for _ in 0..14 {
            let mut r_try = [0.0f64; CANONICAL_BAND_COUNT];
            for i in 0..CANONICAL_BAND_COUNT {
                r_try[i] = (r[i] + alpha * step[i]).clamp(R_MIN, R_MAX);
            }
            let try_e = eval_energy(&r_try);
            if try_e < cur_e - 1e-14 {
                r = r_try;
                cur_e = try_e;
                accepted = true;
                break;
            }
            alpha *= 0.5;
        }
        if !accepted {
            break;
        }
    }

    let mut out = [0.0f32; CANONICAL_BAND_COUNT];
    for i in 0..CANONICAL_BAND_COUNT {
        out[i] = r[i].clamp(R_MIN, R_MAX) as f32;
    }
    Spectral8::new(out)
}

/// Evaluate single-band Kubelka-Munk reflectance of a paint film `(k, s)` at thickness `d`
/// layered over an opaque substrate of reflectance `r_paper`.
#[inline]
fn km_band_over_paper(k: f64, s: f64, d: f64, r_paper: f64) -> f64 {
    let (r_lay, t_lay) = if s <= 1e-12 * k.max(1.0) {
        (0.0, (-k * d).exp())
    } else {
        let u = k / s;
        if u <= 1e-12 {
            let sd = s * d;
            (sd / (1.0 + sd), 1.0 / (1.0 + sd))
        } else {
            let a = 1.0 + u;
            let b = (u * (u + 2.0)).sqrt();
            let bsd = b * s * d;
            let one_minus_e = -(-2.0 * bsd).exp_m1();
            let denom = a * one_minus_e + b * (2.0 - one_minus_e);
            (one_minus_e / denom, (2.0 * b * (-bsd).exp()) / denom)
        }
    };
    let denom = (1.0 - r_paper * r_lay).max(1e-9);
    (r_lay + (t_lay * t_lay * r_paper) / denom).clamp(0.0, 1.0)
}

/// Smooth CPU spectral upsampler converting a Linear Display P3 target color + opacity level
/// into 8-band 2-constant Kubelka-Munk `(K(λ), S(λ))` (zero GPU LUT bytes).
///
/// Stage 1 solves a box-constrained smooth spectral optimization problem via projected
/// damped Gauss-Newton so `spectral_to_linear_p3(r_opt)` closely reproduces `color` across
/// Display P3. Stage 2 inverts `r_opt` band-by-band through the exact dry Saunderson +
/// Kubelka-Munk composition over cotton paper (`d = 1.0`) for `Transparent`, `SemiOpaque`,
/// or `Opaque` scattering profiles.
pub fn upsample_p3_to_pigment_ks(
    color: ColorP3,
    opacity: CustomOpacityLevel,
) -> (Spectral8, Spectral8) {
    let r_opt = upsample_p3_to_smooth_reflectance(color);

    let mut k_arr = [0.0f32; CANONICAL_BAND_COUNT];
    let mut s_arr = [0.0f32; CANONICAL_BAND_COUNT];

    for i in 0..CANONICAL_BAND_COUNT {
        let r_ext = (r_opt.bands[i] as f64).clamp(0.001, 0.999);
        // Invert dry Saunderson boundary correction to obtain target internal reflectance.
        let y = ((r_ext - CUSTOM_DRY_K1) / (1.0 - CUSTOM_DRY_K1)).clamp(0.001, 0.995);
        let r_int_target = (y / (1.0 - CUSTOM_DRY_K2 + CUSTOM_DRY_K2 * y)).clamp(0.001, 0.995);

        // Physically calibrated scattering spectrum respecting the 3 discrete opacity levels.
        let s_i = match opacity {
            CustomOpacityLevel::Transparent => 0.018 + 0.028 * r_int_target,
            CustomOpacityLevel::SemiOpaque => 0.16 + 0.36 * r_int_target,
            CustomOpacityLevel::Opaque => 0.65 + 1.85 * r_int_target,
        };

        // Monotone 1D bisection for exact absorption K_i >= 0.005 matching r_int_target at d = 1.0.
        let r_paper = CANONICAL_PAPER_REFLECTANCE[i];
        let mut lo = 0.005f64;
        let mut hi = 32.0f64;
        if km_band_over_paper(lo, s_i, 1.0, r_paper) <= r_int_target {
            k_arr[i] = lo as f32;
            s_arr[i] = s_i as f32;
            continue;
        }
        if km_band_over_paper(hi, s_i, 1.0, r_paper) >= r_int_target {
            k_arr[i] = hi as f32;
            s_arr[i] = s_i as f32;
            continue;
        }
        for _ in 0..24 {
            let mid = 0.5 * (lo + hi);
            let r_mid = km_band_over_paper(mid, s_i, 1.0, r_paper);
            if r_mid > r_int_target {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        k_arr[i] = (0.5 * (lo + hi)) as f32;
        s_arr[i] = s_i as f32;
    }

    (Spectral8::new(k_arr), Spectral8::new(s_arr))
}

/// Fast CPU Lawson-Hanson active-set Non-Negative Least Squares (NNLS) projection in
/// internal optical-density space followed by damped Gauss-Newton refinement in exact
/// external dry Kubelka-Munk + Saunderson reflectance space (`saunderson_inverse(paper)` ->
/// Kubelka-Munk -> `saunderson_apply(..., 0.03, k2_dry)`), returning 1–3 real physical
/// pigments from `candidates` in `< 0.2 ms` (ADR-0004), with automatic custom `(K, S)`
/// fallback when perceptual error exceeds `fallback_threshold`.
///
/// Both `target_reflectance` and `paper_reflectance` are measured **external** dry
/// reflectances (matching `sampling.rs`, `upsample_p3_to_pigment_ks`, and `recipe_preview_p3`).
pub fn nnls_match_pigments(
    target_reflectance: &Spectral8,
    paper_reflectance: &Spectral8,
    candidates: &[PigmentProfile],
    fallback_threshold: f32,
) -> SampledRecipeResult {
    let target_clean = sanitize_reflectance(target_reflectance);
    let paper_clean = sanitize_paper_reflectance(paper_reflectance);
    let target_p3 = spectral_to_linear_p3(&target_clean);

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

    let n = candidates.len().min(MAX_PIGMENT_SLOTS);
    let k2_dry = saunderson_k2_for_water(0.0);
    let paper_internal = saunderson_inverse(&paper_clean, DRY_SAUNDERSON_K1, k2_dry);
    let target_internal = saunderson_inverse(&target_clean, DRY_SAUNDERSON_K1, k2_dry);
    let paper_pair = SpectralPair::opaque(paper_internal);

    // Step 1: Build exact effective optical-density dictionary A (8 x n) and target b (8)
    // in internal Kubelka-Munk space (post Saunderson inversion, free of the Fresnel floor).
    const D_REF: f32 = 0.5;
    let mut a_mat = [[0.0f64; MAX_PIGMENT_SLOTS]; CANONICAL_BAND_COUNT];
    for (j, cand) in candidates.iter().take(n).enumerate() {
        let lay = kubelka_munk_layer(&cand.k, &cand.s, D_REF);
        let over = kubelka_compose_layers(&paper_pair, &lay);
        for band in 0..CANONICAL_BAND_COUNT {
            let p = (paper_internal.bands[band] as f64).max(1e-3);
            let r = (over.r.bands[band] as f64).clamp(5e-4, 1.0);
            a_mat[band][j] = ((p / r).ln().max(0.0)) / (D_REF as f64);
        }
    }

    let mut target_od = [0.0f64; CANONICAL_BAND_COUNT];
    for band in 0..CANONICAL_BAND_COUNT {
        let p = (paper_internal.bands[band] as f64).max(1e-3);
        let r = (target_internal.bands[band] as f64).clamp(5e-4, 1.0);
        target_od[band] = (p / r).ln().max(0.0);
    }

    // Precompute Gram matrix G = A^T A and A^T b once so backward stepwise NNLS re-solves
    // assemble Cholesky sub-systems in O(1) per entry without re-dot-producting 8 bands.
    let mut gram = [[0.0f64; MAX_PIGMENT_SLOTS]; MAX_PIGMENT_SLOTS];
    let mut atb_full = [0.0f64; MAX_PIGMENT_SLOTS];
    for i in 0..n {
        let mut ab = 0.0f64;
        for row in 0..CANONICAL_BAND_COUNT {
            ab += a_mat[row][i] * target_od[row];
        }
        atb_full[i] = ab;
        for j in i..n {
            let mut g = 0.0f64;
            for band in &a_mat {
                g += band[i] * band[j];
            }
            gram[i][j] = g;
            gram[j][i] = g;
        }
    }

    // Step 2: Exact Lawson-Hanson active-set NNLS in optical-density space.
    let all_mask = [true; MAX_PIGMENT_SLOTS];
    let nnls_weights = lawson_hanson_nnls(&a_mat, &target_od, &gram, &atb_full, n, &all_mask);

    // Collect active pigments on the stack and enforce the ADR-0004 1..=3 pigment sparsity cap
    // via backward stepwise NNLS re-solving rather than uncalibrated truncation.
    let mut active = [(0usize, 0.0f64); MAX_PIGMENT_SLOTS];
    let mut active_len = 0usize;
    for (i, &w) in nnls_weights.iter().enumerate().take(n) {
        if w > 1e-4 {
            active[active_len] = (i, w);
            active_len += 1;
        }
    }
    active[..active_len].sort_by(|a, b| b.1.total_cmp(&a.1));

    if active_len > 3 {
        // Keep up to top 6 OD candidates and iteratively drop the least-essential pigment.
        let mut keep_len = active_len.min(6);
        let mut keep_indices = [0usize; 6];
        for i in 0..keep_len {
            keep_indices[i] = active[i].0;
        }
        while keep_len > 3 {
            let mut best_drop_pos = 0usize;
            let mut best_err = f64::INFINITY;
            for drop_pos in 0..keep_len {
                let mut mask = [false; MAX_PIGMENT_SLOTS];
                for (pos, &idx) in keep_indices.iter().enumerate().take(keep_len) {
                    if pos != drop_pos {
                        mask[idx] = true;
                    }
                }
                let sub_w = lawson_hanson_nnls(&a_mat, &target_od, &gram, &atb_full, n, &mask);
                let err = od_residual_sq(&a_mat, &target_od, n, &sub_w);
                if err < best_err {
                    best_err = err;
                    best_drop_pos = drop_pos;
                }
            }
            for pos in best_drop_pos..(keep_len - 1) {
                keep_indices[pos] = keep_indices[pos + 1];
            }
            keep_len -= 1;
        }
        let mut mask = [false; MAX_PIGMENT_SLOTS];
        for &idx in keep_indices.iter().take(keep_len) {
            mask[idx] = true;
        }
        let refit = lawson_hanson_nnls(&a_mat, &target_od, &gram, &atb_full, n, &mask);
        active_len = 0;
        for &idx in keep_indices.iter().take(keep_len) {
            if refit[idx] > 1e-4 {
                active[active_len] = (idx, refit[idx]);
                active_len += 1;
            }
        }
    }

    // Handle pure white / near-paper / bright-scatterer targets where OD weights are empty.
    if active_len == 0 {
        let mut best_idx = 0usize;
        let mut best_w = 0.25f64;
        let mut best_mse = f64::INFINITY;
        for (j, _) in candidates.iter().take(n).enumerate() {
            let w_guess = (atb_full[j] / (gram[j][j] + 1e-9)).clamp(0.05, 2.0);
            let pred = eval_mix_reflectance(candidates, &paper_pair, &[(j, w_guess)]);
            let mse = spectral_mse(&pred, &target_clean);
            if mse < best_mse {
                best_mse = mse;
                best_idx = j;
                best_w = w_guess;
            }
        }
        active[0] = (best_idx, best_w);
        active_len = 1;
    }

    // Step 3: Nonlinear Kubelka-Munk reflectance refinement (projected damped Gauss-Newton).
    let mut selected = [(0usize, 0.0f64); 4];
    let mut selected_len = active_len.min(3);
    selected[..selected_len].copy_from_slice(&active[..selected_len]);
    refine_weights_km_reflectance(
        candidates,
        &paper_pair,
        &target_clean,
        &mut selected[..selected_len],
        4,
    );

    // If a high-scattering opaque white candidate (e.g. PW6) exists and wasn't selected by
    // pure absorption OD, test adding it for bright/pastel mixtures and keep only if it helps.
    if selected_len < 3 {
        let cur_pred = eval_mix_reflectance(candidates, &paper_pair, &selected[..selected_len]);
        let cur_mse = spectral_mse(&cur_pred, &target_clean);
        if cur_mse > 1e-5 {
            if let Some((white_idx, _)) = candidates.iter().take(n).enumerate().find(|(j, c)| {
                c.s.mean() > 1.0
                    && c.k.mean() < 0.1
                    && !selected[..selected_len].iter().any(|&(idx, _)| idx == *j)
            }) {
                let mut with_white = selected;
                let with_white_len = selected_len + 1;
                with_white[selected_len] = (white_idx, 0.25);
                refine_weights_km_reflectance(
                    candidates,
                    &paper_pair,
                    &target_clean,
                    &mut with_white[..with_white_len],
                    4,
                );
                let new_pred =
                    eval_mix_reflectance(candidates, &paper_pair, &with_white[..with_white_len]);
                let new_mse = spectral_mse(&new_pred, &target_clean);
                if new_mse + 1e-5 < cur_mse * 0.85 {
                    selected = with_white;
                    selected_len = with_white_len;
                }
            }
        }
    }

    // Prune negligible numerical dust (< 1.5% relative weight) if dropping it preserves color match.
    let mut write_idx = 0usize;
    for read_idx in 0..selected_len {
        if selected[read_idx].1 > 1e-4 {
            selected[write_idx] = selected[read_idx];
            write_idx += 1;
        }
    }
    selected_len = write_idx;
    selected[..selected_len].sort_by(|a, b| b.1.total_cmp(&a.1));
    while selected_len > 1 {
        let sum_w: f64 = selected[..selected_len].iter().map(|&(_, w)| w).sum();
        let smallest_w = selected[selected_len - 1].1;
        if sum_w > 1e-6 && smallest_w / sum_w < 0.015 {
            let cur_pred = eval_mix_reflectance(candidates, &paper_pair, &selected[..selected_len]);
            let cur_de = oklab_delta_e(target_p3, spectral_to_linear_p3(&cur_pred));
            let mut trimmed = selected;
            let trimmed_len = selected_len - 1;
            refine_weights_km_reflectance(
                candidates,
                &paper_pair,
                &target_clean,
                &mut trimmed[..trimmed_len],
                3,
            );
            let trim_pred = eval_mix_reflectance(candidates, &paper_pair, &trimmed[..trimmed_len]);
            let trim_de = oklab_delta_e(target_p3, spectral_to_linear_p3(&trim_pred));
            if trim_de <= cur_de + 0.20 && trim_de < 0.50 {
                selected = trimmed;
                selected_len = trimmed_len;
                continue;
            }
        }
        break;
    }

    // Build normalized 16-slot PigmentRecipe.
    let mut slots = [0.0f32; MAX_PIGMENT_SLOTS];
    let mut total_w = 0.0f64;
    for &(idx, w) in &selected[..selected_len] {
        let slot = candidates[idx].id.as_index();
        if slot < MAX_PIGMENT_SLOTS && w > 0.0 {
            slots[slot] += w as f32;
            total_w += w;
        }
    }
    if total_w > 1e-5 {
        let inv = 1.0 / (total_w as f32);
        for s in &mut slots {
            *s *= inv;
        }
    } else {
        slots[candidates[0].id.as_index().min(MAX_PIGMENT_SLOTS - 1)] = 1.0;
    }

    let matched_refl = eval_mix_reflectance(candidates, &paper_pair, &selected[..selected_len]);
    let matched_p3 = spectral_to_linear_p3(&matched_refl);
    let delta_e_approx = oklab_delta_e(target_p3, matched_p3);

    let threshold = if fallback_threshold.is_finite() {
        fallback_threshold.max(0.0)
    } else {
        2.0
    };
    let used_custom_fallback = delta_e_approx > threshold;
    let fallback_ks = if used_custom_fallback {
        Some(upsample_p3_to_pigment_ks(
            target_p3,
            CustomOpacityLevel::Transparent,
        ))
    } else {
        None
    };

    // Map optical weight `total_w` consistently onto `recipe.load` (aligned with `recipe_preview_p3`).
    let load = (((total_w as f32) / 0.809 - 0.35) / 1.15).clamp(0.18, 0.96);

    SampledRecipeResult {
        recipe: PigmentRecipe {
            slots,
            water: 0.62,
            load,
        },
        preview_p3: if used_custom_fallback {
            target_p3
        } else {
            matched_p3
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
    let paper_clean = sanitize_reflectance(paper);
    let all_pigments = catalog.all_pigments();
    let mut k_sum = [0.0f32; CANONICAL_BAND_COUNT];
    let mut s_sum = [0.0f32; CANONICAL_BAND_COUNT];
    let mut w_sum = 0.0f32;
    for (i, &w) in recipe.slots.iter().enumerate() {
        if w.is_finite() && w > 1e-5 {
            w_sum += w;
            if i < all_pigments.len() {
                let p = &all_pigments[i];
                for b in 0..CANONICAL_BAND_COUNT {
                    k_sum[b] += w * p.k.bands[b];
                    s_sum[b] += w * p.s.bands[b];
                }
            } else if i >= CUSTOM_PIGMENT_SLOT_START {
                let custom_idx = i - CUSTOM_PIGMENT_SLOT_START;
                if let Some(custom) = custom_slots.get(custom_idx) {
                    for b in 0..CANONICAL_BAND_COUNT {
                        let kb = if custom.k[b].is_finite() && custom.k[b] > 0.0 {
                            custom.k[b]
                        } else {
                            0.0
                        };
                        let sb = if custom.s[b].is_finite() && custom.s[b] > 0.0 {
                            custom.s[b]
                        } else {
                            0.0
                        };
                        k_sum[b] += w * kb;
                        s_sum[b] += w * sb;
                    }
                }
            }
        }
    }
    if !w_sum.is_finite() || w_sum <= 1e-5 {
        return spectral_to_linear_p3(&paper_clean);
    }
    for b in 0..CANONICAL_BAND_COUNT {
        k_sum[b] /= w_sum;
        s_sum[b] /= w_sum;
    }
    let clean_load = if recipe.load.is_finite() {
        recipe.load.clamp(0.0, 1.0)
    } else {
        0.5
    };
    let clean_water = if recipe.water.is_finite() {
        recipe.water.clamp(0.0, 1.0)
    } else {
        0.5
    };
    let thickness = (0.35 + 1.15 * clean_load) * (1.15 - 0.55 * clean_water);
    let layer = kubelka_munk_layer(&Spectral8::new(k_sum), &Spectral8::new(s_sum), thickness);
    let k2_dry = saunderson_k2_for_water(0.0);
    let paper_internal = saunderson_inverse(&paper_clean, DRY_SAUNDERSON_K1, k2_dry);
    let over_paper = kubelka_compose_layers(&SpectralPair::opaque(paper_internal), &layer);
    spectral_to_linear_p3(&saunderson_apply(
        &over_paper.r,
        DRY_SAUNDERSON_K1,
        saunderson_k2_for_water(clean_water * 0.5),
    ))
}

#[inline]
fn sanitize_reflectance(r: &Spectral8) -> Spectral8 {
    let mut bands = [0.0f32; CANONICAL_BAND_COUNT];
    for i in 0..CANONICAL_BAND_COUNT {
        let v = r.bands[i];
        bands[i] = if v.is_finite() {
            v.clamp(0.0, 1.0)
        } else {
            0.0
        };
    }
    Spectral8::new(bands)
}

#[inline]
fn sanitize_paper_reflectance(r: &Spectral8) -> Spectral8 {
    let mut bands = [0.0f32; CANONICAL_BAND_COUNT];
    for i in 0..CANONICAL_BAND_COUNT {
        let v = r.bands[i];
        bands[i] = if v.is_finite() {
            v.clamp(0.05, 1.0)
        } else {
            0.95
        };
    }
    Spectral8::new(bands)
}

/// Approximate CIE ΔE perceptual distance via OKLab Euclidean norm (~100 * ||ΔOKLab||).
#[inline]
fn oklab_delta_e(a: ColorP3, b: ColorP3) -> f32 {
    let [la, aa, ba] = linear_p3_to_oklab(a);
    let [lb, ab, bb] = linear_p3_to_oklab(b);
    let dl = la - lb;
    let da = aa - ab;
    let db = ba - bb;
    (dl * dl + da * da + db * db).sqrt() * 100.0
}

#[inline]
fn spectral_mse(a: &Spectral8, b: &Spectral8) -> f64 {
    let mut acc = 0.0f64;
    for i in 0..CANONICAL_BAND_COUNT {
        let d = (a.bands[i] - b.bands[i]) as f64;
        acc += d * d;
    }
    acc / (CANONICAL_BAND_COUNT as f64)
}

/// Evaluate exact external dry 2-constant Kubelka-Munk + Saunderson reflectance of weighted
/// candidate pigments layered over `paper_pair` (whose `.r` is internal paper reflectance).
fn eval_mix_reflectance(
    candidates: &[PigmentProfile],
    paper_pair: &SpectralPair,
    selected: &[(usize, f64)],
) -> Spectral8 {
    let k2_dry = saunderson_k2_for_water(0.0);
    let mut terms: [(f32, &Spectral8, &Spectral8); MAX_PIGMENT_SLOTS] =
        [(0.0, &Spectral8::ZERO, &Spectral8::ZERO); MAX_PIGMENT_SLOTS];
    let mut count = 0usize;
    for &(idx, w) in selected {
        if w > 0.0 && idx < candidates.len() && count < MAX_PIGMENT_SLOTS {
            terms[count] = (w as f32, &candidates[idx].k, &candidates[idx].s);
            count += 1;
        }
    }
    let over_internal = if count == 0 {
        paper_pair.r
    } else {
        let (km, sm) = mix_kubelka_munk_ks(&terms[..count]);
        let layer = kubelka_munk_layer(&km, &sm, 1.0);
        kubelka_compose_layers(paper_pair, &layer).r
    };
    saunderson_apply(&over_internal, DRY_SAUNDERSON_K1, k2_dry)
}

/// Projected damped Gauss-Newton refinement in exact Kubelka-Munk reflectance space
/// for a sparse active set (`k <= 3`).
fn refine_weights_km_reflectance(
    candidates: &[PigmentProfile],
    paper_pair: &SpectralPair,
    target: &Spectral8,
    selected: &mut [(usize, f64)],
    max_iters: usize,
) {
    let k = selected.len();
    if k == 0 || k > CANONICAL_BAND_COUNT {
        return;
    }

    let mut cur_pred = eval_mix_reflectance(candidates, paper_pair, selected);
    let mut cur_mse = spectral_mse(&cur_pred, target);

    for _ in 0..max_iters {
        if cur_mse < 1e-11 {
            break;
        }

        // Residual r = target - pred (8-vector).
        let mut res = [0.0f64; CANONICAL_BAND_COUNT];
        for b in 0..CANONICAL_BAND_COUNT {
            res[b] = (target.bands[b] - cur_pred.bands[b]) as f64;
        }

        // Numerical Jacobian J (8 x k) via forward finite difference.
        let mut jac = [[0.0f64; CANONICAL_BAND_COUNT]; CANONICAL_BAND_COUNT];
        let mut probe_sel = [(0usize, 0.0f64); CANONICAL_BAND_COUNT];
        probe_sel[..k].copy_from_slice(&selected[..k]);
        for col in 0..k {
            let orig_w = selected[col].1;
            let eps = (1e-4 * orig_w.max(0.05)).max(1e-5);
            probe_sel[col].1 = orig_w + eps;
            let p_plus = eval_mix_reflectance(candidates, paper_pair, &probe_sel[..k]);
            probe_sel[col].1 = orig_w;
            for b in 0..CANONICAL_BAND_COUNT {
                jac[b][col] = ((p_plus.bands[b] - cur_pred.bands[b]) as f64) / eps;
            }
        }

        // Normal equations: (J^T J + λ I) dw = J^T res
        let mut jtj = [[0.0f64; CANONICAL_BAND_COUNT]; CANONICAL_BAND_COUNT];
        let mut jtr = [0.0f64; CANONICAL_BAND_COUNT];
        for i in 0..k {
            for b in 0..CANONICAL_BAND_COUNT {
                jtr[i] += jac[b][i] * res[b];
                for j in 0..k {
                    jtj[i][j] += jac[b][i] * jac[b][j];
                }
            }
            jtj[i][i] += 1e-5;
        }

        let mut dw = [0.0f64; CANONICAL_BAND_COUNT];
        if !solve_spd_cholesky(&jtj, &jtr, k, &mut dw) {
            break;
        }

        // Projected backtracking line search onto [0.0, 5.0].
        let mut alpha = 1.0f64;
        let mut improved = false;
        for _ in 0..6 {
            for i in 0..k {
                probe_sel[i] = (
                    selected[i].0,
                    (selected[i].1 + alpha * dw[i]).clamp(0.0, 5.0),
                );
            }
            let try_pred = eval_mix_reflectance(candidates, paper_pair, &probe_sel[..k]);
            let try_mse = spectral_mse(&try_pred, target);
            if try_mse < cur_mse - 1e-12 {
                for i in 0..k {
                    selected[i].1 = probe_sel[i].1;
                }
                cur_pred = try_pred;
                cur_mse = try_mse;
                improved = true;
                break;
            }
            alpha *= 0.5;
        }
        if !improved {
            break;
        }
    }
}

/// Exact Lawson-Hanson (1974) active-set Non-Negative Least Squares solver for
/// `min_{x >= 0} ||A x - b||_2^2` with `m = 8` rows and `n <= 16` columns, restricted
/// to columns where `allowed[j] == true`.
fn lawson_hanson_nnls(
    a: &[[f64; MAX_PIGMENT_SLOTS]; CANONICAL_BAND_COUNT],
    b: &[f64; CANONICAL_BAND_COUNT],
    gram: &[[f64; MAX_PIGMENT_SLOTS]; MAX_PIGMENT_SLOTS],
    atb_full: &[f64; MAX_PIGMENT_SLOTS],
    n: usize,
    allowed: &[bool; MAX_PIGMENT_SLOTS],
) -> [f64; MAX_PIGMENT_SLOTS] {
    let mut x = [0.0f64; MAX_PIGMENT_SLOTS];
    let mut passive = [false; MAX_PIGMENT_SLOTS];

    for _outer in 0..(3 * n.max(1)) {
        // Compute residual r = b - A x and gradient w = A^T r.
        let mut r = [0.0f64; CANONICAL_BAND_COUNT];
        for row in 0..CANONICAL_BAND_COUNT {
            let mut ax = 0.0f64;
            for col in 0..n {
                if passive[col] {
                    ax += a[row][col] * x[col];
                }
            }
            r[row] = b[row] - ax;
        }

        let mut best_col: Option<usize> = None;
        let mut best_grad = 1e-7f64;
        let mut passive_count = 0usize;
        for col in 0..n {
            if passive[col] {
                passive_count += 1;
                continue;
            }
            if !allowed[col] {
                continue;
            }
            let mut w_j = 0.0f64;
            for row in 0..CANONICAL_BAND_COUNT {
                w_j += a[row][col] * r[row];
            }
            if w_j > best_grad {
                best_grad = w_j;
                best_col = Some(col);
            }
        }

        // Stop if KKT conditions are satisfied or passive set spans all 8 spectral bands.
        let Some(enter_col) = best_col else {
            break;
        };
        if passive_count >= CANONICAL_BAND_COUNT {
            break;
        }
        passive[enter_col] = true;

        // Inner loop: solve unconstrained least squares on passive set P, projecting back if any z_j <= 0.
        for _inner in 0..(n + 2) {
            let mut p_idx = [0usize; CANONICAL_BAND_COUNT];
            let mut p_len = 0usize;
            for (col, &is_p) in passive.iter().enumerate().take(n) {
                if is_p && p_len < CANONICAL_BAND_COUNT {
                    p_idx[p_len] = col;
                    p_len += 1;
                }
            }
            if p_len == 0 {
                break;
            }

            let mut ata = [[0.0f64; CANONICAL_BAND_COUNT]; CANONICAL_BAND_COUNT];
            let mut atb = [0.0f64; CANONICAL_BAND_COUNT];
            for i in 0..p_len {
                let ci = p_idx[i];
                atb[i] = atb_full[ci];
                for j in 0..p_len {
                    ata[i][j] = gram[ci][p_idx[j]];
                }
                ata[i][i] += 1e-10;
            }

            let mut z_p = [0.0f64; CANONICAL_BAND_COUNT];
            if !solve_spd_cholesky(&ata, &atb, p_len, &mut z_p) {
                passive[enter_col] = false;
                break;
            }

            let mut all_positive = true;
            for &zv in z_p.iter().take(p_len) {
                if zv <= 0.0 {
                    all_positive = false;
                    break;
                }
            }

            if all_positive {
                x = [0.0; MAX_PIGMENT_SLOTS];
                for i in 0..p_len {
                    x[p_idx[i]] = z_p[i].min(5.0);
                }
                break;
            }

            let mut alpha = 1.0f64;
            for i in 0..p_len {
                let ci = p_idx[i];
                if z_p[i] <= 0.0 {
                    let denom = x[ci] - z_p[i];
                    if denom > 1e-12 {
                        alpha = alpha.min(x[ci] / denom);
                    } else {
                        alpha = 0.0;
                    }
                }
            }

            for i in 0..p_len {
                let ci = p_idx[i];
                x[ci] += alpha * (z_p[i] - x[ci]);
                if x[ci] <= 1e-10 {
                    x[ci] = 0.0;
                    passive[ci] = false;
                }
            }
        }
    }

    x
}

fn od_residual_sq(
    a: &[[f64; MAX_PIGMENT_SLOTS]; CANONICAL_BAND_COUNT],
    b: &[f64; CANONICAL_BAND_COUNT],
    n: usize,
    x: &[f64; MAX_PIGMENT_SLOTS],
) -> f64 {
    let mut acc = 0.0f64;
    for row in 0..CANONICAL_BAND_COUNT {
        let mut pred = 0.0f64;
        for col in 0..n {
            pred += a[row][col] * x[col];
        }
        let d = b[row] - pred;
        acc += d * d;
    }
    acc
}

/// Solve symmetric positive-definite linear system `A x = b` of dimension `dim <= 8` via Cholesky.
fn solve_spd_cholesky(
    a: &[[f64; CANONICAL_BAND_COUNT]; CANONICAL_BAND_COUNT],
    b: &[f64; CANONICAL_BAND_COUNT],
    dim: usize,
    out: &mut [f64; CANONICAL_BAND_COUNT],
) -> bool {
    let mut l = [[0.0f64; CANONICAL_BAND_COUNT]; CANONICAL_BAND_COUNT];
    for i in 0..dim {
        for j in 0..=i {
            let mut sum = a[i][j];
            for k in 0..j {
                sum -= l[i][k] * l[j][k];
            }
            if i == j {
                if sum <= 1e-15 || !sum.is_finite() {
                    return false;
                }
                l[i][j] = sum.sqrt();
            } else {
                l[i][j] = sum / l[j][j];
            }
        }
    }

    // Forward substitution L y = b
    let mut y = [0.0f64; CANONICAL_BAND_COUNT];
    for i in 0..dim {
        let mut sum = b[i];
        for k in 0..i {
            sum -= l[i][k] * y[k];
        }
        y[i] = sum / l[i][i];
        if !y[i].is_finite() {
            return false;
        }
    }

    // Backward substitution L^T x = y
    for i in (0..dim).rev() {
        let mut sum = y[i];
        for k in (i + 1)..dim {
            sum -= l[k][i] * out[k];
        }
        out[i] = sum / l[i][i];
        if !out[i].is_finite() {
            return false;
        }
    }
    true
}

#[cfg(test)]
mod tests {
    use std::time::Instant;

    use super::*;
    use crate::pigment::{PigmentId, PigmentSetKind};

    fn canonical_paper() -> Spectral8 {
        let mut bands = [0.0f32; CANONICAL_BAND_COUNT];
        for i in 0..CANONICAL_BAND_COUNT {
            bands[i] = CANONICAL_PAPER_REFLECTANCE[i] as f32;
        }
        Spectral8::new(bands)
    }

    fn linear_rms(a: ColorP3, b: ColorP3) -> f32 {
        (((a.r - b.r).powi(2) + (a.g - b.g).powi(2) + (a.b - b.b).powi(2)) / 3.0).sqrt()
    }

    #[test]
    fn spectral_upsampler_matches_display_p3_within_0_015_linear_rms_and_respects_opacity() {
        let paper = canonical_paper();
        let paper_pair = SpectralPair::opaque(paper);
        let dry_k2 = saunderson_k2_for_water(0.0);

        // Representative palette spanning the Display P3 pigment gamut (saturated, mid, pastel, dark, neutral).
        let targets = [
            ColorP3 {
                r: 0.78,
                g: 0.14,
                b: 0.10,
            }, // warm vermilion
            ColorP3 {
                r: 0.56,
                g: 0.08,
                b: 0.28,
            }, // quinacridone magenta
            ColorP3 {
                r: 0.12,
                g: 0.56,
                b: 0.26,
            }, // emerald green
            ColorP3 {
                r: 0.09,
                g: 0.42,
                b: 0.58,
            }, // phthalo turquoise
            ColorP3 {
                r: 0.12,
                g: 0.24,
                b: 0.76,
            }, // cobalt blue
            ColorP3 {
                r: 0.84,
                g: 0.68,
                b: 0.12,
            }, // cadmium/indian yellow
            ColorP3 {
                r: 0.64,
                g: 0.52,
                b: 0.78,
            }, // lavender pastel
            ColorP3 {
                r: 0.42,
                g: 0.42,
                b: 0.42,
            }, // neutral mid-grey
            ColorP3 {
                r: 0.12,
                g: 0.10,
                b: 0.14,
            }, // deep plum charcoal
            ColorP3 {
                r: 0.80,
                g: 0.78,
                b: 0.74,
            }, // warm highlight cream
        ];

        for target in targets {
            // Stage 1: smooth 8-band reflectance projection matches Display P3 tightly.
            let refl = upsample_p3_to_smooth_reflectance(target);
            let p3_refl = spectral_to_linear_p3(&refl);
            let rms_refl = linear_rms(target, p3_refl);
            assert!(
                rms_refl < 0.015,
                "smooth reflectance RMS too high for {target:?}: got {p3_refl:?} (rms={rms_refl:.5})"
            );

            // Stage 2: inverted (K, S) matches Display P3 across all 3 opacity levels.
            let mut mean_s = [0.0f32; 3];
            let mut mean_t = [0.0f32; 3];
            for (idx, opacity) in [
                CustomOpacityLevel::Transparent,
                CustomOpacityLevel::SemiOpaque,
                CustomOpacityLevel::Opaque,
            ]
            .into_iter()
            .enumerate()
            {
                let (k, s) = upsample_p3_to_pigment_ks(target, opacity);
                for b in 0..CANONICAL_BAND_COUNT {
                    assert!(k.bands[b].is_finite() && k.bands[b] > 0.0);
                    assert!(s.bands[b].is_finite() && s.bands[b] > 0.0);
                }
                let layer = kubelka_munk_layer(&k, &s, 1.0);
                let over_paper = kubelka_compose_layers(&paper_pair, &layer);
                let rendered =
                    spectral_to_linear_p3(&saunderson_apply(&over_paper.r, 0.03, dry_k2));
                let rms = linear_rms(target, rendered);
                assert!(
                    rms < 0.015,
                    "upsampled {opacity:?} (K,S) RMS mismatch for {target:?}: rendered={rendered:?} (rms={rms:.5})"
                );
                mean_s[idx] = s.mean();
                mean_t[idx] = layer.t.mean();
            }

            // Scattering strictly increases and transmittance strictly decreases with opacity.
            assert!(
                mean_s[0] < mean_s[1] && mean_s[1] < mean_s[2],
                "scattering must increase Transparent < SemiOpaque < Opaque: {mean_s:?}"
            );
            assert!(
                mean_t[0] > mean_t[1] && mean_t[1] > mean_t[2],
                "transmittance must decrease Transparent > SemiOpaque > Opaque: {mean_t:?}"
            );
        }

        // Verify opaque custom pigment genuinely covers a dark wash whereas transparent glazes darkly.
        let mint = ColorP3 {
            r: 0.30,
            g: 0.72,
            b: 0.54,
        };
        let (kt, st) = upsample_p3_to_pigment_ks(mint, CustomOpacityLevel::Transparent);
        let (ko, so) = upsample_p3_to_pigment_ks(mint, CustomOpacityLevel::Opaque);
        let dark_base = SpectralPair::opaque(Spectral8::new([0.04; 8]));
        let trans_over_dark =
            kubelka_compose_layers(&dark_base, &kubelka_munk_layer(&kt, &st, 1.0));
        let opaq_over_dark = kubelka_compose_layers(&dark_base, &kubelka_munk_layer(&ko, &so, 1.0));
        assert!(
            opaq_over_dark.r.mean() > trans_over_dark.r.mean() + 0.30,
            "Opaque custom pigment ({}) must cover dark substrate much brighter than Transparent ({})",
            opaq_over_dark.r.mean(),
            trans_over_dark.r.mean()
        );

        // Edge inputs (black, white, NaN, out-of-gamut) stay finite and well-behaved.
        for edge in [
            ColorP3 {
                r: 0.0,
                g: 0.0,
                b: 0.0,
            },
            ColorP3 {
                r: 1.0,
                g: 1.0,
                b: 1.0,
            },
            ColorP3 {
                r: -0.2,
                g: 1.4,
                b: f32::NAN,
            },
        ] {
            let (k, s) = upsample_p3_to_pigment_ks(edge, CustomOpacityLevel::SemiOpaque);
            for b in 0..8 {
                assert!(k.bands[b].is_finite() && k.bands[b] > 0.0);
                assert!(s.bands[b].is_finite() && s.bands[b] > 0.0);
            }
        }
    }

    #[test]
    fn nnls_recovers_single_pigments_and_two_pigment_mixes_accurately() {
        let catalog = PigmentCatalog::v1_full();
        let candidates = catalog.all_pigments();
        let k2_dry = saunderson_k2_for_water(0.0);
        let paper = canonical_paper();
        let paper_internal = saunderson_inverse(&paper, DRY_SAUNDERSON_K1, k2_dry);
        let paper_pair = SpectralPair::opaque(paper_internal);

        // 1. Single-pigment recovery across diverse chromatic pigments in the full 14-pigment catalog.
        for id in [
            PigmentId::UltramarineBlue,
            PigmentId::IndianYellow,
            PigmentId::BurntUmber,
            PigmentId::LemonYellow,
            PigmentId::PyrrolRed,
            PigmentId::AlizarinCrimson,
            PigmentId::PhthaloBlue,
            PigmentId::ViridianGreen,
            PigmentId::DioxazineViolet,
        ] {
            let p = catalog.get(id);
            let over = kubelka_compose_layers(&paper_pair, &kubelka_munk_layer(&p.k, &p.s, 0.9));
            let target = saunderson_apply(&over.r, DRY_SAUNDERSON_K1, k2_dry);
            let res = nnls_match_pigments(&target, &paper, candidates, 2.0);
            assert!(
                !res.used_custom_fallback,
                "single pigment {id:?} should not trigger fallback (delta={})",
                res.perceptual_delta
            );
            assert!(res.fallback_ks.is_none());
            assert!(
                res.perceptual_delta < 0.5,
                "single pigment {id:?} perceptual error too high: {}",
                res.perceptual_delta
            );
            assert_eq!(
                res.recipe.dominant_slot(),
                id.as_index(),
                "expected dominant slot {id:?}, got slots {:?}",
                res.recipe.slots
            );
            assert!(
                res.recipe.slots[id.as_index()] > 0.90,
                "single pigment {id:?} weight should be > 0.90, got {}",
                res.recipe.slots[id.as_index()]
            );
        }

        // 2. Classic 50/50 mix: Ultramarine + Indian Yellow -> recovers Ultramarine + Indian Yellow!
        let mix_layer = catalog.mix_wet_layer(
            &[
                (PigmentId::UltramarineBlue, 0.5),
                (PigmentId::IndianYellow, 0.5),
            ],
            1.0,
        );
        let mix_target = saunderson_apply(
            &kubelka_compose_layers(&paper_pair, &mix_layer).r,
            DRY_SAUNDERSON_K1,
            k2_dry,
        );
        let mix_res = nnls_match_pigments(&mix_target, &paper, candidates, 2.0);
        assert!(
            !mix_res.used_custom_fallback,
            "PB29 + PY110 mix should match catalog without fallback (delta={})",
            mix_res.perceptual_delta
        );
        assert!(mix_res.perceptual_delta < 0.8);
        let w_ub = mix_res.recipe.slots[PigmentId::UltramarineBlue.as_index()];
        let w_iy = mix_res.recipe.slots[PigmentId::IndianYellow.as_index()];
        assert!(
            w_ub > 0.35 && w_iy > 0.35,
            "PB29 + PY110 recovery expected ~0.5/0.5, got UB={w_ub:.3}, IY={w_iy:.3}, all={:?}",
            mix_res.recipe.slots
        );
        let nonzero_count = mix_res.recipe.slots.iter().filter(|&&w| w > 1e-4).count();
        assert!(
            (1..=3).contains(&nonzero_count),
            "NNLS must return 1..=3 pigments, got {nonzero_count}"
        );

        // 3. Second 2-pigment mix: Alizarin Crimson + Ultramarine Blue -> recovers both!
        let purp_layer = catalog.mix_wet_layer(
            &[
                (PigmentId::AlizarinCrimson, 0.4),
                (PigmentId::UltramarineBlue, 0.6),
            ],
            1.0,
        );
        let purp_target = saunderson_apply(
            &kubelka_compose_layers(&paper_pair, &purp_layer).r,
            DRY_SAUNDERSON_K1,
            k2_dry,
        );
        let purp_res = nnls_match_pigments(&purp_target, &paper, candidates, 2.0);
        assert!(!purp_res.used_custom_fallback && purp_res.perceptual_delta < 1.0);
        assert!(purp_res.recipe.slots[PigmentId::AlizarinCrimson.as_index()] > 0.25);
        assert!(purp_res.recipe.slots[PigmentId::UltramarineBlue.as_index()] > 0.45);
    }

    #[test]
    fn nnls_triggers_custom_fallback_for_out_of_palette_neon_magenta_and_runs_under_0_2_ms() {
        let catalog = PigmentCatalog::v1_full();
        let paper = canonical_paper();
        let earth_3 = [
            *catalog.get(PigmentId::YellowOchre),
            *catalog.get(PigmentId::BurntSienna),
            *catalog.get(PigmentId::BurntUmber),
        ];

        // Vivid neon magenta is completely outside the 3-pigment earth gamut!
        let neon_magenta = ColorP3 {
            r: 0.92,
            g: 0.04,
            b: 0.78,
        };
        let neon_refl = upsample_p3_to_smooth_reflectance(neon_magenta);
        let res = nnls_match_pigments(&neon_refl, &paper, &earth_3, 2.0);
        assert!(
            res.used_custom_fallback,
            "neon magenta vs 3-pigment earth set must trigger custom fallback (delta={})",
            res.perceptual_delta
        );
        assert!(res.perceptual_delta > 10.0);
        let (fb_k, fb_s) = res.fallback_ks.expect("fallback (K, S) must be populated");
        for b in 0..8 {
            assert!(fb_k.bands[b].is_finite() && fb_k.bands[b] > 0.0);
            assert!(fb_s.bands[b].is_finite() && fb_s.bands[b] > 0.0);
        }

        // Performance check: NNLS over the full 14-pigment catalog must stay < 0.2 ms per call.
        let all_14 = catalog.set_profiles(PigmentSetKind::Classic14);
        let k2_dry = saunderson_k2_for_water(0.0);
        let paper_pair =
            SpectralPair::opaque(saunderson_inverse(&paper, DRY_SAUNDERSON_K1, k2_dry));
        let sample_mix = catalog.mix_wet_layer(
            &[
                (PigmentId::UltramarineBlue, 0.45),
                (PigmentId::IndianYellow, 0.35),
                (PigmentId::BurntSienna, 0.20),
            ],
            1.0,
        );
        let sample_target = saunderson_apply(
            &kubelka_compose_layers(&paper_pair, &sample_mix).r,
            DRY_SAUNDERSON_K1,
            k2_dry,
        );

        // Warm-up
        let _ = nnls_match_pigments(&sample_target, &paper, &all_14, 2.0);
        let iters = 200u32;
        let start = Instant::now();
        for _ in 0..iters {
            let r = nnls_match_pigments(&sample_target, &paper, &all_14, 2.0);
            std::hint::black_box(r);
        }
        let avg_ms = start.elapsed().as_secs_f64() * 1000.0 / (iters as f64);
        // Debug builds are ~5-10x slower than release; verify < 0.2 ms in release (and < 1.5 ms even in unoptimized debug).
        let budget_ms = if cfg!(debug_assertions) { 1.5 } else { 0.2 };
        assert!(
            avg_ms < budget_ms,
            "nnls_match_pigments average latency {avg_ms:.4} ms exceeded {budget_ms} ms budget"
        );
    }

    #[test]
    fn nnls_and_recipe_preview_sanitize_nan_and_inf_inputs() {
        let catalog = PigmentCatalog::v1_full();
        let all = catalog.all_pigments();
        let bad_target = Spectral8::new([
            f32::NAN,
            f32::INFINITY,
            f32::NEG_INFINITY,
            0.5,
            -0.2,
            2.5,
            0.1,
            f32::NAN,
        ]);
        let bad_paper = Spectral8::new([
            f32::NAN,
            0.0,
            f32::INFINITY,
            -1.0,
            0.9,
            0.95,
            1.5,
            f32::NEG_INFINITY,
        ]);

        let res = nnls_match_pigments(&bad_target, &bad_paper, all, f32::NAN);
        assert!(res.preview_p3.r.is_finite());
        assert!(res.preview_p3.g.is_finite());
        assert!(res.preview_p3.b.is_finite());
        assert!(res.perceptual_delta.is_finite());
        assert!(res.recipe.slots.iter().all(|s| s.is_finite()));

        let mut bad_recipe = PigmentRecipe::default();
        bad_recipe.slots[0] = f32::INFINITY;
        bad_recipe.slots[1] = f32::NAN;
        bad_recipe.slots[14] = 1.0;
        bad_recipe.water = f32::NAN;
        bad_recipe.load = f32::INFINITY;
        let bad_custom = [crate::pigment::PigmentGpuData {
            k: [f32::NAN; 8],
            s: [f32::INFINITY; 8],
            phys_a: [0.0; 4],
            phys_b: [0.0; 4],
        }];
        let preview = recipe_preview_p3(&bad_recipe, &catalog, &bad_custom, &bad_paper);
        assert!(preview.r.is_finite() && preview.g.is_finite() && preview.b.is_finite());
    }
}
