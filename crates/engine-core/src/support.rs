//! Physical paper support interface (`SupportMap`) and deterministic multi-paper
//! cotton watercolor generator (`R16Unorm` height + absorbency & micro-roughness)
//! for all 4 v1 supports (`ColdPressCotton`, `RoughCotton`, `HotPressCotton`, `WarmCreamCotton`),
//! ready to swap in scanned `CC0-1.0` paper maps without changing engine code.

use core::f32::consts::{PI, SQRT_2, TAU};

use serde::{Deserialize, Serialize};

use crate::spectral::Spectral8;

/// Default tileable support texture resolution (1024x1024 per ADR-0005).
pub const SUPPORT_TEXTURE_SIZE: u32 = 1024;

/// Curated studio paper support kinds (all 4 v1 cotton supports from Issue #7).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
pub enum SupportKind {
    /// Algodón Prensado en Frío (Cold Press) — balanced organic tooth (default).
    #[default]
    ColdPressCotton = 0,
    /// Algodón Grano Grueso (Rough) — deep valleys for dramatic granulation & dry-brush.
    RoughCotton = 1,
    /// Algodón Prensado en Caliente (Hot Press) — silky fine surface for crisp detail & glazes.
    HotPressCotton = 2,
    /// Algodón Crema Cálido — warm archival ivory cotton reflectance + soft cold-press tooth.
    WarmCreamCotton = 3,
}

impl SupportKind {
    pub const ALL: [SupportKind; 4] = [
        SupportKind::ColdPressCotton,
        SupportKind::RoughCotton,
        SupportKind::HotPressCotton,
        SupportKind::WarmCreamCotton,
    ];

    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::RoughCotton,
            2 => Self::HotPressCotton,
            3 => Self::WarmCreamCotton,
            _ => Self::ColdPressCotton,
        }
    }

    pub fn display_name(self) -> &'static str {
        match self {
            Self::ColdPressCotton => "Algodón Prensado en Frío",
            Self::RoughCotton => "Algodón Grano Grueso",
            Self::HotPressCotton => "Algodón Prensado en Caliente",
            Self::WarmCreamCotton => "Algodón Crema Cálido",
        }
    }

    pub fn default_warmth(self) -> f32 {
        match self {
            Self::ColdPressCotton => 0.35,
            Self::RoughCotton => 0.38,
            Self::HotPressCotton => 0.24,
            Self::WarmCreamCotton => 0.80,
        }
    }
}

/// Alias matching multi-paper v1 support generation.
pub type ProceduralCottonSupport = ProceduralColdPressSupport;

/// Compute bare 8-band cotton paper reflectance modulated smoothly by `warmth` (`0.0..1.0`).
pub fn paper_reflectance_for_warmth(warmth: f32) -> Spectral8 {
    let w = warmth.clamp(0.0, 1.0);
    // Cool bright cotton (~0.0) <-> warm archival cream cotton (~1.0)
    const COOL: [f32; 8] = [0.942, 0.952, 0.958, 0.962, 0.964, 0.964, 0.962, 0.958];
    const WARM: [f32; 8] = [0.805, 0.855, 0.895, 0.928, 0.948, 0.958, 0.958, 0.952];
    let mut out = [0.0f32; 8];
    for i in 0..8 {
        out[i] = COOL[i] + (WARM[i] - COOL[i]) * w;
    }
    Spectral8::new(out)
}

/// Physical metadata describing a paper support sheet.
#[derive(Clone, Debug, PartialEq)]
pub struct SupportDescriptor {
    pub kind: SupportKind,
    pub name: &'static str,
    pub px_per_mm: f32,
    /// Physical size of one texture tile in millimeters.
    pub tile_physical_mm: f32,
    /// Baseline capillary absorbency `[0.0, 1.0]`.
    pub absorbency: f32,
    /// Internal/external gelatin sizing `[0.0, 1.0]` (controls drying & pinning).
    pub sizing: f32,
    /// Paper warmth `[0.0 = bright white, 1.0 = warm cream cotton]`.
    pub warmth: f32,
    /// Document-deterministic seed for low-frequency procedural modulation.
    pub seed: u64,
    /// Bare 8-band paper reflectance spectrum (~0.90–0.96 warm cotton white).
    pub paper_reflectance: Spectral8,
}

impl SupportDescriptor {
    pub fn cold_press_cotton(px_per_mm: f32, seed: u64) -> Self {
        Self::for_kind(SupportKind::ColdPressCotton, px_per_mm, 0.35, seed)
    }

    pub fn for_kind(kind: SupportKind, px_per_mm: f32, warmth: f32, seed: u64) -> Self {
        let w = warmth.clamp(0.0, 1.0);
        let (tile_physical_mm, absorbency, sizing) = match kind {
            SupportKind::ColdPressCotton => (52.0, 0.62, 0.58),
            SupportKind::RoughCotton => (64.0, 0.68, 0.52),
            SupportKind::HotPressCotton => (36.0, 0.48, 0.72),
            SupportKind::WarmCreamCotton => (50.0, 0.64, 0.56),
        };
        let paper_reflectance = if kind == SupportKind::ColdPressCotton && (w - 0.35).abs() < 1e-4 {
            Spectral8::new([0.905, 0.928, 0.942, 0.952, 0.958, 0.962, 0.960, 0.954])
        } else {
            paper_reflectance_for_warmth(w)
        };
        Self {
            kind,
            name: kind.display_name(),
            px_per_mm,
            tile_physical_mm,
            absorbency,
            sizing,
            warmth: w,
            seed,
            paper_reflectance,
        }
    }
}

/// Sampled support properties at a single texel.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct SupportSample {
    /// Normalized paper surface height `[0.0 = deep valley, 1.0 = peak crest]`.
    pub height: f32,
    /// Local capillary absorbency `[0.0, 1.0]`.
    pub absorbency: f32,
    /// Local micro-roughness `[0.0, 1.0]` for dry-brush and specular break-up.
    pub micro_roughness: f32,
}

/// Unified support texture interface (ADR-0005), backed either by deterministic
/// procedural cold-press cotton or scanned `CC0-1.0` photometric stereo maps.
pub trait SupportMap: Send + Sync {
    fn width(&self) -> u32;
    fn height(&self) -> u32;
    /// High-precision `R16Unorm` heightfield (`width * height` elements).
    fn height_r16_unorm(&self) -> &[u16];
    /// Auxiliary `RG8Unorm` (`[absorbency, micro_roughness]`, `width * height` elements).
    fn aux_rg8_unorm(&self) -> &[[u8; 2]];
    fn descriptor(&self) -> &SupportDescriptor;

    /// Whether `height_r16_unorm()` is already calibrated to the physical relief amplitude of
    /// its [`SupportKind`] (true for procedural studio cotton supports; false by default for
    /// raw external/photometric maps so the GPU uploader can normalize narrow scans safely).
    fn has_calibrated_height_range(&self) -> bool {
        false
    }

    fn sample(&self, x: u32, y: u32) -> SupportSample {
        let w = self.width();
        let h = self.height();
        let idx = ((y % h) * w + (x % w)) as usize;
        let height = self.height_r16_unorm()[idx] as f32 / 65535.0;
        let [abs_u8, rough_u8] = self.aux_rg8_unorm()[idx];
        SupportSample {
            height,
            absorbency: abs_u8 as f32 / 255.0,
            micro_roughness: rough_u8 as f32 / 255.0,
        }
    }
}

