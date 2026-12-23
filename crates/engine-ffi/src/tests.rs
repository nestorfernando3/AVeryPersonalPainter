use core::ffi::{c_char, c_void, CStr};
use core::mem::{align_of, offset_of, size_of};
use std::ffi::CString;

use engine_core::{
    linear_p3_encode_transfer, CanvasSizePreset, ColorP3, CustomOpacityLevel, ExportFormat,
    LayerBlendMode, LayerWetState, MixingTrayToolMode, PigmentId, PigmentSetKind, StudioTheme,
    SupportKind, ToolKind, MAX_PIGMENT_SLOTS,
};
use engine_gpu::{EngineConfig, RenderMode, ViewportTransform, WatercolorEngine};
use engine_stroke::{PointerKind, PressureCurvePreset, StabilizationMode, StrokePhase};

use crate::convert::{decode_p3_transfer_to_linear, stroke_sample_from_c, write_utf8_fixed};
use crate::guard::{ffi_guard, with_engine_mut, AvppEngine};
use crate::status::{clear_last_error, set_last_error, AvppStatus, AVPP_ABI_VERSION};
use crate::*;

fn read_last_error_string() -> String {
    // SAFETY: Null pointer with length 0 is explicitly safe to query required buffer length.
    let needed = unsafe { engine_last_error_message(core::ptr::null_mut(), 0) };
    if needed == 0 {
        return String::new();
    }
    let mut buf = vec![0 as c_char; needed];
    // SAFETY: `buf` holds `needed` writable `c_char` bytes.
    let written_needed = unsafe { engine_last_error_message(buf.as_mut_ptr(), buf.len()) };
    assert_eq!(written_needed, needed);
    // SAFETY: `engine_last_error_message` always writes a trailing NUL byte within `buf`.
    unsafe { CStr::from_ptr(buf.as_ptr()) }
        .to_str()
        .expect("error message must be valid UTF-8")
        .to_owned()
}

fn assert_last_error(expected_status: AvppStatus) {
    assert_eq!(
        engine_last_status(),
        expected_status as u32,
        "unexpected AvppStatus (message: {:?})",
        read_last_error_string()
    );
    let msg = read_last_error_string();
    assert!(
        !msg.is_empty(),
        "expected non-empty error message for {expected_status:?}"
    );
}

#[test]
fn c_abi_struct_sizes_alignments_and_offsets() {
    assert_eq!(size_of::<StrokeSampleC>(), 40);
    assert_eq!(align_of::<StrokeSampleC>(), 8);
    assert_eq!(offset_of!(StrokeSampleC, x), 0);
    assert_eq!(offset_of!(StrokeSampleC, y), 4);
    assert_eq!(offset_of!(StrokeSampleC, pressure), 8);
    assert_eq!(offset_of!(StrokeSampleC, altitude), 12);
    assert_eq!(offset_of!(StrokeSampleC, azimuth), 16);
    assert_eq!(offset_of!(StrokeSampleC, barrel_rotation), 20);
    assert_eq!(offset_of!(StrokeSampleC, time_sec), 24);
    assert_eq!(offset_of!(StrokeSampleC, phase), 32);
    assert_eq!(offset_of!(StrokeSampleC, pointer_kind), 33);
    assert_eq!(offset_of!(StrokeSampleC, buttons_mask), 34);
    assert_eq!(offset_of!(StrokeSampleC, _reserved), 36);

    assert_eq!(size_of::<ViewportStateC>(), 20);
    assert_eq!(align_of::<ViewportStateC>(), 4);
    assert_eq!(offset_of!(ViewportStateC, pan_x), 0);
    assert_eq!(offset_of!(ViewportStateC, pan_y), 4);
    assert_eq!(offset_of!(ViewportStateC, zoom), 8);
    assert_eq!(offset_of!(ViewportStateC, rotation_rad), 12);
    assert_eq!(offset_of!(ViewportStateC, flip_x), 16);
    assert_eq!(offset_of!(ViewportStateC, _pad), 17);

    assert_eq!(size_of::<EngineTelemetryC>(), 88);
    assert_eq!(align_of::<EngineTelemetryC>(), 8);
    assert_eq!(offset_of!(EngineTelemetryC, fps), 0);
    assert_eq!(offset_of!(EngineTelemetryC, gpu_frame_ms), 4);
    assert_eq!(offset_of!(EngineTelemetryC, sim_hz), 8);
    assert_eq!(offset_of!(EngineTelemetryC, active_tiles), 12);
    assert_eq!(offset_of!(EngineTelemetryC, total_tiles), 16);
    assert_eq!(offset_of!(EngineTelemetryC, wet_state), 20);
    assert_eq!(offset_of!(EngineTelemetryC, canvas_width), 24);
    assert_eq!(offset_of!(EngineTelemetryC, canvas_height), 28);
    assert_eq!(offset_of!(EngineTelemetryC, vram_bytes), 32);
    assert_eq!(offset_of!(EngineTelemetryC, brush_water_remaining), 40);
    assert_eq!(offset_of!(EngineTelemetryC, brush_pigment_remaining), 44);
    assert_eq!(offset_of!(EngineTelemetryC, layer_count), 48);
    assert_eq!(offset_of!(EngineTelemetryC, active_layer_index), 52);
    assert_eq!(offset_of!(EngineTelemetryC, undo_steps), 56);
    assert_eq!(offset_of!(EngineTelemetryC, redo_steps), 60);
    assert_eq!(offset_of!(EngineTelemetryC, undo_ram_bytes), 64);
    assert_eq!(offset_of!(EngineTelemetryC, active_recipe_r), 72);
    assert_eq!(offset_of!(EngineTelemetryC, active_recipe_g), 76);
    assert_eq!(offset_of!(EngineTelemetryC, active_recipe_b), 80);
    assert_eq!(offset_of!(EngineTelemetryC, can_undo), 84);
    assert_eq!(offset_of!(EngineTelemetryC, can_redo), 85);

    assert_eq!(size_of::<AvppLayerInfoC>(), 88);
    assert_eq!(align_of::<AvppLayerInfoC>(), 8);
    assert_eq!(offset_of!(AvppLayerInfoC, id), 0);
    assert_eq!(offset_of!(AvppLayerInfoC, opacity), 8);
    assert_eq!(offset_of!(AvppLayerInfoC, wet_state), 12);
    assert_eq!(offset_of!(AvppLayerInfoC, visible), 16);
    assert_eq!(offset_of!(AvppLayerInfoC, locked), 17);
    assert_eq!(offset_of!(AvppLayerInfoC, has_graphite), 18);
    assert_eq!(offset_of!(AvppLayerInfoC, has_paint), 19);
    assert_eq!(offset_of!(AvppLayerInfoC, valid), 20);
    assert_eq!(offset_of!(AvppLayerInfoC, blend_mode), 21);
    assert_eq!(offset_of!(AvppLayerInfoC, has_mask), 22);
    assert_eq!(offset_of!(AvppLayerInfoC, name), 24);

    assert_eq!(size_of::<AvppRecipeC>(), 72);
    assert_eq!(align_of::<AvppRecipeC>(), 4);
    assert_eq!(offset_of!(AvppRecipeC, slots), 0);
    assert_eq!(offset_of!(AvppRecipeC, water), 64);
    assert_eq!(offset_of!(AvppRecipeC, load), 68);

    assert_eq!(size_of::<AvppSampledRecipeC>(), 92);
    assert_eq!(align_of::<AvppSampledRecipeC>(), 4);
    assert_eq!(offset_of!(AvppSampledRecipeC, recipe), 0);
    assert_eq!(offset_of!(AvppSampledRecipeC, preview_r), 72);
    assert_eq!(offset_of!(AvppSampledRecipeC, preview_g), 76);
    assert_eq!(offset_of!(AvppSampledRecipeC, preview_b), 80);
    assert_eq!(offset_of!(AvppSampledRecipeC, perceptual_delta), 84);
    assert_eq!(offset_of!(AvppSampledRecipeC, exact_wet_sample), 88);
    assert_eq!(offset_of!(AvppSampledRecipeC, used_custom_fallback), 89);

    assert_eq!(size_of::<AvppPigmentMetaC>(), 112);
    assert_eq!(align_of::<AvppPigmentMetaC>(), 4);
    assert_eq!(offset_of!(AvppPigmentMetaC, id), 0);
    assert_eq!(offset_of!(AvppPigmentMetaC, preview_r), 4);
    assert_eq!(offset_of!(AvppPigmentMetaC, preview_g), 8);
    assert_eq!(offset_of!(AvppPigmentMetaC, preview_b), 12);
    assert_eq!(offset_of!(AvppPigmentMetaC, granulation), 16);
    assert_eq!(offset_of!(AvppPigmentMetaC, staining), 20);
    assert_eq!(offset_of!(AvppPigmentMetaC, transparency), 24);
    assert_eq!(offset_of!(AvppPigmentMetaC, valid), 28);
    assert_eq!(offset_of!(AvppPigmentMetaC, name), 32);
    assert_eq!(offset_of!(AvppPigmentMetaC, code), 96);

    assert_eq!(size_of::<AvppSafeInsetsC>(), 16);
    assert_eq!(align_of::<AvppSafeInsetsC>(), 4);
    assert_eq!(offset_of!(AvppSafeInsetsC, top), 0);
    assert_eq!(offset_of!(AvppSafeInsetsC, left), 4);
    assert_eq!(offset_of!(AvppSafeInsetsC, bottom), 8);
    assert_eq!(offset_of!(AvppSafeInsetsC, right), 12);

    assert_eq!(size_of::<AvppBrushDynamicsC>(), 20);
    assert_eq!(align_of::<AvppBrushDynamicsC>(), 4);
    assert_eq!(offset_of!(AvppBrushDynamicsC, opacity), 0);
    assert_eq!(offset_of!(AvppBrushDynamicsC, flow), 4);
    assert_eq!(offset_of!(AvppBrushDynamicsC, granulation_boost), 8);
    assert_eq!(offset_of!(AvppBrushDynamicsC, spacing_scale), 12);
    assert_eq!(offset_of!(AvppBrushDynamicsC, jitter), 16);

    assert_eq!(size_of::<AvppTimelapseResultC>(), 16);
    assert_eq!(align_of::<AvppTimelapseResultC>(), 4);
    assert_eq!(offset_of!(AvppTimelapseResultC, frame_count), 0);
    assert_eq!(offset_of!(AvppTimelapseResultC, width), 4);
    assert_eq!(offset_of!(AvppTimelapseResultC, height), 8);
    assert_eq!(offset_of!(AvppTimelapseResultC, starts_mid_history), 12);
    assert_eq!(offset_of!(AvppTimelapseResultC, _pad), 13);
}

