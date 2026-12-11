//! Opaque engine handle ownership, canary validation, panic poisoning, and `CAMetalLayer` retention.

use core::any::Any;
use core::ffi::c_char;
use core::sync::atomic::{AtomicBool, Ordering};
use std::panic::{catch_unwind, AssertUnwindSafe};

use engine_gpu::WatercolorEngine;
use engine_stroke::StrokeSample;

use crate::status::{clear_last_error, copy_utf8_message, set_last_error, AvppStatus};

const INITIAL_SCRATCH_SAMPLES_CAPACITY: usize = 1024;

/// Magic canary written into every live `AvppEngine` allocation and volatile-cleared before drop.
pub(crate) const ENGINE_CANARY_ALIVE: u64 = 0x4156_5050_454E_474E; // "AVPPENGN"

/// cbindgen:ignore
#[cfg(target_os = "macos")]
mod objc_layer {
    use core::ffi::c_void;

    #[link(name = "objc")]
    extern "C" {
        fn objc_retain(obj: *mut c_void) -> *mut c_void;
        fn objc_release(obj: *mut c_void);
    }

    /// Strong Objective-C reference to a host `CAMetalLayer` (or any Objective-C object) acquired on
    /// `engine_create_metal` and released on `AvppEngine` drop *after* the `wgpu::Surface` is dropped.
    pub(crate) struct RetainedMetalLayer {
        ptr: *mut c_void,
    }

    impl RetainedMetalLayer {
        /// Retain a non-null Objective-C `CAMetalLayer` pointer using the Objective-C runtime (`objc_retain`).
        ///
        /// # Safety
        /// `ptr` must be a valid, non-null Objective-C object pointer (`CAMetalLayer *`).
        pub(crate) unsafe fn retain(ptr: *mut c_void) -> Option<Self> {
            if ptr.is_null() {
                return None;
            }
            // SAFETY: Caller guarantees `ptr` is a valid Objective-C object pointer.
            let retained = unsafe { objc_retain(ptr) };
            if retained.is_null() {
                None
            } else {
                Some(Self { ptr: retained })
            }
        }

        pub(crate) fn as_ptr(&self) -> *mut c_void {
            self.ptr
        }
    }

    impl Drop for RetainedMetalLayer {
        fn drop(&mut self) {
            if !self.ptr.is_null() {
                // SAFETY: `self.ptr` holds a balanced +1 retain from `objc_retain` in `Self::retain`.
                unsafe {
                    objc_release(self.ptr);
                }
                self.ptr = core::ptr::null_mut();
            }
        }
    }
}

#[cfg(target_os = "macos")]
pub(crate) use objc_layer::RetainedMetalLayer;

#[repr(C)]
pub(crate) struct AvppEngineBody {
    canary: u64,
    poisoned: AtomicBool,
    pub(crate) inner: WatercolorEngine,
    pub(crate) scratch_samples: Vec<StrokeSample>,
    // IMPORTANT: Declared *after* `inner` so Rust drops `WatercolorEngine` (and its
    // `wgpu::Surface<'static>` referencing the layer) strictly *before* releasing the
    // strong `CAMetalLayer` reference.
    #[cfg(target_os = "macos")]
    _retained_metal_layer: Option<RetainedMetalLayer>,
}

/// Opaque handle to the Rust watercolor engine owned by the native host.
///
/// The single non-`#[repr(C)]` wrapper keeps `typedef struct AvppEngine AvppEngine;` opaque in
/// `avpp_engine.h`, while the `#[repr(C)]` inner body guarantees `canary` sits at byte offset `0`.
pub struct AvppEngine {
    body: AvppEngineBody,
}

const _: () = assert!(core::mem::offset_of!(AvppEngine, body) == 0);
const _: () = assert!(core::mem::offset_of!(AvppEngineBody, canary) == 0);

impl AvppEngine {
    #[cfg(target_os = "macos")]
    pub(crate) fn new_with_retained_layer(
        inner: WatercolorEngine,
        retained_metal_layer: Option<RetainedMetalLayer>,
    ) -> Self {
        Self {
            body: AvppEngineBody {
                canary: ENGINE_CANARY_ALIVE,
                poisoned: AtomicBool::new(false),
                inner,
                scratch_samples: Vec::with_capacity(INITIAL_SCRATCH_SAMPLES_CAPACITY),
                _retained_metal_layer: retained_metal_layer,
            },
        }
    }

