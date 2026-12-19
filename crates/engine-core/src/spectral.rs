//! 8-band Kubelka-Munk optical core, Kubelka (1948) layer composition,
//! Saunderson (1942) boundary correction, CIE 1931 2° D65 -> Linear Display P3,
//! and perceptual OKLCh gamut mapping.

use bytemuck::{Pod, Zeroable};
use half::f16;
use serde::{Deserialize, Serialize};

/// Canonical spectral band count (ADR-0004).
pub const CANONICAL_BAND_COUNT: usize = 8;

/// Eight canonical wavelengths uniformly spanning 400–700 nm (centers in nm).
pub const BAND_WAVELENGTHS_NM: [f32; CANONICAL_BAND_COUNT] = [
    418.75, 456.25, 493.75, 531.25, 568.75, 606.25, 643.75, 681.25,
];

/// 8-band spectral vector (reflectance, transmittance, K, or S).
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq, Pod, Zeroable, Serialize, Deserialize)]
pub struct Spectral8 {
    pub bands: [f32; CANONICAL_BAND_COUNT],
}

impl Spectral8 {
    pub const ZERO: Self = Self {
        bands: [0.0; CANONICAL_BAND_COUNT],
    };
    pub const ONE: Self = Self {
        bands: [1.0; CANONICAL_BAND_COUNT],
    };

    pub const fn new(bands: [f32; CANONICAL_BAND_COUNT]) -> Self {
        Self { bands }
    }

    /// Mean value across all 8 canonical bands.
    pub fn mean(&self) -> f32 {
        let sum: f32 = self.bands.iter().copied().sum();
        sum / CANONICAL_BAND_COUNT as f32
    }

    /// Pack into 4 `u32`s of two IEEE-754 `f16` lanes each (matches WGSL `pack2x16float`).
    pub fn pack_f16x2(&self) -> [u32; 4] {
        let mut out = [0u32; 4];
        for (i, slot) in out.iter_mut().enumerate() {
            let lo = f16::from_f32(self.bands[2 * i]).to_bits() as u32;
            let hi = f16::from_f32(self.bands[2 * i + 1]).to_bits() as u32;
            *slot = lo | (hi << 16);
        }
        out
    }

    /// Unpack from 4 `u32`s of two `f16` lanes each.
    pub fn unpack_f16x2(packed: [u32; 4]) -> Self {
        let mut bands = [0.0f32; CANONICAL_BAND_COUNT];
        for (i, &word) in packed.iter().enumerate() {
            let lo = (word & 0xFFFF) as u16;
            let hi = (word >> 16) as u16;
            bands[2 * i] = f16::from_bits(lo).to_f32();
            bands[2 * i + 1] = f16::from_bits(hi).to_f32();
        }
        Self { bands }
    }
}

/// Kubelka (1948) optical reflectance and transmittance pair `(R(λ), T(λ))`.
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq, Pod, Zeroable, Serialize, Deserialize)]
pub struct SpectralPair {
    pub r: Spectral8,
    pub t: Spectral8,
}

impl SpectralPair {
    pub const CLEAR: Self = Self {
        r: Spectral8::ZERO,
        t: Spectral8::ONE,
    };

    /// Create an opaque substrate optical pair `(R, 0)` (e.g. bare paper support).
    pub const fn opaque(r: Spectral8) -> Self {
        Self {
            r,
            t: Spectral8::ZERO,
        }
    }
}

/// Linear Display P3 tristimulus color.
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq, Default, Pod, Zeroable, Serialize, Deserialize)]
pub struct ColorP3 {
    pub r: f32,
    pub g: f32,
    pub b: f32,
}

/// Perceptual OKLCh cylindrical coordinates (`l` in `[0, 1]`, `c >= 0`, `h` in radians).
#[derive(Copy, Clone, Debug, PartialEq, Default)]
pub struct Oklch {
    pub l: f32,
    pub c: f32,
    pub h: f32,
}

/// Combine wet pigment concentrations into composite Kubelka-Munk `(K_mix, S_mix)`
/// via Duncan's linear concentration-weighted law: `K = sum(c_j K_j)`, `S = sum(c_j S_j)`.
pub fn mix_kubelka_munk_ks(terms: &[(f32, &Spectral8, &Spectral8)]) -> (Spectral8, Spectral8) {
    let mut k = [0.0f32; CANONICAL_BAND_COUNT];
    let mut s = [0.0f32; CANONICAL_BAND_COUNT];
    for &(weight, k_i, s_i) in terms {
        if !weight.is_finite() || weight <= 0.0 {
            continue;
        }
        for band in 0..CANONICAL_BAND_COUNT {
            let kb = sanitize_non_negative(k_i.bands[band]);
            let sb = sanitize_non_negative(s_i.bands[band]);
            k[band] += weight * kb;
            s[band] += weight * sb;
        }
    }
    (Spectral8::new(k), Spectral8::new(s))
}

