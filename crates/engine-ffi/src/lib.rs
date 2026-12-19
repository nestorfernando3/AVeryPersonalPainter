//! Narrow C ABI facade generated with `cbindgen` for native shells (`apps/macos`).
//! Keeps zero-copy `StrokeSampleC` (40 bytes aligned) ring-buffer ingestion, validated `u32`
//! enum discriminants, structured `AvppStatus` error reporting, handle canary/poison guards,
//! and coarse-grained engine commands per ADR-0001 through ADR-0006 and Issue #13.

#![deny(unsafe_op_in_unsafe_fn)]
#![cfg_attr(not(test), deny(clippy::unwrap_used))]

use engine_media::MIXING_TRAY_SIZE;

pub mod api;
mod convert;
mod guard;
mod status;
mod types;

pub use api::*;
pub use convert::InvalidEnumValue;
pub use guard::AvppEngine;
pub use status::{AvppStatus, AVPP_ABI_VERSION};
pub use types::*;

/// Expected RGBA8 byte length for the Retina sculpted porcelain mixing tray preview buffer (`672*672*4`).
pub const MIXING_TRAY_RGBA8_BYTES: usize =
    (MIXING_TRAY_SIZE as usize) * (MIXING_TRAY_SIZE as usize) * 4;

#[cfg(test)]
mod tests;
