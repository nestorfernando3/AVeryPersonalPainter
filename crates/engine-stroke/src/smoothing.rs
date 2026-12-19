//! Circular sliding-window smoothing (`SmoothCircular`) and `kurbo` Centripetal
//! Catmull-Rom spline reconstruction (`α = 0.5`) with strict arc-length resampling.

use std::collections::VecDeque;

use core::f32::consts::FRAC_PI_2;

use glam::Vec2;
use kurbo::{CubicBez, ParamCurve, ParamCurveArclen, ParamCurveDeriv, Point};

use crate::one_euro::{wrap_angle_tau, wrap_signed_pi};
use crate::{PointerKind, StrokePhase};

/// Maximum physical velocity impulse clamped to protect GPU fluid stability (`px/s`).
const MAX_VELOCITY_PX_PER_SEC: f32 = 8000.0;
const INV_ARCLEN_ACCURACY: f64 = 1e-4;

/// Filtered stylus control point feeding the spline reconstructor.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct FilteredControlPoint {
    pub pos: Vec2,
    pub pressure: f32,
    pub altitude: f32,
    pub azimuth: f32,
    pub barrel_rotation: f32,
    pub time_sec: f64,
    pub pointer_kind: PointerKind,
}

/// Resampled physical stroke state along a `kurbo::CubicBez` spline segment.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct ResampledPoint {
    pub pos: Vec2,
    pub vel: Vec2,
    pub tangent: Vec2,
    pub pressure: f32,
    pub altitude: f32,
    pub azimuth: f32,
    pub barrel_rotation: f32,
    pub pointer_kind: PointerKind,
    pub is_start: bool,
    pub is_end: bool,
}

/// True circular angular mean `atan2(sum(sin), sum(cos))` wrapped into `[0, 2π)`.
///
/// Immune to wrap-around jumps across `0` / `2π`.
pub fn circular_mean(angles: &[f32]) -> f32 {
    if angles.is_empty() {
        return 0.0;
    }
    let mut sum_sin = 0.0f64;
    let mut sum_cos = 0.0f64;
    let mut last = 0.0f32;
    for &a in angles {
        if a.is_finite() {
            let rad = a as f64;
            sum_sin += rad.sin();
            sum_cos += rad.cos();
            last = a;
        }
    }
    if sum_sin.hypot(sum_cos) < 1e-9 {
        wrap_angle_tau(last)
    } else {
        wrap_angle_tau(sum_sin.atan2(sum_cos) as f32)
    }
}

/// Weighted circular angular mean `atan2(sum(w * sin), sum(w * cos))` wrapped into `[0, 2π)`.
pub fn weighted_circular_mean(samples: &[(f32, f32)]) -> f32 {
    if samples.is_empty() {
        return 0.0;
    }
    let mut sum_sin = 0.0f64;
    let mut sum_cos = 0.0f64;
    let mut last = 0.0f32;
    for &(angle, weight) in samples {
        if angle.is_finite() && weight.is_finite() && weight > 0.0 {
            let rad = angle as f64;
            let w = weight as f64;
            sum_sin += w * rad.sin();
            sum_cos += w * rad.cos();
            last = angle;
        }
    }
    if sum_sin.hypot(sum_cos) < 1e-9 {
        wrap_angle_tau(last)
    } else {
        wrap_angle_tau(sum_sin.atan2(sum_cos) as f32)
    }
}

/// Shortest-arc circular linear interpolation between angles `a` and `b` wrapped into `[0, 2π)`.
#[inline]
pub fn lerp_angle(a: f32, b: f32, t: f32) -> f32 {
    let a = wrap_angle_tau(a);
    let b = wrap_angle_tau(b);
    let t = if t.is_finite() {
        t.clamp(0.0, 1.0)
    } else {
        0.0
    };
    let delta = wrap_signed_pi(b - a);
    wrap_angle_tau(a + delta * t)
}

#[inline]
fn sanitize_spacing(step: f32) -> f64 {
    if step.is_finite() {
        (step as f64).max(0.5)
    } else {
        1.0
    }
}

#[inline]
fn sanitize_dt_f32(t1: f64, t0: f64) -> f32 {
    let raw = t1 - t0;
    if raw.is_finite() && raw > 0.0 {
        (raw as f32).clamp(1e-4, 0.25)
    } else {
        1.0 / 240.0
    }
}

const MAX_STROKE_COORD: f32 = 1_000_000.0;

