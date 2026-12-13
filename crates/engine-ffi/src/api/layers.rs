//! Multi-layer wet/dry stack management FFI entry points (ADR-0003 & Issue #12).

use core::ffi::c_char;
use std::borrow::Cow;

use engine_core::LayerBlendMode;

use crate::convert::{parse_enum, read_c_str_lossy, sanitize_f32};
use crate::guard::{with_engine_mut, with_engine_ref, AvppEngine, AvppEngineBody};
use crate::status::{set_last_error, AvppStatus};
use crate::types::{AvppLayerBlendMode, AvppLayerInfoC};

/// Return the current number of layers in the document.
///
/// # Safety
/// `engine` must be null or a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_layer_count(engine: *const AvppEngine) -> u32 {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_ref("engine_layer_count", engine, 0, |eng| {
            eng.inner.layer_count() as u32
        })
    }
}

/// Return the active layer index (`0` = bottom layer).
///
/// # Safety
/// `engine` must be null or a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_active_layer_index(engine: *const AvppEngine) -> u32 {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_ref("engine_active_layer_index", engine, 0, |eng| {
            eng.inner.active_layer_index() as u32
        })
    }
}

/// Query metadata for layer at `index`. Returns `valid = false` if out of bounds or `engine` is null.
///
/// # Safety
/// `engine` must be null or a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_get_layer_info(
    engine: *const AvppEngine,
    index: u32,
) -> AvppLayerInfoC {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_ref(
            "engine_get_layer_info",
            engine,
            AvppLayerInfoC::default(),
            |eng| match eng.inner.layer_info(index as usize) {
                Some(info) => AvppLayerInfoC::from(info),
                None => {
                    set_last_error(
                        AvppStatus::InvalidArgument,
                        format!("engine_get_layer_info: layer index {index} out of bounds"),
                    );
                    AvppLayerInfoC::default()
                }
            },
        )
    }
}

/// Add a new layer above the active layer. Returns the new layer index, or `u32::MAX` on error.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`, and `name_utf8` must be null or a valid C string.
#[no_mangle]
pub unsafe extern "C" fn engine_add_layer(
    engine: *mut AvppEngine,
    name_utf8: *const c_char,
) -> u32 {
    let body = |eng: &mut AvppEngineBody| {
        // SAFETY: Caller contract guarantees `name_utf8` is null or a valid NUL-terminated C string.
        let name = unsafe { read_c_str_lossy(name_utf8) }
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(Cow::Borrowed("Nueva capa"));
        eng.inner.add_layer(name.as_ref()) as u32
    };
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe { with_engine_mut("engine_add_layer", engine, u32::MAX, body) }
}

/// Duplicate layer at `index`. Returns new layer index (`>= 0`) or `-1` on failure.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_duplicate_layer(engine: *mut AvppEngine, index: u32) -> i32 {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_duplicate_layer", engine, -1, |eng| {
            match eng.inner.duplicate_layer(index as usize) {
                Some(new_idx) => i32::try_from(new_idx).unwrap_or(-1),
                None => {
                    set_last_error(
                        AvppStatus::InvalidArgument,
                        format!("engine_duplicate_layer: layer index {index} out of bounds"),
                    );
                    -1
                }
            }
        })
    }
}

/// Delete layer at `index`. Returns `true` if removed.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_delete_layer(engine: *mut AvppEngine, index: u32) -> bool {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_delete_layer", engine, false, |eng| {
            let removed = eng.inner.delete_layer(index as usize);
            if !removed {
                set_last_error(
                    AvppStatus::InvalidArgument,
                    format!("engine_delete_layer: cannot delete layer at index {index}"),
                );
            }
            removed
        })
    }
}

/// Select layer at `index` as the sole active simulation layer (ADR-0003).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_select_layer(engine: *mut AvppEngine, index: u32) -> bool {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_select_layer", engine, false, |eng| {
            let ok = eng.inner.select_layer(index as usize);
            if !ok {
                set_last_error(
                    AvppStatus::InvalidArgument,
                    format!("engine_select_layer: layer index {index} out of bounds"),
                );
            }
            ok
        })
    }
}

