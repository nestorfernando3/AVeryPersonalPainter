//! Checked `TryFrom` enum decoders, C↔Rust struct conversions, and FFI sanitization helpers.

use core::ffi::{c_char, CStr};
use core::fmt;
use std::borrow::Cow;
use std::path::PathBuf;

use engine_core::{
    linear_p3_encode_transfer, BrushDynamics, CanvasSizePreset, ColorP3, CustomOpacityLevel,
    EngineTelemetry, ExportFormat, LayerBlendMode, LayerInfo, LayerWetState, MixingTrayToolMode,
    PigmentId, PigmentRecipe, PigmentSetKind, SampledRecipeResult, StudioTheme, SupportKind,
    ToolKind, ViewportSafeInsets, MAX_PIGMENT_SLOTS,
};
use engine_gpu::{RenderMode, ViewportTransform};
use engine_stroke::{
    PointerKind, PressureCurvePreset, StabilizationMode, StrokePhase, StrokeSample,
};

use crate::status::{set_last_error, AvppStatus};
use crate::types::{
    AvppBrushDynamicsC, AvppCanvasPreset, AvppCustomOpacityLevel, AvppExportFormat,
    AvppLayerBlendMode, AvppLayerInfoC, AvppMixingTrayMode, AvppPigmentId, AvppPigmentSetKind,
    AvppPointerKind, AvppPressurePreset, AvppRecipeC, AvppRenderMode, AvppSafeInsetsC,
    AvppSampledRecipeC, AvppStabilizationMode, AvppStrokePhase, AvppStudioTheme, AvppSupportKind,
    AvppToolKind, EngineTelemetryC, StrokeSampleC, ViewportStateC,
};

/// Error returned when a raw integer passed across the C ABI does not match any valid enum variant.
/// cbindgen:ignore
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub struct InvalidEnumValue {
    pub type_name: &'static str,
    pub value: u32,
}

impl std::error::Error for InvalidEnumValue {}

impl fmt::Display for InvalidEnumValue {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "invalid {} discriminant: {}", self.type_name, self.value)
    }
}

/// Validate a raw `u32` C ABI enum discriminant via `TryFrom<u32>` and convert into the domain type.
/// On invalid values, records `AvppStatus::InvalidArgument` + diagnostic message and returns `None`.
pub(crate) fn parse_enum<C, D>(fn_name: &str, arg_name: &str, raw: u32) -> Option<D>
where
    C: TryFrom<u32, Error = InvalidEnumValue>,
    D: From<C>,
{
    match C::try_from(raw) {
        Ok(c_val) => Some(D::from(c_val)),
        Err(err) => {
            let msg = format!("{fn_name}: invalid argument `{arg_name}` ({err})");
            log::warn!("{msg}");
            set_last_error(AvppStatus::InvalidArgument, msg);
            None
        }
    }
}

pub(crate) fn parse_custom_canvas_dims(
    fn_name: &str,
    width: u32,
    height: u32,
) -> Option<(u32, u32)> {
    match engine_core::validate_custom_canvas_dimensions(width, height) {
        Ok(dims) => Some(dims),
        Err(err) => {
            let msg = format!("{fn_name}: invalid custom dimensions {width}x{height} ({err})");
            log::warn!("{msg}");
            set_last_error(AvppStatus::InvalidArgument, msg);
            None
        }
    }
}

// ---- Checked TryFrom + exhaustive bidirectional enum conversions ----

impl TryFrom<u8> for AvppStrokePhase {
    type Error = InvalidEnumValue;

    fn try_from(value: u8) -> Result<Self, Self::Error> {
        match value {
            0 => Ok(Self::Down),
            1 => Ok(Self::Move),
            2 => Ok(Self::Up),
            3 => Ok(Self::Hover),
            4 => Ok(Self::Cancel),
            other => Err(InvalidEnumValue {
                type_name: "AvppStrokePhase",
                value: u32::from(other),
            }),
        }
    }
}

impl From<AvppStrokePhase> for StrokePhase {
    fn from(value: AvppStrokePhase) -> Self {
        match value {
            AvppStrokePhase::Down => Self::Down,
            AvppStrokePhase::Move => Self::Move,
            AvppStrokePhase::Up => Self::Up,
            AvppStrokePhase::Hover => Self::Hover,
            AvppStrokePhase::Cancel => Self::Cancel,
        }
    }
}

impl From<StrokePhase> for AvppStrokePhase {
    fn from(value: StrokePhase) -> Self {
        match value {
            StrokePhase::Down => Self::Down,
            StrokePhase::Move => Self::Move,
            StrokePhase::Up => Self::Up,
            StrokePhase::Hover => Self::Hover,
            StrokePhase::Cancel => Self::Cancel,
        }
    }
}

