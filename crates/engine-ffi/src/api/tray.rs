//! Sculpted porcelain mixing tray geometry, stroking, sampling, and RGBA8 preview FFI entry points.

use core::slice;

use engine_core::{MixingTrayToolMode, MAX_PIGMENT_SLOTS};
use engine_gpu::WatercolorEngine;

use crate::convert::{parse_enum, sanitize_f32};
use crate::guard::{ffi_guard, with_engine_mut, AvppEngine, AvppEngineBody};
use crate::status::{set_last_error, status_from_engine_error, AvppStatus};
use crate::types::{AvppMixingTrayMode, AvppRecipeC};
use crate::MIXING_TRAY_RGBA8_BYTES;

/// Return the native Retina pixel width/height (`672`) of the sculpted porcelain mixing tray texture.
#[no_mangle]
pub extern "C" fn engine_mixing_tray_size() -> u32 {
    ffi_guard(
        "engine_mixing_tray_size",
        0,
        WatercolorEngine::mixing_tray_dimension,
    )
}

/// Return the exact normalized mixing tray brush radius (`radius / tray_width`) matching WGSL.
/// Returns `0.0` and sets `AvppStatus::InvalidArgument` if `mode` is out of range.
#[no_mangle]
pub extern "C" fn engine_mixing_tray_brush_radius_norm(pressure: f32, mode: u32) -> f32 {
    ffi_guard("engine_mixing_tray_brush_radius_norm", 0.0, || {
        let Some(parsed_mode) = parse_enum::<AvppMixingTrayMode, MixingTrayToolMode>(
            "engine_mixing_tray_brush_radius_norm",
            "mode",
            mode,
        ) else {
            return 0.0;
        };
        WatercolorEngine::mixing_tray_brush_radius_norm(sanitize_f32(pressure, 0.68), parsed_mode)
    })
}

/// Write exact logical `[0..512]` `(x, y)` centers for all 5 sculpted porcelain mixing wells
/// (`[x0, y0, x1, y1, ..., x4, y4]`) into `out_xy` (at least `max_wells * 2` floats).
/// Returns the number of wells written (5 when `out_xy` is non-null and `max_wells >= 5`, or 5 total count if `out_xy` is null).
///
/// # Safety
/// If `out_xy` is non-null, it must point to at least `max_wells * 2` writable `f32` values.
#[no_mangle]
pub unsafe extern "C" fn engine_mixing_tray_well_centers(out_xy: *mut f32, max_wells: u32) -> u32 {
    ffi_guard("engine_mixing_tray_well_centers", 0, || {
        let centers = WatercolorEngine::mixing_tray_well_centers();
        if out_xy.is_null() {
            return centers.len() as u32;
        }
        if !out_xy.is_aligned() {
            set_last_error(
                AvppStatus::InvalidArgument,
                "engine_mixing_tray_well_centers: misaligned output buffer pointer",
            );
            return 0;
        }
        let n = (max_wells as usize).min(centers.len());
        if n == 0 {
            return 0;
        }
        // SAFETY: `out_xy` is non-null, properly aligned for `f32`, `n > 0`, and caller
        // guarantees at least `max_wells * 2 >= n * 2` writable `f32` elements.
        let dst = unsafe { slice::from_raw_parts_mut(out_xy, n * 2) };
        for (i, c) in centers.iter().take(n).enumerate() {
            dst[i * 2] = c[0];
            dst[i * 2 + 1] = c[1];
        }
        n as u32
    })
}