#[inline]
fn sanitize_control_point(point: FilteredControlPoint) -> FilteredControlPoint {
    FilteredControlPoint {
        pos: Vec2::new(
            if point.pos.x.is_finite() {
                point.pos.x.clamp(-MAX_STROKE_COORD, MAX_STROKE_COORD)
            } else {
                0.0
            },
            if point.pos.y.is_finite() {
                point.pos.y.clamp(-MAX_STROKE_COORD, MAX_STROKE_COORD)
            } else {
                0.0
            },
        ),
        pressure: if point.pressure.is_finite() {
            point.pressure.clamp(0.0, 1.0)
        } else {
            0.0
        },
        altitude: if point.altitude.is_finite() {
            point.altitude.clamp(0.0, FRAC_PI_2)
        } else {
            FRAC_PI_2
        },
        azimuth: wrap_angle_tau(point.azimuth),
        barrel_rotation: wrap_angle_tau(point.barrel_rotation),
        time_sec: if point.time_sec.is_finite() {
            point.time_sec
        } else {
            0.0
        },
        pointer_kind: point.pointer_kind,
    }
}

/// Cached circular trig values stored per pushed sample to avoid recomputing
/// `sin`/`cos` across every window element on each 240 Hz push.
#[derive(Copy, Clone, Debug)]
struct CircularWindowEntry {
    point: FilteredControlPoint,
    az_sin: f64,
    az_cos: f64,
    rot_sin: f64,
    rot_cos: f64,
}

impl CircularWindowEntry {
    #[inline]
    fn from_point(point: FilteredControlPoint) -> Self {
        let (az_sin, az_cos) = (point.azimuth as f64).sin_cos();
        let (rot_sin, rot_cos) = (point.barrel_rotation as f64).sin_cos();
        Self {
            point,
            az_sin,
            az_cos,
            rot_sin,
            rot_cos,
        }
    }
}

/// Sliding-window smoother for `SmoothCircular` mode with weighted linear averaging
/// for position/pressure/altitude and true circular angular mean for azimuth & barrel rotation.
#[derive(Clone, Debug)]
pub struct CircularWindowSmoother {
    window_size: usize,
    window: VecDeque<CircularWindowEntry>,
}

impl Default for CircularWindowSmoother {
    fn default() -> Self {
        Self::new(5)
    }
}

impl CircularWindowSmoother {
    pub fn new(window_size: usize) -> Self {
        let cap = window_size.max(1);
        Self {
            window_size: cap,
            window: VecDeque::with_capacity(cap + 1),
        }
    }

    pub fn reset(&mut self) {
        self.window.clear();
    }

    /// Push a raw sample into the sliding window and return the smoothed control point.
    pub fn push(
        &mut self,
        point: FilteredControlPoint,
        phase: StrokePhase,
    ) -> FilteredControlPoint {
        let point = sanitize_control_point(point);
        let entry = CircularWindowEntry::from_point(point);
        if phase == StrokePhase::Down {
            self.window.clear();
            self.window.push_back(entry);
            return point;
        }

        if self.window.len() >= self.window_size {
            self.window.pop_front();
        }
        self.window.push_back(entry);

        let n = self.window.len();
        if n == 1 {
            return point;
        }

        // Smooth tent/recency weights (1, 2, ..., n) keep curves buttery while preserving
        // crisp responsiveness around tight turns.
        let mut w_sum = 0.0f32;
        let mut pos_acc = Vec2::ZERO;
        let mut pressure_acc = 0.0f32;
        let mut altitude_acc = 0.0f32;
        let mut az_sin = 0.0f64;
        let mut az_cos = 0.0f64;
        let mut rot_sin = 0.0f64;
        let mut rot_cos = 0.0f64;

        for (i, item) in self.window.iter().enumerate() {
            let w = (i + 1) as f32;
            w_sum += w;
            pos_acc += item.point.pos * w;
            pressure_acc += item.point.pressure * w;
            altitude_acc += item.point.altitude * w;

            let wf = w as f64;
            az_sin += wf * item.az_sin;
            az_cos += wf * item.az_cos;
            rot_sin += wf * item.rot_sin;
            rot_cos += wf * item.rot_cos;
        }

        let inv_w = 1.0 / w_sum;
        let avg_pos = pos_acc * inv_w;
        // On lift-off, converge cleanly to the final stylus position so strokes never stop short.
        let out_pos = if phase == StrokePhase::Up {
            point.pos
        } else {
            avg_pos
        };

        let out_azimuth = if az_sin.hypot(az_cos) < 1e-9 {
            wrap_angle_tau(point.azimuth)
        } else {
            wrap_angle_tau(az_sin.atan2(az_cos) as f32)
        };
        let out_barrel = if rot_sin.hypot(rot_cos) < 1e-9 {
            wrap_angle_tau(point.barrel_rotation)
        } else {
            wrap_angle_tau(rot_sin.atan2(rot_cos) as f32)
        };

        FilteredControlPoint {
            pos: out_pos,
            pressure: (pressure_acc * inv_w).clamp(0.0, 1.0),
            altitude: (altitude_acc * inv_w).clamp(0.0, FRAC_PI_2),
            azimuth: out_azimuth,
            barrel_rotation: out_barrel,
            time_sec: point.time_sec,
            pointer_kind: point.pointer_kind,
        }
    }
}