impl TryFrom<u8> for AvppPointerKind {
    type Error = InvalidEnumValue;

    fn try_from(value: u8) -> Result<Self, Self::Error> {
        match value {
            0 => Ok(Self::Pen),
            1 => Ok(Self::Eraser),
            2 => Ok(Self::Mouse),
            3 => Ok(Self::Trackpad),
            other => Err(InvalidEnumValue {
                type_name: "AvppPointerKind",
                value: u32::from(other),
            }),
        }
    }
}

impl From<AvppPointerKind> for PointerKind {
    fn from(value: AvppPointerKind) -> Self {
        match value {
            AvppPointerKind::Pen => Self::Pen,
            AvppPointerKind::Eraser => Self::Eraser,
            AvppPointerKind::Mouse => Self::Mouse,
            AvppPointerKind::Trackpad => Self::Trackpad,
        }
    }
}

impl From<PointerKind> for AvppPointerKind {
    fn from(value: PointerKind) -> Self {
        match value {
            PointerKind::Pen => Self::Pen,
            PointerKind::Eraser => Self::Eraser,
            PointerKind::Mouse => Self::Mouse,
            PointerKind::Trackpad => Self::Trackpad,
        }
    }
}

impl TryFrom<u32> for AvppToolKind {
    type Error = InvalidEnumValue;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            0 => Ok(Self::WatercolorRound),
            1 => Ok(Self::WaterBrush),
            2 => Ok(Self::AbsorbentSponge),
            3 => Ok(Self::WatercolorMop),
            4 => Ok(Self::WatercolorFlat),
            5 => Ok(Self::WatercolorLiner),
            6 => Ok(Self::Graphite2H),
            7 => Ok(Self::Graphite2B),
            8 => Ok(Self::Graphite6B),
            9 => Ok(Self::KneadedEraser),
            10 => Ok(Self::WatercolorFilbert),
            11 => Ok(Self::WatercolorFan),
            12 => Ok(Self::WatercolorDryBristle),
            13 => Ok(Self::WatercolorSplatter),
            14 => Ok(Self::GouacheOpaque),
            15 => Ok(Self::SumiCalligraphy),
            16 => Ok(Self::DipPenInk),
            17 => Ok(Self::WillowCharcoal),
            18 => Ok(Self::MaskingFluid),
            19 => Ok(Self::MaskRemover),
            other => Err(InvalidEnumValue {
                type_name: "AvppToolKind",
                value: other,
            }),
        }
    }
}

impl From<AvppToolKind> for ToolKind {
    fn from(value: AvppToolKind) -> Self {
        match value {
            AvppToolKind::WatercolorRound => Self::WatercolorRound,
            AvppToolKind::WaterBrush => Self::WaterBrush,
            AvppToolKind::AbsorbentSponge => Self::AbsorbentSponge,
            AvppToolKind::WatercolorMop => Self::WatercolorMop,
            AvppToolKind::WatercolorFlat => Self::WatercolorFlat,
            AvppToolKind::WatercolorLiner => Self::WatercolorLiner,
            AvppToolKind::Graphite2H => Self::Graphite2H,
            AvppToolKind::Graphite2B => Self::Graphite2B,
            AvppToolKind::Graphite6B => Self::Graphite6B,
            AvppToolKind::KneadedEraser => Self::KneadedEraser,
            AvppToolKind::WatercolorFilbert => Self::WatercolorFilbert,
            AvppToolKind::WatercolorFan => Self::WatercolorFan,
            AvppToolKind::WatercolorDryBristle => Self::WatercolorDryBristle,
            AvppToolKind::WatercolorSplatter => Self::WatercolorSplatter,
            AvppToolKind::GouacheOpaque => Self::GouacheOpaque,
            AvppToolKind::SumiCalligraphy => Self::SumiCalligraphy,
            AvppToolKind::DipPenInk => Self::DipPenInk,
            AvppToolKind::WillowCharcoal => Self::WillowCharcoal,
            AvppToolKind::MaskingFluid => Self::MaskingFluid,
            AvppToolKind::MaskRemover => Self::MaskRemover,
        }
    }
}

