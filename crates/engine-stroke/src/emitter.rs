//! Deformable 10-tool studio brush & dry-media tip emitter translating resampled spline points
//! into GPU-ready 64-byte [`FootprintDab`]s.

use core::f32::consts::FRAC_PI_2;

use engine_core::{BrushConfig, ToolKind};

use crate::one_euro::wrap_angle_tau;
use crate::smoothing::{lerp_angle, ResampledPoint};
use crate::{
    FootprintDab, PointerKind, PressureCurve, PressureCurvePreset, PressureSpline,
    DAB_FLAG_CHARCOAL, DAB_FLAG_CHISEL_FLAT, DAB_FLAG_DIP_PEN, DAB_FLAG_DRY_BRISTLE,
    DAB_FLAG_DRY_MEDIA, DAB_FLAG_ERASE_GRAPHITE, DAB_FLAG_FAN_BRISTLES, DAB_FLAG_FILBERT,
    DAB_FLAG_GOUACHE_BODY, DAB_FLAG_LIFTING, DAB_FLAG_SPLATTER, DAB_FLAG_STROKE_END,
    DAB_FLAG_STROKE_START, DAB_FLAG_SUMI_INK,
};

const GOLDEN_RATIO_CONJUGATE: f64 = 0.618_033_988_749_894_9;

/// Stateful emitter producing deformable GPU [`FootprintDab`]s from resampled spline points.
#[derive(Clone, Debug)]
pub struct BrushTipEmitter {
    pressure_curve: PressureCurve,
    dab_index: u64,
}

impl Default for BrushTipEmitter {
    fn default() -> Self {
        Self::new(PressureCurve::default())
    }
}

impl BrushTipEmitter {
    pub fn new(pressure_curve: PressureCurve) -> Self {
        Self {
            pressure_curve,
            dab_index: 0,
        }
    }

    pub fn pressure_curve(&self) -> PressureCurve {
        self.pressure_curve
    }

    pub fn set_pressure_preset(&mut self, preset: PressureCurvePreset) {
        self.pressure_curve = PressureCurve::new(preset);
    }

    pub fn set_pressure_spline(&mut self, spline: PressureSpline) {
        self.pressure_curve = PressureCurve::from_spline(spline);
    }

    pub fn reset(&mut self) {
        self.dab_index = 0;
    }

