//! Physical paper support interface (`SupportMap`) and deterministic cold-press
//! cotton paper generator (`R16Unorm` height + absorbency & micro-roughness),
//! ready to swap in scanned `CC0-1.0` paper maps without changing engine code.

use crate::spectral::Spectral8;

/// Default tileable support texture resolution (1024x1024 per ADR-0005).
pub const SUPPORT_TEXTURE_SIZE: u32 = 1024;

/// Curated studio paper support kinds.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum SupportKind {
    #[default]
    ColdPressCotton = 0,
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
    /// Bare 8-band paper reflectance spectrum (~0.92–0.96 warm cotton white).
    pub paper_reflectance: Spectral8,
}

impl SupportDescriptor {
    pub fn cold_press_cotton(px_per_mm: f32, seed: u64) -> Self {
        Self {
            kind: SupportKind::ColdPressCotton,
            name: "Algodón Prensado en Frío",
            px_per_mm,
            tile_physical_mm: 52.0,
            absorbency: 0.62,
            sizing: 0.58,
            warmth: 0.35,
            seed,
            // Warm natural cotton paper (~94% reflectance, slightly warmer in yellow/red)
            paper_reflectance: Spectral8::new([
                0.905, 0.928, 0.942, 0.952, 0.958, 0.962, 0.960, 0.954,
            ]),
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

/// Deterministic high-quality seamless cold-press cotton watercolor paper (`1024x1024`).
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
        let w = size.max(64);
        let h = w;
        let len = (w * h) as usize;
        let mut height_r16 = vec![0u16; len];
        let mut aux_rg8 = vec![[0u8; 2]; len];
        let seed = descriptor.seed as u32;

        // Baseline deterministic multi-octave periodic value noise + woven cotton fibers.
        // Worker A will upgrade/refine the fibrous cold-press microstructure & spectral calibration.
        for y in 0..h {
            for x in 0..w {
                let u = x as f32 / w as f32;
                let v = y as f32 / h as f32;

                let macro_tooth = periodic_fbm(u, v, 24, 3, seed ^ 0xA3C5_912B);
                let medium_grain = periodic_fbm(u, v, 64, 3, seed ^ 0x4F2D_7E11);
                let micro_fiber = periodic_fbm(u, v, 160, 2, seed ^ 0x91B0_C437);

                let height_val =
                    (0.48 * macro_tooth + 0.34 * medium_grain + 0.18 * micro_fiber).clamp(0.0, 1.0);
                // Valleys are slightly more absorbent than compressed crests.
                let abs_val = (descriptor.absorbency
                    + (0.5 - height_val) * 0.24
                    + (micro_fiber - 0.5) * 0.10)
                    .clamp(0.15, 0.98);
                let rough_val = (0.55 * micro_fiber
                    + 0.45 * (1.0 - (height_val - 0.5).abs() * 2.0))
                    .clamp(0.0, 1.0);

                let idx = (y * w + x) as usize;
                height_r16[idx] = (height_val * 65535.0 + 0.5) as u16;
                aux_rg8[idx] = [
                    (abs_val * 255.0 + 0.5) as u8,
                    (rough_val * 255.0 + 0.5) as u8,
                ];
            }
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
}

#[inline]
fn hash2d(x: u32, y: u32, seed: u32) -> f32 {
    let mut n = x
        .wrapping_mul(374_761_393)
        .wrapping_add(y.wrapping_mul(668_265_263))
        .wrapping_add(seed.wrapping_mul(2_246_822_519));
    n = (n ^ (n >> 13)).wrapping_mul(1_274_126_177);
    n ^= n >> 16;
    (n & 0x00FF_FFFF) as f32 / 16_777_215.0
}

#[inline]
fn periodic_value_noise(u: f32, v: f32, period: u32, seed: u32) -> f32 {
    let fx = u * period as f32;
    let fy = v * period as f32;
    let x0 = (fx.floor() as i32).rem_euclid(period as i32) as u32;
    let y0 = (fy.floor() as i32).rem_euclid(period as i32) as u32;
    let x1 = (x0 + 1) % period;
    let y1 = (y0 + 1) % period;
    let tx = fx - fx.floor();
    let ty = fy - fy.floor();
    let sx = tx * tx * (3.0 - 2.0 * tx);
    let sy = ty * ty * (3.0 - 2.0 * ty);

    let c00 = hash2d(x0, y0, seed);
    let c10 = hash2d(x1, y0, seed);
    let c01 = hash2d(x0, y1, seed);
    let c11 = hash2d(x1, y1, seed);

    let a = c00 + (c10 - c00) * sx;
    let b = c01 + (c11 - c01) * sx;
    a + (b - a) * sy
}

fn periodic_fbm(u: f32, v: f32, base_period: u32, octaves: u32, seed: u32) -> f32 {
    let mut sum = 0.0f32;
    let mut amp = 0.5f32;
    let mut norm = 0.0f32;
    let mut period = base_period;
    for oct in 0..octaves {
        sum += amp * periodic_value_noise(u, v, period, seed.wrapping_add(oct * 1013));
        norm += amp;
        amp *= 0.5;
        period = period.saturating_mul(2);
    }
    if norm > 0.0 {
        sum / norm
    } else {
        0.5
    }
}
