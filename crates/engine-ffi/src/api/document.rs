//! Document lifecycle, paper support, undo/redo, `.avpp` I/O, and image export FFI entry points.

use core::ffi::c_char;

use engine_core::{CanvasSizePreset, ExportFormat, SupportKind};

use crate::convert::{parse_enum, read_c_path, sanitize_f32};
use crate::guard::{with_engine_mut, with_engine_ref, AvppEngine, AvppEngineBody};
use crate::status::{set_last_error, status_from_engine_error, AvppStatus};
use crate::types::{AvppCanvasPreset, AvppExportFormat, AvppSupportKind};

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
            eng.scratch_samples.clear();
            eng.inner.new_document(
                parsed_preset,
                parsed_support,
                sanitize_f32(warmth, 0.35).clamp(0.0, 1.0),
            );
        });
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
                let msg = format!("engine_save_avpp failed for `{}`: {err}", path.display());
                log::warn!("{msg}");
                set_last_error(status_from_engine_error(&err, false), msg);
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
                let msg = format!("engine_load_avpp failed for `{}`: {err}", path.display());
                log::warn!("{msg}");
                set_last_error(status_from_engine_error(&err, true), msg);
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
                let msg = format!("engine_export_image failed for `{}`: {err}", path.display());
                log::warn!("{msg}");
                set_last_error(status_from_engine_error(&err, false), msg);
                false
            }
        }
    };
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe { with_engine_mut("engine_export_image", engine, false, body) }
}