#[test]
fn enum_conversions_roundtrip_all_variants_and_reject_invalid() {
    for (c_val, r_val) in [
        (AvppStrokePhase::Down, StrokePhase::Down),
        (AvppStrokePhase::Move, StrokePhase::Move),
        (AvppStrokePhase::Up, StrokePhase::Up),
        (AvppStrokePhase::Hover, StrokePhase::Hover),
        (AvppStrokePhase::Cancel, StrokePhase::Cancel),
    ] {
        assert_eq!(AvppStrokePhase::try_from(c_val as u8), Ok(c_val));
        assert_eq!(StrokePhase::from(c_val), r_val);
        assert_eq!(AvppStrokePhase::from(r_val), c_val);
        assert_eq!(StrokePhase::from_u8(c_val as u8), r_val);
    }
    assert!(AvppStrokePhase::try_from(5).is_err());
    assert!(AvppStrokePhase::try_from(u8::MAX).is_err());
    assert_eq!(StrokePhase::from_u8(255), StrokePhase::Cancel);

    for (c_val, r_val) in [
        (AvppPointerKind::Pen, PointerKind::Pen),
        (AvppPointerKind::Eraser, PointerKind::Eraser),
        (AvppPointerKind::Mouse, PointerKind::Mouse),
        (AvppPointerKind::Trackpad, PointerKind::Trackpad),
    ] {
        assert_eq!(AvppPointerKind::try_from(c_val as u8), Ok(c_val));
        assert_eq!(PointerKind::from(c_val), r_val);
        assert_eq!(AvppPointerKind::from(r_val), c_val);
        assert_eq!(PointerKind::from_u8(c_val as u8), r_val);
    }
    assert!(AvppPointerKind::try_from(4).is_err());
    assert!(AvppPointerKind::try_from(u8::MAX).is_err());
    assert_eq!(PointerKind::from_u8(99), PointerKind::Trackpad);

    for (c_val, r_val) in [
        (AvppToolKind::WatercolorRound, ToolKind::WatercolorRound),
        (AvppToolKind::WaterBrush, ToolKind::WaterBrush),
        (AvppToolKind::AbsorbentSponge, ToolKind::AbsorbentSponge),
        (AvppToolKind::WatercolorMop, ToolKind::WatercolorMop),
        (AvppToolKind::WatercolorFlat, ToolKind::WatercolorFlat),
        (AvppToolKind::WatercolorLiner, ToolKind::WatercolorLiner),
        (AvppToolKind::Graphite2H, ToolKind::Graphite2H),
        (AvppToolKind::Graphite2B, ToolKind::Graphite2B),
        (AvppToolKind::Graphite6B, ToolKind::Graphite6B),
        (AvppToolKind::KneadedEraser, ToolKind::KneadedEraser),
        (AvppToolKind::WatercolorFilbert, ToolKind::WatercolorFilbert),
        (AvppToolKind::WatercolorFan, ToolKind::WatercolorFan),
        (
            AvppToolKind::WatercolorDryBristle,
            ToolKind::WatercolorDryBristle,
        ),
        (
            AvppToolKind::WatercolorSplatter,
            ToolKind::WatercolorSplatter,
        ),
        (AvppToolKind::GouacheOpaque, ToolKind::GouacheOpaque),
        (AvppToolKind::SumiCalligraphy, ToolKind::SumiCalligraphy),
        (AvppToolKind::DipPenInk, ToolKind::DipPenInk),
        (AvppToolKind::WillowCharcoal, ToolKind::WillowCharcoal),
        (AvppToolKind::MaskingFluid, ToolKind::MaskingFluid),
        (AvppToolKind::MaskRemover, ToolKind::MaskRemover),
    ] {
        assert_eq!(AvppToolKind::try_from(c_val as u32), Ok(c_val));
        assert_eq!(ToolKind::from(c_val), r_val);
        assert_eq!(AvppToolKind::from(r_val), c_val);
        assert_eq!(ToolKind::from_u32(c_val as u32), r_val);
    }
    assert!(AvppToolKind::try_from(20).is_err());
    assert!(AvppToolKind::try_from(999).is_err());
    assert!(AvppToolKind::try_from(u32::MAX).is_err());

    for (c_val, r_val) in [
        (AvppMixingTrayMode::MixBrush, MixingTrayToolMode::MixBrush),
        (
            AvppMixingTrayMode::WaterDropper,
            MixingTrayToolMode::WaterDropper,
        ),
        (AvppMixingTrayMode::CleanWipe, MixingTrayToolMode::CleanWipe),
        (
            AvppMixingTrayMode::SampleOnly,
            MixingTrayToolMode::SampleOnly,
        ),
    ] {
        assert_eq!(AvppMixingTrayMode::try_from(c_val as u32), Ok(c_val));
        assert_eq!(MixingTrayToolMode::from(c_val), r_val);
        assert_eq!(AvppMixingTrayMode::from(r_val), c_val);
        assert_eq!(MixingTrayToolMode::from_u32(c_val as u32), r_val);
    }
    assert!(AvppMixingTrayMode::try_from(4).is_err());
    assert!(AvppMixingTrayMode::try_from(u32::MAX).is_err());

    for (c_val, r_val) in [
        (AvppPigmentId::UltramarineBlue, PigmentId::UltramarineBlue),
        (AvppPigmentId::IndianYellow, PigmentId::IndianYellow),
        (AvppPigmentId::BurntUmber, PigmentId::BurntUmber),
        (AvppPigmentId::LemonYellow, PigmentId::LemonYellow),
        (AvppPigmentId::YellowOchre, PigmentId::YellowOchre),
        (AvppPigmentId::PyrrolRed, PigmentId::PyrrolRed),
        (AvppPigmentId::AlizarinCrimson, PigmentId::AlizarinCrimson),
        (AvppPigmentId::CobaltBlue, PigmentId::CobaltBlue),
        (AvppPigmentId::PhthaloBlue, PigmentId::PhthaloBlue),
        (AvppPigmentId::ViridianGreen, PigmentId::ViridianGreen),
        (AvppPigmentId::BurntSienna, PigmentId::BurntSienna),
        (AvppPigmentId::PaynesGrey, PigmentId::PaynesGrey),
        (AvppPigmentId::DioxazineViolet, PigmentId::DioxazineViolet),
        (AvppPigmentId::TitaniumWhite, PigmentId::TitaniumWhite),
    ] {
        assert_eq!(AvppPigmentId::try_from(c_val as u32), Ok(c_val));
        assert_eq!(PigmentId::from(c_val), r_val);
        assert_eq!(AvppPigmentId::from(r_val), c_val);
    }
    assert!(AvppPigmentId::try_from(14).is_err());
    assert!(AvppPigmentId::try_from(u32::MAX).is_err());

    for (c_val, r_val) in [
        (AvppCanvasPreset::Canvas2K, CanvasSizePreset::Canvas2K),
        (AvppCanvasPreset::Canvas4K, CanvasSizePreset::Canvas4K),
        (
            AvppCanvasPreset::CanvasA4Portrait,
            CanvasSizePreset::CanvasA4Portrait,
        ),
        (
            AvppCanvasPreset::CanvasA4Landscape,
            CanvasSizePreset::CanvasA4Landscape,
        ),
        (
            AvppCanvasPreset::Canvas3x2Landscape,
            CanvasSizePreset::Canvas3x2Landscape,
        ),
        (
            AvppCanvasPreset::CanvasA4Portrait300,
            CanvasSizePreset::CanvasA4Portrait300,
        ),
        (
            AvppCanvasPreset::CanvasA4Landscape300,
            CanvasSizePreset::CanvasA4Landscape300,
        ),
    ] {
        assert_eq!(AvppCanvasPreset::try_from(c_val as u32), Ok(c_val));
        assert_eq!(CanvasSizePreset::from(c_val), r_val);
        assert_eq!(AvppCanvasPreset::from(r_val), c_val);
    }
    assert!(AvppCanvasPreset::try_from(7).is_err());

    for (c_val, r_val) in [
        (AvppRenderMode::StudioPaper, RenderMode::StudioPaper),
        (AvppRenderMode::MoistureMap, RenderMode::MoistureMap),
    ] {
        assert_eq!(AvppRenderMode::try_from(c_val as u32), Ok(c_val));
        assert_eq!(RenderMode::from(c_val), r_val);
        assert_eq!(AvppRenderMode::from(r_val), c_val);
    }
    assert!(AvppRenderMode::try_from(2).is_err());

    for (c_val, r_val) in [
        (
            AvppStabilizationMode::DirectOneEuro,
            StabilizationMode::DirectOneEuro,
        ),
        (
            AvppStabilizationMode::SmoothCircular,
            StabilizationMode::SmoothCircular,
        ),
    ] {
        assert_eq!(AvppStabilizationMode::try_from(c_val as u32), Ok(c_val));
        assert_eq!(StabilizationMode::from(c_val), r_val);
        assert_eq!(AvppStabilizationMode::from(r_val), c_val);
    }
    assert!(AvppStabilizationMode::try_from(2).is_err());

    for (c_val, r_val) in [
        (AvppPressurePreset::Soft, PressureCurvePreset::Soft),
        (AvppPressurePreset::Balanced, PressureCurvePreset::Balanced),
        (AvppPressurePreset::Firm, PressureCurvePreset::Firm),
    ] {
        assert_eq!(AvppPressurePreset::try_from(c_val as u32), Ok(c_val));
        assert_eq!(PressureCurvePreset::from(c_val), r_val);
        assert_eq!(AvppPressurePreset::from(r_val), c_val);
    }
    assert!(AvppPressurePreset::try_from(3).is_err());

    for (c_val, r_val) in [
        (
            AvppSupportKind::ColdPressCotton,
            SupportKind::ColdPressCotton,
        ),
        (AvppSupportKind::RoughCotton, SupportKind::RoughCotton),
        (AvppSupportKind::HotPressCotton, SupportKind::HotPressCotton),
        (
            AvppSupportKind::WarmCreamCotton,
            SupportKind::WarmCreamCotton,
        ),
    ] {
        assert_eq!(AvppSupportKind::try_from(c_val as u32), Ok(c_val));
        assert_eq!(SupportKind::from(c_val), r_val);
        assert_eq!(AvppSupportKind::from(r_val), c_val);
    }
    assert!(AvppSupportKind::try_from(4).is_err());

    for (c_val, r_val) in [
        (AvppStudioTheme::LightStone, StudioTheme::LightStone),
        (AvppStudioTheme::DarkNeutral, StudioTheme::DarkNeutral),
    ] {
        assert_eq!(AvppStudioTheme::try_from(c_val as u32), Ok(c_val));
        assert_eq!(StudioTheme::from(c_val), r_val);
        assert_eq!(AvppStudioTheme::from(r_val), c_val);
    }
    assert!(AvppStudioTheme::try_from(2).is_err());

    for (c_val, r_val) in [
        (AvppExportFormat::Png8DisplayP3, ExportFormat::Png8DisplayP3),
        (
            AvppExportFormat::Png16DisplayP3,
            ExportFormat::Png16DisplayP3,
        ),
        (AvppExportFormat::Png8Srgb, ExportFormat::Png8Srgb),
        (AvppExportFormat::JpegDisplayP3, ExportFormat::JpegDisplayP3),
        (AvppExportFormat::JpegSrgb, ExportFormat::JpegSrgb),
        (
            AvppExportFormat::OpenRasterLayers,
            ExportFormat::OpenRasterLayers,
        ),
        (
            AvppExportFormat::PhotoshopLayers,
            ExportFormat::PhotoshopLayers,
        ),
    ] {
        assert_eq!(AvppExportFormat::try_from(c_val as u32), Ok(c_val));
        assert_eq!(ExportFormat::from(c_val), r_val);
        assert_eq!(AvppExportFormat::from(r_val), c_val);
    }
    assert!(AvppExportFormat::try_from(7).is_err());

    for (c_val, r_val) in [
        (
            AvppCustomOpacityLevel::Transparent,
            CustomOpacityLevel::Transparent,
        ),
        (
            AvppCustomOpacityLevel::SemiOpaque,
            CustomOpacityLevel::SemiOpaque,
        ),
        (AvppCustomOpacityLevel::Opaque, CustomOpacityLevel::Opaque),
    ] {
        assert_eq!(AvppCustomOpacityLevel::try_from(c_val as u32), Ok(c_val));
        assert_eq!(CustomOpacityLevel::from(c_val), r_val);
        assert_eq!(AvppCustomOpacityLevel::from(r_val), c_val);
    }
    assert!(AvppCustomOpacityLevel::try_from(3).is_err());

    for (c_val, r_val) in [
        (AvppPigmentSetKind::Classic14, PigmentSetKind::Classic14),
        (
            AvppPigmentSetKind::LimitedTriad,
            PigmentSetKind::LimitedTriad,
        ),
        (
            AvppPigmentSetKind::EarthBotanical,
            PigmentSetKind::EarthBotanical,
        ),
    ] {
        assert_eq!(AvppPigmentSetKind::try_from(c_val as u32), Ok(c_val));
        assert_eq!(PigmentSetKind::from(c_val), r_val);
        assert_eq!(AvppPigmentSetKind::from(r_val), c_val);
    }
    assert!(AvppPigmentSetKind::try_from(3).is_err());

    for (c_val, r_val) in [
        (AvppLayerBlendMode::Normal, LayerBlendMode::Normal),
        (
            AvppLayerBlendMode::MultiplyGlaze,
            LayerBlendMode::MultiplyGlaze,
        ),
        (AvppLayerBlendMode::ScreenLight, LayerBlendMode::ScreenLight),
    ] {
        assert_eq!(AvppLayerBlendMode::try_from(c_val as u32), Ok(c_val));
        assert_eq!(LayerBlendMode::from(c_val), r_val);
        assert_eq!(AvppLayerBlendMode::from(r_val), c_val);
    }
    assert!(AvppLayerBlendMode::try_from(3).is_err());

    for status in [
        AvppStatus::Ok,
        AvppStatus::NullHandle,
        AvppStatus::InvalidHandle,
        AvppStatus::InvalidArgument,
        AvppStatus::IoError,
        AvppStatus::CorruptDocument,
        AvppStatus::GpuError,
        AvppStatus::Poisoned,
        AvppStatus::InternalPanic,
        AvppStatus::BufferTooSmall,
    ] {
        assert_eq!(AvppStatus::try_from(status as u32), Ok(status));
    }
    assert!(AvppStatus::try_from(999).is_err());
}

#[test]
fn abi_version_matches_constant_and_preserves_error_state() {
    assert_eq!(engine_abi_version(), AVPP_ABI_VERSION);
    assert_eq!(AVPP_ABI_VERSION, 1);

    set_last_error(AvppStatus::InvalidArgument, "sticky diagnostic");
    assert_eq!(engine_abi_version(), AVPP_ABI_VERSION);
    assert_eq!(engine_last_status(), AvppStatus::InvalidArgument as u32);
    assert_eq!(read_last_error_string(), "sticky diagnostic");
    clear_last_error();
}

#[test]
fn last_error_message_handles_null_zero_tiny_utf8_and_full_buffers() {
    clear_last_error();
    assert_eq!(engine_last_status(), AvppStatus::Ok as u32);

    // SAFETY: Valid buffer pointers and lengths for every sub-case below.
    unsafe {
        // No error recorded -> returns 0 and safely NUL-terminates caller buffer.
        assert_eq!(engine_last_error_message(core::ptr::null_mut(), 0), 0);
        let mut clean_buf = [b'X' as c_char; 8];
        assert_eq!(
            engine_last_error_message(clean_buf.as_mut_ptr(), clean_buf.len()),
            0
        );
        assert_eq!(clean_buf[0], 0);

        // Multi-byte Spanish UTF-8 + emoji + interior NUL (must be sanitized to space).
        let raw_msg = "Añil — fallo\0crítico 🎨";
        let expected_msg = "Añil — fallo crítico 🎨";
        set_last_error(AvppStatus::CorruptDocument, raw_msg);
        assert_eq!(engine_last_status(), AvppStatus::CorruptDocument as u32);

        let expected_needed = expected_msg.len() + 1;

        // Query length with null buffer and with zero-length buffer.
        assert_eq!(
            engine_last_error_message(core::ptr::null_mut(), 0),
            expected_needed
        );
        assert_eq!(
            engine_last_error_message(core::ptr::null_mut(), 64),
            expected_needed
        );
        let mut untouched = [b'Z' as c_char; 4];
        assert_eq!(
            engine_last_error_message(untouched.as_mut_ptr(), 0),
            expected_needed
        );
        assert_eq!(untouched, [b'Z' as c_char; 4]);

        // Tiny buffer (len == 1): only NUL fits, still valid empty C string.
        let mut tiny1 = [b'?' as c_char; 1];
        assert_eq!(
            engine_last_error_message(tiny1.as_mut_ptr(), 1),
            expected_needed
        );
        assert_eq!(tiny1[0], 0);

        // Every truncation boundary from 2..expected_needed must produce valid UTF-8 + NUL.
        for cap in 2..expected_needed {
            let mut buf = vec![0x7Fi8 as c_char; cap];
            let needed = engine_last_error_message(buf.as_mut_ptr(), cap);
            assert_eq!(needed, expected_needed);
            let nul_pos = buf
                .iter()
                .position(|&b| b == 0)
                .expect("truncated buffer must be NUL-terminated");
            assert!(nul_pos < cap);
            let parsed = CStr::from_ptr(buf.as_ptr())
                .to_str()
                .expect("truncated UTF-8 must not split multibyte character");
            assert!(
                expected_msg.starts_with(parsed),
                "truncated `{parsed}` must be a prefix of `{expected_msg}`"
            );
        }

        // Exact buffer (`expected_needed`) and oversized buffer yield complete string.
        for cap in [expected_needed, expected_needed + 32] {
            let mut buf = vec![0x55i8 as c_char; cap];
            assert_eq!(
                engine_last_error_message(buf.as_mut_ptr(), cap),
                expected_needed
            );
            let parsed = CStr::from_ptr(buf.as_ptr())
                .to_str()
                .expect("full message must be valid UTF-8");
            assert_eq!(parsed, expected_msg);
        }

        // Subsequent successful FFI call resets status to Ok and message length to 0.
        assert_eq!(engine_mixing_tray_size(), 672);
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
        assert_eq!(engine_last_error_message(core::ptr::null_mut(), 0), 0);
    }
}