impl From<ToolKind> for AvppToolKind {
    fn from(value: ToolKind) -> Self {
        match value {
            ToolKind::WatercolorRound => Self::WatercolorRound,
            ToolKind::WaterBrush => Self::WaterBrush,
            ToolKind::AbsorbentSponge => Self::AbsorbentSponge,
            ToolKind::WatercolorMop => Self::WatercolorMop,
            ToolKind::WatercolorFlat => Self::WatercolorFlat,
            ToolKind::WatercolorLiner => Self::WatercolorLiner,
            ToolKind::Graphite2H => Self::Graphite2H,
            ToolKind::Graphite2B => Self::Graphite2B,
            ToolKind::Graphite6B => Self::Graphite6B,
            ToolKind::KneadedEraser => Self::KneadedEraser,
            ToolKind::WatercolorFilbert => Self::WatercolorFilbert,
            ToolKind::WatercolorFan => Self::WatercolorFan,
            ToolKind::WatercolorDryBristle => Self::WatercolorDryBristle,
            ToolKind::WatercolorSplatter => Self::WatercolorSplatter,
            ToolKind::GouacheOpaque => Self::GouacheOpaque,
            ToolKind::SumiCalligraphy => Self::SumiCalligraphy,
            ToolKind::DipPenInk => Self::DipPenInk,
            ToolKind::WillowCharcoal => Self::WillowCharcoal,
            ToolKind::MaskingFluid => Self::MaskingFluid,
            ToolKind::MaskRemover => Self::MaskRemover,
        }
    }
}

impl TryFrom<u32> for AvppMixingTrayMode {
    type Error = InvalidEnumValue;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            0 => Ok(Self::MixBrush),
            1 => Ok(Self::WaterDropper),
            2 => Ok(Self::CleanWipe),
            3 => Ok(Self::SampleOnly),
            other => Err(InvalidEnumValue {
                type_name: "AvppMixingTrayMode",
                value: other,
            }),
        }
    }
}

impl From<AvppMixingTrayMode> for MixingTrayToolMode {
    fn from(value: AvppMixingTrayMode) -> Self {
        match value {
            AvppMixingTrayMode::MixBrush => Self::MixBrush,
            AvppMixingTrayMode::WaterDropper => Self::WaterDropper,
            AvppMixingTrayMode::CleanWipe => Self::CleanWipe,
            AvppMixingTrayMode::SampleOnly => Self::SampleOnly,
        }
    }
}

impl From<MixingTrayToolMode> for AvppMixingTrayMode {
    fn from(value: MixingTrayToolMode) -> Self {
        match value {
            MixingTrayToolMode::MixBrush => Self::MixBrush,
            MixingTrayToolMode::WaterDropper => Self::WaterDropper,
            MixingTrayToolMode::CleanWipe => Self::CleanWipe,
            MixingTrayToolMode::SampleOnly => Self::SampleOnly,
        }
    }
}

impl TryFrom<u32> for AvppPigmentId {
    type Error = InvalidEnumValue;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            0 => Ok(Self::UltramarineBlue),
            1 => Ok(Self::IndianYellow),
            2 => Ok(Self::BurntUmber),
            3 => Ok(Self::LemonYellow),
            4 => Ok(Self::YellowOchre),
            5 => Ok(Self::PyrrolRed),
            6 => Ok(Self::AlizarinCrimson),
            7 => Ok(Self::CobaltBlue),
            8 => Ok(Self::PhthaloBlue),
            9 => Ok(Self::ViridianGreen),
            10 => Ok(Self::BurntSienna),
            11 => Ok(Self::PaynesGrey),
            12 => Ok(Self::DioxazineViolet),
            13 => Ok(Self::TitaniumWhite),
            other => Err(InvalidEnumValue {
                type_name: "AvppPigmentId",
                value: other,
            }),
        }
    }
}

impl From<AvppPigmentId> for PigmentId {
    fn from(value: AvppPigmentId) -> Self {
        match value {
            AvppPigmentId::UltramarineBlue => Self::UltramarineBlue,
            AvppPigmentId::IndianYellow => Self::IndianYellow,
            AvppPigmentId::BurntUmber => Self::BurntUmber,
            AvppPigmentId::LemonYellow => Self::LemonYellow,
            AvppPigmentId::YellowOchre => Self::YellowOchre,
            AvppPigmentId::PyrrolRed => Self::PyrrolRed,
            AvppPigmentId::AlizarinCrimson => Self::AlizarinCrimson,
            AvppPigmentId::CobaltBlue => Self::CobaltBlue,
            AvppPigmentId::PhthaloBlue => Self::PhthaloBlue,
            AvppPigmentId::ViridianGreen => Self::ViridianGreen,
            AvppPigmentId::BurntSienna => Self::BurntSienna,
            AvppPigmentId::PaynesGrey => Self::PaynesGrey,
            AvppPigmentId::DioxazineViolet => Self::DioxazineViolet,
            AvppPigmentId::TitaniumWhite => Self::TitaniumWhite,
        }
    }
}

