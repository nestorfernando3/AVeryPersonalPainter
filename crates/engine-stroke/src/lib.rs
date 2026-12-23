//! CPU stroke processing pipeline:
//! - 1€ Filter adaptive smoothing (position, pressure, altitude, circular-safe azimuth/barrel)
//! - Smooth mode with circular angular mean for azimuth / barrel_rotation
//! - `kurbo` Centripetal Catmull-Rom spline reconstruction resampled strictly by arc length
//! - `BrushTipEmitter` producing GPU-ready deformable 64-byte footprint dabs

#![cfg_attr(not(test), deny(clippy::unwrap_used))]

pub mod emitter;
pub mod one_euro;
pub mod smoothing;
pub mod symmetry;

use core::f32::consts::FRAC_PI_2;

use bytemuck::{Pod, Zeroable};
use engine_core::BrushConfig;
use glam::Vec2;

pub use emitter::BrushTipEmitter;
pub use one_euro::{
    smoothing_factor, wrap_angle_tau, wrap_signed_pi, CircularOneEuroFilter, OneEuroFilter,
    OneEuroFilter2D, StrokeOneEuroBank,
};
pub use symmetry::StrokeSymmetry;

pub use smoothing::{
    centripetal_catmull_rom_segment, circular_mean, lerp_angle, weighted_circular_mean,
    CatmullRomArcResampler, CircularWindowSmoother, FilteredControlPoint, ResampledPoint,
};

/// Phase of an incoming stylus/mouse sample.
#[repr(u8)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum StrokePhase {
    #[default]
    Down = 0,
    Move = 1,
    Up = 2,
    Hover = 3,
    Cancel = 4,
}

impl StrokePhase {
    pub fn from_u8(v: u8) -> Self {
        match v {
            0 => Self::Down,
            1 => Self::Move,
            2 => Self::Up,
            3 => Self::Hover,
            _ => Self::Cancel,
        }
    }
}

/// Physical pointer device class reported by AppKit.
#[repr(u8)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum PointerKind {
    #[default]
    Pen = 0,
    Eraser = 1,
    Mouse = 2,
    Trackpad = 3,
}

impl PointerKind {
    pub fn from_u8(v: u8) -> Self {
        match v {
            0 => Self::Pen,
            1 => Self::Eraser,
            2 => Self::Mouse,
            _ => Self::Trackpad,
        }
    }
}

/// Normalized input sample in canvas coordinates (mirrors `StrokeSampleC`).
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct StrokeSample {
    pub x: f32,
    pub y: f32,
    pub pressure: f32,
    pub altitude: f32,
    pub azimuth: f32,
    pub barrel_rotation: f32,
    pub time_sec: f64,
    pub phase: StrokePhase,
    pub pointer_kind: PointerKind,
    pub buttons_mask: u16,
}

/// Two discrete v1 stabilization modes (Issue #13).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum StabilizationMode {
    /// Direct mode: low-latency adaptive 1€ Filter.
    #[default]
    DirectOneEuro = 0,
    /// Smooth mode: sliding window with circular angular mean + Centripetal Catmull-Rom.
    SmoothCircular = 1,
}

impl StabilizationMode {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::SmoothCircular,
            _ => Self::DirectOneEuro,
        }
    }
}

/// Three global pressure curve presets (Issue #13).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum PressureCurvePreset {
    Soft = 0,
    #[default]
    Balanced = 1,
    Firm = 2,
}

impl PressureCurvePreset {
    pub fn from_u32(v: u32) -> Self {
        match v {
            0 => Self::Soft,
            2 => Self::Firm,
            _ => Self::Balanced,
        }
    }
}

/// Monotone custom pressure spline control points (`(p1_x, p1_y)`, `(p2_x, p2_y)`) + deadzone.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct PressureSpline {
    pub p1_x: f32,
    pub p1_y: f32,
    pub p2_x: f32,
    pub p2_y: f32,
    pub deadzone: f32,
}

impl Default for PressureSpline {
    fn default() -> Self {
        Self::from_preset(PressureCurvePreset::Balanced)
    }
}

impl PressureSpline {
    pub const fn from_preset(preset: PressureCurvePreset) -> Self {
        match preset {
            PressureCurvePreset::Soft => Self {
                p1_x: 0.25,
                p1_y: 0.37,
                p2_x: 0.65,
                p2_y: 0.78,
                deadzone: 0.02,
            },
            PressureCurvePreset::Balanced => Self {
                p1_x: 0.33,
                p1_y: 0.33,
                p2_x: 0.66,
                p2_y: 0.66,
                deadzone: 0.02,
            },
            PressureCurvePreset::Firm => Self {
                p1_x: 0.42,
                p1_y: 0.24,
                p2_x: 0.76,
                p2_y: 0.62,
                deadzone: 0.02,
            },
        }
    }
}

/// Monotone pressure transfer curve with anti-ghosting deadzone and optional custom spline.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct PressureCurve {
    pub preset: PressureCurvePreset,
    pub deadzone: f32,
    pub custom_spline: Option<PressureSpline>,
}

impl Default for PressureCurve {
    fn default() -> Self {
        Self {
            preset: PressureCurvePreset::Balanced,
            deadzone: 0.02,
            custom_spline: None,
        }
    }
}

impl PressureCurve {
    pub fn new(preset: PressureCurvePreset) -> Self {
        Self {
            preset,
            deadzone: 0.02,
            custom_spline: None,
        }
    }

    pub fn from_spline(spline: PressureSpline) -> Self {
        let sanitize = |v: f32, fallback: f32| if v.is_finite() { v } else { fallback };
        let deadzone = sanitize(spline.deadzone, 0.02).clamp(0.0, 0.20);
        let p1_x = sanitize(spline.p1_x, 0.33).clamp(0.02, 0.90);
        let p2_x = sanitize(spline.p2_x, 0.66).clamp(p1_x + 0.02, 0.98);
        let p1_y = sanitize(spline.p1_y, 0.33).clamp(0.0, 1.0);
        let p2_y = sanitize(spline.p2_y, 0.66).clamp(p1_y, 1.0);
        Self {
            preset: PressureCurvePreset::Balanced,
            deadzone,
            custom_spline: Some(PressureSpline {
                p1_x,
                p1_y,
                p2_x,
                p2_y,
                deadzone,
            }),
        }
    }

    /// Evaluate the pressure transfer curve on an already-normalized input `norm ∈ [0.0, 1.0]`
    /// (post-deadzone). Used both by [`Self::eval`] and to precompute the 256-entry LUT in
    /// [`BrushTipEmitter`].
    #[inline]
    pub(crate) fn eval_normalized(&self, norm: f32) -> f32 {
        if norm <= 0.0 {
            return 0.0;
        }
        if norm >= 1.0 {
            return 1.0;
        }
        if let Some(sp) = self.custom_spline {
            // Monotone piecewise cubic Bezier evaluation y(x) in f64 by 24-step binary search on t in [0, 1].
            let sanitize = |v: f32, fallback: f32| if v.is_finite() { v } else { fallback };
            let x1 = sanitize(sp.p1_x, 0.33).clamp(0.02, 0.90) as f64;
            let x2 = sanitize(sp.p2_x, 0.66).clamp((x1 as f32) + 0.02, 0.98) as f64;
            let y1 = sanitize(sp.p1_y, 0.33).clamp(0.0, 1.0) as f64;
            // Enforce y2 >= y1 so every Bernstein slope term is non-negative and y(x) is strictly monotone.
            let y2 = sanitize(sp.p2_y, 0.66).clamp(y1 as f32, 1.0) as f64;
            let target_x = norm as f64;
            let mut lo = 0.0f64;
            let mut hi = 1.0f64;
            for _ in 0..24 {
                let t = 0.5 * (lo + hi);
                let mt = 1.0 - t;
                let x = 3.0 * mt * mt * t * x1 + 3.0 * mt * t * t * x2 + t * t * t;
                if x < target_x {
                    lo = t;
                } else {
                    hi = t;
                }
            }
            let t = 0.5 * (lo + hi);
            let mt = 1.0 - t;
            let y = 3.0 * mt * mt * t * y1 + 3.0 * mt * t * t * y2 + t * t * t;
            return (y as f32).clamp(0.0, 1.0);
        }
        match self.preset {
            PressureCurvePreset::Soft => norm.powf(0.72),
            PressureCurvePreset::Balanced => norm,
            PressureCurvePreset::Firm => norm.powf(1.42),
        }
    }

