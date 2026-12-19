//! Adaptive 1€ Filter (Casiez, Roussel & Vogel, CHI 2012) for low-latency stylus
//! filtering of scalar signals, isotropic 2D positions, and periodic angles.

use core::f32::consts::{PI, TAU};

use glam::Vec2;

const MIN_DT: f32 = 1e-4;
const MAX_DT: f32 = 0.25;
const FALLBACK_DT: f32 = 1.0 / 240.0;

/// Compute the 1€ exponential smoothing factor `alpha` for cutoff frequency `cutoff_hz` (Hz)
/// and sample interval `dt_sec` (seconds). Division-by-zero safe for all non-negative inputs.
#[inline]
pub fn smoothing_factor(cutoff_hz: f32, dt_sec: f32) -> f32 {
    let cutoff = cutoff_hz.max(0.0);
    let dt = dt_sec.max(0.0);
    let r = TAU * cutoff * dt;
    if r <= 0.0 || !r.is_finite() {
        0.0
    } else {
        (r / (r + 1.0)).clamp(0.0, 1.0)
    }
}

/// Shortest signed angular difference `a - b` wrapped into `[-π, π)`.
#[inline]
pub fn wrap_signed_pi(delta: f32) -> f32 {
    if delta.is_finite() {
        (delta + PI).rem_euclid(TAU) - PI
    } else {
        0.0
    }
}

/// Normalize an angle in radians into `[0, 2π)`.
#[inline]
pub fn wrap_angle_tau(angle: f32) -> f32 {
    if angle.is_finite() {
        angle.rem_euclid(TAU)
    } else {
        0.0
    }
}

#[inline]
fn sanitize_dt(time_sec: f64, prev_time_sec: f64) -> f32 {
    let raw = time_sec - prev_time_sec;
    if !raw.is_finite() || raw <= 0.0 {
        FALLBACK_DT
    } else {
        (raw as f32).clamp(MIN_DT, MAX_DT)
    }
}

#[inline]
fn sanitize_param_min(v: f32, fallback: f32, min_val: f32) -> f32 {
    if v.is_finite() {
        v.max(min_val)
    } else {
        fallback
    }
}

/// Scalar adaptive 1€ Filter (Casiez et al. 2012).
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct OneEuroFilter {
    pub min_cutoff: f32,
    pub beta: f32,
    pub d_cutoff: f32,
    initialized: bool,
    x_prev: f32,
    dx_prev: f32,
    t_prev: f64,
}

impl OneEuroFilter {
    pub fn new(min_cutoff: f32, beta: f32, d_cutoff: f32) -> Self {
        Self {
            min_cutoff: sanitize_param_min(min_cutoff, 1.0, 0.01),
            beta: sanitize_param_min(beta, 0.0, 0.0),
            d_cutoff: sanitize_param_min(d_cutoff, 1.0, 0.01),
            initialized: false,
            x_prev: 0.0,
            dx_prev: 0.0,
            t_prev: 0.0,
        }
    }

    pub fn reset(&mut self) {
        self.initialized = false;
        self.x_prev = 0.0;
        self.dx_prev = 0.0;
        self.t_prev = 0.0;
    }

    pub fn filter(&mut self, value: f32, time_sec: f64) -> f32 {
        let x = if value.is_finite() { value } else { 0.0 };
        let t = if time_sec.is_finite() {
            time_sec
        } else {
            self.t_prev
        };
        if !self.initialized {
            self.initialized = true;
            self.x_prev = x;
            self.dx_prev = 0.0;
            self.t_prev = t;
            return x;
        }

        let dt = sanitize_dt(t, self.t_prev);
        let raw_dx = (x - self.x_prev) / dt;
        let dx = if raw_dx.is_finite() { raw_dx } else { 0.0 };
        let alpha_d = smoothing_factor(self.d_cutoff, dt);
        let edx_raw = self.dx_prev + alpha_d * (dx - self.dx_prev);
        let edx = if edx_raw.is_finite() { edx_raw } else { 0.0 };

        let min_cutoff = sanitize_param_min(self.min_cutoff, 1.0, 0.01);
        let beta = sanitize_param_min(self.beta, 0.0, 0.0);
        let cutoff = min_cutoff + beta * edx.abs();
        let alpha = smoothing_factor(cutoff, dt);
        let x_hat_raw = self.x_prev + alpha * (x - self.x_prev);
        let x_hat = if x_hat_raw.is_finite() { x_hat_raw } else { x };

        self.x_prev = x_hat;
        self.dx_prev = edx;
        self.t_prev = t;
        x_hat
    }
}

