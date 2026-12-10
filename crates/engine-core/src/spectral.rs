//! 8-band Kubelka-Munk optical core, Kubelka (1948) layer composition,
//! Saunderson boundary correction, CIE 1931 2° D65 -> Linear Display P3,
//! and perceptual OKLCh gamut mapping.

use bytemuck::{Pod, Zeroable};
use half::f16;

/// Canonical spectral band count (ADR-0004).
pub const CANONICAL_BAND_COUNT: usize = 8;

/// Eight canonical wavelengths uniformly spanning 400–700 nm (centers in nm).
pub const BAND_WAVELENGTHS_NM: [f32; CANONICAL_BAND_COUNT] = [
    418.75, 456.25, 493.75, 531.25, 568.75, 606.25, 643.75, 681.25,
];

/// 8-band spectral vector (reflectance, transmittance, K, or S).
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq, Pod, Zeroable)]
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

    /// Pack into 4 `u32`s of two IEEE-754 `f16` lanes each (matches WGSL `pack2x16float`).
    pub fn pack_f16x2(&self) -> [u32; 4] {
        let mut out = [0u32; 4];
        for i in 0..4 {
            let lo = f16::from_f32(self.bands[2 * i]).to_bits() as u32;
            let hi = f16::from_f32(self.bands[2 * i + 1]).to_bits() as u32;
            out[i] = lo | (hi << 16);
        }
        out
    }

    /// Unpack from 4 `u32`s of two `f16` lanes each.
    pub fn unpack_f16x2(packed: [u32; 4]) -> Self {
        let mut bands = [0.0f32; CANONICAL_BAND_COUNT];
        for i in 0..4 {
            let lo = (packed[i] & 0xFFFF) as u16;
            let hi = (packed[i] >> 16) as u16;
            bands[2 * i] = f16::from_bits(lo).to_f32();
            bands[2 * i + 1] = f16::from_bits(hi).to_f32();
        }
        Self { bands }
    }
}

/// Kubelka (1948) optical reflectance and transmittance pair `(R(λ), T(λ))`.
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq, Pod, Zeroable)]
pub struct SpectralPair {
    pub r: Spectral8,
    pub t: Spectral8,
}

impl SpectralPair {
    pub const CLEAR: Self = Self {
        r: Spectral8::ZERO,
        t: Spectral8::ONE,
    };
}

/// Linear Display P3 tristimulus color.
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq, Default, Pod, Zeroable)]
pub struct ColorP3 {
    pub r: f32,
    pub g: f32,
    pub b: f32,
}

/// Perceptual OKLCh cylindrical coordinates.
#[derive(Copy, Clone, Debug, PartialEq, Default)]
pub struct Oklch {
    pub l: f32,
    pub c: f32,
    pub h: f32,
}