    #[cfg(not(target_os = "macos"))]
    pub(crate) fn new(inner: WatercolorEngine) -> Self {
        Self {
            body: AvppEngineBody {
                canary: ENGINE_CANARY_ALIVE,
                poisoned: AtomicBool::new(false),
                inner,
                scratch_samples: Vec::with_capacity(INITIAL_SCRATCH_SAMPLES_CAPACITY),
            },
        }
    }

    #[cfg(test)]
    pub(crate) fn new_headless_for_test(inner: WatercolorEngine) -> *mut Self {
        #[cfg(target_os = "macos")]
        let eng = Self::new_with_retained_layer(inner, None);
        #[cfg(not(target_os = "macos"))]
        let eng = Self::new(inner);
        Box::into_raw(Box::new(eng))
    }

    pub(crate) fn is_poisoned(&self) -> bool {
        self.body.poisoned.load(Ordering::Acquire)
    }

    pub(crate) fn mark_poisoned(&self) {
        self.body.poisoned.store(true, Ordering::Release);
    }
}

pub(crate) fn init_logging_once() {
    static INIT: std::sync::Once = std::sync::Once::new();
    INIT.call_once(|| {
        let _ = env_logger::Builder::from_env(
            env_logger::Env::default().default_filter_or("info,wgpu_core=warn,wgpu_hal=warn"),
        )
        .try_init();
    });
}

fn record_panic(fn_name: &str, payload: Box<dyn Any + Send>) {
    let message = if let Some(s) = payload.downcast_ref::<&str>() {
        *s
    } else if let Some(s) = payload.downcast_ref::<String>() {
        s.as_str()
    } else {
        "non-string panic payload"
    };
    let full = format!("FFI panic caught in `{fn_name}`: {message}");
    log::error!("{full}");
    set_last_error(AvppStatus::InternalPanic, full);
}

/// Guard a handle-less FFI entry point: clears thread-local error state and catches Rust panics
/// so unwinding never crosses the C ABI boundary.
pub(crate) fn ffi_guard<R, F>(fn_name: &str, fallback: R, f: F) -> R
where
    F: FnOnce() -> R,
{
    clear_last_error();
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(result) => result,
        Err(payload) => {
            record_panic(fn_name, payload);
            fallback
        }
    }
}

/// Guard a diagnostic FFI entry point without clearing the thread-local last error state.
pub(crate) fn ffi_guard_no_clear<R, F>(fn_name: &str, fallback: R, f: F) -> R
where
    F: FnOnce() -> R,
{
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(result) => result,
        Err(payload) => {
            record_panic(fn_name, payload);
            fallback
        }
    }
}

/// Validate a `*mut AvppEngine` handle (non-null, aligned, live canary, not poisoned), run `f`,
/// and poison the handle if `f` panics.
///
/// # Safety
/// `engine` must be null or a valid, exclusively accessed pointer returned by `engine_create_metal`
/// that has not yet been destroyed.
pub(crate) unsafe fn with_engine_mut<R, F>(
    fn_name: &str,
    engine: *mut AvppEngine,
    fallback: R,
    f: F,
) -> R
where
    F: FnOnce(&mut AvppEngineBody) -> R,
{
    clear_last_error();
    if engine.is_null() {
        set_last_error(
            AvppStatus::NullHandle,
            format!("{fn_name}: null AvppEngine handle"),
        );
        return fallback;
    }
    if !engine.is_aligned() {
        set_last_error(
            AvppStatus::InvalidHandle,
            format!("{fn_name}: misaligned AvppEngine handle"),
        );
        return fallback;
    }
    // SAFETY: `engine` is non-null and aligned; per FFI contract it points to an `AvppEngine`
    // allocated by `engine_create_metal`. We validate the leading canary before forming `&mut`.
    let canary = unsafe { core::ptr::addr_of!((*engine).body.canary).read() };
    if canary != ENGINE_CANARY_ALIVE {
        set_last_error(
            AvppStatus::InvalidHandle,
            format!("{fn_name}: invalid or destroyed AvppEngine handle (canary=0x{canary:016x})"),
        );
        return fallback;
    }
    // SAFETY: Canary matched `ENGINE_CANARY_ALIVE`, so `engine` is live and reading the atomic
    // `poisoned` flag is sound.
    if unsafe { (*engine).is_poisoned() } {
        set_last_error(
            AvppStatus::Poisoned,
            format!("{fn_name}: AvppEngine handle is poisoned after a prior panic"),
        );
        return fallback;
    }

    match catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: Canary verified, handle is not poisoned, and the FFI contract grants exclusive
        // access to `engine` for the duration of this call.
        let eng = unsafe { &mut (*engine).body };
        f(eng)
    })) {
        Ok(result) => result,
        Err(payload) => {
            // SAFETY: The `&mut AvppEngine` borrow ended upon unwinding; `engine` still points to
            // a live allocation, so setting its atomic poisoned flag is sound.
            unsafe { (*engine).mark_poisoned() };
            record_panic(fn_name, payload);
            fallback
        }
    }
}

