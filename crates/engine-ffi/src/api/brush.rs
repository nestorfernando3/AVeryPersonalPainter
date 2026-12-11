//! Brush selection, pigment recipes, custom pigments, brush dynamics, and preview FFI entry points.

use core::ffi::c_char;
use core::slice;
use std::borrow::Cow;

use engine_core::{CustomOpacityLevel, PigmentId, PigmentRecipe, ToolKind};

use crate::convert::{decode_p3_transfer_to_linear, parse_enum, read_c_str_lossy, sanitize_f32};
use crate::guard::{with_engine_mut, with_engine_ref, AvppEngine, AvppEngineBody};
use crate::status::{set_last_error, status_from_engine_error, AvppStatus};
use crate::types::{
    AvppBrushDynamicsC, AvppCustomOpacityLevel, AvppPigmentId, AvppRecipeC, AvppToolKind,
};

/// Select the active painting instrument.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_tool(engine: *mut AvppEngine, tool: u32) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_tool", engine, (), |eng| {
            if let Some(parsed) =
                parse_enum::<AvppToolKind, ToolKind>("engine_set_tool", "tool", tool)
            {
                eng.inner.set_tool(parsed);
            }
        });
    }
}

/// Select the active traditional pigment.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_pigment(engine: *mut AvppEngine, pigment: u32) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_pigment", engine, (), |eng| {
            if let Some(parsed) =
                parse_enum::<AvppPigmentId, PigmentId>("engine_set_pigment", "pigment", pigment)
            {
                eng.inner.set_pigment(parsed);
            }
        });
    }
}

/// Set the full 16-slot active pigment recipe, water ratio, and pigment load.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_pigment_recipe(engine: *mut AvppEngine, recipe: AvppRecipeC) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_pigment_recipe", engine, (), |eng| {
            eng.inner.set_pigment_recipe(PigmentRecipe::from(recipe));
        });
    }
}

/// Query the active 16-slot pigment recipe.
///
/// # Safety
/// `engine` must be null or a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_get_pigment_recipe(engine: *const AvppEngine) -> AvppRecipeC {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_ref(
            "engine_get_pigment_recipe",
            engine,
            AvppRecipeC::default(),
            |eng| AvppRecipeC::from(eng.inner.active_recipe()),
        )
    }
}

/// Define a custom `+` pigment in slot `14` or `15` from transfer-encoded Display P3 RGB `[0..1]`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`, and `name_utf8` must be null or a valid
/// null-terminated C string.
#[no_mangle]
pub unsafe extern "C" fn engine_set_custom_pigment(
    engine: *mut AvppEngine,
    slot: u32,
    r: f32,
    g: f32,
    b: f32,
    opacity: u32,
    name_utf8: *const c_char,
) -> bool {
    let body = |eng: &mut AvppEngineBody| {
        if !(14..16).contains(&slot) {
            let msg =
                format!("engine_set_custom_pigment: slot {slot} out of range (expected 14 or 15)");
            log::warn!("{msg}");
            set_last_error(AvppStatus::InvalidArgument, msg);
            return false;
        }
        let Some(parsed_opacity) = parse_enum::<AvppCustomOpacityLevel, CustomOpacityLevel>(
            "engine_set_custom_pigment",
            "opacity",
            opacity,
        ) else {
            return false;
        };
        let color_p3 = decode_p3_transfer_to_linear(r, g, b);
        // SAFETY: Caller contract guarantees `name_utf8` is null or a valid NUL-terminated C string.
        let name = unsafe { read_c_str_lossy(name_utf8) }
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(Cow::Borrowed("Personalizado"));
        match eng
            .inner
            .set_custom_pigment(slot as usize, color_p3, parsed_opacity, name.as_ref())
        {
            Ok(_) => true,
            Err(err) => {
                let msg = format!("engine_set_custom_pigment failed: {err}");
                log::warn!("{msg}");
                set_last_error(status_from_engine_error(&err, false), msg);
                false
            }
        }
    };
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe { with_engine_mut("engine_set_custom_pigment", engine, false, body) }
}