/// Move a layer from `from_index` to `to_index`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_move_layer(
    engine: *mut AvppEngine,
    from_index: u32,
    to_index: u32,
) -> bool {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_move_layer", engine, false, |eng| {
            let ok = eng.inner.move_layer(from_index as usize, to_index as usize);
            if !ok {
                set_last_error(
                    AvppStatus::InvalidArgument,
                    format!("engine_move_layer: cannot move layer from {from_index} to {to_index}"),
                );
            }
            ok
        })
    }
}

/// Set layer visibility flag.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_layer_visibility(
    engine: *mut AvppEngine,
    index: u32,
    visible: bool,
) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_layer_visibility", engine, (), |eng| {
            eng.inner.set_layer_visibility(index as usize, visible);
        });
    }
}

/// Set layer Kubelka optical glaze intensity in `[0.0, 1.0]`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_layer_opacity(
    engine: *mut AvppEngine,
    index: u32,
    opacity: f32,
) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_layer_opacity", engine, (), |eng| {
            eng.inner
                .set_layer_opacity(index as usize, sanitize_f32(opacity, 1.0).clamp(0.0, 1.0));
        });
    }
}

/// Lock or unlock layer at `index` against further strokes.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_layer_locked(
    engine: *mut AvppEngine,
    index: u32,
    locked: bool,
) {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_layer_locked", engine, (), |eng| {
            eng.inner.set_layer_locked(index as usize, locked);
        });
    }
}

/// Rename layer at `index`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`, and `name_utf8` must be null or a valid C string.
#[no_mangle]
pub unsafe extern "C" fn engine_rename_layer(
    engine: *mut AvppEngine,
    index: u32,
    name_utf8: *const c_char,
) {
    let body = |eng: &mut AvppEngineBody| {
        // SAFETY: Caller contract guarantees `name_utf8` is null or a valid NUL-terminated C string.
        let Some(name) = (unsafe { read_c_str_lossy(name_utf8) }) else {
            set_last_error(
                AvppStatus::InvalidArgument,
                "engine_rename_layer: null layer name",
            );
            return;
        };
        let trimmed = name.trim();
        if trimmed.is_empty() {
            set_last_error(
                AvppStatus::InvalidArgument,
                "engine_rename_layer: empty layer name",
            );
            return;
        }
        eng.inner.rename_layer(index as usize, trimmed);
    };
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe { with_engine_mut("engine_rename_layer", engine, (), body) };
}

/// Merge layer at `index` down onto `index - 1` (automatically executes instant dry if wet per ADR-0003).
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_merge_layer_down(engine: *mut AvppEngine, index: u32) -> bool {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_merge_layer_down", engine, false, |eng| {
            let ok = eng.inner.merge_layer_down(index as usize);
            if !ok {
                set_last_error(
                    AvppStatus::InvalidArgument,
                    format!("engine_merge_layer_down: cannot merge layer at index {index}"),
                );
            }
            ok
        })
    }
}

/// Set the optical blend mode (`Normal`, `MultiplyGlaze`, `ScreenLight`) of layer `index`.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_set_layer_blend_mode(
    engine: *mut AvppEngine,
    index: u32,
    mode: u32,
) -> bool {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_set_layer_blend_mode", engine, false, |eng| {
            let Some(parsed_mode) = parse_enum::<AvppLayerBlendMode, LayerBlendMode>(
                "engine_set_layer_blend_mode",
                "mode",
                mode,
            ) else {
                return false;
            };
            let ok = eng.inner.set_layer_blend_mode(index as usize, parsed_mode);
            if !ok {
                set_last_error(
                    AvppStatus::InvalidArgument,
                    format!("engine_set_layer_blend_mode: layer index {index} out of bounds"),
                );
            }
            ok
        })
    }
}