#[inline]
fn sanitize_non_negative(v: f32) -> f32 {
    if v.is_nan() || v <= 0.0 {
        0.0
    } else {
        v
    }
}

/// Exponentially stable 2-constant Kubelka-Munk layer `(R, T)` for thickness `d >= 0`.
///
/// Uses cancellation-free `f64` intermediates and `exp_m1` so every edge case—
/// zero thickness, pure Beer-Lambert (`S = 0`), pure scattering (`K = 0`),
/// extreme `K*d` or `S*d`, and non-finite inputs—yields finite, energy-conserving
/// `(R, T)` with `0 <= R <= 1`, `0 <= T <= 1`, and `R + T <= 1`.
pub fn kubelka_munk_layer(k: &Spectral8, s: &Spectral8, thickness: f32) -> SpectralPair {
    if thickness.is_nan() || thickness <= 1e-7 {
        return SpectralPair::CLEAR;
    }
    let d = thickness as f64;
    let mut r = [0.0f32; CANONICAL_BAND_COUNT];
    let mut t = [1.0f32; CANONICAL_BAND_COUNT];

    for i in 0..CANONICAL_BAND_COUNT {
        let ki = sanitize_non_negative(k.bands[i]) as f64;
        let si = sanitize_non_negative(s.bands[i]) as f64;

        // Handle infinite K/S/d explicitly so 0 * inf never produces NaN.
        if !ki.is_finite() {
            r[i] = 0.0;
            t[i] = 0.0;
            continue;
        }
        if !si.is_finite() {
            r[i] = 1.0;
            t[i] = 0.0;
            continue;
        }
        if !d.is_finite() {
            // d -> +infinity opaque limit: R_inf = 1 / (a + b), T = 0 (or T = 1 if K = S = 0).
            if si <= 1e-12 * ki.max(1.0) {
                r[i] = 0.0;
                t[i] = if ki > 0.0 { 0.0 } else { 1.0 };
            } else {
                let u = ki / si;
                let a = 1.0 + u;
                let b = (u * (u + 2.0)).sqrt();
                r[i] = (1.0 / (a + b)).clamp(0.0, 1.0) as f32;
                t[i] = 0.0;
            }
            continue;
        }

        if si <= 1e-12 * ki.max(1.0) {
            // Purely transparent Beer-Lambert limit (S -> 0): R = 0, T = exp(-K * d).
            r[i] = 0.0;
            t[i] = (-ki * d).exp().clamp(0.0, 1.0) as f32;
        } else {
            let u = ki / si;
            if u <= 1e-12 {
                // Pure scattering conservative limit (K -> 0): R = S*d/(1+S*d), T = 1/(1+S*d).
                let sd = si * d;
                let denom = 1.0 + sd;
                r[i] = (sd / denom).clamp(0.0, 1.0) as f32;
                t[i] = (1.0 / denom).clamp(0.0, 1.0) as f32;
            } else {
                // Cancellation-free hyperbolic form:
                //   b = sqrt((1+u)^2 - 1) = sqrt(u * (u + 2))
                //   1 - exp(-2*b*S*d) = -exp_m1(-2*b*S*d) in [0, 1]
                //   denom = a*(1 - e) + b*(1 + e) = a*one_minus_e + b*(2 - one_minus_e) > 0
                let a = 1.0 + u;
                let b = (u * (u + 2.0)).sqrt();
                let bsd = b * si * d;
                let (one_minus_e, exp_neg_bsd) = if bsd > 1e-4 {
                    let e1 = (-bsd).exp();
                    (1.0 - e1 * e1, e1)
                } else {
                    (-(-2.0 * bsd).exp_m1(), (-bsd).exp())
                };
                let denom = a * one_minus_e + b * (2.0 - one_minus_e);
                let r_val = if denom > 0.0 {
                    one_minus_e / denom
                } else {
                    0.0
                };
                let t_val = if denom > 0.0 {
                    (2.0 * b * exp_neg_bsd) / denom
                } else {
                    1.0
                };
                r[i] = r_val.clamp(0.0, 1.0) as f32;
                t[i] = t_val.clamp(0.0, 1.0) as f32;
            }
        }
    }

    SpectralPair {
        r: Spectral8::new(r),
        t: Spectral8::new(t),
    }
}