/// Ready-to-use container for scanned `CC0-1.0` paper maps loaded from disk/assets.
#[derive(Clone, Debug)]
pub struct Cc0SupportMap {
    width: u32,
    height: u32,
    height_r16: Vec<u16>,
    aux_rg8: Vec<[u8; 2]>,
    descriptor: SupportDescriptor,
}

impl Cc0SupportMap {
    pub fn from_raw_r16_and_aux(
        width: u32,
        height: u32,
        height_r16: Vec<u16>,
        aux_rg8: Vec<[u8; 2]>,
        descriptor: SupportDescriptor,
    ) -> Result<Self, &'static str> {
        let expected = (width as usize).saturating_mul(height as usize);
        if height_r16.len() != expected || aux_rg8.len() != expected || expected == 0 {
            return Err("invalid support map dimensions");
        }
        Ok(Self {
            width,
            height,
            height_r16,
            aux_rg8,
            descriptor,
        })
    }
}

impl SupportMap for Cc0SupportMap {
    fn width(&self) -> u32 {
        self.width
    }
    fn height(&self) -> u32 {
        self.height
    }
    fn height_r16_unorm(&self) -> &[u16] {
        &self.height_r16
    }
    fn aux_rg8_unorm(&self) -> &[[u8; 2]] {
        &self.aux_rg8
    }
    fn descriptor(&self) -> &SupportDescriptor {
        &self.descriptor
    }
}

/// Per-support procedural micro-relief synthesis parameters calibrated for 1024x1024 toroidal tiles.
#[derive(Copy, Clone, Debug)]
struct PaperSynthesisProfile {
    seed_salt: u64,
    p_warp: u32,
    p_macro: u32,
    p_tooth: u32,
    p_med: u32,
    p_fine: u32,
    p_micro: u32,
    p_felt_coarse: u32,
    p_felt_fine: u32,
    warp_hills: f32,
    warp_felt: f32,
    w_hills: f32,
    w_felt: f32,
    w_fiber: f32,
    w_micro: f32,
    fiber_density_div: f32,
    fiber_len_min: f32,
    fiber_len_span: f32,
    fiber_amp_scale: f32,
    height_lo: f32,
    height_hi: f32,
    height_clamp_lo: f32,
    height_clamp_hi: f32,
    /// Optional symmetric tanh S-curve contrast gain (`0.0` = pure linear percentile mapping).
    height_contrast_k: f32,
    slope_gain: f32,
    abs_valley_gain: f32,
    abs_fiber_gain: f32,
    abs_micro_gain: f32,
    rough_base: f32,
    rough_slope: f32,
    rough_micro: f32,
    rough_fiber: f32,
    rough_min: f32,
    rough_max: f32,
}

impl PaperSynthesisProfile {
    const fn for_kind(kind: SupportKind) -> Self {
        match kind {
            // Exact canonical cold-press cotton baseline (bit-exact with v0.1 cold-press tests).
            SupportKind::ColdPressCotton => Self {
                seed_salt: 0x9E37_79B9_7F4A_7C15,
                p_warp: 12,
                p_macro: 18,
                p_tooth: 36,
                p_med: 72,
                p_fine: 144,
                p_micro: 256,
                p_felt_coarse: 38,
                p_felt_fine: 76,
                warp_hills: 0.017,
                warp_felt: 0.008,
                w_hills: 0.38,
                w_felt: 0.36,
                w_fiber: 0.14,
                w_micro: 0.12,
                fiber_density_div: 160.0,
                fiber_len_min: 14.0,
                fiber_len_span: 30.0,
                fiber_amp_scale: 1.0,
                height_lo: 0.04,
                height_hi: 0.96,
                height_clamp_lo: 0.02,
                height_clamp_hi: 0.98,
                height_contrast_k: 0.0,
                slope_gain: 6.5,
                abs_valley_gain: 0.36,
                abs_fiber_gain: 0.14,
                abs_micro_gain: 0.08,
                rough_base: 0.14,
                rough_slope: 0.44,
                rough_micro: 0.26,
                rough_fiber: 0.16,
                rough_min: 0.05,
                rough_max: 0.98,
            },
            // Bold, deep lower-frequency hills/valleys with high relief amplitude and strong
            // valley absorbency contrast for dramatic granulation and broken dry-brush.
            SupportKind::RoughCotton => Self {
                seed_salt: 0xD1B5_4A32_D192_ED03,
                p_warp: 8,
                p_macro: 10,
                p_tooth: 20,
                p_med: 42,
                p_fine: 96,
                p_micro: 192,
                p_felt_coarse: 20,
                p_felt_fine: 44,
                warp_hills: 0.026,
                warp_felt: 0.014,
                w_hills: 0.34,
                w_felt: 0.46,
                w_fiber: 0.12,
                w_micro: 0.08,
                fiber_density_div: 135.0,
                fiber_len_min: 18.0,
                fiber_len_span: 36.0,
                fiber_amp_scale: 1.18,
                height_lo: 0.01,
                height_hi: 0.99,
                height_clamp_lo: 0.005,
                height_clamp_hi: 0.995,
                height_contrast_k: 2.2,
                slope_gain: 9.5,
                abs_valley_gain: 0.54,
                abs_fiber_gain: 0.15,
                abs_micro_gain: 0.08,
                rough_base: 0.24,
                rough_slope: 0.52,
                rough_micro: 0.22,
                rough_fiber: 0.18,
                rough_min: 0.08,
                rough_max: 0.99,
            },
            // Silky calendered high-frequency cotton grain with tight gentle relief variance,
            // stronger gelatin sizing, and low micro-roughness for luminous glazes and crisp lines.
            SupportKind::HotPressCotton => Self {
                seed_salt: 0x94D0_49BB_1331_11EB,
                p_warp: 18,
                p_macro: 32,
                p_tooth: 64,
                p_med: 128,
                p_fine: 224,
                p_micro: 360,
                p_felt_coarse: 72,
                p_felt_fine: 144,
                warp_hills: 0.008,
                warp_felt: 0.004,
                w_hills: 0.26,
                w_felt: 0.18,
                w_fiber: 0.24,
                w_micro: 0.32,
                fiber_density_div: 210.0,
                fiber_len_min: 10.0,
                fiber_len_span: 16.0,
                fiber_amp_scale: 0.72,
                height_lo: 0.30,
                height_hi: 0.70,
                height_clamp_lo: 0.25,
                height_clamp_hi: 0.75,
                height_contrast_k: 0.0,
                slope_gain: 5.5,
                abs_valley_gain: 0.28,
                abs_fiber_gain: 0.06,
                abs_micro_gain: 0.04,
                rough_base: 0.06,
                rough_slope: 0.24,
                rough_micro: 0.14,
                rough_fiber: 0.08,
                rough_min: 0.03,
                rough_max: 0.62,
            },
            // Soft archival cold-press cotton with richer rag-fiber weave, gentler relief than
            // standard ColdPress, and warm archival cream reflectance spectrum.
            SupportKind::WarmCreamCotton => Self {
                seed_salt: 0xBF58_476D_1CE4_E5B9,
                p_warp: 14,
                p_macro: 22,
                p_tooth: 44,
                p_med: 88,
                p_fine: 168,
                p_micro: 288,
                p_felt_coarse: 46,
                p_felt_fine: 92,
                warp_hills: 0.014,
                warp_felt: 0.007,
                w_hills: 0.35,
                w_felt: 0.30,
                w_fiber: 0.21,
                w_micro: 0.14,
                fiber_density_div: 145.0,
                fiber_len_min: 16.0,
                fiber_len_span: 32.0,
                fiber_amp_scale: 1.08,
                height_lo: 0.14,
                height_hi: 0.86,
                height_clamp_lo: 0.10,
                height_clamp_hi: 0.90,
                height_contrast_k: 0.0,
                slope_gain: 6.2,
                abs_valley_gain: 0.34,
                abs_fiber_gain: 0.11,
                abs_micro_gain: 0.06,
                rough_base: 0.11,
                rough_slope: 0.38,
                rough_micro: 0.22,
                rough_fiber: 0.15,
                rough_min: 0.04,
                rough_max: 0.92,
            },
        }
    }
}