/// Rotationally isotropic 2D 1€ Filter using Euclidean speed magnitude `||edx||`
/// so diagonal and axis-aligned strokes receive identical adaptive cutoff.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct OneEuroFilter2D {
    pub min_cutoff: f32,
    pub beta: f32,
    pub d_cutoff: f32,
    initialized: bool,
    pos_prev: Vec2,
    vel_prev: Vec2,
    t_prev: f64,
}

impl OneEuroFilter2D {
    pub fn new(min_cutoff: f32, beta: f32, d_cutoff: f32) -> Self {
        Self {
            min_cutoff: sanitize_param_min(min_cutoff, 1.0, 0.01),
            beta: sanitize_param_min(beta, 0.0, 0.0),
            d_cutoff: sanitize_param_min(d_cutoff, 1.0, 0.01),
            initialized: false,
            pos_prev: Vec2::ZERO,
            vel_prev: Vec2::ZERO,
            t_prev: 0.0,
        }
    }

    pub fn reset(&mut self) {
        self.initialized = false;
        self.pos_prev = Vec2::ZERO;
        self.vel_prev = Vec2::ZERO;
        self.t_prev = 0.0;
    }

    pub fn filter(&mut self, pos: Vec2, time_sec: f64) -> Vec2 {
        let p = Vec2::new(
            if pos.x.is_finite() { pos.x } else { 0.0 },
            if pos.y.is_finite() { pos.y } else { 0.0 },
        );
        let t = if time_sec.is_finite() {
            time_sec
        } else {
            self.t_prev
        };
        if !self.initialized {
            self.initialized = true;
            self.pos_prev = p;
            self.vel_prev = Vec2::ZERO;
            self.t_prev = t;
            return p;
        }

        let dt = sanitize_dt(t, self.t_prev);
        let raw_vel = (p - self.pos_prev) / dt;
        let vel = if raw_vel.is_finite() {
            let len = raw_vel.length();
            if len.is_finite() {
                raw_vel
            } else {
                raw_vel.clamp_length_max(1e12)
            }
        } else {
            Vec2::ZERO
        };
        let alpha_d = smoothing_factor(self.d_cutoff, dt);
        let e_vel_raw = self.vel_prev.lerp(vel, alpha_d);
        let e_vel = if e_vel_raw.is_finite() && e_vel_raw.length().is_finite() {
            e_vel_raw
        } else {
            Vec2::ZERO
        };

        let min_cutoff = sanitize_param_min(self.min_cutoff, 1.0, 0.01);
        let beta = sanitize_param_min(self.beta, 0.0, 0.0);
        let cutoff = min_cutoff + beta * e_vel.length();
        let alpha = smoothing_factor(cutoff, dt);
        let p_hat_raw = self.pos_prev.lerp(p, alpha);
        let p_hat = if p_hat_raw.is_finite() { p_hat_raw } else { p };

        self.pos_prev = p_hat;
        self.vel_prev = e_vel;
        self.t_prev = t;
        p_hat
    }
}

/// Circular-safe 1€ Filter for periodic angles in radians (`azimuth`, `barrel_rotation`).
///
/// Tracks continuous unwrapped phase so crossings over `0` / `2π` behave identically
/// to crossings over `π` with zero wrap-around jump or `(0, 0)` singularity.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct CircularOneEuroFilter {
    inner: OneEuroFilter,
    initialized: bool,
    unwrapped_raw: f32,
}

impl CircularOneEuroFilter {
    pub fn new(min_cutoff: f32, beta: f32, d_cutoff: f32) -> Self {
        Self {
            inner: OneEuroFilter::new(min_cutoff, beta, d_cutoff),
            initialized: false,
            unwrapped_raw: 0.0,
        }
    }

    pub fn reset(&mut self) {
        self.inner.reset();
        self.initialized = false;
        self.unwrapped_raw = 0.0;
    }

    pub fn filter(&mut self, angle_rad: f32, time_sec: f64) -> f32 {
        let a = wrap_angle_tau(angle_rad);
        if !self.initialized {
            self.initialized = true;
            self.unwrapped_raw = a;
            return wrap_angle_tau(self.inner.filter(a, time_sec));
        }

        let delta = wrap_signed_pi(a - self.unwrapped_raw);
        self.unwrapped_raw += delta;
        wrap_angle_tau(self.inner.filter(self.unwrapped_raw, time_sec))
    }
}