/// Kubelka (1948) stratified composition of `top` layered over `bottom`.
pub fn kubelka_compose_layers(bottom: &SpectralPair, top: &SpectralPair) -> SpectralPair {
    let mut r = [0.0f32; CANONICAL_BAND_COUNT];
    let mut t = [0.0f32; CANONICAL_BAND_COUNT];
    for i in 0..CANONICAL_BAND_COUNT {
        let r1 = sanitize_unit(bottom.r.bands[i]) as f64;
        let t1 = sanitize_unit(bottom.t.bands[i]) as f64;
        let r2 = sanitize_unit(top.r.bands[i]) as f64;
        let t2 = sanitize_unit(top.t.bands[i]) as f64;
        let denom = 1.0 - r1 * r2;
        if denom <= 1e-7 {
            r[i] = 1.0;
            t[i] = 0.0;
        } else {
            r[i] = (r2 + (t2 * t2 * r1) / denom).clamp(0.0, 1.0) as f32;
            t[i] = ((t1 * t2) / denom).clamp(0.0, 1.0) as f32;
        }
    }
    SpectralPair {
        r: Spectral8::new(r),
        t: Spectral8::new(t),
    }
}

#[inline]
fn sanitize_unit(v: f32) -> f32 {
    if v.is_nan() {
        0.0
    } else {
        v.clamp(0.0, 1.0)
    }
}

/// Continuous Saunderson internal reflection factor `k2(w)` producing a realistic
/// wet-to-dry drying shift (satin/deeper while wet, matte artistic watercolor when dry).
pub fn saunderson_k2_for_water(water: f32) -> f32 {
    let w = sanitize_unit(water);
    // Smoothstep wet transition from matte dry cotton (0.06) to wet film (0.28).
    let s = w * w * (3.0 - 2.0 * w);
    0.06 + 0.22 * s
}

/// Apply Saunderson (1942) boundary correction to internal Kubelka-Munk reflectance.
pub fn saunderson_apply(r_internal: &Spectral8, k1: f32, k2: f32) -> Spectral8 {
    let k1 = if k1.is_nan() { 0.0 } else { k1.clamp(0.0, 0.2) } as f64;
    let k2 = if k2.is_nan() {
        0.0
    } else {
        k2.clamp(0.0, 0.85)
    } as f64;
    let mut out = [0.0f32; CANONICAL_BAND_COUNT];
    for i in 0..CANONICAL_BAND_COUNT {
        let r = sanitize_unit(r_internal.bands[i]) as f64;
        let denom = (1.0 - k2 * r).max(1e-7);
        out[i] = (k1 + (1.0 - k1) * (1.0 - k2) * r / denom).clamp(0.0, 1.0) as f32;
    }
    Spectral8::new(out)
}

/// Exact inverse Saunderson (1942) boundary correction converting measured external
/// reflectance `r_ext` back into internal Kubelka-Munk reflectance `r_internal`.
///
/// Guards against non-finite inputs, values at or below the Fresnel floor `k1`,
/// and near-zero denominators so every output band is finite and clamped to `[0, 1]`.
pub fn saunderson_inverse(r_ext: &Spectral8, k1: f32, k2: f32) -> Spectral8 {
    let k1 = if k1.is_nan() { 0.0 } else { k1.clamp(0.0, 0.2) } as f64;
    let k2 = if k2.is_nan() {
        0.0
    } else {
        k2.clamp(0.0, 0.85)
    } as f64;
    let mut out = [0.0f32; CANONICAL_BAND_COUNT];
    for i in 0..CANONICAL_BAND_COUNT {
        let r = sanitize_unit(r_ext.bands[i]) as f64;
        let x = (r - k1).max(0.0);
        let denom = ((1.0 - k1) * (1.0 - k2) + k2 * x).max(1e-7);
        out[i] = (x / denom).clamp(0.0, 1.0) as f32;
    }
    Spectral8::new(out)
}