/// Deterministic high-quality seamless cotton watercolor paper generator (`1024x1024`)
/// supporting all 4 curated studio papers (`ColdPressCotton`, `RoughCotton`, `HotPressCotton`,
/// `WarmCreamCotton`).
///
/// Combines four periodic physical grain layers:
/// 1. Domain-warped multi-scale periodic Perlin gradient noise (isotropic organic hills/valleys),
/// 2. Dual-scale periodic Worley felt-blanket pillows & valleys (mould-made roller dimples),
/// 3. Toroidally wrapped interlaced cotton cellulose micro-fibers,
/// 4. High-frequency microscopic tooth, slope-derived micro-roughness, and valley-correlated
///    capillary absorbency normalized per support physical class.
#[derive(Clone, Debug)]
pub struct ProceduralColdPressSupport {
    width: u32,
    height: u32,
    height_r16: Vec<u16>,
    aux_rg8: Vec<[u8; 2]>,
    descriptor: SupportDescriptor,
}

impl ProceduralColdPressSupport {
    pub fn generate(size: u32, descriptor: SupportDescriptor) -> Self {
        let profile = PaperSynthesisProfile::for_kind(descriptor.kind);
        let w = size.max(64);
        let h = w;
        let len = (w as usize) * (h as usize);
        let mut rng = SplitMix64::new(descriptor.seed ^ profile.seed_salt);

        // Scale periods proportionally when generating smaller test tiles while keeping exact
        // physical paper frequencies at the canonical 1024x1024 resolution.
        let p_warp = scale_period(profile.p_warp, w);
        let p_macro = scale_period(profile.p_macro, w);
        let p_tooth = scale_period(profile.p_tooth, w);
        let p_med = scale_period(profile.p_med, w);
        let p_fine = scale_period(profile.p_fine, w);
        let p_micro = scale_period(profile.p_micro, w);
        let p_felt_coarse = scale_period(profile.p_felt_coarse, w);
        let p_felt_fine = scale_period(profile.p_felt_fine, w);

        let warp_u_grid = PeriodicGradientGrid::new(p_warp, &mut rng);
        let warp_v_grid = PeriodicGradientGrid::new(p_warp, &mut rng);
        let macro_grid = PeriodicGradientGrid::new(p_macro, &mut rng);
        let tooth_grid = PeriodicGradientGrid::new(p_tooth, &mut rng);
        let med_grid = PeriodicGradientGrid::new(p_med, &mut rng);
        let fine_grid = PeriodicGradientGrid::new(p_fine, &mut rng);
        let micro_grid = PeriodicGradientGrid::new(p_micro, &mut rng);

        let felt_coarse = PeriodicWorleyGrid::new(p_felt_coarse, &mut rng);
        let felt_fine = PeriodicWorleyGrid::new(p_felt_fine, &mut rng);

        // Layer 3: Scatter isotropic toroidally-wrapped interlaced cotton cellulose fibers.
        let fiber_field = generate_periodic_cotton_fibers(
            w,
            h,
            profile.fiber_density_div,
            profile.fiber_len_min,
            profile.fiber_len_span,
            profile.fiber_amp_scale,
            &mut rng,
        );

        let mut raw_height = vec![0.0f32; len];
        let mut micro_field = vec![0.0f32; len];
        let inv_w = 1.0 / w as f32;
        let inv_h = 1.0 / h as f32;
        let wu = w as usize;
        let hu = h as usize;
        let threads = if w >= 256 {
            std::thread::available_parallelism()
                .map(|n| n.get())
                .unwrap_or(4)
                .min(10)
                .min(hu)
        } else {
            1
        };

        let (min_raw, max_raw) = if threads <= 1 {
            let mut min_r = f32::INFINITY;
            let mut max_r = f32::NEG_INFINITY;
            for y in 0..h {
                let v = y as f32 * inv_h;
                let row_off = (y * w) as usize;
                for x in 0..w {
                    let u = x as f32 * inv_w;
                    let idx = row_off + x as usize;
                    let wu_s = warp_u_grid.sample_signed(u, v);
                    let wv_s = warp_v_grid.sample_signed(u, v);
                    let u_hills = u + profile.warp_hills * wu_s;
                    let v_hills = v + profile.warp_hills * wv_s;
                    let u_felt = u + profile.warp_felt * wu_s;
                    let v_felt = v + profile.warp_felt * wv_s;

                    let hills = 0.44 * macro_grid.sample_unit(u_hills, v_hills)
                        + 0.36 * tooth_grid.sample_unit(u_hills, v_hills)
                        + 0.20 * med_grid.sample_unit(u_hills, v_hills);
                    let felt = 0.65 * felt_coarse.sample_dimple(u_felt, v_felt)
                        + 0.35 * felt_fine.sample_dimple(u_felt, v_felt);
                    let micro =
                        0.58 * fine_grid.sample_unit(u, v) + 0.42 * micro_grid.sample_unit(u, v);
                    micro_field[idx] = micro;

                    let h_val = profile.w_hills * hills
                        + profile.w_felt * felt
                        + profile.w_fiber * fiber_field[idx]
                        + profile.w_micro * micro;
                    raw_height[idx] = h_val;
                    if h_val < min_r {
                        min_r = h_val;
                    }
                    if h_val > max_r {
                        max_r = h_val;
                    }
                }
            }
            (min_r, max_r)
        } else {
            let chunk_rows = hu.div_ceil(threads);
            let chunk_elems = chunk_rows * wu;
            let mut min_r = f32::INFINITY;
            let mut max_r = f32::NEG_INFINITY;
            std::thread::scope(|scope| {
                let mut handles = Vec::with_capacity(threads);
                for (chunk_idx, ((raw_chunk, micro_chunk), fiber_chunk)) in raw_height
                    .chunks_mut(chunk_elems)
                    .zip(micro_field.chunks_mut(chunk_elems))
                    .zip(fiber_field.chunks(chunk_elems))
                    .enumerate()
                {
                    let y_start = chunk_idx * chunk_rows;
                    let rows_here = raw_chunk.len() / wu;
                    let warp_u_ref = &warp_u_grid;
                    let warp_v_ref = &warp_v_grid;
                    let macro_ref = &macro_grid;
                    let tooth_ref = &tooth_grid;
                    let med_ref = &med_grid;
                    let fine_ref = &fine_grid;
                    let micro_ref = &micro_grid;
                    let felt_c_ref = &felt_coarse;
                    let felt_f_ref = &felt_fine;
                    handles.push(scope.spawn(move || {
                        let mut l_min = f32::INFINITY;
                        let mut l_max = f32::NEG_INFINITY;
                        for ly in 0..rows_here {
                            let y = (y_start + ly) as u32;
                            let v = y as f32 * inv_h;
                            let row_off = ly * wu;
                            for x in 0..w {
                                let u = x as f32 * inv_w;
                                let idx = row_off + x as usize;
                                let wu_s = warp_u_ref.sample_signed(u, v);
                                let wv_s = warp_v_ref.sample_signed(u, v);
                                let u_hills = u + profile.warp_hills * wu_s;
                                let v_hills = v + profile.warp_hills * wv_s;
                                let u_felt = u + profile.warp_felt * wu_s;
                                let v_felt = v + profile.warp_felt * wv_s;

                                let hills = 0.44 * macro_ref.sample_unit(u_hills, v_hills)
                                    + 0.36 * tooth_ref.sample_unit(u_hills, v_hills)
                                    + 0.20 * med_ref.sample_unit(u_hills, v_hills);
                                let felt = 0.65 * felt_c_ref.sample_dimple(u_felt, v_felt)
                                    + 0.35 * felt_f_ref.sample_dimple(u_felt, v_felt);
                                let micro = 0.58 * fine_ref.sample_unit(u, v)
                                    + 0.42 * micro_ref.sample_unit(u, v);
                                micro_chunk[idx] = micro;

                                let h_val = profile.w_hills * hills
                                    + profile.w_felt * felt
                                    + profile.w_fiber * fiber_chunk[idx]
                                    + profile.w_micro * micro;
                                raw_chunk[idx] = h_val;
                                if h_val < l_min {
                                    l_min = h_val;
                                }
                                if h_val > l_max {
                                    l_max = h_val;
                                }
                            }
                        }
                        (l_min, l_max)
                    }));
                }
                for hdl in handles {
                    if let Ok((lo, hi)) = hdl.join() {
                        min_r = min_r.min(lo);
                        max_r = max_r.max(hi);
                    }
                }
            });
            (min_r, max_r)
        };

        // Histogram-based robust percentile normalization tailored to each paper's relief range.
        let (low_ref, high_ref) = robust_percentiles(&raw_height, min_raw, max_raw, 0.003, 0.997);
        let span = (high_ref - low_ref).max(1e-5);
        let inv_span = 1.0 / span;
        let mut height_norm = vec![0.0f32; len];
        let mut height_r16 = vec![0u16; len];
        let height_range = profile.height_hi - profile.height_lo;
        let contrast_denom = if profile.height_contrast_k > 0.0 {
            (0.5 * profile.height_contrast_k).tanh()
        } else {
            1.0
        };
        let inv_contrast_denom = 1.0 / contrast_denom;

        if threads <= 1 {
            for i in 0..len {
                let t_lin = (raw_height[i] - low_ref) * inv_span;
                let t = if profile.height_contrast_k > 0.0 {
                    0.5 + 0.5
                        * (((t_lin - 0.5) * profile.height_contrast_k).tanh() * inv_contrast_denom)
                } else {
                    t_lin
                };
                let h_mapped = (profile.height_lo + height_range * t)
                    .clamp(profile.height_clamp_lo, profile.height_clamp_hi);
                height_norm[i] = h_mapped;
                height_r16[i] = (h_mapped * 65535.0 + 0.5) as u16;
            }
        } else {
            let chunk_elems = len.div_ceil(threads);
            std::thread::scope(|scope| {
                for ((raw_c, norm_c), r16_c) in raw_height
                    .chunks(chunk_elems)
                    .zip(height_norm.chunks_mut(chunk_elems))
                    .zip(height_r16.chunks_mut(chunk_elems))
                {
                    scope.spawn(move || {
                        if profile.height_contrast_k > 0.0 {
                            for i in 0..raw_c.len() {
                                let t_lin = (raw_c[i] - low_ref) * inv_span;
                                let t = 0.5
                                    + 0.5
                                        * (((t_lin - 0.5) * profile.height_contrast_k).tanh()
                                            * inv_contrast_denom);
                                let h_mapped = (profile.height_lo + height_range * t)
                                    .clamp(profile.height_clamp_lo, profile.height_clamp_hi);
                                norm_c[i] = h_mapped;
                                r16_c[i] = (h_mapped * 65535.0 + 0.5) as u16;
                            }
                        } else {
                            for i in 0..raw_c.len() {
                                let t_lin = (raw_c[i] - low_ref) * inv_span;
                                let h_mapped = (profile.height_lo + height_range * t_lin)
                                    .clamp(profile.height_clamp_lo, profile.height_clamp_hi);
                                norm_c[i] = h_mapped;
                                r16_c[i] = (h_mapped * 65535.0 + 0.5) as u16;
                            }
                        }
                    });
                }
            });
        }

        // Compute periodic finite-difference slope for micro-roughness and valley-correlated absorbency.
        let mut aux_rg8 = vec![[0u8; 2]; len];
        let base_abs = descriptor.absorbency.clamp(0.15, 0.90);
        let sizing_mod = 1.0 - 0.25 * descriptor.sizing.clamp(0.0, 1.0);
        let slope_scale = (w as f32 / 1024.0).max(0.25);
        let slope_mult = profile.slope_gain / slope_scale;
        let valley_mult = profile.abs_valley_gain * sizing_mod;

        let compute_aux_rows = |aux_chunk: &mut [[u8; 2]],
                                y_start: usize,
                                height_ref: &[f32],
                                fiber_ref: &[f32],
                                micro_ref: &[f32]| {
            let rows_here = aux_chunk.len() / wu;
            for ly in 0..rows_here {
                let y = (y_start + ly) as u32;
                let ym = if y == 0 { h - 1 } else { y - 1 };
                let yp = if y + 1 == h { 0 } else { y + 1 };
                let row = (y * w) as usize;
                let row_m = (ym * w) as usize;
                let row_p = (yp * w) as usize;
                let dst_row = ly * wu;

                for x in 0..w {
                    let xm = if x == 0 { w - 1 } else { x - 1 };
                    let xp = if x + 1 == w { 0 } else { x + 1 };
                    let idx = row + x as usize;

                    let h_c = height_ref[idx];
                    let dh_dx =
                        (height_ref[row + xp as usize] - height_ref[row + xm as usize]) * 0.5;
                    let dh_dy =
                        (height_ref[row_p + x as usize] - height_ref[row_m + x as usize]) * 0.5;
                    let slope = (dh_dx * dh_dx + dh_dy * dh_dy).sqrt() * slope_mult;

                    let fiber = fiber_ref[idx];
                    let micro = micro_ref[idx];

                    let abs_val = (base_abs
                        + (0.5 - h_c) * valley_mult
                        + (fiber - 0.5) * profile.abs_fiber_gain
                        + (micro - 0.5) * profile.abs_micro_gain)
                        .clamp(0.12, 0.98);

                    let fiber_edge = ((fiber - 0.5).abs() * 2.0).clamp(0.0, 1.0);
                    let rough_val = (profile.rough_base
                        + profile.rough_slope * slope.clamp(0.0, 1.0)
                        + profile.rough_micro * micro
                        + profile.rough_fiber * fiber_edge)
                        .clamp(profile.rough_min, profile.rough_max);

                    aux_chunk[dst_row + x as usize] = [
                        (abs_val * 255.0 + 0.5) as u8,
                        (rough_val * 255.0 + 0.5) as u8,
                    ];
                }
            }
        };

        if threads <= 1 {
            compute_aux_rows(&mut aux_rg8, 0, &height_norm, &fiber_field, &micro_field);
        } else {
            let chunk_rows = hu.div_ceil(threads);
            let chunk_elems = chunk_rows * wu;
            let height_ref = &height_norm;
            let fiber_ref = &fiber_field;
            let micro_ref = &micro_field;
            std::thread::scope(|scope| {
                for (chunk_idx, aux_chunk) in aux_rg8.chunks_mut(chunk_elems).enumerate() {
                    let y_start = chunk_idx * chunk_rows;
                    scope.spawn(move || {
                        compute_aux_rows(aux_chunk, y_start, height_ref, fiber_ref, micro_ref);
                    });
                }
            });
        }

        Self {
            width: w,
            height: h,
            height_r16,
            aux_rg8,
            descriptor,
        }
    }
}

