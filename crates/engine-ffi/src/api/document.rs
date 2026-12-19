//! Document lifecycle, paper support, undo/redo, `.avpp` I/O, and image export FFI entry points.

use core::ffi::{c_char, c_void};

use engine_core::{CanvasSizePreset, ExportFormat, SupportKind};

use crate::convert::{parse_custom_canvas_dims, parse_enum, read_c_path, sanitize_f32};
use crate::guard::{with_engine_mut, with_engine_ref, AvppEngine, AvppEngineBody};
use crate::status::{record_engine_error, set_last_error, AvppStatus};
use crate::types::{
    AvppCanvasPreset, AvppExportFormat, AvppProgressCallback, AvppSupportKind, AvppTimelapseResultC,
};

/// Switch physical cotton paper support and paper warmth (`0.0..1.0`).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_support(engine: *mut AvppEngine, kind: u32, warmth: f32) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_support", engine, (), |eng| {
            if let Some(parsed_kind) =
                parse_enum::<AvppSupportKind, SupportKind>("engine_set_support", "kind", kind)
            {
                eng.inner
                    .set_support(parsed_kind, sanitize_f32(warmth, 0.35).clamp(0.0, 1.0));
            }
        });
    }
}

/// Query the active physical paper support kind (`AvppSupportKind` discriminant as `uint32_t`).
///
/// # Safety
/// `engine` must be null or a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_get_support_kind(engine: *const AvppEngine) -> u32 {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_ref(
            "engine_get_support_kind",
            engine,
            AvppSupportKind::ColdPressCotton as u32,
            |eng| AvppSupportKind::from(eng.inner.support_kind()) as u32,
        )
    }
}

/// Query the active paper warmth in `[0.0, 1.0]`.
///
/// # Safety
/// `engine` must be null or a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_get_support_warmth(engine: *const AvppEngine) -> f32 {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_ref("engine_get_support_warmth", engine, 0.35, |eng| {
            sanitize_f32(eng.inner.support_warmth(), 0.35).clamp(0.0, 1.0)
        })
    }
}

/// Undo the last discrete artist action. Returns `true` if state changed.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_undo(engine: *mut AvppEngine) -> bool {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe { with_engine_mut("engine_undo", engine, false, |eng| eng.inner.undo()) }
}

/// Redo the last undone artist action. Returns `true` if state changed.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_redo(engine: *mut AvppEngine) -> bool {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe { with_engine_mut("engine_redo", engine, false, |eng| eng.inner.redo()) }
}

/// Create a fresh document sheet with the chosen canvas preset, paper support, and warmth.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_new_document(
    engine: *mut AvppEngine,
    preset: u32,
    support: u32,
    warmth: f32,
) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_new_document", engine, (), |eng| {
            let Some(parsed_preset) = parse_enum::<AvppCanvasPreset, CanvasSizePreset>(
                "engine_new_document",
                "preset",
                preset,
            ) else {
                return;
            };
            let Some(parsed_support) = parse_enum::<AvppSupportKind, SupportKind>(
                "engine_new_document",
                "support",
                support,
            ) else {
                return;
            };
            if let Err(err) = eng.inner.new_document(
                parsed_preset,
                parsed_support,
                sanitize_f32(warmth, 0.35).clamp(0.0, 1.0),
            ) {
                record_engine_error("engine_new_document", &eng.inner, &err, false);
                return;
            }
            eng.scratch_samples.clear();
        });
    }
}

/// Create a fresh document sheet with validated custom pixel dimensions, paper support, and warmth.
/// Returns `true` on success; on invalid bounds or GPU error, preserves the active document and
/// records the failure in `engine_last_status` / `engine_last_error_message`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_new_document_custom(
    engine: *mut AvppEngine,
    width: u32,
    height: u32,
    support: u32,
    warmth: f32,
) -> bool {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_new_document_custom", engine, false, |eng| {
            let Some((cw, ch)) =
                parse_custom_canvas_dims("engine_new_document_custom", width, height)
            else {
                return false;
            };
            let Some(parsed_support) = parse_enum::<AvppSupportKind, SupportKind>(
                "engine_new_document_custom",
                "support",
                support,
            ) else {
                return false;
            };
            match eng.inner.new_document(
                CanvasSizePreset::Custom {
                    width: cw,
                    height: ch,
                },
                parsed_support,
                sanitize_f32(warmth, 0.35).clamp(0.0, 1.0),
            ) {
                Ok(()) => {
                    eng.scratch_samples.clear();
                    true
                }
                Err(err) => {
                    record_engine_error("engine_new_document_custom", &eng.inner, &err, false);
                    false
                }
            }
        })
    }
}

/// Save the full physical document as a native `.avpp` archive at `path_utf8`.
///
/// # Safety
/// `engine` must be valid and `path_utf8` must be null or a valid null-terminated UTF-8 path.
#[no_mangle]
pub unsafe extern "C" fn engine_save_avpp(
    engine: *mut AvppEngine,
    path_utf8: *const c_char,
) -> bool {
    let body = |eng: &mut AvppEngineBody| {
        // SAFETY: Caller contract guarantees `path_utf8` is null or a valid NUL-terminated C string.
        let Some(path) = (unsafe { read_c_path(path_utf8) }) else {
            set_last_error(
                AvppStatus::InvalidArgument,
                "engine_save_avpp: null or empty path",
            );
            return false;
        };
        match eng.inner.save_avpp(&path) {
            Ok(()) => true,
            Err(err) => {
                let context = format!("engine_save_avpp for `{}`", path.display());
                record_engine_error(&context, &eng.inner, &err, false);
                false
            }
        }
    };
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe { with_engine_mut("engine_save_avpp", engine, false, body) }
}

