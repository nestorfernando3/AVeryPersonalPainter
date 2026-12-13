//! Structured FFI status codes, ABI version constant, and thread-local last error reporting.

use core::cell::RefCell;
use core::ffi::c_char;
use core::slice;
use std::borrow::Cow;

use engine_gpu::{EngineError, WatercolorEngine};

/// Monotonic C ABI version constant checked by native hosts at startup via `engine_abi_version()`.
pub const AVPP_ABI_VERSION: u32 = 1;

/// Structured status codes reported by FFI entry points via `engine_last_status()`.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AvppStatus {
    /// Last FFI call succeeded.
    Ok = 0,
    /// A required engine or layer handle pointer was null.
    NullHandle = 1,
    /// An engine handle failed alignment or canary verification (corrupt pointer or double-destroy).
    InvalidHandle = 2,
    /// One or more arguments were invalid (out-of-range enum, invalid slot/index, null/empty path, etc.).
    InvalidArgument = 3,
    /// Filesystem, encoding, or serialization I/O failure.
    IoError = 4,
    /// Document archive failed integrity, schema, or decompression validation.
    CorruptDocument = 5,
    /// GPU adapter, device, surface, or readback failure.
    GpuError = 6,
    /// Engine handle was poisoned by a prior panic and rejects further calls until destroyed.
    Poisoned = 7,
    /// An unexpected Rust panic was caught at the FFI boundary.
    InternalPanic = 8,
    /// Caller-supplied output buffer was smaller than required.
    BufferTooSmall = 9,
}

impl TryFrom<u32> for AvppStatus {
    type Error = u32;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            0 => Ok(Self::Ok),
            1 => Ok(Self::NullHandle),
            2 => Ok(Self::InvalidHandle),
            3 => Ok(Self::InvalidArgument),
            4 => Ok(Self::IoError),
            5 => Ok(Self::CorruptDocument),
            6 => Ok(Self::GpuError),
            7 => Ok(Self::Poisoned),
            8 => Ok(Self::InternalPanic),
            9 => Ok(Self::BufferTooSmall),
            other => Err(other),
        }
    }
}

struct LastErrorState {
    status: AvppStatus,
    message: String,
}

impl Default for LastErrorState {
    fn default() -> Self {
        Self {
            status: AvppStatus::Ok,
            message: String::new(),
        }
    }
}

thread_local! {
    static LAST_ERROR: RefCell<LastErrorState> = RefCell::new(LastErrorState::default());
}

/// Reset the current thread's last FFI status and error message to `AvppStatus::Ok`.
pub(crate) fn clear_last_error() {
    LAST_ERROR.with(|slot| {
        let mut state = slot.borrow_mut();
        state.status = AvppStatus::Ok;
        state.message.clear();
    });
}

/// Record a structured status code and human-readable UTF-8 diagnostic message on the current thread.
/// Interior NUL bytes are stripped so the message always round-trips cleanly as a C string.
pub(crate) fn set_last_error(status: AvppStatus, msg: impl Into<String>) {
    let mut sanitized = msg.into();
    if sanitized.contains('\0') {
        sanitized = sanitized.replace('\0', " ");
    }
    LAST_ERROR.with(|slot| {
        let mut state = slot.borrow_mut();
        state.status = status;
        state.message = sanitized;
    });
}

/// Query the current thread's last FFI status code without mutating it.
pub(crate) fn last_status() -> AvppStatus {
    LAST_ERROR.with(|slot| slot.borrow().status)
}