/// Construct a `kurbo::CubicBez` for span `[p1, p2]` using exact Centripetal Catmull-Rom
/// parameterization (`α = 0.5`, Barry-Goldman / Yuksel et al. 2011) from 4 control points.
///
/// Centripetal (`α = 0.5`) guarantees zero cusps and zero self-intersections even across
/// abrupt speed changes or uneven stylus sample spacing.
pub fn centripetal_catmull_rom_segment(p0: Vec2, p1: Vec2, p2: Vec2, p3: Vec2) -> CubicBez {
    let clamp_pt = |v: Vec2, fb: Vec2| {
        if v.is_finite() {
            Vec2::new(
                v.x.clamp(-MAX_STROKE_COORD, MAX_STROKE_COORD),
                v.y.clamp(-MAX_STROKE_COORD, MAX_STROKE_COORD),
            )
        } else {
            fb
        }
    };
    let p1 = clamp_pt(p1, Vec2::ZERO);
    let p2 = clamp_pt(p2, p1);
    let p0 = clamp_pt(p0, p1);
    let p3 = clamp_pt(p3, p2);
    let to_pt = |v: Vec2| Point::new(v.x as f64, v.y as f64);

    let dist12 = p1.distance(p2) as f64;
    if !dist12.is_finite() || dist12 < 1e-5 {
        let a = to_pt(p1);
        let b = to_pt(p2);
        return CubicBez::new(a, a, b, b);
    }

    // Mirror degenerate neighbor control points so tangents stay smooth at stroke ends.
    let eff_p0 = if p0.distance(p1) < 1e-4 {
        p1 + (p1 - p2)
    } else {
        p0
    };
    let eff_p3 = if p2.distance(p3) < 1e-4 {
        p2 + (p2 - p1)
    } else {
        p3
    };

    // Centripetal knot intervals (alpha = 0.5 => sqrt of Euclidean chord length).
    let d01 = (eff_p0.distance(p1) as f64).sqrt().max(1e-4);
    let d12 = dist12.sqrt().max(1e-4);
    let d23 = (p2.distance(eff_p3) as f64).sqrt().max(1e-4);
    if !d01.is_finite() || !d12.is_finite() || !d23.is_finite() {
        let a = to_pt(p1);
        let b = to_pt(p2);
        return CubicBez::new(a, a, b, b);
    }

    let v0 = [eff_p0.x as f64, eff_p0.y as f64];
    let v1 = [p1.x as f64, p1.y as f64];
    let v2 = [p2.x as f64, p2.y as f64];
    let v3 = [eff_p3.x as f64, eff_p3.y as f64];

    // Exact normalized Hermite tangents m1, m2 at u=0 and u=1 on [p1, p2]:
    let mut c1 = [0.0f64; 2];
    let mut c2 = [0.0f64; 2];
    for axis in 0..2 {
        let m1 = d12
            * ((v1[axis] - v0[axis]) / d01 - (v2[axis] - v0[axis]) / (d01 + d12)
                + (v2[axis] - v1[axis]) / d12);
        let m2 = d12
            * ((v2[axis] - v1[axis]) / d12 - (v3[axis] - v1[axis]) / (d12 + d23)
                + (v3[axis] - v2[axis]) / d23);
        let cand1 = v1[axis] + m1 / 3.0;
        let cand2 = v2[axis] - m2 / 3.0;
        c1[axis] = if cand1.is_finite() { cand1 } else { v1[axis] };
        c2[axis] = if cand2.is_finite() { cand2 } else { v2[axis] };
    }

    CubicBez::new(
        Point::new(v1[0], v1[1]),
        Point::new(c1[0], c1[1]),
        Point::new(c2[0], c2[1]),
        Point::new(v2[0], v2[1]),
    )
}

/// Stateful streaming Centripetal Catmull-Rom reconstructor & strict arc-length resampler.
///
/// Uses a 1-sample lookahead so every emitted span `[p1, p2]` has exact `C^1` centripetal
/// tangents from `[p0, p1, p2, p3]`, flushing cleanly on `StrokePhase::Up`.
/// Defers emitting dab 0 on `StrokePhase::Down` until the first displacement (`Move`) or
/// lift-off (`Up`) arrives so directional brushes receive a valid forward chord tangent
/// from dab 0 and stationary taps emit one clean centered `STROKE_START | STROKE_END` dab.
#[derive(Clone, Debug)]
pub struct CatmullRomArcResampler {
    history: [FilteredControlPoint; 4],
    history_len: usize,
    arc_carry: f64,
    last_tangent: Vec2,
    active: bool,
    start_emitted: bool,
}