/// Exponentially stable 2-constant Kubelka-Munk layer `(R, T)` for thickness `d >= 0`.
pub fn kubelka_munk_layer(k: &Spectral8, s: &Spectral8, thickness: f32) -> SpectralPair {
    let d = thickness.max(0.0);
    if d <= 1e-7 {
        return SpectralPair::CLEAR;
    }
    let mut r = [0.0f32; CANONICAL_BAND_COUNT];
    let mut t = [1.0f32; CANONICAL_BAND_COUNT];
    for i in 0..CANONICAL_BAND_COUNT {
        let ki = k.bands[i].max(0.0);
        let si = s.bands[i].max(0.0);
        if si < 1e-5 {
            // Purely transparent Beer-Lambert limit (S -> 0): T = exp(-K*d), R = 0.
            r[i] = 0.0;
            t[i] = (-ki * d).exp().clamp(0.0, 1.0);
        } else {
            let a = 1.0 + ki / si;
            let b = (a * a - 1.0).max(0.0).sqrt();
            let bsd = b * si * d;
            if b < 1e-5 {
                let sd = si * d;
                let denom = 1.0 + sd;
                r[i] = (sd / denom).clamp(0.0, 1.0);
                t[i] = (1.0 / denom).clamp(0.0, 1.0);
            } else {
                // Exponentially stable form avoiding sinh/cosh overflow at large b*S*d.
                let e = (-2.0 * bsd).exp();
                let one_minus_e = 1.0 - e;
                let denom = (a + b) - (a - b) * e;
                let r_val = one_minus_e / denom.max(1e-7);
                let t_val = (2.0 * b * (-bsd).exp()) / denom.max(1e-7);
                r[i] = r_val.clamp(0.0, 1.0);
                t[i] = t_val.clamp(0.0, 1.0);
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
        let r1 = bottom.r.bands[i].clamp(0.0, 0.9999);
        let t1 = bottom.t.bands[i].clamp(0.0, 1.0);
        let r2 = top.r.bands[i].clamp(0.0, 0.9999);
        let t2 = top.t.bands[i].clamp(0.0, 1.0);
        let denom = (1.0 - r1 * r2).max(1e-5);
        r[i] = (r2 + (t2 * t2 * r1) / denom).clamp(0.0, 1.0);
        t[i] = ((t1 * t2) / denom).clamp(0.0, 1.0);
    }
    SpectralPair {
        r: Spectral8::new(r),
        t: Spectral8::new(t),
    }
}

/// Continuous Saunderson internal reflection factor `k2(w)` producing a realistic
/// wet-to-dry drying shift (satin/deeper while wet, matte artistic watercolor when dry).
pub fn saunderson_k2_for_water(water: f32) -> f32 {
    let w = water.clamp(0.0, 1.0);
    // Smoothstep wet transition from matte dry cotton (0.06) to wet film (0.28).
    let s = w * w * (3.0 - 2.0 * w);
    0.06 + 0.22 * s
}

/// Apply Saunderson (1942) boundary correction to internal Kubelka-Munk reflectance.
pub fn saunderson_apply(r_internal: &Spectral8, k1: f32, k2: f32) -> Spectral8 {
    let k1 = k1.clamp(0.0, 0.2);
    let k2 = k2.clamp(0.0, 0.85);
    let mut out = [0.0f32; CANONICAL_BAND_COUNT];
    for i in 0..CANONICAL_BAND_COUNT {
        let r = r_internal.bands[i].clamp(0.0, 1.0);
        let denom = (1.0 - k2 * r).max(1e-5);
        out[i] = (k1 + (1.0 - k1) * (1.0 - k2) * r / denom).clamp(0.0, 1.0);
    }
    Spectral8::new(out)
}

/// Preintegrated 3x8 matrix mapping 8 canonical spectral bands (400–700 nm)
/// under CIE 1931 2° standard observer & D65 illuminant directly to CIE XYZ (Y_white = 1.0).
pub fn spectral_to_xyz_matrix() -> [[f32; CANONICAL_BAND_COUNT]; 3] {
    // Normalized CIE 1931 2° * D65 band integrals (rows sum to D65 white: X=0.95047, Y=1.0, Z=1.08883).
    [
        [
            0.0885, 0.2361, 0.0258, 0.0752, 0.2712, 0.2145, 0.0365, 0.00267,
        ],
        [
            0.0026, 0.0352, 0.1489, 0.3698, 0.3105, 0.1162, 0.0158, 0.00100,
        ],
        [0.4220, 0.5792, 0.0785, 0.0086, 0.0005, 0.00003, 0.0, 0.0],
    ]
}

/// Preintegrated 3x8 matrix mapping 8 canonical spectral bands directly to Linear Display P3.
pub fn spectral_to_linear_p3_matrix() -> [[f32; CANONICAL_BAND_COUNT]; 3] {
    // CIE XYZ (D65) -> Linear Display P3 matrix (SMPTE EG 432-1 / Apple Display P3).
    #[allow(clippy::excessive_precision)]
    const XYZ_TO_P3: [[f32; 3]; 3] = [
        [2.4934969, -0.9313836, -0.4027108],
        [-0.8294890, 1.7626641, 0.0236247],
        [0.0358458, -0.0761724, 0.9568845],
    ];
    let xyz = spectral_to_xyz_matrix();
    let mut out = [[0.0f32; CANONICAL_BAND_COUNT]; 3];
    for row in 0..3 {
        for col in 0..CANONICAL_BAND_COUNT {
            out[row][col] = XYZ_TO_P3[row][0] * xyz[0][col]
                + XYZ_TO_P3[row][1] * xyz[1][col]
                + XYZ_TO_P3[row][2] * xyz[2][col];
        }
    }
    out
}

/// Convert 8-band reflectance to Linear Display P3 with perceptual OKLCh gamut mapping.
pub fn spectral_to_linear_p3(r: &Spectral8) -> ColorP3 {
    let m = spectral_to_linear_p3_matrix();
    let mut rgb = [0.0f32; 3];
    for row in 0..3 {
        let mut acc = 0.0f32;
        for col in 0..CANONICAL_BAND_COUNT {
            acc += m[row][col] * r.bands[col];
        }
        rgb[row] = acc;
    }
    gamut_map_linear_p3_oklch(ColorP3 {
        r: rgb[0],
        g: rgb[1],
        b: rgb[2],
    })
}

/// Convert Linear Display P3 to perceptual OKLCh.
#[allow(clippy::excessive_precision)]
pub fn linear_p3_to_oklch(c: ColorP3) -> Oklch {
    // Linear Display P3 -> LMS (Björn Ottosson's OKLab via P3->XYZ->LMS).
    let l = 0.4813951 * c.r + 0.4621210 * c.g + 0.0564839 * c.b;
    let m = 0.2288321 * c.r + 0.6532200 * c.g + 0.1179479 * c.b;
    let s = 0.0840200 * c.r + 0.3122770 * c.g + 0.6037030 * c.b;

    let l_ = l.max(0.0).cbrt();
    let m_ = m.max(0.0).cbrt();
    let s_ = s.max(0.0).cbrt();

    let okl = 0.21045426 * l_ + 0.7936178 * m_ - 0.004072047 * s_;
    let oka = 1.9779985 * l_ - 2.4285922 * m_ + 0.4505937 * s_;
    let okb = 0.025904037 * l_ + 0.78277177 * m_ - 0.80867577 * s_;

    Oklch {
        l: okl,
        c: (oka * oka + okb * okb).sqrt(),
        h: okb.atan2(oka),
    }
}

/// Convert perceptual OKLCh back to Linear Display P3.
#[allow(clippy::excessive_precision)]
pub fn oklch_to_linear_p3(c: Oklch) -> ColorP3 {
    let oka = c.c * c.h.cos();
    let okb = c.c * c.h.sin();

    let l_ = c.l + 0.39633778 * oka + 0.21580376 * okb;
    let m_ = c.l - 0.10556135 * oka - 0.06385417 * okb;
    let s_ = c.l - 0.08948418 * oka - 1.2914855 * okb;

    let l = l_ * l_ * l_;
    let m = m_ * m_ * m_;
    let s = s_ * s_ * s_;

    // LMS -> Linear Display P3 (inverse of P3->LMS above).
    ColorP3 {
        r: 3.127769 * l - 2.257113 * m + 0.129344 * s,
        g: -1.091005 * l + 2.413328 * m - 0.322323 * s,
        b: -0.026014 * l - 0.508046 * m + 1.534060 * s,
    }
}

/// Soft perceptual gamut mapping into Linear Display P3 `[0, 1]^3` preserving hue & lightness.
pub fn gamut_map_linear_p3_oklch(c: ColorP3) -> ColorP3 {
    if c.r >= 0.0 && c.g >= 0.0 && c.b >= 0.0 && c.r <= 1.0 && c.g <= 1.0 && c.b <= 1.0 {
        return c;
    }
    let lch = linear_p3_to_oklch(ColorP3 {
        r: c.r.max(0.0),
        g: c.g.max(0.0),
        b: c.b.max(0.0),
    });
    if lch.l <= 0.0 {
        return ColorP3::default();
    }
    if lch.l >= 1.0 {
        return ColorP3 {
            r: 1.0,
            g: 1.0,
            b: 1.0,
        };
    }
    let mut lo = 0.0f32;
    let mut hi = lch.c;
    for _ in 0..10 {
        let mid = 0.5 * (lo + hi);
        let probe = oklch_to_linear_p3(Oklch {
            l: lch.l,
            c: mid,
            h: lch.h,
        });
        if probe.r >= 0.0
            && probe.g >= 0.0
            && probe.b >= 0.0
            && probe.r <= 1.0
            && probe.g <= 1.0
            && probe.b <= 1.0
        {
            lo = mid;
        } else {
            hi = mid;
        }
    }
    let mapped = oklch_to_linear_p3(Oklch {
        l: lch.l,
        c: lo,
        h: lch.h,
    });
    ColorP3 {
        r: mapped.r.clamp(0.0, 1.0),
        g: mapped.g.clamp(0.0, 1.0),
        b: mapped.b.clamp(0.0, 1.0),
    }
}

/// Apply sRGB/Display-P3 OETF transfer curve to linear Display P3.
pub fn linear_p3_encode_transfer(c: ColorP3) -> [f32; 3] {
    fn enc(v: f32) -> f32 {
        let x = v.clamp(0.0, 1.0);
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