impl From<PigmentId> for AvppPigmentId {
    fn from(value: PigmentId) -> Self {
        match value {
            PigmentId::UltramarineBlue => Self::UltramarineBlue,
            PigmentId::IndianYellow => Self::IndianYellow,
            PigmentId::BurntUmber => Self::BurntUmber,
            PigmentId::LemonYellow => Self::LemonYellow,
            PigmentId::YellowOchre => Self::YellowOchre,
            PigmentId::PyrrolRed => Self::PyrrolRed,
            PigmentId::AlizarinCrimson => Self::AlizarinCrimson,
            PigmentId::CobaltBlue => Self::CobaltBlue,
            PigmentId::PhthaloBlue => Self::PhthaloBlue,
            PigmentId::ViridianGreen => Self::ViridianGreen,
            PigmentId::BurntSienna => Self::BurntSienna,
            PigmentId::PaynesGrey => Self::PaynesGrey,
            PigmentId::DioxazineViolet => Self::DioxazineViolet,
            PigmentId::TitaniumWhite => Self::TitaniumWhite,
        }
    }
}

impl TryFrom<u32> for AvppCanvasPreset {
    type Error = InvalidEnumValue;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            0 => Ok(Self::Canvas2K),
            1 => Ok(Self::Canvas4K),
            2 => Ok(Self::CanvasA4Portrait),
            3 => Ok(Self::CanvasA4Landscape),
            4 => Ok(Self::Canvas3x2Landscape),
            5 => Ok(Self::CanvasA4Portrait300),
            6 => Ok(Self::CanvasA4Landscape300),
            other => Err(InvalidEnumValue {
                type_name: "AvppCanvasPreset",
                value: other,
            }),
        }
    }
}

impl From<AvppCanvasPreset> for CanvasSizePreset {
    fn from(value: AvppCanvasPreset) -> Self {
        match value {
            AvppCanvasPreset::Canvas2K => Self::Canvas2K,
            AvppCanvasPreset::Canvas4K => Self::Canvas4K,
            AvppCanvasPreset::CanvasA4Portrait => Self::CanvasA4Portrait,
            AvppCanvasPreset::CanvasA4Landscape => Self::CanvasA4Landscape,
            AvppCanvasPreset::Canvas3x2Landscape => Self::Canvas3x2Landscape,
            AvppCanvasPreset::CanvasA4Portrait300 => Self::CanvasA4Portrait300,
            AvppCanvasPreset::CanvasA4Landscape300 => Self::CanvasA4Landscape300,
        }
    }
}

impl From<CanvasSizePreset> for AvppCanvasPreset {
    fn from(value: CanvasSizePreset) -> Self {
        match value {
            CanvasSizePreset::Canvas2K => Self::Canvas2K,
            CanvasSizePreset::Canvas4K => Self::Canvas4K,
            CanvasSizePreset::CanvasA4Portrait => Self::CanvasA4Portrait,
            CanvasSizePreset::CanvasA4Landscape => Self::CanvasA4Landscape,
            CanvasSizePreset::Canvas3x2Landscape => Self::Canvas3x2Landscape,
            CanvasSizePreset::CanvasA4Portrait300 => Self::CanvasA4Portrait300,
            CanvasSizePreset::CanvasA4Landscape300 => Self::CanvasA4Landscape300,
            CanvasSizePreset::Custom { .. } => Self::Canvas2K,
        }
    }
}

impl TryFrom<u32> for AvppRenderMode {
    type Error = InvalidEnumValue;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            0 => Ok(Self::StudioPaper),
            1 => Ok(Self::MoistureMap),
            other => Err(InvalidEnumValue {
                type_name: "AvppRenderMode",
                value: other,
            }),
        }
    }
}

impl From<AvppRenderMode> for RenderMode {
    fn from(value: AvppRenderMode) -> Self {
        match value {
            AvppRenderMode::StudioPaper => Self::StudioPaper,
            AvppRenderMode::MoistureMap => Self::MoistureMap,
        }
    }
}

impl From<RenderMode> for AvppRenderMode {
    fn from(value: RenderMode) -> Self {
        match value {
            RenderMode::StudioPaper => Self::StudioPaper,
            RenderMode::MoistureMap => Self::MoistureMap,
        }
    }
}

impl TryFrom<u32> for AvppStabilizationMode {
    type Error = InvalidEnumValue;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            0 => Ok(Self::DirectOneEuro),
            1 => Ok(Self::SmoothCircular),
            other => Err(InvalidEnumValue {
                type_name: "AvppStabilizationMode",
                value: other,
            }),
        }
    }
}

impl From<AvppStabilizationMode> for StabilizationMode {
    fn from(value: AvppStabilizationMode) -> Self {
        match value {
            AvppStabilizationMode::DirectOneEuro => Self::DirectOneEuro,
            AvppStabilizationMode::SmoothCircular => Self::SmoothCircular,
        }
    }
}

impl From<StabilizationMode> for AvppStabilizationMode {
    fn from(value: StabilizationMode) -> Self {
        match value {
            StabilizationMode::DirectOneEuro => Self::DirectOneEuro,
            StabilizationMode::SmoothCircular => Self::SmoothCircular,
        }
    }
}