const ZERO_CONTROL_POINT: FilteredControlPoint = FilteredControlPoint {
    pos: Vec2::ZERO,
    pressure: 0.0,
    altitude: FRAC_PI_2,
    azimuth: 0.0,
    barrel_rotation: 0.0,
    time_sec: 0.0,
    pointer_kind: PointerKind::Pen,
};

impl Default for CatmullRomArcResampler {
    fn default() -> Self {
        Self {
            history: [ZERO_CONTROL_POINT; 4],
            history_len: 0,
            arc_carry: 0.0,
            last_tangent: Vec2::X,
            active: false,
            start_emitted: false,
        }
    }
}

impl CatmullRomArcResampler {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn reset(&mut self) {
        self.history_len = 0;
        self.arc_carry = 0.0;
        self.last_tangent = Vec2::X;
        self.active = false;
        self.start_emitted = false;
    }

    pub fn is_active(&self) -> bool {
        self.active
    }

    #[inline]
    fn push_history(&mut self, point: FilteredControlPoint) {
        if self.history_len < 4 {
            self.history[self.history_len] = point;
            self.history_len += 1;
        } else {
            self.history[0] = self.history[1];
            self.history[1] = self.history[2];
            self.history[2] = self.history[3];
            self.history[3] = point;
        }
    }

    /// Feed a filtered control point and emit strictly arc-length-spaced [`ResampledPoint`]s.
    pub fn push_point<F>(
        &mut self,
        point: FilteredControlPoint,
        phase: StrokePhase,
        spacing_for_pressure: F,
        out: &mut Vec<ResampledPoint>,
    ) where
        F: Fn(f32, PointerKind) -> f32,
    {
        let point = sanitize_control_point(point);
        if phase == StrokePhase::Down || !self.active {
            self.reset();
            self.active = true;
            self.push_history(point);
            if phase == StrokePhase::Up {
                self.start_emitted = true;
                out.push(ResampledPoint {
                    pos: point.pos,
                    vel: Vec2::ZERO,
                    tangent: self.last_tangent,
                    pressure: point.pressure,
                    altitude: point.altitude,
                    azimuth: point.azimuth,
                    barrel_rotation: point.barrel_rotation,
                    pointer_kind: point.pointer_kind,
                    is_start: true,
                    is_end: true,
                });
                self.reset();
            }
            return;
        }

        // Ignore duplicate zero-displacement Move samples unless lifting up.
        if phase != StrokePhase::Up && self.history_len > 0 {
            let prev = &mut self.history[self.history_len - 1];
            if prev.pos.distance(point.pos) < 1e-3 {
                if !self.start_emitted {
                    prev.pressure = prev.pressure.max(point.pressure);
                }
                return;
            }
        }

        // Emit dab 0 once the initial stroke direction arrives (or immediately as a centered
        // single-tap dab on stationary Down -> Up with zero movement).
        if !self.start_emitted {
            let p0 = self.history[0];
            let delta = point.pos - p0.pos;
            let dist = delta.length();
            if !dist.is_finite() || dist < 1e-3 {
                self.start_emitted = true;
                out.push(ResampledPoint {
                    pos: p0.pos,
                    vel: Vec2::ZERO,
                    tangent: self.last_tangent,
                    pressure: p0.pressure.max(point.pressure),
                    altitude: p0.altitude,
                    azimuth: p0.azimuth,
                    barrel_rotation: p0.barrel_rotation,
                    pointer_kind: p0.pointer_kind,
                    is_start: true,
                    is_end: true,
                });
                if phase == StrokePhase::Up {
                    self.reset();
                }
                return;
            }

            let raw_dir = delta / dist;
            let chord_dir = if raw_dir.x.is_finite()
                && raw_dir.y.is_finite()
                && raw_dir.length_squared() > 1e-6
            {
                raw_dir
            } else {
                self.last_tangent
            };
            let dt = sanitize_dt_f32(point.time_sec, p0.time_sec);
            let speed = (dist / dt).min(MAX_VELOCITY_PX_PER_SEC);
            self.last_tangent = chord_dir;
            self.start_emitted = true;
            out.push(ResampledPoint {
                pos: p0.pos,
                vel: chord_dir * speed,
                tangent: chord_dir,
                pressure: p0.pressure,
                altitude: p0.altitude,
                azimuth: p0.azimuth,
                barrel_rotation: p0.barrel_rotation,
                pointer_kind: p0.pointer_kind,
                is_start: true,
                is_end: false,
            });
        }

        self.push_history(point);

        match self.history_len {
            2 => {
                // Only have [p0, p1]. Wait 1 sample for p2 unless stroke is lifting up now.
                if phase == StrokePhase::Up {
                    let p0 = self.history[0];
                    let p1 = self.history[1];
                    let virtual_prev = mirror_point(p0, p1);
                    let virtual_next = mirror_point(p1, p0);
                    let last_dist = self.resample_span(
                        virtual_prev,
                        p0,
                        p1,
                        virtual_next,
                        &spacing_for_pressure,
                        out,
                    );
                    self.finalize_stroke_end(p0, p1, last_dist, &spacing_for_pressure, out);
                    self.reset();
                }
            }
            3 => {
                // Have [p0, p1, p2]: emit first span [p0, p1] with mirrored p_{-1} and real p2.
                let p0 = self.history[0];
                let p1 = self.history[1];
                let p2 = self.history[2];
                let virtual_prev = mirror_point(p0, p1);
                let first_dist =
                    self.resample_span(virtual_prev, p0, p1, p2, &spacing_for_pressure, out);

                if phase == StrokePhase::Up {
                    let virtual_next = mirror_point(p2, p1);
                    let last_dist =
                        self.resample_span(p0, p1, p2, virtual_next, &spacing_for_pressure, out);
                    let effective_rem = if p1.pos.distance(p2.pos) < 1e-3 {
                        last_dist.or(first_dist)
                    } else {
                        last_dist
                    };
                    self.finalize_stroke_end(p1, p2, effective_rem, &spacing_for_pressure, out);
                    self.reset();
                }
            }
            _ => {
                // Window has 4 points [p0, p1, p2, p3]: emit interior span [p1, p2].
                let p0 = self.history[0];
                let p1 = self.history[1];
                let p2 = self.history[2];
                let p3 = self.history[3];
                let prev_dist = self.resample_span(p0, p1, p2, p3, &spacing_for_pressure, out);

                if phase == StrokePhase::Up {
                    let virtual_next = mirror_point(p3, p2);
                    let last_dist =
                        self.resample_span(p1, p2, p3, virtual_next, &spacing_for_pressure, out);
                    let effective_rem = if p2.pos.distance(p3.pos) < 1e-3 {
                        last_dist.or(prev_dist)
                    } else {
                        last_dist
                    };
                    self.finalize_stroke_end(p2, p3, effective_rem, &spacing_for_pressure, out);
                    self.reset();
                }
            }
        }
    }