#[test]
fn utf8_fixed_truncation_preserves_multibyte_boundaries() {
    let long_spanish =
        "Veladura húmeda de Carmín de Alizarina y Azul Ultramar profundo sobre algodón";
    let buf: [u8; 16] = write_utf8_fixed(long_spanish);
    assert_eq!(buf[15], 0);
    let cstr = CStr::from_bytes_until_nul(&buf).expect("must be nul-terminated");
    let parsed = cstr.to_str().expect("must remain valid UTF-8");
    assert!(!parsed.is_empty());
    assert!(long_spanish.starts_with(parsed));

    let exact_empty: [u8; 8] = write_utf8_fixed("");
    assert_eq!(exact_empty, [0u8; 8]);
}

#[test]
fn pigment_metadata_covers_all_14_pigments_and_rejects_out_of_bounds() {
    for idx in 0..14u32 {
        let meta = engine_get_pigment_meta(idx);
        assert!(meta.valid, "pigment {idx} must be valid");
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
        assert_eq!(meta.id, idx);
        let name = CStr::from_bytes_until_nul(&meta.name)
            .unwrap()
            .to_str()
            .unwrap();
        let code = CStr::from_bytes_until_nul(&meta.code)
            .unwrap()
            .to_str()
            .unwrap();
        assert!(!name.is_empty());
        assert!(!code.is_empty());
        assert!((0.0..=1.0).contains(&meta.preview_r));
        assert!((0.0..=1.0).contains(&meta.preview_g));
        assert!((0.0..=1.0).contains(&meta.preview_b));
        assert!((0.0..=1.0).contains(&meta.granulation));
        assert!((0.0..=1.0).contains(&meta.staining));
        assert!((0.0..=1.0).contains(&meta.transparency));
    }

    let pb29 = engine_get_pigment_meta(0);
    assert_eq!(
        CStr::from_bytes_until_nul(&pb29.code)
            .unwrap()
            .to_str()
            .unwrap(),
        "PB29"
    );
    assert!(pb29.preview_b > pb29.preview_r);

    let oob = engine_get_pigment_meta(14);
    assert!(!oob.valid);
    assert_last_error(AvppStatus::InvalidArgument);

    let oob2 = engine_get_pigment_meta(999);
    assert!(!oob2.valid);
    assert_last_error(AvppStatus::InvalidArgument);
}

#[test]
fn p3_transfer_encode_decode_roundtrip() {
    let linear = ColorP3 {
        r: 0.12,
        g: 0.45,
        b: 0.82,
    };
    let encoded = linear_p3_encode_transfer(linear);
    let decoded = decode_p3_transfer_to_linear(encoded[0], encoded[1], encoded[2]);
    assert!((decoded.r - linear.r).abs() < 1e-4);
    assert!((decoded.g - linear.g).abs() < 1e-4);
    assert!((decoded.b - linear.b).abs() < 1e-4);
}

#[test]
fn sample_and_viewport_conversion_sanitizes_non_finite_and_rejects_bad_enums() {
    let bad_xy = StrokeSampleC {
        x: f32::NAN,
        y: 100.0,
        pressure: 0.5,
        altitude: 1.0,
        azimuth: 0.0,
        barrel_rotation: 0.0,
        time_sec: 1.0,
        phase: AvppStrokePhase::Move as u8,
        pointer_kind: AvppPointerKind::Pen as u8,
        buttons_mask: 1,
        _reserved: 0,
    };
    assert!(stroke_sample_from_c(&bad_xy).is_none());

    let bad_phase = StrokeSampleC {
        x: 100.0,
        phase: 99,
        ..bad_xy
    };
    assert!(stroke_sample_from_c(&bad_phase).is_none());

    let bad_pointer = StrokeSampleC {
        x: 100.0,
        pointer_kind: 250,
        ..bad_xy
    };
    assert!(stroke_sample_from_c(&bad_pointer).is_none());

    let dirty_fields = StrokeSampleC {
        x: 512.0,
        y: 256.0,
        pressure: 4.5,
        altitude: f32::INFINITY,
        azimuth: f32::NEG_INFINITY,
        barrel_rotation: f32::NAN,
        time_sec: f64::NAN,
        phase: AvppStrokePhase::Down as u8,
        pointer_kind: AvppPointerKind::Eraser as u8,
        buttons_mask: 2,
        _reserved: 0,
    };
    let converted = stroke_sample_from_c(&dirty_fields).expect("finite x/y must convert");
    assert_eq!(converted.x, 512.0);
    assert_eq!(converted.y, 256.0);
    assert_eq!(converted.pressure, 1.0);
    assert!((converted.altitude - core::f32::consts::FRAC_PI_2).abs() < 1e-6);
    assert_eq!(converted.azimuth, 0.0);
    assert_eq!(converted.barrel_rotation, 0.0);
    assert_eq!(converted.time_sec, 0.0);
    assert_eq!(converted.phase, StrokePhase::Down);
    assert_eq!(converted.pointer_kind, PointerKind::Eraser);

    let dirty_vp = ViewportTransform::from(ViewportStateC {
        pan_x: f32::NAN,
        pan_y: f32::INFINITY,
        zoom: f32::NAN,
        rotation_rad: f32::NEG_INFINITY,
        flip_x: 1,
        _pad: [0; 3],
    });
    assert_eq!(dirty_vp.pan_x, 0.0);
    assert_eq!(dirty_vp.pan_y, 0.0);
    assert_eq!(dirty_vp.zoom, 1.0);
    assert_eq!(dirty_vp.rotation_rad, 0.0);
    assert!(dirty_vp.flip_x);
}

#[test]
fn ffi_guard_catches_panics_and_records_internal_panic_status() {
    let str_panic: i32 = ffi_guard("test_str_panic", -1, || panic!("simulated str panic"));
    assert_eq!(str_panic, -1);
    assert_last_error(AvppStatus::InternalPanic);
    assert!(read_last_error_string().contains("simulated str panic"));

    let string_panic: bool = ffi_guard("test_string_panic", false, || {
        panic!("simulated {}", "owned panic")
    });
    assert!(!string_panic);
    assert_last_error(AvppStatus::InternalPanic);
    assert!(read_last_error_string().contains("simulated owned panic"));

    let ok_value: u32 = ffi_guard("test_ok", 0, || 42);
    assert_eq!(ok_value, 42);
    assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
}

#[test]
fn null_pointer_safety_across_all_ffi_entry_points() {
    // SAFETY: Testing documented null-handle behavior across every FFI entry point.
    unsafe {
        let created = engine_create_metal(
            core::ptr::null_mut(),
            1280,
            800,
            2.0,
            AvppCanvasPreset::Canvas2K as u32,
        );
        assert!(created.is_null());
        assert_last_error(AvppStatus::NullHandle);

        let null_eng: *mut AvppEngine = core::ptr::null_mut();
        assert!(!engine_is_poisoned(null_eng));
        assert!(!engine_is_device_lost(null_eng));
        assert_eq!(engine_last_gpu_error(null_eng, core::ptr::null_mut(), 0), 0);
        // Diagnostic queries must not clobber last status.
        assert_eq!(engine_last_status(), AvppStatus::NullHandle as u32);

        engine_resize_surface(null_eng, 1920, 1080, 2.0);
        assert_last_error(AvppStatus::NullHandle);

        engine_set_canvas_preset(null_eng, AvppCanvasPreset::Canvas4K as u32);
        assert_last_error(AvppStatus::NullHandle);

        engine_set_viewport(
            null_eng,
            ViewportStateC {
                pan_x: 10.0,
                pan_y: -20.0,
                zoom: 1.5,
                rotation_rad: 0.25,
                flip_x: 0,
                _pad: [0; 3],
            },
        );
        assert_last_error(AvppStatus::NullHandle);

        engine_set_tool(null_eng, AvppToolKind::WaterBrush as u32);
        assert_last_error(AvppStatus::NullHandle);

        engine_set_pigment(null_eng, AvppPigmentId::IndianYellow as u32);
        assert_last_error(AvppStatus::NullHandle);

        engine_set_pigment_recipe(null_eng, AvppRecipeC::default());
        assert_last_error(AvppStatus::NullHandle);

        let _ = engine_get_pigment_recipe(null_eng);
        assert_last_error(AvppStatus::NullHandle);

        assert!(!engine_set_custom_pigment(
            null_eng,
            14,
            0.5,
            0.2,
            0.8,
            AvppCustomOpacityLevel::Transparent as u32,
            core::ptr::null()
        ));
        assert_last_error(AvppStatus::NullHandle);

        engine_rinse_brush(null_eng);
        assert_last_error(AvppStatus::NullHandle);
        engine_set_brush_size(null_eng, 64.0);
        assert_last_error(AvppStatus::NullHandle);
        engine_set_brush_water(null_eng, 0.8);
        assert_last_error(AvppStatus::NullHandle);
        engine_set_brush_load(null_eng, 0.5);
        assert_last_error(AvppStatus::NullHandle);
        engine_set_stabilization(null_eng, AvppStabilizationMode::SmoothCircular as u32);
        assert_last_error(AvppStatus::NullHandle);
        engine_set_pressure_preset(null_eng, AvppPressurePreset::Soft as u32);
        assert_last_error(AvppStatus::NullHandle);
        engine_set_pressure_spline(null_eng, 0.3, 0.4, 0.7, 0.8, 0.02);
        assert_last_error(AvppStatus::NullHandle);
        engine_set_gravity(null_eng, 0.2, 0.4);
        engine_set_symmetry(null_eng, 1, 0);
        assert_last_error(AvppStatus::NullHandle);
        engine_set_drying_paused(null_eng, true);
        assert_last_error(AvppStatus::NullHandle);
        engine_set_drying_speed(null_eng, 1.5);
        assert_last_error(AvppStatus::NullHandle);
        engine_set_studio_theme(null_eng, AvppStudioTheme::DarkNeutral as u32);
        assert_last_error(AvppStatus::NullHandle);
        engine_set_support(null_eng, AvppSupportKind::RoughCotton as u32, 0.5);
        assert_last_error(AvppStatus::NullHandle);
        assert_eq!(
            engine_get_support_kind(null_eng),
            AvppSupportKind::ColdPressCotton as u32
        );
        assert_last_error(AvppStatus::NullHandle);
        assert!((engine_get_support_warmth(null_eng) - 0.35).abs() < 1e-6);
        assert_last_error(AvppStatus::NullHandle);
        engine_set_render_mode(null_eng, AvppRenderMode::MoistureMap as u32);
        assert_last_error(AvppStatus::NullHandle);

        assert_eq!(engine_layer_count(null_eng), 0);
        assert_last_error(AvppStatus::NullHandle);
        assert_eq!(engine_active_layer_index(null_eng), 0);
        assert_last_error(AvppStatus::NullHandle);
        assert!(!engine_get_layer_info(null_eng, 0).valid);
        assert_last_error(AvppStatus::NullHandle);
        assert_eq!(engine_add_layer(null_eng, core::ptr::null()), u32::MAX);
        assert_last_error(AvppStatus::NullHandle);
        assert_eq!(engine_duplicate_layer(null_eng, 0), -1);
        assert_last_error(AvppStatus::NullHandle);
        assert!(!engine_delete_layer(null_eng, 0));
        assert_last_error(AvppStatus::NullHandle);
        assert!(!engine_select_layer(null_eng, 0));
        assert_last_error(AvppStatus::NullHandle);
        assert!(!engine_move_layer(null_eng, 0, 1));
        assert_last_error(AvppStatus::NullHandle);
        engine_set_layer_visibility(null_eng, 0, false);
        assert_last_error(AvppStatus::NullHandle);
        engine_set_layer_opacity(null_eng, 0, 0.5);
        assert_last_error(AvppStatus::NullHandle);
        engine_set_layer_locked(null_eng, 0, true);
        assert_last_error(AvppStatus::NullHandle);
        assert!(!engine_set_layer_blend_mode(
            null_eng,
            0,
            AvppLayerBlendMode::MultiplyGlaze as u32
        ));
        assert_last_error(AvppStatus::NullHandle);
        engine_rename_layer(null_eng, 0, core::ptr::null());
        assert_last_error(AvppStatus::NullHandle);
        assert!(!engine_merge_layer_down(null_eng, 1));
        assert_last_error(AvppStatus::NullHandle);

        assert_eq!(engine_mixing_tray_well_centers(core::ptr::null_mut(), 0), 5);
        let snapped_well = engine_mixing_tray_snap_point(
            132.0,
            128.0,
            core::ptr::null_mut(),
            core::ptr::null_mut(),
        );
        assert!(snapped_well < 5);
        engine_commit_mixing_tray_stroke(null_eng);
        assert_last_error(AvppStatus::NullHandle);

        engine_stroke_mixing_tray(null_eng, 0.5, 0.5, 0.4, 0.4, 0.6, true);
        assert_last_error(AvppStatus::NullHandle);
        engine_stroke_mixing_tray_mode(
            null_eng,
            128.0,
            128.0,
            120.0,
            120.0,
            0.7,
            true,
            AvppMixingTrayMode::WaterDropper as u32,
        );
        assert_last_error(AvppStatus::NullHandle);
        engine_set_viewport_safe_insets(
            null_eng,
            AvppSafeInsetsC {
                top: 56.0,
                left: 272.0,
                bottom: 16.0,
                right: 16.0,
            },
        );
        assert_last_error(AvppStatus::NullHandle);
        engine_set_brush_dynamics(
            null_eng,
            AvppBrushDynamicsC {
                opacity: 0.75,
                flow: 0.80,
                granulation_boost: 0.45,
                spacing_scale: 1.25,
                jitter: 0.30,
            },
        );
        assert_last_error(AvppStatus::NullHandle);
        let default_dyn = engine_get_brush_dynamics(null_eng);
        assert_eq!(default_dyn, AvppBrushDynamicsC::default());
        assert_last_error(AvppStatus::NullHandle);
        engine_deposit_pigment_on_tray(null_eng, 0, 256.0, 256.0, 0.70, 0.85);
        assert_last_error(AvppStatus::NullHandle);
        assert!(!engine_render_brush_preview_rgba8(
            null_eng,
            AvppToolKind::WatercolorRound as u32,
            160,
            48,
            core::ptr::null_mut(),
            0
        ));
        assert_last_error(AvppStatus::NullHandle);
        let _ = engine_sample_mixing_tray(null_eng, 0.5, 0.5);
        assert_last_error(AvppStatus::NullHandle);
        engine_clear_mixing_tray(null_eng);
        assert_last_error(AvppStatus::NullHandle);
        assert!(!engine_render_mixing_tray_rgba8(
            null_eng,
            core::ptr::null_mut(),
            0
        ));
        assert_last_error(AvppStatus::NullHandle);

        let _ = engine_sample_canvas_physical(null_eng, 100.0, 100.0);
        assert_last_error(AvppStatus::NullHandle);
        assert!(!engine_undo(null_eng));
        assert_last_error(AvppStatus::NullHandle);
        assert!(!engine_redo(null_eng));
        assert_last_error(AvppStatus::NullHandle);
        engine_new_document(
            null_eng,
            AvppCanvasPreset::CanvasA4Portrait as u32,
            AvppSupportKind::HotPressCotton as u32,
            0.2,
        );
        assert_last_error(AvppStatus::NullHandle);
        assert!(!engine_save_avpp(null_eng, core::ptr::null()));
        assert_last_error(AvppStatus::NullHandle);
        assert!(!engine_load_avpp(null_eng, core::ptr::null()));
        assert_last_error(AvppStatus::NullHandle);
        assert!(!engine_export_image(
            null_eng,
            core::ptr::null(),
            AvppExportFormat::Png8DisplayP3 as u32
        ));
        assert_last_error(AvppStatus::NullHandle);

        let tl_null_dir = CString::new("/tmp/avpp_null_handle_timelapse").unwrap();
        let mut null_tl_out = AvppTimelapseResultC {
            frame_count: 77,
            width: 77,
            height: 77,
            starts_mid_history: 1,
            _pad: [0; 3],
        };
        let mut null_tl_cb_called = false;
        unsafe extern "C" fn mark_called_cb(
            ctx: *mut core::ffi::c_void,
            _done: u32,
            _total: u32,
        ) -> bool {
            if !ctx.is_null() {
                // SAFETY: `ctx` points to a live stack `bool` for the duration of this call.
                unsafe { *ctx.cast::<bool>() = true };
            }
            true
        }
        assert!(!engine_export_timelapse_frames(
            null_eng,
            core::ptr::null(),
            256,
            None,
            core::ptr::null_mut(),
            core::ptr::null_mut(),
        ));
        assert_last_error(AvppStatus::NullHandle);
        assert!(!engine_export_timelapse_frames(
            null_eng,
            tl_null_dir.as_ptr(),
            256,
            Some(mark_called_cb),
            (&mut null_tl_cb_called as *mut bool).cast::<core::ffi::c_void>(),
            &mut null_tl_out,
        ));
        assert_last_error(AvppStatus::NullHandle);
        assert!(!null_tl_cb_called);
        assert_eq!(null_tl_out.frame_count, 77);

        let sample = StrokeSampleC {
            x: 100.0,
            y: 200.0,
            pressure: 0.5,
            altitude: 1.2,
            azimuth: 0.5,
            barrel_rotation: 0.0,
            time_sec: 1.0,
            phase: AvppStrokePhase::Down as u8,
            pointer_kind: AvppPointerKind::Pen as u8,
            buttons_mask: 1,
            _reserved: 0,
        };
        engine_push_stroke_samples(null_eng, &sample, 1);
        assert_last_error(AvppStatus::NullHandle);
        engine_push_stroke_samples(null_eng, core::ptr::null(), 0);
        assert_last_error(AvppStatus::NullHandle);
        engine_push_stroke_samples(null_eng, &sample, usize::MAX);
        assert_last_error(AvppStatus::NullHandle);

        engine_wet_entire_support(null_eng, 0.6);
        assert_last_error(AvppStatus::NullHandle);
        engine_dry_instantly(null_eng);
        assert_last_error(AvppStatus::NullHandle);
        engine_clear_canvas(null_eng);
        assert_last_error(AvppStatus::NullHandle);
        assert!(!engine_tick_and_render(null_eng, 1.0 / 60.0));
        assert_last_error(AvppStatus::NullHandle);

        let telemetry = engine_get_telemetry(null_eng);
        assert_eq!(telemetry.wet_state, LayerWetState::Dry as u32);
        assert_eq!(telemetry.active_tiles, 0);
        assert_eq!(telemetry.canvas_width, 0);
        assert_last_error(AvppStatus::NullHandle);

        engine_destroy(null_eng);
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
    }
}

