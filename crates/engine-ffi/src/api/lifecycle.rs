//! Engine lifecycle, ABI version, diagnostics, and frame loop FFI entry points.

use core::ffi::{c_char, c_void};

use engine_core::CanvasSizePreset;
use engine_gpu::{EngineConfig, WatercolorEngine};

use crate::convert::{parse_custom_canvas_dims, parse_enum, sanitize_f32};
#[cfg(target_os = "macos")]
use crate::guard::RetainedMetalLayer;
use crate::guard::{
    copy_engine_last_gpu_error, destroy_engine, ffi_guard, ffi_guard_no_clear, init_logging_once,
    is_engine_device_lost, is_engine_poisoned, with_engine_mut, AvppEngine,
};
use crate::status::{
    copy_last_error_message, last_status, record_engine_error, set_last_error,
    status_from_engine_error, AvppStatus, AVPP_ABI_VERSION,
};
use crate::types::AvppCanvasPreset;

/// Return the compiled C ABI version (`AVPP_ABI_VERSION`) for startup compatibility verification.
#[no_mangle]
pub extern "C" fn engine_abi_version() -> u32 {
    AVPP_ABI_VERSION
}

/// Return the last `AvppStatus` code (`uint32_t`) recorded on the calling thread.
/// Does not clear or mutate the thread-local error state.
#[no_mangle]
pub extern "C" fn engine_last_status() -> u32 {
    ffi_guard_no_clear(
        "engine_last_status",
        AvppStatus::InternalPanic as u32,
        || last_status() as u32,
    )
}

/// Copy the last UTF-8 error message recorded on the calling thread into `buf` (NUL-terminated,
/// truncated cleanly on a UTF-8 character boundary to fit within `buf_len` bytes).
///
/// Returns the total buffer length in bytes needed to store the full message **including** the
/// trailing NUL byte, or `0` if no error is recorded. Safe to call with `buf == NULL` or
/// `buf_len == 0` to query the required allocation size.
///
/// # Safety
/// If `buf` is non-null and `buf_len > 0`, `buf` must point to at least `buf_len` writable bytes.
#[no_mangle]
pub unsafe extern "C" fn engine_last_error_message(buf: *mut c_char, buf_len: usize) -> usize {
    ffi_guard_no_clear("engine_last_error_message", 0, || {
        // SAFETY: Caller contract guarantees `buf` is valid for `buf_len` writable bytes when
        // non-null and `buf_len > 0`.
        unsafe { copy_last_error_message(buf, buf_len) }
    })
}

/// Return `true` if `engine` is a live handle poisoned by a prior panic across the FFI boundary.
/// Does not clear or mutate the thread-local error state.
///
/// # Safety
/// `engine` must be null or a valid pointer returned by `engine_create_metal`.
#[no_mangle]
pub unsafe extern "C" fn engine_is_poisoned(engine: *const AvppEngine) -> bool {
    // SAFETY: Caller guarantees `engine` is null or a valid `AvppEngine` pointer.
    unsafe { is_engine_poisoned(engine) }
}

/// Return `true` if `engine`'s underlying wgpu GPU device has been lost or destroyed.
/// Returns `false` safely for null, misaligned, or corrupt handles without clobbering
/// thread-local FFI error state.
///
/// # Safety
/// `engine` must be null or a valid pointer returned by `engine_create_metal`.
#[no_mangle]
pub unsafe extern "C" fn engine_is_device_lost(engine: *const AvppEngine) -> bool {
    // SAFETY: Caller guarantees `engine` is null or a valid `AvppEngine` pointer.
    unsafe { is_engine_device_lost(engine) }
}

/// Copy `engine`'s most recent uncaptured wgpu GPU error or device-lost diagnostic message into
/// `buf` (NUL-terminated, truncated cleanly on a UTF-8 character boundary to fit within `buf_len`
/// bytes), without clearing or mutating the calling thread's `engine_last_status()` state.
///
/// Returns the total buffer length in bytes needed to store the full message **including** the
/// trailing NUL byte, or `0` if `engine` is null/invalid or no GPU error has been recorded.
/// Safe to call with `buf == NULL` or `buf_len == 0` to query the required allocation size.
///
/// # Safety
/// `engine` must be null or a valid pointer returned by `engine_create_metal`.
/// If `buf` is non-null and `buf_len > 0`, `buf` must point to at least `buf_len` writable bytes.
#[no_mangle]
pub unsafe extern "C" fn engine_last_gpu_error(
    engine: *const AvppEngine,
    buf: *mut c_char,
    buf_len: usize,
) -> usize {
    // SAFETY: Caller guarantees `engine` is null or valid and `buf` is writable for `buf_len` bytes.
    unsafe { copy_engine_last_gpu_error(engine, buf, buf_len) }
}