impl SupportMap for ProceduralColdPressSupport {
    fn width(&self) -> u32 {
        self.width
    }
    fn height(&self) -> u32 {
        self.height
    }
    fn height_r16_unorm(&self) -> &[u16] {
        &self.height_r16
    }
    fn aux_rg8_unorm(&self) -> &[[u8; 2]] {
        &self.aux_rg8
    }
    fn descriptor(&self) -> &SupportDescriptor {
        &self.descriptor
    }
    fn has_calibrated_height_range(&self) -> bool {
        true
    }
}

#[inline]
fn scale_period(canonical_1024: u32, size: u32) -> u32 {
    if size == 1024 {
        canonical_1024
    } else {
        ((canonical_1024.saturating_mul(size) + 512) / 1024)
            .max(4)
            .min((size / 2).max(4))
    }
}

/// Fast deterministic SplitMix64 PRNG using all 64 bits of the document seed.
struct SplitMix64 {
    state: u64,
}

impl SplitMix64 {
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

    /// Uniform `f32` in `[0.0, 1.0)`.
    #[inline]
    fn next_f32(&mut self) -> f32 {
        ((self.next_u64() >> 40) as f32) * (1.0 / 16_777_216.0)
    }
}

#[inline(always)]
fn wrap_unit(x: f32) -> f32 {
    let f = x - x.floor();
    if f >= 1.0 {
        0.0
    } else {
        f
    }
}