impl TryFrom<u32> for AvppPressurePreset {
    type Error = InvalidEnumValue;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            0 => Ok(Self::Soft),
            1 => Ok(Self::Balanced),
            2 => Ok(Self::Firm),
            other => Err(InvalidEnumValue {
                type_name: "AvppPressurePreset",
                value: other,
            }),
        }
    }
}

impl From<AvppPressurePreset> for PressureCurvePreset {
    fn from(value: AvppPressurePreset) -> Self {
        match value {
            AvppPressurePreset::Soft => Self::Soft,
            AvppPressurePreset::Balanced => Self::Balanced,
            AvppPressurePreset::Firm => Self::Firm,
        }
    }
}

impl From<PressureCurvePreset> for AvppPressurePreset {
    fn from(value: PressureCurvePreset) -> Self {
        match value {
            PressureCurvePreset::Soft => Self::Soft,
            PressureCurvePreset::Balanced => Self::Balanced,
            PressureCurvePreset::Firm => Self::Firm,
        }
    }
}

impl TryFrom<u32> for AvppSupportKind {
    type Error = InvalidEnumValue;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            0 => Ok(Self::ColdPressCotton),
            1 => Ok(Self::RoughCotton),
            2 => Ok(Self::HotPressCotton),
            3 => Ok(Self::WarmCreamCotton),
            other => Err(InvalidEnumValue {
                type_name: "AvppSupportKind",
                value: other,
            }),
        }
    }
}

impl From<AvppSupportKind> for SupportKind {
    fn from(value: AvppSupportKind) -> Self {
        match value {
            AvppSupportKind::ColdPressCotton => Self::ColdPressCotton,
            AvppSupportKind::RoughCotton => Self::RoughCotton,
            AvppSupportKind::HotPressCotton => Self::HotPressCotton,
            AvppSupportKind::WarmCreamCotton => Self::WarmCreamCotton,
        }
    }
}

impl From<SupportKind> for AvppSupportKind {
    fn from(value: SupportKind) -> Self {
        match value {
            SupportKind::ColdPressCotton => Self::ColdPressCotton,
            SupportKind::RoughCotton => Self::RoughCotton,
            SupportKind::HotPressCotton => Self::HotPressCotton,
            SupportKind::WarmCreamCotton => Self::WarmCreamCotton,
        }
    }
}

impl TryFrom<u32> for AvppStudioTheme {
    type Error = InvalidEnumValue;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            0 => Ok(Self::LightStone),
            1 => Ok(Self::DarkNeutral),
            other => Err(InvalidEnumValue {
                type_name: "AvppStudioTheme",
                value: other,
            }),
        }
    }
}

impl From<AvppStudioTheme> for StudioTheme {
    fn from(value: AvppStudioTheme) -> Self {
        match value {
            AvppStudioTheme::LightStone => Self::LightStone,
            AvppStudioTheme::DarkNeutral => Self::DarkNeutral,
        }
    }
}

impl From<StudioTheme> for AvppStudioTheme {
    fn from(value: StudioTheme) -> Self {
        match value {
            StudioTheme::LightStone => Self::LightStone,
            StudioTheme::DarkNeutral => Self::DarkNeutral,
        }
    }
}

impl TryFrom<u32> for AvppExportFormat {
    type Error = InvalidEnumValue;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            0 => Ok(Self::Png8DisplayP3),
            1 => Ok(Self::Png16DisplayP3),
            2 => Ok(Self::Png8Srgb),
            3 => Ok(Self::JpegDisplayP3),
            4 => Ok(Self::JpegSrgb),
            5 => Ok(Self::OpenRasterLayers),
            6 => Ok(Self::PhotoshopLayers),
            other => Err(InvalidEnumValue {
                type_name: "AvppExportFormat",
                value: other,
            }),
        }
    }
}

impl From<AvppExportFormat> for ExportFormat {
    fn from(value: AvppExportFormat) -> Self {
        match value {
            AvppExportFormat::Png8DisplayP3 => Self::Png8DisplayP3,
            AvppExportFormat::Png16DisplayP3 => Self::Png16DisplayP3,
            AvppExportFormat::Png8Srgb => Self::Png8Srgb,
            AvppExportFormat::JpegDisplayP3 => Self::JpegDisplayP3,
            AvppExportFormat::JpegSrgb => Self::JpegSrgb,
            AvppExportFormat::OpenRasterLayers => Self::OpenRasterLayers,
            AvppExportFormat::PhotoshopLayers => Self::PhotoshopLayers,
        }
    }
}