/// Complete bank of tuned 1€ filters for `DirectOneEuro` stylus stabilization.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct StrokeOneEuroBank {
    pub pos: OneEuroFilter2D,
    pub pressure: OneEuroFilter,
    pub altitude: OneEuroFilter,
    pub azimuth: CircularOneEuroFilter,
    pub barrel_rotation: CircularOneEuroFilter,
}

impl Default for StrokeOneEuroBank {
    fn default() -> Self {
        Self {
            // Tuned for 120–240 Hz tablet/Sidecar input: quiet slow lines, crisp fast gestures.
            pos: OneEuroFilter2D::new(2.0, 0.018, 1.0),
            pressure: OneEuroFilter::new(3.2, 0.08, 1.0),
            altitude: OneEuroFilter::new(2.6, 0.04, 1.0),
            azimuth: CircularOneEuroFilter::new(2.4, 0.04, 1.0),
            barrel_rotation: CircularOneEuroFilter::new(2.4, 0.04, 1.0),
        }
    }
}

impl StrokeOneEuroBank {
    pub fn reset(&mut self) {
        self.pos.reset();
        self.pressure.reset();
        self.altitude.reset();
        self.azimuth.reset();
        self.barrel_rotation.reset();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_euro_damps_slow_jitter_while_tracking_fast_ramps() {
        let mut slow_filter = OneEuroFilter::new(1.5, 0.02, 1.0);
        let mut max_dev = 0.0f32;
        for i in 0..80 {
            let t = i as f64 / 120.0;
            let jitter = if i % 2 == 0 { 1.0 } else { -1.0 };
            let y = slow_filter.filter(100.0 + jitter, t);
            if i > 20 {
                max_dev = max_dev.max((y - 100.0).abs());
            }
        }
        assert!(
            max_dev < 0.25,
            "1€ filter should strongly damp high-frequency slow jitter (max_dev={max_dev})"
        );

        // Fast ramp: adaptive cutoff rises so tracking lag stays tiny.
        let mut fast_filter = OneEuroFilter::new(1.5, 0.05, 1.0);
        let mut last_err = 0.0f32;
        for i in 0..60 {
            let t = i as f64 / 120.0;
            let target = 2000.0 * t as f32;
            let y = fast_filter.filter(target, t);
            last_err = (target - y).abs();
        }
        assert!(
            last_err < 12.0,
            "1€ filter adaptive cutoff must minimize lag on fast gestures (err={last_err})"
        );
    }

    #[test]
    fn circular_one_euro_crosses_zero_two_pi_without_jump() {
        let mut filter = CircularOneEuroFilter::new(2.0, 0.04, 1.0);
        let inputs = [
            TAU - 0.08,
            TAU - 0.04,
            TAU - 0.01,
            0.02,
            0.05,
            0.08,
            0.03,
            TAU - 0.02,
        ];
        let mut prev = filter.filter(inputs[0], 0.0);
        for (idx, &ang) in inputs.iter().enumerate().skip(1) {
            let out = filter.filter(ang, idx as f64 / 120.0);
            assert!((0.0..TAU).contains(&out));
            let step = wrap_signed_pi(out - prev).abs();
            assert!(
                step < 0.15,
                "wrap-around jump detected at step {idx}: prev={prev}, out={out}, step={step}"
            );
            prev = out;
        }
    }

    #[test]
    fn one_euro_handles_duplicate_or_non_monotonic_timestamps_without_nan() {
        let mut f = OneEuroFilter2D::new(2.0, 0.02, 1.0);
        let p0 = f.filter(Vec2::new(10.0, 20.0), 1.0);
        let p1 = f.filter(Vec2::new(15.0, 25.0), 1.0); // dt == 0
        let p2 = f.filter(Vec2::new(20.0, 30.0), 0.5); // backwards timestamp
        assert!(p0.is_finite() && p1.is_finite() && p2.is_finite());

        let mut f1 = OneEuroFilter::new(f32::NAN, f32::INFINITY, f32::NEG_INFINITY);
        let a = f1.filter(1e37, f64::NAN);
        let b = f1.filter(0.0, 0.0001);
        let c = f1.filter(f32::NAN, 0.001);
        assert!(a.is_finite() && b.is_finite() && c.is_finite());

        let mut f2 = OneEuroFilter2D::new(f32::NAN, f32::INFINITY, 1.0);
        let q0 = f2.filter(Vec2::new(1e37, -1e37), f64::INFINITY);
        let q1 = f2.filter(Vec2::new(0.0, 0.0), 0.0001);
        let q2 = f2.filter(Vec2::new(f32::NAN, f32::INFINITY), 0.001);
        assert!(q0.is_finite() && q1.is_finite() && q2.is_finite());
    }
}
