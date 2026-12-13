//! Time-lapse replay of the CoW undo history in an isolated headless engine.
//!
//! The open document is captured losslessly in memory (the same archive `save_avpp` writes), loaded
//! into a second, headless [`WatercolorEngine`] together with a clone of the undo stack, and the
//! replay engine is walked backwards one undo step at a time. Each state is rendered to an sRGB PNG
//! frame; frames are numbered chronologically (`frame_00000.png` is the oldest retained state, the
//! last frame is the current painting). The live engine, its layers, its composite and its undo /
//! redo stacks are never modified.

use std::path::{Path, PathBuf};

use crate::document::write_bytes_atomic;
use crate::export::encode_png_rgba8_srgb_bytes;
use crate::history::UndoHistory;
use crate::{EngineConfig, EngineError, WatercolorEngine};

/// Result of [`WatercolorEngine::export_timelapse_frames`].
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TimelapseReport {
    /// Frames written (`undo steps + 1`).
    pub frame_count: u32,
    pub width: u32,
    pub height: u32,
    /// `true` when the oldest steps were evicted by the undo RAM budget, so the film starts from
    /// the oldest retained state rather than the blank sheet.
    pub starts_mid_history: bool,
}

/// File name of frame `index` inside the output directory.
pub fn timelapse_frame_name(index: u32) -> String {
    format!("frame_{index:05}.png")
}

impl WatercolorEngine {
    /// Replay the undo history into chronological sRGB PNG frames in `out_dir` (created if needed).
    ///
    /// `max_side` bounds the longest frame side (the sheet aspect ratio is kept, sides are even so
    /// H.264 encoders accept them). `progress` receives `(frames_done, frames_total)` and may return
    /// `false` to cancel, which yields `EngineError::Io("cancelled")`.
    pub fn export_timelapse_frames<F>(
        &mut self,
        out_dir: &Path,
        max_side: u32,
        mut progress: F,
    ) -> Result<TimelapseReport, EngineError>
    where
        F: FnMut(u32, u32) -> bool,
    {
        std::fs::create_dir_all(out_dir)
            .map_err(|e| EngineError::Io(format!("cannot create time-lapse folder: {e}")))?;

        // Same finalisation as saving: pending dabs and staged async undo become real history.
        self.flush_pending_async_undo_blocking();
        let archive = self.capture_archive_data()?;
        self.flush_pending_async_undo_blocking();
        let steps = self.undo_history.cloned_undo_steps();
        let starts_mid_history = self.undo_history.evicted_steps() > 0;

        let (cw, ch) = (
            archive.manifest.width.max(1),
            archive.manifest.height.max(1),
        );
        let side = max_side.clamp(64, 4096) as f32;
        let scale = (side / cw.max(ch) as f32).min(1.0);
        let even = |v: f32| ((v.round() as u32).max(2)) & !1;
        let (fw, fh) = (even(cw as f32 * scale), even(ch as f32 * scale));

        let mut replay = WatercolorEngine::new_headless(EngineConfig {
            canvas_preset: archive.manifest.canvas_preset,
            surface_width: fw,
            surface_height: fh,
            scale_factor: 1.0,
            paper_seed: archive.manifest.support_seed,
        })?;
        replay.apply_archive_data(archive)?;
        replay.set_render_mode(crate::RenderMode::StudioPaper);
        replay.undo_history = UndoHistory::from_undo_steps(steps);

        let total = replay.undo_history.undo_len() as u32 + 1;
        let frame_path = |index: u32| -> PathBuf { out_dir.join(timelapse_frame_name(index)) };
        let mut index = total;
        let mut done = 0u32;
        loop {
            index -= 1;
            let rgba = replay.render_to_rgba8_srgb(fw, fh)?;
            let png = encode_png_rgba8_srgb_bytes(fw, fh, &rgba)?;
            write_bytes_atomic(&frame_path(index), &png)?;
            done += 1;
            if !progress(done, total) {
                return Err(EngineError::Io("cancelled".to_string()));
            }
            if index == 0 {
                break;
            }
            if !replay.undo() {
                return Err(EngineError::Io(format!(
                    "time-lapse replay could not undo step {index} of {total}"
                )));
            }
        }

        Ok(TimelapseReport {
            frame_count: total,
            width: fw,
            height: fh,
            starts_mid_history,
        })
    }
}