/// Precomputed toroidal 2D Perlin gradient grid with `C^2` quintic Hermite interpolation.
struct PeriodicGradientGrid {
    period: u32,
    grads: Vec<[f32; 2]>,
}

impl PeriodicGradientGrid {
    fn new(period: u32, rng: &mut SplitMix64) -> Self {
        let p = period.max(2);
        let count = (p * p) as usize;
        let mut grads = Vec::with_capacity(count);
        for _ in 0..count {
            let angle = rng.next_f32() * TAU;
            grads.push([angle.cos(), angle.sin()]);
        }
        Self { period: p, grads }
    }

    /// Sample signed periodic Perlin gradient noise in approximately `[-1.0, 1.0]`.
    #[inline(always)]
    fn sample_signed(&self, u: f32, v: f32) -> f32 {
        let p = self.period;
        let pf = p as f32;
        let fx = wrap_unit(u) * pf;
        let fy = wrap_unit(v) * pf;

        let fl_x = fx.floor();
        let fl_y = fy.floor();
        let x0_raw = fl_x as u32;
        let y0_raw = fl_y as u32;
        let x0 = if x0_raw >= p { 0 } else { x0_raw };
        let y0 = if y0_raw >= p { 0 } else { y0_raw };
        let x1 = if x0 + 1 == p { 0 } else { x0 + 1 };
        let y1 = if y0 + 1 == p { 0 } else { y0 + 1 };

        let tx = fx - fl_x;
        let ty = fy - fl_y;
        // Quintic fade 6t^5 - 15t^4 + 10t^3 for C^2 seamless continuity.
        let sx = tx * tx * tx * (tx * (tx * 6.0 - 15.0) + 10.0);
        let sy = ty * ty * ty * (ty * (ty * 6.0 - 15.0) + 10.0);

        let r0 = (y0 * p) as usize;
        let r1 = (y1 * p) as usize;
        let g00 = self.grads[r0 + x0 as usize];
        let g10 = self.grads[r0 + x1 as usize];
        let g01 = self.grads[r1 + x0 as usize];
        let g11 = self.grads[r1 + x1 as usize];

        let d00 = g00[0] * tx + g00[1] * ty;
        let d10 = g10[0] * (tx - 1.0) + g10[1] * ty;
        let d01 = g01[0] * tx + g01[1] * (ty - 1.0);
        let d11 = g11[0] * (tx - 1.0) + g11[1] * (ty - 1.0);

        let a = d00 + (d10 - d00) * sx;
        let b = d01 + (d11 - d01) * sx;
        ((a + (b - a) * sy) * SQRT_2).clamp(-1.0, 1.0)
    }

    #[inline(always)]
    fn sample_unit(&self, u: f32, v: f32) -> f32 {
        0.5 + 0.5 * self.sample_signed(u, v)
    }
}

/// Precomputed toroidal 2D Worley cellular grid modeling cold-press woolen-felt dimples.
struct PeriodicWorleyGrid {
    period: u32,
    points: Vec<[f32; 2]>,
}

impl PeriodicWorleyGrid {
    fn new(period: u32, rng: &mut SplitMix64) -> Self {
        let p = period.max(2);
        let count = (p * p) as usize;
        let mut points = Vec::with_capacity(count);
        for _ in 0..count {
            // Keep jitter inside [0.12, 0.88] for organic pillow spacing without sharp collapses.
            let jx = 0.12 + 0.76 * rng.next_f32();
            let jy = 0.12 + 0.76 * rng.next_f32();
            points.push([jx, jy]);
        }
        Self { period: p, points }
    }

    /// Evaluate smooth felt-blanket relief combining rounded pillow crests (`F1`)
    /// and soft interconnected valley channels (`F2 - F1`) in `[0.0, 1.0]`.
    #[inline(always)]
    fn sample_dimple(&self, u: f32, v: f32) -> f32 {
        let p = self.period as i32;
        let pu = self.period as usize;
        let pf = self.period as f32;
        let fx = wrap_unit(u) * pf;
        let fy = wrap_unit(v) * pf;

        let fl_x = fx.floor();
        let fl_y = fy.floor();
        let cx = (fl_x as i32).min(p - 1);
        let cy = (fl_y as i32).min(p - 1);
        let tx = fx - fl_x;
        let ty = fy - fl_y;

        let xs = [
            (if cx == 0 { p - 1 } else { cx - 1 }) as usize,
            cx as usize,
            (if cx + 1 >= p { 0 } else { cx + 1 }) as usize,
        ];
        let ys = [
            (if cy == 0 { p - 1 } else { cy - 1 }) as usize,
            cy as usize,
            (if cy + 1 >= p { 0 } else { cy + 1 }) as usize,
        ];

        let mut d1_sq = f32::INFINITY;
        let mut d2_sq = f32::INFINITY;

        for (iy, &ny) in ys.iter().enumerate() {
            let oy = iy as f32 - 1.0;
            let row = ny * pu;
            for (ix, &nx) in xs.iter().enumerate() {
                let ox = ix as f32 - 1.0;
                let pt = self.points[row + nx];
                let dx = (ox + pt[0]) - tx;
                let dy = (oy + pt[1]) - ty;
                let dist_sq = dx * dx + dy * dy;
                if dist_sq < d1_sq {
                    d2_sq = d1_sq;
                    d1_sq = dist_sq;
                } else if dist_sq < d2_sq {
                    d2_sq = dist_sq;
                }
            }
        }

        let d1 = d1_sq.sqrt();
        let d2 = d2_sq.sqrt();
        let p_raw = (1.0 - (d1 * 1.12).clamp(0.0, 1.0)).clamp(0.0, 1.0);
        let pillow = p_raw * p_raw * (3.0 - 2.0 * p_raw);
        let valley_wall = ((d2 - d1) * 1.45).clamp(0.0, 1.0);
        (0.56 * pillow + 0.44 * valley_wall).clamp(0.0, 1.0)
    }
}

