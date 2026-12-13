//! Zero-dependency deterministic property-based test suite for `engine-core`
//! (Kubelka-Munk optical core, Duncan mixing, Saunderson boundary correction,
//! Lawson-Hanson NNLS spectral unmixing, and 8-band -> XYZ -> Display P3 / sRGB colorimetry).
//!
//! Runs 500–2,000+ randomized cases per property with deterministic SplitMix64 generation
//! and automatic delta-shrinking on failure, keeping offline `--locked` builds 100% self-contained.

use engine_core::{
    gamut_map_linear_p3_oklch, kubelka_compose_layers, kubelka_munk_layer,
    linear_p3_encode_transfer, linear_p3_to_oklab, linear_p3_to_oklch, linear_p3_to_srgb_u8,
    mix_kubelka_munk_ks, nnls_match_pigments, oklab_to_linear_p3, oklch_to_linear_p3,
    paper_reflectance_for_warmth, recipe_preview_p3, saunderson_apply, saunderson_inverse,
    saunderson_k2_for_water, spectral_to_linear_p3, spectral_to_linear_p3_matrix,
    spectral_to_xyz_matrix, upsample_p3_to_pigment_ks, ColorP3, CustomOpacityLevel, PigmentCatalog,
    PigmentGpuData, PigmentId, PigmentRecipe, Spectral8, SpectralPair, CANONICAL_BAND_COUNT,
    MAX_PIGMENT_SLOTS,
};

// =============================================================================
// Minimal deterministic property runner (SplitMix64 + greedy delta-shrinker)
// =============================================================================

#[derive(Clone, Debug)]
struct PropRng {
    state: u64,
}

impl PropRng {
    fn new(seed: u64) -> Self {
        Self { state: seed }
    }

