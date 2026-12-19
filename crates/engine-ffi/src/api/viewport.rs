//! Surface, viewport camera, canvas preset, theme, and render mode FFI entry points.

use engine_core::{CanvasSizePreset, StudioTheme};
use engine_gpu::{RenderMode, ViewportTransform};

use crate::convert::{parse_custom_canvas_dims, parse_enum, sanitize_f32};
use crate::guard::{with_engine_mut, AvppEngine};
use crate::status::record_engine_error;
use crate::types::{
    AvppCanvasPreset, AvppRenderMode, AvppSafeInsetsC, AvppStudioTheme, ViewportStateC,
};

/// Notify the engine that the host `CAMetalLayer` drawable size changed.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_resize_surface(
    engine: *mut AvppEngine,
    width: u32,
    height: u32,
    scale_factor: f32,
) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_resize_surface", engine, (), |eng| {
            eng.inner.resize_surface(
                width.max(1),
                height.max(1),
                sanitize_f32(scale_factor, 1.0).max(1.0),
            );
        });
    }
}

/// Switch canvas resolution preset (`2K`, `4K`, `A4`, `3:2`).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_canvas_preset(engine: *mut AvppEngine, preset: u32) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_canvas_preset", engine, (), |eng| {
            if let Some(parsed) = parse_enum::<AvppCanvasPreset, CanvasSizePreset>(
                "engine_set_canvas_preset",
                "preset",
                preset,
            ) {
                if let Err(err) = eng.inner.set_canvas_preset(parsed) {
                    record_engine_error("engine_set_canvas_preset", &eng.inner, &err, false);
                }
            }
        });
    }
}

/// Switch canvas dimensions to a validated custom size (`[512, 8192]`, `64 px` multiple, `<= 4096` tiles).
/// Returns `true` on success; on invalid bounds, preserves the active document and records `InvalidArgument`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_canvas_preset_custom(
    engine: *mut AvppEngine,
    width: u32,
    height: u32,
) -> bool {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_canvas_preset_custom", engine, false, |eng| {
            let Some((cw, ch)) =
                parse_custom_canvas_dims("engine_set_canvas_preset_custom", width, height)
            else {
                return false;
            };
            match eng.inner.set_canvas_preset(CanvasSizePreset::Custom {
                width: cw,
                height: ch,
            }) {
                Ok(()) => true,
                Err(err) => {
                    record_engine_error("engine_set_canvas_preset_custom", &eng.inner, &err, false);
                    false
                }
            }
        })
    }
}

/// Update camera viewport transform (pan, zoom, rotation, horizontal flip).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_viewport(engine: *mut AvppEngine, state: ViewportStateC) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_viewport", engine, (), |eng| {
            eng.inner.set_viewport(ViewportTransform::from(state));
        });
    }
}

/// Set safe viewport margins (in logical points) reserved by floating studio chrome.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_viewport_safe_insets(
    engine: *mut AvppEngine,
    insets: AvppSafeInsetsC,
) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_viewport_safe_insets", engine, (), |eng| {
            eng.inner.set_viewport_safe_insets(insets.into());
        });
    }
}

/// Set neutral studio desk surround theme (`LightStone` / `DarkNeutral`).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_studio_theme(engine: *mut AvppEngine, theme: u32) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_studio_theme", engine, (), |eng| {
            if let Some(parsed) = parse_enum::<AvppStudioTheme, StudioTheme>(
                "engine_set_studio_theme",
                "theme",
                theme,
            ) {
                eng.inner.set_studio_theme(parsed);
            }
        });
    }
}

/// Toggle viewport rendering between Studio Paper and auxiliary Moisture Map.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_render_mode(engine: *mut AvppEngine, mode: u32) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_render_mode", engine, (), |eng| {
            if let Some(parsed) =
                parse_enum::<AvppRenderMode, RenderMode>("engine_set_render_mode", "mode", mode)
            {
                eng.inner.set_render_mode(parsed);
            }
        });
    }
}