impl From<ExportFormat> for AvppExportFormat {
    fn from(value: ExportFormat) -> Self {
        match value {
            ExportFormat::Png8DisplayP3 => Self::Png8DisplayP3,
            ExportFormat::Png16DisplayP3 => Self::Png16DisplayP3,
            ExportFormat::Png8Srgb => Self::Png8Srgb,
            ExportFormat::JpegDisplayP3 => Self::JpegDisplayP3,
            ExportFormat::JpegSrgb => Self::JpegSrgb,
            ExportFormat::OpenRasterLayers => Self::OpenRasterLayers,
            ExportFormat::PhotoshopLayers => Self::PhotoshopLayers,
        }
    }
}

impl TryFrom<u32> for AvppCustomOpacityLevel {
    type Error = InvalidEnumValue;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            0 => Ok(Self::Transparent),
            1 => Ok(Self::SemiOpaque),
            2 => Ok(Self::Opaque),
            other => Err(InvalidEnumValue {
                type_name: "AvppCustomOpacityLevel",
                value: other,
            }),
        }
    }
}

impl From<AvppCustomOpacityLevel> for CustomOpacityLevel {
    fn from(value: AvppCustomOpacityLevel) -> Self {
        match value {
            AvppCustomOpacityLevel::Transparent => Self::Transparent,
            AvppCustomOpacityLevel::SemiOpaque => Self::SemiOpaque,
            AvppCustomOpacityLevel::Opaque => Self::Opaque,
        }
    }
}

impl From<CustomOpacityLevel> for AvppCustomOpacityLevel {
    fn from(value: CustomOpacityLevel) -> Self {
        match value {
            CustomOpacityLevel::Transparent => Self::Transparent,
            CustomOpacityLevel::SemiOpaque => Self::SemiOpaque,
            CustomOpacityLevel::Opaque => Self::Opaque,
        }
    }
}

impl TryFrom<u32> for AvppPigmentSetKind {
    type Error = InvalidEnumValue;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            0 => Ok(Self::Classic14),
            1 => Ok(Self::LimitedTriad),
            2 => Ok(Self::EarthBotanical),
            other => Err(InvalidEnumValue {
                type_name: "AvppPigmentSetKind",
                value: other,
            }),
        }
    }
}

impl From<AvppPigmentSetKind> for PigmentSetKind {
    fn from(value: AvppPigmentSetKind) -> Self {
        match value {
            AvppPigmentSetKind::Classic14 => Self::Classic14,
            AvppPigmentSetKind::LimitedTriad => Self::LimitedTriad,
            AvppPigmentSetKind::EarthBotanical => Self::EarthBotanical,
        }
    }
}

impl From<PigmentSetKind> for AvppPigmentSetKind {
    fn from(value: PigmentSetKind) -> Self {
        match value {
            PigmentSetKind::Classic14 => Self::Classic14,
            PigmentSetKind::LimitedTriad => Self::LimitedTriad,
            PigmentSetKind::EarthBotanical => Self::EarthBotanical,
        }
    }
}

impl TryFrom<u32> for AvppLayerBlendMode {
    type Error = InvalidEnumValue;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            0 => Ok(Self::Normal),
            1 => Ok(Self::MultiplyGlaze),
            2 => Ok(Self::ScreenLight),
            other => Err(InvalidEnumValue {
                type_name: "AvppLayerBlendMode",
                value: other,
            }),
        }
    }
}

impl From<AvppLayerBlendMode> for LayerBlendMode {
    fn from(value: AvppLayerBlendMode) -> Self {
        match value {
            AvppLayerBlendMode::Normal => Self::Normal,
            AvppLayerBlendMode::MultiplyGlaze => Self::MultiplyGlaze,
            AvppLayerBlendMode::ScreenLight => Self::ScreenLight,
        }
    }
}

impl From<LayerBlendMode> for AvppLayerBlendMode {
    fn from(value: LayerBlendMode) -> Self {
        match value {
            LayerBlendMode::Normal => Self::Normal,
            LayerBlendMode::MultiplyGlaze => Self::MultiplyGlaze,
            LayerBlendMode::ScreenLight => Self::ScreenLight,
        }
    }
}

// ---- Struct conversions ----

impl From<ViewportStateC> for ViewportTransform {
    fn from(state: ViewportStateC) -> Self {
        Self {
            pan_x: sanitize_f32(state.pan_x, 0.0),
            pan_y: sanitize_f32(state.pan_y, 0.0),
            zoom: sanitize_f32(state.zoom, 1.0).clamp(0.15, 12.0),
            rotation_rad: sanitize_f32(state.rotation_rad, 0.0),
            flip_x: state.flip_x != 0,
            safe_insets: ViewportSafeInsets::default(),
        }
    }
}

