//! Selection editing, image import and sheet cropping FFI entry points.

use core::ffi::c_char;
use core::slice;
use std::borrow::Cow;

use engine_gpu::RegionEdit;
use glam::{Affine2, Vec2};

use crate::convert::read_c_str_lossy;
use crate::guard::{with_engine_mut, AvppEngine, AvppEngineBody};
use crate::status::{record_engine_error, set_last_error, AvppStatus};

/// Largest accepted selection outline.
const MAX_OUTLINE_POINTS: usize = 16_384;
/// Largest accepted side of an imported image.
const MAX_IMPORT_SIDE: u32 = 16_384;

/// Move (`edit = 0`), copy (`1`) or erase (`2`) the active layer's paint inside a closed outline.
///
/// `outline_xy` holds `point_count` interleaved `x, y` canvas pixels and `transform` six floats
/// `a, b, c, d, tx, ty` mapping `(x, y)` to `(a x + c y + tx, b x + d y + ty)`. Wet paint is dried
/// first. Returns `1` when the sheet changed, `0` when there was nothing to change and `-1` on error.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`, `outline_xy` must point to `2 * point_count`
/// readable floats and `transform` to six readable floats.
#[no_mangle]
pub unsafe extern "C" fn engine_edit_region(
    engine: *mut AvppEngine,
    outline_xy: *const f32,
    point_count: usize,
    transform: *const f32,
    edit: u32,
) -> i32 {
    let body = |eng: &mut AvppEngineBody| {
        let readable = |ptr: *const f32| !ptr.is_null() && ptr.is_aligned();
        let (Some(edit), true) = (
            RegionEdit::from_u32(edit),
            readable(outline_xy)
                && readable(transform)
                && (3..=MAX_OUTLINE_POINTS).contains(&point_count),
        ) else {
            set_last_error(
                AvppStatus::InvalidArgument,
                "engine_edit_region: invalid outline, transform or edit mode",
            );
            return -1;
        };
        // SAFETY: both pointers are non-null and aligned, `point_count` is bounded, and the caller
        // guarantees `2 * point_count` and six readable floats.
        let (outline, m) = unsafe {
            (
                slice::from_raw_parts(outline_xy, point_count * 2),
                slice::from_raw_parts(transform, 6),
            )
        };
        let outline: Vec<Vec2> = outline
            .as_chunks::<2>()
            .0
            .iter()
            .map(|&p| Vec2::from_array(p))
            .collect();
        let transform = Affine2::from_cols_array(&[m[0], m[1], m[2], m[3], m[4], m[5]]);
        match eng.inner.edit_region(&outline, transform, edit) {
            Ok(changed) => i32::from(changed),
            Err(err) => {
                record_engine_error("engine_edit_region", &eng.inner, &err, false);
                -1
            }
        }
    };
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe { with_engine_mut("engine_edit_region", engine, -1, body) }
}

/// Add a layer holding a Display P3 RGBA8 image (straight alpha), centred and scaled to fit.
/// Returns the new layer index, or `u32::MAX` on error.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`, `name_utf8` null or a valid C string, and
/// `rgba` must point to `width * height * 4` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn engine_import_image_layer(
    engine: *mut AvppEngine,
    name_utf8: *const c_char,
    rgba: *const u8,
    width: u32,
    height: u32,
) -> u32 {
    let body = |eng: &mut AvppEngineBody| {
        let side = 1..=MAX_IMPORT_SIDE;
        if rgba.is_null() || !side.contains(&width) || !side.contains(&height) {
            set_last_error(
                AvppStatus::InvalidArgument,
                format!("engine_import_image_layer: invalid image {width}x{height}"),
            );
            return u32::MAX;
        }
        // SAFETY: Caller contract guarantees `name_utf8` is null or a valid NUL-terminated C string.
        let name = unsafe { read_c_str_lossy(name_utf8) }.unwrap_or(Cow::Borrowed(""));
        // SAFETY: `rgba` is non-null, `u8` has alignment 1, the length is at most 1 GiB and the
        // caller guarantees that many readable bytes.
        let pixels = unsafe { slice::from_raw_parts(rgba, width as usize * height as usize * 4) };
        match eng.inner.import_image_layer(&name, pixels, width, height) {
            Ok(index) => index as u32,
            Err(err) => {
                record_engine_error("engine_import_image_layer", &eng.inner, &err, false);
                u32::MAX
            }
        }
    };
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe { with_engine_mut("engine_import_image_layer", engine, u32::MAX, body) }
}

/// Change the sheet to a window of the current one. All values are multiples of 64 px; negative
/// origins and larger sizes add blank paper. Discards the undo history. Returns `true` on success.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_crop_canvas(
    engine: *mut AvppEngine,
    x: i32,
    y: i32,
    width: u32,
    height: u32,
) -> bool {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_crop_canvas", engine, false, |eng| {
            match eng.inner.crop_canvas(x, y, width, height) {
                Ok(()) => {
                    eng.scratch_samples.clear();
                    true
                }
                Err(err) => {
                    record_engine_error("engine_crop_canvas", &eng.inner, &err, false);
                    false
                }
            }
        })
    }
}
