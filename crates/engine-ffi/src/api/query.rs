//! Static pigment catalog metadata, physical canvas sampling, and HUD telemetry FFI entry points.

use engine_core::{linear_p3_encode_transfer, PigmentCatalog};

use crate::convert::{default_dry_telemetry, sanitize_f32, write_utf8_fixed};
use crate::guard::{ffi_guard, with_engine_mut, with_engine_ref, AvppEngine};
use crate::status::{set_last_error, AvppStatus};
use crate::types::{AvppPigmentMetaC, AvppSampledRecipeC, EngineTelemetryC};

/// Query static metadata for one of the 14 traditional factory pigments (`index` in `0..14`).
#[no_mangle]
pub extern "C" fn engine_get_pigment_meta(index: u32) -> AvppPigmentMetaC {
    ffi_guard(
        "engine_get_pigment_meta",
        AvppPigmentMetaC::default(),
        || {
            let catalog = PigmentCatalog::v1_full();
            let all = catalog.all_pigments();
            let Some(profile) = all.get(index as usize) else {
                set_last_error(
                    AvppStatus::InvalidArgument,
                    format!(
                        "engine_get_pigment_meta: pigment index {index} out of range (expected 0..{})",
                        all.len()
                    ),
                );
                return AvppPigmentMetaC::default();
            };
            let [r, g, b] = linear_p3_encode_transfer(profile.preview_p3);
            AvppPigmentMetaC {
                id: profile.id as u32,
                preview_r: r,
                preview_g: g,
                preview_b: b,
                granulation: profile.granulation,
                staining: profile.staining,
                transparency: profile.transparency,
                valid: true,
                _pad: [0; 3],
                name: write_utf8_fixed(profile.name),
                code: write_utf8_fixed(profile.code),
            }
        },
    )
}

/// Perform physical sampling (`I`) at canvas coordinates `(x, y)` in pixels.
///
/// # Safety
/// `engine` must be a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_sample_canvas_physical(
    engine: *mut AvppEngine,
    x: f32,
    y: f32,
) -> AvppSampledRecipeC {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_mut(
            "engine_sample_canvas_physical",
            engine,
            AvppSampledRecipeC::default(),
            |eng| {
                let cx = sanitize_f32(x, 0.0).max(0.0);
                let cy = sanitize_f32(y, 0.0).max(0.0);
                AvppSampledRecipeC::from(eng.inner.sample_canvas_physical(cx, cy))
            },
        )
    }
}

/// Query the latest engine telemetry snapshot for the HUD.
///
/// # Safety
/// `engine` must be null or a valid pointer to `AvppEngine`.
#[no_mangle]
pub unsafe extern "C" fn engine_get_telemetry(engine: *const AvppEngine) -> EngineTelemetryC {
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe {
        with_engine_ref(
            "engine_get_telemetry",
            engine,
            default_dry_telemetry(),
            |eng| EngineTelemetryC::from(eng.inner.telemetry()),
        )
    }
}