    /// Resample span `[p1, p2]` strictly by arc length, returning `Some(dist_remaining_to_p2)`
    /// if at least one dab was emitted in this span, or `None` if the span was shorter than
    /// the remaining spacing.
    fn resample_span<F>(
        &mut self,
        p0: FilteredControlPoint,
        p1: FilteredControlPoint,
        p2: FilteredControlPoint,
        p3: FilteredControlPoint,
        spacing_for_pressure: &F,
        out: &mut Vec<ResampledPoint>,
    ) -> Option<f64>
    where
        F: Fn(f32, PointerKind) -> f32,
    {
        let bez = centripetal_catmull_rom_segment(p0.pos, p1.pos, p2.pos, p3.pos);
        let deriv_curve = bez.deriv();

        // Fast upper bound from control polygon length avoids building the 16-entry LUT on
        // tiny sub-spacing spans during slow 240 Hz input.
        let first_spacing = sanitize_spacing(spacing_for_pressure(p1.pressure, p1.pointer_kind));
        let mut s = if self.arc_carry >= first_spacing {
            1e-4
        } else {
            first_spacing - self.arc_carry
        };
        let ctrl_ub = bez.p0.distance(bez.p1) + bez.p1.distance(bez.p2) + bez.p2.distance(bez.p3);
        if !ctrl_ub.is_finite() || ctrl_ub <= 1e-5 {
            return None;
        }
        let seg_len = bez.arclen(INV_ARCLEN_ACCURACY);
        if !seg_len.is_finite() || seg_len <= 1e-5 {
            return None;
        }
        if s > seg_len + 1e-4 {
            self.arc_carry += seg_len;
            return None;
        }

        let dt = sanitize_dt_f32(p2.time_sec, p1.time_sec);
        let speed = ((seg_len as f32) / dt).min(MAX_VELOCITY_PX_PER_SEC);
        let chord_dir = (p2.pos - p1.pos).normalize_or_zero();

        let mut last_emitted_s: Option<f64> = None;
        while s <= seg_len + 1e-4 {
            let clamped_s = s.min(seg_len);
            let u = bez
                .inv_arclen(clamped_s, INV_ARCLEN_ACCURACY)
                .clamp(0.0, 1.0);
            let u_f32 = u as f32;

            let pt = bez.eval(u);
            let deriv = deriv_curve.eval(u);
            let deriv_vec = Vec2::new(deriv.x as f32, deriv.y as f32);
            let tangent = if deriv_vec.length_squared() > 1e-8 {
                deriv_vec.normalize()
            } else if chord_dir.length_squared() > 1e-8 {
                chord_dir
            } else {
                self.last_tangent
            };
            self.last_tangent = tangent;

            let pressure = p1.pressure + (p2.pressure - p1.pressure) * u_f32;
            let altitude = p1.altitude + (p2.altitude - p1.altitude) * u_f32;
            let azimuth = lerp_angle(p1.azimuth, p2.azimuth, u_f32);
            let barrel_rotation = lerp_angle(p1.barrel_rotation, p2.barrel_rotation, u_f32);

            out.push(ResampledPoint {
                pos: Vec2::new(pt.x as f32, pt.y as f32),
                vel: tangent * speed,
                tangent,
                pressure,
                altitude,
                azimuth,
                barrel_rotation,
                pointer_kind: p2.pointer_kind,
                is_start: false,
                is_end: false,
            });

            last_emitted_s = Some(clamped_s);
            let next_step = sanitize_spacing(spacing_for_pressure(pressure, p2.pointer_kind))
                .max(seg_len / 8192.0);
            let next_s = clamped_s + next_step;
            if next_s <= s {
                break;
            }
            s = next_s;
        }

        match last_emitted_s {
            Some(emitted) => {
                let rem = (seg_len - emitted).max(0.0);
                self.arc_carry = rem;
                Some(rem)
            }
            None => {
                self.arc_carry += seg_len;
                None
            }
        }
    }