    pub fn eval(&self, raw: f32) -> f32 {
        if !raw.is_finite() {
            return 0.0;
        }
        let dz = if self.deadzone.is_finite() {
            self.deadzone.clamp(0.0, 0.20)
        } else {
            0.02
        };
        let p = raw.clamp(0.0, 1.0);
        if p <= dz {
            return 0.0;
        }
        let denom = (1.0 - dz).max(1e-5);
        let norm = ((p - dz) / denom).clamp(0.0, 1.0);
        self.eval_normalized(norm)
    }
}

/// GPU-ready deformable brush footprint dab (64 bytes, 16-byte aligned).
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq, Pod, Zeroable)]
pub struct FootprintDab {
    pub pos: [f32; 2],
    pub vel: [f32; 2],
    pub radius_major: f32,
    pub radius_minor: f32,
    pub angle_rad: f32,
    pub pressure: f32,
    pub water_amount: f32,
    pub pigment_load: f32,
    pub pigment_slot: u32,
    pub tool_kind: u32,
    /// Bitmask of `DAB_FLAG_*` bits (`STROKE_START`, `STROKE_END`, `LIFTING`, `DRY_MEDIA`,
    /// `ERASE_GRAPHITE`, `CHISEL_FLAT`, `FILBERT`, `FAN_BRISTLES`, `DRY_BRISTLE`, `SPLATTER`,
    /// `GOUACHE_BODY`, `SUMI_INK`, `DIP_PEN`, `CHARCOAL`, `MASK_APPLY`, `MASK_REMOVE`).
    pub flags: u32,
    pub tilt_factor: f32,
    pub bristle_seed: f32,
    /// Tool-specific physical scalar (hardness/burnish for graphite, reservoir scale for watercolor).
    pub tool_param: f32,
}

const _: () = assert!(core::mem::size_of::<FootprintDab>() == 64);

pub const DAB_FLAG_STROKE_START: u32 = 1 << 0;
pub const DAB_FLAG_STROKE_END: u32 = 1 << 1;
pub const DAB_FLAG_LIFTING: u32 = 1 << 2;
pub const DAB_FLAG_DRY_MEDIA: u32 = 1 << 3;
pub const DAB_FLAG_ERASE_GRAPHITE: u32 = 1 << 4;
pub const DAB_FLAG_CHISEL_FLAT: u32 = 1 << 5;
pub const DAB_FLAG_FILBERT: u32 = 1 << 6;
pub const DAB_FLAG_FAN_BRISTLES: u32 = 1 << 7;
pub const DAB_FLAG_DRY_BRISTLE: u32 = 1 << 8;
pub const DAB_FLAG_SPLATTER: u32 = 1 << 9;
pub const DAB_FLAG_GOUACHE_BODY: u32 = 1 << 10;
pub const DAB_FLAG_SUMI_INK: u32 = 1 << 11;
pub const DAB_FLAG_DIP_PEN: u32 = 1 << 12;
pub const DAB_FLAG_CHARCOAL: u32 = 1 << 13;
/// Masking-fluid dab: write reserve coverage into the layer's `R8` mask channel (ADR-0009).
pub const DAB_FLAG_MASK_APPLY: u32 = 1 << 14;
/// Masking-fluid pickup dab: rub reserve coverage off the layer's mask channel (ADR-0009).
pub const DAB_FLAG_MASK_REMOVE: u32 = 1 << 15;
/// Symmetric copy of the previous dab: deposits from the reservoir without depleting it.
pub const DAB_FLAG_MIRRORED: u32 = 1 << 16;

/// Configuration for the CPU stroke pipeline.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct StrokePipelineConfig {
    pub stabilization: StabilizationMode,
    pub pressure_preset: PressureCurvePreset,
    /// Arc-length spacing as fraction of nominal brush radius (e.g. `0.18`).
    pub dab_spacing_ratio: f32,
}

impl Default for StrokePipelineConfig {
    fn default() -> Self {
        Self {
            stabilization: StabilizationMode::DirectOneEuro,
            pressure_preset: PressureCurvePreset::Balanced,
            dab_spacing_ratio: 0.18,
        }
    }
}

/// Stateful CPU stroke pipeline implementing adaptive 1€ filtering (`DirectOneEuro`),
/// circular sliding-window averaging (`SmoothCircular`), `kurbo` Centripetal Catmull-Rom
/// arc-length resampling, and deformable [`BrushTipEmitter`].
#[derive(Clone, Debug)]
pub struct StrokePipeline {
    config: StrokePipelineConfig,
    one_euro: StrokeOneEuroBank,
    circular_window: CircularWindowSmoother,
    resampler: CatmullRomArcResampler,
    emitter: BrushTipEmitter,
    resampled_scratch: Vec<ResampledPoint>,
}

impl StrokePipeline {
    pub fn new(config: StrokePipelineConfig) -> Self {
        Self {
            emitter: BrushTipEmitter::new(PressureCurve::new(config.pressure_preset)),
            config,
            one_euro: StrokeOneEuroBank::default(),
            circular_window: CircularWindowSmoother::default(),
            resampler: CatmullRomArcResampler::new(),
            resampled_scratch: Vec::with_capacity(64),
        }
    }

    pub fn config(&self) -> StrokePipelineConfig {
        self.config
    }

    pub fn set_stabilization(&mut self, mode: StabilizationMode) {
        self.config.stabilization = mode;
    }

    pub fn set_pressure_preset(&mut self, preset: PressureCurvePreset) {
        self.config.pressure_preset = preset;
        self.emitter.set_pressure_preset(preset);
    }

    pub fn set_pressure_spline(&mut self, spline: PressureSpline) {
        self.emitter.set_pressure_spline(spline);
    }

    pub fn reset(&mut self) {
        self.one_euro.reset();
        self.circular_window.reset();
        self.resampler.reset();
        self.emitter.reset();
        self.resampled_scratch.clear();
    }

    fn reset_active_stroke(&mut self) {
        self.one_euro.reset();
        self.circular_window.reset();
        self.resampler.reset();
        self.emitter.reset_stroke_state();
        self.resampled_scratch.clear();
    }

