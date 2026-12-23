//! Stroke ingestion, stabilization, pressure curves, gravity, drying, and canvas wash FFI entry points.

use core::slice;

use engine_stroke::{PressureCurvePreset, StabilizationMode, StrokeSymmetry};

use crate::convert::{parse_enum, sanitize_f32, stroke_sample_from_c};
use crate::guard::{with_engine_mut, AvppEngine, AvppEngineBody};
use crate::status::{set_last_error, AvppStatus};
use crate::types::{AvppPressurePreset, AvppStabilizationMode, StrokeSampleC};

const MAX_STROKE_SAMPLE_BATCH: usize = isize::MAX as usize / core::mem::size_of::<StrokeSampleC>();

/// Set stroke stabilization mode (Direct 1€ Filter vs. Smooth Circular).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_stabilization(engine: *mut AvppEngine, mode: u32) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_stabilization", engine, (), |eng| {
            if let Some(parsed) = parse_enum::<AvppStabilizationMode, StabilizationMode>(
                "engine_set_stabilization",
                "mode",
                mode,
            ) {
                eng.inner.set_stabilization(parsed);
            }
        });
    }
}

/// Set global pressure curve preset.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_pressure_preset(engine: *mut AvppEngine, preset: u32) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_pressure_preset", engine, (), |eng| {
            if let Some(parsed) = parse_enum::<AvppPressurePreset, PressureCurvePreset>(
                "engine_set_pressure_preset",
                "preset",
                preset,
            ) {
                eng.inner.set_pressure_preset(parsed);
            }
        });
    }
}

/// Set custom monotone cubic Bezier pressure spline control points and deadzone.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_pressure_spline(
    engine: *mut AvppEngine,
    p1x: f32,
    p1y: f32,
    p2x: f32,
    p2y: f32,
    deadzone: f32,
) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_pressure_spline", engine, (), |eng| {
            let x1 = sanitize_f32(p1x, 0.33).clamp(0.02, 0.90);
            let y1 = sanitize_f32(p1y, 0.33).clamp(0.0, 1.0);
            let x2 = sanitize_f32(p2x, 0.66).clamp(x1 + 0.02, 0.98);
            let y2 = sanitize_f32(p2y, 0.66).clamp(0.0, 1.0);
            let dz = sanitize_f32(deadzone, 0.02).clamp(0.0, 0.20);
            eng.inner.set_pressure_spline(x1, y1, x2, y2, dz);
        });
    }
}

/// Set board tilt/gravity vector in `[-1.0, 1.0] x [-1.0, 1.0]`. `(0, 0)` is flat `0°`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_gravity(engine: *mut AvppEngine, tilt_x: f32, tilt_y: f32) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_gravity", engine, (), |eng| {
            eng.inner
                .set_gravity(sanitize_f32(tilt_x, 0.0), sanitize_f32(tilt_y, 0.0));
        });
    }
}

/// Mirror or repeat new strokes around the centre of the sheet.
///
/// `mode`: `0` off, `1` vertical axis, `2` horizontal axis, `3` both axes, `4` radial with
/// `segments` branches (clamped to `2..=12`). Unknown modes turn symmetry off.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_symmetry(engine: *mut AvppEngine, mode: u32, segments: u32) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_symmetry", engine, (), |eng| {
            eng.inner
                .set_symmetry(StrokeSymmetry::from_parts(mode, segments));
        });
    }
}

/// Pause or resume continuous evaporation while keeping fluid motion alive.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_drying_paused(engine: *mut AvppEngine, paused: bool) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_drying_paused", engine, (), |eng| {
            eng.inner.set_drying_paused(paused);
        });
    }
}

/// Set continuous evaporation speed multiplier in `[0.4, 2.5]`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_drying_speed(engine: *mut AvppEngine, speed: f32) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_drying_speed", engine, (), |eng| {
            eng.inner
                .set_drying_speed(sanitize_f32(speed, 1.0).clamp(0.4, 2.5));
        });
    }
}

/// Push a contiguous batch of raw stroke samples drained from the Swift ring buffer.
///
/// # Safety
/// `engine` must be valid, and `samples` must point to at least `count` valid `StrokeSampleC` items.
#[no_mangle]
pub unsafe extern "C" fn engine_push_stroke_samples(
    engine: *mut AvppEngine,
    samples: *const StrokeSampleC,
    count: usize,
) {
    let body = |eng: &mut AvppEngineBody| {
        if count == 0 {
            return;
        }
        if samples.is_null() {
            set_last_error(
                AvppStatus::InvalidArgument,
                "engine_push_stroke_samples: null samples pointer with non-zero count",
            );
            return;
        }
        if !samples.is_aligned() {
            set_last_error(
                AvppStatus::InvalidArgument,
                "engine_push_stroke_samples: misaligned StrokeSampleC pointer",
            );
            return;
        }
        if count > MAX_STROKE_SAMPLE_BATCH {
            set_last_error(
                AvppStatus::InvalidArgument,
                format!("engine_push_stroke_samples: count {count} exceeds maximum batch size"),
            );
            return;
        }
        // SAFETY: `samples` is non-null, properly aligned for `StrokeSampleC`, `count > 0`,
        // `count * size_of::<StrokeSampleC>() <= isize::MAX`, and caller guarantees readability.
        let raw = unsafe { slice::from_raw_parts(samples, count) };
        eng.scratch_samples.clear();
        if eng.scratch_samples.capacity() < count {
            eng.scratch_samples
                .reserve(count - eng.scratch_samples.len());
        }
        for s in raw {
            if let Some(converted) = stroke_sample_from_c(s) {
                eng.scratch_samples.push(converted);
            }
        }
        if !eng.scratch_samples.is_empty() {
            eng.inner.push_stroke_samples(&eng.scratch_samples);
        }
    };
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe { with_engine_mut("engine_push_stroke_samples", engine, (), body) };
}

/// Pre-wet the entire support uniformly with clean water.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_wet_entire_support(engine: *mut AvppEngine, amount: f32) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_wet_entire_support", engine, (), |eng| {
            eng.inner
                .wet_entire_support(sanitize_f32(amount, 0.5).clamp(0.0, 1.0));
        });
    }
}

/// Execute accelerated physical drying burst + clean transition to dry state.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_dry_instantly(engine: *mut AvppEngine) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_dry_instantly", engine, (), |eng| {
            eng.inner.dry_instantly();
        });
    }
}

/// Clear all wet and dry paint on the active layer/sheet.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_clear_canvas(engine: *mut AvppEngine) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_clear_canvas", engine, (), |eng| {
            eng.inner.clear_canvas();
        });
    }
}