/// Snap any logical `[0..512]` mixing tray coordinate cleanly inside the nearest porcelain well,
/// returning `well_id` (`0..=4`) and writing the snapped `(x, y)` to `out_x` / `out_y`.
///
/// # Safety
/// `out_x` and `out_y`, when non-null, must be valid writable `f32` pointers.
#[no_mangle]
pub unsafe extern "C" fn engine_mixing_tray_snap_point(
    x: f32,
    y: f32,
    out_x: *mut f32,
    out_y: *mut f32,
) -> u32 {
    ffi_guard("engine_mixing_tray_snap_point", 0, || {
        if (!out_x.is_null() && !out_x.is_aligned()) || (!out_y.is_null() && !out_y.is_aligned()) {
            set_last_error(
                AvppStatus::InvalidArgument,
                "engine_mixing_tray_snap_point: misaligned output pointer",
            );
            return 0;
        }
        let ([sx, sy], well_id) = WatercolorEngine::snap_mixing_tray_point(
            sanitize_f32(x, 256.0),
            sanitize_f32(y, 256.0),
        );
        if !out_x.is_null() {
            // SAFETY: `out_x` is non-null, aligned, and caller guarantees it is writable.
            unsafe {
                *out_x = sx;
            }
        }
        if !out_y.is_null() {
            // SAFETY: `out_y` is non-null, aligned, and caller guarantees it is writable.
            unsafe {
                *out_y = sy;
            }
        }
        well_id
    })
}

/// Stroke on the ceramic mixing tray using logical tray coordinates in `[0.0, 512.0]`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_stroke_mixing_tray(
    engine: *mut AvppEngine,
    x: f32,
    y: f32,
    prev_x: f32,
    prev_y: f32,
    pressure: f32,
    is_start: bool,
) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_stroke_mixing_tray", engine, (), |eng| {
            let cx = sanitize_f32(x, 256.0).clamp(0.0, 512.0);
            let cy = sanitize_f32(y, 256.0).clamp(0.0, 512.0);
            let px = sanitize_f32(prev_x, cx).clamp(0.0, 512.0);
            let py = sanitize_f32(prev_y, cy).clamp(0.0, 512.0);
            let p = sanitize_f32(pressure, 0.6).clamp(0.0, 1.0);
            eng.inner.stroke_mixing_tray(cx, cy, px, py, p, is_start);
        });
    }
}

/// Stroke the sculpted porcelain mixing tray with an explicit interactive mode
/// (`MixBrush`, `WaterDropper`, `CleanWipe`, or `SampleOnly`).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_stroke_mixing_tray_mode(
    engine: *mut AvppEngine,
    x: f32,
    y: f32,
    prev_x: f32,
    prev_y: f32,
    pressure: f32,
    is_start: bool,
    mode: u32,
) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_stroke_mixing_tray_mode", engine, (), |eng| {
            let Some(parsed_mode) = parse_enum::<AvppMixingTrayMode, MixingTrayToolMode>(
                "engine_stroke_mixing_tray_mode",
                "mode",
                mode,
            ) else {
                return;
            };
            let cx = sanitize_f32(x, 256.0).clamp(0.0, 512.0);
            let cy = sanitize_f32(y, 256.0).clamp(0.0, 512.0);
            let px = sanitize_f32(prev_x, cx).clamp(0.0, 512.0);
            let py = sanitize_f32(prev_y, cy).clamp(0.0, 512.0);
            let p = sanitize_f32(pressure, 0.6).clamp(0.0, 1.0);
            eng.inner
                .stroke_mixing_tray_with_mode(cx, cy, px, py, p, is_start, parsed_mode);
        });
    }
}

/// Deposit a fresh luminous dollop of pigment `slot (0..15)` directly into a porcelain mixing well
/// at logical coordinate `(x, y)` in `[0.0, 512.0]`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_deposit_pigment_on_tray(
    engine: *mut AvppEngine,
    slot: u32,
    x: f32,
    y: f32,
    water: f32,
    load: f32,
) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_deposit_pigment_on_tray", engine, (), |eng| {
            if slot >= MAX_PIGMENT_SLOTS as u32 {
                set_last_error(
                    AvppStatus::InvalidArgument,
                    format!(
                        "engine_deposit_pigment_on_tray: pigment slot {slot} out of range (expected 0..{MAX_PIGMENT_SLOTS})"
                    ),
                );
                return;
            }
            let cx = sanitize_f32(x, 256.0).clamp(0.0, 512.0);
            let cy = sanitize_f32(y, 256.0).clamp(0.0, 512.0);
            let w = sanitize_f32(water, 0.65).clamp(0.05, 1.0);
            let l = sanitize_f32(load, 0.80).clamp(0.10, 1.0);
            eng.inner.deposit_pigment_on_mixing_tray(slot, cx, cy, w, l);
        });
    }
}

