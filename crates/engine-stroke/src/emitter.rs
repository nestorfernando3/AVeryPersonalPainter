//! Deformable 18-tool studio brush & dry-media tip emitter translating resampled spline points
//! into GPU-ready 64-byte [`FootprintDab`]s.

use core::f32::consts::{FRAC_PI_2, TAU};

use engine_core::{BrushConfig, ToolKind, CUSTOM_PIGMENT_SLOT_START};

use crate::one_euro::wrap_angle_tau;
use crate::smoothing::{lerp_angle, ResampledPoint};
use crate::{
    FootprintDab, PointerKind, PressureCurve, PressureCurvePreset, PressureSpline,
    DAB_FLAG_CHARCOAL, DAB_FLAG_CHISEL_FLAT, DAB_FLAG_DIP_PEN, DAB_FLAG_DRY_BRISTLE,
    DAB_FLAG_DRY_MEDIA, DAB_FLAG_ERASE_GRAPHITE, DAB_FLAG_FAN_BRISTLES, DAB_FLAG_FILBERT,
    DAB_FLAG_GOUACHE_BODY, DAB_FLAG_LIFTING, DAB_FLAG_MASK_APPLY, DAB_FLAG_MASK_REMOVE,
    DAB_FLAG_SPLATTER, DAB_FLAG_STROKE_END, DAB_FLAG_STROKE_START, DAB_FLAG_SUMI_INK,
};

const GOLDEN_RATIO_CONJUGATE: f64 = 0.618_033_988_749_894_9;

#[inline]
fn sanitize_finite(v: f32, fallback: f32) -> f32 {
    if v.is_finite() {
        v
    } else {
        fallback
    }
}

#[inline]
fn sanitize_size_px(size_px: f32, fallback: f32) -> f32 {
    if size_px.is_finite() {
        size_px.clamp(0.5, 2048.0)
    } else {
        fallback
    }
}