    /// Ensure the stroke terminates with an explicit `is_end` point without creating an
    /// artificial lump right over a dab that already landed on the lift-off position.
    fn finalize_stroke_end<F>(
        &mut self,
        prev: FilteredControlPoint,
        end: FilteredControlPoint,
        last_span_rem: Option<f64>,
        spacing_for_pressure: &F,
        out: &mut Vec<ResampledPoint>,
    ) where
        F: Fn(f32, PointerKind) -> f32,
    {
        let end_spacing = sanitize_spacing(spacing_for_pressure(end.pressure, end.pointer_kind));
        if let Some(rem) = last_span_rem {
            if rem <= 0.35 * end_spacing {
                if let Some(last) = out.last_mut() {
                    last.is_end = true;
                    return;
                }
            }
        }

        let delta = end.pos - prev.pos;
        let dist = delta.length();
        let dt = sanitize_dt_f32(end.time_sec, prev.time_sec);
        let tangent = if dist > 1e-4 {
            delta / dist
        } else {
            self.last_tangent
        };
        let vel = if dist > 1e-4 {
            tangent * (dist / dt).min(MAX_VELOCITY_PX_PER_SEC)
        } else {
            Vec2::ZERO
        };

        out.push(ResampledPoint {
            pos: end.pos,
            vel,
            tangent,
            pressure: end.pressure,
            altitude: end.altitude,
            azimuth: end.azimuth,
            barrel_rotation: end.barrel_rotation,
            pointer_kind: end.pointer_kind,
            is_start: false,
            is_end: true,
        });
    }
}

#[inline]
fn mirror_point(
    anchor: FilteredControlPoint,
    neighbor: FilteredControlPoint,
) -> FilteredControlPoint {
    FilteredControlPoint {
        pos: anchor.pos + (anchor.pos - neighbor.pos),
        ..anchor
    }
}

#[cfg(test)]
mod tests {
    use core::f32::consts::TAU;

    use super::*;

    #[test]
    fn circular_mean_has_zero_wrap_around_jump_across_zero_and_two_pi() {
        let angles = [TAU - 0.05, 0.05];
        let mean = circular_mean(&angles);
        let err = wrap_signed_pi(mean - 0.0).abs();
        assert!(
            err < 1e-5,
            "circular mean of (-0.05, +0.05) mod 2pi should be 0, got {mean}"
        );

        let weighted = weighted_circular_mean(&[(TAU - 0.1, 1.0), (0.1, 3.0)]);
        assert!(
            weighted > 0.0 && weighted < 0.1,
            "weighted circular mean should pull gently toward +0.1 without jumping near pi, got {weighted}"
        );
    }