#[test]
fn out_of_range_enum_values_rejected_across_all_ffi_entrypoints() {
    let inner = WatercolorEngine::new_headless(EngineConfig::default()).expect("headless engine");
    let eng = AvppEngine::new_headless_for_test(inner);

    // SAFETY: `eng` is a live headless `AvppEngine` allocated for this test and destroyed below.
    unsafe {
        // Set known baseline support and blend mode to confirm invalid calls do not mutate state.
        engine_set_support(eng, AvppSupportKind::HotPressCotton as u32, 0.42);
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
        assert_eq!(
            engine_get_support_kind(eng),
            AvppSupportKind::HotPressCotton as u32
        );
        let initial_telemetry = engine_get_telemetry(eng);

        for bad in [999u32, u32::MAX] {
            // `engine_create_headless` rejects invalid `canvas_preset` without GPU init.
            assert!(engine_create_headless(bad).is_null());
            assert_last_error(AvppStatus::InvalidArgument);

            // `engine_create_metal` validates `canvas_preset` before retaining/using `metal_layer`.
            let fake_layer = core::ptr::dangling_mut::<c_void>();
            assert!(engine_create_metal(fake_layer, 1280, 800, 2.0, bad).is_null());
            assert_last_error(AvppStatus::InvalidArgument);

            engine_set_canvas_preset(eng, bad);
            assert_last_error(AvppStatus::InvalidArgument);
            let t = engine_get_telemetry(eng);
            assert_eq!(t.canvas_width, initial_telemetry.canvas_width);
            assert_eq!(t.canvas_height, initial_telemetry.canvas_height);

            engine_set_tool(eng, bad);
            assert_last_error(AvppStatus::InvalidArgument);

            engine_set_pigment(eng, bad);
            assert_last_error(AvppStatus::InvalidArgument);

            let custom_name = CString::new("Prueba").unwrap();
            assert!(!engine_set_custom_pigment(
                eng,
                14,
                0.2,
                0.4,
                0.8,
                bad,
                custom_name.as_ptr()
            ));
            assert_last_error(AvppStatus::InvalidArgument);

            engine_set_stabilization(eng, bad);
            assert_last_error(AvppStatus::InvalidArgument);

            engine_set_pressure_preset(eng, bad);
            assert_last_error(AvppStatus::InvalidArgument);

            engine_set_studio_theme(eng, bad);
            assert_last_error(AvppStatus::InvalidArgument);

            engine_set_support(eng, bad, 0.9);
            assert_last_error(AvppStatus::InvalidArgument);
            assert_eq!(
                engine_get_support_kind(eng),
                AvppSupportKind::HotPressCotton as u32
            );

            engine_set_render_mode(eng, bad);
            assert_last_error(AvppStatus::InvalidArgument);

            engine_stroke_mixing_tray_mode(eng, 200.0, 200.0, 190.0, 190.0, 0.6, true, bad);
            assert_last_error(AvppStatus::InvalidArgument);

            assert_eq!(engine_mixing_tray_brush_radius_norm(0.7, bad), 0.0);
            assert_last_error(AvppStatus::InvalidArgument);

            assert!(!engine_set_layer_blend_mode(eng, 0, bad));
            assert_last_error(AvppStatus::InvalidArgument);
            assert_eq!(
                engine_get_layer_info(eng, 0).blend_mode,
                AvppLayerBlendMode::Normal as u8
            );

            let mut preview_buf = vec![0u8; 64 * 24 * 4];
            assert!(!engine_render_brush_preview_rgba8(
                eng,
                bad,
                64,
                24,
                preview_buf.as_mut_ptr(),
                preview_buf.len()
            ));
            assert_last_error(AvppStatus::InvalidArgument);

            // `engine_new_document` rejects both invalid preset and invalid support.
            engine_new_document(eng, bad, AvppSupportKind::ColdPressCotton as u32, 0.35);
            assert_last_error(AvppStatus::InvalidArgument);
            engine_new_document(eng, AvppCanvasPreset::Canvas2K as u32, bad, 0.35);
            assert_last_error(AvppStatus::InvalidArgument);
            assert_eq!(
                engine_get_support_kind(eng),
                AvppSupportKind::HotPressCotton as u32
            );

            let dummy_path = CString::new("/tmp/avpp_invalid_format_test.png").unwrap();
            assert!(!engine_export_image(eng, dummy_path.as_ptr(), bad));
            assert_last_error(AvppStatus::InvalidArgument);
        }

        engine_destroy(eng);
    }
}

#[test]
fn poisoned_engine_rejects_subsequent_calls_and_destroys_cleanly() {
    let inner = WatercolorEngine::new_headless(EngineConfig::default()).expect("headless engine");
    let eng = AvppEngine::new_headless_for_test(inner);

    // SAFETY: `eng` is a live headless `AvppEngine` allocated for this test and destroyed below.
    unsafe {
        assert!(!engine_is_poisoned(eng));
        let initial_layers = engine_layer_count(eng);
        assert_eq!(initial_layers, 1);

        // Simulate a panic inside an FFI entry point guarded by `with_engine_mut`.
        let panicked_res: bool = with_engine_mut("simulated_mut_panic", eng, false, |_e| {
            panic!("simulated half-mutated engine panic")
        });
        assert!(!panicked_res);
        assert_last_error(AvppStatus::InternalPanic);
        assert!(read_last_error_string().contains("simulated half-mutated engine panic"));

        // Handle is now permanently poisoned, and querying `engine_is_poisoned` preserves status.
        assert!(engine_is_poisoned(eng));
        assert_eq!(engine_last_status(), AvppStatus::InternalPanic as u32);

        // Subsequent mutating calls are cleanly rejected with `AvppStatus::Poisoned`.
        assert_eq!(engine_add_layer(eng, core::ptr::null()), u32::MAX);
        assert_last_error(AvppStatus::Poisoned);

        engine_set_tool(eng, AvppToolKind::WaterBrush as u32);
        assert_last_error(AvppStatus::Poisoned);

        engine_set_support(eng, AvppSupportKind::RoughCotton as u32, 0.5);
        assert_last_error(AvppStatus::Poisoned);

        assert!(!engine_set_layer_blend_mode(
            eng,
            0,
            AvppLayerBlendMode::MultiplyGlaze as u32
        ));
        assert_last_error(AvppStatus::Poisoned);

        assert!(!engine_tick_and_render(eng, 1.0 / 60.0));
        assert_last_error(AvppStatus::Poisoned);

        let path = CString::new("/tmp/avpp_poisoned_save.avpp").unwrap();
        assert!(!engine_save_avpp(eng, path.as_ptr()));
        assert_last_error(AvppStatus::Poisoned);

        let tl_dir = CString::new("/tmp/avpp_poisoned_timelapse").unwrap();
        let mut poisoned_tl_out = AvppTimelapseResultC {
            frame_count: 55,
            width: 55,
            height: 55,
            starts_mid_history: 1,
            _pad: [0; 3],
        };
        assert!(!engine_export_timelapse_frames(
            eng,
            tl_dir.as_ptr(),
            128,
            None,
            core::ptr::null_mut(),
            &mut poisoned_tl_out,
        ));
        assert_last_error(AvppStatus::Poisoned);
        assert_eq!(poisoned_tl_out.frame_count, 55);

        assert!(!engine_undo(eng));
        assert_last_error(AvppStatus::Poisoned);

        // Read-only queries also reject poisoned handles cleanly instead of reading broken state.
        assert_eq!(engine_layer_count(eng), 0);
        assert_last_error(AvppStatus::Poisoned);

        let tel = engine_get_telemetry(eng);
        assert_eq!(tel.canvas_width, 0);
        assert_last_error(AvppStatus::Poisoned);

        // `engine_is_poisoned` still reports true and `engine_destroy` still frees cleanly!
        assert!(engine_is_poisoned(eng));
        engine_destroy(eng);
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
    }
}