    /// Process a batch of input samples into strictly arc-length resampled brush dabs.
    pub fn process_samples(
        &mut self,
        samples: &[StrokeSample],
        brush: &BrushConfig,
        out_dabs: &mut Vec<FootprintDab>,
    ) {
        for sample in samples {
            match sample.phase {
                StrokePhase::Hover => continue,
                StrokePhase::Cancel => {
                    self.reset_active_stroke();
                    continue;
                }
                StrokePhase::Down | StrokePhase::Move | StrokePhase::Up => {}
            }

            let effective_phase =
                if sample.phase == StrokePhase::Move && !self.resampler.is_active() {
                    StrokePhase::Down
                } else {
                    sample.phase
                };

            if effective_phase == StrokePhase::Down {
                self.reset_active_stroke();
            }

            let raw_pt = sanitize_sample(sample);
            let filtered = match self.config.stabilization {
                StabilizationMode::DirectOneEuro => {
                    let pos = self.one_euro.pos.filter(raw_pt.pos, raw_pt.time_sec);
                    let pressure = self
                        .one_euro
                        .pressure
                        .filter(raw_pt.pressure, raw_pt.time_sec)
                        .clamp(0.0, 1.0);
                    let altitude = self
                        .one_euro
                        .altitude
                        .filter(raw_pt.altitude, raw_pt.time_sec)
                        .clamp(0.0, FRAC_PI_2);
                    let azimuth = self
                        .one_euro
                        .azimuth
                        .filter(raw_pt.azimuth, raw_pt.time_sec);
                    let barrel_rotation = self
                        .one_euro
                        .barrel_rotation
                        .filter(raw_pt.barrel_rotation, raw_pt.time_sec);

                    FilteredControlPoint {
                        pos,
                        pressure,
                        altitude,
                        azimuth,
                        barrel_rotation,
                        time_sec: raw_pt.time_sec,
                        pointer_kind: raw_pt.pointer_kind,
                    }
                }
                StabilizationMode::SmoothCircular => {
                    self.circular_window.push(raw_pt, effective_phase)
                }
            };

            self.resampled_scratch.clear();
            let spacing_ratio = self.config.dab_spacing_ratio;
            let emitter_ref = &self.emitter;
            self.resampler.push_point(
                filtered,
                effective_phase,
                |p, kind| emitter_ref.dab_spacing(p, kind, brush, spacing_ratio),
                &mut self.resampled_scratch,
            );

            for pt in &self.resampled_scratch {
                self.emitter.emit_into(pt, brush, out_dabs);
            }

            if effective_phase == StrokePhase::Up {
                self.reset_active_stroke();
            }
        }
    }
}

#[inline]
fn sanitize_sample(s: &StrokeSample) -> FilteredControlPoint {
    const MAX_COORD: f32 = 1_000_000.0;
    FilteredControlPoint {
        pos: Vec2::new(
            if s.x.is_finite() {
                s.x.clamp(-MAX_COORD, MAX_COORD)
            } else {
                0.0
            },
            if s.y.is_finite() {
                s.y.clamp(-MAX_COORD, MAX_COORD)
            } else {
                0.0
            },
        ),
        pressure: if s.pressure.is_finite() {
            s.pressure.clamp(0.0, 1.0)
        } else {
            0.0
        },
        altitude: if s.altitude.is_finite() {
            s.altitude.clamp(0.0, FRAC_PI_2)
        } else {
            FRAC_PI_2
        },
        azimuth: wrap_angle_tau(s.azimuth),
        barrel_rotation: wrap_angle_tau(s.barrel_rotation),
        time_sec: if s.time_sec.is_finite() {
            s.time_sec
        } else {
            0.0
        },
        pointer_kind: s.pointer_kind,
    }
}

#[cfg(test)]
mod tests {
    use core::f32::consts::{FRAC_PI_4, TAU};

    use engine_core::ToolKind;

    use super::*;

    #[allow(clippy::too_many_arguments)]
    fn mk_sample(
        x: f32,
        y: f32,
        pressure: f32,
        altitude: f32,
        azimuth: f32,
        time_sec: f64,
        phase: StrokePhase,
        pointer_kind: PointerKind,
    ) -> StrokeSample {
        StrokeSample {
            x,
            y,
            pressure,
            altitude,
            azimuth,
            barrel_rotation: azimuth,
            time_sec,
            phase,
            pointer_kind,
            buttons_mask: 1,
        }
    }

    #[test]
    fn pipeline_direct_and_smooth_maintain_uniform_spacing_across_velocities() {
        let brush = BrushConfig {
            size_px: 48.0,
            ..BrushConfig::default()
        };

        for mode in [
            StabilizationMode::DirectOneEuro,
            StabilizationMode::SmoothCircular,
        ] {
            let run_sweep = |steps: usize, dt: f64| {
                let mut pipe = StrokePipeline::new(StrokePipelineConfig {
                    stabilization: mode,
                    pressure_preset: PressureCurvePreset::Balanced,
                    dab_spacing_ratio: 0.20,
                });
                let mut samples = Vec::with_capacity(steps + 1);
                for i in 0..=steps {
                    let t = i as f32 / steps as f32;
                    let x = 20.0 + 360.0 * t;
                    let y = 120.0 + 25.0 * (t * TAU).sin();
                    let phase = if i == 0 {
                        StrokePhase::Down
                    } else if i == steps {
                        StrokePhase::Up
                    } else {
                        StrokePhase::Move
                    };
                    samples.push(mk_sample(
                        x,
                        y,
                        0.75,
                        FRAC_PI_4,
                        0.3,
                        i as f64 * dt,
                        phase,
                        PointerKind::Pen,
                    ));
                }
                let mut dabs = Vec::new();
                pipe.process_samples(&samples, &brush, &mut dabs);
                dabs
            };

            let slow = run_sweep(90, 0.016);
            let fast = run_sweep(12, 0.004);

            assert!(slow.len() > 20 && fast.len() > 20);
            assert_ne!(slow.first().unwrap().flags & DAB_FLAG_STROKE_START, 0);
            assert_ne!(slow.last().unwrap().flags & DAB_FLAG_STROKE_END, 0);
            assert_ne!(fast.first().unwrap().flags & DAB_FLAG_STROKE_START, 0);
            assert_ne!(fast.last().unwrap().flags & DAB_FLAG_STROKE_END, 0);

            // Count invariance between slow and fast sweeps along the same path.
            let ratio = slow.len() as f32 / fast.len() as f32;
            assert!(
                (0.85..=1.15).contains(&ratio),
                "{mode:?}: slow ({}) vs fast ({}) dab count ratio {ratio:.3} should stay ~1.0",
                slow.len(),
                fast.len()
            );

            // Verify fast sweep produces larger velocity impulse than slow sweep.
            let avg_speed = |dabs: &[FootprintDab]| -> f32 {
                let sum: f32 = dabs[1..dabs.len() - 1]
                    .iter()
                    .map(|d| d.vel[0].hypot(d.vel[1]))
                    .sum();
                sum / (dabs.len() - 2) as f32
            };
            assert!(
                avg_speed(&fast) > avg_speed(&slow) * 4.0,
                "{mode:?}: fast sweep should carry clearly larger velocity impulse"
            );
        }
    }

    #[test]
    fn circular_azimuth_has_no_jump_across_zero_two_pi_in_both_modes() {
        let brush = BrushConfig::default();
        let az_values = [
            TAU - 0.12,
            TAU - 0.07,
            TAU - 0.02,
            0.03,
            0.08,
            0.12,
            0.05,
            TAU - 0.03,
            TAU - 0.09,
        ];

        for mode in [
            StabilizationMode::DirectOneEuro,
            StabilizationMode::SmoothCircular,
        ] {
            let mut pipe = StrokePipeline::new(StrokePipelineConfig {
                stabilization: mode,
                ..StrokePipelineConfig::default()
            });
            let mut samples = Vec::new();
            for (i, &az) in az_values.iter().enumerate() {
                let phase = if i == 0 {
                    StrokePhase::Down
                } else if i + 1 == az_values.len() {
                    StrokePhase::Up
                } else {
                    StrokePhase::Move
                };
                // Tilted pen (altitude = 0.5 rad) so angle_rad tracks stylus azimuth cleanly.
                samples.push(mk_sample(
                    50.0 + i as f32 * 18.0,
                    100.0,
                    0.7,
                    0.5,
                    az,
                    i as f64 * 0.008,
                    phase,
                    PointerKind::Pen,
                ));
            }
            let mut dabs = Vec::new();
            pipe.process_samples(&samples, &brush, &mut dabs);
            assert!(dabs.len() >= 10);

            for win in dabs.windows(2) {
                let d_ang = wrap_signed_pi(win[1].angle_rad - win[0].angle_rad).abs();
                assert!(
                    d_ang < 0.25,
                    "{mode:?}: angular wrap jump between consecutive dabs: {} -> {} (delta={d_ang})",
                    win[0].angle_rad,
                    win[1].angle_rad
                );
            }
        }
    }