    #[test]
    fn smooth_circular_window_preserves_continuity_across_azimuth_wrap() {
        let mut smoother = CircularWindowSmoother::new(5);
        let az_seq = [
            TAU - 0.10,
            TAU - 0.05,
            TAU - 0.01,
            0.02,
            0.06,
            0.09,
            0.04,
            TAU - 0.02,
        ];
        let mut prev_az = None;
        for (i, &az) in az_seq.iter().enumerate() {
            let phase = if i == 0 {
                StrokePhase::Down
            } else {
                StrokePhase::Move
            };
            let pt = smoother.push(
                FilteredControlPoint {
                    pos: Vec2::new(i as f32 * 8.0, 50.0),
                    pressure: 0.6,
                    altitude: 0.7,
                    azimuth: az,
                    barrel_rotation: az,
                    time_sec: i as f64 * 0.008,
                    pointer_kind: PointerKind::Pen,
                },
                phase,
            );
            if let Some(prev) = prev_az {
                let d_az = wrap_signed_pi(pt.azimuth - prev).abs();
                let d_rot = wrap_signed_pi(pt.barrel_rotation - prev).abs();
                assert!(
                    d_az < 0.12 && d_rot < 0.12,
                    "circular smoother jumped across 0/2pi: prev={prev}, out={}",
                    pt.azimuth
                );
            }
            prev_az = Some(pt.azimuth);
        }
    }

    #[test]
    fn centripetal_catmull_rom_interpolates_endpoints_without_overshoot_cusps() {
        // Severely uneven spacing (classic cusp test for uniform Catmull-Rom).
        let p0 = Vec2::new(0.0, 0.0);
        let p1 = Vec2::new(100.0, 0.0);
        let p2 = Vec2::new(101.0, 2.0);
        let p3 = Vec2::new(200.0, 80.0);
        let bez = centripetal_catmull_rom_segment(p0, p1, p2, p3);

        assert!((bez.eval(0.0).x - 100.0).abs() < 1e-6);
        assert!((bez.eval(0.0).y - 0.0).abs() < 1e-6);
        assert!((bez.eval(1.0).x - 101.0).abs() < 1e-6);
        assert!((bez.eval(1.0).y - 2.0).abs() < 1e-6);

        // Arc length stays tight to chord distance (~2.236 px) rather than looping massively.
        let arclen = bez.arclen(1e-4);
        let chord = p1.distance(p2) as f64;
        assert!(
            arclen >= chord - 1e-4 && arclen < chord * 1.35,
            "centripetal Catmull-Rom must not loop/overshoot on uneven spacing (arclen={arclen}, chord={chord})"
        );
    }

    #[test]
    fn arc_length_resampling_keeps_uniform_spacing_regardless_of_stylus_velocity() {
        let spacing = |_: f32, _: PointerKind| 8.0f32;

        // Curve y(x) = 40 * sin(x / 80) for x in [0, 320].
        // Trace A: slow (80 samples, 4 px apart); Trace B: fast (10 samples, 32 px apart).
        let trace = |n: usize, dt: f64| {
            let mut resampler = CatmullRomArcResampler::new();
            let mut pts = Vec::new();
            for i in 0..=n {
                let x = 320.0 * (i as f32 / n as f32);
                let y = 100.0 + 40.0 * (x / 80.0).sin();
                let phase = if i == 0 {
                    StrokePhase::Down
                } else if i == n {
                    StrokePhase::Up
                } else {
                    StrokePhase::Move
                };
                resampler.push_point(
                    FilteredControlPoint {
                        pos: Vec2::new(x, y),
                        pressure: 0.7,
                        altitude: 1.0,
                        azimuth: 0.5,
                        barrel_rotation: 0.0,
                        time_sec: i as f64 * dt,
                        pointer_kind: PointerKind::Pen,
                    },
                    phase,
                    spacing,
                    &mut pts,
                );
            }
            pts
        };

        let slow = trace(80, 0.016);
        let fast = trace(10, 0.004);

        // Both slow and fast sweeps should emit nearly identical dab counts and uniform ~8 px step!
        assert!(
            (slow.len() as isize - fast.len() as isize).abs() <= 2,
            "dab count should be invariant to stylus speed: slow={}, fast={}",
            slow.len(),
            fast.len()
        );

        for (label, seq) in [("slow", &slow), ("fast", &fast)] {
            assert!(seq.first().unwrap().is_start);
            assert!(seq.last().unwrap().is_end);
            // Interior consecutive Euclidean chord distances on this gentle curve must closely match 8 px.
            for win in seq[1..seq.len() - 1].windows(2) {
                let d = win[0].pos.distance(win[1].pos);
                assert!(
                    (7.2..=8.2).contains(&d),
                    "{label} trace interior dab spacing deviated from 8.0 px: got {d:.3}"
                );
            }
        }
    }