/// Copy a UTF-8 diagnostic string into `buf` (NUL-terminated, truncated cleanly on a UTF-8
/// character boundary to fit within `buf_len` bytes, replacing interior NULs with spaces).
///
/// Returns the total buffer length in bytes needed to store the full message **including** the
/// trailing NUL byte, or `0` when `msg` is empty.
///
/// Safe to call with `buf == null` or `buf_len == 0` to query the required allocation size.
///
/// # Safety
/// If `buf` is non-null and `buf_len > 0`, `buf` must point to at least `buf_len` writable bytes.
pub(crate) unsafe fn copy_utf8_message(msg: &str, buf: *mut c_char, buf_len: usize) -> usize {
    if msg.is_empty() {
        if !buf.is_null() && buf_len > 0 {
            // SAFETY: Caller guarantees `buf` points to at least `buf_len >= 1` writable bytes.
            unsafe {
                *buf = 0;
            }
        }
        return 0;
    }

    let sanitized: Cow<'_, str> = if msg.contains('\0') {
        Cow::Owned(msg.replace('\0', " "))
    } else {
        Cow::Borrowed(msg)
    };
    let text = sanitized.as_ref();
    let needed_with_nul = text.len().saturating_add(1);

    if buf.is_null() || buf_len == 0 {
        return needed_with_nul;
    }

    let max_bytes = buf_len - 1;
    let mut end = text.len().min(max_bytes);
    while end > 0 && !text.is_char_boundary(end) {
        end -= 1;
    }

    // SAFETY: Caller guarantees `buf` is non-null and points to at least `buf_len` writable
    // `c_char` elements (`u8` has identical size and alignment 1).
    let dst = unsafe { slice::from_raw_parts_mut(buf.cast::<u8>(), buf_len) };
    dst[..end].copy_from_slice(&text.as_bytes()[..end]);
    dst[end] = 0;

    needed_with_nul
}

/// Copy the current thread's last error message into `buf` (NUL-terminated, truncated cleanly on a
/// UTF-8 character boundary to fit within `buf_len` bytes).
///
/// Returns the total buffer length in bytes needed to store the full message **including** the
/// trailing NUL byte, or `0` when no error message is recorded.
///
/// Safe to call with `buf == null` or `buf_len == 0` to query the required allocation size.
///
/// # Safety
/// If `buf` is non-null and `buf_len > 0`, `buf` must point to at least `buf_len` writable bytes.
pub(crate) unsafe fn copy_last_error_message(buf: *mut c_char, buf_len: usize) -> usize {
    LAST_ERROR.with(|slot| {
        let state = slot.borrow();
        let msg = if state.status == AvppStatus::Ok {
            ""
        } else {
            state.message.as_str()
        };
        // SAFETY: Caller guarantees `buf` is valid for `buf_len` writable bytes when non-null
        // and `buf_len > 0`.
        unsafe { copy_utf8_message(msg, buf, buf_len) }
    })
}

/// Record an `EngineError` in the calling thread's FFI status/message, promoting to
/// `AvppStatus::GpuError` and appending `WatercolorEngine::last_gpu_error()` when the GPU device
/// is lost or a GPU error diagnostic is available.
pub(crate) fn record_engine_error(
    context: &str,
    engine: &WatercolorEngine,
    err: &EngineError,
    is_document_load: bool,
) {
    let device_lost = engine.is_device_lost();
    let status = if device_lost {
        AvppStatus::GpuError
    } else {
        status_from_engine_error(err, is_document_load)
    };
    let msg = match (device_lost, engine.last_gpu_error()) {
        (true, Some(gpu_msg)) => format!("{context} failed (GPU device lost: {gpu_msg}): {err}"),
        (true, None) => format!("{context} failed (GPU device lost): {err}"),
        (false, Some(gpu_msg)) if status == AvppStatus::GpuError => {
            format!("{context} failed: {err} (last GPU error: {gpu_msg})")
        }
        (false, _) => format!("{context} failed: {err}"),
    };
    log::warn!("{msg}");
    set_last_error(status, msg);
}

/// Map an internal `EngineError` to the most specific public `AvppStatus`.
pub(crate) fn status_from_engine_error(err: &EngineError, is_document_load: bool) -> AvppStatus {
    match err {
        EngineError::NoAdapter
        | EngineError::RequestDevice(_)
        | EngineError::CreateSurface(_)
        | EngineError::Readback(_) => AvppStatus::GpuError,
        EngineError::NullLayerPointer => AvppStatus::NullHandle,
        EngineError::Io(msg) => {
            if is_document_load && is_corrupt_document_message(msg) {
                AvppStatus::CorruptDocument
            } else {
                AvppStatus::IoError
            }
        }
    }
}

fn is_corrupt_document_message(msg: &str) -> bool {
    let lower = msg.to_ascii_lowercase();
    [
        "corrupt",
        "invalid",
        "truncated",
        "unexpected",
        "unsupported",
        "missing",
        "mismatch",
        "overflow",
        "exceeds",
        "lz4",
        "zip",
        "manifest",
        "schema",
        "magic",
        "checksum",
        "crc",
        "decompress",
        "header",
        "duplicate",
        "expected 'layers/'",
    ]
    .iter()
    .any(|needle| lower.contains(needle))
}