/// Commit an in-progress mixing tray stroke into the document Undo history.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_commit_mixing_tray_stroke(engine: *mut AvppEngine) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_commit_mixing_tray_stroke", engine, (), |eng| {
            eng.inner.commit_mixing_tray_stroke();
        });
    }
}

/// Sample the physical pigment recipe from logical tray coordinates `[0.0, 512.0]`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_sample_mixing_tray(
    engine: *mut AvppEngine,
    x: f32,
    y: f32,
) -> AvppRecipeC {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut(
            "engine_sample_mixing_tray",
            engine,
            AvppRecipeC::default(),
            |eng| {
                let cx = sanitize_f32(x, 256.0).clamp(0.0, 512.0);
                let cy = sanitize_f32(y, 256.0).clamp(0.0, 512.0);
                AvppRecipeC::from(eng.inner.sample_mixing_tray(cx, cy))
            },
        )
    }
}

/// Wipe the ceramic mixing tray clean.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_clear_mixing_tray(engine: *mut AvppEngine) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_clear_mixing_tray", engine, (), |eng| {
            eng.inner.clear_mixing_tray();
        });
    }
}

/// Render the sculpted porcelain mixing tray into a caller-allocated RGBA8 buffer
/// (`MIXING_TRAY_RGBA8_BYTES` = `672 * 672 * 4` bytes).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`, and `out_buf` must point to at least `buf_len`
/// writable bytes (`buf_len >= MIXING_TRAY_RGBA8_BYTES`).
#[no_mangle]
pub unsafe extern "C" fn engine_render_mixing_tray_rgba8(
    engine: *mut AvppEngine,
    out_buf: *mut u8,
    buf_len: usize,
) -> bool {
    let body = |eng: &mut AvppEngineBody| {
        if out_buf.is_null() {
            set_last_error(
                AvppStatus::InvalidArgument,
                "engine_render_mixing_tray_rgba8: null output buffer",
            );
            return false;
        }
        if buf_len < MIXING_TRAY_RGBA8_BYTES {
            set_last_error(
                AvppStatus::BufferTooSmall,
                format!(
                    "engine_render_mixing_tray_rgba8: buffer length {buf_len} < required {MIXING_TRAY_RGBA8_BYTES} bytes"
                ),
            );
            return false;
        }
        match eng.inner.render_mixing_tray_rgba8() {
            Ok(bytes) if bytes.len() == MIXING_TRAY_RGBA8_BYTES => {
                // SAFETY: `out_buf` is non-null, `u8` has alignment 1, and caller guarantees
                // `buf_len >= MIXING_TRAY_RGBA8_BYTES` writable bytes.
                let dst = unsafe { slice::from_raw_parts_mut(out_buf, MIXING_TRAY_RGBA8_BYTES) };
                dst.copy_from_slice(&bytes);
                true
            }
            Ok(bytes) => {
                let msg = format!(
                    "engine_render_mixing_tray_rgba8: unexpected byte length {} (expected {MIXING_TRAY_RGBA8_BYTES})",
                    bytes.len()
                );
                log::warn!("{msg}");
                set_last_error(AvppStatus::GpuError, msg);
                false
            }
            Err(err) => {
                let msg = format!("engine_render_mixing_tray_rgba8 failed: {err}");
                log::warn!("{msg}");
                set_last_error(status_from_engine_error(&err, false), msg);
                false
            }
        }
    };
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe { with_engine_mut("engine_render_mixing_tray_rgba8", engine, false, body) }
}