/// Validate and snap custom canvas dimensions (`[512, 8192]`, `64 px` multiple, `<= 4096` tiles).
/// Writes snapped dimensions into `out_snapped_w` and `out_snapped_h` (when non-null) and returns
/// `true` if valid, or `false` (recording `AvppStatus::InvalidArgument`) if invalid.
///
/// # Safety
/// If non-null, `out_snapped_w` and `out_snapped_h` must be properly aligned writable `uint32_t` pointers.
#[no_mangle]
pub unsafe extern "C" fn engine_validate_custom_canvas_dims(
    width: u32,
    height: u32,
    out_snapped_w: *mut u32,
    out_snapped_h: *mut u32,
) -> bool {
    ffi_guard("engine_validate_custom_canvas_dims", false, || {
        if (!out_snapped_w.is_null() && !out_snapped_w.is_aligned())
            || (!out_snapped_h.is_null() && !out_snapped_h.is_aligned())
        {
            set_last_error(
                AvppStatus::InvalidArgument,
                "engine_validate_custom_canvas_dims: misaligned output pointer",
            );
            return false;
        }
        if width == 0 || height == 0 {
            set_last_error(
                AvppStatus::InvalidArgument,
                format!(
                    "engine_validate_custom_canvas_dims: dimensions must be non-zero, got {width}x{height}"
                ),
            );
            return false;
        }
        match engine_core::snap_custom_canvas_dimensions(width, height) {
            Ok((sw, sh)) => {
                if !out_snapped_w.is_null() {
                    // SAFETY: Caller contract guarantees `out_snapped_w` is writable and aligned.
                    unsafe { *out_snapped_w = sw };
                }
                if !out_snapped_h.is_null() {
                    // SAFETY: Caller contract guarantees `out_snapped_h` is writable and aligned.
                    unsafe { *out_snapped_h = sh };
                }
                true
            }
            Err(err) => {
                set_last_error(
                    AvppStatus::InvalidArgument,
                    format!("engine_validate_custom_canvas_dims: {width}x{height} invalid ({err})"),
                );
                false
            }
        }
    })
}

unsafe fn create_metal_with_preset(
    fn_name: &str,
    metal_layer: *mut c_void,
    surface_width: u32,
    surface_height: u32,
    scale_factor: f32,
    preset: CanvasSizePreset,
) -> *mut AvppEngine {
    if metal_layer.is_null() {
        let msg = format!("{fn_name}: null CAMetalLayer pointer");
        log::error!("{msg}");
        set_last_error(AvppStatus::NullHandle, msg);
        return core::ptr::null_mut();
    }
    let cfg = EngineConfig {
        canvas_preset: preset,
        surface_width: surface_width.max(1),
        surface_height: surface_height.max(1),
        scale_factor: sanitize_f32(scale_factor, 1.0).max(1.0),
        paper_seed: 0x51A7_E90D,
    };

    #[cfg(target_os = "macos")]
    {
        // SAFETY: Caller guarantees `metal_layer` is a valid non-null `CAMetalLayer` pointer.
        // Retaining before `new_with_metal_layer` guarantees the layer stays alive during
        // surface creation and is automatically released on error or unwind.
        let Some(retained) = (unsafe { RetainedMetalLayer::retain(metal_layer) }) else {
            let msg = format!("{fn_name}: failed to retain CAMetalLayer");
            log::error!("{msg}");
            set_last_error(AvppStatus::InvalidHandle, msg);
            return core::ptr::null_mut();
        };
        // SAFETY: `retained` keeps `CAMetalLayer` alive strictly longer than `WatercolorEngine`
        // because `AvppEngine` drops `inner` before `_retained_metal_layer`.
        match unsafe { WatercolorEngine::new_with_metal_layer(retained.as_ptr(), cfg) } {
            Ok(inner) => Box::into_raw(Box::new(AvppEngine::new_with_retained_layer(
                inner,
                Some(retained),
            ))),
            Err(err) => {
                let msg = format!("{fn_name} failed: {err}");
                log::error!("{msg}");
                set_last_error(status_from_engine_error(&err, false), msg);
                core::ptr::null_mut()
            }
        }
    }

    #[cfg(not(target_os = "macos"))]
    {
        // SAFETY: Caller guarantees `metal_layer` is valid and outlives the returned engine.
        match unsafe { WatercolorEngine::new_with_metal_layer(metal_layer, cfg) } {
            Ok(inner) => Box::into_raw(Box::new(AvppEngine::new(inner))),
            Err(err) => {
                let msg = format!("{fn_name} failed: {err}");
                log::error!("{msg}");
                set_last_error(status_from_engine_error(&err, false), msg);
                core::ptr::null_mut()
            }
        }
    }
}