    /// Resolve effective pressure in `[0.0, 1.0]` for a pointer device.
    #[inline]
    pub fn effective_pressure(&self, raw_pressure: f32, pointer_kind: PointerKind) -> f32 {
        if matches!(pointer_kind, PointerKind::Mouse | PointerKind::Trackpad) {
            0.75
        } else {
            self.pressure_curve.eval(raw_pressure)
        }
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
            } else {
                ToolKind::AbsorbentSponge
            }
        } else {
            brush_tool
        }
    }

    #[inline]
    fn base_radius_for_tool(effective_pressure: f32, size_px: f32, tool: ToolKind) -> f32 {
        let p = effective_pressure.clamp(0.0, 1.0);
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
                let nominal = (size_px * 0.5).max(4.0);
                nominal * (0.52 + 0.48 * p)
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
        let r = Self::base_radius_for_tool(p, brush.size_px, effective_tool);
        let tool_ratio = (spacing_ratio * (profile.spacing_ratio / 0.18)).clamp(0.05, 1.0);
        let min_step = match effective_tool {
            ToolKind::WatercolorLiner
            | ToolKind::DipPenInk
            | ToolKind::Graphite2H
            | ToolKind::Graphite2B => 0.75,
            ToolKind::WatercolorSplatter => 10.0,
            _ => 1.5,
        };
        (r * tool_ratio).max(min_step)
    }

    /// Emit one deformable [`FootprintDab`] from a resampled spline point and active [`BrushConfig`].
    pub fn emit(&mut self, pt: &ResampledPoint, brush: &BrushConfig) -> FootprintDab {
        let effective_tool = Self::resolve_effective_tool(brush.tool, pt.pointer_kind);
        let profile = effective_tool.profile();

        let pressure = self.effective_pressure(pt.pressure, pt.pointer_kind);
        let base_r = Self::base_radius_for_tool(pressure, brush.size_px, effective_tool);

        // Tilt factor: 0.0 when vertical (altitude = π/2), 1.0 when flat (altitude = 0).
        let altitude = pt.altitude.clamp(0.0, FRAC_PI_2);
        let tilt_factor = (1.0 - (altitude / FRAC_PI_2)).clamp(0.0, 1.0);

        let (radius_major, radius_minor) = match effective_tool {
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
            ToolKind::WatercolorLiner | ToolKind::DipPenInk => {
                // Fine responsive calligraphic rigger / steel nib preserving sharp point.
                let major = base_r * (1.0 + 0.35 * tilt_factor);
                let minor = base_r * (1.0 - 0.18 * tilt_factor).max(0.55);
                (major, minor)
            }
            ToolKind::WatercolorFilbert => {
                let major = base_r * (1.15 + 0.42 * tilt_factor);
                let minor = (base_r / profile.base_aspect).max(2.0) * (1.05 - 0.12 * tilt_factor);
                (major, minor)
            }
            ToolKind::WatercolorFan => {
                let major = base_r * (1.35 + 0.30 * tilt_factor);
                let minor = (base_r / profile.base_aspect).max(2.2);
                (major, minor)
            }
            ToolKind::WatercolorDryBristle => {
                let major = base_r * (1.22 + 0.45 * tilt_factor);
                let minor = (base_r / profile.base_aspect).max(2.2);
                (major, minor)
            }
            ToolKind::WatercolorSplatter => {
                let r = (base_r * 0.24).clamp(2.2, 22.0);
                (r * 1.08, r * 0.94)
            }
            ToolKind::GouacheOpaque => {
                let major = base_r * (1.08 + 0.36 * tilt_factor);
                let minor = base_r * (0.86 - 0.12 * tilt_factor).max(0.55);
                (major, minor)
            }
            ToolKind::SumiCalligraphy => {
                let major = base_r * (1.12 + 0.52 * tilt_factor);
                let minor = base_r * (0.94 - 0.22 * tilt_factor).max(0.42);
                (major, minor)
            }
            ToolKind::AbsorbentSponge | ToolKind::KneadedEraser => {
                let major = base_r * (1.12 + 0.32 * tilt_factor);
                let minor = base_r * (0.96 - 0.14 * tilt_factor).max(0.55);
                (major, minor)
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

        // Smoothly orient along stroke tangent when upright, transitioning to stylus azimuth
        // plus integer-periodic barrel rotation (0.0 when unsupported) as tilt increases.
        let tangent_angle = if pt.tangent.length_squared() > 1e-6 {
            wrap_angle_tau(pt.tangent.y.atan2(pt.tangent.x))
        } else {
            wrap_angle_tau(pt.azimuth)
        };
        let upright_angle = if effective_tool == ToolKind::WatercolorFlat {
            wrap_angle_tau(tangent_angle + pt.barrel_rotation)
        } else {
            tangent_angle
        };
        let stylus_angle = wrap_angle_tau(pt.azimuth + pt.barrel_rotation);
        let tilt_blend = ((tilt_factor - 0.05) / 0.15).clamp(0.0, 1.0);
        let angle_rad = lerp_angle(upright_angle, stylus_angle, tilt_blend);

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

        let water_amount = match effective_tool {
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
            | ToolKind::DipPenInk => brush.water.clamp(0.0, 1.0),
            ToolKind::WaterBrush => brush.water.clamp(0.0, 1.0).max(0.45),
            ToolKind::AbsorbentSponge
            | ToolKind::Graphite2H
            | ToolKind::Graphite2B
            | ToolKind::Graphite6B
            | ToolKind::WillowCharcoal
            | ToolKind::KneadedEraser => 0.0,
        };
        let pigment_load = match effective_tool {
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
            | ToolKind::DipPenInk => brush.load.clamp(0.0, 1.0),
            ToolKind::Graphite2H
            | ToolKind::Graphite2B
            | ToolKind::Graphite6B
            | ToolKind::WillowCharcoal => profile.default_load,
            ToolKind::WaterBrush | ToolKind::AbsorbentSponge | ToolKind::KneadedEraser => 0.0,
        };

        self.dab_index = self.dab_index.wrapping_add(1);
        let bristle_seed = ((self.dab_index as f64) * GOLDEN_RATIO_CONJUGATE).fract() as f32;
        let tool_param = if effective_tool.is_dry_media() {
            profile.burnish_rate
        } else {
            profile.reservoir_capacity
        };
        let dominant_slot = brush.recipe.dominant_slot();
        let pigment_slot = if dominant_slot >= 14 && brush.recipe.slots[dominant_slot] > 0.0 {
            dominant_slot as u32
        } else {
            brush.pigment.as_index() as u32
        };

        FootprintDab {
            pos: [pt.pos.x, pt.pos.y],
            vel: [pt.vel.x, pt.vel.y],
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

        let spread_r = (brush.size_px * 0.55).max(14.0);
        out.push(primary);

        let drop_count = 4 + ((self.dab_index % 4) as usize);
        for i in 0..drop_count {
            let h1 = (((self.dab_index.wrapping_mul(2654435761) ^ ((i as u64 + 1) * 2246822519))
                & 0xFFFF) as f32)
                / 65535.0;
            let h2 = (((self.dab_index.wrapping_mul(3266489917) ^ ((i as u64 + 3) * 668265263))
                & 0xFFFF) as f32)
                / 65535.0;
            let h3 = (((self.dab_index.wrapping_mul(374761393) ^ ((i as u64 + 7) * 1274126177))
                & 0xFFFF) as f32)
                / 65535.0;

            let theta = h1 * core::f32::consts::TAU;
            let dist = spread_r * (0.18 + 0.85 * h2.sqrt());
            let dr = (primary.radius_major * (0.28 + 0.92 * h3 * h3)).clamp(1.8, 20.0);
            let mut drop = primary;
            drop.pos = [pt.pos.x + theta.cos() * dist, pt.pos.y + theta.sin() * dist];
            drop.radius_major = dr * (1.0 + 0.22 * h1);
            drop.radius_minor = dr * (0.85 + 0.15 * h2);
            drop.angle_rad = theta;
            drop.flags &= !(DAB_FLAG_STROKE_START | DAB_FLAG_STROKE_END);
            drop.bristle_seed = (primary.bristle_seed + (i as f32 + 1.0) * 0.173).fract();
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
}