    #[test]
    fn eraser_hover_cancel_and_pressure_presets_behave_cleanly() {
        let brush = BrushConfig {
            tool: ToolKind::WatercolorRound,
            size_px: 40.0,
            water: 0.7,
            load: 0.8,
            ..BrushConfig::default()
        };

        // Hover produces zero dabs; Cancel before movement discards uncommitted Down cleanly.
        let mut pipe = StrokePipeline::new(StrokePipelineConfig::default());
        let mut dabs = Vec::new();
        pipe.process_samples(
            &[
                mk_sample(
                    10.0,
                    10.0,
                    0.0,
                    FRAC_PI_2,
                    0.0,
                    0.00,
                    StrokePhase::Hover,
                    PointerKind::Pen,
                ),
                mk_sample(
                    20.0,
                    10.0,
                    0.6,
                    FRAC_PI_2,
                    0.0,
                    0.01,
                    StrokePhase::Down,
                    PointerKind::Pen,
                ),
                mk_sample(
                    40.0,
                    10.0,
                    0.6,
                    FRAC_PI_2,
                    0.0,
                    0.02,
                    StrokePhase::Cancel,
                    PointerKind::Pen,
                ),
            ],
            &brush,
            &mut dabs,
        );
        assert_eq!(dabs.len(), 0);

        // Down -> Move -> Cancel emits the oriented start dab before Cancel resets cleanly.
        pipe.process_samples(
            &[
                mk_sample(
                    20.0,
                    10.0,
                    0.6,
                    FRAC_PI_2,
                    0.0,
                    0.03,
                    StrokePhase::Down,
                    PointerKind::Pen,
                ),
                mk_sample(
                    32.0,
                    10.0,
                    0.6,
                    FRAC_PI_2,
                    0.0,
                    0.04,
                    StrokePhase::Move,
                    PointerKind::Pen,
                ),
                mk_sample(
                    40.0,
                    10.0,
                    0.6,
                    FRAC_PI_2,
                    0.0,
                    0.05,
                    StrokePhase::Cancel,
                    PointerKind::Pen,
                ),
            ],
            &brush,
            &mut dabs,
        );
        assert_eq!(dabs.len(), 1);

        // Eraser tip switches to AbsorbentSponge + DAB_FLAG_LIFTING.
        dabs.clear();
        pipe.process_samples(
            &[
                mk_sample(
                    0.0,
                    0.0,
                    0.6,
                    FRAC_PI_4,
                    0.2,
                    0.10,
                    StrokePhase::Down,
                    PointerKind::Eraser,
                ),
                mk_sample(
                    30.0,
                    0.0,
                    0.6,
                    FRAC_PI_4,
                    0.2,
                    0.11,
                    StrokePhase::Move,
                    PointerKind::Eraser,
                ),
                mk_sample(
                    60.0,
                    0.0,
                    0.6,
                    FRAC_PI_4,
                    0.2,
                    0.12,
                    StrokePhase::Up,
                    PointerKind::Eraser,
                ),
            ],
            &brush,
            &mut dabs,
        );
        assert!(dabs.len() >= 3);
        for d in &dabs {
            assert_eq!(d.tool_kind, ToolKind::AbsorbentSponge as u32);
            assert_ne!(d.flags & DAB_FLAG_LIFTING, 0);
            assert_eq!(d.water_amount, 0.0);
            assert_eq!(d.pigment_load, 0.0);
        }

        // Streaming 1 sample at a time produces identical output to batched submission.
        let batch = vec![
            mk_sample(
                10.0,
                20.0,
                0.5,
                FRAC_PI_4,
                0.4,
                0.00,
                StrokePhase::Down,
                PointerKind::Pen,
            ),
            mk_sample(
                35.0,
                28.0,
                0.6,
                FRAC_PI_4,
                0.5,
                0.01,
                StrokePhase::Move,
                PointerKind::Pen,
            ),
            mk_sample(
                62.0,
                22.0,
                0.7,
                FRAC_PI_4,
                0.6,
                0.02,
                StrokePhase::Move,
                PointerKind::Pen,
            ),
            mk_sample(
                90.0,
                35.0,
                0.5,
                FRAC_PI_4,
                0.7,
                0.03,
                StrokePhase::Up,
                PointerKind::Pen,
            ),
        ];
        let mut p_batch = StrokePipeline::new(StrokePipelineConfig::default());
        let mut d_batch = Vec::new();
        p_batch.process_samples(&batch, &brush, &mut d_batch);

        let mut p_stream = StrokePipeline::new(StrokePipelineConfig::default());
        let mut d_stream = Vec::new();
        for s in &batch {
            p_stream.process_samples(&[*s], &brush, &mut d_stream);
        }
        assert_eq!(d_batch, d_stream);

        // Soft > Balanced > Firm pressure presets change dab radius at mid pressure (0.45).
        let mid_radius = |preset| {
            let mut p = StrokePipeline::new(StrokePipelineConfig {
                pressure_preset: preset,
                ..StrokePipelineConfig::default()
            });
            let mut out = Vec::new();
            p.process_samples(
                &[
                    mk_sample(
                        0.0,
                        0.0,
                        0.45,
                        FRAC_PI_2,
                        0.0,
                        0.0,
                        StrokePhase::Down,
                        PointerKind::Pen,
                    ),
                    mk_sample(
                        0.0,
                        0.0,
                        0.45,
                        FRAC_PI_2,
                        0.0,
                        0.01,
                        StrokePhase::Up,
                        PointerKind::Pen,
                    ),
                ],
                &brush,
                &mut out,
            );
            out[0].radius_major
        };
        assert!(mid_radius(PressureCurvePreset::Soft) > mid_radius(PressureCurvePreset::Balanced));
        assert!(mid_radius(PressureCurvePreset::Balanced) > mid_radius(PressureCurvePreset::Firm));
    }