#[inline]
fn splitmix_unit_f32(mut x: u64) -> f32 {
    x = (x ^ (x >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    x = (x ^ (x >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    x ^= x >> 31;
    ((x & 0x00FF_FFFF) as f32) / 16_777_215.0
}

const PRESSURE_LUT_STEPS: usize = 256;

fn build_pressure_lut(curve: &PressureCurve) -> [f32; PRESSURE_LUT_STEPS + 1] {
    let mut lut = [0.0f32; PRESSURE_LUT_STEPS + 1];
    let inv = 1.0 / (PRESSURE_LUT_STEPS as f32);
    for (i, slot) in lut.iter_mut().enumerate() {
        *slot = curve.eval_normalized(i as f32 * inv);
    }
    lut[0] = 0.0;
    lut[PRESSURE_LUT_STEPS] = 1.0;
    lut
}

/// Stateful emitter producing deformable GPU [`FootprintDab`]s from resampled spline points.
#[derive(Clone, Debug)]
pub struct BrushTipEmitter {
    pressure_curve: PressureCurve,
    pressure_lut: [f32; PRESSURE_LUT_STEPS + 1],
    pressure_deadzone: f32,
    pressure_denom: f32,
    pressure_is_linear: bool,
    dab_index: u64,
    fan_smoothed_angle: Option<f32>,
}

impl Default for BrushTipEmitter {
    fn default() -> Self {
        Self::new(PressureCurve::default())
    }
}

impl BrushTipEmitter {
    pub fn new(pressure_curve: PressureCurve) -> Self {
        let mut emitter = Self {
            pressure_curve,
            pressure_lut: [0.0; PRESSURE_LUT_STEPS + 1],
            pressure_deadzone: 0.02,
            pressure_denom: 0.98,
            pressure_is_linear: true,
            dab_index: 0,
            fan_smoothed_angle: None,
        };
        emitter.rebuild_pressure_cache();
        emitter
    }

    fn rebuild_pressure_cache(&mut self) {
        let dz = if self.pressure_curve.deadzone.is_finite() {
            self.pressure_curve.deadzone.clamp(0.0, 0.20)
        } else {
            0.02
        };
        self.pressure_deadzone = dz;
        self.pressure_denom = (1.0 - dz).max(1e-5);
        self.pressure_is_linear = self.pressure_curve.custom_spline.is_none()
            && self.pressure_curve.preset == PressureCurvePreset::Balanced;
        if !self.pressure_is_linear {
            self.pressure_lut = build_pressure_lut(&self.pressure_curve);
        }
    }

    pub fn pressure_curve(&self) -> PressureCurve {
        self.pressure_curve
    }

    pub fn set_pressure_preset(&mut self, preset: PressureCurvePreset) {
        self.pressure_curve = PressureCurve::new(preset);
        self.rebuild_pressure_cache();
    }

    pub fn set_pressure_spline(&mut self, spline: PressureSpline) {
        self.pressure_curve = PressureCurve::from_spline(spline);
        self.rebuild_pressure_cache();
    }

    /// Reset per-stroke orientation inertia without resetting `dab_index` bristle progression.
    pub fn reset_stroke_state(&mut self) {
        self.fan_smoothed_angle = None;
    }

    pub fn reset(&mut self) {
        self.dab_index = 0;
        self.fan_smoothed_angle = None;
    }

    /// Resolve effective pressure in `[0.0, 1.0]` for a pointer device.
    #[inline]
    pub fn effective_pressure(&self, raw_pressure: f32, pointer_kind: PointerKind) -> f32 {
        if matches!(pointer_kind, PointerKind::Mouse | PointerKind::Trackpad) {
            return 0.75;
        }
        if !raw_pressure.is_finite() {
            return 0.0;
        }
        let p = raw_pressure.clamp(0.0, 1.0);
        if p <= self.pressure_deadzone {
            return 0.0;
        }
        let norm = ((p - self.pressure_deadzone) / self.pressure_denom).clamp(0.0, 1.0);
        if self.pressure_is_linear || norm <= 0.0 || norm >= 1.0 {
            return norm;
        }
        let scaled = norm * (PRESSURE_LUT_STEPS as f32);
        let idx = (scaled as usize).min(PRESSURE_LUT_STEPS - 1);
        let frac = scaled - (idx as f32);
        let a = self.pressure_lut[idx];
        let b = self.pressure_lut[idx + 1];
        (a + (b - a) * frac).clamp(0.0, 1.0)
    }

    /// Compute nominal base radius (before tilt elongation) in canvas pixels.
    #[inline]
    pub fn base_radius(&self, effective_pressure: f32, brush: &BrushConfig) -> f32 {
        Self::base_radius_for_tool(effective_pressure, brush.size_px, brush.tool)
    }

    #[inline]
    fn resolve_effective_tool(brush_tool: ToolKind, pointer_kind: PointerKind) -> ToolKind {
        if pointer_kind == PointerKind::Eraser {
            if brush_tool.is_dry_media() {
                ToolKind::KneadedEraser
            } else if brush_tool.is_masking() {
                ToolKind::MaskRemover
            } else {
                ToolKind::AbsorbentSponge
            }
        } else {
            brush_tool
        }
    }

    #[inline]
    fn base_radius_for_tool(effective_pressure: f32, size_px: f32, tool: ToolKind) -> f32 {
        let p = sanitize_finite(effective_pressure, 0.0).clamp(0.0, 1.0);
        let size_px = sanitize_size_px(size_px, tool.profile().default_size_px);
        match tool {
            ToolKind::WatercolorRound => {
                let nominal = (size_px * 0.5).max(2.0);
                // Scale smoothly from fine tip (26% at zero pressure) to full belly (100% at full pressure).
                nominal * (0.26 + 0.74 * p)
            }
            ToolKind::WatercolorMop => {
                // Wide generous squirrel-hair mop belly with smooth concave radius taper.
                let nominal = (size_px * 0.5).max(4.0);
                nominal * (0.42 + 0.58 * p.powf(0.85))
            }
            ToolKind::WatercolorFlat => {
                // Flat chisel holds broad ferrule width; pressure gently flares bristles.
                let nominal = (size_px * 0.5).max(2.0);
                nominal * (0.56 + 0.44 * p)
            }
            ToolKind::WatercolorLiner => {
                // Fine calligraphic rigger with strong responsive pressure-to-width taper (0.14..1.0).
                let nominal = (size_px * 0.5).max(1.0);
                nominal * (0.14 + 0.86 * p)
            }
            ToolKind::WatercolorFilbert => {
                let nominal = (size_px * 0.5).max(2.0);
                nominal * (0.34 + 0.66 * p)
            }
            ToolKind::WatercolorFan => {
                // Light touch stays narrow; pressing down splays the fan bristles organically.
                let nominal = (size_px * 0.5).max(4.0);
                nominal * (0.38 + 0.68 * p)
            }
            ToolKind::WatercolorDryBristle => {
                let nominal = (size_px * 0.5).max(3.0);
                nominal * (0.44 + 0.56 * p)
            }
            ToolKind::WatercolorSplatter => {
                let nominal = (size_px * 0.5).max(4.0);
                nominal * (0.35 + 0.65 * p)
            }
            ToolKind::GouacheOpaque => {
                let nominal = (size_px * 0.5).max(2.0);
                nominal * (0.42 + 0.58 * p)
            }
            ToolKind::SumiCalligraphy => {
                let nominal = (size_px * 0.5).max(1.5);
                nominal * (0.10 + 0.94 * p.powf(0.92))
            }
            ToolKind::DipPenInk => {
                let nominal = (size_px * 0.5).max(0.9);
                nominal * (0.20 + 0.80 * p.powf(1.15))
            }
            ToolKind::WaterBrush => {
                let nominal = (size_px * 0.5).max(2.0);
                nominal * (0.30 + 0.70 * p)
            }
            ToolKind::AbsorbentSponge | ToolKind::KneadedEraser => {
                let nominal = (size_px * 0.5).max(2.0);
                nominal * (0.40 + 0.60 * p)
            }
            ToolKind::MaskingFluid => {
                // Latex from a cheap synthetic brush: firm tip, crisp edge, gentle pressure swell.
                let nominal = (size_px * 0.5).max(1.5);
                nominal * (0.45 + 0.55 * p)
            }
            ToolKind::MaskRemover => {
                // Rubber cement pickup block: broad, almost pressure-independent contact.
                let nominal = (size_px * 0.5).max(3.0);
                nominal * (0.70 + 0.30 * p)
            }
            ToolKind::Graphite2H => {
                let nominal = (size_px * 0.5).max(1.0);
                nominal * (0.38 + 0.62 * p)
            }
            ToolKind::Graphite2B => {
                let nominal = (size_px * 0.5).max(1.2);
                nominal * (0.34 + 0.66 * p)
            }
            ToolKind::Graphite6B => {
                let nominal = (size_px * 0.5).max(1.5);
                nominal * (0.32 + 0.68 * p)
            }
            ToolKind::WillowCharcoal => {
                let nominal = (size_px * 0.5).max(2.0);
                nominal * (0.36 + 0.64 * p)
            }
        }
    }

    /// Compute physical arc-length dab spacing in canvas pixels for the given brush and pressure.
    #[inline]
    pub fn dab_spacing(
        &self,
        raw_pressure: f32,
        pointer_kind: PointerKind,
        brush: &BrushConfig,
        spacing_ratio: f32,
    ) -> f32 {
        let effective_tool = Self::resolve_effective_tool(brush.tool, pointer_kind);
        let profile = effective_tool.profile();
        let p = self.effective_pressure(raw_pressure, pointer_kind);
        let size_px = sanitize_size_px(brush.size_px, profile.default_size_px);
        let r = Self::base_radius_for_tool(p, size_px, effective_tool);
        let ratio = sanitize_finite(spacing_ratio, 0.18);
        let dynamics = brush.dynamics.sanitized();
        let tool_ratio =
            (ratio * (profile.spacing_ratio / 0.18) * dynamics.spacing_scale).clamp(0.04, 2.5);
        let min_step = match effective_tool {
            ToolKind::DipPenInk => 0.65,
            ToolKind::WatercolorLiner | ToolKind::Graphite2H | ToolKind::Graphite2B => 0.75,
            ToolKind::WatercolorSplatter => 10.0,
            _ => 1.5,
        };
        (r * tool_ratio).max(min_step)
    }

    /// Emit one deformable [`FootprintDab`] from a resampled spline point and active [`BrushConfig`].
    pub fn emit(&mut self, pt: &ResampledPoint, brush: &BrushConfig) -> FootprintDab {
        let effective_tool = Self::resolve_effective_tool(brush.tool, pt.pointer_kind);
        let profile = effective_tool.profile();
        let dynamics = brush.dynamics.sanitized();

        let pressure = self.effective_pressure(pt.pressure, pt.pointer_kind);
        let size_px = sanitize_size_px(brush.size_px, profile.default_size_px);
        let base_r = Self::base_radius_for_tool(pressure, size_px, effective_tool);

        // Tilt factor: 0.0 when vertical (altitude = π/2), 1.0 when flat (altitude = 0).
        let altitude = sanitize_finite(pt.altitude, FRAC_PI_2).clamp(0.0, FRAC_PI_2);
        let tilt_factor = (1.0 - (altitude / FRAC_PI_2)).clamp(0.0, 1.0);

        let (mut radius_major, mut radius_minor) = match effective_tool {
            ToolKind::WatercolorMop => {
                // Wide generous soft wash footprint with plush rounded belly.
                let major = base_r * (1.14 + 0.42 * tilt_factor);
                let minor = base_r * (1.04 - 0.14 * tilt_factor).max(0.65);
                (major, minor)
            }
            ToolKind::WatercolorFlat => {
                // Crisp rectangular chisel with high aspect ratio (base_aspect = 3.2 -> >= 4.0:1).
                let major = base_r * (1.25 + 0.35 * tilt_factor);
                let minor = (base_r / profile.base_aspect).max(1.5);
                (major, minor)
            }
            ToolKind::WatercolorLiner => {
                // Fine responsive calligraphic rigger preserving sharp point.
                let major = base_r * (1.0 + 0.35 * tilt_factor);
                let minor = base_r * (1.0 - 0.18 * tilt_factor).max(0.55);
                (major, minor)
            }
            ToolKind::DipPenInk => {
                // Razor-crisp fine steel nib preserving hairline tip to flexed downstroke.
                let major = (base_r * (1.06 + 0.24 * tilt_factor)).max(0.65);
                let minor = (base_r * (0.82 - 0.14 * tilt_factor).max(0.55)).max(0.50);
                (major, minor)
            }
            ToolKind::WatercolorFilbert => {
                // Almond-tipped oval elongating gently along stroke/tilt.
                let major = (base_r * (1.15 + 0.42 * tilt_factor)).max(2.2);
                let minor = (base_r / profile.base_aspect * (1.05 - 0.12 * tilt_factor))
                    .clamp(1.2, major * 0.72);
                (major, minor)
            }
            ToolKind::WatercolorFan => {
                // Wide splayed fan bristles (major/minor >= 3.5 across all sizes & tilts).
                let major = (base_r * (1.38 + 0.32 * tilt_factor)).max(6.0);
                let minor = (base_r / profile.base_aspect).clamp(1.5, major / 3.5);
                (major, minor)
            }
            ToolKind::WatercolorDryBristle => {
                // Coarse hog/sable bristle rake preserving textured dry stroke widths.
                let major = (base_r * (1.26 + 0.42 * tilt_factor)).max(4.5);
                let minor = (base_r / profile.base_aspect).clamp(1.8, major / 2.2);
                (major, minor)
            }
            ToolKind::WatercolorSplatter => {
                let r = (base_r * 0.24).clamp(2.2, 22.0);
                (r * 1.08, r * 0.94)
            }
            ToolKind::GouacheOpaque => {
                // Creamy cohesive oval footprint with plush body coverage.
                let major = (base_r * (1.08 + 0.36 * tilt_factor)).max(2.0);
                let minor = (base_r * (0.86 - 0.12 * tilt_factor).max(0.55)).max(1.6);
                (major, minor)
            }
            ToolKind::SumiCalligraphy => {
                // Dramatic pressure taper: crisp needle tip at low pressure, plush ink belly at high.
                let major = (base_r * (1.12 + 0.52 * tilt_factor)).max(0.30);
                let minor = (base_r * (0.94 - 0.22 * tilt_factor).max(0.42)).max(0.25);
                (major, minor)
            }
            ToolKind::AbsorbentSponge | ToolKind::KneadedEraser => {
                let major = base_r * (1.12 + 0.32 * tilt_factor);
                let minor = base_r * (0.96 - 0.14 * tilt_factor).max(0.55);
                (major, minor)
            }
            ToolKind::MaskingFluid | ToolKind::MaskRemover => {
                // Near-round contact: latex and rubber barely elongate under tilt.
                let major = base_r * (1.0 + 0.12 * tilt_factor);
                (major, base_r.max(0.5))
            }
            ToolKind::Graphite2H
            | ToolKind::Graphite2B
            | ToolKind::Graphite6B
            | ToolKind::WillowCharcoal => {
                // Sousa & Buchanan conical-lead tip-to-side-shading ellipse expansion when tilted (< 45°).
                let t_side = ((tilt_factor - 0.30) / 0.70).clamp(0.0, 1.0);
                let side_shade = t_side * t_side * (3.0 - 2.0 * t_side);
                let (major_gain, minor_base, minor_gain) = match effective_tool {
                    ToolKind::Graphite2H => (1.85, 0.90, 0.30),
                    ToolKind::Graphite2B => (2.45, 0.92, 0.45),
                    ToolKind::Graphite6B => (3.20, 0.94, 0.62),
                    _ => (3.85, 0.98, 0.80),
                };
                let major = base_r * (1.0 + major_gain * side_shade);
                let minor = base_r * (minor_base + minor_gain * side_shade);
                (major, minor)
            }
            ToolKind::WatercolorRound | ToolKind::WaterBrush => {
                let major = base_r * (1.0 + 0.55 * tilt_factor);
                let minor = base_r * (1.0 - 0.22 * tilt_factor).max(0.38);
                (major, minor)
            }
        };

        // Smoothly orient along stroke tangent when upright (perpendicular for Fan & DryBristle),
        // transitioning to stylus azimuth + barrel rotation as tilt increases.
        let azimuth = wrap_angle_tau(pt.azimuth);
        let barrel_rotation = wrap_angle_tau(pt.barrel_rotation);
        let tangent_valid = pt.tangent.x.is_finite()
            && pt.tangent.y.is_finite()
            && pt.tangent.length_squared() > 1e-6;
        let tangent_angle = if tangent_valid {
            wrap_angle_tau(pt.tangent.y.atan2(pt.tangent.x))
        } else {
            azimuth
        };
        let upright_angle = match effective_tool {
            ToolKind::WatercolorFlat | ToolKind::WatercolorFilbert => {
                wrap_angle_tau(tangent_angle + barrel_rotation)
            }
            ToolKind::WatercolorFan | ToolKind::WatercolorDryBristle => {
                wrap_angle_tau(tangent_angle + FRAC_PI_2)
            }
            _ => tangent_angle,
        };
        let stylus_angle = wrap_angle_tau(azimuth + barrel_rotation);
        let tilt_blend = ((tilt_factor - 0.05) / 0.15).clamp(0.0, 1.0);
        let raw_angle = lerp_angle(upright_angle, stylus_angle, tilt_blend);
        let mut angle_rad = if effective_tool == ToolKind::WatercolorFan {
            let smoothed = if pt.is_start {
                raw_angle
            } else if let Some(prev) = self.fan_smoothed_angle {
                lerp_angle(prev, raw_angle, 0.36)
            } else {
                raw_angle
            };
            self.fan_smoothed_angle = Some(smoothed);
            smoothed
        } else {
            self.fan_smoothed_angle = None;
            raw_angle
        };

        let mut flags = 0u32;
        if pt.is_start {
            flags |= DAB_FLAG_STROKE_START;
        }
        if pt.is_end {
            flags |= DAB_FLAG_STROKE_END;
        }
        if effective_tool == ToolKind::AbsorbentSponge {
            flags |= DAB_FLAG_LIFTING;
        }
        if effective_tool.is_dry_media() {
            flags |= DAB_FLAG_DRY_MEDIA;
        }
        if effective_tool == ToolKind::KneadedEraser {
            flags |= DAB_FLAG_ERASE_GRAPHITE;
        }
        if effective_tool == ToolKind::WatercolorFlat {
            flags |= DAB_FLAG_CHISEL_FLAT;
        }
        if effective_tool == ToolKind::WatercolorFilbert {
            flags |= DAB_FLAG_FILBERT;
        }
        if effective_tool == ToolKind::WatercolorFan {
            flags |= DAB_FLAG_FAN_BRISTLES;
        }
        if effective_tool == ToolKind::WatercolorDryBristle {
            flags |= DAB_FLAG_DRY_BRISTLE;
        }
        if effective_tool == ToolKind::WatercolorSplatter {
            flags |= DAB_FLAG_SPLATTER;
        }
        if effective_tool == ToolKind::GouacheOpaque {
            flags |= DAB_FLAG_GOUACHE_BODY;
        }
        if effective_tool == ToolKind::SumiCalligraphy {
            flags |= DAB_FLAG_SUMI_INK;
        }
        if effective_tool == ToolKind::DipPenInk {
            flags |= DAB_FLAG_DIP_PEN;
        }
        if effective_tool == ToolKind::WillowCharcoal {
            flags |= DAB_FLAG_CHARCOAL;
        }
        if effective_tool == ToolKind::MaskingFluid {
            flags |= DAB_FLAG_MASK_APPLY;
        }
        if effective_tool == ToolKind::MaskRemover {
            flags |= DAB_FLAG_MASK_REMOVE;
        }

        let clean_water = sanitize_finite(brush.water, profile.default_water).clamp(0.0, 1.0);
        let clean_load = sanitize_finite(brush.load, profile.default_load).clamp(0.0, 1.0);
        let mut water_amount = match effective_tool {
            ToolKind::WatercolorRound
            | ToolKind::WatercolorMop
            | ToolKind::WatercolorFlat
            | ToolKind::WatercolorLiner
            | ToolKind::WatercolorFilbert
            | ToolKind::WatercolorFan
            | ToolKind::WatercolorDryBristle
            | ToolKind::WatercolorSplatter
            | ToolKind::GouacheOpaque
            | ToolKind::SumiCalligraphy
            | ToolKind::DipPenInk => clean_water,
            ToolKind::WaterBrush => clean_water.max(0.45),
            ToolKind::AbsorbentSponge
            | ToolKind::Graphite2H
            | ToolKind::Graphite2B
            | ToolKind::Graphite6B
            | ToolKind::WillowCharcoal
            | ToolKind::KneadedEraser
            | ToolKind::MaskingFluid
            | ToolKind::MaskRemover => 0.0,
        };
        let mut pigment_load = match effective_tool {
            ToolKind::WatercolorRound
            | ToolKind::WatercolorMop
            | ToolKind::WatercolorFlat
            | ToolKind::WatercolorLiner
            | ToolKind::WatercolorFilbert
            | ToolKind::WatercolorFan
            | ToolKind::WatercolorDryBristle
            | ToolKind::WatercolorSplatter
            | ToolKind::GouacheOpaque
            | ToolKind::SumiCalligraphy
            | ToolKind::DipPenInk => clean_load,
            ToolKind::Graphite2H
            | ToolKind::Graphite2B
            | ToolKind::Graphite6B
            | ToolKind::WillowCharcoal => profile.default_load,
            ToolKind::WaterBrush
            | ToolKind::AbsorbentSponge
            | ToolKind::KneadedEraser
            | ToolKind::MaskingFluid
            | ToolKind::MaskRemover => 0.0,
        };
        if dynamics.flow < 0.999 {
            water_amount = (water_amount * dynamics.flow).clamp(0.0, 1.0);
            pigment_load = (pigment_load * dynamics.flow).clamp(0.0, 1.0);
        }

        self.dab_index = self.dab_index.wrapping_add(1);
        let bristle_seed = ((self.dab_index as f64) * GOLDEN_RATIO_CONJUGATE).fract() as f32;
        let tool_param = if effective_tool.is_dry_media() {
            profile.burnish_rate
        } else {
            profile.reservoir_capacity
        };
        let dominant_slot = brush.recipe.dominant_slot();
        let dominant_weight = brush.recipe.slots[dominant_slot];
        let pigment_slot = if dominant_slot >= CUSTOM_PIGMENT_SLOT_START
            && dominant_weight.is_finite()
            && dominant_weight > 0.0
        {
            dominant_slot as u32
        } else {
            brush.pigment.as_index() as u32
        };

        let mut pos = [
            sanitize_finite(pt.pos.x, 0.0),
            sanitize_finite(pt.pos.y, 0.0),
        ];
        let vel = [
            sanitize_finite(pt.vel.x, 0.0),
            sanitize_finite(pt.vel.y, 0.0),
        ];

        if dynamics.jitter > 1e-4 {
            let j = dynamics.jitter;
            let jitter_seed = self.dab_index.wrapping_mul(0x9e37_79b9_7f4a_7c15);
            let scatter_angle = bristle_seed * TAU;
            let scatter_mag =
                0.24 * base_r * j * splitmix_unit_f32(jitter_seed ^ 0x243f_6a88_85a3_08d3).sqrt();
            pos[0] = sanitize_finite(pos[0] + scatter_angle.cos() * scatter_mag, pos[0]);
            pos[1] = sanitize_finite(pos[1] + scatter_angle.sin() * scatter_mag, pos[1]);

            let radius_u = splitmix_unit_f32(jitter_seed ^ 0x1319_8a2e_0370_7344) * 2.0 - 1.0;
            let radius_scale = 1.0 + 0.16 * j * radius_u;
            radius_major = (radius_major * radius_scale).max(0.65);
            radius_minor = (radius_minor * radius_scale).max(0.50).min(radius_major);

            let angle_u = splitmix_unit_f32(jitter_seed ^ 0xa409_3822_299f_31d0) * 2.0 - 1.0;
            angle_rad = wrap_angle_tau(angle_rad + 0.42 * j * angle_u);
        }

        FootprintDab {
            pos,
            vel,
            radius_major,
            radius_minor,
            angle_rad,
            pressure,
            water_amount,
            pigment_load,
            pigment_slot,
            tool_kind: effective_tool as u32,
            flags,
            tilt_factor,
            bristle_seed,
            tool_param,
        }
    }

    /// Emit one or more deformable [`FootprintDab`]s (including organic droplet clusters for Splatter).
    pub fn emit_into(
        &mut self,
        pt: &ResampledPoint,
        brush: &BrushConfig,
        out: &mut Vec<FootprintDab>,
    ) {
        let primary = self.emit(pt, brush);
        let effective_tool = Self::resolve_effective_tool(brush.tool, pt.pointer_kind);
        if effective_tool != ToolKind::WatercolorSplatter {
            out.push(primary);
            return;
        }

        let size_px = sanitize_size_px(brush.size_px, effective_tool.profile().default_size_px);
        let spread_r = (size_px * 0.55).max(14.0);
        let drop_count = 4 + ((self.dab_index % 4) as usize);

        // Emit core droplet first: preserves DAB_FLAG_STROKE_START (if pt.is_start),
        // while deferring DAB_FLAG_STROKE_END strictly to the final satellite droplet.
        let mut core = primary;
        core.flags &= !DAB_FLAG_STROKE_END;
        out.push(core);

        let carry_vx = (primary.vel[0] * 0.15).clamp(-65.0, 65.0);
        let carry_vy = (primary.vel[1] * 0.15).clamp(-65.0, 65.0);
        let sector_span = TAU / (drop_count as f32);

        for i in 0..drop_count {
            let base_seed = self.dab_index.wrapping_mul(0x9e37_79b9_7f4a_7c15)
                ^ ((i as u64 + 1).wrapping_mul(0x517c_c1b7_2722_0a95));
            let h1 = splitmix_unit_f32(base_seed ^ 0x1111_2222_3333_4444);
            let h2 = splitmix_unit_f32(base_seed ^ 0x5555_6666_7777_8888);
            let h3 = splitmix_unit_f32(base_seed ^ 0x9999_aaaa_bbbb_cccc);

            let theta = wrap_angle_tau(
                (i as f32 + 0.15 + 0.70 * h1) * sector_span + primary.bristle_seed * TAU,
            );
            let radial_frac = 0.22 + 0.78 * h2.sqrt();
            let dist = spread_r * radial_frac;
            let dir_x = theta.cos();
            let dir_y = theta.sin();

            let dr = (primary.radius_major * (0.24 + 0.78 * h3 * h3)).clamp(1.8, 20.0);
            let radial_speed = (105.0 + 175.0 * radial_frac) * (0.70 + 0.30 * primary.pressure);

            let mut drop = primary;
            drop.pos = [primary.pos[0] + dir_x * dist, primary.pos[1] + dir_y * dist];
            drop.vel = [
                carry_vx + dir_x * radial_speed,
                carry_vy + dir_y * radial_speed,
            ];
            drop.radius_major = dr * (1.02 + 0.24 * h1);
            drop.radius_minor = (dr * (0.82 + 0.16 * h2)).min(drop.radius_major);
            drop.angle_rad = theta;
            drop.flags &= !(DAB_FLAG_STROKE_START | DAB_FLAG_STROKE_END);
            if pt.is_end && i + 1 == drop_count {
                drop.flags |= DAB_FLAG_STROKE_END;
            }
            let raw_seed = (primary.bristle_seed + (i as f32 + 1.0) * 0.173).fract();
            drop.bristle_seed = if raw_seed.is_finite() && (0.0..1.0).contains(&raw_seed) {
                raw_seed
            } else {
                0.0
            };
            out.push(drop);
        }
    }
}

#[cfg(test)]
mod tests {
    use core::f32::consts::{FRAC_PI_4, FRAC_PI_6};

    use glam::Vec2;

    use super::*;

    fn sample_pt(
        pressure: f32,
        altitude: f32,
        azimuth: f32,
        pointer_kind: PointerKind,
    ) -> ResampledPoint {
        ResampledPoint {
            pos: Vec2::new(100.0, 200.0),
            vel: Vec2::new(120.0, 0.0),
            tangent: Vec2::X,
            pressure,
            altitude,
            azimuth,
            barrel_rotation: 0.0,
            pointer_kind,
            is_start: false,
            is_end: false,
        }
    }

    #[test]
    fn pressure_curves_are_monotone_respect_deadzone_and_differentiate_presets() {
        let soft = PressureCurve::new(PressureCurvePreset::Soft);
        let balanced = PressureCurve::new(PressureCurvePreset::Balanced);
        let firm = PressureCurve::new(PressureCurvePreset::Firm);

        for curve in [soft, balanced, firm] {
            assert_eq!(curve.eval(0.0), 0.0);
            assert_eq!(curve.eval(0.015), 0.0);
            assert_eq!(curve.eval(0.02), 0.0);
            assert!((curve.eval(1.0) - 1.0).abs() < 1e-6);

            let mut prev = 0.0f32;
            for i in 3..=100 {
                let v = curve.eval(i as f32 / 100.0);
                assert!(
                    v > prev,
                    "pressure curve must be strictly monotone above deadzone"
                );
                prev = v;
            }
        }

        // At mid pressure 0.5: Soft > Balanced > Firm.
        assert!(soft.eval(0.5) > balanced.eval(0.5));
        assert!(balanced.eval(0.5) > firm.eval(0.5));
    }

    #[test]
    fn tilt_deforms_footprint_aspect_ratio_and_orientation() {
        let mut emitter = BrushTipEmitter::default();
        let brush = BrushConfig::default();

        let upright = emitter.emit(&sample_pt(0.7, FRAC_PI_2, 1.2, PointerKind::Pen), &brush);
        let tilted = emitter.emit(&sample_pt(0.7, FRAC_PI_6, 1.2, PointerKind::Pen), &brush);

        assert!(upright.tilt_factor < 1e-4);
        assert!((upright.radius_major - upright.radius_minor).abs() < 1e-4);

        assert!(tilted.tilt_factor > 0.6);
        assert!(
            tilted.radius_major > tilted.radius_minor * 1.4,
            "tilted pen should elongate brush belly: major={}, minor={}",
            tilted.radius_major,
            tilted.radius_minor
        );
        assert!((tilted.angle_rad - 1.2).abs() < 1e-4);
    }

    #[test]
    fn eraser_pointer_switches_to_absorbent_sponge_and_lifting_flag() {
        let mut emitter = BrushTipEmitter::default();
        let brush = BrushConfig {
            tool: ToolKind::WatercolorRound,
            water: 0.8,
            load: 0.9,
            ..BrushConfig::default()
        };

        let mut pt = sample_pt(0.6, FRAC_PI_4, 0.4, PointerKind::Eraser);
        pt.is_start = true;
        let dab = emitter.emit(&pt, &brush);

        assert_eq!(dab.tool_kind, ToolKind::AbsorbentSponge as u32);
        assert_ne!(dab.flags & DAB_FLAG_LIFTING, 0);
        assert_ne!(dab.flags & DAB_FLAG_STROKE_START, 0);
        assert_eq!(dab.water_amount, 0.0);
        assert_eq!(dab.pigment_load, 0.0);
    }

    #[test]
    fn bristle_seed_progresses_cleanly_inside_unit_interval() {
        let mut emitter = BrushTipEmitter::default();
        let brush = BrushConfig::default();
        let pt = sample_pt(0.5, FRAC_PI_2, 0.0, PointerKind::Pen);

        let mut prev = -1.0f32;
        for _ in 0..64 {
            let dab = emitter.emit(&pt, &brush);
            assert!((0.0..1.0).contains(&dab.bristle_seed));
            assert_ne!(dab.bristle_seed, prev);
            prev = dab.bristle_seed;
        }
    }

    #[test]
    fn all_watercolor_special_tools_mop_flat_liner_have_distinct_physical_footprints() {
        let mut emitter = BrushTipEmitter::default();

        // 1. WatercolorMop: wide generous soft footprint & high reservoir capacity.
        let round_brush = BrushConfig {
            tool: ToolKind::WatercolorRound,
            size_px: 80.0,
            ..BrushConfig::default()
        };
        let mop_brush = BrushConfig {
            tool: ToolKind::WatercolorMop,
            size_px: 80.0,
            ..BrushConfig::default()
        };
        let pt_mid = sample_pt(0.45, FRAC_PI_2, 0.0, PointerKind::Pen);
        let dab_round = emitter.emit(&pt_mid, &round_brush);
        let dab_mop = emitter.emit(&pt_mid, &mop_brush);
        assert!(dab_mop.radius_major > dab_round.radius_major * 1.25);
        assert!(dab_mop.radius_minor > dab_round.radius_minor * 1.15);
        assert!(dab_mop.tool_param > dab_round.tool_param * 2.0);
        assert_eq!(dab_mop.flags & DAB_FLAG_CHISEL_FLAT, 0);

        // 2. WatercolorFlat: crisp rectangular chisel with high aspect ratio & azimuth orientation.
        let flat_brush = BrushConfig {
            tool: ToolKind::WatercolorFlat,
            size_px: 64.0,
            ..BrushConfig::default()
        };
        let dab_flat_upright = emitter.emit(
            &sample_pt(0.7, FRAC_PI_2, 1.1, PointerKind::Pen),
            &flat_brush,
        );
        let dab_flat_tilted = emitter.emit(
            &sample_pt(0.7, FRAC_PI_4, 1.1, PointerKind::Pen),
            &flat_brush,
        );
        assert_ne!(dab_flat_upright.flags & DAB_FLAG_CHISEL_FLAT, 0);
        assert_ne!(dab_flat_tilted.flags & DAB_FLAG_CHISEL_FLAT, 0);
        assert!(
            dab_flat_upright.radius_major / dab_flat_upright.radius_minor >= 3.8,
            "WatercolorFlat must have high chisel aspect ratio: major={}, minor={}",
            dab_flat_upright.radius_major,
            dab_flat_upright.radius_minor
        );
        assert!((dab_flat_upright.angle_rad - 0.0).abs() < 1e-4); // follows tangent Vec2::X upright
        assert!((dab_flat_tilted.angle_rad - 1.1).abs() < 1e-4); // follows azimuth tilted

        // 3. WatercolorLiner: strong calligraphic pressure-to-width taper (0.14..1.0).
        let liner_brush = BrushConfig {
            tool: ToolKind::WatercolorLiner,
            size_px: 20.0,
            ..BrushConfig::default()
        };
        let r_zero = emitter.base_radius(0.0, &liner_brush);
        let r_full = emitter.base_radius(1.0, &liner_brush);
        assert!((r_zero / r_full - 0.14).abs() < 1e-4);
        assert!((r_full - 10.0).abs() < 1e-4);
    }

    #[test]
    fn graphite_grades_side_shade_under_tilt_and_kneaded_eraser_is_graphite_exclusive() {
        let mut emitter = BrushTipEmitter::default();

        let grades = [
            ToolKind::Graphite2H,
            ToolKind::Graphite2B,
            ToolKind::Graphite6B,
        ];
        let mut upright_loads = [0.0f32; 3];
        let mut burnish_params = [0.0f32; 3];
        let mut tilted_majors = [0.0f32; 3];

        for (i, tool) in grades.into_iter().enumerate() {
            let brush = BrushConfig {
                tool,
                size_px: 12.0,
                water: 0.9, // ignored by dry media
                load: 0.1,  // graphite uses grade profile default_load
                ..BrushConfig::default()
            };
            let upright = emitter.emit(&sample_pt(0.7, FRAC_PI_2, 0.8, PointerKind::Pen), &brush);
            let tilted_low =
                emitter.emit(&sample_pt(0.7, FRAC_PI_6, 0.8, PointerKind::Pen), &brush); // 30° < 45°

            assert_ne!(upright.flags & DAB_FLAG_DRY_MEDIA, 0);
            assert_eq!(upright.flags & DAB_FLAG_ERASE_GRAPHITE, 0);
            assert_eq!(upright.flags & DAB_FLAG_LIFTING, 0);
            assert_eq!(upright.water_amount, 0.0);
            assert_eq!(tilted_low.water_amount, 0.0);

            // Realistic Sousa & Buchanan side-shading expansion below 45° altitude.
            assert!(
                tilted_low.radius_major > upright.radius_major * 1.75,
                "{tool:?} tilted <45° must expand into wide side-shading ellipse: upright={}, tilted={}",
                upright.radius_major,
                tilted_low.radius_major
            );
            assert!(tilted_low.radius_major > tilted_low.radius_minor * 1.5);

            upright_loads[i] = upright.pigment_load;
            burnish_params[i] = upright.tool_param;
            tilted_majors[i] = tilted_low.radius_major;
        }

        // Grade progression: 2H < 2B < 6B in graphite deposit load, burnishing rate, and side-shading width.
        assert!(upright_loads[0] < upright_loads[1] && upright_loads[1] < upright_loads[2]);
        assert!(burnish_params[0] < burnish_params[1] && burnish_params[1] < burnish_params[2]);
        assert!(tilted_majors[0] < tilted_majors[1] && tilted_majors[1] < tilted_majors[2]);

        // KneadedEraser direct tool + context-aware stylus eraser on dry media.
        let g2b = BrushConfig {
            tool: ToolKind::Graphite2B,
            size_px: 20.0,
            ..BrushConfig::default()
        };
        let eraser_on_graphite =
            emitter.emit(&sample_pt(0.6, FRAC_PI_4, 0.3, PointerKind::Eraser), &g2b);
        assert_eq!(eraser_on_graphite.tool_kind, ToolKind::KneadedEraser as u32);
        assert_ne!(eraser_on_graphite.flags & DAB_FLAG_DRY_MEDIA, 0);
        assert_ne!(eraser_on_graphite.flags & DAB_FLAG_ERASE_GRAPHITE, 0);
        assert_eq!(eraser_on_graphite.flags & DAB_FLAG_LIFTING, 0);
        assert_eq!(eraser_on_graphite.water_amount, 0.0);
        assert_eq!(eraser_on_graphite.pigment_load, 0.0);
    }

    #[test]
    fn custom_pressure_spline_enforces_strict_monotonicity_clamping_and_deadzone() {
        // Test preset splines + pathological inverted/out-of-bounds/NaN splines.
        let splines = [
            PressureSpline::from_preset(PressureCurvePreset::Soft),
            PressureSpline::from_preset(PressureCurvePreset::Balanced),
            PressureSpline::from_preset(PressureCurvePreset::Firm),
            PressureSpline {
                // Pathological inverted Y handles & out-of-range X: must still produce a strictly monotone curve!
                p1_x: -0.5,
                p1_y: 0.92,
                p2_x: 0.1,
                p2_y: 0.15,
                deadzone: 0.06,
            },
            PressureSpline {
                p1_x: f32::NAN,
                p1_y: f32::INFINITY,
                p2_x: -f32::INFINITY,
                p2_y: f32::NAN,
                deadzone: 0.04,
            },
        ];

        for sp in splines {
            let curve = PressureCurve::from_spline(sp);
            assert_eq!(curve.eval(-0.2), 0.0);
            assert_eq!(curve.eval(0.0), 0.0);
            assert_eq!(curve.eval(curve.deadzone), 0.0);
            assert_eq!(curve.eval(1.0), 1.0);
            assert_eq!(curve.eval(1.5), 1.0);
            assert_eq!(curve.eval(f32::NAN), 0.0);

            let mut prev = 0.0f32;
            for step in 1..=200 {
                let raw = curve.deadzone + (1.0 - curve.deadzone) * (step as f32 / 200.0);
                let val = curve.eval(raw);
                assert!(val.is_finite() && (0.0..=1.0).contains(&val));
                assert!(
                    val > prev,
                    "custom spline {sp:?} violated strict monotonicity at raw={raw}: prev={prev}, val={val}"
                );
                prev = val;
            }
        }

        // Preset ordering via PressureSpline::from_preset: Soft > Balanced > Firm at mid-pressure.
        let soft =
            PressureCurve::from_spline(PressureSpline::from_preset(PressureCurvePreset::Soft));
        let bal =
            PressureCurve::from_spline(PressureSpline::from_preset(PressureCurvePreset::Balanced));
        let firm =
            PressureCurve::from_spline(PressureSpline::from_preset(PressureCurvePreset::Firm));
        assert!(soft.eval(0.5) > bal.eval(0.5));
        assert!(bal.eval(0.5) > firm.eval(0.5));
    }

    fn assert_dab_strictly_finite(d: &FootprintDab, ctx: &str) {
        assert!(
            d.pos[0].is_finite() && d.pos[1].is_finite(),
            "{ctx}: non-finite pos {:?}",
            d.pos
        );
        assert!(
            d.vel[0].is_finite() && d.vel[1].is_finite(),
            "{ctx}: non-finite vel {:?}",
            d.vel
        );
        assert!(
            d.radius_major.is_finite() && d.radius_major > 0.0,
            "{ctx}: invalid radius_major {}",
            d.radius_major
        );
        assert!(
            d.radius_minor.is_finite() && d.radius_minor > 0.0,
            "{ctx}: invalid radius_minor {}",
            d.radius_minor
        );
        assert!(
            d.angle_rad.is_finite() && (0.0..TAU).contains(&d.angle_rad),
            "{ctx}: invalid angle_rad {}",
            d.angle_rad
        );
        assert!(
            d.pressure.is_finite() && (0.0..=1.0).contains(&d.pressure),
            "{ctx}: invalid pressure {}",
            d.pressure
        );
        assert!(
            d.water_amount.is_finite() && (0.0..=1.0).contains(&d.water_amount),
            "{ctx}: invalid water_amount {}",
            d.water_amount
        );
        assert!(
            d.pigment_load.is_finite() && (0.0..=1.0).contains(&d.pigment_load),
            "{ctx}: invalid pigment_load {}",
            d.pigment_load
        );
        assert!(
            d.tilt_factor.is_finite() && (0.0..=1.0).contains(&d.tilt_factor),
            "{ctx}: invalid tilt_factor {}",
            d.tilt_factor
        );
        assert!(
            d.bristle_seed.is_finite() && (0.0..1.0).contains(&d.bristle_seed),
            "{ctx}: invalid bristle_seed {}",
            d.bristle_seed
        );
        assert!(
            d.tool_param.is_finite() && d.tool_param >= 0.0,
            "{ctx}: invalid tool_param {}",
            d.tool_param
        );
    }

    #[test]
    fn all_18_tools_emit_exact_dab_flag_bits() {
        let mut emitter = BrushTipEmitter::default();
        let pt = sample_pt(0.65, FRAC_PI_4, 0.5, PointerKind::Pen);

        let expected_flags = |tool: ToolKind| -> u32 {
            match tool {
                ToolKind::WatercolorRound
                | ToolKind::WaterBrush
                | ToolKind::WatercolorMop
                | ToolKind::WatercolorLiner => 0,
                ToolKind::AbsorbentSponge => DAB_FLAG_LIFTING,
                ToolKind::WatercolorFlat => DAB_FLAG_CHISEL_FLAT,
                ToolKind::Graphite2H | ToolKind::Graphite2B | ToolKind::Graphite6B => {
                    DAB_FLAG_DRY_MEDIA
                }
                ToolKind::KneadedEraser => DAB_FLAG_DRY_MEDIA | DAB_FLAG_ERASE_GRAPHITE,
                ToolKind::WatercolorFilbert => DAB_FLAG_FILBERT,
                ToolKind::WatercolorFan => DAB_FLAG_FAN_BRISTLES,
                ToolKind::WatercolorDryBristle => DAB_FLAG_DRY_BRISTLE,
                ToolKind::WatercolorSplatter => DAB_FLAG_SPLATTER,
                ToolKind::GouacheOpaque => DAB_FLAG_GOUACHE_BODY,
                ToolKind::SumiCalligraphy => DAB_FLAG_SUMI_INK,
                ToolKind::DipPenInk => DAB_FLAG_DIP_PEN,
                ToolKind::WillowCharcoal => DAB_FLAG_DRY_MEDIA | DAB_FLAG_CHARCOAL,
                ToolKind::MaskingFluid => DAB_FLAG_MASK_APPLY,
                ToolKind::MaskRemover => DAB_FLAG_MASK_REMOVE,
            }
        };

        for tool in ToolKind::ALL {
            let prof = tool.profile();
            let brush = BrushConfig {
                tool,
                size_px: prof.default_size_px,
                water: prof.default_water,
                load: prof.default_load,
                ..BrushConfig::default()
            };
            let mut out = Vec::new();
            emitter.emit_into(&pt, &brush, &mut out);
            assert!(!out.is_empty());
            let want = expected_flags(tool);
            for dab in &out {
                assert_eq!(dab.tool_kind, tool as u32);
                assert_eq!(
                    dab.flags, want,
                    "{tool:?} flags mismatch: got {:#06x}, want {:#06x}",
                    dab.flags, want
                );
                assert_dab_strictly_finite(dab, "all_18_tools_emit_exact_dab_flag_bits");
            }
        }
    }

    #[test]
    fn fan_dry_bristle_and_filbert_orientations_and_aspects_are_physically_accurate() {
        use crate::one_euro::wrap_signed_pi;

        let mut emitter = BrushTipEmitter::default();

        // 1. WatercolorFan: upright perpendicular to stroke tangent across directions,
        //    smoothly transitioning to azimuth + barrel_rotation when tilted, aspect >= 3.0.
        let fan_brush = BrushConfig {
            tool: ToolKind::WatercolorFan,
            size_px: ToolKind::WatercolorFan.profile().default_size_px,
            water: 0.48,
            load: 0.78,
            ..BrushConfig::default()
        };
        for tangent in [Vec2::X, Vec2::Y, Vec2::new(1.0, 1.0).normalize()] {
            let mut pt = sample_pt(0.7, FRAC_PI_2, 0.3, PointerKind::Pen);
            pt.tangent = tangent;
            pt.barrel_rotation = 0.9; // ignored when upright so bristles stay perpendicular to drag
            pt.is_start = true; // independent start-direction probes
            let upright = emitter.emit(&pt, &fan_brush);
            assert_ne!(upright.flags & DAB_FLAG_FAN_BRISTLES, 0);
            let want_perp = wrap_angle_tau(tangent.y.atan2(tangent.x) + FRAC_PI_2);
            assert!(
                wrap_signed_pi(upright.angle_rad - want_perp).abs() < 1e-4,
                "Fan upright angle {} should be perpendicular ({want_perp}) to tangent {tangent:?}",
                upright.angle_rad
            );
            assert!(
                upright.radius_major / upright.radius_minor >= 3.5,
                "Fan aspect must be >= 3.5: major={}, minor={}",
                upright.radius_major,
                upright.radius_minor
            );
        }

        // Smooth tilt transition for Fan: upright -> mid-tilt -> full tilt (azimuth + barrel_rotation).
        let mut fan_mid = sample_pt(0.7, FRAC_PI_2 * (1.0 - 0.125), 0.4, PointerKind::Pen);
        fan_mid.tangent = Vec2::X;
        fan_mid.barrel_rotation = 0.25;
        fan_mid.is_start = true;
        let d_up = emitter.emit(
            &ResampledPoint {
                altitude: FRAC_PI_2,
                ..fan_mid
            },
            &fan_brush,
        );
        let d_mid = emitter.emit(&fan_mid, &fan_brush);
        let d_tilted = emitter.emit(
            &ResampledPoint {
                altitude: FRAC_PI_6,
                ..fan_mid
            },
            &fan_brush,
        );
        let target_stylus = wrap_angle_tau(0.4 + 0.25);
        assert!(wrap_signed_pi(d_up.angle_rad - FRAC_PI_2).abs() < 1e-4);
        assert!(wrap_signed_pi(d_tilted.angle_rad - target_stylus).abs() < 1e-4);
        let mid_expected = lerp_angle(FRAC_PI_2, target_stylus, 0.5);
        assert!(
            wrap_signed_pi(d_mid.angle_rad - mid_expected).abs() < 1e-3,
            "Fan mid-tilt angle {} should smoothly interpolate to {mid_expected}",
            d_mid.angle_rad
        );

        // Fan aspect stays >= 3.5 even at min size and zero pressure.
        for size_px in [8.0, 22.0, 92.0, 300.0] {
            let b = BrushConfig {
                size_px,
                ..fan_brush
            };
            for p in [0.0, 0.5, 1.0] {
                let d = emitter.emit(&sample_pt(p, FRAC_PI_2, 0.0, PointerKind::Pen), &b);
                assert!(
                    d.radius_major / d.radius_minor >= 3.5,
                    "Fan aspect < 3.5 at size={size_px}, p={p}: {}/{}",
                    d.radius_major,
                    d.radius_minor
                );
            }
        }

        // 2. WatercolorDryBristle: perpendicular/chisel-like across stroke upright, wide rake aspect.
        let dry_brush = BrushConfig {
            tool: ToolKind::WatercolorDryBristle,
            size_px: 68.0,
            water: 0.14,
            load: 0.82,
            ..BrushConfig::default()
        };
        let dry_up = emitter.emit(
            &sample_pt(0.7, FRAC_PI_2, 0.9, PointerKind::Pen),
            &dry_brush,
        );
        let dry_tilt = emitter.emit(
            &sample_pt(0.7, FRAC_PI_6, 0.9, PointerKind::Pen),
            &dry_brush,
        );
        assert_ne!(dry_up.flags & DAB_FLAG_DRY_BRISTLE, 0);
        assert!(wrap_signed_pi(dry_up.angle_rad - FRAC_PI_2).abs() < 1e-4);
        assert!(wrap_signed_pi(dry_tilt.angle_rad - 0.9).abs() < 1e-4);
        assert!(dry_up.radius_major / dry_up.radius_minor >= 2.2);
        assert!(dry_tilt.radius_major > dry_up.radius_major);

        // 3. WatercolorFilbert: almond-tipped oval along stroke upright, elongating gently under tilt.
        let filbert_brush = BrushConfig {
            tool: ToolKind::WatercolorFilbert,
            size_px: 56.0,
            water: 0.68,
            load: 0.68,
            ..BrushConfig::default()
        };
        let fil_up = emitter.emit(
            &sample_pt(0.7, FRAC_PI_2, 1.0, PointerKind::Pen),
            &filbert_brush,
        );
        let fil_tilt = emitter.emit(
            &sample_pt(0.7, FRAC_PI_6, 1.0, PointerKind::Pen),
            &filbert_brush,
        );
        assert_ne!(fil_up.flags & DAB_FLAG_FILBERT, 0);
        assert!(wrap_signed_pi(fil_up.angle_rad - 0.0).abs() < 1e-4);
        assert!(wrap_signed_pi(fil_tilt.angle_rad - 1.0).abs() < 1e-4);
        assert!(fil_up.radius_major > fil_up.radius_minor * 1.3);
        assert!(
            (fil_tilt.radius_major / fil_tilt.radius_minor)
                > (fil_up.radius_major / fil_up.radius_minor),
            "Filbert should elongate gently under tilt"
        );
    }

    #[test]
    fn splatter_emits_organic_clusters_with_radial_velocity_and_strict_start_end_flags() {
        let mut emitter = BrushTipEmitter::default();
        let brush = BrushConfig {
            tool: ToolKind::WatercolorSplatter,
            size_px: 96.0,
            water: 0.82,
            load: 0.76,
            ..BrushConfig::default()
        };

        // Single-tap stroke (both is_start and is_end on the same resampled point).
        let mut tap_pt = sample_pt(0.75, FRAC_PI_2, 0.0, PointerKind::Pen);
        tap_pt.vel = Vec2::ZERO;
        tap_pt.is_start = true;
        tap_pt.is_end = true;
        let mut tap_dabs = Vec::new();
        emitter.emit_into(&tap_pt, &brush, &mut tap_dabs);

        assert!(
            (5..=8).contains(&tap_dabs.len()),
            "Splatter step should emit 1 core + 4..7 satellites, got {}",
            tap_dabs.len()
        );
        assert_ne!(tap_dabs.first().unwrap().flags & DAB_FLAG_STROKE_START, 0);
        assert_eq!(tap_dabs.first().unwrap().flags & DAB_FLAG_STROKE_END, 0);
        assert_eq!(tap_dabs.last().unwrap().flags & DAB_FLAG_STROKE_START, 0);
        assert_ne!(tap_dabs.last().unwrap().flags & DAB_FLAG_STROKE_END, 0);
        for d in &tap_dabs[1..tap_dabs.len() - 1] {
            assert_eq!(d.flags & (DAB_FLAG_STROKE_START | DAB_FLAG_STROKE_END), 0);
        }

        // Verify outward radial velocity and varied droplet scatter on every satellite.
        let core = tap_dabs[0];
        let mut radii = Vec::new();
        for sat in &tap_dabs[1..] {
            assert_ne!(sat.flags & DAB_FLAG_SPLATTER, 0);
            let offset = Vec2::new(sat.pos[0] - core.pos[0], sat.pos[1] - core.pos[1]);
            let dist = offset.length();
            assert!(dist > 8.0, "satellite should scatter outward from core");
            let outward = offset / dist;
            let vel = Vec2::new(sat.vel[0], sat.vel[1]);
            let radial_v = vel.dot(outward);
            assert!(
                radial_v > 50.0,
                "satellite must carry outward radial velocity for wet-in-wet blooms, got {radial_v}"
            );
            radii.push(sat.radius_major);
        }
        let min_r = radii.iter().copied().fold(f32::INFINITY, f32::min);
        let max_r = radii.iter().copied().fold(0.0f32, f32::max);
        assert!(
            max_r > min_r,
            "satellite droplet sizes should vary organically"
        );

        // Multi-step stroke: verify 4..=7 variation and strict single START / single END.
        let mut stroke_dabs = Vec::new();
        for step in 0..4 {
            let mut pt = sample_pt(0.7, FRAC_PI_4, 0.2, PointerKind::Pen);
            pt.pos = Vec2::new(50.0 + step as f32 * 30.0, 120.0);
            pt.vel = Vec2::new(220.0, -40.0);
            pt.is_start = step == 0;
            pt.is_end = step == 3;
            let before = stroke_dabs.len();
            emitter.emit_into(&pt, &brush, &mut stroke_dabs);
            let emitted = stroke_dabs.len() - before;
            assert!((5..=8).contains(&emitted));
        }

        let start_indices: Vec<usize> = stroke_dabs
            .iter()
            .enumerate()
            .filter(|(_, d)| (d.flags & DAB_FLAG_STROKE_START) != 0)
            .map(|(i, _)| i)
            .collect();
        let end_indices: Vec<usize> = stroke_dabs
            .iter()
            .enumerate()
            .filter(|(_, d)| (d.flags & DAB_FLAG_STROKE_END) != 0)
            .map(|(i, _)| i)
            .collect();
        assert_eq!(start_indices, vec![0]);
        assert_eq!(end_indices, vec![stroke_dabs.len() - 1]);
    }

    #[test]
    fn gouache_sumi_dip_pen_and_willow_charcoal_exhibit_signature_physics() {
        let mut emitter = BrushTipEmitter::default();

        // 1. GouacheOpaque: creamy cohesive footprint + full load responsiveness.
        let mut prev_load = -1.0f32;
        for load in [0.0, 0.35, 0.72, 1.0] {
            let b = BrushConfig {
                tool: ToolKind::GouacheOpaque,
                size_px: 52.0,
                water: 0.32,
                load,
                ..BrushConfig::default()
            };
            let d = emitter.emit(&sample_pt(0.7, FRAC_PI_2, 0.0, PointerKind::Pen), &b);
            assert_ne!(d.flags & DAB_FLAG_GOUACHE_BODY, 0);
            assert_eq!(d.flags & DAB_FLAG_DRY_MEDIA, 0);
            assert!((d.pigment_load - load).abs() < 1e-6);
            assert!(d.pigment_load > prev_load);
            assert!(d.radius_major > d.radius_minor);
            prev_load = d.pigment_load;
        }

        // 2. SumiCalligraphy: dramatic pressure-to-width taper (< 0.16 at p=0 vs p=1) + velocity passthrough.
        let sumi_brush = BrushConfig {
            tool: ToolKind::SumiCalligraphy,
            size_px: 38.0,
            water: 0.56,
            load: 0.96,
            ..BrushConfig::default()
        };
        let r0 = emitter.base_radius(0.0, &sumi_brush);
        let r1 = emitter.base_radius(1.0, &sumi_brush);
        assert!(
            r0 / r1 < 0.16,
            "Sumi base_radius taper ratio must be < 0.16, got {}",
            r0 / r1
        );
        let mut pt_low = sample_pt(0.0, FRAC_PI_2, 0.0, PointerKind::Pen);
        pt_low.vel = Vec2::new(640.0, -180.0);
        let mut pt_high = sample_pt(1.0, FRAC_PI_2, 0.0, PointerKind::Pen);
        pt_high.vel = Vec2::new(640.0, -180.0);
        let d_low = emitter.emit(&pt_low, &sumi_brush);
        let d_high = emitter.emit(&pt_high, &sumi_brush);
        assert_ne!(d_low.flags & DAB_FLAG_SUMI_INK, 0);
        assert!(
            d_low.radius_major / d_high.radius_major < 0.16,
            "Sumi emitted taper ratio must be < 0.16, got {}",
            d_low.radius_major / d_high.radius_major
        );
        assert_eq!(d_high.vel, [640.0, -180.0]);

        // 3. DipPenInk: razor-crisp fine steel nib + high-precision minimum spacing <= 0.75 px.
        let dip_brush = BrushConfig {
            tool: ToolKind::DipPenInk,
            size_px: ToolKind::DipPenInk.profile().default_size_px,
            water: 0.36,
            load: 0.98,
            ..BrushConfig::default()
        };
        let liner_brush = BrushConfig {
            tool: ToolKind::WatercolorLiner,
            size_px: ToolKind::WatercolorLiner.profile().default_size_px,
            ..BrushConfig::default()
        };
        let d_dip = emitter.emit(
            &sample_pt(0.6, FRAC_PI_2, 0.0, PointerKind::Pen),
            &dip_brush,
        );
        let d_liner = emitter.emit(
            &sample_pt(0.6, FRAC_PI_2, 0.0, PointerKind::Pen),
            &liner_brush,
        );
        assert_ne!(d_dip.flags & DAB_FLAG_DIP_PEN, 0);
        assert!(
            d_dip.radius_major < d_liner.radius_major,
            "DipPenInk default width ({}) should be finer than WatercolorLiner ({})",
            d_dip.radius_major,
            d_liner.radius_major
        );
        let dip_spacing = emitter.dab_spacing(0.5, PointerKind::Pen, &dip_brush, 0.18);
        assert!(
            dip_spacing <= 0.75 && dip_spacing > 0.0,
            "DipPenInk spacing must be <= 0.75 px, got {dip_spacing}"
        );

        // 4. WillowCharcoal: dry media + charcoal flag + zero burnish + zero water +
        //    wide side-shading under tilt + stylus eraser -> KneadedEraser.
        let charcoal_brush = BrushConfig {
            tool: ToolKind::WillowCharcoal,
            size_px: 26.0,
            water: 0.8, // ignored for dry media
            load: 0.2,  // charcoal uses profile.default_load
            ..BrushConfig::default()
        };
        let g6b_same_size = BrushConfig {
            tool: ToolKind::Graphite6B,
            size_px: 26.0,
            ..BrushConfig::default()
        };
        let ch_up = emitter.emit(
            &sample_pt(0.7, FRAC_PI_2, 0.6, PointerKind::Pen),
            &charcoal_brush,
        );
        let ch_tilt = emitter.emit(
            &sample_pt(0.7, FRAC_PI_6, 0.6, PointerKind::Pen),
            &charcoal_brush,
        );
        let g6b_tilt = emitter.emit(
            &sample_pt(0.7, FRAC_PI_6, 0.6, PointerKind::Pen),
            &g6b_same_size,
        );
        assert_eq!(ch_up.flags, DAB_FLAG_DRY_MEDIA | DAB_FLAG_CHARCOAL);
        assert_eq!(
            ch_up.tool_param, 0.0,
            "WillowCharcoal burnish_rate must be 0.0"
        );
        assert_eq!(
            ch_up.water_amount, 0.0,
            "WillowCharcoal water_amount must be 0.0"
        );
        assert!(ch_tilt.radius_major > ch_up.radius_major * 2.5);
        assert!(
            ch_tilt.radius_major > g6b_tilt.radius_major,
            "WillowCharcoal should side-shade even wider than 6B graphite"
        );

        let ch_eraser = emitter.emit(
            &sample_pt(0.6, FRAC_PI_4, 0.3, PointerKind::Eraser),
            &charcoal_brush,
        );
        assert_eq!(ch_eraser.tool_kind, ToolKind::KneadedEraser as u32);
        assert_eq!(
            ch_eraser.flags,
            DAB_FLAG_DRY_MEDIA | DAB_FLAG_ERASE_GRAPHITE
        );
        assert_eq!(ch_eraser.water_amount, 0.0);
        assert_eq!(ch_eraser.pigment_load, 0.0);
    }

    #[test]
    fn emit_into_is_strictly_nan_and_infinity_safe_across_all_18_tools() {
        let mut emitter = BrushTipEmitter::default();
        let bad_points = [
            ResampledPoint {
                pos: Vec2::new(f32::NAN, f32::INFINITY),
                vel: Vec2::new(f32::NEG_INFINITY, f32::NAN),
                tangent: Vec2::new(f32::NAN, f32::INFINITY),
                pressure: f32::NAN,
                altitude: f32::NAN,
                azimuth: f32::INFINITY,
                barrel_rotation: f32::NEG_INFINITY,
                pointer_kind: PointerKind::Pen,
                is_start: true,
                is_end: true,
            },
            ResampledPoint {
                pos: Vec2::new(f32::NEG_INFINITY, f32::NAN),
                vel: Vec2::new(f32::INFINITY, -f32::INFINITY),
                tangent: Vec2::ZERO,
                pressure: f32::INFINITY,
                altitude: f32::NEG_INFINITY,
                azimuth: f32::NAN,
                barrel_rotation: f32::NAN,
                pointer_kind: PointerKind::Eraser,
                is_start: false,
                is_end: true,
            },
        ];

        for tool in ToolKind::ALL {
            let mut bad_slots = [f32::NAN; engine_core::MAX_PIGMENT_SLOTS];
            bad_slots[14] = f32::INFINITY;
            let bad_recipe = engine_core::PigmentRecipe {
                slots: bad_slots,
                ..engine_core::PigmentRecipe::default()
            };
            let bad_brushes = [
                BrushConfig {
                    tool,
                    size_px: f32::NAN,
                    water: f32::NAN,
                    load: f32::INFINITY,
                    recipe: bad_recipe,
                    dynamics: engine_core::BrushDynamics {
                        opacity: f32::NAN,
                        flow: f32::NEG_INFINITY,
                        granulation_boost: f32::INFINITY,
                        spacing_scale: f32::NAN,
                        jitter: f32::INFINITY,
                    },
                    ..BrushConfig::default()
                },
                BrushConfig {
                    tool,
                    size_px: f32::INFINITY,
                    water: f32::NEG_INFINITY,
                    load: f32::NAN,
                    recipe: bad_recipe,
                    dynamics: engine_core::BrushDynamics {
                        flow: 0.35,
                        spacing_scale: 0.40,
                        jitter: 1.0,
                        ..engine_core::BrushDynamics::default()
                    },
                    ..BrushConfig::default()
                },
                BrushConfig {
                    tool,
                    size_px: -50.0,
                    water: -2.0,
                    load: 9.0,
                    recipe: bad_recipe,
                    ..BrushConfig::default()
                },
            ];

            for brush in &bad_brushes {
                let sp = emitter.dab_spacing(f32::NAN, PointerKind::Pen, brush, f32::NAN);
                assert!(
                    sp.is_finite() && sp > 0.0,
                    "{tool:?} non-finite spacing {sp}"
                );
                for pt in &bad_points {
                    let mut out = Vec::new();
                    emitter.emit_into(pt, brush, &mut out);
                    assert!(!out.is_empty());
                    for dab in &out {
                        assert_dab_strictly_finite(dab, &format!("{tool:?} NaN-safety"));
                    }
                }
            }
        }
    }

    #[test]
    fn brush_dynamics_spacing_scale_flow_and_deterministic_jitter_behave_cleanly() {
        use crate::one_euro::wrap_signed_pi;
        use engine_core::BrushDynamics;

        // 1. spacing_scale scales dab_spacing strictly monotonically and handles NaN/Inf safely.
        let emitter_ro = BrushTipEmitter::default();
        let mut prev_spacing = 0.0f32;
        for scale in [0.40f32, 0.65, 1.0, 1.6, 2.5] {
            let b = BrushConfig {
                tool: ToolKind::WatercolorRound,
                size_px: 64.0,
                dynamics: BrushDynamics {
                    spacing_scale: scale,
                    ..BrushDynamics::default()
                },
                ..BrushConfig::default()
            };
            let sp = emitter_ro.dab_spacing(0.75, PointerKind::Pen, &b, 0.18);
            assert!(
                sp > prev_spacing,
                "spacing_scale={scale} should monotonically increase dab_spacing ({sp} vs {prev_spacing})"
            );
            prev_spacing = sp;
        }
        let nan_dyn_brush = BrushConfig {
            tool: ToolKind::WatercolorRound,
            size_px: 64.0,
            dynamics: BrushDynamics {
                opacity: f32::NAN,
                flow: f32::INFINITY,
                granulation_boost: f32::NEG_INFINITY,
                spacing_scale: f32::NAN,
                jitter: f32::INFINITY,
            },
            ..BrushConfig::default()
        };
        let default_brush = BrushConfig {
            tool: ToolKind::WatercolorRound,
            size_px: 64.0,
            ..BrushConfig::default()
        };
        assert_eq!(
            emitter_ro.dab_spacing(0.75, PointerKind::Pen, &nan_dyn_brush, 0.18),
            emitter_ro.dab_spacing(0.75, PointerKind::Pen, &default_brush, 0.18)
        );

        // 2. flow scales water_amount and pigment_load cleanly (preserving default flow = 1.0 identically).
        let mut emitter = BrushTipEmitter::default();
        let pt = sample_pt(0.7, FRAC_PI_2, 0.3, PointerKind::Pen);
        let base_wet = BrushConfig {
            tool: ToolKind::WatercolorRound,
            size_px: 48.0,
            water: 0.80,
            load: 0.60,
            ..BrushConfig::default()
        };
        let dab_full = emitter.emit(&pt, &base_wet);
        assert_eq!(dab_full.water_amount, 0.80);
        assert_eq!(dab_full.pigment_load, 0.60);

        let low_flow_wet = BrushConfig {
            dynamics: BrushDynamics {
                flow: 0.40,
                ..BrushDynamics::default()
            },
            ..base_wet
        };
        let dab_low = emitter.emit(&pt, &low_flow_wet);
        assert!((dab_low.water_amount - 0.32).abs() < 1e-6);
        assert!((dab_low.pigment_load - 0.24).abs() < 1e-6);

        let dry_low_flow = BrushConfig {
            tool: ToolKind::Graphite6B,
            dynamics: BrushDynamics {
                flow: 0.50,
                ..BrushDynamics::default()
            },
            ..BrushConfig::default()
        };
        let dab_dry = emitter.emit(&pt, &dry_low_flow);
        assert_eq!(dab_dry.water_amount, 0.0);
        assert!(
            (dab_dry.pigment_load - ToolKind::Graphite6B.profile().default_load * 0.50).abs()
                < 1e-6
        );

        let eraser_low_flow = BrushConfig {
            tool: ToolKind::KneadedEraser,
            dynamics: BrushDynamics {
                flow: 0.30,
                ..BrushDynamics::default()
            },
            ..BrushConfig::default()
        };
        let dab_eraser = emitter.emit(&pt, &eraser_low_flow);
        assert_eq!(dab_eraser.water_amount, 0.0);
        assert_eq!(dab_eraser.pigment_load, 0.0);

        // 3. Deterministic golden-ratio organic jitter stays within exact bounds & radius floors.
        for jitter in [0.45f32, 1.0] {
            let jitter_brush = BrushConfig {
                tool: ToolKind::WatercolorFilbert,
                size_px: 56.0,
                dynamics: BrushDynamics {
                    jitter,
                    ..BrushDynamics::default()
                },
                ..BrushConfig::default()
            };
            let clean_brush = BrushConfig {
                dynamics: BrushDynamics::default(),
                ..jitter_brush
            };

            let mut e_clean = BrushTipEmitter::default();
            let mut e_a = BrushTipEmitter::default();
            let mut e_b = BrushTipEmitter::default();

            let base_r = e_clean.base_radius(
                e_clean.effective_pressure(0.7, PointerKind::Pen),
                &clean_brush,
            );
            let max_pos_offset = 0.24 * base_r * jitter;
            let mut saw_pos_diff = false;
            let mut saw_rad_diff = false;
            let mut saw_ang_diff = false;

            for _ in 0..64 {
                let d_base = e_clean.emit(&pt, &clean_brush);
                let d_a = e_a.emit(&pt, &jitter_brush);
                let d_b = e_b.emit(&pt, &jitter_brush);
                assert_eq!(d_a, d_b, "jitter must be strictly deterministic");
                assert_dab_strictly_finite(&d_a, "jitter bounds");

                let pos_err = (d_a.pos[0] - d_base.pos[0]).hypot(d_a.pos[1] - d_base.pos[1]);
                assert!(
                    pos_err <= max_pos_offset + 1e-4,
                    "jitter pos offset {pos_err} exceeded bound {max_pos_offset}"
                );
                if pos_err > 1e-3 {
                    saw_pos_diff = true;
                }

                assert!(d_a.radius_major >= 0.65);
                assert!(d_a.radius_minor >= 0.50);
                assert!(d_a.radius_minor <= d_a.radius_major);
                let rel_maj = (d_a.radius_major / d_base.radius_major - 1.0).abs();
                let rel_min = (d_a.radius_minor / d_base.radius_minor - 1.0).abs();
                assert!(
                    rel_maj <= 0.16 * jitter + 1e-4 && rel_min <= 0.16 * jitter + 1e-4,
                    "jitter radius scale exceeded ±16%*jitter: maj={rel_maj}, min={rel_min}"
                );
                if rel_maj > 1e-3 {
                    saw_rad_diff = true;
                }

                let ang_err = wrap_signed_pi(d_a.angle_rad - d_base.angle_rad).abs();
                assert!(
                    ang_err <= 0.42 * jitter + 1e-4,
                    "jitter angle offset {ang_err} exceeded ±0.42*jitter"
                );
                if ang_err > 1e-3 {
                    saw_ang_diff = true;
                }
            }
            assert!(saw_pos_diff && saw_rad_diff && saw_ang_diff);

            // Reset reproduces the exact same first jittered dab.
            let mut e_reset = BrushTipEmitter::default();
            let first = e_reset.emit(&pt, &jitter_brush);
            e_reset.emit(&pt, &jitter_brush);
            e_reset.reset();
            let after_reset = e_reset.emit(&pt, &jitter_brush);
            assert_eq!(first, after_reset);
        }

        // Tiny brushes with max jitter still strictly respect radius floors (>= 0.65 / >= 0.50).
        let mut floor_emitter = BrushTipEmitter::default();
        for tool in [
            ToolKind::DipPenInk,
            ToolKind::SumiCalligraphy,
            ToolKind::WatercolorLiner,
        ] {
            let tiny = BrushConfig {
                tool,
                size_px: 1.0,
                dynamics: BrushDynamics {
                    jitter: 1.0,
                    ..BrushDynamics::default()
                },
                ..BrushConfig::default()
            };
            let zero_p = sample_pt(0.0, FRAC_PI_2, 0.0, PointerKind::Pen);
            for _ in 0..32 {
                let d = floor_emitter.emit(&zero_p, &tiny);
                assert_dab_strictly_finite(&d, "tiny jitter floor");
                assert!(d.radius_major >= 0.65, "{tool:?} major={}", d.radius_major);
                assert!(d.radius_minor >= 0.50, "{tool:?} minor={}", d.radius_minor);
            }
        }
    }

    #[test]
    fn watercolor_fan_exhibits_angular_inertia_reset_and_pressure_splay() {
        use crate::one_euro::wrap_signed_pi;
        use core::f32::consts::PI;
        use engine_core::BrushDynamics;

        let mut emitter = BrushTipEmitter::default();
        let fan_brush = BrushConfig {
            tool: ToolKind::WatercolorFan,
            size_px: 100.0,
            water: 0.48,
            load: 0.78,
            ..BrushConfig::default()
        };

        // 1. Pressure splay: 0.38 at zero pressure -> 1.06 at full pressure, aspect >= 3.5 always.
        let r0 = emitter.base_radius(0.0, &fan_brush);
        let r1 = emitter.base_radius(1.0, &fan_brush);
        assert!((r0 - 50.0 * 0.38).abs() < 1e-4);
        assert!((r1 - 50.0 * 1.06).abs() < 1e-4);
        assert!(
            r1 > r0 * 2.7,
            "pressing down should splay fan bristles organically"
        );

        for size_px in [4.0f32, 22.0, 92.0, 300.0] {
            let b = BrushConfig {
                size_px,
                dynamics: BrushDynamics {
                    jitter: 1.0,
                    ..BrushDynamics::default()
                },
                ..fan_brush
            };
            for p in [0.0f32, 0.25, 0.5, 0.75, 1.0] {
                for alt in [0.0f32, FRAC_PI_4, FRAC_PI_2] {
                    let d = emitter.emit(&sample_pt(p, alt, 0.2, PointerKind::Pen), &b);
                    assert_dab_strictly_finite(&d, "fan pressure splay");
                    assert!(
                        d.radius_major / d.radius_minor >= 3.5,
                        "Fan aspect < 3.5 at size={size_px}, p={p}, alt={alt}: {}/{}",
                        d.radius_major,
                        d.radius_minor
                    );
                }
            }
        }

        // 2. Angular inertia through a sharp 90° curve: lerp_angle(prev, target, 0.36).
        emitter.reset();
        let mut p_start = sample_pt(0.7, FRAC_PI_2, 0.0, PointerKind::Pen);
        p_start.tangent = Vec2::X; // upright perp = PI/2
        p_start.is_start = true;
        let d0 = emitter.emit(&p_start, &fan_brush);
        assert!(wrap_signed_pi(d0.angle_rad - FRAC_PI_2).abs() < 1e-4);

        let mut p_turn = sample_pt(0.7, FRAC_PI_2, 0.0, PointerKind::Pen);
        p_turn.tangent = Vec2::Y; // upright perp = PI
        p_turn.is_start = false;
        let d1 = emitter.emit(&p_turn, &fan_brush);
        let expected_d1 = lerp_angle(FRAC_PI_2, PI, 0.36);
        assert!(
            wrap_signed_pi(d1.angle_rad - expected_d1).abs() < 1e-4,
            "Fan inertia step 1 expected {expected_d1}, got {}",
            d1.angle_rad
        );
        let d2 = emitter.emit(&p_turn, &fan_brush);
        let expected_d2 = lerp_angle(expected_d1, PI, 0.36);
        assert!(
            wrap_signed_pi(d2.angle_rad - expected_d2).abs() < 1e-4,
            "Fan inertia step 2 expected {expected_d2}, got {}",
            d2.angle_rad
        );

        let mut last_ang = d2.angle_rad;
        for _ in 0..12 {
            last_ang = emitter.emit(&p_turn, &fan_brush).angle_rad;
        }
        assert!(
            wrap_signed_pi(last_ang - PI).abs() < 0.01,
            "Fan should converge smoothly to PI after curve, got {last_ang}"
        );

        // 3. Reset on pt.is_start AND on emitter.reset() eliminates inertia carry-over.
        let mut fresh_start = sample_pt(0.7, FRAC_PI_2, 0.0, PointerKind::Pen);
        fresh_start.tangent = Vec2::X;
        fresh_start.is_start = true;
        let d_fresh = emitter.emit(&fresh_start, &fan_brush);
        assert!(wrap_signed_pi(d_fresh.angle_rad - FRAC_PI_2).abs() < 1e-4);

        emitter.reset();
        let mut after_reset = sample_pt(0.7, FRAC_PI_2, 0.0, PointerKind::Pen);
        after_reset.tangent = Vec2::Y;
        after_reset.is_start = false;
        let d_after_reset = emitter.emit(&after_reset, &fan_brush);
        assert!(wrap_signed_pi(d_after_reset.angle_rad - PI).abs() < 1e-4);
    }

    #[test]
    fn flat_and_filbert_propagate_stylus_azimuth_and_barrel_rotation() {
        use core::f32::consts::PI;

        use crate::one_euro::wrap_signed_pi;

        let mut emitter = BrushTipEmitter::default();
        for tool in [ToolKind::WatercolorFlat, ToolKind::WatercolorFilbert] {
            let brush = BrushConfig {
                tool,
                size_px: 64.0,
                ..BrushConfig::default()
            };
            // Tilted stylus with arbitrary azimuths must orient the dab footprint directly along
            // `azimuth + barrel_rotation`, independent of horizontal stroke tangent.
            for &az in &[0.0f32, FRAC_PI_4, FRAC_PI_2, PI, 4.7] {
                let mut pt = sample_pt(0.7, FRAC_PI_4, az, PointerKind::Pen);
                pt.tangent = Vec2::X;
                pt.barrel_rotation = 0.35;
                let dab = emitter.emit(&pt, &brush);
                let expected = wrap_angle_tau(az + 0.35);
                assert!(
                    wrap_signed_pi(dab.angle_rad - expected).abs() < 1e-4,
                    "{tool:?} tilted azimuth={az} expected {expected}, got {}",
                    dab.angle_rad
                );
            }
            // Upright barrel rotation also rotates both Flat and Filbert cleanly.
            let mut upright = sample_pt(0.7, FRAC_PI_2, 0.0, PointerKind::Pen);
            upright.tangent = Vec2::X;
            upright.barrel_rotation = 0.62;
            let dab_up = emitter.emit(&upright, &brush);
            assert!(
                wrap_signed_pi(dab_up.angle_rad - 0.62).abs() < 1e-4,
                "{tool:?} upright barrel_rotation expected 0.62, got {}",
                dab_up.angle_rad
            );
        }
    }
}