/// Validate a `*const AvppEngine` handle (non-null, aligned, live canary, not poisoned), run `f`,
/// and poison the handle if `f` panics.
///
/// # Safety
/// `engine` must be null or a valid pointer returned by `engine_create_metal` that has not yet
/// been destroyed.
pub(crate) unsafe fn with_engine_ref<R, F>(
    fn_name: &str,
    engine: *const AvppEngine,
    fallback: R,
    f: F,
) -> R
where
    F: FnOnce(&AvppEngineBody) -> R,
{
    clear_last_error();
    if engine.is_null() {
        set_last_error(
            AvppStatus::NullHandle,
            format!("{fn_name}: null AvppEngine handle"),
        );
        return fallback;
    }
    if !engine.is_aligned() {
        set_last_error(
            AvppStatus::InvalidHandle,
            format!("{fn_name}: misaligned AvppEngine handle"),
        );
        return fallback;
    }
    // SAFETY: `engine` is non-null and aligned; per FFI contract it points to an `AvppEngine`
    // allocated by `engine_create_metal`. We validate the leading canary before forming `&`.
    let canary = unsafe { core::ptr::addr_of!((*engine).body.canary).read() };
    if canary != ENGINE_CANARY_ALIVE {
        set_last_error(
            AvppStatus::InvalidHandle,
            format!("{fn_name}: invalid or destroyed AvppEngine handle (canary=0x{canary:016x})"),
        );
        return fallback;
    }
    // SAFETY: Canary matched `ENGINE_CANARY_ALIVE`, so `engine` is live and reading `poisoned`
    // is sound.
    if unsafe { (*engine).is_poisoned() } {
        set_last_error(
            AvppStatus::Poisoned,
            format!("{fn_name}: AvppEngine handle is poisoned after a prior panic"),
        );
        return fallback;
    }

    match catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: Canary verified and handle is not poisoned; shared borrow lives only inside
        // this closure.
        let eng = unsafe { &(*engine).body };
        f(eng)
    })) {
        Ok(result) => result,
        Err(payload) => {
            // SAFETY: Borrow ended upon unwinding; setting the atomic poisoned flag is sound.
            unsafe { (*engine).mark_poisoned() };
            record_panic(fn_name, payload);
            fallback
        }
    }
}