/// Preintegrated 3x8 matrix mapping 8 canonical spectral bands (400–700 nm, 37.5 nm each)
/// under ISO 11664-1 CIE 1931 2° standard observer & CIE D65 illuminant directly to
/// CIE XYZ (`Y_white = 1.0`, D65 chromaticity `x = 0.3127, y = 0.3290`).
#[allow(clippy::excessive_precision)]
pub const fn spectral_to_xyz_matrix() -> [[f32; CANONICAL_BAND_COUNT]; 3] {
    // Integrated from ISO 11664-1 CIE 1931 2° 5 nm CMFs * CIE 015:2004 D65 SPD across
    // the 8 uniform 37.5 nm bands spanning [400, 700] nm, normalized to exact Display P3 D65 white
    // (X = 0.95045593, Y = 1.00000000, Z = 1.08905775) to compensate the <0.3% out-of-band tail.
    [
        [
            0.04851735, 0.11631966, 0.01560474, 0.07265611, 0.25291948, 0.31046658, 0.11891851,
            0.01505349,
        ],
        [
            0.00195239, 0.02286261, 0.10775101, 0.31499629, 0.32499062, 0.17477124, 0.04718191,
            0.00549394,
        ],
        [
            0.23669264, 0.65149365, 0.18129278, 0.01826774, 0.00111971, 0.00018487, 0.00000637,
            0.00000000,
        ],
    ]
}

#[allow(clippy::excessive_precision)]
const fn compute_spectral_to_linear_p3_matrix() -> [[f32; CANONICAL_BAND_COUNT]; 3] {
    // Exact CIE XYZ (D65) -> Linear Display P3 matrix (SMPTE EG 432-1 / Apple Display P3).
    const XYZ_TO_P3: [[f64; 3]; 3] = [
        [2.493496911941425, -0.9313836179191239, -0.40271078445071684],
        [
            -0.8294889695615747,
            1.7626640603183463,
            0.023624685841943577,
        ],
        [
            0.03584583024378447,
            -0.07617238926804182,
            0.9568845240076872,
        ],
    ];
    let xyz = spectral_to_xyz_matrix();
    let mut out = [[0.0f32; CANONICAL_BAND_COUNT]; 3];
    let mut row = 0;
    while row < 3 {
        let mut col = 0;
        while col < CANONICAL_BAND_COUNT {
            let v = XYZ_TO_P3[row][0] * (xyz[0][col] as f64)
                + XYZ_TO_P3[row][1] * (xyz[1][col] as f64)
                + XYZ_TO_P3[row][2] * (xyz[2][col] as f64);
            out[row][col] = v as f32;
            col += 1;
        }
        row += 1;
    }
    out
}

const SPECTRAL_TO_LINEAR_P3: [[f32; CANONICAL_BAND_COUNT]; 3] =
    compute_spectral_to_linear_p3_matrix();

/// Preintegrated 3x8 matrix mapping 8 canonical spectral bands directly to Linear Display P3.
#[inline]
pub const fn spectral_to_linear_p3_matrix() -> [[f32; CANONICAL_BAND_COUNT]; 3] {
    SPECTRAL_TO_LINEAR_P3
}

/// Convert 8-band reflectance to Linear Display P3 with perceptual OKLCh gamut mapping.
pub fn spectral_to_linear_p3(r: &Spectral8) -> ColorP3 {
    let m = spectral_to_linear_p3_matrix();
    let mut rgb = [0.0f32; 3];
    for row in 0..3 {
        let mut acc = 0.0f32;
        for col in 0..CANONICAL_BAND_COUNT {
            let band = if r.bands[col].is_finite() {
                r.bands[col]
            } else {
                0.0
            };
            acc += m[row][col] * band;
        }
        rgb[row] = acc;
    }
    gamut_map_linear_p3_oklch(ColorP3 {
        r: rgb[0],
        g: rgb[1],
        b: rgb[2],
    })
}

/// Convert Linear Display P3 to Cartesian perceptual OKLab `[L, a, b]`.
#[inline]
#[allow(clippy::excessive_precision)]
pub fn linear_p3_to_oklab(c: ColorP3) -> [f32; 3] {
    let r = if c.r.is_finite() { c.r } else { 0.0 };
    let g = if c.g.is_finite() { c.g } else { 0.0 };
    let b = if c.b.is_finite() { c.b } else { 0.0 };

    // Exact D65-preserving Linear Display P3 -> OKLab LMS matrix (rows sum to 1.0).
    let l = 0.4813798551 * r + 0.4621183723 * g + 0.0565017725 * b;
    let m = 0.2288319424 * r + 0.6532168190 * g + 0.1179512386 * b;
    let s = 0.0839457536 * r + 0.2241652693 * g + 0.6918889771 * b;

    // Signed cube root preserves bijectivity for out-of-gamut colors with negative channels.
    let l_ = l.cbrt();
    let m_ = m.cbrt();
    let s_ = s.cbrt();

    let okl = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_;
    let oka = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_;
    let okb = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_;
    [okl, oka, okb]
}