fn create_headless_with_preset(fn_name: &str, preset: CanvasSizePreset) -> *mut AvppEngine {
    let cfg = EngineConfig {
        canvas_preset: preset,
        ..EngineConfig::default()
    };
    match WatercolorEngine::new_headless(cfg) {
        Ok(inner) => {
            #[cfg(target_os = "macos")]
            let eng = AvppEngine::new_with_retained_layer(inner, None);
            #[cfg(not(target_os = "macos"))]
            let eng = AvppEngine::new(inner);
            Box::into_raw(Box::new(eng))
        }
        Err(err) => {
            let msg = format!("{fn_name} failed: {err}");
            log::error!("{msg}");
            set_last_error(status_from_engine_error(&err, false), msg);
            core::ptr::null_mut()
        }
    }
}

/// Create a new engine attached to a `CAMetalLayer` pointer (`*mut c_void`).
/// On macOS, the engine retains a strong Objective-C reference to `metal_layer` until destroyed.
/// Returns null on failure and records the cause in `engine_last_status` / `engine_last_error_message`.
///
/// # Safety
/// `metal_layer` must be a valid `CAMetalLayer` pointer (or null, which returns null safely).
#[no_mangle]
pub unsafe extern "C" fn engine_create_metal(
    metal_layer: *mut c_void,
    surface_width: u32,
    surface_height: u32,
    scale_factor: f32,
    canvas_preset: u32,
) -> *mut AvppEngine {
    ffi_guard("engine_create_metal", core::ptr::null_mut(), || {
        init_logging_once();
        if metal_layer.is_null() {
            let msg = "engine_create_metal: null CAMetalLayer pointer";
            log::error!("{msg}");
            set_last_error(AvppStatus::NullHandle, msg);
            return core::ptr::null_mut();
        }
        let Some(preset) = parse_enum::<AvppCanvasPreset, CanvasSizePreset>(
            "engine_create_metal",
            "canvas_preset",
            canvas_preset,
        ) else {
            return core::ptr::null_mut();
        };
        // SAFETY: `metal_layer` contract forwarded from `engine_create_metal`.
        unsafe {
            create_metal_with_preset(
                "engine_create_metal",
                metal_layer,
                surface_width,
                surface_height,
                scale_factor,
                preset,
            )
        }
    })
}

/// Create a new engine attached to a `CAMetalLayer` pointer with validated custom canvas dimensions
/// (`width`, `height` in `[512, 8192]`, multiples of `64`, and `<= 4096` tiles).
///
/// # Safety
/// `metal_layer` must be a valid `CAMetalLayer` pointer (or null, which returns null safely).
#[no_mangle]
pub unsafe extern "C" fn engine_create_metal_custom(
    metal_layer: *mut c_void,
    surface_width: u32,
    surface_height: u32,
    scale_factor: f32,
    width: u32,
    height: u32,
) -> *mut AvppEngine {
    ffi_guard("engine_create_metal_custom", core::ptr::null_mut(), || {
        init_logging_once();
        if metal_layer.is_null() {
            let msg = "engine_create_metal_custom: null CAMetalLayer pointer";
            log::error!("{msg}");
            set_last_error(AvppStatus::NullHandle, msg);
            return core::ptr::null_mut();
        }
        let Some((cw, ch)) = parse_custom_canvas_dims("engine_create_metal_custom", width, height)
        else {
            return core::ptr::null_mut();
        };
        // SAFETY: `metal_layer` contract forwarded from `engine_create_metal_custom`.
        unsafe {
            create_metal_with_preset(
                "engine_create_metal_custom",
                metal_layer,
                surface_width,
                surface_height,
                scale_factor,
                CanvasSizePreset::Custom {
                    width: cw,
                    height: ch,
                },
            )
        }
    })
}