    #[test]
    fn pipeline_supports_all_10_tools_context_aware_eraser_and_custom_pressure_spline() {
        // 1. Custom PressureSpline via set_pressure_spline respects deadzone, endpoints, and strict monotonicity.
        let mut pipe = StrokePipeline::new(StrokePipelineConfig::default());
        pipe.set_pressure_spline(PressureSpline {
            p1_x: 0.25,
            p1_y: 0.42,
            p2_x: 0.70,
            p2_y: 0.85,
            deadzone: 0.05,
        });
        let brush = BrushConfig {
            tool: ToolKind::WatercolorLiner,
            size_px: 20.0,
            ..BrushConfig::default()
        };
        let eval_down_pressure = |pipe: &mut StrokePipeline, raw_p: f32| {
            let mut out = Vec::new();
            pipe.process_samples(
                &[
                    mk_sample(
                        10.0,
                        10.0,
                        raw_p,
                        FRAC_PI_2,
                        0.0,
                        0.0,
                        StrokePhase::Down,
                        PointerKind::Pen,
                    ),
                    mk_sample(
                        10.0,
                        10.0,
                        raw_p,
                        FRAC_PI_2,
                        0.0,
                        0.01,
                        StrokePhase::Up,
                        PointerKind::Pen,
                    ),
                ],
                &brush,
                &mut out,
            );
            pipe.reset();
            out[0].pressure
        };
        assert_eq!(eval_down_pressure(&mut pipe, 0.0), 0.0);
        assert_eq!(eval_down_pressure(&mut pipe, 0.049), 0.0);
        assert_eq!(eval_down_pressure(&mut pipe, 0.05), 0.0);
        assert!((eval_down_pressure(&mut pipe, 1.0) - 1.0).abs() < 1e-6);
        let mut prev = 0.0f32;
        for step in 6..=100 {
            let v = eval_down_pressure(&mut pipe, step as f32 / 100.0);
            assert!(
                v > prev,
                "custom spline must stay strictly monotone at step {step}"
            );
            prev = v;
        }

        // 2. Context-aware stylus eraser through full StrokePipeline:
        //    Graphite active -> KneadedEraser (DAB_FLAG_DRY_MEDIA | DAB_FLAG_ERASE_GRAPHITE, NO lifting!)
        let graphite_brush = BrushConfig {
            tool: ToolKind::Graphite6B,
            size_px: 24.0,
            ..BrushConfig::default()
        };
        let mut g_dabs = Vec::new();
        pipe.process_samples(
            &[
                mk_sample(
                    0.0,
                    0.0,
                    0.6,
                    FRAC_PI_4,
                    0.3,
                    0.00,
                    StrokePhase::Down,
                    PointerKind::Eraser,
                ),
                mk_sample(
                    25.0,
                    0.0,
                    0.6,
                    FRAC_PI_4,
                    0.3,
                    0.01,
                    StrokePhase::Move,
                    PointerKind::Eraser,
                ),
                mk_sample(
                    50.0,
                    0.0,
                    0.6,
                    FRAC_PI_4,
                    0.3,
                    0.02,
                    StrokePhase::Up,
                    PointerKind::Eraser,
                ),
            ],
            &graphite_brush,
            &mut g_dabs,
        );
        assert!(g_dabs.len() >= 3);
        for d in &g_dabs {
            assert_eq!(d.tool_kind, ToolKind::KneadedEraser as u32);
            assert_ne!(d.flags & DAB_FLAG_DRY_MEDIA, 0);
            assert_ne!(d.flags & DAB_FLAG_ERASE_GRAPHITE, 0);
            assert_eq!(d.flags & DAB_FLAG_LIFTING, 0);
            assert_eq!(d.water_amount, 0.0);
            assert_eq!(d.pigment_load, 0.0);
        }

        // 3. Every one of the 20 curated tools emits clean finite dabs through StrokePipeline.
        for tool in ToolKind::ALL {
            let prof = tool.profile();
            let b = BrushConfig {
                tool,
                size_px: prof.default_size_px,
                water: prof.default_water,
                load: prof.default_load,
                ..BrushConfig::default()
            };
            let mut out = Vec::new();
            pipe.process_samples(
                &[
                    mk_sample(
                        10.0,
                        20.0,
                        0.55,
                        FRAC_PI_4,
                        0.6,
                        0.00,
                        StrokePhase::Down,
                        PointerKind::Pen,
                    ),
                    mk_sample(
                        60.0,
                        28.0,
                        0.70,
                        FRAC_PI_4,
                        0.6,
                        0.01,
                        StrokePhase::Move,
                        PointerKind::Pen,
                    ),
                    mk_sample(
                        110.0,
                        24.0,
                        0.60,
                        FRAC_PI_4,
                        0.6,
                        0.02,
                        StrokePhase::Up,
                        PointerKind::Pen,
                    ),
                ],
                &b,
                &mut out,
            );
            assert!(out.len() >= 2, "{tool:?} should emit stroke dabs");
            assert_ne!(out.first().unwrap().flags & DAB_FLAG_STROKE_START, 0);
            assert_ne!(out.last().unwrap().flags & DAB_FLAG_STROKE_END, 0);
            let start_count = out
                .iter()
                .filter(|d| (d.flags & DAB_FLAG_STROKE_START) != 0)
                .count();
            let end_count = out
                .iter()
                .filter(|d| (d.flags & DAB_FLAG_STROKE_END) != 0)
                .count();
            assert_eq!(start_count, 1, "{tool:?} must have exactly 1 STROKE_START");
            assert_eq!(end_count, 1, "{tool:?} must have exactly 1 STROKE_END");
            for d in &out {
                assert_eq!(d.tool_kind, tool as u32);
                assert!(d.pos[0].is_finite() && d.pos[1].is_finite());
                assert!(d.vel[0].is_finite() && d.vel[1].is_finite());
                assert!(d.radius_major.is_finite() && d.radius_major > 0.0);
                assert!(d.radius_minor.is_finite() && d.radius_minor > 0.0);
                assert!(d.angle_rad.is_finite());
                assert!(d.tool_param.is_finite());
            }
        }
    }