/// Generate a seamlessly wrapped field of interlaced curved cotton cellulose micro-fibers.
fn generate_periodic_cotton_fibers(
    w: u32,
    h: u32,
    density_div: f32,
    len_min: f32,
    len_span: f32,
    amp_scale: f32,
    rng: &mut SplitMix64,
) -> Vec<f32> {
    let len = (w as usize) * (h as usize);
    let mut accum = vec![0.0f32; len];

    let scale = (w as f32 / 1024.0).max(0.25);
    let fiber_count = ((len as f32) / density_div).round().max(96.0) as usize;
    let wi = w as i32;
    let hi = h as i32;
    let wu = w as usize;
    let pow2_wrap = w.is_power_of_two() && h.is_power_of_two();
    let w_mask = wu - 1;
    let h_mask = (h as usize) - 1;

    for _ in 0..fiber_count {
        let cx = rng.next_f32() * w as f32;
        let cy = rng.next_f32() * h as f32;
        let theta = rng.next_f32() * TAU;
        let dir_x = theta.cos();
        let dir_y = theta.sin();
        let perp_x = -dir_y;
        let perp_y = dir_x;

        let fiber_len = (len_min + len_span * rng.next_f32()) * scale;
        let curl = (rng.next_f32() - 0.5) * 0.34 * fiber_len;
        let amp = (if rng.next_f32() < 0.72 {
            0.45 + 0.55 * rng.next_f32()
        } else {
            // Subtle recessed fiber impressions alongside raised strands.
            -(0.30 + 0.40 * rng.next_f32())
        }) * amp_scale;
        let steps = (fiber_len * 1.15).ceil().max(6.0) as usize;
        let inv_steps = 1.0 / (steps - 1) as f32;

        for s in 0..steps {
            let t = s as f32 * inv_steps; // [0, 1]
            let centered = t - 0.5;
            let arch = 1.0 - 4.0 * centered * centered; // 0 at tips, 1 at center
            let px = cx + dir_x * (centered * fiber_len) + perp_x * (curl * arch);
            let py = cy + dir_y * (centered * fiber_len) + perp_y * (curl * arch);

            // Smooth sinusoidal tip taper prevents hard dots at fiber endpoints.
            let tip_weight = (t * PI).sin() * amp;
            let fl_x = px.floor();
            let fl_y = py.floor();
            let ix = fl_x as i32;
            let iy = fl_y as i32;
            let fx = px - fl_x;
            let fy = py - fl_y;

            // Bilinear splat wrapped toroidally modulo (w, h).
            let (x0, x1, y0, y1) = if pow2_wrap {
                let x0 = (ix as usize) & w_mask;
                let y0 = (iy as usize) & h_mask;
                (x0, (x0 + 1) & w_mask, y0, (y0 + 1) & h_mask)
            } else {
                (
                    ix.rem_euclid(wi) as usize,
                    (ix + 1).rem_euclid(wi) as usize,
                    iy.rem_euclid(hi) as usize,
                    (iy + 1).rem_euclid(hi) as usize,
                )
            };

            let w00 = (1.0 - fx) * (1.0 - fy);
            let w10 = fx * (1.0 - fy);
            let w01 = (1.0 - fx) * fy;
            let w11 = fx * fy;

            let row0 = y0 * wu;
            let row1 = y1 * wu;
            accum[row0 + x0] += tip_weight * w00;
            accum[row0 + x1] += tip_weight * w10;
            accum[row1 + x0] += tip_weight * w01;
            accum[row1 + x1] += tip_weight * w11;
        }
    }

    // Smooth saturating normalization into [0, 1] centered around 0.5 (parallel for large maps).
    if len >= 65_536 {
        let threads = std::thread::available_parallelism()
            .map(|n| n.get())
            .unwrap_or(4)
            .min(10);
        let chunk_elems = len.div_ceil(threads);
        std::thread::scope(|scope| {
            for chunk in accum.chunks_mut(chunk_elems) {
                scope.spawn(move || {
                    for v in chunk {
                        *v = 0.5 + 0.5 * (*v * 0.42).tanh();
                    }
                });
            }
        });
    } else {
        for v in &mut accum {
            *v = 0.5 + 0.5 * (*v * 0.42).tanh();
        }
    }
    accum
}