impl From<AvppSafeInsetsC> for ViewportSafeInsets {
    fn from(v: AvppSafeInsetsC) -> Self {
        Self {
            top: sanitize_f32(v.top, 0.0),
            left: sanitize_f32(v.left, 0.0),
            bottom: sanitize_f32(v.bottom, 0.0),
            right: sanitize_f32(v.right, 0.0),
        }
        .sanitized()
    }
}

impl From<BrushDynamics> for AvppBrushDynamicsC {
    fn from(d: BrushDynamics) -> Self {
        Self {
            opacity: d.opacity,
            flow: d.flow,
            granulation_boost: d.granulation_boost,
            spacing_scale: d.spacing_scale,
            jitter: d.jitter,
        }
    }
}

impl From<AvppBrushDynamicsC> for BrushDynamics {
    fn from(d: AvppBrushDynamicsC) -> Self {
        Self {
            opacity: sanitize_f32(d.opacity, 1.0),
            flow: sanitize_f32(d.flow, 1.0),
            granulation_boost: sanitize_f32(d.granulation_boost, 0.0),
            spacing_scale: sanitize_f32(d.spacing_scale, 1.0),
            jitter: sanitize_f32(d.jitter, 0.0),
        }
        .sanitized()
    }
}

impl From<EngineTelemetry> for EngineTelemetryC {
    fn from(t: EngineTelemetry) -> Self {
        let [r, g, b] = linear_p3_encode_transfer(t.active_recipe_p3);
        Self {
            fps: t.fps,
            gpu_frame_ms: t.gpu_frame_ms,
            sim_hz: t.sim_hz,
            active_tiles: t.active_tiles,
            total_tiles: t.total_tiles,
            wet_state: t.wet_state as u32,
            canvas_width: t.canvas_width,
            canvas_height: t.canvas_height,
            vram_bytes: t.vram_bytes,
            brush_water_remaining: t.brush_water_remaining,
            brush_pigment_remaining: t.brush_pigment_remaining,
            layer_count: t.layer_count,
            active_layer_index: t.active_layer_index,
            undo_steps: t.undo_steps,
            redo_steps: t.redo_steps,
            undo_ram_bytes: t.undo_ram_bytes,
            active_recipe_r: r,
            active_recipe_g: g,
            active_recipe_b: b,
            can_undo: t.can_undo,
            can_redo: t.can_redo,
            _pad: [0; 2],
        }
    }
}

impl From<LayerInfo> for AvppLayerInfoC {
    fn from(info: LayerInfo) -> Self {
        Self {
            id: info.id,
            opacity: sanitize_f32(info.opacity, 1.0).clamp(0.0, 1.0),
            wet_state: info.wet_state as u32,
            visible: info.visible,
            locked: info.locked,
            has_graphite: info.has_graphite,
            has_paint: info.has_paint,
            valid: true,
            blend_mode: info.blend_mode as u8,
            has_mask: info.has_mask,
            _pad: [0; 1],
            name: write_utf8_fixed(&info.name),
        }
    }
}

impl From<PigmentRecipe> for AvppRecipeC {
    fn from(recipe: PigmentRecipe) -> Self {
        let mut slots = [0.0f32; MAX_PIGMENT_SLOTS];
        for (dst, &src) in slots.iter_mut().zip(recipe.slots.iter()) {
            *dst = sanitize_f32(src, 0.0).max(0.0);
        }
        Self {
            slots,
            water: sanitize_f32(recipe.water, 0.65).clamp(0.0, 1.0),
            load: sanitize_f32(recipe.load, 0.72).clamp(0.0, 1.0),
        }
    }
}

impl From<AvppRecipeC> for PigmentRecipe {
    fn from(recipe: AvppRecipeC) -> Self {
        let mut slots = [0.0f32; MAX_PIGMENT_SLOTS];
        for (dst, &src) in slots.iter_mut().zip(recipe.slots.iter()) {
            *dst = sanitize_f32(src, 0.0).max(0.0);
        }
        Self {
            slots,
            water: sanitize_f32(recipe.water, 0.65).clamp(0.0, 1.0),
            load: sanitize_f32(recipe.load, 0.72).clamp(0.0, 1.0),
        }
    }
}

impl From<SampledRecipeResult> for AvppSampledRecipeC {
    fn from(sampled: SampledRecipeResult) -> Self {
        let [r, g, b] = linear_p3_encode_transfer(sampled.preview_p3);
        Self {
            recipe: AvppRecipeC::from(sampled.recipe),
            preview_r: r,
            preview_g: g,
            preview_b: b,
            perceptual_delta: sanitize_f32(sampled.perceptual_delta, 0.0).max(0.0),
            exact_wet_sample: sampled.exact_wet_sample,
            used_custom_fallback: sampled.used_custom_fallback,
            _pad: [0; 2],
        }
    }
}