/// Convert Cartesian perceptual OKLab `(L, a, b)` back to Linear Display P3.
#[inline]
#[allow(clippy::excessive_precision)]
pub fn oklab_to_linear_p3(l_in: f32, oka: f32, okb: f32) -> ColorP3 {
    let l_in = if l_in.is_finite() { l_in } else { 0.0 };
    let oka = if oka.is_finite() { oka } else { 0.0 };
    let okb = if okb.is_finite() { okb } else { 0.0 };
    let l_ = l_in + 0.3963377922 * oka + 0.2158037581 * okb;
    let m_ = l_in - 0.1055613423 * oka - 0.0638541748 * okb;
    let s_ = l_in - 0.0894841821 * oka - 1.2914855379 * okb;

    let l = l_ * l_ * l_;
    let m = m_ * m_ * m_;
    let s = s_ * s_ * s_;

    // Exact inverse of D65-preserving Linear Display P3 -> LMS above.
    ColorP3 {
        r: 3.1277689573 * l - 2.2571357663 * m + 0.1293668090 * s,
        g: -1.0910090160 * l + 2.4133317135 * m - 0.3223226975 * s,
        b: -0.0260108092 * l - 0.5080413222 * m + 1.5340521314 * s,
    }
}

/// Convert Linear Display P3 to perceptual OKLCh (Björn Ottosson OKLab via Display P3 -> LMS).
#[inline]
pub fn linear_p3_to_oklch(c: ColorP3) -> Oklch {
    let [okl, oka, okb] = linear_p3_to_oklab(c);
    Oklch {
        l: okl,
        c: oka.hypot(okb),
        h: okb.atan2(oka),
    }
}

/// Convert perceptual OKLCh back to Linear Display P3.
#[inline]
pub fn oklch_to_linear_p3(c: Oklch) -> ColorP3 {
    let l_in = if c.l.is_finite() { c.l } else { 0.0 };
    let c_in = if c.c.is_finite() { c.c.max(0.0) } else { 0.0 };
    let h_in = if c.h.is_finite() { c.h } else { 0.0 };

    let oka = c_in * h_in.cos();
    let okb = c_in * h_in.sin();
    oklab_to_linear_p3(l_in, oka, okb)
}

#[inline]
fn in_unit_p3_gamut(c: ColorP3) -> bool {
    c.r >= 0.0 && c.g >= 0.0 && c.b >= 0.0 && c.r <= 1.0 && c.g <= 1.0 && c.b <= 1.0
}

/// Perceptual chroma-preserving gamut mapping into Linear Display P3 `[0, 1]^3`,
/// preserving OKLCh lightness and hue while reducing chroma strictly to the P3 boundary.
#[allow(clippy::excessive_precision)]
pub fn gamut_map_linear_p3_oklch(c: ColorP3) -> ColorP3 {
    if !c.r.is_finite() || !c.g.is_finite() || !c.b.is_finite() {
        return ColorP3::default();
    }
    if in_unit_p3_gamut(c) {
        return c;
    }

    // Convert unclamped linear P3 directly to Cartesian OKLab and bisect chroma scale `alpha in [0, 1]`,
    // preserving exact OKLCh lightness L and hue h with zero hypot/atan2/sin/cos transcendentals.
    let [okl, oka, okb] = linear_p3_to_oklab(c);
    if !okl.is_finite() || okl <= 0.0 {
        return ColorP3::default();
    }
    if okl >= 1.0 {
        return ColorP3 {
            r: 1.0,
            g: 1.0,
            b: 1.0,
        };
    }

    let dl = 0.3963377922 * oka + 0.2158037581 * okb;
    let dm = -0.1055613423 * oka - 0.0638541748 * okb;
    let ds = -0.0894841821 * oka - 1.2914855379 * okb;

    let mut lo = 0.0f32;
    let mut hi = 1.0f32;
    for _ in 0..16 {
        let mid = 0.5 * (lo + hi);
        let l_ = okl + mid * dl;
        let m_ = okl + mid * dm;
        let s_ = okl + mid * ds;
        let l = l_ * l_ * l_;
        let m = m_ * m_ * m_;
        let s = s_ * s_ * s_;
        let probe = ColorP3 {
            r: 3.1277689573 * l - 2.2571357663 * m + 0.1293668090 * s,
            g: -1.0910090160 * l + 2.4133317135 * m - 0.3223226975 * s,
            b: -0.0260108092 * l - 0.5080413222 * m + 1.5340521314 * s,
        };
        if in_unit_p3_gamut(probe) {
            lo = mid;
        } else {
            hi = mid;
        }
    }

    let l_ = okl + lo * dl;
    let m_ = okl + lo * dm;
    let s_ = okl + lo * ds;
    let l = l_ * l_ * l_;
    let m = m_ * m_ * m_;
    let s = s_ * s_ * s_;
    ColorP3 {
        r: (3.1277689573 * l - 2.2571357663 * m + 0.1293668090 * s).clamp(0.0, 1.0),
        g: (-1.0910090160 * l + 2.4133317135 * m - 0.3223226975 * s).clamp(0.0, 1.0),
        b: (-0.0260108092 * l - 0.5080413222 * m + 1.5340521314 * s).clamp(0.0, 1.0),
    }
}