/// Rinse the brush in the water jar (clears pigment load to `0`, hydrates cleanly).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_rinse_brush(engine: *mut AvppEngine) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_rinse_brush", engine, (), |eng| {
            eng.inner.rinse_brush();
        });
    }
}

/// Set brush diameter in canvas pixels.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_brush_size(engine: *mut AvppEngine, size_px: f32) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_brush_size", engine, (), |eng| {
            eng.inner.set_brush_size(sanitize_f32(size_px, 48.0));
        });
    }
}

/// Set brush water/humidity level in `[0.0, 1.0]`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_brush_water(engine: *mut AvppEngine, water: f32) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_brush_water", engine, (), |eng| {
            eng.inner.set_brush_water(sanitize_f32(water, 0.65));
        });
    }
}

/// Set brush pigment load in `[0.0, 1.0]`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_brush_load(engine: *mut AvppEngine, load: f32) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_brush_load", engine, (), |eng| {
            eng.inner.set_brush_load(sanitize_f32(load, 0.72));
        });
    }
}

/// Update active brush dynamics (opacity/body, flow, granulation boost, spacing scale, jitter).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_brush_dynamics(
    engine: *mut AvppEngine,
    dynamics: AvppBrushDynamicsC,
) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_brush_dynamics", engine, (), |eng| {
            eng.inner.set_brush_dynamics(dynamics.into());
        });
    }
}

/// Query active brush dynamics.
///
/// # Safety
/// `engine` must be null or a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_get_brush_dynamics(
    engine: *const AvppEngine,
) -> AvppBrushDynamicsC {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_ref(
            "engine_get_brush_dynamics",
            engine,
            AvppBrushDynamicsC::default(),
            |eng| AvppBrushDynamicsC::from(eng.inner.brush_dynamics()),
        )
    }
}

/// Render an authentic GPU real-media stroke preview strip (`width * height * 4` RGBA8 bytes)
/// for any of the 18 studio brushes on natural cotton paper.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`, and `out_buf` must point to at least
/// `buf_len` writable bytes (`buf_len >= width * height * 4`).
#[no_mangle]
pub unsafe extern "C" fn engine_render_brush_preview_rgba8(
    engine: *mut AvppEngine,
    tool: u32,
    width: u32,
    height: u32,
    out_buf: *mut u8,
    buf_len: usize,
) -> bool {
    let body = |eng: &mut AvppEngineBody| {
        let Some(parsed_tool) =
            parse_enum::<AvppToolKind, ToolKind>("engine_render_brush_preview_rgba8", "tool", tool)
        else {
            return false;
        };
        let w = width.clamp(64, 512);
        let h = height.clamp(24, 256);
        let expected = (w as usize) * (h as usize) * 4;
        if out_buf.is_null() {
            set_last_error(
                AvppStatus::InvalidArgument,
                "engine_render_brush_preview_rgba8: null output buffer",
            );
            return false;
        }
        if buf_len < expected {
            set_last_error(
                AvppStatus::BufferTooSmall,
                format!(
                    "engine_render_brush_preview_rgba8: buffer length {buf_len} < required {expected} bytes"
                ),
            );
            return false;
        }
        match eng.inner.render_brush_preview_rgba8(parsed_tool, w, h) {
            Ok(bytes) if bytes.len() == expected => {
                // SAFETY: `out_buf` is non-null, `u8` has alignment 1, and caller guarantees
                // `buf_len >= expected` writable bytes.
                let dst = unsafe { slice::from_raw_parts_mut(out_buf, expected) };
                dst.copy_from_slice(&bytes);
                true
            }
            Ok(bytes) => {
                let msg = format!(
                    "engine_render_brush_preview_rgba8: unexpected byte length {} (expected {expected})",
                    bytes.len()
                );
                log::warn!("{msg}");
                set_last_error(AvppStatus::GpuError, msg);
                false
            }
            Err(err) => {
                let msg = format!("engine_render_brush_preview_rgba8 failed: {err}");
                log::warn!("{msg}");
                set_last_error(status_from_engine_error(&err, false), msg);
                false
            }
        }
    };
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe { with_engine_mut("engine_render_brush_preview_rgba8", engine, false, body) }
}
