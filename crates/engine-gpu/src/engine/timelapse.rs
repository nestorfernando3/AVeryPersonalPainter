//! Time-lapse replay of the CoW undo history in an isolated headless engine.
//!
//! Clones live GPU layers directly on the shared `wgpu::Device` via `copy_buffer_to_buffer`
//! (sharing compiled pipelines and immutable paper maps — zero Metal device init, zero shader
//! compilation, zero GPU->CPU->LZ4->CPU->GPU roundtrip!), walks `&self.undo_history` backwards
//! directly, and pipelines GPU frame rendering with concurrent background PNG encoding + atomic
//! writes. The live engine, its layers, its composite, and its undo/redo stacks are never modified.

use std::collections::HashMap;
use std::io::BufWriter;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex};

use engine_media::{create_pigment_table_buffer, MediumModule};
use engine_stroke::{StrokePipeline, StrokePipelineConfig};

use crate::document::write_atomic_no_fsync_with;
use crate::engine::LayerState;
use crate::export::encode_png_rgba8_srgb_to_writer_with_strips;
use crate::history::UndoHistory;
use crate::layer_stack::LayerStack;
use crate::stroke_undo::StrokeUndoRecorder;
use crate::{EngineConfig, EngineError, RenderMode, ViewportTransform, WatercolorEngine};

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
    /// Build an isolated headless replay engine sharing the parent's `wgpu::Device`, compiled
    /// pipelines, and immutable 1024² paper height/aux maps, cloning all live layer tile pools
    /// directly on the GPU via `copy_buffer_to_buffer` in a single command submission.
    ///
    /// Returns `None` only if a layer uses a custom non-watercolor `MediumModule`, letting the
    /// caller fall back seamlessly to archive-based replay.
    fn clone_for_timelapse_replay(&self, fw: u32, fh: u32) -> Option<Self> {
        let gpu = self.gpu.clone_headless();
        let mut enc = gpu
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("timelapse_clone_gpu_layers"),
            });

        // Fresh 16-slot pigment uniform buffer so pigment-set / custom-pigment undo steps on the
        // replay engine never mutate the live engine's buffer.
        let custom_slots = self.custom_gpu_slots();
        let gpu_slots = self.catalog.to_gpu_slot_table_with_custom(&custom_slots);
        let pigment_uniform_buffer =
            create_pigment_table_buffer(&gpu.device, &gpu.queue, &gpu_slots);

        // Fresh uniform+macro wrapper around immutable height/aux textures for live & cached supports.
        let mut support_cache = HashMap::with_capacity(self.support_cache.len().max(4));
        let support_gpu = Arc::new(self.support_gpu.clone_for_isolated_replay(
            &gpu.device,
            &gpu.queue,
            &mut enc,
        ));
        support_cache.insert(
            (self.support_kind, self.config.paper_seed),
            Arc::clone(&support_gpu),
        );
        for (&key, cached) in &self.support_cache {
            support_cache.entry(key).or_insert_with(|| {
                Arc::new(cached.clone_for_isolated_replay(&gpu.device, &gpu.queue, &mut enc))
            });
        }

        let mut cloned_layers = Vec::with_capacity(self.layers.len());
        for i in 0..self.layers.len() {
            let src = &self.layers[i];
            let medium = src.medium.clone_gpu(
                &gpu.device,
                &gpu.queue,
                &mut enc,
                Arc::clone(&support_gpu),
                Arc::clone(&pigment_uniform_buffer),
            )?;
            cloned_layers.push(LayerState {
                id: src.id,
                name: src.name.clone(),
                visible: src.visible,
                opacity: src.opacity,
                locked: src.locked,
                blend_mode: src.blend_mode,
                medium,
                last_used_epoch: src.last_used_epoch,
                custom_slots_dirty_mask: src.custom_slots_dirty_mask,
                paged_out: src.paged_out.clone(),
            });
        }
        gpu.queue.submit(Some(enc.finish()));

        let layers = LayerStack::try_from_vec(cloned_layers, self.layers.active_index()).ok()?;

        let compositor = self
            .compositor
            .new_sharing_pipelines(&gpu.device, &gpu.queue);
        let mut viewport_renderer = self.viewport_renderer.clone_unbound(&gpu.device);
        viewport_renderer.bind_composite(&gpu.device, compositor.composite_view());

        let config = EngineConfig {
            canvas_preset: self.config.canvas_preset,
            surface_width: fw,
            surface_height: fh,
            scale_factor: 1.0,
            paper_seed: self.config.paper_seed,
        };

        let mut replay = Self {
            config,
            brush: self.brush,
            viewport: ViewportTransform::default(),
            render_mode: RenderMode::StudioPaper,
            studio_theme: self.studio_theme,
            display_color_space: self.display_color_space,
            stroke_pipeline: StrokePipeline::new(StrokePipelineConfig::default()),
            pending_dabs: Vec::new(),
            gravity: self.gravity,
            symmetry: crate::StrokeSymmetry::Off,
            drying_paused: self.drying_paused,
            drying_speed: self.drying_speed,
            support_kind: self.support_kind,
            support_warmth: self.support_warmth,
            pigment_set: self.pigment_set,
            catalog: self.catalog.clone(),
            custom_pigments: self.custom_pigments.clone(),
            telemetry: self.telemetry,
            gpu,
            support_gpu,
            support_cache,
            pigment_uniform_buffer,
            pipelines: Arc::clone(&self.pipelines),
            preview_scratch: std::cell::RefCell::new(None),
            support_state_gen: self.support_state_gen,
            custom_pigment_gen: self.custom_pigment_gen,
            cached_recipe_preview_key: self.cached_recipe_preview_key,
            cached_recipe_preview_p3: self.cached_recipe_preview_p3,
            layers,
            next_layer_id: self.next_layer_id,
            layer_lru_epoch: self.layer_lru_epoch,
            inactive_layer_vram_budget_bytes: self.inactive_layer_vram_budget_bytes,
            max_vram_budget_bytes: self.max_vram_budget_bytes,
            layer_eviction_count: 0,
            layer_page_in_count: 0,
            mixing_tray: None,
            tray_render_dirty: false,
            cached_tray_rgba8: None,
            tray_snapshot_dirty: false,
            cached_tray_lz4: None,
            cached_tray_snapshot: None,
            tray_render_readback_count: 0,
            tray_snapshot_readback_count: 0,
            pending_tray_undo: None,
            undo_history: UndoHistory::new(0),
            stroke_undo: StrokeUndoRecorder::new(),
            wet_pigment_tiles: self.wet_pigment_tiles.clone(),
            compositor,
            viewport_renderer,
            offscreen_rgba8_scratch: None,
            surface_dirty: true,
            sim_accumulator: 0.0,
            last_layer_props_undo: None,
            last_support_undo: None,
            ema_fps: 120.0,
            ema_frame_ms: 0.0,
        };
        replay.rebuild_caches_and_recomposite();
        Some(replay)
    }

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

        // Finalize pending dabs & staged async undo so history matches the visible canvas.
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();
        let starts_mid_history = self.undo_history.evicted_steps() > 0;

        let (cw, ch) = self.active_layer().medium.tile_pool().canvas_dims();
        let cw = cw.max(1);
        let ch = ch.max(1);
        let side = max_side.clamp(64, 4096) as f32;
        let scale = (side / cw.max(ch) as f32).min(1.0);
        let even = |v: f32| ((v.round() as u32).max(2)) & !1;
        let (fw, fh) = (even(cw as f32 * scale), even(ch as f32 * scale));

        // Fast GPU-to-GPU clone sharing compiled pipelines & paper heightmaps (falls back to
        // archive roundtrip only for custom polymorphic mediums).
        let mut replay = if let Some(cloned) = self.clone_for_timelapse_replay(fw, fh) {
            cloned
        } else {
            let mut archive = self.capture_archive_data_internal(false)?;
            self.flush_pending_async_undo_blocking();
            archive.mixing_tray.tray_lz4.clear();
            let mut r = WatercolorEngine::new_headless(EngineConfig {
                canvas_preset: archive.manifest.canvas_preset,
                surface_width: fw,
                surface_height: fh,
                scale_factor: 1.0,
                paper_seed: archive.manifest.support_seed,
            })?;
            r.apply_archive_data(archive)?;
            r.set_render_mode(RenderMode::StudioPaper);
            r
        };

        let total = self.undo_history.undo_len() as u32 + 1;
        let mut steps_rev = self.undo_history.undo_steps_rev();
        let frame_bytes = (fw as usize) * (fh as usize) * 4;

        // Pipeline GPU render/undo on the main thread with up to 3 concurrent PNG8+file workers so
        // multiple frames encode and write while the next frame renders on the GPU.
        let worker_count: usize = if total >= 4 && fw.max(fh) >= 512 {
            3
        } else if total >= 2 && fw.max(fh) >= 512 {
            2
        } else {
            1
        };
        let strips_per_worker: usize = match worker_count {
            3 => 3,
            2 => 4,
            _ => 8,
        };
        let (job_tx, job_rx) = mpsc::sync_channel::<(PathBuf, Vec<u8>)>(worker_count + 1);
        let job_rx = Arc::new(Mutex::new(job_rx));
        let (recycle_tx, recycle_rx) = mpsc::channel::<Vec<u8>>();
        for _ in 0..(worker_count + 2) {
            let _ = recycle_tx.send(Vec::with_capacity(frame_bytes));
        }

        let cancelled = AtomicBool::new(false);
        let first_err: Mutex<Option<EngineError>> = Mutex::new(None);
        let cancel_ref = &cancelled;
        let err_ref = &first_err;

        let main_result = std::thread::scope(|scope| {
            let mut workers = Vec::with_capacity(worker_count);
            for _ in 0..worker_count {
                let rx = Arc::clone(&job_rx);
                let rec_tx = recycle_tx.clone();
                workers.push(scope.spawn(move || loop {
                    let job = {
                        let Ok(guard) = rx.lock() else {
                            break;
                        };
                        guard.recv()
                    };
                    let Ok((path, buf)) = job else {
                        break;
                    };
                    if cancel_ref.load(Ordering::Acquire) {
                        let _ = rec_tx.send(buf);
                        continue;
                    }
                    let res = write_atomic_no_fsync_with(&path, |file| {
                        let mut writer = BufWriter::with_capacity(256 * 1024, file);
                        encode_png_rgba8_srgb_to_writer_with_strips(
                            &mut writer,
                            fw,
                            fh,
                            &buf,
                            strips_per_worker,
                        )?;
                        writer.into_inner().map_err(|e| {
                            EngineError::Io(format!("time-lapse PNG flush failed: {e}"))
                        })
                    });
                    let _ = rec_tx.send(buf);
                    if let Err(err) = res {
                        let mut g = err_ref.lock().unwrap_or_else(|e| e.into_inner());
                        if g.is_none() {
                            *g = Some(err);
                        }
                        cancel_ref.store(true, Ordering::Release);
                    }
                }));
            }

            let mut index = total;
            let mut done = 0u32;
            let mut loop_res: Result<(), EngineError> = Ok(());
            loop {
                if cancel_ref.load(Ordering::Acquire) {
                    break;
                }
                index -= 1;
                let mut rgba_buf = recycle_rx
                    .try_recv()
                    .unwrap_or_else(|_| Vec::with_capacity(frame_bytes));
                if let Err(err) = replay.render_to_rgba8_srgb_into(fw, fh, &mut rgba_buf) {
                    loop_res = Err(err);
                    cancel_ref.store(true, Ordering::Release);
                    break;
                }
                let path = out_dir.join(timelapse_frame_name(index));
                if job_tx.send((path, rgba_buf)).is_err() {
                    break;
                }
                done += 1;
                if !progress(done, total) {
                    cancel_ref.store(true, Ordering::Release);
                    loop_res = Err(EngineError::Io("cancelled".to_string()));
                    break;
                }
                if index == 0 {
                    break;
                }
                let Some(step) = steps_rev.next() else {
                    loop_res = Err(EngineError::Io(format!(
                        "time-lapse replay missing undo step {index} of {total}"
                    )));
                    cancel_ref.store(true, Ordering::Release);
                    break;
                };
                if let Err(err) = replay.apply_undo_state_internal(
                    step.before_meta.as_ref(),
                    &step.before_tiles,
                    false,
                    true,
                ) {
                    loop_res = Err(EngineError::Io(format!(
                        "time-lapse replay could not undo step {index} of {total}: {err}"
                    )));
                    cancel_ref.store(true, Ordering::Release);
                    break;
                }
            }

            drop(job_tx);
            for w in workers {
                let _ = w.join();
            }
            loop_res
        });

        main_result?;
        if let Some(worker_err) = first_err.into_inner().ok().flatten() {
            return Err(worker_err);
        }

        Ok(TimelapseReport {
            frame_count: total,
            width: fw,
            height: fh,
            starts_mid_history,
        })
    }
}