    #[test]
    fn pipeline_end_to_end_18_atelier_brushes_spacing_orientation_eraser_and_nan_safety() {
        let mut pipe = StrokePipeline::new(StrokePipelineConfig::default());

        // 1. DipPenInk maintains <= 0.75 px high-precision arc-length spacing end-to-end.
        let dip_brush = BrushConfig {
            tool: ToolKind::DipPenInk,
            size_px: ToolKind::DipPenInk.profile().default_size_px,
            water: 0.36,
            load: 0.98,
            ..BrushConfig::default()
        };
        let mut dip_samples = Vec::with_capacity(11);
        for i in 0..=10 {
            let phase = if i == 0 {
                StrokePhase::Down
            } else if i == 10 {
                StrokePhase::Up
            } else {
                StrokePhase::Move
            };
            dip_samples.push(mk_sample(
                10.0 + i as f32 * 5.0,
                50.0,
                0.5,
                FRAC_PI_2,
                0.0,
                i as f64 * 0.008,
                phase,
                PointerKind::Pen,
            ));
        }
        let mut dip_dabs = Vec::new();
        pipe.process_samples(&dip_samples, &dip_brush, &mut dip_dabs);
        let dip_travel = (dip_dabs.last().unwrap().pos[0] - dip_dabs.first().unwrap().pos[0])
            .hypot(dip_dabs.last().unwrap().pos[1] - dip_dabs.first().unwrap().pos[1]);
        assert!(
            dip_travel > 25.0 && dip_dabs.len() >= (dip_travel / 0.75) as usize,
            "DipPenInk over {dip_travel:.1}px travel should resample at <= 0.75px spacing, got {} dabs",
            dip_dabs.len()
        );
        for win in dip_dabs[1..dip_dabs.len() - 1].windows(2) {
            let step = (win[1].pos[0] - win[0].pos[0]).hypot(win[1].pos[1] - win[0].pos[1]);
            assert!(
                step <= 0.75 + 1e-2,
                "DipPenInk interior arc-length step should be <= 0.75px, got {step:.4}"
            );
        }

        // 2. WatercolorFan upright horizontal drag aligns perpendicular (angle ~ PI/2) with aspect >= 3.0.
        let fan_brush = BrushConfig {
            tool: ToolKind::WatercolorFan,
            size_px: 92.0,
            water: 0.48,
            load: 0.78,
            ..BrushConfig::default()
        };
        let mut fan_dabs = Vec::new();
        pipe.process_samples(
            &[
                mk_sample(
                    0.0,
                    100.0,
                    0.7,
                    FRAC_PI_2,
                    0.0,
                    0.00,
                    StrokePhase::Down,
                    PointerKind::Pen,
                ),
                mk_sample(
                    60.0,
                    100.0,
                    0.7,
                    FRAC_PI_2,
                    0.0,
                    0.01,
                    StrokePhase::Move,
                    PointerKind::Pen,
                ),
                mk_sample(
                    120.0,
                    100.0,
                    0.7,
                    FRAC_PI_2,
                    0.0,
                    0.02,
                    StrokePhase::Up,
                    PointerKind::Pen,
                ),
            ],
            &fan_brush,
            &mut fan_dabs,
        );
        assert!(fan_dabs.len() >= 10);
        for d in &fan_dabs {
            assert_ne!(d.flags & DAB_FLAG_FAN_BRISTLES, 0);
            assert!(d.radius_major / d.radius_minor >= 3.5);
            assert!(
                wrap_signed_pi(d.angle_rad - FRAC_PI_2).abs() < 0.05,
                "upright horizontal Fan dab should align perpendicular (~PI/2), got {}",
                d.angle_rad
            );
        }

        // 3. WatercolorSplatter emits multi-droplet clusters with exact single START and END.
        let splatter_brush = BrushConfig {
            tool: ToolKind::WatercolorSplatter,
            size_px: 96.0,
            water: 0.82,
            load: 0.76,
            ..BrushConfig::default()
        };
        let mut spl_dabs = Vec::new();
        pipe.process_samples(
            &[
                mk_sample(
                    20.0,
                    20.0,
                    0.7,
                    FRAC_PI_2,
                    0.0,
                    0.00,
                    StrokePhase::Down,
                    PointerKind::Pen,
                ),
                mk_sample(
                    70.0,
                    20.0,
                    0.7,
                    FRAC_PI_2,
                    0.0,
                    0.02,
                    StrokePhase::Move,
                    PointerKind::Pen,
                ),
                mk_sample(
                    120.0,
                    20.0,
                    0.7,
                    FRAC_PI_2,
                    0.0,
                    0.04,
                    StrokePhase::Up,
                    PointerKind::Pen,
                ),
            ],
            &splatter_brush,
            &mut spl_dabs,
        );
        assert!(
            spl_dabs.len() >= 15,
            "Splatter stroke should emit droplet clusters"
        );
        assert_ne!(spl_dabs.first().unwrap().flags & DAB_FLAG_STROKE_START, 0);
        assert_ne!(spl_dabs.last().unwrap().flags & DAB_FLAG_STROKE_END, 0);
        for (idx, d) in spl_dabs.iter().enumerate() {
            assert_ne!(d.flags & DAB_FLAG_SPLATTER, 0);
            assert_eq!((d.flags & DAB_FLAG_STROKE_START) != 0, idx == 0);
            assert_eq!(
                (d.flags & DAB_FLAG_STROKE_END) != 0,
                idx + 1 == spl_dabs.len()
            );
        }

        // 4. SumiCalligraphy fast flick carries strong velocity for flying-white shader splitting.
        let sumi_brush = BrushConfig {
            tool: ToolKind::SumiCalligraphy,
            size_px: 38.0,
            water: 0.56,
            load: 0.96,
            ..BrushConfig::default()
        };
        let mut sumi_dabs = Vec::new();
        pipe.process_samples(
            &[
                mk_sample(
                    0.0,
                    0.0,
                    0.8,
                    FRAC_PI_2,
                    0.0,
                    0.000,
                    StrokePhase::Down,
                    PointerKind::Pen,
                ),
                mk_sample(
                    80.0,
                    0.0,
                    0.8,
                    FRAC_PI_2,
                    0.0,
                    0.010,
                    StrokePhase::Move,
                    PointerKind::Pen,
                ),
                mk_sample(
                    160.0,
                    0.0,
                    0.4,
                    FRAC_PI_2,
                    0.0,
                    0.020,
                    StrokePhase::Up,
                    PointerKind::Pen,
                ),
            ],
            &sumi_brush,
            &mut sumi_dabs,
        );
        let peak_sumi_speed = sumi_dabs
            .iter()
            .map(|d| d.vel[0].hypot(d.vel[1]))
            .fold(0.0f32, f32::max);
        assert!(
            peak_sumi_speed > 500.0,
            "fast Sumi flick should carry strong velocity into FootprintDab.vel, got {peak_sumi_speed}"
        );

        // 5. WillowCharcoal stylus eraser switches cleanly to KneadedEraser in StrokePipeline.
        let charcoal_brush = BrushConfig {
            tool: ToolKind::WillowCharcoal,
            size_px: 26.0,
            ..BrushConfig::default()
        };
        let mut ch_erase_dabs = Vec::new();
        pipe.process_samples(
            &[
                mk_sample(
                    0.0,
                    0.0,
                    0.6,
                    FRAC_PI_4,
                    0.3,
                    0.00,
                    StrokePhase::Down,
                    PointerKind::Eraser,
                ),
                mk_sample(
                    30.0,
                    0.0,
                    0.6,
                    FRAC_PI_4,
                    0.3,
                    0.01,
                    StrokePhase::Move,
                    PointerKind::Eraser,
                ),
                mk_sample(
                    60.0,
                    0.0,
                    0.6,
                    FRAC_PI_4,
                    0.3,
                    0.02,
                    StrokePhase::Up,
                    PointerKind::Eraser,
                ),
            ],
            &charcoal_brush,
            &mut ch_erase_dabs,
        );
        assert!(ch_erase_dabs.len() >= 3);
        for d in &ch_erase_dabs {
            assert_eq!(d.tool_kind, ToolKind::KneadedEraser as u32);
            assert_ne!(d.flags & DAB_FLAG_DRY_MEDIA, 0);
            assert_ne!(d.flags & DAB_FLAG_ERASE_GRAPHITE, 0);
            assert_eq!(d.flags & DAB_FLAG_CHARCOAL, 0);
            assert_eq!(d.flags & DAB_FLAG_LIFTING, 0);
            assert_eq!(d.water_amount, 0.0);
            assert_eq!(d.pigment_load, 0.0);
        }

        // 6. Full StrokePipeline NaN/Infinity safety across both stabilization modes & all 20 tools.
        let poisoned_samples = [
            StrokeSample {
                x: f32::NAN,
                y: f32::INFINITY,
                pressure: f32::NAN,
                altitude: f32::NEG_INFINITY,
                azimuth: f32::NAN,
                barrel_rotation: f32::INFINITY,
                time_sec: f64::NAN,
                phase: StrokePhase::Down,
                pointer_kind: PointerKind::Pen,
                buttons_mask: 1,
            },
            StrokeSample {
                x: 40.0,
                y: 25.0,
                pressure: f32::INFINITY,
                altitude: f32::NAN,
                azimuth: f32::NEG_INFINITY,
                barrel_rotation: f32::NAN,
                time_sec: f64::INFINITY,
                phase: StrokePhase::Move,
                pointer_kind: PointerKind::Pen,
                buttons_mask: 1,
            },
            StrokeSample {
                x: f32::NEG_INFINITY,
                y: f32::NAN,
                pressure: -5.0,
                altitude: 10.0,
                azimuth: 1e20,
                barrel_rotation: -1e20,
                time_sec: f64::NEG_INFINITY,
                phase: StrokePhase::Up,
                pointer_kind: PointerKind::Pen,
                buttons_mask: 0,
            },
        ];
        for mode in [
            StabilizationMode::DirectOneEuro,
            StabilizationMode::SmoothCircular,
        ] {
            let mut p = StrokePipeline::new(StrokePipelineConfig {
                stabilization: mode,
                dab_spacing_ratio: f32::NAN,
                ..StrokePipelineConfig::default()
            });
            for tool in ToolKind::ALL {
                let bad_brush = BrushConfig {
                    tool,
                    size_px: f32::NAN,
                    water: f32::INFINITY,
                    load: f32::NAN,
                    ..BrushConfig::default()
                };
                let mut out = Vec::new();
                p.process_samples(&poisoned_samples, &bad_brush, &mut out);
                assert!(
                    !out.is_empty(),
                    "{mode:?}/{tool:?} should still emit safe dabs"
                );
                for d in &out {
                    assert!(d.pos[0].is_finite() && d.pos[1].is_finite());
                    assert!(d.vel[0].is_finite() && d.vel[1].is_finite());
                    assert!(d.radius_major.is_finite() && d.radius_major > 0.0);
                    assert!(d.radius_minor.is_finite() && d.radius_minor > 0.0);
                    assert!(d.angle_rad.is_finite());
                    assert!(d.pressure.is_finite());
                    assert!(d.water_amount.is_finite());
                    assert!(d.pigment_load.is_finite());
                    assert!(d.tilt_factor.is_finite());
                    assert!(d.bristle_seed.is_finite());
                    assert!(d.tool_param.is_finite());
                }
            }
        }
    }