/// Destroy an `AvppEngine` handle after validating and clearing its magic canary.
/// Poisoned handles are still destroyed cleanly so GPU and host resources are never leaked.
///
/// # Safety
/// `engine` must be null or a valid pointer returned by `engine_create_metal` and not freed yet.
pub(crate) unsafe fn destroy_engine(engine: *mut AvppEngine) {
    ffi_guard("engine_destroy", (), || {
        if engine.is_null() {
            return;
        }
        if !engine.is_aligned() {
            set_last_error(
                AvppStatus::InvalidHandle,
                "engine_destroy: misaligned AvppEngine handle",
            );
            return;
        }
        // SAFETY: `engine` is non-null and aligned; per FFI contract it was allocated by
        // `engine_create_metal`. Checking the leading canary guards against corrupt handles or
        // accidental double-destroy before taking `Box` ownership.
        let canary = unsafe { core::ptr::addr_of!((*engine).body.canary).read() };
        if canary != ENGINE_CANARY_ALIVE {
            let msg = format!(
                "engine_destroy: invalid or already-destroyed AvppEngine handle (canary=0x{canary:016x})"
            );
            log::error!("{msg}");
            set_last_error(AvppStatus::InvalidHandle, msg);
            return;
        }
        // SAFETY: Canary matched `ENGINE_CANARY_ALIVE`; volatile-zeroing the canary prevents
        // dead-store elimination before dropping the exclusively owned `Box<AvppEngine>`.
        unsafe {
            core::ptr::addr_of_mut!((*engine).body.canary).write_volatile(0);
            drop(Box::from_raw(engine));
        }
    });
}

/// Inspect whether `engine` is poisoned without clobbering thread-local error state.
///
/// # Safety
/// `engine` must be null or a valid pointer returned by `engine_create_metal`.
pub(crate) unsafe fn is_engine_poisoned(engine: *const AvppEngine) -> bool {
    ffi_guard_no_clear("engine_is_poisoned", false, || {
        if engine.is_null() || !engine.is_aligned() {
            return false;
        }
        // SAFETY: `engine` is non-null and aligned; validate canary before reading `poisoned`.
        let canary = unsafe { core::ptr::addr_of!((*engine).body.canary).read() };
        if canary != ENGINE_CANARY_ALIVE {
            return false;
        }
        // SAFETY: Canary matched `ENGINE_CANARY_ALIVE`, so reading the atomic flag is sound.
        unsafe { (*engine).is_poisoned() }
    })
}

/// Inspect whether `engine`'s underlying wgpu GPU device has been lost without clobbering
/// thread-local error state.
///
/// # Safety
/// `engine` must be null or a valid pointer returned by `engine_create_metal`.
pub(crate) unsafe fn is_engine_device_lost(engine: *const AvppEngine) -> bool {
    ffi_guard_no_clear("engine_is_device_lost", false, || {
        if engine.is_null() || !engine.is_aligned() {
            return false;
        }
        // SAFETY: `engine` is non-null and aligned; validate canary before accessing `inner`.
        let canary = unsafe { core::ptr::addr_of!((*engine).body.canary).read() };
        if canary != ENGINE_CANARY_ALIVE {
            return false;
        }
        // SAFETY: Canary matched `ENGINE_CANARY_ALIVE`, so `engine` is live and reading the
        // atomic device-lost flag via `inner.is_device_lost()` is sound.
        unsafe { (*engine).body.inner.is_device_lost() }
    })
}

/// Copy `engine`'s most recent uncaptured wgpu GPU error or device-lost diagnostic message into
/// `buf` without clobbering thread-local error state.
///
/// # Safety
/// `engine` must be null or a valid pointer returned by `engine_create_metal`.
/// If `buf` is non-null and `buf_len > 0`, `buf` must point to at least `buf_len` writable bytes.
pub(crate) unsafe fn copy_engine_last_gpu_error(
    engine: *const AvppEngine,
    buf: *mut c_char,
    buf_len: usize,
) -> usize {
    ffi_guard_no_clear("engine_last_gpu_error", 0, || {
        let msg = if engine.is_null() || !engine.is_aligned() {
            None
        } else {
            // SAFETY: `engine` is non-null and aligned; validate canary before accessing `inner`.
            let canary = unsafe { core::ptr::addr_of!((*engine).body.canary).read() };
            if canary != ENGINE_CANARY_ALIVE {
                None
            } else {
                // SAFETY: Canary matched `ENGINE_CANARY_ALIVE`, so `engine` is live and
                // `inner.last_gpu_error()` safely reads its internal mutex-guarded diagnostic.
                unsafe { (*engine).body.inner.last_gpu_error() }
            }
        };
        // SAFETY: Caller guarantees `buf` is valid for `buf_len` writable bytes when non-null
        // and `buf_len > 0`.
        unsafe { copy_utf8_message(msg.as_deref().unwrap_or(""), buf, buf_len) }
    })
}