/// Apply sRGB/Display-P3 OETF transfer curve to linear Display P3.
pub fn linear_p3_encode_transfer(c: ColorP3) -> [f32; 3] {
    fn enc(v: f32) -> f32 {
        let x = sanitize_unit(v);
        if x <= 0.0031308 {
            12.92 * x
        } else {
            1.055 * x.powf(1.0 / 2.4) - 0.055
        }
    }
    [enc(c.r), enc(c.g), enc(c.b)]
}

/// Encode Linear Display P3 to 8-bit Display P3 / sRGB-transfer bytes.
pub fn linear_p3_to_srgb_u8(c: ColorP3) -> [u8; 3] {
    let e = linear_p3_encode_transfer(c);
    [
        (e[0] * 255.0 + 0.5) as u8,
        (e[1] * 255.0 + 0.5) as u8,
        (e[2] * 255.0 + 0.5) as u8,
    ]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn d65_white_maps_to_unit_linear_display_p3() {
        let p3_mat = spectral_to_linear_p3_matrix();
        let mut raw = [0.0f32; 3];
        for row in 0..3 {
            raw[row] = p3_mat[row].iter().sum();
        }
        for (ch, &v) in raw.iter().enumerate() {
            assert!(
                (v - 1.0).abs() < 1e-5,
                "D65 white channel {ch} mapped to {v}, expected 1.0 within 1e-5"
            );
        }

        let mapped = spectral_to_linear_p3(&Spectral8::ONE);
        assert!((mapped.r - 1.0).abs() < 1e-5);
        assert!((mapped.g - 1.0).abs() < 1e-5);
        assert!((mapped.b - 1.0).abs() < 1e-5);
    }

    #[test]
    fn oklch_roundtrip_across_display_p3_gamut() {
        let samples = [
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
                r: 1.0,
                g: 0.0,
                b: 0.0,
            },
            ColorP3 {
                r: 0.0,
                g: 1.0,
                b: 0.0,
            },
            ColorP3 {
                r: 0.0,
                g: 0.0,
                b: 1.0,
            },
            ColorP3 {
                r: 0.14,
                g: 0.37,
                b: 0.81,
            },
            ColorP3 {
                r: 0.88,
                g: 0.62,
                b: 0.09,
            },
            ColorP3 {
                r: 0.25,
                g: 0.18,
                b: 0.12,
            },
            ColorP3 {
                r: 0.5,
                g: 0.5,
                b: 0.5,
            },
        ];

        for c in samples {
            let lch = linear_p3_to_oklch(c);
            let rt = oklch_to_linear_p3(lch);
            assert!(
                (rt.r - c.r).abs() < 1e-5 && (rt.g - c.g).abs() < 1e-5 && (rt.b - c.b).abs() < 1e-5,
                "OKLCh roundtrip mismatch for {c:?}: got {rt:?} via {lch:?}"
            );
        }

        // White must map to L=1, C=0 cleanly.
        let white_lch = linear_p3_to_oklch(ColorP3 {
            r: 1.0,
            g: 1.0,
            b: 1.0,
        });
        assert!((white_lch.l - 1.0).abs() < 1e-5);
        assert!(white_lch.c < 1e-5);
    }

    #[test]
    fn gamut_mapping_preserves_lightness_and_hue() {
        let out_of_gamut = ColorP3 {
            r: -0.18,
            g: 0.45,
            b: 1.25,
        };
        let orig_lch = linear_p3_to_oklch(out_of_gamut);
        let mapped = gamut_map_linear_p3_oklch(out_of_gamut);
        assert!(in_unit_p3_gamut(mapped));
        let mapped_lch = linear_p3_to_oklch(mapped);
        assert!(
            (mapped_lch.l - orig_lch.l).abs() < 1e-3,
            "lightness shifted: orig={}, mapped={}",
            orig_lch.l,
            mapped_lch.l
        );
        let mut dh = (mapped_lch.h - orig_lch.h).abs();
        if dh > core::f32::consts::PI {
            dh = core::f32::consts::TAU - dh;
        }
        assert!(dh < 1e-3, "hue shifted by {dh} rad");
        assert!(mapped_lch.c > 0.0 && mapped_lch.c <= orig_lch.c);

        // Non-finite inputs never produce NaN/Inf.
        let nan_mapped = gamut_map_linear_p3_oklch(ColorP3 {
            r: f32::NAN,
            g: f32::INFINITY,
            b: -f32::INFINITY,
        });
        assert!(in_unit_p3_gamut(nan_mapped));
    }

    #[test]
    fn pack_unpack_f16x2_roundtrips_cleanly() {
        let spec = Spectral8::new([0.0, 0.001, 0.125, 0.3333, 0.5, 0.789, 0.995, 1.0]);
        let packed = spec.pack_f16x2();
        let unpacked = Spectral8::unpack_f16x2(packed);
        for i in 0..CANONICAL_BAND_COUNT {
            assert!(
                (spec.bands[i] - unpacked.bands[i]).abs() < 1e-3,
                "band {i}: {} vs {}",
                spec.bands[i],
                unpacked.bands[i]
            );
        }

        // Also test larger K/S values up to typical pigment bounds.
        let k_spec = Spectral8::new([0.05, 0.42, 1.25, 2.75, 4.5, 12.0, 48.5, 250.0]);
        let k_rt = Spectral8::unpack_f16x2(k_spec.pack_f16x2());
        for i in 0..CANONICAL_BAND_COUNT {
            let rel_tol = (k_spec.bands[i] * 2e-3).max(1e-3);
            assert!(
                (k_spec.bands[i] - k_rt.bands[i]).abs() <= rel_tol,
                "band {i}: {} vs {}",
                k_spec.bands[i],
                k_rt.bands[i]
            );
        }
    }

    #[test]
    fn kubelka_munk_edge_cases_and_semigroup_additivity() {
        let k = Spectral8::new([0.2, 0.5, 1.2, 2.5, 0.8, 0.1, 0.0, 4.0]);
        let s = Spectral8::new([0.1, 0.3, 0.0, 0.5, 0.2, 0.4, 0.6, 0.05]);

        // Zero and negative thickness -> CLEAR.
        assert_eq!(kubelka_munk_layer(&k, &s, 0.0), SpectralPair::CLEAR);
        assert_eq!(kubelka_munk_layer(&k, &s, -2.0), SpectralPair::CLEAR);
        assert_eq!(kubelka_munk_layer(&k, &s, f32::NAN), SpectralPair::CLEAR);

        // Beer-Lambert limit (S = 0, band 2) & pure scatterer limit (K = 0, band 6).
        let d = 1.5;
        let lay = kubelka_munk_layer(&k, &s, d);
        assert_eq!(lay.r.bands[2], 0.0);
        assert!((lay.t.bands[2] - (-1.2f32 * d).exp()).abs() < 1e-5);
        let sd = 0.6 * d;
        assert!((lay.r.bands[6] - sd / (1.0 + sd)).abs() < 1e-5);
        assert!((lay.t.bands[6] - 1.0 / (1.0 + sd)).abs() < 1e-5);
        assert!((lay.r.bands[6] + lay.t.bands[6] - 1.0).abs() < 1e-5);

        // Huge K*d / infinite thickness never produces NaN/Inf.
        for huge_d in [1e4, 1e8, f32::INFINITY] {
            let thick = kubelka_munk_layer(&k, &s, huge_d);
            for i in 0..CANONICAL_BAND_COUNT {
                assert!(thick.r.bands[i].is_finite() && (0.0..=1.0).contains(&thick.r.bands[i]));
                assert!(thick.t.bands[i].is_finite() && (0.0..=1.0).contains(&thick.t.bands[i]));
                assert!(thick.r.bands[i] + thick.t.bands[i] <= 1.0 + 1e-5);
            }
        }

        // Exact Kubelka (1948) semigroup additivity: compose(layer(d1), layer(d2)) == layer(d1 + d2).
        let l1 = kubelka_munk_layer(&k, &s, 0.45);
        let l2 = kubelka_munk_layer(&k, &s, 0.85);
        let composed = kubelka_compose_layers(&l1, &l2);
        let direct = kubelka_munk_layer(&k, &s, 1.30);
        for i in 0..CANONICAL_BAND_COUNT {
            assert!(
                (composed.r.bands[i] - direct.r.bands[i]).abs() < 1e-5,
                "R additivity mismatch on band {i}: {} vs {}",
                composed.r.bands[i],
                direct.r.bands[i]
            );
            assert!(
                (composed.t.bands[i] - direct.t.bands[i]).abs() < 1e-5,
                "T additivity mismatch on band {i}: {} vs {}",
                composed.t.bands[i],
                direct.t.bands[i]
            );
        }

        // Identity with CLEAR layer.
        assert_eq!(kubelka_compose_layers(&l1, &SpectralPair::CLEAR), l1);
        assert_eq!(kubelka_compose_layers(&SpectralPair::CLEAR, &l1), l1);
    }

    #[test]
    fn saunderson_drying_shift_is_continuous_and_monotonic() {
        let mut prev_k2 = saunderson_k2_for_water(0.0);
        assert!((prev_k2 - 0.06).abs() < 1e-6);
        for step in 1..=20 {
            let w = step as f32 / 20.0;
            let k2 = saunderson_k2_for_water(w);
            assert!(k2 > prev_k2, "k2 must increase monotonically with water");
            prev_k2 = k2;
        }
        assert!((prev_k2 - 0.28).abs() < 1e-6);

        let mid_refl = Spectral8::new([0.4; CANONICAL_BAND_COUNT]);
        let r_wet = saunderson_apply(&mid_refl, 0.03, saunderson_k2_for_water(1.0));
        let r_dry = saunderson_apply(&mid_refl, 0.03, saunderson_k2_for_water(0.0));
        for i in 0..CANONICAL_BAND_COUNT {
            assert!(
                r_dry.bands[i] > r_wet.bands[i],
                "dry reflectance must be subtly lighter than wet film"
            );
        }
    }

    #[test]
    fn saunderson_apply_and_inverse_roundtrip_and_edge_guards() {
        let samples = Spectral8::new([0.0, 0.0017, 0.02, 0.15, 0.45, 0.78, 0.958, 1.0]);
        for &(k1, k2) in &[
            (0.0, 0.0),
            (0.03, saunderson_k2_for_water(0.0)),
            (0.03, saunderson_k2_for_water(0.5)),
            (0.03, saunderson_k2_for_water(1.0)),
            (0.12, 0.60),
            (0.20, 0.85),
        ] {
            let ext = saunderson_apply(&samples, k1, k2);
            let recovered = saunderson_inverse(&ext, k1, k2);
            for i in 0..CANONICAL_BAND_COUNT {
                assert!(
                    (recovered.bands[i] - samples.bands[i]).abs() < 1e-5,
                    "roundtrip mismatch band {i} (k1={k1}, k2={k2}): {} -> {} -> {}",
                    samples.bands[i],
                    ext.bands[i],
                    recovered.bands[i]
                );
            }
            let re_ext = saunderson_apply(&recovered, k1, k2);
            for i in 0..CANONICAL_BAND_COUNT {
                assert!(
                    (re_ext.bands[i] - ext.bands[i]).abs() < 1e-5,
                    "reverse roundtrip mismatch band {i} (k1={k1}, k2={k2})"
                );
            }
        }

        // Values below the Fresnel floor k1 clamp cleanly to 0.0 internal reflectance.
        let sub_floor = Spectral8::new([0.0, 0.01, 0.029, 0.03, 0.0301, 0.5, 0.95, 1.0]);
        let inv = saunderson_inverse(&sub_floor, 0.03, 0.06);
        assert_eq!(inv.bands[0], 0.0);
        assert_eq!(inv.bands[1], 0.0);
        assert_eq!(inv.bands[2], 0.0);
        assert_eq!(inv.bands[3], 0.0);
        assert!(inv.bands[4] > 0.0);
        assert!((inv.bands[7] - 1.0).abs() < 1e-6);

        // Non-finite and out-of-range inputs stay finite inside [0, 1].
        let weird = Spectral8::new([
            f32::NAN,
            f32::INFINITY,
            f32::NEG_INFINITY,
            -2.0,
            2.0,
            0.0,
            0.5,
            1.0,
        ]);
        for &(k1, k2) in &[
            (f32::NAN, f32::NAN),
            (f32::INFINITY, f32::INFINITY),
            (f32::NEG_INFINITY, -1.0),
            (0.99, 0.999999),
        ] {
            let out = saunderson_inverse(&weird, k1, k2);
            for (i, &v) in out.bands.iter().enumerate() {
                assert!(
                    v.is_finite() && (0.0..=1.0).contains(&v),
                    "saunderson_inverse band {i} invalid ({v}) for k1={k1}, k2={k2}"
                );
            }
        }
    }
}