#[test]
fn handle_canary_rejects_corrupt_and_misaligned_pointers() {
    let mut fake = core::mem::MaybeUninit::<AvppEngine>::zeroed();
    // Write a non-zero corrupt canary at offset 0 (where `AvppEngine::canary` lives under `#[repr(C)]`).
    let fake_ptr = fake.as_mut_ptr();
    // SAFETY: `fake` has exact size and alignment of `AvppEngine` and `canary` is at offset 0.
    unsafe {
        fake_ptr.cast::<u64>().write(0xBAD0_C0DE_0000_0000);
    }

    // SAFETY: `fake_ptr` has exact size/alignment of `AvppEngine` with a corrupt leading canary;
    // every FFI guard reads only the leading `u64` canary and rejects the handle without touching
    // any other fields or freeing memory.
    unsafe {
        let tl_dir = CString::new("/tmp/avpp_canary_timelapse").unwrap();
        let mut canary_tl_out = AvppTimelapseResultC {
            frame_count: 33,
            width: 33,
            height: 33,
            starts_mid_history: 1,
            _pad: [0; 3],
        };

        assert!(!engine_is_poisoned(fake_ptr));

        assert_eq!(engine_layer_count(fake_ptr), 0);
        assert_last_error(AvppStatus::InvalidHandle);

        assert!(!engine_undo(fake_ptr));
        assert_last_error(AvppStatus::InvalidHandle);

        assert!(!engine_export_timelapse_frames(
            fake_ptr,
            tl_dir.as_ptr(),
            128,
            None,
            core::ptr::null_mut(),
            &mut canary_tl_out,
        ));
        assert_last_error(AvppStatus::InvalidHandle);
        assert_eq!(canary_tl_out.frame_count, 33);

        engine_destroy(fake_ptr);
        assert_last_error(AvppStatus::InvalidHandle);

        // Zeroed canary (simulating post-destroy cleared canary) is also rejected cleanly.
        fake_ptr.cast::<u64>().write(0);
        assert_eq!(engine_layer_count(fake_ptr), 0);
        assert_last_error(AvppStatus::InvalidHandle);
        assert!(!engine_export_timelapse_frames(
            fake_ptr,
            tl_dir.as_ptr(),
            128,
            None,
            core::ptr::null_mut(),
            &mut canary_tl_out,
        ));
        assert_last_error(AvppStatus::InvalidHandle);
        engine_destroy(fake_ptr);
        assert_last_error(AvppStatus::InvalidHandle);

        // Misaligned non-null pointer must be rejected before any dereference.
        let misaligned = core::ptr::without_provenance_mut::<AvppEngine>(1);
        assert!(!engine_is_poisoned(misaligned));
        assert!(!engine_tick_and_render(misaligned, 1.0 / 60.0));
        assert_last_error(AvppStatus::InvalidHandle);
        assert!(!engine_export_timelapse_frames(
            misaligned,
            tl_dir.as_ptr(),
            128,
            None,
            core::ptr::null_mut(),
            &mut canary_tl_out,
        ));
        assert_last_error(AvppStatus::InvalidHandle);
        engine_destroy(misaligned);
        assert_last_error(AvppStatus::InvalidHandle);
    }
}

#[test]
fn document_io_errors_record_io_and_corrupt_document_status() {
    let inner = WatercolorEngine::new_headless(EngineConfig::default()).expect("headless engine");
    let eng = AvppEngine::new_headless_for_test(inner);

    // SAFETY: `eng` is a live headless `AvppEngine` allocated for this test and destroyed below.
    unsafe {
        let missing = CString::new("/nonexistent/avpp_dir/does_not_exist.avpp").unwrap();
        assert!(!engine_load_avpp(eng, missing.as_ptr()));
        assert_last_error(AvppStatus::IoError);

        // Write a truncated corrupt file into a unique temp path and verify CorruptDocument status.
        let tmp_path =
            std::env::temp_dir().join(format!("avpp_ffi_corrupt_test_{}.avpp", std::process::id()));
        std::fs::write(&tmp_path, b"NOT_A_VALID_ZIP_OR_AVPP").expect("write temp corrupt file");
        let tmp_c = CString::new(tmp_path.to_str().expect("utf8 tmp path")).unwrap();
        assert!(!engine_load_avpp(eng, tmp_c.as_ptr()));
        assert_last_error(AvppStatus::CorruptDocument);
        let _ = std::fs::remove_file(&tmp_path);

        engine_destroy(eng);
    }
}

#[cfg(target_os = "macos")]
#[test]
fn macos_retained_metal_layer_balances_objc_retain_release() {
    use crate::guard::RetainedMetalLayer;

    #[link(name = "CoreFoundation", kind = "framework")]
    extern "C" {
        fn CFDataCreateMutable(allocator: *const c_void, capacity: isize) -> *mut c_void;
        fn CFGetRetainCount(cf: *const c_void) -> isize;
        fn CFRelease(cf: *const c_void);
    }

    // SAFETY: `CFMutableData` is toll-free bridged to Objective-C `NSMutableData` (`NSObject`),
    // so `objc_retain` and `objc_release` operate identically to `CAMetalLayer`.
    unsafe {
        let obj = CFDataCreateMutable(core::ptr::null(), 0);
        assert!(!obj.is_null());
        assert_eq!(CFGetRetainCount(obj), 1);

        {
            let retained = RetainedMetalLayer::retain(obj).expect("retain must succeed");
            assert_eq!(retained.as_ptr(), obj);
            assert_eq!(CFGetRetainCount(obj), 2);
        }

        // Dropping `RetainedMetalLayer` must release the +1 retain cleanly.
        assert_eq!(CFGetRetainCount(obj), 1);
        CFRelease(obj);
    }
}

#[test]
fn headless_engine_ffi_commands_and_v1_endpoints() {
    let inner = WatercolorEngine::new_headless(EngineConfig::default()).expect("headless engine");
    let eng = AvppEngine::new_headless_for_test(inner);

    // SAFETY: `eng` is a live headless `AvppEngine` allocated for this test and destroyed below.
    unsafe {
        engine_resize_surface(eng, 1600, 1000, 2.0);
        engine_set_tool(eng, AvppToolKind::WatercolorMop as u32);
        engine_set_pigment(eng, AvppPigmentId::PhthaloBlue as u32);
        engine_set_brush_size(eng, 72.0);
        engine_set_brush_water(eng, 0.75);
        engine_set_brush_load(eng, 0.85);
        engine_set_stabilization(eng, AvppStabilizationMode::DirectOneEuro as u32);
        engine_set_pressure_preset(eng, AvppPressurePreset::Firm as u32);
        engine_set_pressure_spline(eng, 0.25, 0.40, 0.70, 0.82, 0.03);
        engine_set_gravity(eng, 0.1, 0.35);
        engine_set_drying_paused(eng, false);
        engine_set_drying_speed(eng, 1.4);
        engine_set_studio_theme(eng, AvppStudioTheme::DarkNeutral as u32);
        engine_set_support(eng, AvppSupportKind::WarmCreamCotton as u32, 0.78);
        engine_set_render_mode(eng, AvppRenderMode::StudioPaper as u32);
        engine_set_viewport(
            eng,
            ViewportStateC {
                pan_x: 12.0,
                pan_y: -8.0,
                zoom: 1.25,
                rotation_rad: 0.1,
                flip_x: 1,
                _pad: [0; 3],
            },
        );

        // Recipe roundtrip & rinse
        let mut recipe = AvppRecipeC {
            slots: [0.0; MAX_PIGMENT_SLOTS],
            water: 0.62,
            load: 0.81,
        };
        recipe.slots[0] = 0.6;
        recipe.slots[1] = 0.4;
        engine_set_pigment_recipe(eng, recipe);
        let got_recipe = engine_get_pigment_recipe(eng);
        assert!((got_recipe.slots[0] - 0.6).abs() < 1e-5);
        assert!((got_recipe.slots[1] - 0.4).abs() < 1e-5);
        assert!((got_recipe.water - 0.62).abs() < 1e-5);
        assert!((got_recipe.load - 0.81).abs() < 1e-5);

        // Custom pigment validation & assignment
        let custom_name = CString::new("Añil Cálido").unwrap();
        assert!(!engine_set_custom_pigment(
            eng,
            3,
            0.2,
            0.3,
            0.7,
            AvppCustomOpacityLevel::Transparent as u32,
            custom_name.as_ptr()
        ));
        assert_last_error(AvppStatus::InvalidArgument);
        assert!(engine_set_custom_pigment(
            eng,
            14,
            0.2,
            0.3,
            0.7,
            AvppCustomOpacityLevel::SemiOpaque as u32,
            custom_name.as_ptr()
        ));
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);

        engine_rinse_brush(eng);
        let rinsed = engine_get_pigment_recipe(eng);
        assert_eq!(rinsed.load, 0.0);

        // Layer queries & mutations
        assert!(engine_layer_count(eng) >= 1);
        let layer0 = engine_get_layer_info(eng, 0);
        assert!(layer0.valid);
        assert!(layer0.id >= 1);
        let oob_layer = engine_get_layer_info(eng, 999);
        assert!(!oob_layer.valid);
        assert_last_error(AvppStatus::InvalidArgument);
        let layer_name = CString::new("Veladura cielo").unwrap();
        let _ = engine_add_layer(eng, layer_name.as_ptr());
        let _ = engine_duplicate_layer(eng, 0);
        let _ = engine_select_layer(eng, 0);
        let _ = engine_move_layer(eng, 0, 0);
        engine_set_layer_visibility(eng, 0, true);
        engine_set_layer_opacity(eng, 0, 0.9);
        engine_set_layer_locked(eng, 0, false);
        engine_rename_layer(eng, 0, layer_name.as_ptr());
        let _ = engine_merge_layer_down(eng, 1);
        let _ = engine_delete_layer(eng, 99);

        // Mixing tray (legacy + all 4 interactive modes), Retina 672px size, radius & direct deposit
        assert_eq!(engine_mixing_tray_size(), 672);
        let r_low = engine_mixing_tray_brush_radius_norm(0.15, AvppMixingTrayMode::MixBrush as u32);
        let r_high =
            engine_mixing_tray_brush_radius_norm(0.95, AvppMixingTrayMode::MixBrush as u32);
        assert!(r_low > 0.0 && r_high > r_low && r_high < 0.25);
        let r_sample =
            engine_mixing_tray_brush_radius_norm(0.80, AvppMixingTrayMode::SampleOnly as u32);
        let r_wipe =
            engine_mixing_tray_brush_radius_norm(0.80, AvppMixingTrayMode::CleanWipe as u32);
        assert!(r_sample > 0.0 && r_wipe > r_sample);
        let r_nan =
            engine_mixing_tray_brush_radius_norm(f32::NAN, AvppMixingTrayMode::WaterDropper as u32);
        assert!(r_nan.is_finite() && r_nan > 0.0);

        // Safe viewport insets & brush dynamics roundtrip + clamping
        engine_set_viewport_safe_insets(
            eng,
            AvppSafeInsetsC {
                top: 56.0,
                left: 272.0,
                bottom: 16.0,
                right: 16.0,
            },
        );
        engine_set_viewport_safe_insets(
            eng,
            AvppSafeInsetsC {
                top: f32::NAN,
                left: -12.0,
                bottom: 9999.0,
                right: 16.0,
            },
        );

        engine_set_brush_dynamics(
            eng,
            AvppBrushDynamicsC {
                opacity: 0.72,
                flow: 0.64,
                granulation_boost: 0.55,
                spacing_scale: 1.45,
                jitter: 0.35,
            },
        );
        let got_dyn = engine_get_brush_dynamics(eng);
        assert!((got_dyn.opacity - 0.72).abs() < 1e-5);
        assert!((got_dyn.flow - 0.64).abs() < 1e-5);
        assert!((got_dyn.granulation_boost - 0.55).abs() < 1e-5);
        assert!((got_dyn.spacing_scale - 1.45).abs() < 1e-5);
        assert!((got_dyn.jitter - 0.35).abs() < 1e-5);

        // Out-of-bounds / NaN dynamics sanitize cleanly
        engine_set_brush_dynamics(
            eng,
            AvppBrushDynamicsC {
                opacity: -5.0,
                flow: 9.0,
                granulation_boost: f32::NAN,
                spacing_scale: 99.0,
                jitter: f32::INFINITY,
            },
        );
        let clamped_dyn = engine_get_brush_dynamics(eng);
        assert!((clamped_dyn.opacity - 0.05).abs() < 1e-5);
        assert!((clamped_dyn.flow - 1.0).abs() < 1e-5);
        assert!((clamped_dyn.granulation_boost - 0.0).abs() < 1e-5);
        assert!((clamped_dyn.spacing_scale - 2.5).abs() < 1e-5);
        assert!((clamped_dyn.jitter - 0.0).abs() < 1e-5);
        engine_set_brush_dynamics(eng, AvppBrushDynamicsC::default());

        // Direct pan-to-well deposit populates slot & updates porcelain tray
        engine_deposit_pigment_on_tray(eng, 5, 160.0, 180.0, 0.68, 0.84);
        let deposited = engine_get_pigment_recipe(eng);
        assert!(
            deposited.slots[5] > 0.1,
            "deposited pigment slot must be active"
        );

        engine_stroke_mixing_tray(eng, 220.0, 256.0, 180.0, 256.0, 0.7, true);
        for mode in [
            AvppMixingTrayMode::MixBrush,
            AvppMixingTrayMode::WaterDropper,
            AvppMixingTrayMode::CleanWipe,
            AvppMixingTrayMode::SampleOnly,
        ] {
            engine_stroke_mixing_tray_mode(
                eng,
                240.0,
                260.0,
                220.0,
                256.0,
                0.65,
                true,
                mode as u32,
            );
        }
        let _ = engine_sample_mixing_tray(eng, 220.0, 256.0);
        let mut tray_buf = vec![0u8; MIXING_TRAY_RGBA8_BYTES];
        assert!(!engine_render_mixing_tray_rgba8(
            eng,
            tray_buf.as_mut_ptr(),
            1024
        ));
        assert_last_error(AvppStatus::BufferTooSmall);
        assert!(engine_render_mixing_tray_rgba8(
            eng,
            tray_buf.as_mut_ptr(),
            tray_buf.len()
        ));
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
        engine_clear_mixing_tray(eng);

        // Live brush preview RGBA8 across all 20 instruments + buffer bounds guards
        let preview_w = 160u32;
        let preview_h = 48u32;
        let preview_bytes = (preview_w as usize) * (preview_h as usize) * 4;
        let mut preview_buf = vec![0u8; preview_bytes];
        assert!(!engine_render_brush_preview_rgba8(
            eng,
            AvppToolKind::WatercolorRound as u32,
            preview_w,
            preview_h,
            core::ptr::null_mut(),
            preview_bytes
        ));
        assert_last_error(AvppStatus::InvalidArgument);
        assert!(!engine_render_brush_preview_rgba8(
            eng,
            AvppToolKind::WatercolorRound as u32,
            preview_w,
            preview_h,
            preview_buf.as_mut_ptr(),
            preview_bytes - 1
        ));
        assert_last_error(AvppStatus::BufferTooSmall);
        for tool in ToolKind::ALL {
            let c_tool = AvppToolKind::from(tool) as u32;
            preview_buf.fill(0);
            assert!(
                engine_render_brush_preview_rgba8(
                    eng,
                    c_tool,
                    preview_w,
                    preview_h,
                    preview_buf.as_mut_ptr(),
                    preview_buf.len()
                ),
                "brush preview must succeed for {tool:?}"
            );
            assert!(
                preview_buf.as_chunks::<4>().0.iter().all(|px| px[3] == 255),
                "brush preview alpha must be opaque for {tool:?}"
            );
        }

        // Physical sampling, undo/redo, documents/export null/empty paths
        let sampled = engine_sample_canvas_physical(eng, 512.0, 512.0);
        assert!((0.0..=1.0).contains(&sampled.preview_r));
        let _ = engine_undo(eng);
        let _ = engine_redo(eng);
        let empty_c = CString::new("").unwrap();
        assert!(!engine_save_avpp(eng, empty_c.as_ptr()));
        assert_last_error(AvppStatus::InvalidArgument);
        assert!(!engine_load_avpp(eng, empty_c.as_ptr()));
        assert_last_error(AvppStatus::InvalidArgument);
        assert!(!engine_export_image(
            eng,
            empty_c.as_ptr(),
            AvppExportFormat::Png16DisplayP3 as u32
        ));
        assert_last_error(AvppStatus::InvalidArgument);

        // Push a batch containing valid samples plus one NaN sample to verify filtering
        let batch = [
            StrokeSampleC {
                x: 400.0,
                y: 400.0,
                pressure: 0.55,
                altitude: 1.2,
                azimuth: 0.3,
                barrel_rotation: 0.0,
                time_sec: 1.000,
                phase: AvppStrokePhase::Down as u8,
                pointer_kind: AvppPointerKind::Pen as u8,
                buttons_mask: 1,
                _reserved: 0,
            },
            StrokeSampleC {
                x: f32::NAN,
                y: 420.0,
                pressure: 0.60,
                altitude: 1.2,
                azimuth: 0.3,
                barrel_rotation: 0.0,
                time_sec: 1.005,
                phase: AvppStrokePhase::Move as u8,
                pointer_kind: AvppPointerKind::Pen as u8,
                buttons_mask: 1,
                _reserved: 0,
            },
            StrokeSampleC {
                x: 460.0,
                y: 440.0,
                pressure: 0.65,
                altitude: 1.1,
                azimuth: 0.35,
                barrel_rotation: 0.0,
                time_sec: 1.010,
                phase: AvppStrokePhase::Up as u8,
                pointer_kind: AvppPointerKind::Pen as u8,
                buttons_mask: 0,
                _reserved: 0,
            },
        ];
        engine_push_stroke_samples(eng, batch.as_ptr(), batch.len());
        engine_push_stroke_samples(eng, core::ptr::null(), 3);
        assert_last_error(AvppStatus::InvalidArgument);
        engine_push_stroke_samples(eng, batch.as_ptr(), 0);
        engine_push_stroke_samples(eng, batch.as_ptr(), usize::MAX);
        assert_last_error(AvppStatus::InvalidArgument);

        engine_wet_entire_support(eng, 0.5);
        engine_dry_instantly(eng);
        let t_dry = engine_get_telemetry(eng);
        assert_eq!(t_dry.canvas_width, 2048);
        assert_eq!(t_dry.canvas_height, 2048);
        assert_eq!(t_dry.wet_state, LayerWetState::Dry as u32);
        assert!(t_dry.layer_count >= 1);

        engine_new_document(
            eng,
            AvppCanvasPreset::CanvasA4Portrait as u32,
            AvppSupportKind::ColdPressCotton as u32,
            0.35,
        );
        let t_a4 = engine_get_telemetry(eng);
        assert_eq!(t_a4.canvas_width, 2048);
        assert_eq!(t_a4.canvas_height, 2880);

        engine_set_canvas_preset(eng, AvppCanvasPreset::Canvas4K as u32);
        let t_4k = engine_get_telemetry(eng);
        assert_eq!(t_4k.canvas_width, 4096);
        assert_eq!(t_4k.canvas_height, 4096);

        engine_clear_canvas(eng);
        let _ = engine_tick_and_render(eng, 1.0 / 60.0);
        engine_destroy(eng);
    }
}