/// Create a new headless GPU engine without a `CAMetalLayer` or window surface (used for
/// automated integration tests, offline validation, and background document processing).
/// Returns null on failure and records the cause in `engine_last_status` / `engine_last_error_message`.
#[no_mangle]
pub extern "C" fn engine_create_headless(canvas_preset: u32) -> *mut AvppEngine {
    ffi_guard("engine_create_headless", core::ptr::null_mut(), || {
        init_logging_once();
        let Some(preset) = parse_enum::<AvppCanvasPreset, CanvasSizePreset>(
            "engine_create_headless",
            "canvas_preset",
            canvas_preset,
        ) else {
            return core::ptr::null_mut();
        };
        create_headless_with_preset("engine_create_headless", preset)
    })
}

/// Create a new headless GPU engine with validated custom canvas dimensions
/// (`width`, `height` in `[512, 8192]`, multiples of `64`, and `<= 4096` tiles).
/// Returns null on failure and records `AvppStatus::InvalidArgument` or GPU diagnostics.
#[no_mangle]
pub extern "C" fn engine_create_headless_custom(width: u32, height: u32) -> *mut AvppEngine {
    ffi_guard(
        "engine_create_headless_custom",
        core::ptr::null_mut(),
        || {
            init_logging_once();
            let Some((cw, ch)) =
                parse_custom_canvas_dims("engine_create_headless_custom", width, height)
            else {
                return core::ptr::null_mut();
            };
            create_headless_with_preset(
                "engine_create_headless_custom",
                CanvasSizePreset::Custom {
                    width: cw,
                    height: ch,
                },
            )
        },
    )
}

/// Destroy an engine instance previously created by `engine_create_metal` or `engine_create_headless`.
/// Clears the handle canary before dropping and releases any retained `CAMetalLayer`.
///
/// # Safety
/// `engine` must be null or a valid pointer returned by `engine_create_metal` or
/// `engine_create_headless` and not freed yet.
#[no_mangle]
pub unsafe extern "C" fn engine_destroy(engine: *mut AvppEngine) {
    // SAFETY: Caller guarantees `engine` is null or a live unfreed pointer from `engine_create_metal`
    // or `engine_create_headless`.
    unsafe { destroy_engine(engine) };
}

/// Step the decoupled physics clock and present one viewport frame.
/// Returns `true` on success, `false` if a non-fatal surface error or handle error occurred.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_tick_and_render(engine: *mut AvppEngine, dt_sec: f32) -> bool {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut("engine_tick_and_render", engine, false, |eng| {
            if eng.inner.is_device_lost() {
                let detail = eng
                    .inner
                    .last_gpu_error()
                    .unwrap_or_else(|| "GPU device lost".to_string());
                let msg = format!("engine_tick_and_render failed: {detail}");
                log::error!("{msg}");
                set_last_error(AvppStatus::GpuError, msg);
                return false;
            }
            let dt = sanitize_f32(dt_sec, 1.0 / 60.0).clamp(0.0, 0.1);
            match eng.inner.tick_and_render(dt) {
                Ok(()) => {
                    if eng.inner.is_device_lost() {
                        let detail = eng
                            .inner
                            .last_gpu_error()
                            .unwrap_or_else(|| "GPU device lost".to_string());
                        let msg = format!("engine_tick_and_render failed: {detail}");
                        log::error!("{msg}");
                        set_last_error(AvppStatus::GpuError, msg);
                        false
                    } else {
                        true
                    }
                }
                Err(err) => {
                    record_engine_error("engine_tick_and_render", &eng.inner, &err, false);
                    false
                }
            }
        })
    }
}