    #[test]
    fn pipeline_brush_dynamics_spacing_density_flow_and_jitter_end_to_end() {
        use engine_core::BrushDynamics;

        let mut samples = Vec::new();
        for i in 0..=24 {
            let t = i as f32 / 24.0;
            let phase = if i == 0 {
                StrokePhase::Down
            } else if i == 24 {
                StrokePhase::Up
            } else {
                StrokePhase::Move
            };
            samples.push(mk_sample(
                20.0 + 300.0 * t,
                140.0 + 30.0 * (t * TAU).sin(),
                0.75,
                FRAC_PI_2,
                0.0,
                i as f64 * 0.01,
                phase,
                PointerKind::Pen,
            ));
        }

        // 1. Increasing spacing_scale strictly reduces dab density (monotonic dab count).
        let scales = [0.45f32, 0.75, 1.0, 1.5, 2.2];
        let mut counts = Vec::new();
        for scale in scales {
            let mut pipe = StrokePipeline::new(StrokePipelineConfig::default());
            let brush = BrushConfig {
                tool: ToolKind::WatercolorRound,
                size_px: 56.0,
                water: 0.70,
                load: 0.80,
                dynamics: BrushDynamics {
                    spacing_scale: scale,
                    ..BrushDynamics::default()
                },
                ..BrushConfig::default()
            };
            let mut dabs = Vec::new();
            pipe.process_samples(&samples, &brush, &mut dabs);
            counts.push(dabs.len());
        }
        for win in counts.windows(2) {
            assert!(
                win[0] > win[1],
                "larger spacing_scale must decrease dab count monotonically: counts={counts:?}"
            );
        }

        // 2. flow scales water_amount & pigment_load on every emitted dab; jitter is deterministic & finite.
        let dyn_brush = BrushConfig {
            tool: ToolKind::WatercolorRound,
            size_px: 56.0,
            water: 0.70,
            load: 0.80,
            dynamics: BrushDynamics {
                flow: 0.50,
                jitter: 0.80,
                ..BrushDynamics::default()
            },
            ..BrushConfig::default()
        };
        for mode in [
            StabilizationMode::DirectOneEuro,
            StabilizationMode::SmoothCircular,
        ] {
            let mut p_batch = StrokePipeline::new(StrokePipelineConfig {
                stabilization: mode,
                ..StrokePipelineConfig::default()
            });
            let mut d_batch = Vec::new();
            p_batch.process_samples(&samples, &dyn_brush, &mut d_batch);

            let mut p_stream = StrokePipeline::new(StrokePipelineConfig {
                stabilization: mode,
                ..StrokePipelineConfig::default()
            });
            let mut d_stream = Vec::new();
            for s in &samples {
                p_stream.process_samples(&[*s], &dyn_brush, &mut d_stream);
            }
            assert_eq!(d_batch, d_stream);
            assert!(d_batch.len() > 20);
            for d in &d_batch {
                assert!((d.water_amount - 0.35).abs() < 1e-5);
                assert!((d.pigment_load - 0.40).abs() < 1e-5);
                assert!(d.pos[0].is_finite() && d.pos[1].is_finite());
                assert!(d.radius_major >= 0.65 && d.radius_minor >= 0.50);
                assert!(d.angle_rad.is_finite());
            }
        }
    }

    #[test]
    fn pipeline_watercolor_fan_starts_cleanly_at_dab0_and_smooths_sharp_curve_inertia() {
        use core::f32::consts::PI;

        let fan_brush = BrushConfig {
            tool: ToolKind::WatercolorFan,
            size_px: 92.0,
            water: 0.48,
            load: 0.78,
            ..BrushConfig::default()
        };

        // 1. Vertical downward Fan stroke: dab 0 MUST carry downward chord velocity (> 8 px/s)
        //    and perpendicular orientation (~PI) right at the start point so GPU never skips dab 0!
        for mode in [
            StabilizationMode::DirectOneEuro,
            StabilizationMode::SmoothCircular,
        ] {
            let mut pipe = StrokePipeline::new(StrokePipelineConfig {
                stabilization: mode,
                ..StrokePipelineConfig::default()
            });
            let mut dabs = Vec::new();
            pipe.process_samples(
                &[
                    mk_sample(
                        100.0,
                        100.0,
                        0.7,
                        FRAC_PI_2,
                        0.0,
                        0.00,
                        StrokePhase::Down,
                        PointerKind::Pen,
                    ),
                    mk_sample(
                        100.0,
                        145.0,
                        0.7,
                        FRAC_PI_2,
                        0.0,
                        0.01,
                        StrokePhase::Move,
                        PointerKind::Pen,
                    ),
                    mk_sample(
                        100.0,
                        190.0,
                        0.7,
                        FRAC_PI_2,
                        0.0,
                        0.02,
                        StrokePhase::Up,
                        PointerKind::Pen,
                    ),
                ],
                &fan_brush,
                &mut dabs,
            );
            assert!(dabs.len() >= 10);
            let dab0 = dabs[0];
            assert_ne!(dab0.flags & DAB_FLAG_STROKE_START, 0);
            assert!((dab0.pos[0] - 100.0).abs() < 1e-3 && (dab0.pos[1] - 100.0).abs() < 1e-3);
            let speed0 = dab0.vel[0].hypot(dab0.vel[1]);
            assert!(
                speed0 > 8.0 && dab0.vel[1] > 8.0 && dab0.vel[0].abs() < 1e-2,
                "{mode:?}: Fan dab 0 must carry forward downward velocity, got {:?}",
                dab0.vel
            );
            assert!(
                wrap_signed_pi(dab0.angle_rad - PI).abs() < 0.05,
                "{mode:?}: Fan dab 0 on vertical drag should align perpendicular (~PI), got {}",
                dab0.angle_rad
            );
        }

        // 2. Sharp 90° L-turn: angular inertia prevents brittle sudden jumps across the corner.
        let mut corner_samples = Vec::new();
        let mut t = 0.0f64;
        for i in 0..=8 {
            corner_samples.push(mk_sample(
                50.0 + i as f32 * 16.0,
                80.0,
                0.75,
                FRAC_PI_2,
                0.0,
                t,
                if i == 0 {
                    StrokePhase::Down
                } else {
                    StrokePhase::Move
                },
                PointerKind::Pen,
            ));
            t += 0.01;
        }
        for i in 1..=10 {
            corner_samples.push(mk_sample(
                178.0,
                80.0 + i as f32 * 16.0,
                0.75,
                FRAC_PI_2,
                0.0,
                t,
                if i == 10 {
                    StrokePhase::Up
                } else {
                    StrokePhase::Move
                },
                PointerKind::Pen,
            ));
            t += 0.01;
        }
        let mut pipe = StrokePipeline::new(StrokePipelineConfig::default());
        let mut corner_dabs = Vec::new();
        pipe.process_samples(&corner_samples, &fan_brush, &mut corner_dabs);
        assert!(corner_dabs.len() > 25);

        let max_step_jump = corner_dabs
            .windows(2)
            .map(|w| wrap_signed_pi(w[1].angle_rad - w[0].angle_rad).abs())
            .fold(0.0f32, f32::max);
        assert!(
            max_step_jump < 0.65,
            "Fan angular inertia should prevent sharp brittle jumps through a 90° corner, got max jump {max_step_jump:.3} rad"
        );
        assert!(wrap_signed_pi(corner_dabs.first().unwrap().angle_rad - FRAC_PI_2).abs() < 0.05);
        assert!(wrap_signed_pi(corner_dabs.last().unwrap().angle_rad - PI).abs() < 0.10);
        for d in &corner_dabs {
            assert!(d.radius_major / d.radius_minor >= 3.5);
        }
    }

