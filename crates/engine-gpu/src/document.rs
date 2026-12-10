//! Native `.avpp` single-file ZIP `STORE` + LZ4 document persistence and Display P3 / sRGB
//! PNG (8/16-bit with embedded Display P3 ICC) + JPEG export (ADR-0006 & Issue #12).
//! Phase A frozen public contract — Worker 3 (`v1-doc-history`) completes full atomic `.avpp`
//! serialization/deserialization, ICC-tagged PNG8/PNG16/JPEG export, perceptual OKLCh->sRGB
//! conversion, and thorough round-trip tests.

use std::path::Path;

use engine_core::ExportFormat;

use crate::snapshot::AvppArchiveData;
use crate::EngineError;

/// Save a complete AVeryPersonalPainter document atomically to a single `.avpp` ZIP `STORE` file.
pub fn save_avpp_atomic(path: &Path, archive: &AvppArchiveData) -> Result<(), EngineError> {
    let _ = (path, archive);
    Err(EngineError::Io(
        "save_avpp_atomic not yet implemented".to_string(),
    ))
}

/// Load a complete `.avpp` single-file document from disk.
pub fn load_avpp(path: &Path) -> Result<AvppArchiveData, EngineError> {
    let _ = path;
    Err(EngineError::Io("load_avpp not yet implemented".to_string()))
}

/// Export Linear Display P3 RGBA16F/f32 canvas pixels (`width * height * 4` linear f32)
/// to PNG (8/16-bit Display P3 with ICC or perceptual OKLCh->sRGB) or JPEG (Display P3 / sRGB).
pub fn export_linear_p3_image(
    path: &Path,
    width: u32,
    height: u32,
    linear_p3_rgba: &[f32],
    format: ExportFormat,
) -> Result<(), EngineError> {
    let _ = (path, width, height, linear_p3_rgba, format);
    Err(EngineError::Io(
        "export_linear_p3_image not yet implemented".to_string(),
    ))
}

/// Encode Display P3 RGBA8 pixels into a PNG byte buffer with embedded Display P3 ICC profile.
pub fn encode_png_rgba8_display_p3(
    width: u32,
    height: u32,
    rgba8_p3: &[u8],
) -> Result<Vec<u8>, EngineError> {
    let _ = (width, height, rgba8_p3);
    Ok(Vec::new())
}
