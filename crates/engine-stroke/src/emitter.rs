//! Deformable watercolor brush tip emitter translating resampled spline points
//! into GPU-ready 64-byte [`FootprintDab`]s.

use core::f32::consts::FRAC_PI_2;

use engine_core::{BrushConfig, ToolKind};

use crate::one_euro::wrap_angle_tau;
use crate::smoothing::{lerp_angle, ResampledPoint};
use crate::{
    FootprintDab, PointerKind, PressureCurve, PressureCurvePreset, PressureSpline,
    DAB_FLAG_CHISEL_FLAT, DAB_FLAG_DRY_MEDIA, DAB_FLAG_ERASE_GRAPHITE, DAB_FLAG_LIFTING,
    DAB_FLAG_STROKE_END, DAB_FLAG_STROKE_START,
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
        let nominal = (brush.size_px * 0.5).max(2.0);
        // Scale smoothly from fine tip (26% at zero pressure) to full belly (100% at full pressure).
        nominal * (0.26 + 0.74 * effective_pressure.clamp(0.0, 1.0))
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
        let p = self.effective_pressure(raw_pressure, pointer_kind);
        let r = self.base_radius(p, brush);
        (r * spacing_ratio.clamp(0.05, 1.0)).max(1.5)
    }

    /// Emit one deformable [`FootprintDab`] from a resampled spline point and active [`BrushConfig`].
    pub fn emit(&mut self, pt: &ResampledPoint, brush: &BrushConfig) -> FootprintDab {
        let is_eraser = pt.pointer_kind == PointerKind::Eraser;
        let effective_tool = if is_eraser {
            if brush.tool.is_dry_media() {
                ToolKind::KneadedEraser
            } else {
                ToolKind::AbsorbentSponge
            }
        } else {
            brush.tool
        };
        let profile = effective_tool.profile();

        let pressure = self.effective_pressure(pt.pressure, pt.pointer_kind);
        let base_r = self.base_radius(pressure, brush);

        // Tilt factor: 0.0 when vertical (altitude = π/2), 1.0 when flat (altitude = 0).
        let altitude = pt.altitude.clamp(0.0, FRAC_PI_2);
        let tilt_factor = (1.0 - (altitude / FRAC_PI_2)).clamp(0.0, 1.0);

        let (radius_major, radius_minor) = match effective_tool {
            ToolKind::WatercolorFlat => {
                let major = base_r * (1.25 + 0.35 * tilt_factor);
                let minor = (base_r / profile.base_aspect).max(1.8);
                (major, minor)
            }
            ToolKind::Graphite2H | ToolKind::Graphite2B | ToolKind::Graphite6B => {
                // Fine point upright -> wide side-shading ellipse when tilted (< 45°)
                let side_shade = ((tilt_factor - 0.35) / 0.65).clamp(0.0, 1.0);
                let major = base_r * (1.0 + 2.2 * side_shade);
                let minor = base_r * (0.75 + 0.55 * side_shade);
                (major, minor)
            }
            _ => {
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
        let stylus_angle = wrap_angle_tau(pt.azimuth + pt.barrel_rotation);
        let tilt_blend = ((tilt_factor - 0.05) / 0.15).clamp(0.0, 1.0);
        let angle_rad = lerp_angle(tangent_angle, stylus_angle, tilt_blend);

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

        let water_amount = match effective_tool {
            ToolKind::WatercolorRound
            | ToolKind::WatercolorMop
            | ToolKind::WatercolorFlat
            | ToolKind::WatercolorLiner => brush.water.clamp(0.0, 1.0),
            ToolKind::WaterBrush => brush.water.clamp(0.0, 1.0).max(0.45),
            ToolKind::AbsorbentSponge
            | ToolKind::Graphite2H
            | ToolKind::Graphite2B
            | ToolKind::Graphite6B
            | ToolKind::KneadedEraser => 0.0,
        };
        let pigment_load = match effective_tool {
            ToolKind::WatercolorRound
            | ToolKind::WatercolorMop
            | ToolKind::WatercolorFlat
            | ToolKind::WatercolorLiner => brush.load.clamp(0.0, 1.0),
            ToolKind::Graphite2H | ToolKind::Graphite2B | ToolKind::Graphite6B => {
                profile.default_load
            }
            ToolKind::WaterBrush | ToolKind::AbsorbentSponge | ToolKind::KneadedEraser => 0.0,
        };

        self.dab_index = self.dab_index.wrapping_add(1);
        let bristle_seed = ((self.dab_index as f64) * GOLDEN_RATIO_CONJUGATE).fract() as f32;
        let tool_param = if effective_tool.is_dry_media() {
            profile.burnish_rate
        } else {
            profile.reservoir_capacity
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
            pigment_slot: brush.pigment.as_index() as u32,
            tool_kind: effective_tool as u32,
            flags,
            tilt_factor,
            bristle_seed,
            tool_param,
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
}