    #[test]
    fn pipeline_kneaded_eraser_and_all_tools_emit_clean_single_tap_dab_lift() {
        // Stationary single tap (Down -> Up at identical position, with realistic 0.0 lift pressure).
        let tap_samples = [
            mk_sample(
                124.0,
                256.0,
                0.68,
                FRAC_PI_2,
                0.4,
                1.00,
                StrokePhase::Down,
                PointerKind::Pen,
            ),
            mk_sample(
                124.0,
                256.0,
                0.0,
                FRAC_PI_2,
                0.4,
                1.04,
                StrokePhase::Up,
                PointerKind::Pen,
            ),
        ];

        let kneaded_brush = BrushConfig {
            tool: ToolKind::KneadedEraser,
            size_px: 36.0,
            water: 0.0,
            load: 0.0,
            ..BrushConfig::default()
        };

        for mode in [
            StabilizationMode::DirectOneEuro,
            StabilizationMode::SmoothCircular,
        ] {
            let mut p_batch = StrokePipeline::new(StrokePipelineConfig {
                stabilization: mode,
                ..StrokePipelineConfig::default()
            });
            let mut d_batch = Vec::new();
            p_batch.process_samples(&tap_samples, &kneaded_brush, &mut d_batch);

            let mut p_stream = StrokePipeline::new(StrokePipelineConfig {
                stabilization: mode,
                ..StrokePipelineConfig::default()
            });
            let mut d_stream = Vec::new();
            for s in &tap_samples {
                p_stream.process_samples(&[*s], &kneaded_brush, &mut d_stream);
            }

            assert_eq!(
                d_batch, d_stream,
                "{mode:?}: batched and streamed tap must match"
            );
            assert_eq!(
                d_batch.len(),
                1,
                "{mode:?}: stationary KneadedEraser dab-lift must emit exactly 1 dab"
            );
            let dab = d_batch[0];
            assert_eq!(dab.tool_kind, ToolKind::KneadedEraser as u32);
            assert_eq!(
                dab.flags,
                DAB_FLAG_STROKE_START
                    | DAB_FLAG_STROKE_END
                    | DAB_FLAG_DRY_MEDIA
                    | DAB_FLAG_ERASE_GRAPHITE
            );
            assert!((dab.pos[0] - 124.0).abs() < 1e-4 && (dab.pos[1] - 256.0).abs() < 1e-4);
            assert_eq!(dab.vel, [0.0, 0.0]);
            assert!(dab.angle_rad.is_finite());
            assert!(
                dab.pressure > 0.5,
                "tap pressure from Down must be preserved on Up"
            );
            assert_eq!(dab.water_amount, 0.0);
            assert_eq!(dab.pigment_load, 0.0);
        }

        // Verify ALL 20 tools emit clean stationary single-tap dabs with START & END and zero NaNs.
        for mode in [
            StabilizationMode::DirectOneEuro,
            StabilizationMode::SmoothCircular,
        ] {
            let mut pipe = StrokePipeline::new(StrokePipelineConfig {
                stabilization: mode,
                ..StrokePipelineConfig::default()
            });
            for tool in ToolKind::ALL {
                let prof = tool.profile();
                let b = BrushConfig {
                    tool,
                    size_px: prof.default_size_px,
                    water: prof.default_water,
                    load: prof.default_load,
                    ..BrushConfig::default()
                };
                let mut out = Vec::new();
                pipe.process_samples(&tap_samples, &b, &mut out);
                assert!(!out.is_empty(), "{mode:?}/{tool:?} dropped stationary tap");
                if tool == ToolKind::WatercolorSplatter {
                    assert_ne!(out.first().unwrap().flags & DAB_FLAG_STROKE_START, 0);
                    assert_ne!(out.last().unwrap().flags & DAB_FLAG_STROKE_END, 0);
                } else {
                    assert_eq!(
                        out.len(),
                        1,
                        "{mode:?}/{tool:?} stationary tap must emit exactly 1 dab"
                    );
                    assert_eq!(
                        out[0].flags & (DAB_FLAG_STROKE_START | DAB_FLAG_STROKE_END),
                        DAB_FLAG_STROKE_START | DAB_FLAG_STROKE_END
                    );
                    assert!((out[0].pos[0] - 124.0).abs() < 1e-4);
                    assert!((out[0].pos[1] - 256.0).abs() < 1e-4);
                    assert_eq!(out[0].vel, [0.0, 0.0]);
                }
                for d in &out {
                    assert!(d.pos[0].is_finite() && d.pos[1].is_finite());
                    assert!(d.vel[0].is_finite() && d.vel[1].is_finite());
                    assert!(d.radius_major.is_finite() && d.radius_major > 0.0);
                    assert!(d.radius_minor.is_finite() && d.radius_minor > 0.0);
                    assert!(d.angle_rad.is_finite());
                    assert!(d.pressure.is_finite());
                    assert!(d.water_amount.is_finite());
                    assert!(d.pigment_load.is_finite());
                }
            }
        }
    }

    #[test]
    fn pipeline_sanitizes_nan_inf_and_zero_dt_samples() {
        let mut pipe = StrokePipeline::new(StrokePipelineConfig::default());
        let brush = BrushConfig {
            size_px: f32::NAN,
            water: f32::INFINITY,
            load: f32::NEG_INFINITY,
            ..BrushConfig::default()
        };
        let samples = [
            mk_sample(
                f32::NAN,
                f32::INFINITY,
                f32::NAN,
                f32::NEG_INFINITY,
                f32::NAN,
                f64::NAN,
                StrokePhase::Down,
                PointerKind::Pen,
            ),
            mk_sample(
                25.0,
                30.0,
                f32::INFINITY,
                0.5,
                0.2,
                0.0,
                StrokePhase::Move,
                PointerKind::Pen,
            ),
            mk_sample(
                60.0,
                55.0,
                0.5,
                0.5,
                0.3,
                0.0,
                StrokePhase::Up,
                PointerKind::Pen,
            ),
        ];
        let mut dabs = Vec::new();
        pipe.process_samples(&samples, &brush, &mut dabs);
        assert!(!dabs.is_empty());
        for d in &dabs {
            assert!(d.pos[0].is_finite() && d.pos[1].is_finite());
            assert!(d.vel[0].is_finite() && d.vel[1].is_finite());
            assert!(d.radius_major.is_finite() && d.radius_minor.is_finite());
            assert!(d.angle_rad.is_finite() && d.pressure.is_finite());
            assert!(d.water_amount.is_finite() && d.pigment_load.is_finite());
        }
    }
}
