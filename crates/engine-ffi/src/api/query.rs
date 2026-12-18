//! Static pigment catalog metadata, physical canvas sampling, and HUD telemetry FFI entry points.

use std::sync::OnceLock;

use engine_core::{linear_p3_encode_transfer, ColorP3, PigmentCatalog, PigmentRecipe};

use crate::convert::{default_dry_telemetry, sanitize_f32, write_utf8_fixed};
use crate::guard::{ffi_guard, with_engine_mut, with_engine_ref, AvppEngine};
use crate::status::{set_last_error, AvppStatus};
use crate::types::{
    AvppCustomOpacityLevel, AvppCustomPigmentMetaC, AvppPigmentMetaC, AvppRecipeC,
    AvppSampledRecipeC, EngineTelemetryC,
};

/// Query static metadata for one of the 14 traditional factory pigments (`index` in `0..14`).
#[no_mangle]
pub extern "C" fn engine_get_pigment_meta(index: u32) -> AvppPigmentMetaC {
    ffi_guard(
        "engine_get_pigment_meta",
        AvppPigmentMetaC::default(),
        || {
            static PIGMENT_CATALOG: OnceLock<PigmentCatalog> = OnceLock::new();
            let catalog = PIGMENT_CATALOG.get_or_init(PigmentCatalog::v1_full);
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

/// Query custom pigment metadata for slot `14` or `15` on the active document.
///
/// Returns `true` when the query succeeds (even if the slot is currently empty, in which case
/// `out_meta->defined` is `false`). Returns `false` and sets `engine_last_status()` on a null or
/// invalid handle, out-of-range `slot` (expected `14` or `15`), or null/misaligned `out_meta`.
///
/// # Safety
/// `engine` must be null or a valid live `AvppEngine` pointer; `out_meta` must be null or point
/// to properly aligned writable storage for `AvppCustomPigmentMetaC`.
#[no_mangle]
pub unsafe extern "C" fn engine_get_custom_pigment(
    engine: *const AvppEngine,
    slot: u32,
    out_meta: *mut AvppCustomPigmentMetaC,
) -> bool {
    let body = |eng: &crate::guard::AvppEngineBody| {
        if out_meta.is_null() || !out_meta.is_aligned() {
            set_last_error(
                AvppStatus::InvalidArgument,
                "engine_get_custom_pigment: null or misaligned output pointer",
            );
            return false;
        }
        if !(14..=15).contains(&slot) {
            set_last_error(
                AvppStatus::InvalidArgument,
                format!("engine_get_custom_pigment: slot {slot} out of range (expected 14 or 15)"),
            );
            return false;
        }
        let meta = match eng.inner.custom_pigment_entry(slot as usize) {
            Some(entry) => {
                let [r, g, b] = linear_p3_encode_transfer(entry.preview_p3);
                let gpu = entry.to_gpu_data();
                AvppCustomPigmentMetaC {
                    slot,
                    preview_r: r,
                    preview_g: g,
                    preview_b: b,
                    opacity: AvppCustomOpacityLevel::from(entry.opacity) as u32,
                    granulation: gpu.phys_a[0],
                    staining: gpu.phys_a[1],
                    transparency: gpu.phys_a[2],
                    defined: true,
                    _pad: [0; 3],
                    name: write_utf8_fixed(&entry.name),
                }
            }
            None => AvppCustomPigmentMetaC {
                slot,
                defined: false,
                ..AvppCustomPigmentMetaC::default()
            },
        };
        // SAFETY: `out_meta` is non-null, verified aligned for `AvppCustomPigmentMetaC`,
        // and caller guarantees it points to writable storage.
        unsafe {
            out_meta.write(meta);
        }
        true
    };
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe { with_engine_ref("engine_get_custom_pigment", engine, false, body) }
}

/// Maximum recipes accepted by a single `engine_preview_recipes_p3` call.
const MAX_PREVIEW_RECIPES: usize = 65_536;

/// Evaluate `count` pigment recipes with the engine's exact spectral Kubelka-Munk preview model
/// (identical to telemetry `active_recipe_r/g/b`) and write transfer-encoded Display P3 triples
/// (`[0.0, 1.0]`) into `out_rgb` (`3 * count` floats). Does not change the active brush recipe.
///
/// # Safety
/// `engine` must be null or a valid live `AvppEngine` pointer; `recipes` must point to `count`
/// readable `AvppRecipeC` values and `out_rgb` to `3 * count` writable `f32` values.
#[no_mangle]
pub unsafe extern "C" fn engine_preview_recipes_p3(
    engine: *const AvppEngine,
    recipes: *const AvppRecipeC,
    count: usize,
    out_rgb: *mut f32,
) -> bool {
    let body = |eng: &crate::guard::AvppEngineBody| {
        if count == 0 {
            return true;
        }
        if recipes.is_null() || !recipes.is_aligned() || out_rgb.is_null() || !out_rgb.is_aligned()
        {
            set_last_error(
                AvppStatus::InvalidArgument,
                "engine_preview_recipes_p3: null or misaligned recipes/output pointer",
            );
            return false;
        }
        if count > MAX_PREVIEW_RECIPES {
            set_last_error(
                AvppStatus::InvalidArgument,
                format!(
                    "engine_preview_recipes_p3: count {count} exceeds maximum {MAX_PREVIEW_RECIPES}"
                ),
            );
            return false;
        }
        // SAFETY: `recipes` is non-null, aligned, and caller guarantees `count` readable values.
        let input = unsafe { core::slice::from_raw_parts(recipes, count) };
        // SAFETY: `out_rgb` is non-null, aligned, and caller guarantees `3 * count` writable floats.
        let output = unsafe { core::slice::from_raw_parts_mut(out_rgb, count * 3) };
        let parsed: Vec<PigmentRecipe> = input.iter().map(|r| PigmentRecipe::from(*r)).collect();
        let mut colors = vec![ColorP3::default(); count];
        eng.inner.preview_recipes_p3(&parsed, &mut colors);
        for (chunk, color) in output.as_chunks_mut::<3>().0.iter_mut().zip(colors.iter()) {
            let [r, g, b] = linear_p3_encode_transfer(*color);
            chunk[0] = sanitize_f32(r, 0.5).clamp(0.0, 1.0);
            chunk[1] = sanitize_f32(g, 0.5).clamp(0.0, 1.0);
            chunk[2] = sanitize_f32(b, 0.5).clamp(0.0, 1.0);
        }
        true
    };
    // SAFETY: Caller guarantees `engine` is null or a valid live `AvppEngine` pointer.
    unsafe { with_engine_ref("engine_preview_recipes_p3", engine, false, body) }
}

#[cfg(test)]
mod tests {
    use core::ffi::CStr;
    use core::mem::{align_of, offset_of, size_of};
    use std::ffi::CString;

    use engine_gpu::{EngineConfig, WatercolorEngine};

    use super::*;
    use crate::api::brush::engine_set_custom_pigment;
    use crate::api::document::{engine_load_avpp, engine_new_document, engine_save_avpp};
    use crate::api::lifecycle::{engine_destroy, engine_last_status};
    use crate::types::{AvppCanvasPreset, AvppSupportKind};

    fn decode_fixed_utf8(bytes: &[u8; 64]) -> String {
        CStr::from_bytes_until_nul(bytes)
            .expect("name must be NUL-terminated")
            .to_str()
            .expect("name must be valid UTF-8")
            .to_string()
    }

    #[test]
    fn custom_pigment_ffi_getter_validates_abi_pointers_slots_and_document_roundtrip() {
        // 1. C ABI layout assertions.
        assert_eq!(size_of::<AvppCustomPigmentMetaC>(), 100);
        assert_eq!(align_of::<AvppCustomPigmentMetaC>(), 4);
        assert_eq!(offset_of!(AvppCustomPigmentMetaC, slot), 0);
        assert_eq!(offset_of!(AvppCustomPigmentMetaC, preview_r), 4);
        assert_eq!(offset_of!(AvppCustomPigmentMetaC, preview_g), 8);
        assert_eq!(offset_of!(AvppCustomPigmentMetaC, preview_b), 12);
        assert_eq!(offset_of!(AvppCustomPigmentMetaC, opacity), 16);
        assert_eq!(offset_of!(AvppCustomPigmentMetaC, granulation), 20);
        assert_eq!(offset_of!(AvppCustomPigmentMetaC, staining), 24);
        assert_eq!(offset_of!(AvppCustomPigmentMetaC, transparency), 28);
        assert_eq!(offset_of!(AvppCustomPigmentMetaC, defined), 32);
        assert_eq!(offset_of!(AvppCustomPigmentMetaC, name), 36);

        let inner_a =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless engine A");
        let eng_a = AvppEngine::new_headless_for_test(inner_a);
        let temp_path = std::env::temp_dir().join(format!(
            "avpp_ffi_custom_pigments_{}.avpp",
            std::process::id()
        ));
        let _ = std::fs::remove_file(&temp_path);
        let path_c = CString::new(temp_path.to_str().expect("utf8 path")).expect("valid CString");

        // SAFETY: Exercising FFI pointer/slot validation and round-trip on live headless handles.
        unsafe {
            let mut out = AvppCustomPigmentMetaC::default();

            // 2. Null handle and corrupt/misaligned handles fail cleanly.
            assert!(!engine_get_custom_pigment(core::ptr::null(), 14, &mut out));
            assert_eq!(engine_last_status(), AvppStatus::NullHandle as u32);

            let misaligned_eng = core::ptr::without_provenance::<AvppEngine>(1);
            assert!(!engine_get_custom_pigment(misaligned_eng, 14, &mut out));
            assert_eq!(engine_last_status(), AvppStatus::InvalidHandle as u32);

            // 3. Out-of-range slots and null/misaligned `out_meta` fail with `InvalidArgument`.
            for bad_slot in [0u32, 13, 16, u32::MAX] {
                assert!(!engine_get_custom_pigment(eng_a, bad_slot, &mut out));
                assert_eq!(engine_last_status(), AvppStatus::InvalidArgument as u32);
            }
            assert!(!engine_get_custom_pigment(eng_a, 14, core::ptr::null_mut()));
            assert_eq!(engine_last_status(), AvppStatus::InvalidArgument as u32);

            let mut raw_buf = [0u8; size_of::<AvppCustomPigmentMetaC>() + 8];
            let offset = usize::from(
                raw_buf
                    .as_mut_ptr()
                    .cast::<AvppCustomPigmentMetaC>()
                    .is_aligned(),
            );
            let misaligned_out = raw_buf
                .as_mut_ptr()
                .wrapping_add(offset)
                .cast::<AvppCustomPigmentMetaC>();
            assert!(!misaligned_out.is_aligned());
            assert!(!engine_get_custom_pigment(eng_a, 14, misaligned_out));
            assert_eq!(engine_last_status(), AvppStatus::InvalidArgument as u32);

            // 4. Empty slots report `defined == false` with `AvppStatus::Ok`.
            for slot in [14u32, 15u32] {
                assert!(engine_get_custom_pigment(eng_a, slot, &mut out));
                assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
                assert_eq!(out.slot, slot);
                assert!(!out.defined);
            }

            // 5. Define slots 14 and 15 and verify transfer-encoded P3 RGB + metadata round-trip.
            let name14 = CString::new("Añil Marino").expect("utf8");
            let name15 = CString::new("Ocre Caribe").expect("utf8");
            assert!(engine_set_custom_pigment(
                eng_a,
                14,
                0.14,
                0.30,
                0.74,
                AvppCustomOpacityLevel::Transparent as u32,
                name14.as_ptr(),
            ));
            assert!(engine_set_custom_pigment(
                eng_a,
                15,
                0.86,
                0.54,
                0.18,
                AvppCustomOpacityLevel::Opaque as u32,
                name15.as_ptr(),
            ));

            assert!(engine_get_custom_pigment(eng_a, 14, &mut out));
            assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
            assert!(out.defined);
            assert_eq!(out.slot, 14);
            assert_eq!(out.opacity, AvppCustomOpacityLevel::Transparent as u32);
            assert_eq!(decode_fixed_utf8(&out.name), "Añil Marino");
            assert!((out.preview_r - 0.14).abs() < 1e-3);
            assert!((out.preview_g - 0.30).abs() < 1e-3);
            assert!((out.preview_b - 0.74).abs() < 1e-3);
            assert!(out.transparency > 0.8);

            assert!(engine_get_custom_pigment(eng_a, 15, &mut out));
            assert!(out.defined);
            assert_eq!(out.slot, 15);
            assert_eq!(out.opacity, AvppCustomOpacityLevel::Opaque as u32);
            assert_eq!(decode_fixed_utf8(&out.name), "Ocre Caribe");
            assert!((out.preview_r - 0.86).abs() < 1e-3);
            assert!((out.preview_g - 0.54).abs() < 1e-3);
            assert!((out.preview_b - 0.18).abs() < 1e-3);
            assert!(out.transparency < 0.25);

            // 6. Persist to `.avpp` and load into a fresh headless engine: both slots restore cleanly.
            assert!(engine_save_avpp(eng_a, path_c.as_ptr()));
            let inner_b =
                WatercolorEngine::new_headless(EngineConfig::default()).expect("headless engine B");
            let eng_b = AvppEngine::new_headless_for_test(inner_b);
            assert!(engine_load_avpp(eng_b, path_c.as_ptr()));

            assert!(engine_get_custom_pigment(eng_b, 14, &mut out));
            assert!(out.defined);
            assert_eq!(decode_fixed_utf8(&out.name), "Añil Marino");
            assert_eq!(out.opacity, AvppCustomOpacityLevel::Transparent as u32);
            assert!((out.preview_r - 0.14).abs() < 1e-3);

            assert!(engine_get_custom_pigment(eng_b, 15, &mut out));
            assert!(out.defined);
            assert_eq!(decode_fixed_utf8(&out.name), "Ocre Caribe");
            assert_eq!(out.opacity, AvppCustomOpacityLevel::Opaque as u32);
            assert!((out.preview_b - 0.18).abs() < 1e-3);

            // 7. `engine_new_document` clears both custom slots.
            engine_new_document(
                eng_b,
                AvppCanvasPreset::Canvas2K as u32,
                AvppSupportKind::ColdPressCotton as u32,
                0.35,
            );
            for slot in [14u32, 15u32] {
                assert!(engine_get_custom_pigment(eng_b, slot, &mut out));
                assert!(!out.defined);
            }

            // 8. Null handle on `engine_sample_canvas_physical` sets `AvppStatus::NullHandle`.
            let _ = engine_sample_canvas_physical(core::ptr::null_mut(), 10.0, 10.0);
            assert_eq!(engine_last_status(), AvppStatus::NullHandle as u32);

            engine_destroy(eng_b);
            engine_destroy(eng_a);
        }

        let _ = std::fs::remove_file(&temp_path);
    }

    #[test]
    fn preview_recipes_ffi_matches_telemetry_without_changing_active_recipe() {
        use crate::api::brush::{engine_get_pigment_recipe, engine_set_pigment_recipe};

        let inner =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless engine");
        let eng = AvppEngine::new_headless_for_test(inner);

        let mut blue_yellow = PigmentRecipe {
            slots: [0.0; 16],
            water: 0.62,
            load: 0.74,
        };
        blue_yellow.slots[0] = 0.5;
        blue_yellow.slots[1] = 0.5;
        let mut crimson = blue_yellow;
        crimson.slots = [0.0; 16];
        crimson.slots[6] = 1.0;
        let recipes = [AvppRecipeC::from(blue_yellow), AvppRecipeC::from(crimson)];
        let mut out = [0.0f32; 6];

        // SAFETY: `eng` is a live engine; buffers sized for 2 recipes / 6 floats.
        unsafe {
            let before = engine_get_pigment_recipe(eng);
            assert!(engine_preview_recipes_p3(
                eng,
                recipes.as_ptr(),
                2,
                out.as_mut_ptr()
            ));
            assert_eq!(
                engine_get_pigment_recipe(eng),
                before,
                "preview must not mutate brush"
            );

            for (i, recipe) in recipes.iter().enumerate() {
                engine_set_pigment_recipe(eng.cast(), *recipe);
                let t = engine_get_telemetry(eng);
                assert!((t.active_recipe_r - out[i * 3]).abs() < 1e-5);
                assert!((t.active_recipe_g - out[i * 3 + 1]).abs() < 1e-5);
                assert!((t.active_recipe_b - out[i * 3 + 2]).abs() < 1e-5);
            }
            // Blue + yellow must resolve green-dominant; crimson red-dominant.
            assert!(out[1] > out[0] && out[1] > out[2]);
            assert!(out[3] > out[4] && out[3] > out[5]);

            // Pointer / count validation.
            assert!(engine_preview_recipes_p3(
                eng,
                recipes.as_ptr(),
                0,
                core::ptr::null_mut()
            ));
            assert!(!engine_preview_recipes_p3(
                eng,
                core::ptr::null(),
                2,
                out.as_mut_ptr()
            ));
            assert_eq!(engine_last_status(), AvppStatus::InvalidArgument as u32);
            assert!(!engine_preview_recipes_p3(
                eng,
                recipes.as_ptr(),
                2,
                core::ptr::null_mut()
            ));
            assert!(!engine_preview_recipes_p3(
                core::ptr::null(),
                recipes.as_ptr(),
                2,
                out.as_mut_ptr()
            ));
            engine_destroy(eng);
        }
    }
}