/// Load a native `.avpp` archive from `path_utf8`, restoring layers, support, and mixing tray.
///
/// # Safety
/// `engine` must be valid and `path_utf8` must be null or a valid null-terminated UTF-8 path.
#[no_mangle]
pub unsafe extern "C" fn engine_load_avpp(
    engine: *mut AvppEngine,
    path_utf8: *const c_char,
) -> bool {
    let body = |eng: &mut AvppEngineBody| {
        // SAFETY: Caller contract guarantees `path_utf8` is null or a valid NUL-terminated C string.
        let Some(path) = (unsafe { read_c_path(path_utf8) }) else {
            set_last_error(
                AvppStatus::InvalidArgument,
                "engine_load_avpp: null or empty path",
            );
            return false;
        };
        match eng.inner.load_avpp(&path) {
            Ok(()) => true,
            Err(err) => {
                let context = format!("engine_load_avpp for `{}`", path.display());
                record_engine_error(&context, &eng.inner, &err, true);
                false
            }
        }
    };
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe { with_engine_mut("engine_load_avpp", engine, false, body) }
}

/// Export the composed painting with paper grain to PNG (8/16-bit) or JPEG in Display P3 / sRGB.
///
/// # Safety
/// `engine` must be valid and `path_utf8` must be null or a valid null-terminated UTF-8 path.
#[no_mangle]
pub unsafe extern "C" fn engine_export_image(
    engine: *mut AvppEngine,
    path_utf8: *const c_char,
    format: u32,
) -> bool {
    let body = |eng: &mut AvppEngineBody| {
        // SAFETY: Caller contract guarantees `path_utf8` is null or a valid NUL-terminated C string.
        let Some(path) = (unsafe { read_c_path(path_utf8) }) else {
            set_last_error(
                AvppStatus::InvalidArgument,
                "engine_export_image: null or empty path",
            );
            return false;
        };
        let Some(parsed_format) =
            parse_enum::<AvppExportFormat, ExportFormat>("engine_export_image", "format", format)
        else {
            return false;
        };
        match eng.inner.export_image(&path, parsed_format) {
            Ok(()) => true,
            Err(err) => {
                let context = format!("engine_export_image for `{}`", path.display());
                record_engine_error(&context, &eng.inner, &err, false);
                false
            }
        }
    };
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe { with_engine_mut("engine_export_image", engine, false, body) }
}

/// Replay the undo history in an isolated headless engine and write chronological sRGB PNG frames
/// (`frame_00000.png` = oldest retained state, last frame = current painting) into `dir_utf8`.
///
/// `max_side` bounds the longest frame side (sides are rounded to even values for H.264). The open
/// document, its composite and its undo/redo stacks are not modified. `progress` may be null; when
/// it returns `false` the export stops with `AvppStatus::Io` ("cancelled") and returns `false`.
///
/// # Safety
/// `engine` must be valid; `dir_utf8` must be null or a valid NUL-terminated UTF-8 path;
/// `out_result` must be null or point to writable `AvppTimelapseResultC`; `progress` (if non-null)
/// must be safe to call with `user_ctx` for the duration of this call.
#[no_mangle]
pub unsafe extern "C" fn engine_export_timelapse_frames(
    engine: *mut AvppEngine,
    dir_utf8: *const c_char,
    max_side: u32,
    progress: AvppProgressCallback,
    user_ctx: *mut c_void,
    out_result: *mut AvppTimelapseResultC,
) -> bool {
    let body = |eng: &mut AvppEngineBody| {
        // SAFETY: Caller contract guarantees `dir_utf8` is null or a valid NUL-terminated C string.
        let Some(dir) = (unsafe { read_c_path(dir_utf8) }) else {
            set_last_error(
                AvppStatus::InvalidArgument,
                "engine_export_timelapse_frames: null or empty directory",
            );
            return false;
        };
        if !out_result.is_null() && !out_result.is_aligned() {
            set_last_error(
                AvppStatus::InvalidArgument,
                "engine_export_timelapse_frames: misaligned output result pointer",
            );
            return false;
        }
        let report = eng
            .inner
            .export_timelapse_frames(&dir, max_side, |done, total| {
                match progress {
                    // SAFETY: Caller guarantees the callback is callable with `user_ctx` during this call.
                    Some(cb) => unsafe { cb(user_ctx, done, total) },
                    None => true,
                }
            });
        match report {
            Ok(report) => {
                if !out_result.is_null() {
                    // SAFETY: `out_result` is non-null, verified aligned for `AvppTimelapseResultC`,
                    // and caller guarantees it points to writable storage.
                    unsafe {
                        out_result.write(AvppTimelapseResultC {
                            frame_count: report.frame_count,
                            width: report.width,
                            height: report.height,
                            starts_mid_history: u8::from(report.starts_mid_history),
                            _pad: [0; 3],
                        });
                    }
                }
                true
            }
            Err(err) => {
                let context = format!("engine_export_timelapse_frames into `{}`", dir.display());
                record_engine_error(&context, &eng.inner, &err, false);
                false
            }
        }
    };
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe { with_engine_mut("engine_export_timelapse_frames", engine, false, body) }
}