    #[test]
    fn resampler_emits_oriented_dab0_on_first_move_and_single_tap_on_stationary_up() {
        let spacing = |_: f32, _: PointerKind| 6.0f32;
        let mk_pt = |x: f32, y: f32, pressure: f32, time_sec: f64| FilteredControlPoint {
            pos: Vec2::new(x, y),
            pressure,
            altitude: FRAC_PI_2,
            azimuth: 0.0,
            barrel_rotation: 0.0,
            time_sec,
            pointer_kind: PointerKind::Pen,
        };

        // 1. Stationary single-tap (Down -> zero-move Move -> Up with 0.0 pressure) emits 1 centered point.
        let mut r = CatmullRomArcResampler::new();
        let mut pts = Vec::new();
        r.push_point(
            mk_pt(80.0, 90.0, 0.45, 0.00),
            StrokePhase::Down,
            spacing,
            &mut pts,
        );
        assert!(pts.is_empty());
        r.push_point(
            mk_pt(80.0, 90.0, 0.72, 0.01),
            StrokePhase::Move,
            spacing,
            &mut pts,
        );
        assert!(pts.is_empty());
        r.push_point(
            mk_pt(80.0, 90.0, 0.00, 0.02),
            StrokePhase::Up,
            spacing,
            &mut pts,
        );
        assert_eq!(pts.len(), 1);
        assert!(pts[0].is_start && pts[0].is_end);
        assert_eq!(pts[0].pos, Vec2::new(80.0, 90.0));
        assert_eq!(pts[0].vel, Vec2::ZERO);
        assert!((pts[0].pressure - 0.72).abs() < 1e-6);

        // 2. Diagonal stroke starts emitting at dab 0 with exact forward chord tangent & velocity on Move 1.
        pts.clear();
        r.push_point(
            mk_pt(10.0, 20.0, 0.6, 0.00),
            StrokePhase::Down,
            spacing,
            &mut pts,
        );
        assert!(pts.is_empty());
        r.push_point(
            mk_pt(40.0, 60.0, 0.6, 0.02),
            StrokePhase::Move,
            spacing,
            &mut pts,
        );
        assert_eq!(pts.len(), 1);
        assert!(pts[0].is_start && !pts[0].is_end);
        assert_eq!(pts[0].pos, Vec2::new(10.0, 20.0));
        let want_dir = Vec2::new(30.0, 40.0).normalize();
        assert!((pts[0].tangent - want_dir).length() < 1e-5);
        assert!(pts[0].vel.length() > 100.0);
    }

    #[test]
    fn smoothing_and_resampler_handle_nan_inf_and_zero_dt_without_hanging() {
        let bez = centripetal_catmull_rom_segment(
            Vec2::new(f32::NAN, 0.0),
            Vec2::new(10.0, 20.0),
            Vec2::new(f32::INFINITY, 30.0),
            Vec2::new(40.0, f32::NEG_INFINITY),
        );
        assert!(bez.p0.x.is_finite() && bez.p3.y.is_finite());

        let mut smoother = CircularWindowSmoother::new(4);
        let mut resampler = CatmullRomArcResampler::new();
        let mut pts = Vec::new();
        let bad_pts = [
            FilteredControlPoint {
                pos: Vec2::new(f32::NAN, 10.0),
                pressure: f32::NAN,
                altitude: f32::INFINITY,
                azimuth: f32::NAN,
                barrel_rotation: f32::NEG_INFINITY,
                time_sec: f64::NAN,
                pointer_kind: PointerKind::Pen,
            },
            FilteredControlPoint {
                pos: Vec2::new(1e20, 20.0),
                pressure: 0.5,
                altitude: 0.8,
                azimuth: 0.1,
                barrel_rotation: 0.2,
                time_sec: f64::NAN,
                pointer_kind: PointerKind::Pen,
            },
            FilteredControlPoint {
                pos: Vec2::new(1e20 + 50.0, 40.0),
                pressure: 0.5,
                altitude: 0.8,
                azimuth: 0.2,
                barrel_rotation: 0.3,
                time_sec: 0.0,
                pointer_kind: PointerKind::Pen,
            },
        ];
        for (i, pt) in bad_pts.into_iter().enumerate() {
            let phase = match i {
                0 => StrokePhase::Down,
                2 => StrokePhase::Up,
                _ => StrokePhase::Move,
            };
            let smoothed = smoother.push(pt, phase);
            assert!(smoothed.pos.is_finite());
            assert!(smoothed.pressure.is_finite());
            assert!(smoothed.azimuth.is_finite());
            resampler.push_point(smoothed, phase, |_, _| 4.0, &mut pts);
        }
        assert!(!pts.is_empty());
        for p in &pts {
            assert!(p.pos.is_finite() && p.vel.is_finite() && p.tangent.is_finite());
            assert!(p.pressure.is_finite() && p.azimuth.is_finite());
        }
    }
}