// ---- Sanitization, string/path decoding, and sample helpers ----

#[inline]
pub(crate) fn sanitize_f32(value: f32, fallback: f32) -> f32 {
    if value.is_finite() {
        value
    } else {
        fallback
    }
}

#[inline]
pub(crate) fn sanitize_f64(value: f64, fallback: f64) -> f64 {
    if value.is_finite() {
        value
    } else {
        fallback
    }
}

#[inline]
fn decode_srgb_transfer_channel(value: f32) -> f32 {
    let x = sanitize_f32(value, 0.0).clamp(0.0, 1.0);
    if x <= 0.04045 {
        x / 12.92
    } else {
        ((x + 0.055) / 1.055).powf(2.4)
    }
}

#[inline]
pub(crate) fn decode_p3_transfer_to_linear(r: f32, g: f32, b: f32) -> ColorP3 {
    ColorP3 {
        r: decode_srgb_transfer_channel(r),
        g: decode_srgb_transfer_channel(g),
        b: decode_srgb_transfer_channel(b),
    }
}

pub(crate) fn write_utf8_fixed<const N: usize>(src: &str) -> [u8; N] {
    let mut buf = [0u8; N];
    if N <= 1 {
        return buf;
    }
    let max_bytes = N - 1;
    let mut end = src.len().min(max_bytes);
    while end > 0 && !src.is_char_boundary(end) {
        end -= 1;
    }
    buf[..end].copy_from_slice(&src.as_bytes()[..end]);
    buf[end] = 0;
    buf
}

/// Read an optional NUL-terminated C string into a UTF-8 `Cow<str>`.
///
/// # Safety
/// If `ptr` is non-null, it must point to a valid NUL-terminated C string that remains readable
/// for the lifetime `'a`.
pub(crate) unsafe fn read_c_str_lossy<'a>(ptr: *const c_char) -> Option<Cow<'a, str>> {
    if ptr.is_null() {
        return None;
    }
    // SAFETY: Caller guarantees `ptr` points to a valid NUL-terminated C string for `'a`.
    Some(unsafe { CStr::from_ptr(ptr) }.to_string_lossy())
}

/// Read a non-empty filesystem path from a NUL-terminated C string.
///
/// # Safety
/// If `ptr` is non-null, it must point to a valid NUL-terminated C string.
#[cfg(unix)]
pub(crate) unsafe fn read_c_path(ptr: *const c_char) -> Option<PathBuf> {
    use std::ffi::OsStr;
    use std::os::unix::ffi::OsStrExt;
    if ptr.is_null() {
        return None;
    }
    // SAFETY: Caller guarantees `ptr` points to a valid NUL-terminated C string.
    let bytes = unsafe { CStr::from_ptr(ptr) }.to_bytes();
    if bytes.is_empty() {
        return None;
    }
    Some(PathBuf::from(OsStr::from_bytes(bytes)))
}

/// Read a non-empty filesystem path from a NUL-terminated C string.
///
/// # Safety
/// If `ptr` is non-null, it must point to a valid NUL-terminated C string.
#[cfg(not(unix))]
pub(crate) unsafe fn read_c_path(ptr: *const c_char) -> Option<PathBuf> {
    // SAFETY: Caller guarantees `ptr` is null or points to a valid NUL-terminated C string.
    let s = unsafe { read_c_str_lossy(ptr) }?;
    if s.is_empty() {
        return None;
    }
    Some(PathBuf::from(s.as_ref()))
}

#[inline]
pub(crate) fn stroke_sample_from_c(s: &StrokeSampleC) -> Option<StrokeSample> {
    if !s.x.is_finite() || !s.y.is_finite() {
        return None;
    }
    let phase = AvppStrokePhase::try_from(s.phase).ok()?;
    let pointer_kind = AvppPointerKind::try_from(s.pointer_kind).ok()?;
    Some(StrokeSample {
        x: s.x,
        y: s.y,
        pressure: sanitize_f32(s.pressure, 0.0).clamp(0.0, 1.0),
        altitude: sanitize_f32(s.altitude, core::f32::consts::FRAC_PI_2)
            .clamp(0.0, core::f32::consts::FRAC_PI_2),
        azimuth: sanitize_f32(s.azimuth, 0.0),
        barrel_rotation: sanitize_f32(s.barrel_rotation, 0.0),
        time_sec: sanitize_f64(s.time_sec, 0.0),
        phase: StrokePhase::from(phase),
        pointer_kind: PointerKind::from(pointer_kind),
        buttons_mask: s.buttons_mask,
    })
}

pub(crate) fn default_dry_telemetry() -> EngineTelemetryC {
    EngineTelemetryC {
        wet_state: LayerWetState::Dry as u32,
        ..Default::default()
    }
}