    #[inline]
    fn next_u64(&mut self) -> u64 {
        self.state = self.state.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    #[inline]
    fn gen_usize(&mut self, upper_exclusive: usize) -> usize {
        debug_assert!(upper_exclusive > 0);
        (self.next_u64() as usize) % upper_exclusive
    }

    #[inline]
    fn gen_unit_f32(&mut self) -> f32 {
        // 24-bit mantissa uniform in [0.0, 1.0)
        ((self.next_u64() >> 40) as f32) / ((1u32 << 24) as f32)
    }

    #[inline]
    fn gen_range_f32(&mut self, lo: f32, hi: f32) -> f32 {
        lo + (hi - lo) * self.gen_unit_f32()
    }

    #[inline]
    fn gen_log_f32(&mut self, min_pos: f32, max_pos: f32) -> f32 {
        let log_lo = min_pos.ln();
        let log_hi = max_pos.ln();
        (log_lo + (log_hi - log_lo) * self.gen_unit_f32()).exp()
    }

    fn gen_spectral_unit(&mut self) -> Spectral8 {
        let mut bands = [0.0f32; CANONICAL_BAND_COUNT];
        for b in &mut bands {
            *b = self.gen_unit_f32();
        }
        Spectral8::new(bands)
    }

    fn gen_ks_extreme(&mut self) -> (Spectral8, Spectral8) {
        let mut k = [0.0f32; CANONICAL_BAND_COUNT];
        let mut s = [0.0f32; CANONICAL_BAND_COUNT];
        for i in 0..CANONICAL_BAND_COUNT {
            k[i] = match self.gen_usize(8) {
                0 => 0.0,
                1 => 1e-13,
                2 => self.gen_log_f32(1e-6, 100.0),
                3 => self.gen_range_f32(0.0, 5.0),
                4 => self.gen_range_f32(5.0, 100.0),
                5 => self.gen_log_f32(100.0, 1e5),
                _ => self.gen_range_f32(0.0, 10.0),
            };
            s[i] = match self.gen_usize(8) {
                0 => 0.0,
                1 => 1e-13,
                2 => self.gen_log_f32(1e-6, 100.0),
                3 => self.gen_range_f32(0.0, 5.0),
                4 => self.gen_range_f32(5.0, 100.0),
                5 => self.gen_log_f32(100.0, 1e5),
                _ => self.gen_range_f32(0.0, 10.0),
            };
        }
        (Spectral8::new(k), Spectral8::new(s))
    }
}

fn seed_with_optional_override(default_seed: u64) -> u64 {
    std::env::var("AVPP_PROP_SEED")
        .ok()
        .and_then(|s| s.parse::<u64>().ok())
        .map_or(default_seed, |override_seed| {
            override_seed ^ default_seed.rotate_left(17)
        })
}

fn run_property<T, Gen, Shrink, Pred>(
    name: &str,
    cases: usize,
    default_seed: u64,
    mut gen: Gen,
    mut shrink: Shrink,
    mut pred: Pred,
) where
    T: Clone + std::fmt::Debug,
    Gen: FnMut(&mut PropRng, usize) -> T,
    Shrink: FnMut(&T) -> Vec<T>,
    Pred: FnMut(&T) -> Result<(), String>,
{
    let seed = seed_with_optional_override(default_seed);
    let mut rng = PropRng::new(seed);
    for case_idx in 0..cases {
        let input = gen(&mut rng, case_idx);
        if let Err(initial_err) = pred(&input) {
            let mut minimal = input.clone();
            let mut minimal_err = initial_err.clone();
            let mut shrink_steps = 0usize;
            for _ in 0..64 {
                let mut improved = false;
                for candidate in shrink(&minimal) {
                    if let Err(cand_err) = pred(&candidate) {
                        minimal = candidate;
                        minimal_err = cand_err;
                        shrink_steps += 1;
                        improved = true;
                        break;
                    }
                }
                if !improved {
                    break;
                }
            }
            panic!(
                "property `{name}` failed on case {case_idx}/{cases} (seed={seed:#018x}, \
                 shrunk {shrink_steps} steps):\n  minimal_input: {minimal:?}\n  error: {minimal_err}"
            );
        }
    }
}

fn shrink_f32(v: f32) -> Vec<f32> {
    if !v.is_finite() || v == 0.0 {
        return Vec::new();
    }
    let mut out = vec![0.0];
    let half = v * 0.5;
    if half.abs() > 1e-6 && (half - v).abs() > 1e-6 {
        out.push(half);
    }
    let trunc = v.trunc();
    if (trunc - v).abs() > 1e-6 {
        out.push(trunc);
    }
    out
}

fn build_16_pigment_table(rng: &mut PropRng) -> [PigmentGpuData; MAX_PIGMENT_SLOTS] {
    let catalog = PigmentCatalog::v1_full();
    let mut custom = [PigmentGpuData::default(); 2];
    let opacities = [
        CustomOpacityLevel::Transparent,
        CustomOpacityLevel::SemiOpaque,
        CustomOpacityLevel::Opaque,
    ];
    for slot in &mut custom {
        let target = ColorP3 {
            r: rng.gen_unit_f32(),
            g: rng.gen_unit_f32(),
            b: rng.gen_unit_f32(),
        };
        let opacity = opacities[rng.gen_usize(opacities.len())];
        let (k, s) = upsample_p3_to_pigment_ks(target, opacity);
        *slot = PigmentGpuData {
            k: k.bands,
            s: s.bands,
            phys_a: [0.3, 0.5, 0.7, 0.5],
            phys_b: [0.7, 0.0, 0.0, 0.0],
        };
    }
    catalog.to_gpu_slot_table_with_custom(&custom)
}

fn eval_spectral_over_paper(
    table: &[PigmentGpuData; MAX_PIGMENT_SLOTS],
    weights: &[(usize, f32)],
    paper: &Spectral8,
) -> Spectral8 {
    let mut k_arr = [0.0f32; CANONICAL_BAND_COUNT];
    let mut s_arr = [0.0f32; CANONICAL_BAND_COUNT];
    for &(slot, w) in weights {
        if w > 0.0 && slot < MAX_PIGMENT_SLOTS {
            for b in 0..CANONICAL_BAND_COUNT {
                k_arr[b] += w * table[slot].k[b];
                s_arr[b] += w * table[slot].s[b];
            }
        }
    }
    let k2_dry = saunderson_k2_for_water(0.0);
    let paper_internal = saunderson_inverse(paper, 0.03, k2_dry);
    let lay = kubelka_munk_layer(&Spectral8::new(k_arr), &Spectral8::new(s_arr), 1.0);
    let over_internal = kubelka_compose_layers(&SpectralPair::opaque(paper_internal), &lay).r;
    saunderson_apply(&over_internal, 0.03, k2_dry)
}

fn spectral_rmse(a: &Spectral8, b: &Spectral8) -> f32 {
    let mut acc = 0.0f32;
    for i in 0..CANONICAL_BAND_COUNT {
        let d = a.bands[i] - b.bands[i];
        acc += d * d;
    }
    (acc / CANONICAL_BAND_COUNT as f32).sqrt()
}

fn oklab_delta(a: ColorP3, b: ColorP3) -> f32 {
    let la = linear_p3_to_oklab(a);
    let lb = linear_p3_to_oklab(b);
    let dl = la[0] - lb[0];
    let da = la[1] - lb[1];
    let db = la[2] - lb[2];
    (dl * dl + da * da + db * db).sqrt() * 100.0
}

// =============================================================================
// 1. Kubelka-Munk bounds, energy conservation, zero-thickness & semigroup laws
// =============================================================================

#[derive(Clone, Debug)]
struct KmLayerCase {
    k: Spectral8,
    s: Spectral8,
    thickness: f32,
}

#[test]
fn prop_km_bounds_energy_conservation_and_zero_thickness_random_ks() {
    const CASES: usize = 2_000;
    const ENERGY_EPS: f32 = 1e-5;

    run_property(
        "km_bounds_energy_conservation_random_ks",
        CASES,
        0x4B4D_0001_2026_1211,
        |rng, idx| {
            let (k, s) = rng.gen_ks_extreme();
            let thickness = match idx % 10 {
                0 => 0.0,
                1 => -rng.gen_range_f32(0.0, 10.0),
                2 => rng.gen_log_f32(1e-9, 1e-4),
                3 => rng.gen_range_f32(0.0, 2.5),
                4 => rng.gen_range_f32(2.5, 100.0),
                5 => rng.gen_log_f32(100.0, 1e6),
                6 => f32::INFINITY,
                _ => rng.gen_log_f32(1e-4, 100.0),
            };
            KmLayerCase { k, s, thickness }
        },
        |case| {
            let mut shrunk = Vec::new();
            for d in shrink_f32(case.thickness) {
                shrunk.push(KmLayerCase {
                    k: case.k,
                    s: case.s,
                    thickness: d,
                });
            }
            shrunk
        },
        |case| {
            let pair = kubelka_munk_layer(&case.k, &case.s, case.thickness);

            // Zero or negative thickness must produce exact CLEAR (R = 0, T = 1).
            if !case.thickness.is_nan() && case.thickness <= 1e-7 {
                if pair != SpectralPair::CLEAR {
                    return Err(format!(
                        "thickness {} expected CLEAR, got {pair:?}",
                        case.thickness
                    ));
                }
                return Ok(());
            }

            for b in 0..CANONICAL_BAND_COUNT {
                let r = pair.r.bands[b];
                let t = pair.t.bands[b];
                if !r.is_finite() || !(0.0..=1.0).contains(&r) {
                    return Err(format!("band {b} R={r} out of [0, 1]"));
                }
                if !t.is_finite() || !(0.0..=1.0).contains(&t) {
                    return Err(format!("band {b} T={t} out of [0, 1]"));
                }
                if r + t > 1.0 + ENERGY_EPS {
                    return Err(format!(
                        "band {b} energy conservation violated: R({r}) + T({t}) = {}",
                        r + t
                    ));
                }
            }
            Ok(())
        },
    );
}

#[derive(Clone, Debug)]
struct PigmentMixtureCase {
    concentrations: [f32; MAX_PIGMENT_SLOTS],
    thickness: f32,
    stack_depths: [f32; 3],
    paper_warmth: f32,
}

#[test]
fn prop_km_all_16_pigments_extreme_concentrations_and_composite_stacks() {
    const CASES: usize = 1_500;
    const ENERGY_EPS: f32 = 1e-5;
    let mut table_rng = PropRng::new(0x5016_0016_AAAA_BBBB);
    let table = build_16_pigment_table(&mut table_rng);

    run_property(
        "km_all_16_pigments_extreme_concentrations_and_stacks",
        CASES,
        0x4B4D_0016_2026_1211,
        |rng, idx| {
            let mut concentrations = [0.0f32; MAX_PIGMENT_SLOTS];
            if idx < MAX_PIGMENT_SLOTS {
                // Explicitly sweep every single slot 0..16 solo first.
                concentrations[idx] = rng.gen_range_f32(0.0, 100.0);
            } else {
                let active_count = 1 + rng.gen_usize(5);
                for _ in 0..active_count {
                    let slot = rng.gen_usize(MAX_PIGMENT_SLOTS);
                    concentrations[slot] = match rng.gen_usize(5) {
                        0 => 0.0,
                        1 => rng.gen_range_f32(0.0, 1.0),
                        2 => rng.gen_range_f32(1.0, 10.0),
                        3 => rng.gen_range_f32(10.0, 100.0),
                        _ => rng.gen_log_f32(1e-4, 100.0),
                    };
                }
            }
            let thickness = match idx % 7 {
                0 => 0.0,
                1 => 100.0,
                _ => rng.gen_log_f32(1e-4, 50.0),
            };
            let stack_depths = [
                rng.gen_range_f32(0.0, 4.0),
                rng.gen_range_f32(0.0, 4.0),
                rng.gen_range_f32(0.0, 4.0),
            ];
            let paper_warmth = rng.gen_unit_f32();
            PigmentMixtureCase {
                concentrations,
                thickness,
                stack_depths,
                paper_warmth,
            }
        },
        |case| {
            let mut shrunk = Vec::new();
            for d in shrink_f32(case.thickness) {
                let mut next = case.clone();
                next.thickness = d;
                shrunk.push(next);
            }
            shrunk
        },
        |case| {
            let k_specs: [Spectral8; MAX_PIGMENT_SLOTS] =
                std::array::from_fn(|i| Spectral8::new(table[i].k));
            let s_specs: [Spectral8; MAX_PIGMENT_SLOTS] =
                std::array::from_fn(|i| Spectral8::new(table[i].s));
            let terms: Vec<(f32, &Spectral8, &Spectral8)> = (0..MAX_PIGMENT_SLOTS)
                .map(|i| (case.concentrations[i], &k_specs[i], &s_specs[i]))
                .collect();
            let (k_mix, s_mix) = mix_kubelka_munk_ks(&terms);

            let single = kubelka_munk_layer(&k_mix, &s_mix, case.thickness);
            for b in 0..CANONICAL_BAND_COUNT {
                let r = single.r.bands[b];
                let t = single.t.bands[b];
                if !r.is_finite() || !(0.0..=1.0).contains(&r) {
                    return Err(format!("single layer band {b} R={r} invalid"));
                }
                if !t.is_finite() || !(0.0..=1.0).contains(&t) {
                    return Err(format!("single layer band {b} T={t} invalid"));
                }
                if r + t > 1.0 + ENERGY_EPS {
                    return Err(format!("single layer band {b} R+T={} > 1", r + t));
                }
            }

            // Stack 3 translucent layers and verify energy conservation at every step.
            let mut stack = SpectralPair::CLEAR;
            for &d in &case.stack_depths {
                let next = kubelka_munk_layer(&k_mix, &s_mix, d);
                stack = kubelka_compose_layers(&stack, &next);
                for b in 0..CANONICAL_BAND_COUNT {
                    let r = stack.r.bands[b];
                    let t = stack.t.bands[b];
                    if !r.is_finite()
                        || !t.is_finite()
                        || !(0.0..=1.0).contains(&r)
                        || !(0.0..=1.0).contains(&t)
                        || r + t > 1.0 + ENERGY_EPS
                    {
                        return Err(format!(
                            "stacked composite violated energy conservation on band {b}: R={r}, T={t}"
                        ));
                    }
                }
            }

            // Semigroup additivity check: stack over translucent layers equals direct summed depth.
            let sum_d: f32 = case.stack_depths.iter().sum();
            let direct = kubelka_munk_layer(&k_mix, &s_mix, sum_d);
            for b in 0..CANONICAL_BAND_COUNT {
                if (stack.r.bands[b] - direct.r.bands[b]).abs() > 2e-4
                    || (stack.t.bands[b] - direct.t.bands[b]).abs() > 2e-4
                {
                    return Err(format!(
                        "semigroup additivity mismatch band {b}: stack=({}, {}), direct=({}, {})",
                        stack.r.bands[b], stack.t.bands[b], direct.r.bands[b], direct.t.bands[b]
                    ));
                }
            }

            // Composing over opaque paper yields T == 0 and R in [0, 1].
            let paper = SpectralPair::opaque(paper_reflectance_for_warmth(case.paper_warmth));
            let over_paper = kubelka_compose_layers(&paper, &stack);
            for b in 0..CANONICAL_BAND_COUNT {
                if over_paper.t.bands[b] != 0.0 {
                    return Err(format!(
                        "opaque substrate must keep T == 0, got {}",
                        over_paper.t.bands[b]
                    ));
                }
                if !over_paper.r.bands[b].is_finite()
                    || !(0.0..=1.0).contains(&over_paper.r.bands[b])
                {
                    return Err(format!(
                        "over-paper R invalid on band {b}: {}",
                        over_paper.r.bands[b]
                    ));
                }
            }
            Ok(())
        },
    );
}

#[test]
fn prop_km_non_finite_and_negative_inputs_never_produce_nan_or_inf() {
    let weird = [
        f32::NAN,
        f32::INFINITY,
        f32::NEG_INFINITY,
        -1.0,
        -1e10,
        0.0,
        1e-30,
        1e30,
    ];
    let mut rng = PropRng::new(0xDEAD_BEEF_1234_5678);
    for _ in 0..500 {
        let mut k = [0.0f32; CANONICAL_BAND_COUNT];
        let mut s = [0.0f32; CANONICAL_BAND_COUNT];
        for b in 0..CANONICAL_BAND_COUNT {
            k[b] = weird[rng.gen_usize(weird.len())];
            s[b] = weird[rng.gen_usize(weird.len())];
        }
        let d = weird[rng.gen_usize(weird.len())];
        let (km, sm) = mix_kubelka_munk_ks(&[
            (
                weird[rng.gen_usize(weird.len())],
                &Spectral8::new(k),
                &Spectral8::new(s),
            ),
            (1.0, &Spectral8::new(k), &Spectral8::new(s)),
        ]);
        for b in 0..CANONICAL_BAND_COUNT {
            assert!(!km.bands[b].is_nan() && km.bands[b] >= 0.0);
            assert!(!sm.bands[b].is_nan() && sm.bands[b] >= 0.0);
        }
        let lay = kubelka_munk_layer(&Spectral8::new(k), &Spectral8::new(s), d);
        for b in 0..CANONICAL_BAND_COUNT {
            assert!(lay.r.bands[b].is_finite() && (0.0..=1.0).contains(&lay.r.bands[b]));
            assert!(lay.t.bands[b].is_finite() && (0.0..=1.0).contains(&lay.t.bands[b]));
            assert!(lay.r.bands[b] + lay.t.bands[b] <= 1.0 + 1e-5);
        }
        let saund = saunderson_apply(
            &lay.r,
            weird[rng.gen_usize(weird.len())],
            weird[rng.gen_usize(weird.len())],
        );
        for &v in &saund.bands {
            assert!(v.is_finite() && (0.0..=1.0).contains(&v));
        }
        let saund_inv = saunderson_inverse(
            &saund,
            weird[rng.gen_usize(weird.len())],
            weird[rng.gen_usize(weird.len())],
        );
        for &v in &saund_inv.bands {
            assert!(v.is_finite() && (0.0..=1.0).contains(&v));
        }
    }
}

// =============================================================================
// 2. Monotonicity: pure absorption, layer thickness, and Saunderson boundary
// =============================================================================

#[derive(Clone, Debug)]
struct MonotonicityCase {
    k: Spectral8,
    s: Spectral8,
    c_lo: f32,
    c_hi: f32,
    paper: Spectral8,
    water_lo: f32,
    water_hi: f32,
}

#[test]
fn prop_km_absorption_thickness_and_saunderson_monotonicity() {
    const CASES: usize = 2_000;
    const EPS: f32 = 1e-5;

    run_property(
        "km_absorption_thickness_and_saunderson_monotonicity",
        CASES,
        0x4D4F_4E4F_2026_1211,
        |rng, _| {
            let mut k = [0.0f32; CANONICAL_BAND_COUNT];
            let mut s = [0.0f32; CANONICAL_BAND_COUNT];
            for b in 0..CANONICAL_BAND_COUNT {
                k[b] = rng.gen_range_f32(0.0, 25.0);
                s[b] = rng.gen_range_f32(0.0, 25.0);
            }
            let a = rng.gen_range_f32(0.0, 50.0);
            let b = rng.gen_range_f32(0.0, 50.0);
            let (c_lo, c_hi) = if a <= b { (a, b) } else { (b, a) };

            let w0 = rng.gen_unit_f32();
            let w1 = rng.gen_unit_f32();
            let (water_lo, water_hi) = if w0 <= w1 { (w0, w1) } else { (w1, w0) };

            let paper = if rng.gen_usize(2) == 0 {
                Spectral8::ONE
            } else {
                paper_reflectance_for_warmth(rng.gen_unit_f32())
            };

            MonotonicityCase {
                k: Spectral8::new(k),
                s: Spectral8::new(s),
                c_lo,
                c_hi,
                paper,
                water_lo,
                water_hi,
            }
        },
        |case| {
            let mut out = Vec::new();
            for hi in shrink_f32(case.c_hi) {
                if hi >= case.c_lo {
                    let mut next = case.clone();
                    next.c_hi = hi;
                    out.push(next);
                }
            }
            out
        },
        |case| {
            let paper_pair = SpectralPair::opaque(case.paper);

            // (a) Pure absorber (S = 0): increasing concentration never increases reflectance
            // over paper/white and never exceeds the bare paper reflectance.
            let pure_lo = kubelka_munk_layer(&case.k, &Spectral8::ZERO, case.c_lo);
            let pure_hi = kubelka_munk_layer(&case.k, &Spectral8::ZERO, case.c_hi);
            let over_lo = kubelka_compose_layers(&paper_pair, &pure_lo);
            let over_hi = kubelka_compose_layers(&paper_pair, &pure_hi);
            for b in 0..CANONICAL_BAND_COUNT {
                if over_lo.r.bands[b] > case.paper.bands[b] + EPS {
                    return Err(format!(
                        "pure absorber lo exceeded paper on band {b}: {} > {}",
                        over_lo.r.bands[b], case.paper.bands[b]
                    ));
                }
                if over_hi.r.bands[b] > over_lo.r.bands[b] + EPS {
                    return Err(format!(
                        "pure absorber reflectance increased with concentration on band {b}: {} -> {}",
                        over_lo.r.bands[b], over_hi.r.bands[b]
                    ));
                }
            }

            // (b) General (K, S) over pure white (R_white = 1.0): reflectance can never exceed 1.0,
            // and for standalone films R is non-decreasing while T is non-increasing with thickness.
            let lay_lo = kubelka_munk_layer(&case.k, &case.s, case.c_lo);
            let lay_hi = kubelka_munk_layer(&case.k, &case.s, case.c_hi);
            let white_hi = kubelka_compose_layers(&SpectralPair::opaque(Spectral8::ONE), &lay_hi);
            for b in 0..CANONICAL_BAND_COUNT {
                if lay_hi.t.bands[b] > lay_lo.t.bands[b] + EPS {
                    return Err(format!(
                        "transmittance increased with thickness on band {b}: {} -> {}",
                        lay_lo.t.bands[b], lay_hi.t.bands[b]
                    ));
                }
                if lay_hi.r.bands[b] + EPS < lay_lo.r.bands[b] {
                    return Err(format!(
                        "standalone reflectance decreased with thickness on band {b}: {} -> {}",
                        lay_lo.r.bands[b], lay_hi.r.bands[b]
                    ));
                }
                if white_hi.r.bands[b] > 1.0 + EPS {
                    return Err(format!(
                        "reflectance over pure white exceeded 1.0 on band {b}: {}",
                        white_hi.r.bands[b]
                    ));
                }
            }

            // (c) Adding pure absorption ΔK >= 0 at fixed S never increases reflectance over paper.
            let mut k_more = case.k;
            for band in &mut k_more.bands {
                *band += 1.5;
            }
            let base_over = kubelka_compose_layers(&paper_pair, &lay_lo);
            let darker_lay = kubelka_munk_layer(&k_more, &case.s, case.c_lo);
            let darker_over = kubelka_compose_layers(&paper_pair, &darker_lay);
            for b in 0..CANONICAL_BAND_COUNT {
                if darker_over.r.bands[b] > base_over.r.bands[b] + EPS {
                    return Err(format!(
                        "adding pure absorption increased reflectance on band {b}: {} -> {}",
                        base_over.r.bands[b], darker_over.r.bands[b]
                    ));
                }
            }

            // (d) Saunderson internal reflection k2 increases with water, and higher k2 deepens
            // (never brightens) reflectance for identical internal R in [0, 1].
            let k2_lo = saunderson_k2_for_water(case.water_lo);
            let k2_hi = saunderson_k2_for_water(case.water_hi);
            if k2_hi + EPS < k2_lo {
                return Err(format!(
                    "saunderson k2 decreased with water: {k2_lo} -> {k2_hi}"
                ));
            }
            let r_dry = saunderson_apply(&base_over.r, 0.03, k2_lo);
            let r_wet = saunderson_apply(&base_over.r, 0.03, k2_hi);
            for b in 0..CANONICAL_BAND_COUNT {
                if r_wet.bands[b] > r_dry.bands[b] + EPS {
                    return Err(format!(
                        "wet Saunderson brighter than dry on band {b}: wet={}, dry={}",
                        r_wet.bands[b], r_dry.bands[b]
                    ));
                }
            }

            Ok(())
        },
    );
}

// =============================================================================
// 3. NNLS spectral unmixing properties & degenerate/adversarial inputs
// =============================================================================

#[derive(Clone, Debug)]
struct NnlsMixCase {
    pigments: Vec<(usize, f32)>,
    paper_warmth: f32,
}

#[test]
fn prop_nnls_spectral_unmixing_valid_weights_and_beats_naive_uniform() {
    const CASES: usize = 600;
    let catalog = PigmentCatalog::v1_full();
    let candidates = catalog.all_pigments();
    let table = catalog.to_gpu_slot_table();

    let mut nnls_total_rmse = 0.0f64;
    let mut naive_total_rmse = 0.0f64;
    let mut nnls_total_delta = 0.0f64;
    let mut naive_total_delta = 0.0f64;
    let mut nnls_wins_rmse = 0usize;
    let mut nnls_wins_delta = 0usize;

    // Pre-build uniform naive baseline weights across all 14 catalog pigments.
    let uniform_unit: Vec<(usize, f32)> = (0..candidates.len())
        .map(|i| (i, 1.0 / candidates.len() as f32))
        .collect();

    run_property(
        "nnls_spectral_unmixing_1_to_3_pigments",
        CASES,
        0x4E4E_4C53_2026_1211,
        |rng, idx| {
            let count = 1 + (idx % 3); // balanced 1, 2, and 3 pigment mixtures
            let mut chosen = Vec::with_capacity(count);
            while chosen.len() < count {
                let slot = rng.gen_usize(candidates.len());
                if !chosen.iter().any(|&(s, _)| s == slot) {
                    let w = rng.gen_range_f32(0.15, 0.95);
                    chosen.push((slot, w));
                }
            }
            NnlsMixCase {
                pigments: chosen,
                paper_warmth: rng.gen_unit_f32(),
            }
        },
        |case| {
            if case.pigments.len() > 1 {
                vec![NnlsMixCase {
                    pigments: case.pigments[..case.pigments.len() - 1].to_vec(),
                    paper_warmth: case.paper_warmth,
                }]
            } else {
                Vec::new()
            }
        },
        |case| {
            let paper = paper_reflectance_for_warmth(case.paper_warmth);
            let target_refl = eval_spectral_over_paper(&table, &case.pigments, &paper);
            let target_p3 = spectral_to_linear_p3(&target_refl);

            let res = nnls_match_pigments(&target_refl, &paper, candidates, 2.5);

            // Structural invariants: all weights finite & >= 0, normalized sum ~= 1, sparsity <= 3.
            let mut weight_sum = 0.0f32;
            let mut active_slots = 0usize;
            for (slot_idx, &w) in res.recipe.slots.iter().enumerate() {
                if !w.is_finite() || w < 0.0 {
                    return Err(format!("slot {slot_idx} invalid weight {w}"));
                }
                if w > 1e-6 {
                    active_slots += 1;
                }
                weight_sum += w;
            }
            if (weight_sum - 1.0).abs() > 1e-3 {
                return Err(format!("recipe weights sum to {weight_sum}, expected ~1.0"));
            }
            if active_slots == 0 || active_slots > 3 {
                return Err(format!(
                    "expected 1..=3 active pigments, got {active_slots}"
                ));
            }
            if !res.recipe.water.is_finite() || !(0.0..=1.0).contains(&res.recipe.water) {
                return Err(format!("invalid recipe.water {}", res.recipe.water));
            }
            if !res.recipe.load.is_finite() || !(0.0..=1.0).contains(&res.recipe.load) {
                return Err(format!("invalid recipe.load {}", res.recipe.load));
            }
            if !res.perceptual_delta.is_finite() || res.perceptual_delta < 0.0 {
                return Err(format!("invalid perceptual_delta {}", res.perceptual_delta));
            }
            for ch in [res.preview_p3.r, res.preview_p3.g, res.preview_p3.b] {
                if !ch.is_finite() || !(0.0..=1.0).contains(&ch) {
                    return Err(format!("preview_p3 out of [0,1]: {:?}", res.preview_p3));
                }
            }

            // Reconstruct NNLS reflectance using recovered normalized proportions scaled by
            // optical density equivalent (consistent with `nnls.rs`: total_w = (0.35 + 1.15*load) * 0.809).
            let total_w = (0.35 + 1.15 * res.recipe.load) * 0.809;
            let nnls_terms: Vec<(usize, f32)> = res
                .recipe
                .slots
                .iter()
                .enumerate()
                .filter(|&(_, &w)| w > 1e-6)
                .map(|(i, &w)| (i, w * total_w))
                .collect();
            let nnls_refl = eval_spectral_over_paper(&table, &nnls_terms, &paper);
            let nnls_p3 = spectral_to_linear_p3(&nnls_refl);

            // Compare against naive uniform weights across all 14 pigments at the true total concentration.
            let true_total_w: f32 = case.pigments.iter().map(|&(_, w)| w).sum();
            let naive_terms: Vec<(usize, f32)> = uniform_unit
                .iter()
                .map(|&(i, w)| (i, w * true_total_w))
                .collect();
            let naive_refl = eval_spectral_over_paper(&table, &naive_terms, &paper);
            let naive_p3 = spectral_to_linear_p3(&naive_refl);

            let nnls_rmse = spectral_rmse(&nnls_refl, &target_refl);
            let naive_rmse = spectral_rmse(&naive_refl, &target_refl);
            let nnls_de = oklab_delta(nnls_p3, target_p3);
            let naive_de = oklab_delta(naive_p3, target_p3);

            nnls_total_rmse += nnls_rmse as f64;
            naive_total_rmse += naive_rmse as f64;
            nnls_total_delta += nnls_de as f64;
            naive_total_delta += naive_de as f64;
            if nnls_rmse <= naive_rmse + 1e-4 {
                nnls_wins_rmse += 1;
            }
            if nnls_de <= naive_de + 1e-2 {
                nnls_wins_delta += 1;
            }

            // `recipe_preview_p3` must also stay finite and inside [0, 1]^3.
            let preview = recipe_preview_p3(&res.recipe, &catalog, &[], &paper);
            for ch in [preview.r, preview.g, preview.b] {
                if !ch.is_finite() || !(0.0..=1.0).contains(&ch) {
                    return Err(format!("recipe_preview_p3 invalid: {preview:?}"));
                }
            }

            Ok(())
        },
    );

    let mean_nnls_rmse = nnls_total_rmse / CASES as f64;
    let mean_naive_rmse = naive_total_rmse / CASES as f64;
    let mean_nnls_de = nnls_total_delta / CASES as f64;
    let mean_naive_de = naive_total_delta / CASES as f64;

    assert!(
        mean_nnls_rmse * 3.0 < mean_naive_rmse,
        "NNLS mean spectral RMSE ({mean_nnls_rmse:.5}) should beat naive uniform ({mean_naive_rmse:.5}) by >3x"
    );
    assert!(
        mean_nnls_de * 3.0 < mean_naive_de,
        "NNLS mean perceptual delta ({mean_nnls_de:.3}) should beat naive uniform ({mean_naive_de:.3}) by >3x"
    );
    assert!(
        nnls_wins_rmse >= (CASES * 95) / 100,
        "NNLS won RMSE on only {nnls_wins_rmse}/{CASES} mixtures (expected >= 95%)"
    );
    assert!(
        nnls_wins_delta >= (CASES * 95) / 100,
        "NNLS won perceptual delta on only {nnls_wins_delta}/{CASES} mixtures (expected >= 95%)"
    );
}

#[test]
fn prop_nnls_and_upsampler_degenerate_and_adversarial_inputs_never_panic_or_nan() {
    let catalog = PigmentCatalog::v1_full();
    let all = catalog.all_pigments();
    let mut rng = PropRng::new(0x0BAD_F00D_2026_1211);

    let edge_spectra = [
        Spectral8::ZERO,
        Spectral8::ONE,
        Spectral8::new([f32::NAN; CANONICAL_BAND_COUNT]),
        Spectral8::new([f32::INFINITY; CANONICAL_BAND_COUNT]),
        Spectral8::new([f32::NEG_INFINITY; CANONICAL_BAND_COUNT]),
        Spectral8::new([-5.0; CANONICAL_BAND_COUNT]),
        Spectral8::new([5.0; CANONICAL_BAND_COUNT]),
        Spectral8::new([0.0, f32::NAN, 1.0, -0.5, 2.0, f32::INFINITY, 1e-30, 0.5]),
    ];

    // Sweep explicit Cartesian matrix of degenerate target/paper/candidate/threshold cases.
    let candidate_slices: [&[_]; 3] = [&[], &all[..1], all];
    let thresholds = [-1.0, 0.0, 2.5, f32::INFINITY, f32::NAN];
    for target in &edge_spectra {
        for paper in &edge_spectra {
            for &cands in &candidate_slices {
                for &thresh in &thresholds {
                    let res = nnls_match_pigments(target, paper, cands, thresh);
                    for &w in &res.recipe.slots {
                        assert!(w.is_finite() && w >= 0.0, "non-finite/neg weight: {w}");
                    }
                    assert!(
                        res.recipe.water.is_finite() && (0.0..=1.0).contains(&res.recipe.water)
                    );
                    assert!(res.recipe.load.is_finite() && (0.0..=1.0).contains(&res.recipe.load));
                    assert!(res.perceptual_delta.is_finite() && res.perceptual_delta >= 0.0);
                    for ch in [res.preview_p3.r, res.preview_p3.g, res.preview_p3.b] {
                        assert!(ch.is_finite() && (0.0..=1.0).contains(&ch));
                    }
                    if let Some((k, s)) = res.fallback_ks {
                        for b in 0..CANONICAL_BAND_COUNT {
                            assert!(k.bands[b].is_finite() && k.bands[b] >= 0.0);
                            assert!(s.bands[b].is_finite() && s.bands[b] >= 0.0);
                        }
                    }
                }
            }
        }
    }

    // 500 randomized custom-pigment upsampling cases across all 3 opacity levels.
    let opacities = [
        CustomOpacityLevel::Transparent,
        CustomOpacityLevel::SemiOpaque,
        CustomOpacityLevel::Opaque,
    ];
    for idx in 0..500 {
        let color = if idx < 12 {
            ColorP3 {
                r: [0.0, 1.0, -2.0, 4.0, f32::NAN, f32::INFINITY][idx % 6],
                g: [0.0, 1.0, 3.0, -1.0, f32::NEG_INFINITY, 0.5][idx % 6],
                b: [1.0, 0.0, f32::NAN, 0.25, 2.0, -0.5][idx % 6],
            }
        } else {
            ColorP3 {
                r: rng.gen_range_f32(-0.5, 1.5),
                g: rng.gen_range_f32(-0.5, 1.5),
                b: rng.gen_range_f32(-0.5, 1.5),
            }
        };
        let opacity = opacities[idx % opacities.len()];
        let (k, s) = upsample_p3_to_pigment_ks(color, opacity);
        for b in 0..CANONICAL_BAND_COUNT {
            assert!(k.bands[b].is_finite() && k.bands[b] > 0.0);
            assert!(s.bands[b].is_finite() && s.bands[b] > 0.0);
        }
        let lay = kubelka_munk_layer(&k, &s, 1.0);
        let p3 = spectral_to_linear_p3(&lay.r);
        assert!(
            p3.r.is_finite()
                && p3.g.is_finite()
                && p3.b.is_finite()
                && (0.0..=1.0).contains(&p3.r)
                && (0.0..=1.0).contains(&p3.g)
                && (0.0..=1.0).contains(&p3.b)
        );
    }

    // Exercise `recipe_preview_p3` with degenerate recipe weights too.
    let paper = paper_reflectance_for_warmth(0.35);
    let zero_recipe = PigmentRecipe {
        slots: [0.0; MAX_PIGMENT_SLOTS],
        water: 0.5,
        load: 0.5,
    };
    let preview_zero = recipe_preview_p3(&zero_recipe, &catalog, &[], &paper);
    assert!(preview_zero.r.is_finite() && preview_zero.g.is_finite() && preview_zero.b.is_finite());
    let single_pb29 = PigmentRecipe::single(PigmentId::UltramarineBlue, 0.5, 0.5);
    let preview_pb29 = recipe_preview_p3(&single_pb29, &catalog, &[], &paper);
    assert!(preview_pb29.b > preview_pb29.r);
}

// =============================================================================
// 4. 8-band -> XYZ -> Linear Display P3 / OKLab / OKLCh / sRGB colorimetry
// =============================================================================

#[derive(Clone, Debug)]
struct ColorimetryCase {
    spectrum: Spectral8,
    neutral_gray: f32,
    out_of_gamut: ColorP3,
}

#[test]
fn prop_spectral_to_xyz_display_p3_oklch_and_srgb_pipeline() {
    const CASES: usize = 2_000;
    let xyz_mat = spectral_to_xyz_matrix();
    let p3_mat = spectral_to_linear_p3_matrix();

    // Exact CIE D65 whitepoint preservation.
    let d65_expected = [0.950_455_9_f32, 1.0_f32, 1.089_057_8_f32];
    for row in 0..3 {
        let xyz_sum: f32 = xyz_mat[row].iter().sum();
        assert!(
            (xyz_sum - d65_expected[row]).abs() < 2e-5,
            "D65 XYZ row {row}: got {xyz_sum}, expected {}",
            d65_expected[row]
        );
        let p3_sum: f32 = p3_mat[row].iter().sum();
        assert!(
            (p3_sum - 1.0).abs() < 2e-5,
            "D65 Display P3 row {row}: got {p3_sum}, expected 1.0"
        );
    }
    let white_p3 = spectral_to_linear_p3(&Spectral8::ONE);
    assert!((white_p3.r - 1.0).abs() < 1e-5);
    assert!((white_p3.g - 1.0).abs() < 1e-5);
    assert!((white_p3.b - 1.0).abs() < 1e-5);
    assert_eq!(linear_p3_to_srgb_u8(white_p3), [255, 255, 255]);

    let black_p3 = spectral_to_linear_p3(&Spectral8::ZERO);
    assert_eq!(black_p3, ColorP3::default());
    assert_eq!(linear_p3_to_srgb_u8(black_p3), [0, 0, 0]);

    run_property(
        "spectral_to_xyz_p3_srgb_pipeline",
        CASES,
        0xC010_4137_2026_1211,
        |rng, idx| {
            let spectrum = if idx < 8 {
                // Single-band unit impulse spectra (stress-test narrow spectral peaks near gamut edge).
                let mut b = [0.0f32; CANONICAL_BAND_COUNT];
                b[idx] = 1.0;
                Spectral8::new(b)
            } else {
                rng.gen_spectral_unit()
            };
            let neutral_gray = rng.gen_unit_f32();
            let out_of_gamut = ColorP3 {
                r: rng.gen_range_f32(-0.8, 1.8),
                g: rng.gen_range_f32(-0.8, 1.8),
                b: rng.gen_range_f32(-0.8, 1.8),
            };
            ColorimetryCase {
                spectrum,
                neutral_gray,
                out_of_gamut,
            }
        },
        |case| {
            vec![ColorimetryCase {
                spectrum: Spectral8::new([case.neutral_gray; CANONICAL_BAND_COUNT]),
                neutral_gray: case.neutral_gray * 0.5,
                out_of_gamut: ColorP3 {
                    r: case.out_of_gamut.r * 0.5,
                    g: case.out_of_gamut.g * 0.5,
                    b: case.out_of_gamut.b * 0.5,
                },
            }]
        },
        |case| {
            // (a) 8-band -> XYZ stays finite and non-negative with Y <= 1.
            let mut xyz = [0.0f32; 3];
            for row in 0..3 {
                for col in 0..CANONICAL_BAND_COUNT {
                    xyz[row] += xyz_mat[row][col] * case.spectrum.bands[col];
                }
                if !xyz[row].is_finite() || xyz[row] < -1e-6 {
                    return Err(format!("XYZ[{row}] invalid: {}", xyz[row]));
                }
            }
            if xyz[1] > 1.0 + 1e-5 {
                return Err(format!("luminance Y={} exceeded 1.0", xyz[1]));
            }

            // (b) 8-band -> Linear Display P3 stays finite in [0, 1]^3.
            let p3 = spectral_to_linear_p3(&case.spectrum);
            for ch in [p3.r, p3.g, p3.b] {
                if !ch.is_finite() || !(0.0..=1.0).contains(&ch) {
                    return Err(format!("spectral_to_linear_p3 out of [0,1]: {p3:?}"));
                }
            }

            // (c) Neutral gray spectrum preserves D65 neutrality across [0, 1].
            let gray_spec = Spectral8::new([case.neutral_gray; CANONICAL_BAND_COUNT]);
            let gray_p3 = spectral_to_linear_p3(&gray_spec);
            for ch in [gray_p3.r, gray_p3.g, gray_p3.b] {
                if (ch - case.neutral_gray).abs() > 1e-4 {
                    return Err(format!(
                        "neutral gray {} shifted to {gray_p3:?}",
                        case.neutral_gray
                    ));
                }
            }

            // (d) OETF transfer curve is finite, bounded in [0, 1], and u8 encoding matches rounding.
            let enc = linear_p3_encode_transfer(p3);
            let u8_rgb = linear_p3_to_srgb_u8(p3);
            for i in 0..3 {
                if !enc[i].is_finite() || !(0.0..=1.0).contains(&enc[i]) {
                    return Err(format!("OETF channel {i} invalid: {}", enc[i]));
                }
                let expected_u8 = (enc[i] * 255.0 + 0.5) as u8;
                if u8_rgb[i] != expected_u8 {
                    return Err(format!(
                        "u8 channel {i} mismatch: got {}, expected {expected_u8}",
                        u8_rgb[i]
                    ));
                }
            }

            // (e) OKLab & OKLCh roundtrip on in-gamut Linear Display P3.
            let lab = linear_p3_to_oklab(p3);
            let lab_rt = oklab_to_linear_p3(lab[0], lab[1], lab[2]);
            let lch = linear_p3_to_oklch(p3);
            let lch_rt = oklch_to_linear_p3(lch);
            for (rt, label) in [(lab_rt, "OKLab"), (lch_rt, "OKLCh")] {
                if (rt.r - p3.r).abs() > 1e-4
                    || (rt.g - p3.g).abs() > 1e-4
                    || (rt.b - p3.b).abs() > 1e-4
                {
                    return Err(format!("{label} roundtrip error: {p3:?} -> {rt:?}"));
                }
            }

            // (f) OKLCh gamut mapping brings arbitrary out-of-gamut P3 cleanly into [0, 1]^3
            // while preserving lightness L (for interior lightness) and not inflating chroma.
            let mapped = gamut_map_linear_p3_oklch(case.out_of_gamut);
            for ch in [mapped.r, mapped.g, mapped.b] {
                if !ch.is_finite() || !(0.0..=1.0).contains(&ch) {
                    return Err(format!(
                        "gamut_map_linear_p3_oklch left gamut: {:?} -> {mapped:?}",
                        case.out_of_gamut
                    ));
                }
            }
            let orig_lch = linear_p3_to_oklch(case.out_of_gamut);
            let mapped_lch = linear_p3_to_oklch(mapped);
            if orig_lch.l > 0.02 && orig_lch.l < 0.98 {
                if (mapped_lch.l - orig_lch.l).abs() > 2e-3 {
                    return Err(format!(
                        "gamut map shifted lightness: {} -> {}",
                        orig_lch.l, mapped_lch.l
                    ));
                }
                if mapped_lch.c > orig_lch.c + 2e-3 {
                    return Err(format!(
                        "gamut map inflated chroma: {} -> {}",
                        orig_lch.c, mapped_lch.c
                    ));
                }
            }

            // (g) f16x2 packing roundtrip preserves band values within half precision.
            let unpacked = Spectral8::unpack_f16x2(case.spectrum.pack_f16x2());
            for b in 0..CANONICAL_BAND_COUNT {
                if (unpacked.bands[b] - case.spectrum.bands[b]).abs() > 1e-3 {
                    return Err(format!(
                        "pack_f16x2 mismatch band {b}: {} vs {}",
                        case.spectrum.bands[b], unpacked.bands[b]
                    ));
                }
            }

            Ok(())
        },
    );
}

#[test]
fn nnls_dry_saunderson_matches_all_14_pigments_and_binary_mixes_without_pw6_bias() {
    let catalog = PigmentCatalog::v1_full();
    let candidates = catalog.all_pigments();
    let k2_dry = saunderson_k2_for_water(0.0);
    let paper_internal = paper_reflectance_for_warmth(0.35);
    let paper_external = saunderson_apply(&paper_internal, 0.03, k2_dry);
    let paper_pair = SpectralPair::opaque(paper_internal);
    let pw6_slot = PigmentId::TitaniumWhite.as_index();

    let mut failures = Vec::new();
    for p in candidates {
        let layer = kubelka_munk_layer(&p.k, &p.s, 1.0);
        let over = kubelka_compose_layers(&paper_pair, &layer);
        let dry_refl = saunderson_apply(&over.r, 0.03, k2_dry);
        let res = nnls_match_pigments(&dry_refl, &paper_external, candidates, 2.0);
        let pw6_w = res.recipe.slots[pw6_slot];
        let self_w = res.recipe.slots[p.id.as_index()];
        eprintln!(
            "single {:<6} ({:?}): delta={:.4}, fallback={}, self_w={:.3}, pw6_w={:.3}, dom={}",
            p.code,
            p.id,
            res.perceptual_delta,
            res.used_custom_fallback,
            self_w,
            pw6_w,
            res.recipe.dominant_slot()
        );
        if res.used_custom_fallback {
            failures.push(format!(
                "{} ({:?}) triggered custom fallback (delta={:.3})",
                p.code, p.id, res.perceptual_delta
            ));
        }
        if res.perceptual_delta >= 1.0 {
            failures.push(format!(
                "{} ({:?}) perceptual_delta={:.3} >= 1.0",
                p.code, p.id, res.perceptual_delta
            ));
        }
        if p.id != PigmentId::TitaniumWhite && pw6_w >= 0.05 {
            failures.push(format!(
                "{} ({:?}) spurious PW6 weight={:.3} >= 0.05",
                p.code, p.id, pw6_w
            ));
        }
    }

    let binary_mixes: [(&str, PigmentId, f32, PigmentId, f32); 4] = [
        (
            "PB15:3+PY110",
            PigmentId::PhthaloBlue,
            0.5,
            PigmentId::IndianYellow,
            0.5,
        ),
        (
            "PB29+PR177",
            PigmentId::UltramarineBlue,
            0.6,
            PigmentId::AlizarinCrimson,
            0.4,
        ),
        (
            "PR254+PY3",
            PigmentId::PyrrolRed,
            0.5,
            PigmentId::LemonYellow,
            0.5,
        ),
        (
            "PBr7+PB29",
            PigmentId::BurntUmber,
            0.5,
            PigmentId::UltramarineBlue,
            0.5,
        ),
    ];
    for (label, a, wa, b, wb) in binary_mixes {
        let layer = catalog.mix_wet_layer(&[(a, wa), (b, wb)], 1.0);
        let over = kubelka_compose_layers(&paper_pair, &layer);
        let dry_refl = saunderson_apply(&over.r, 0.03, k2_dry);
        let res = nnls_match_pigments(&dry_refl, &paper_external, candidates, 2.0);
        let pw6_w = res.recipe.slots[pw6_slot];
        eprintln!(
            "mix    {:<12}: delta={:.4}, fallback={}, wa={:.3}, wb={:.3}, pw6_w={:.3}",
            label,
            res.perceptual_delta,
            res.used_custom_fallback,
            res.recipe.slots[a.as_index()],
            res.recipe.slots[b.as_index()],
            pw6_w
        );
        if res.used_custom_fallback {
            failures.push(format!(
                "mix {label} triggered custom fallback (delta={:.3})",
                res.perceptual_delta
            ));
        }
        if res.perceptual_delta >= 1.0 {
            failures.push(format!(
                "mix {label} perceptual_delta={:.3} >= 1.0",
                res.perceptual_delta
            ));
        }
        if pw6_w >= 0.05 {
            failures.push(format!(
                "mix {label} spurious PW6 weight={:.3} >= 0.05",
                pw6_w
            ));
        }
    }

    assert!(
        failures.is_empty(),
        "Dry Saunderson NNLS failures ({}):\n  - {}",
        failures.len(),
        failures.join("\n  - ")
    );
}