#[test]
fn mixing_tray_well_centers_and_snap_point_ffi() {
    // SAFETY: Valid pointers and buffer sizes for every call.
    unsafe {
        assert_eq!(engine_mixing_tray_well_centers(core::ptr::null_mut(), 0), 5);

        let mut partial = [0.0f32; 4];
        assert_eq!(engine_mixing_tray_well_centers(partial.as_mut_ptr(), 2), 2);
        assert!((partial[0] - 72.96).abs() < 1e-2);
        assert!((partial[1] - 128.0).abs() < 1e-2);
        assert!((partial[2] - 190.72).abs() < 1e-2);
        assert!((partial[3] - 128.0).abs() < 1e-2);

        let mut coords = [0.0f32; 16];
        let written = engine_mixing_tray_well_centers(coords.as_mut_ptr(), 8);
        assert_eq!(written, 5);
        let expected = [
            (72.96f32, 128.0f32),
            (190.72, 128.0),
            (321.28, 128.0),
            (439.04, 128.0),
            (256.0, 373.76),
        ];
        for (i, (ex, ey)) in expected.iter().enumerate() {
            let cx = coords[i * 2];
            let cy = coords[i * 2 + 1];
            assert!(
                (cx - ex).abs() < 1e-2 && (cy - ey).abs() < 1e-2,
                "well {i} center ({cx}, {cy}) != expected ({ex}, {ey})"
            );
            let mut sx = 0.0f32;
            let mut sy = 0.0f32;
            let well_id = engine_mixing_tray_snap_point(cx, cy, &mut sx, &mut sy);
            assert_eq!(well_id, i as u32);
            assert!((sx - cx).abs() < 1e-2 && (sy - cy).abs() < 1e-2);
        }

        for (dx, dy) in [
            (132.0f32, 128.0f32),
            (256.0, 128.0),
            (380.0, 128.0),
            (256.0, 250.0),
            (0.0, 0.0),
            (512.0, 512.0),
            (f32::NAN, f32::INFINITY),
        ] {
            let mut sx = -1.0f32;
            let mut sy = -1.0f32;
            let well_id = engine_mixing_tray_snap_point(dx, dy, &mut sx, &mut sy);
            assert!(
                well_id < 5,
                "({dx}, {dy}) snapped to invalid well {well_id}"
            );
            assert!(sx.is_finite() && (0.0..=512.0).contains(&sx));
            assert!(sy.is_finite() && (0.0..=512.0).contains(&sy));
        }
    }
}

#[test]
fn layer_blend_mode_and_commit_mixing_tray_stroke_ffi() {
    let inner = WatercolorEngine::new_headless(EngineConfig::default()).expect("headless engine");
    let eng = AvppEngine::new_headless_for_test(inner);

    // SAFETY: `eng` is a live headless `AvppEngine` allocated for this test and destroyed below.
    unsafe {
        let info0 = engine_get_layer_info(eng, 0);
        assert!(info0.valid);
        assert_eq!(info0.blend_mode, AvppLayerBlendMode::Normal as u8);

        assert!(engine_set_layer_blend_mode(
            eng,
            0,
            AvppLayerBlendMode::MultiplyGlaze as u32
        ));
        assert_eq!(
            engine_get_layer_info(eng, 0).blend_mode,
            AvppLayerBlendMode::MultiplyGlaze as u8
        );

        assert!(engine_set_layer_blend_mode(
            eng,
            0,
            AvppLayerBlendMode::ScreenLight as u32
        ));
        assert_eq!(
            engine_get_layer_info(eng, 0).blend_mode,
            AvppLayerBlendMode::ScreenLight as u8
        );

        assert!(engine_set_layer_blend_mode(
            eng,
            0,
            AvppLayerBlendMode::Normal as u32
        ));
        assert_eq!(
            engine_get_layer_info(eng, 0).blend_mode,
            AvppLayerBlendMode::Normal as u8
        );

        assert!(!engine_set_layer_blend_mode(
            eng,
            99,
            AvppLayerBlendMode::MultiplyGlaze as u32
        ));
        assert_last_error(AvppStatus::InvalidArgument);

        let mut sx = 0.0f32;
        let mut sy = 0.0f32;
        let well_id = engine_mixing_tray_snap_point(132.0, 128.0, &mut sx, &mut sy);
        assert!(well_id < 5);
        engine_deposit_pigment_on_tray(eng, 0, sx, sy, 0.72, 0.85);
        engine_stroke_mixing_tray_mode(
            eng,
            sx + 6.0,
            sy + 4.0,
            sx,
            sy,
            0.70,
            true,
            AvppMixingTrayMode::MixBrush as u32,
        );
        engine_commit_mixing_tray_stroke(eng);

        engine_destroy(eng);
    }
}

#[test]
fn device_lost_and_gpu_error_ffi_handle_healthy_null_and_corrupt_handles() {
    let inner = WatercolorEngine::new_headless(EngineConfig::default()).expect("headless engine");
    let eng = AvppEngine::new_headless_for_test(inner);

    let mut fake = core::mem::MaybeUninit::<AvppEngine>::zeroed();
    let fake_ptr = fake.as_mut_ptr();
    // SAFETY: `fake` has exact size and alignment of `AvppEngine` and `canary` sits at offset 0.
    unsafe {
        fake_ptr.cast::<u64>().write(0xDEAD_BEEF_CAFE_BABE);
    }

    // SAFETY: Testing documented diagnostic behavior on a live headless handle, null handle,
    // corrupt-canary handle, and misaligned pointer; `eng` is destroyed before returning.
    unsafe {
        // Seed a sticky thread-local FFI error to verify non-clobbering semantics.
        set_last_error(AvppStatus::InvalidArgument, "sticky_device_lost_check");

        // 1. Healthy headless engine reports no device loss and no GPU error.
        assert!(!engine_is_device_lost(eng));
        assert_eq!(engine_last_gpu_error(eng, core::ptr::null_mut(), 0), 0);
        let mut buf = [b'X' as c_char; 16];
        assert_eq!(engine_last_gpu_error(eng, buf.as_mut_ptr(), buf.len()), 0);
        assert_eq!(buf[0], 0);
        assert_eq!(engine_last_status(), AvppStatus::InvalidArgument as u32);
        assert_eq!(read_last_error_string(), "sticky_device_lost_check");

        // 2. Null handle returns false / 0 cleanly without clobbering last error.
        let null_eng: *const AvppEngine = core::ptr::null();
        assert!(!engine_is_device_lost(null_eng));
        buf.fill(b'Y' as c_char);
        assert_eq!(
            engine_last_gpu_error(null_eng, buf.as_mut_ptr(), buf.len()),
            0
        );
        assert_eq!(buf[0], 0);
        assert_eq!(engine_last_status(), AvppStatus::InvalidArgument as u32);

        // 3. Corrupt-canary handle (non-zero bad canary and zeroed post-destroy canary).
        assert!(!engine_is_device_lost(fake_ptr));
        buf.fill(b'Z' as c_char);
        assert_eq!(
            engine_last_gpu_error(fake_ptr, buf.as_mut_ptr(), buf.len()),
            0
        );
        assert_eq!(buf[0], 0);
        fake_ptr.cast::<u64>().write(0);
        assert!(!engine_is_device_lost(fake_ptr));
        assert_eq!(engine_last_gpu_error(fake_ptr, core::ptr::null_mut(), 0), 0);
        assert_eq!(engine_last_status(), AvppStatus::InvalidArgument as u32);

        // 4. Misaligned non-null pointer rejected before dereference.
        let misaligned = core::ptr::without_provenance::<AvppEngine>(1);
        assert!(!engine_is_device_lost(misaligned));
        buf.fill(b'W' as c_char);
        assert_eq!(
            engine_last_gpu_error(misaligned, buf.as_mut_ptr(), buf.len()),
            0
        );
        assert_eq!(buf[0], 0);
        assert_eq!(engine_last_status(), AvppStatus::InvalidArgument as u32);
        assert_eq!(read_last_error_string(), "sticky_device_lost_check");

        engine_destroy(eng);
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
    }
}