/// Linear-time 4096-bin histogram percentile estimator.
fn robust_percentiles(values: &[f32], min_v: f32, max_v: f32, p_lo: f32, p_hi: f32) -> (f32, f32) {
    const BINS: usize = 4096;
    if values.is_empty() || (max_v - min_v).abs() < 1e-7 {
        return (min_v, max_v);
    }
    let inv_span = (BINS - 1) as f32 / (max_v - min_v);
    let mut hist = [0u32; BINS];
    if values.len() >= 131_072 {
        let threads = std::thread::available_parallelism()
            .map(|n| n.get())
            .unwrap_or(4)
            .min(8);
        let chunk_elems = values.len().div_ceil(threads);
        std::thread::scope(|scope| {
            let handles: Vec<_> = values
                .chunks(chunk_elems)
                .map(|chunk| {
                    scope.spawn(move || {
                        let mut local = [0u32; BINS];
                        for &v in chunk {
                            let bin =
                                ((v - min_v) * inv_span).clamp(0.0, (BINS - 1) as f32) as usize;
                            local[bin] += 1;
                        }
                        local
                    })
                })
                .collect();
            for hdl in handles {
                if let Ok(local) = hdl.join() {
                    for b in 0..BINS {
                        hist[b] += local[b];
                    }
                }
            }
        });
    } else {
        for &v in values {
            let bin = ((v - min_v) * inv_span).clamp(0.0, (BINS - 1) as f32) as usize;
            hist[bin] += 1;
        }
    }

    let n = values.len() as f32;
    let target_lo = (p_lo.clamp(0.0, 1.0) * n).ceil() as u32;
    let target_hi = (p_hi.clamp(0.0, 1.0) * n).ceil() as u32;

    let mut acc = 0u32;
    let mut lo_bin = 0usize;
    let mut hi_bin = BINS - 1;
    let mut found_lo = false;
    for (bin, &count) in hist.iter().enumerate() {
        acc += count;
        if !found_lo && acc >= target_lo {
            lo_bin = bin;
            found_lo = true;
        }
        if acc >= target_hi {
            hi_bin = bin;
            break;
        }
    }

    let bin_w = (max_v - min_v) / (BINS - 1) as f32;
    (min_v + lo_bin as f32 * bin_w, min_v + hi_bin as f32 * bin_w)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cold_press_support_is_deterministic_and_sensitive_to_full_64bit_seed() {
        let d1 = SupportDescriptor::cold_press_cotton(2048.0 / 260.0, 0x1234_5678_9ABC_DEF0);
        let d2 = SupportDescriptor::cold_press_cotton(2048.0 / 260.0, 0x1234_5678_9ABC_DEF0);
        let d3 = SupportDescriptor::cold_press_cotton(
            2048.0 / 260.0,
            0x1234_5678_9ABC_DEF0 ^ (1u64 << 42),
        );

        let s1 = ProceduralColdPressSupport::generate(128, d1);
        let s2 = ProceduralColdPressSupport::generate(128, d2);
        let s3 = ProceduralColdPressSupport::generate(128, d3);

        assert_eq!(s1.height_r16_unorm(), s2.height_r16_unorm());
        assert_eq!(s1.aux_rg8_unorm(), s2.aux_rg8_unorm());
        assert_ne!(
            s1.height_r16_unorm(),
            s3.height_r16_unorm(),
            "upper 32 bits of 64-bit seed must influence procedural paper"
        );
    }

    #[test]
    fn cold_press_support_1024_has_seamless_wrap_strong_dynamic_range_and_valley_absorbency() {
        let desc =
            SupportDescriptor::cold_press_cotton(2048.0 / 260.0, crate::PAPER_MACRO_SEED as u64);
        let paper = ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, desc);

        assert_eq!(paper.width(), 1024);
        assert_eq!(paper.height(), 1024);
        assert_eq!(paper.height_r16_unorm().len(), 1024 * 1024);
        assert_eq!(paper.aux_rg8_unorm().len(), 1024 * 1024);

        let w = paper.width();
        let h = paper.height();

        // 1. Dynamic range & variance across [0.04..0.96].
        let mut min_h = 1.0f32;
        let mut max_h = 0.0f32;
        let mut sum_h = 0.0f64;
        let mut sum_h2 = 0.0f64;
        let mut sum_a = 0.0f64;
        let mut sum_a2 = 0.0f64;
        let mut sum_ha = 0.0f64;
        let mut min_rough = 1.0f32;
        let mut max_rough = 0.0f32;

        let n = (w as usize) * (h as usize);
        for i in 0..n {
            let hv = paper.height_r16_unorm()[i] as f32 / 65535.0;
            let av = paper.aux_rg8_unorm()[i][0] as f32 / 255.0;
            let rv = paper.aux_rg8_unorm()[i][1] as f32 / 255.0;
            min_h = min_h.min(hv);
            max_h = max_h.max(hv);
            min_rough = min_rough.min(rv);
            max_rough = max_rough.max(rv);
            sum_h += hv as f64;
            sum_h2 += (hv as f64) * (hv as f64);
            sum_a += av as f64;
            sum_a2 += (av as f64) * (av as f64);
            sum_ha += (hv as f64) * (av as f64);
        }

        let mean_h = sum_h / n as f64;
        let var_h = (sum_h2 / n as f64) - mean_h * mean_h;
        let std_h = var_h.sqrt();

        assert!(min_h <= 0.04, "valleys should reach <= 0.04, got {min_h}");
        assert!(max_h >= 0.96, "crests should reach >= 0.96, got {max_h}");
        assert!(
            std_h > 0.12 && std_h < 0.30,
            "cold-press height std dev should show tactile tooth without binary clipping, got {std_h}"
        );
        assert!(
            max_rough - min_rough > 0.35,
            "micro-roughness should vary meaningfully across paper slopes/fibers"
        );

        // 2. Physically correlated valley absorbency: negative Pearson r between height & absorbency.
        let mean_a = sum_a / n as f64;
        let var_a = (sum_a2 / n as f64) - mean_a * mean_a;
        let cov_ha = (sum_ha / n as f64) - mean_h * mean_a;
        let pearson_r = cov_ha / (var_h.sqrt() * var_a.sqrt());
        assert!(
            pearson_r < -0.60,
            "valleys must be physically more absorbent than crests (expected r < -0.60, got {pearson_r:.3})"
        );

        // 3. Genuine seamless periodic continuity across wrap edges:
        // Compare mean absolute step across seam (x=w-1 -> x=0 and y=h-1 -> y=0) against interior steps!
        let mut horiz_seam = 0.0f64;
        let mut horiz_interior = 0.0f64;
        let mut aux_seam = 0.0f64;
        let mut aux_interior = 0.0f64;
        for y in 0..h {
            let s_edge_a = paper.sample(w - 1, y);
            let s_edge_b = paper.sample(0, y);
            let s_mid_a = paper.sample(w / 2 - 1, y);
            let s_mid_b = paper.sample(w / 2, y);
            horiz_seam += (s_edge_a.height - s_edge_b.height).abs() as f64;
            horiz_interior += (s_mid_a.height - s_mid_b.height).abs() as f64;
            aux_seam += (s_edge_a.absorbency - s_edge_b.absorbency).abs() as f64
                + (s_edge_a.micro_roughness - s_edge_b.micro_roughness).abs() as f64;
            aux_interior += (s_mid_a.absorbency - s_mid_b.absorbency).abs() as f64
                + (s_mid_a.micro_roughness - s_mid_b.micro_roughness).abs() as f64;
        }

        let mut vert_seam = 0.0f64;
        let mut vert_interior = 0.0f64;
        for x in 0..w {
            let s_edge_a = paper.sample(x, h - 1);
            let s_edge_b = paper.sample(x, 0);
            let s_mid_a = paper.sample(x, h / 2 - 1);
            let s_mid_b = paper.sample(x, h / 2);
            vert_seam += (s_edge_a.height - s_edge_b.height).abs() as f64;
            vert_interior += (s_mid_a.height - s_mid_b.height).abs() as f64;
        }

        let h_ratio = horiz_seam / horiz_interior.max(1e-6);
        let v_ratio = vert_seam / vert_interior.max(1e-6);
        let aux_ratio = aux_seam / aux_interior.max(1e-6);

        assert!(
            (0.75..=1.25).contains(&h_ratio),
            "horizontal wrap edge discontinuity detected (seam/interior ratio = {h_ratio:.3})"
        );
        assert!(
            (0.75..=1.25).contains(&v_ratio),
            "vertical wrap edge discontinuity detected (seam/interior ratio = {v_ratio:.3})"
        );
        assert!(
            (0.75..=1.25).contains(&aux_ratio),
            "aux absorbency/roughness wrap discontinuity detected (seam/interior ratio = {aux_ratio:.3})"
        );
    }

    #[test]
    fn cc0_support_map_validates_dimensions_and_samples_toroidally() {
        let desc = SupportDescriptor::cold_press_cotton(8.0, 1);
        assert!(Cc0SupportMap::from_raw_r16_and_aux(0, 0, vec![], vec![], desc.clone()).is_err());
        assert!(Cc0SupportMap::from_raw_r16_and_aux(
            2,
            2,
            vec![0; 3],
            vec![[0, 0]; 4],
            desc.clone()
        )
        .is_err());

        let map = Cc0SupportMap::from_raw_r16_and_aux(
            2,
            2,
            vec![0, 65535, 32768, 16384],
            vec![[255, 0], [0, 255], [128, 64], [64, 128]],
            desc,
        )
        .expect("valid 2x2 CC0 map");
        assert_eq!(map.sample(1, 0), map.sample(3, 2));
        assert!((map.sample(1, 0).height - 1.0).abs() < 1e-5);
    }

    #[test]
    fn all_four_cotton_supports_are_deterministic_seamless_and_measurably_distinct() {
        let seed = 0xCAFE_BABE_1357_2468u64;
        let px_per_mm = 2048.0 / 260.0;

        struct Stats {
            std_h: f64,
            mean_rough: f64,
            std_abs: f64,
            pearson_ha: f64,
            blue_refl: f32,
            red_refl: f32,
        }

        let measure = |paper: &ProceduralCottonSupport| -> Stats {
            let w = paper.width();
            let h = paper.height();
            let n = (w as usize) * (h as usize);
            let mut sum_h = 0.0f64;
            let mut sum_h2 = 0.0f64;
            let mut sum_a = 0.0f64;
            let mut sum_a2 = 0.0f64;
            let mut sum_ha = 0.0f64;
            let mut sum_r = 0.0f64;
            for i in 0..n {
                let hv = paper.height_r16_unorm()[i] as f64 / 65535.0;
                let av = paper.aux_rg8_unorm()[i][0] as f64 / 255.0;
                let rv = paper.aux_rg8_unorm()[i][1] as f64 / 255.0;
                sum_h += hv;
                sum_h2 += hv * hv;
                sum_a += av;
                sum_a2 += av * av;
                sum_ha += hv * av;
                sum_r += rv;
            }
            let nf = n as f64;
            let mean_h = sum_h / nf;
            let mean_a = sum_a / nf;
            let var_h = (sum_h2 / nf - mean_h * mean_h).max(1e-12);
            let var_a = (sum_a2 / nf - mean_a * mean_a).max(1e-12);
            let cov_ha = sum_ha / nf - mean_h * mean_a;

            // Verify toroidal seamlessness across horizontal & vertical wrap boundaries.
            let mut h_seam = 0.0f64;
            let mut h_mid = 0.0f64;
            let mut aux_seam = 0.0f64;
            let mut aux_mid = 0.0f64;
            for y in 0..h {
                let ea = paper.sample(w - 1, y);
                let eb = paper.sample(0, y);
                let ma = paper.sample(w / 2 - 1, y);
                let mb = paper.sample(w / 2, y);
                h_seam += (ea.height - eb.height).abs() as f64;
                h_mid += (ma.height - mb.height).abs() as f64;
                aux_seam += (ea.absorbency - eb.absorbency).abs() as f64
                    + (ea.micro_roughness - eb.micro_roughness).abs() as f64;
                aux_mid += (ma.absorbency - mb.absorbency).abs() as f64
                    + (ma.micro_roughness - mb.micro_roughness).abs() as f64;
            }
            let mut v_seam = 0.0f64;
            let mut v_mid = 0.0f64;
            for x in 0..w {
                let ea = paper.sample(x, h - 1);
                let eb = paper.sample(x, 0);
                let ma = paper.sample(x, h / 2 - 1);
                let mb = paper.sample(x, h / 2);
                v_seam += (ea.height - eb.height).abs() as f64;
                v_mid += (ma.height - mb.height).abs() as f64;
            }
            let hr = h_seam / h_mid.max(1e-6);
            let vr = v_seam / v_mid.max(1e-6);
            let ar = aux_seam / aux_mid.max(1e-6);
            let kind = paper.descriptor().kind;
            assert!(
                (0.75..=1.25).contains(&hr)
                    && (0.75..=1.25).contains(&vr)
                    && (0.75..=1.25).contains(&ar),
                "{kind:?} wrap seam discontinuity: h={hr:.3}, v={vr:.3}, aux={ar:.3}"
            );

            Stats {
                std_h: var_h.sqrt(),
                mean_rough: sum_r / nf,
                std_abs: var_a.sqrt(),
                pearson_ha: cov_ha / (var_h.sqrt() * var_a.sqrt()),
                blue_refl: paper.descriptor().paper_reflectance.bands[0],
                red_refl: paper.descriptor().paper_reflectance.bands[6],
            }
        };

        let gen = |kind: SupportKind, size: u32| {
            let desc = SupportDescriptor::for_kind(kind, px_per_mm, kind.default_warmth(), seed);
            ProceduralCottonSupport::generate(size, desc)
        };

        // Determinism on all 4 kinds (fast 128x128 repeatability check).
        for kind in SupportKind::ALL {
            let a = gen(kind, 128);
            let b = gen(kind, 128);
            assert_eq!(a.height_r16_unorm(), b.height_r16_unorm());
            assert_eq!(a.aux_rg8_unorm(), b.aux_rg8_unorm());
        }

        // Full canonical 1024x1024 physical differentiation across all 4 curated papers.
        let cold = gen(SupportKind::ColdPressCotton, SUPPORT_TEXTURE_SIZE);
        let rough = gen(SupportKind::RoughCotton, SUPPORT_TEXTURE_SIZE);
        let hot = gen(SupportKind::HotPressCotton, SUPPORT_TEXTURE_SIZE);
        let warm = gen(SupportKind::WarmCreamCotton, SUPPORT_TEXTURE_SIZE);

        let sc = measure(&cold);
        let sr = measure(&rough);
        let sh = measure(&hot);
        let sw = measure(&warm);

        // Distinct height relief variance ordering: Rough > ColdPress > WarmCream > HotPress.
        assert!(
            sr.std_h > sc.std_h + 0.03,
            "Rough ({:.3}) must have bolder height relief than ColdPress ({:.3})",
            sr.std_h,
            sc.std_h
        );
        assert!(
            sc.std_h > sw.std_h + 0.015,
            "ColdPress ({:.3}) must have deeper tooth than soft archival WarmCream ({:.3})",
            sc.std_h,
            sw.std_h
        );
        assert!(
            sw.std_h > sh.std_h + 0.02,
            "WarmCream ({:.3}) must have more tooth than silky HotPress ({:.3})",
            sw.std_h,
            sh.std_h
        );

        // Distinct micro-roughness ordering: Rough > ColdPress > WarmCream > HotPress.
        assert!(
            sr.mean_rough > sc.mean_rough + 0.05
                && sc.mean_rough > sw.mean_rough + 0.02
                && sw.mean_rough > sh.mean_rough + 0.08,
            "mean micro-roughness ordering failed: rough={:.3}, cold={:.3}, warm={:.3}, hot={:.3}",
            sr.mean_rough,
            sc.mean_rough,
            sw.mean_rough,
            sh.mean_rough
        );

        // Rough has deeper valley absorbency contrast than ColdPress and HotPress.
        assert!(
            sr.std_abs > sc.std_abs + 0.02 && sc.std_abs > sh.std_abs + 0.02,
            "absorbency contrast ordering failed: rough={:.3}, cold={:.3}, hot={:.3}",
            sr.std_abs,
            sc.std_abs,
            sh.std_abs
        );

        // All 4 papers have physically negative height-absorbency correlation (valleys absorb more).
        for (label, r) in [
            ("ColdPress", sc.pearson_ha),
            ("Rough", sr.pearson_ha),
            ("HotPress", sh.pearson_ha),
            ("WarmCream", sw.pearson_ha),
        ] {
            assert!(
                r < -0.50,
                "{label} valleys must be more absorbent than crests (got r={r:.3})"
            );
        }

        // WarmCream has noticeably warmer reflectance spectrum (lower short-wave blue reflectance).
        assert!(
            sw.blue_refl < sc.blue_refl - 0.05 && sw.blue_refl < sh.blue_refl - 0.06,
            "WarmCream blue reflectance ({:.3}) should be distinctly warmer than ColdPress ({:.3}) and HotPress ({:.3})",
            sw.blue_refl,
            sc.blue_refl,
            sh.blue_refl
        );
        assert!(sw.red_refl - sw.blue_refl > 0.10);

        // paper_reflectance_for_warmth modulates smoothly from cool bright white to warm cream.
        let r_cool = paper_reflectance_for_warmth(0.0);
        let r_mid = paper_reflectance_for_warmth(0.5);
        let r_warm = paper_reflectance_for_warmth(1.0);
        assert!(r_cool.bands[0] > r_mid.bands[0] && r_mid.bands[0] > r_warm.bands[0]);
    }
}