#[test]
fn engine_create_headless_valid_and_invalid_presets() {
    // Invalid presets fail cleanly with `AvppStatus::InvalidArgument` and non-empty message.
    for bad in [7u32, 9999u32, u32::MAX] {
        let ptr = engine_create_headless(bad);
        assert!(ptr.is_null(), "expected null for invalid preset {bad}");
        assert_last_error(AvppStatus::InvalidArgument);
    }

    // Valid preset initializes a live headless GPU handle that ticks, reports telemetry, and destroys cleanly.
    let eng = engine_create_headless(AvppCanvasPreset::CanvasA4Portrait as u32);
    assert!(!eng.is_null(), "expected valid headless engine handle");
    assert_eq!(engine_last_status(), AvppStatus::Ok as u32);

    // SAFETY: `eng` is a live handle returned by `engine_create_headless` and destroyed below.
    unsafe {
        assert!(!engine_is_poisoned(eng));
        assert!(!engine_is_device_lost(eng));
        assert_eq!(engine_layer_count(eng), 1);

        let telemetry = engine_get_telemetry(eng);
        assert_eq!(telemetry.canvas_width, 2048);
        assert_eq!(telemetry.canvas_height, 2880);
        assert_eq!(telemetry.layer_count, 1);

        assert!(engine_tick_and_render(eng, 1.0 / 60.0));
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);

        engine_destroy(eng);
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
    }
}

#[test]
fn timelapse_export_ffi_rejects_misaligned_out_result_and_supports_progress_cancellation() {
    use core::ffi::c_void;
    use core::mem::{align_of, offset_of, size_of};
    use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};

    // 1. C ABI layout invariants for `AvppTimelapseResultC`.
    assert_eq!(size_of::<AvppTimelapseResultC>(), 16);
    assert_eq!(align_of::<AvppTimelapseResultC>(), 4);
    assert_eq!(offset_of!(AvppTimelapseResultC, frame_count), 0);
    assert_eq!(offset_of!(AvppTimelapseResultC, width), 4);
    assert_eq!(offset_of!(AvppTimelapseResultC, height), 8);
    assert_eq!(offset_of!(AvppTimelapseResultC, starts_mid_history), 12);

    let temp_dir =
        std::env::temp_dir().join(format!("avpp_ffi_timelapse_test_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&temp_dir);
    let dir_c = CString::new(temp_dir.to_str().expect("utf8 temp dir")).expect("valid CString");

    let inner = WatercolorEngine::new_headless(EngineConfig::default()).expect("headless engine");
    let eng = AvppEngine::new_headless_for_test(inner);

    struct ProgressTracker {
        calls: AtomicU32,
        last_done: AtomicU32,
        last_total: AtomicU32,
        cancel_after: u32,
        monotonic: AtomicBool,
    }

    unsafe extern "C" fn progress_cb(ctx: *mut c_void, done: u32, total: u32) -> bool {
        if ctx.is_null() {
            return true;
        }
        // SAFETY: `ctx` points to a live `ProgressTracker` on the caller stack.
        let tracker = unsafe { &*(ctx.cast::<ProgressTracker>()) };
        let prev = tracker.last_done.swap(done, Ordering::SeqCst);
        if done < prev || done == 0 || done > total {
            tracker.monotonic.store(false, Ordering::SeqCst);
        }
        tracker.last_total.store(total, Ordering::SeqCst);
        let n = tracker.calls.fetch_add(1, Ordering::SeqCst) + 1;
        n < tracker.cancel_after
    }

    // SAFETY: Testing `engine_export_timelapse_frames` pointer validation, progress, and cancellation;
    // `eng` is destroyed before exiting.
    unsafe {
        // 2. Null handle and null/empty dir fail cleanly.
        assert!(!engine_export_timelapse_frames(
            core::ptr::null_mut(),
            dir_c.as_ptr(),
            256,
            None,
            core::ptr::null_mut(),
            core::ptr::null_mut(),
        ));
        assert_last_error(AvppStatus::NullHandle);

        assert!(!engine_export_timelapse_frames(
            eng,
            core::ptr::null(),
            256,
            None,
            core::ptr::null_mut(),
            core::ptr::null_mut(),
        ));
        assert_last_error(AvppStatus::InvalidArgument);

        let empty_c = CString::new("").expect("empty CString");
        assert!(!engine_export_timelapse_frames(
            eng,
            empty_c.as_ptr(),
            256,
            None,
            core::ptr::null_mut(),
            core::ptr::null_mut(),
        ));
        assert_last_error(AvppStatus::InvalidArgument);

        // 3. Misaligned non-null `out_result` pointer must be rejected with `InvalidArgument`
        //    before any unaligned write or GPU replay occurs.
        let mut raw_buf = [0u8; size_of::<AvppTimelapseResultC>() + 8];
        let offset = usize::from(
            raw_buf
                .as_mut_ptr()
                .cast::<AvppTimelapseResultC>()
                .is_aligned(),
        );
        let misaligned_out = raw_buf
            .as_mut_ptr()
            .wrapping_add(offset)
            .cast::<AvppTimelapseResultC>();
        assert!(!misaligned_out.is_aligned());
        assert!(!engine_export_timelapse_frames(
            eng,
            dir_c.as_ptr(),
            256,
            None,
            core::ptr::null_mut(),
            misaligned_out,
        ));
        assert_last_error(AvppStatus::InvalidArgument);
        assert!(!engine_is_poisoned(eng));

        // 4. Create 2 history steps (add layer + set opacity) so replay has >= 3 frames.
        let layer_name = CString::new("Veladura").expect("valid CString");
        assert_eq!(engine_add_layer(eng, layer_name.as_ptr()), 1);
        engine_set_layer_opacity(eng, 1, 0.65);

        // 5. Progress callback returning `false` cancels cleanly with `IoError` ("cancelled")
        //    without poisoning the engine.
        let cancel_dir = temp_dir.join("cancelled");
        let cancel_dir_c =
            CString::new(cancel_dir.to_str().expect("utf8 cancel dir")).expect("valid CString");
        let mut cancel_tracker = ProgressTracker {
            calls: AtomicU32::new(0),
            last_done: AtomicU32::new(0),
            last_total: AtomicU32::new(0),
            cancel_after: 1,
            monotonic: AtomicBool::new(true),
        };
        let mut cancel_report = AvppTimelapseResultC {
            frame_count: 99,
            width: 99,
            height: 99,
            starts_mid_history: 1,
            _pad: [0; 3],
        };
        assert!(!engine_export_timelapse_frames(
            eng,
            cancel_dir_c.as_ptr(),
            128,
            Some(progress_cb),
            (&mut cancel_tracker as *mut ProgressTracker).cast::<c_void>(),
            &mut cancel_report,
        ));
        assert_last_error(AvppStatus::IoError);
        assert!(
            read_last_error_string().contains("cancelled"),
            "expected 'cancelled' in error message, got: {}",
            read_last_error_string()
        );
        assert_eq!(cancel_tracker.calls.load(Ordering::SeqCst), 1);
        assert!(cancel_tracker.monotonic.load(Ordering::SeqCst));
        assert_eq!(
            cancel_report.frame_count, 99,
            "out_result must not be overwritten on cancellation"
        );
        assert!(!engine_is_poisoned(eng));

        // 6. Complete export reports monotonic progress and fills aligned `out_result`.
        let ok_dir = temp_dir.join("complete");
        let ok_dir_c = CString::new(ok_dir.to_str().expect("utf8 ok dir")).expect("valid CString");
        let mut ok_tracker = ProgressTracker {
            calls: AtomicU32::new(0),
            last_done: AtomicU32::new(0),
            last_total: AtomicU32::new(0),
            cancel_after: u32::MAX,
            monotonic: AtomicBool::new(true),
        };
        let mut ok_report = AvppTimelapseResultC {
            frame_count: 0,
            width: 0,
            height: 0,
            starts_mid_history: 0,
            _pad: [0; 3],
        };
        assert!(engine_export_timelapse_frames(
            eng,
            ok_dir_c.as_ptr(),
            128,
            Some(progress_cb),
            (&mut ok_tracker as *mut ProgressTracker).cast::<c_void>(),
            &mut ok_report,
        ));
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
        assert!(ok_report.frame_count >= 2);
        assert_eq!(ok_report.width, 128);
        assert_eq!(ok_report.height, 128);
        assert_eq!(
            ok_tracker.calls.load(Ordering::SeqCst),
            ok_report.frame_count
        );
        assert_eq!(
            ok_tracker.last_done.load(Ordering::SeqCst),
            ok_report.frame_count
        );
        assert_eq!(
            ok_tracker.last_total.load(Ordering::SeqCst),
            ok_report.frame_count
        );
        assert!(ok_tracker.monotonic.load(Ordering::SeqCst));

        engine_destroy(eng);
    }

    let _ = std::fs::remove_dir_all(&temp_dir);
}

#[test]
fn timelapse_export_ffi_edge_cases_null_out_zero_max_side_and_masking_isolation() {
    const PNG_SIG: [u8; 8] = [0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A];

    let temp_dir = std::env::temp_dir().join(format!(
        "avpp_ffi_timelapse_edge_cases_{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&temp_dir);

    let inner = WatercolorEngine::new_headless(EngineConfig::default()).expect("headless engine");
    let eng = AvppEngine::new_headless_for_test(inner);

    let push_line = |eng: *mut AvppEngine, y: f32, t0: f64| {
        let steps = 16usize;
        let samples: Vec<StrokeSampleC> = (0..=steps)
            .map(|i| {
                let u = i as f32 / steps as f32;
                StrokeSampleC {
                    x: 520.0 + 1000.0 * u,
                    y,
                    pressure: 0.90,
                    altitude: 1.2,
                    azimuth: 0.0,
                    barrel_rotation: 0.0,
                    time_sec: t0 + i as f64 * 0.01,
                    phase: if i == 0 {
                        AvppStrokePhase::Down as u8
                    } else if i == steps {
                        AvppStrokePhase::Up as u8
                    } else {
                        AvppStrokePhase::Move as u8
                    },
                    pointer_kind: AvppPointerKind::Pen as u8,
                    buttons_mask: if i == steps { 0 } else { 1 },
                    _reserved: 0,
                }
            })
            .collect();
        // SAFETY: `eng` is a live headless handle and `samples` is a valid contiguous slice.
        unsafe {
            engine_push_stroke_samples(eng, samples.as_ptr(), samples.len());
            assert!(engine_tick_and_render(eng, 1.0 / 60.0));
        }
    };

    // SAFETY: `eng` is a live headless `AvppEngine` destroyed at the end of this block.
    unsafe {
        // 1. Unwritable directory path (existing regular file passed as `dir_utf8`) fails cleanly
        //    with `IoError` without poisoning or mutating `out_result`.
        std::fs::create_dir_all(&temp_dir).expect("create temp dir");
        let regular_file = temp_dir.join("not_a_directory");
        std::fs::write(&regular_file, b"file").expect("write regular file");
        let regular_file_c =
            CString::new(regular_file.to_str().expect("utf8 path")).expect("valid CString");
        let mut sentinel_out = AvppTimelapseResultC {
            frame_count: 88,
            width: 88,
            height: 88,
            starts_mid_history: 1,
            _pad: [0; 3],
        };
        assert!(!engine_export_timelapse_frames(
            eng,
            regular_file_c.as_ptr(),
            128,
            None,
            core::ptr::null_mut(),
            &mut sentinel_out,
        ));
        assert_last_error(AvppStatus::IoError);
        assert_eq!(sentinel_out.frame_count, 88);
        assert!(!engine_is_poisoned(eng));

        // 2. Valid live engine with `out_result = null` succeeds and writes frame_00000.png.
        let null_out_dir = temp_dir.join("null_out");
        let null_out_c =
            CString::new(null_out_dir.to_str().expect("utf8 path")).expect("valid CString");
        assert!(engine_export_timelapse_frames(
            eng,
            null_out_c.as_ptr(),
            128,
            None,
            core::ptr::null_mut(),
            core::ptr::null_mut(),
        ));
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
        let blank_png = std::fs::read(null_out_dir.join("frame_00000.png"))
            .expect("frame_00000.png written with null out_result");
        assert!(blank_png.starts_with(&PNG_SIG));
        assert!(
            !null_out_dir.join("frame_00001.png").exists(),
            "empty history must emit exactly one frame"
        );

        // 3. `max_side = 0` clamps safely to the 64 px minimum (no panic / div-by-zero), and odd
        //    `max_side = 127` rounds down to even dimensions (`126x126`) for H.264 compatibility.
        let zero_dir = temp_dir.join("max_side_zero");
        let zero_dir_c =
            CString::new(zero_dir.to_str().expect("utf8 path")).expect("valid CString");
        let mut zero_report = AvppTimelapseResultC::default();
        assert!(engine_export_timelapse_frames(
            eng,
            zero_dir_c.as_ptr(),
            0,
            None,
            core::ptr::null_mut(),
            &mut zero_report,
        ));
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
        assert_eq!(zero_report.frame_count, 1);
        assert_eq!(zero_report.width, 64);
        assert_eq!(zero_report.height, 64);
        assert_eq!(zero_report.starts_mid_history, 0);
        assert!(std::fs::read(zero_dir.join("frame_00000.png"))
            .expect("64x64 frame written")
            .starts_with(&PNG_SIG));

        let odd_dir = temp_dir.join("max_side_odd");
        let odd_dir_c = CString::new(odd_dir.to_str().expect("utf8 path")).expect("valid CString");
        let mut odd_report = AvppTimelapseResultC::default();
        assert!(engine_export_timelapse_frames(
            eng,
            odd_dir_c.as_ptr(),
            127,
            None,
            core::ptr::null_mut(),
            &mut odd_report,
        ));
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
        assert_eq!(odd_report.frame_count, 1);
        assert_eq!(odd_report.width, 126);
        assert_eq!(odd_report.height, 126);
        assert_eq!(odd_report.width % 2, 0);
        assert_eq!(odd_report.height % 2, 0);

        // 4. Masking-fluid stroke (`AvppToolKind::MaskingFluid`) enters undo history, yet the
        //    yellow latex film MUST NOT contaminate exported time-lapse frames (ADR-0009).
        engine_set_tool(eng, AvppToolKind::MaskingFluid as u32);
        engine_set_brush_size(eng, 160.0);
        push_line(eng, 1024.0, 1.0);
        // Tick until async CoW stroke undo commits so the mask stroke is in history.
        for _ in 0..20 {
            assert!(engine_tick_and_render(eng, 1.0 / 60.0));
            if engine_get_telemetry(eng).undo_steps >= 1 {
                break;
            }
        }
        assert!(
            engine_get_telemetry(eng).undo_steps >= 1,
            "masking fluid stroke must create a real undo step"
        );

        let mask_dir = temp_dir.join("mask_only");
        let mask_dir_c =
            CString::new(mask_dir.to_str().expect("utf8 path")).expect("valid CString");
        let mut mask_report = AvppTimelapseResultC::default();
        assert!(engine_export_timelapse_frames(
            eng,
            mask_dir_c.as_ptr(),
            128,
            None,
            core::ptr::null_mut(),
            &mut mask_report,
        ));
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
        assert_eq!(mask_report.frame_count, 2);
        assert_eq!(mask_report.starts_mid_history, 0);
        let pre_mask_png =
            std::fs::read(mask_dir.join("frame_00000.png")).expect("read pre-mask frame");
        let post_mask_png =
            std::fs::read(mask_dir.join("frame_00001.png")).expect("read post-mask frame");
        assert!(pre_mask_png.starts_with(&PNG_SIG));
        assert!(post_mask_png.starts_with(&PNG_SIG));
        assert_eq!(
            pre_mask_png, post_mask_png,
            "masking latex film must never appear in exported time-lapse frames (ADR-0009)"
        );

        // 5. Painting a real wash after masking produces a visibly different final frame while
        //    preserving the live undo history untouched.
        engine_set_tool(eng, AvppToolKind::WatercolorMop as u32);
        engine_set_pigment(eng, AvppPigmentId::UltramarineBlue as u32);
        engine_set_brush_size(eng, 160.0);
        engine_set_brush_water(eng, 0.85);
        engine_set_brush_load(eng, 0.92);
        push_line(eng, 640.0, 2.0);
        engine_dry_instantly(eng);
        let live_steps_before = engine_get_telemetry(eng).undo_steps;
        assert!(live_steps_before >= 2);

        let wash_dir = temp_dir.join("mask_plus_wash");
        let wash_dir_c =
            CString::new(wash_dir.to_str().expect("utf8 path")).expect("valid CString");
        let mut wash_report = AvppTimelapseResultC::default();
        assert!(engine_export_timelapse_frames(
            eng,
            wash_dir_c.as_ptr(),
            128,
            None,
            core::ptr::null_mut(),
            &mut wash_report,
        ));
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
        assert_eq!(wash_report.frame_count, live_steps_before + 1);
        assert_eq!(wash_report.starts_mid_history, 0);
        let first_png = std::fs::read(wash_dir.join("frame_00000.png")).expect("read frame 0");
        let after_mask_png =
            std::fs::read(wash_dir.join("frame_00001.png")).expect("read frame 1 (post-mask)");
        let last_name = format!("frame_{:05}.png", wash_report.frame_count - 1);
        let final_png = std::fs::read(wash_dir.join(last_name)).expect("read final frame");
        assert_eq!(
            first_png, after_mask_png,
            "frame 1 (mask only) must remain bit-identical to clean cotton paper"
        );
        assert_ne!(
            first_png, final_png,
            "final frame after watercolor wash must differ from blank cotton paper"
        );
        let tel_after = engine_get_telemetry(eng);
        assert_eq!(tel_after.undo_steps, live_steps_before);
        assert_eq!(tel_after.redo_steps, 0);
        assert!(!engine_is_poisoned(eng));

        engine_destroy(eng);
    }

    let _ = std::fs::remove_dir_all(&temp_dir);
}

#[test]
fn timelapse_export_ffi_reports_starts_mid_history_after_undo_eviction() {
    const PNG_SIG: [u8; 8] = [0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A];

    let temp_dir = std::env::temp_dir().join(format!(
        "avpp_ffi_timelapse_mid_history_{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&temp_dir);
    let dir_c = CString::new(temp_dir.to_str().expect("utf8 path")).expect("valid CString");

    let mut inner =
        WatercolorEngine::new_headless(EngineConfig::default()).expect("headless engine");
    // Cap undo RAM budget to 1 byte so pushing >1 discrete actions deterministically triggers
    // FIFO eviction while retaining only the newest undo step.
    inner.set_undo_budget_bytes(1);
    let eng = AvppEngine::new_headless_for_test(inner);

    // SAFETY: `eng` is a live headless `AvppEngine` destroyed before returning.
    unsafe {
        let name_a = CString::new("Capa A").expect("valid CString");
        let name_b = CString::new("Capa B").expect("valid CString");
        assert_eq!(engine_add_layer(eng, name_a.as_ptr()), 1);
        assert_eq!(engine_add_layer(eng, name_b.as_ptr()), 2);
        engine_set_layer_opacity(eng, 2, 0.55);

        let tel_before = engine_get_telemetry(eng);
        assert_eq!(
            tel_before.undo_steps, 1,
            "FIFO eviction under 1-byte budget must retain only the newest undo step"
        );

        let mut report = AvppTimelapseResultC::default();
        assert!(engine_export_timelapse_frames(
            eng,
            dir_c.as_ptr(),
            128,
            None,
            core::ptr::null_mut(),
            &mut report,
        ));
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
        assert_eq!(
            report.starts_mid_history, 1,
            "time-lapse must report starts_mid_history == 1 after oldest undo steps were evicted"
        );
        assert_eq!(report.frame_count, 2);
        assert_eq!(report.width, 128);
        assert_eq!(report.height, 128);
        assert!(std::fs::read(temp_dir.join("frame_00000.png"))
            .expect("read frame 0")
            .starts_with(&PNG_SIG));
        assert!(std::fs::read(temp_dir.join("frame_00001.png"))
            .expect("read frame 1")
            .starts_with(&PNG_SIG));
        assert!(!temp_dir.join("frame_00002.png").exists());
        assert_eq!(engine_get_telemetry(eng).undo_steps, 1);
        assert!(!engine_is_poisoned(eng));

        engine_destroy(eng);
    }

    let _ = std::fs::remove_dir_all(&temp_dir);
}

#[test]
fn custom_canvas_dims_and_has_mask_ffi_roundtrip() {
    // SAFETY: Testing documented FFI contracts on valid pointers, null pointers, and a live headless handle.
    unsafe {
        // 1. `engine_validate_custom_canvas_dims` snapping & bounds rejection.
        let mut sw = 0u32;
        let mut sh = 0u32;
        assert!(engine_validate_custom_canvas_dims(
            2500, 1900, &mut sw, &mut sh
        ));
        assert_eq!((sw, sh), (2496, 1920));
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);

        // Null output pointers are permitted.
        assert!(engine_validate_custom_canvas_dims(
            1280,
            1024,
            core::ptr::null_mut(),
            core::ptr::null_mut()
        ));

        // Zero and >4096-tile budgets fail cleanly with InvalidArgument.
        assert!(!engine_validate_custom_canvas_dims(
            0, 1024, &mut sw, &mut sh
        ));
        assert_last_error(AvppStatus::InvalidArgument);
        assert!(!engine_validate_custom_canvas_dims(
            8192, 4096, &mut sw, &mut sh
        ));
        assert_last_error(AvppStatus::InvalidArgument);

        // Misaligned output pointer rejected cleanly.
        let unaligned_ptr = core::ptr::without_provenance_mut::<u32>(1);
        assert!(!engine_validate_custom_canvas_dims(
            1024,
            1024,
            unaligned_ptr,
            &mut sh
        ));
        assert_last_error(AvppStatus::InvalidArgument);

        // 2. Null handle checks on custom creation/document/preset entry points.
        let null_metal =
            engine_create_metal_custom(core::ptr::null_mut(), 1280, 800, 2.0, 1536, 1024);
        assert!(null_metal.is_null());
        assert_last_error(AvppStatus::NullHandle);

        assert!(!engine_new_document_custom(
            core::ptr::null_mut(),
            1536,
            1024,
            AvppSupportKind::ColdPressCotton as u32,
            0.35
        ));
        assert_last_error(AvppStatus::NullHandle);

        assert!(!engine_set_canvas_preset_custom(
            core::ptr::null_mut(),
            1536,
            1024
        ));
        assert_last_error(AvppStatus::NullHandle);

        // 3. `engine_create_headless_custom` rejects invalid dims and succeeds on valid dims.
        for (bw, bh) in [(100u32, 100u32), (2500, 1920), (8192, 8192)] {
            assert!(engine_create_headless_custom(bw, bh).is_null());
            assert_last_error(AvppStatus::InvalidArgument);
        }

        let eng = engine_create_headless_custom(1536, 1024);
        assert!(!eng.is_null());
        assert_eq!(engine_last_status(), AvppStatus::Ok as u32);
        let t0 = engine_get_telemetry(eng);
        assert_eq!(t0.canvas_width, 1536);
        assert_eq!(t0.canvas_height, 1024);
        assert_eq!(t0.total_tiles, (1536 / 64) * (1024 / 64));

        // 4. `engine_set_canvas_preset_custom` & `engine_new_document_custom` reject invalid
        // dimensions non-destructively and switch cleanly on valid ones.
        assert!(!engine_set_canvas_preset_custom(eng, 8192, 4096));
        assert_last_error(AvppStatus::InvalidArgument);
        assert_eq!(engine_get_telemetry(eng).canvas_width, 1536);

        assert!(engine_set_canvas_preset_custom(eng, 1920, 1280));
        let t1 = engine_get_telemetry(eng);
        assert_eq!(t1.canvas_width, 1920);
        assert_eq!(t1.canvas_height, 1280);

        assert!(!engine_new_document_custom(
            eng,
            1000,
            1000,
            AvppSupportKind::HotPressCotton as u32,
            0.4
        ));
        assert_last_error(AvppStatus::InvalidArgument);
        assert_eq!(engine_get_telemetry(eng).canvas_width, 1920);

        assert!(engine_new_document_custom(
            eng,
            1280,
            896,
            AvppSupportKind::RoughCotton as u32,
            0.55
        ));
        let t2 = engine_get_telemetry(eng);
        assert_eq!(t2.canvas_width, 1280);
        assert_eq!(t2.canvas_height, 896);
        assert_eq!(
            engine_get_support_kind(eng),
            AvppSupportKind::RoughCotton as u32
        );

        // 5. `has_mask` surfaced accurately through `AvppLayerInfoC`.
        assert!(!engine_get_layer_info(eng, 0).has_mask);
        engine_set_tool(eng, AvppToolKind::MaskingFluid as u32);
        engine_set_brush_size(eng, 64.0);
        let samples = [
            StrokeSampleC {
                x: 400.0,
                y: 400.0,
                pressure: 0.9,
                altitude: 1.2,
                azimuth: 0.0,
                barrel_rotation: 0.0,
                time_sec: 0.01,
                phase: AvppStrokePhase::Down as u8,
                pointer_kind: AvppPointerKind::Pen as u8,
                buttons_mask: 1,
                _reserved: 0,
            },
            StrokeSampleC {
                x: 560.0,
                y: 400.0,
                pressure: 0.9,
                altitude: 1.2,
                azimuth: 0.0,
                barrel_rotation: 0.0,
                time_sec: 0.02,
                phase: AvppStrokePhase::Up as u8,
                pointer_kind: AvppPointerKind::Pen as u8,
                buttons_mask: 0,
                _reserved: 0,
            },
        ];
        engine_push_stroke_samples(eng, samples.as_ptr(), samples.len());
        assert!(engine_get_layer_info(eng, 0).has_mask);

        let name2 = CString::new("Capa 2").unwrap();
        let idx2 = engine_add_layer(eng, name2.as_ptr());
        assert_eq!(idx2, 1);
        assert!(!engine_get_layer_info(eng, 1).has_mask);
        assert!(engine_get_layer_info(eng, 0).has_mask);

        engine_destroy(eng);
    }
}

#[test]
fn region_import_and_crop_reject_bad_arguments_and_report_changes() {
    let inner = WatercolorEngine::new_headless(EngineConfig::default()).expect("headless engine");
    let eng = AvppEngine::new_headless_for_test(inner);
    let outline = [100.0f32, 100.0, 400.0, 100.0, 400.0, 300.0, 100.0, 300.0];
    let shift = [1.0f32, 0.0, 0.0, 1.0, 500.0, 0.0];
    let image = [180u8; 32 * 16 * 4];

    // SAFETY: `eng` is a live headless engine and every buffer has the stated length.
    unsafe {
        let edit = |points: *const f32, n: usize, mode: u32| {
            engine_edit_region(eng, points, n, shift.as_ptr(), mode)
        };
        assert_eq!(edit(core::ptr::null(), 4, 0), -1);
        assert_eq!(engine_last_status(), AvppStatus::InvalidArgument as u32);
        assert_eq!(edit(outline.as_ptr(), 2, 0), -1);
        assert_eq!(edit(outline.as_ptr(), 4, 9), -1);
        assert_eq!(edit(outline.as_ptr(), 4, 0), 0, "nothing painted yet");

        let name = c"Foto";
        let import =
            |w: u32, h: u32| engine_import_image_layer(eng, name.as_ptr(), image.as_ptr(), w, h);
        assert_eq!(import(0, 16), u32::MAX);
        assert_eq!(import(32, 16), 1);
        assert_eq!(engine_layer_count(eng), 2);
        let middle = [900.0f32, 900.0, 1100.0, 900.0, 1100.0, 1100.0];
        assert_eq!(edit(middle.as_ptr(), 3, 2), 1);
        assert!(engine_undo(eng));

        assert!(!engine_crop_canvas(eng, 10, 0, 1024, 1024));
        assert!(engine_crop_canvas(eng, 512, 512, 1024, 1024));
        assert_eq!(engine_get_telemetry(eng).canvas_width, 1024);
        assert_eq!(engine_layer_count(eng), 2);
        engine_destroy(eng);
    }
}
