//! Native `.avpp` save/load (atomic save + transactional load) and Display P3 / sRGB image export.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::io::BufWriter;
use std::path::Path;
use std::sync::Arc;

use engine_core::{
    CustomPigmentEntry, ExportFormat, ProceduralColdPressSupport, SupportDescriptor,
    SUPPORT_TEXTURE_SIZE,
};
use engine_media::{
    CeramicMixingTray, MediumModule, SupportGpuResources, TileChannelKind, WatercolorSimParams,
    MIXING_TRAY_SIZE, TILE_FLAG_ACTIVE_WET,
};

use crate::document::write_atomic_with;
use crate::engine::stroke_undo::{conc_bank_lz4_has_nonzero_pigment, zero_conc_bank_lz4};
use crate::engine::LayerState;
use crate::export::{
    choose_ora_composite_op, derive_ora_filter_layer_rgba16be, encode_png_rgba16_srgb,
    encode_png_rgba8_srgb_bytes, mapped_f16_p3_to_srgb_rgb16, opaque_rgb16_to_rgba16be,
    ora_stack_xml, thumbnail_rgba8_from_rgb16, OraCompositeOp, OraExportReport, OraLayerEntry,
    OraZipWriter, ORA_THUMBNAIL_MAX_SIDE,
};
use crate::layer_stack::LayerStack;
use crate::snapshot::{
    AvppArchiveData, DocumentManifest, LayerTileArchive, MixingTraySnapshot, SnapshotChannel,
};
use crate::stroke_undo::{from_snapshot_channel, to_snapshot_channel};
use crate::{EngineError, WatercolorEngine};

impl WatercolorEngine {
    pub fn save_avpp(&mut self, path: &Path) -> Result<(), EngineError> {
        let archive = self.capture_archive_data()?;
        crate::document::save_avpp_atomic(path, &archive)
    }

    /// Capture the complete document (manifest, preview, tray, lossless layer tiles) in memory,
    /// exactly as [`Self::save_avpp`] would write it.
    pub(crate) fn capture_archive_data(&mut self) -> Result<AvppArchiveData, EngineError> {
        self.flush_pending_dabs_on_active();
        self.finalize_active_stroke_undo();
        self.commit_mixing_tray_stroke();

        let (cw, ch) = self.config.canvas_preset.dimensions();
        let max_dim = cw.max(ch).max(1) as f32;
        let preview_w = ((cw as f32 / max_dim) * 512.0).round().max(64.0) as u32;
        let preview_h = ((ch as f32 / max_dim) * 512.0).round().max(64.0) as u32;
        let preview_rgba8_p3 = {
            let mut eng = self.enter_studio_paper_guard();
            eng.composite_active_dirty_internal(true);
            eng.render_to_rgba8_display_p3(preview_w, preview_h)?
        };

        let custom_pigments: Vec<CustomPigmentEntry> = self
            .custom_pigments
            .iter()
            .filter_map(Clone::clone)
            .collect();

        let manifest = DocumentManifest {
            schema_version: crate::document::AVPP_SCHEMA_VERSION,
            app_version: env!("CARGO_PKG_VERSION").to_string(),
            canvas_preset: self.config.canvas_preset,
            width: cw,
            height: ch,
            px_per_mm: self.config.canvas_preset.px_per_mm(),
            support_kind: self.support_kind,
            support_warmth: self.support_warmth,
            support_seed: self.config.paper_seed,
            pigment_set: self.pigment_set,
            custom_pigments,
            active_layer_index: self.layers.active_index(),
            layers: self.layers.iter().map(LayerState::info).collect(),
        };

        let tray_lz4 = self.capture_tray_lz4_cached();
        let mixing_tray = MixingTraySnapshot {
            width: MIXING_TRAY_SIZE,
            height: MIXING_TRAY_SIZE,
            pigment_set: self.pigment_set,
            active_recipe: self.brush.recipe,
            tray_lz4,
        };

        let mut layer_archives = Vec::with_capacity(self.layers.len());
        for layer in &self.layers {
            let mut tiles = BTreeMap::new();
            if let Some(paged) = layer.paged_out.as_ref() {
                // Paginated inactive layers already hold lossless LZ4 tiles in RAM — zero GPU page-in needed!
                for ((ti, ch), lz4_bytes) in &paged.tiles_lz4 {
                    tiles.insert((*ti, to_snapshot_channel(*ch)), lz4_bytes.clone());
                }
            } else {
                let lz4_tiles = layer
                    .medium
                    .tile_pool()
                    .capture_layer_tile_lz4(&self.gpu.device, &self.gpu.queue);
                for ((ti, ch), lz4_bytes) in lz4_tiles {
                    tiles.insert((ti, to_snapshot_channel(ch)), lz4_bytes);
                }
            }
            layer_archives.push(LayerTileArchive {
                info: layer.info(),
                tiles,
            });
        }

        let archive = AvppArchiveData {
            manifest,
            preview_width: preview_w,
            preview_height: preview_h,
            preview_rgba8_p3,
            mixing_tray,
            layer_archives,
        };
        Ok(archive)
    }

    /// Transactionally load an `.avpp` document from `path`.
    ///
    /// Decodes and validates the entire archive, custom pigments, mixing tray LZ4 buffer, and all
    /// sparse layer tile pools into local temporaries FIRST, and ONLY swaps into `self` once every
    /// fallible step succeeds. On any error, the previously open document, layers, tray, and undo
    /// history remain completely intact and renderable.
    pub fn load_avpp(&mut self, path: &Path) -> Result<(), EngineError> {
        let archive = crate::document::load_avpp_for_engine(path)?;
        self.apply_archive_data(archive)
    }

    /// Transactionally replace the open document with an already decoded archive.
    pub(crate) fn apply_archive_data(
        &mut self,
        archive: AvppArchiveData,
    ) -> Result<(), EngineError> {
        let m = &archive.manifest;

        // 1. Strictly validate custom `+` pigments (slots 14..=15) without mutating `self`.
        let mut new_custom_pigments: [Option<CustomPigmentEntry>; 2] = [None, None];
        for cp in &m.custom_pigments {
            let idx = match cp.slot {
                crate::document::CUSTOM_PIGMENT_SLOT_MIN => 0usize,
                crate::document::CUSTOM_PIGMENT_SLOT_MAX => 1usize,
                other => {
                    return Err(EngineError::Io(format!(
                        "invalid custom pigment slot {other} in .avpp manifest (expected 14 or 15)"
                    )));
                }
            };
            if new_custom_pigments[idx].is_some() {
                return Err(EngineError::Io(format!(
                    "duplicate custom pigment slot {} in .avpp manifest",
                    cp.slot
                )));
            }
            new_custom_pigments[idx] = Some(cp.clone());
        }

        // 2. Decode & validate ceramic mixing tray LZ4 purely on CPU without touching GPU tray buffers.
        let decoded_tray = CeramicMixingTray::decode_lz4_snapshot(&archive.mixing_tray.tray_lz4)
            .map_err(EngineError::Io)?;

        // 3. Prepare local support GPU resources without mutating cached GPU uniforms yet.
        let (cw, ch) = m.canvas_preset.dimensions();
        let support_warmth = if m.support_warmth.is_finite() {
            m.support_warmth.clamp(0.0, 1.0)
        } else {
            m.support_kind.default_warmth()
        };
        let support_desc = SupportDescriptor::for_kind(
            m.support_kind,
            m.canvas_preset.px_per_mm(),
            support_warmth,
            m.support_seed,
        );
        let support_key = (m.support_kind, m.support_seed);
        let (new_support_gpu, support_was_cached) = if let Some(cached) =
            self.support_cache.get(&support_key)
        {
            (Arc::clone(cached), true)
        } else {
            let support_map =
                ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, support_desc.clone());
            let uploaded = Arc::new(SupportGpuResources::upload(
                &self.gpu.device,
                &self.gpu.queue,
                &support_map,
            ));
            (uploaded, false)
        };

        // 4. Build all restored layers and decompress/upload their LZ4 tiles into fresh local GPU pools.
        let load_sim_params = WatercolorSimParams {
            drying_rate: self.drying_speed,
            gravity: [self.gravity.x, self.gravity.y],
            paper_px_per_mm: m.canvas_preset.px_per_mm(),
            paper_seed: m.support_seed as u32,
            ..WatercolorSimParams::default()
        };
        let mut restored_layers = Vec::with_capacity(archive.layer_archives.len());
        let mut restored_wet_pigment_tiles: HashMap<u64, HashSet<u32>> = HashMap::new();
        let zero_bank_lz4 = zero_conc_bank_lz4();
        let mut max_id = 0u64;
        for la in &archive.layer_archives {
            max_id = max_id.max(la.info.id);
            let mut layer = self.create_layer_with_params(
                la.info.id,
                la.info.name.clone(),
                (cw, ch),
                Arc::clone(&new_support_gpu),
                load_sim_params,
                archive.mixing_tray.active_recipe,
            );
            layer.visible = la.info.visible;
            layer.opacity = if la.info.opacity.is_finite() {
                la.info.opacity.clamp(0.0, 1.0)
            } else {
                1.0
            };
            layer.locked = la.info.locked;
            layer.blend_mode = la.info.blend_mode;

            let has_bank3_tiles = la.tiles.keys().any(|&(_, ch)| {
                matches!(
                    ch,
                    SnapshotChannel::WetBank(3) | SnapshotChannel::SettledBank(3)
                )
            });
            let work: Vec<((u32, TileChannelKind), &[u8])> = la
                .tiles
                .iter()
                .map(|(&(ti, ch), v)| ((ti, from_snapshot_channel(ch)), v.as_slice()))
                .collect();
            layer
                .medium
                .tile_pool_mut()
                .restore_layer_tile_lz4(&self.gpu.device, &self.gpu.queue, &work)
                .map_err(EngineError::Io)?;
            if has_bank3_tiles {
                layer.custom_slots_dirty_mask = 0b11;
            }
            layer.medium.refresh_wet_state();
            // Reconstruct `wet_pigment_tiles` for active wet tiles that hold real non-zero
            // pigment (ignoring all-zero banks preallocated by `wet_entire_support`).
            let pool_entries = layer.medium.tile_pool().entries();
            let mut layer_pigment_tiles = HashSet::new();
            for (&(ti, ch), lz4) in &la.tiles {
                if !matches!(
                    ch,
                    SnapshotChannel::WetBank(_) | SnapshotChannel::SettledBank(_)
                ) {
                    continue;
                }
                if pool_entries
                    .get(ti as usize)
                    .is_some_and(|e| (e.flags & TILE_FLAG_ACTIVE_WET) != 0)
                    && conc_bank_lz4_has_nonzero_pigment(lz4, &zero_bank_lz4)
                {
                    layer_pigment_tiles.insert(ti);
                }
            }
            if !layer_pigment_tiles.is_empty() {
                restored_wet_pigment_tiles.insert(la.info.id, layer_pigment_tiles);
            }
            restored_layers.push(layer);
        }

        let new_layer_stack = LayerStack::try_from_vec(restored_layers, m.active_layer_index)
            .map_err(|e| EngineError::Io(format!("invalid restored layer stack: {e}")))?;

        // 5. Infallible transactional commit — every fallible operation has already succeeded!
        self.flush_pending_async_undo_blocking();
        self.config.canvas_preset = m.canvas_preset;
        self.config.paper_seed = m.support_seed;
        self.support_kind = m.support_kind;
        self.support_warmth = support_warmth;
        self.support_state_gen = self.support_state_gen.wrapping_add(1);
        if support_was_cached {
            new_support_gpu.write_descriptor_uniform(&self.gpu.queue, &support_desc);
        } else {
            if self.support_cache.len() >= 8 {
                self.support_cache.clear();
            }
            self.support_cache
                .insert(support_key, Arc::clone(&new_support_gpu));
        }
        self.support_gpu = new_support_gpu;

        self.pending_dabs.clear();
        self.stroke_pipeline.reset();
        self.stroke_undo.clear_active_stroke();
        self.wet_pigment_tiles = restored_wet_pigment_tiles;
        self.pending_tray_undo = None;
        self.undo_history.clear();
        self.sim_accumulator = 0.0;

        self.compositor.resize_canvas(&self.gpu.device, cw, ch);
        self.compositor
            .ensure_paper_macro_noise_seed(&self.gpu.queue, m.support_seed as u32);
        self.viewport_renderer
            .bind_composite(&self.gpu.device, self.compositor.composite_view());

        self.pigment_set = m.pigment_set;
        self.custom_pigments = new_custom_pigments;
        self.custom_pigment_gen = self.custom_pigment_gen.wrapping_add(1);
        self.upload_pigment_table();
        self.compositor
            .set_optical_state_generations(self.support_state_gen, self.custom_pigment_gen);

        match decoded_tray {
            Some(raw) => {
                if let Err(err) = self.mixing_tray.upload_raw_snapshot(&self.gpu.queue, &raw) {
                    log::error!("unexpected tray upload mismatch after decode: {err}");
                    self.mixing_tray.clear(&self.gpu.device, &self.gpu.queue);
                }
            }
            None => self.mixing_tray.clear(&self.gpu.device, &self.gpu.queue),
        }
        self.tray_render_dirty = true;
        self.tray_snapshot_dirty = true;
        self.cached_tray_rgba8 = None;
        self.cached_tray_lz4 = None;

        self.layers.replace(new_layer_stack);
        self.next_layer_id = max_id.saturating_add(1);
        let active_idx = self.layers.active_index();
        self.touch_layer(active_idx);
        self.sync_active_layer_controls();
        self.set_pigment_recipe(archive.mixing_tray.active_recipe);
        self.rebuild_caches_and_recomposite();
        self.enforce_inactive_layer_vram_budget();
        self.refresh_telemetry(self.target_sim_hz());
        Ok(())
    }

    pub fn export_image(&mut self, path: &Path, format: ExportFormat) -> Result<(), EngineError> {
        if format == ExportFormat::OpenRasterLayers {
            return self.export_openraster(path).map(|_| ());
        }
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();
        let mut eng = self.enter_studio_paper_guard();
        eng.composite_active_dirty_internal(true);
        eng.compositor.with_composite_f16_mapped(
            &eng.gpu.device,
            &eng.gpu.queue,
            |cw, ch, padded_bpr, bytes| {
                crate::export::export_rgba16f_p3_image(path, cw, ch, bytes, padded_bpr, format)
            },
        )
    }

    /// Export the document as a layered OpenRaster archive (ADR-0008).
    ///
    /// Each layer is rendered alone over the real paper and stored as the filter that reproduces
    /// that render under `svg:multiply` (or `svg:screen` for `ScreenLight` layers); the paper is the
    /// opaque base layer and `mergedimage.png` is the true physical composite. Layer visibility and
    /// `RenderMode` are toggled only transiently and restored before returning, so the open
    /// document, its undo history and its on-screen composite are left untouched.
    pub fn export_openraster(&mut self, path: &Path) -> Result<OraExportReport, EngineError> {
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();

        let original_visibility: Vec<bool> = (0..self.layers.len())
            .map(|i| self.layers[i].visible)
            .collect();
        let mut report = OraExportReport::default();
        let result = {
            let mut eng = self.enter_studio_paper_guard();
            eng.composite_active_dirty_internal(true);
            let res = write_atomic_with(path, |file| {
                let mut ora = OraZipWriter::new(BufWriter::with_capacity(256 * 1024, file))?;
                report = eng.write_openraster_entries(&mut ora, &original_visibility)?;
                let buf = ora.finish()?;
                buf.into_inner()
                    .map_err(|e| EngineError::Io(format!("ORA flush failed: {e}")))
            });

            // Restore the user's visibility before the render-mode guard drops so any
            // recomposite reflects the original visible stack.
            for (i, &visible) in original_visibility.iter().enumerate() {
                if let Some(layer) = eng.layers.get_mut(i) {
                    layer.visible = visible;
                }
            }
            res
        };
        self.rebuild_caches_and_recomposite();
        result?;
        Ok(report)
    }

    fn read_composite_srgb_rgb16(&mut self) -> Result<(u32, u32, Vec<u16>), EngineError> {
        self.compositor.with_composite_f16_mapped(
            &self.gpu.device,
            &self.gpu.queue,
            |cw, ch, padded_bpr, bytes| {
                Ok((
                    cw,
                    ch,
                    mapped_f16_p3_to_srgb_rgb16(cw, ch, bytes, padded_bpr)?,
                ))
            },
        )
    }

    /// Show the layers in `0..=upto` that are visible in `original` (plus `upto` itself when
    /// `force_upto`), hide everything else, and recomposite. `None` shows the bare paper.
    fn set_export_visibility(&mut self, original: &[bool], upto: Option<usize>, force_upto: bool) {
        for i in 0..self.layers.len() {
            let visible = match upto {
                Some(u) if i < u => original.get(i).copied().unwrap_or(true),
                Some(u) if i == u => force_upto || original.get(i).copied().unwrap_or(true),
                _ => false,
            };
            if let Some(layer) = self.layers.get_mut(i) {
                layer.visible = visible;
            }
        }
        self.rebuild_caches_and_recomposite();
    }

    fn write_openraster_entries<W: std::io::Write + std::io::Seek>(
        &mut self,
        ora: &mut OraZipWriter<W>,
        original_visibility: &[bool],
    ) -> Result<OraExportReport, EngineError> {
        let mut report = OraExportReport::default();

        // 1. True physical composite (document state as the user sees it).
        let (w, h, merged) = self.read_composite_srgb_rgb16()?;
        ora.add(
            "mergedimage.png",
            &encode_png_rgba16_srgb(w, h, &opaque_rgb16_to_rgba16be(&merged))?,
        )?;
        let (tw, th, thumb) = thumbnail_rgba8_from_rgb16(w, h, &merged, ORA_THUMBNAIL_MAX_SIDE);
        ora.add(
            "Thumbnails/thumbnail.png",
            &encode_png_rgba8_srgb_bytes(tw, th, &thumb)?,
        )?;
        drop(merged);

        // 2. Bare paper: the opaque base and the first backdrop.
        self.set_export_visibility(original_visibility, None, false);
        let (_, _, mut backdrop) = self.read_composite_srgb_rgb16()?;
        ora.add(
            "data/paper.png",
            &encode_png_rgba16_srgb(w, h, &opaque_rgb16_to_rgba16be(&backdrop))?,
        )?;

        // 3. Each layer as the change it makes over the visible stack below it, bottom to top.
        //    Telescoping makes the recomposition of the visible stack exact up to quantization.
        let mut entries = Vec::with_capacity(self.layers.len() + 1);
        entries.push(OraLayerEntry {
            name: "Paper".to_string(),
            src: "data/paper.png".to_string(),
            visible: true,
            op: OraCompositeOp::SrcOver,
            locked: true,
        });
        for i in 0..self.layers.len() {
            let (name, id) = {
                let layer = &self.layers[i];
                (layer.name.clone(), layer.id)
            };
            let visible = original_visibility.get(i).copied().unwrap_or(true);
            self.set_export_visibility(original_visibility, Some(i), true);
            let (_, _, target) = self.read_composite_srgb_rgb16()?;
            let op = choose_ora_composite_op(&backdrop, &target);
            let (rgba16, clipped) = derive_ora_filter_layer_rgba16be(w, h, &backdrop, &target, op)?;
            let src = format!("data/layer_{i:03}_{id}.png");
            ora.add(&src, &encode_png_rgba16_srgb(w, h, &rgba16)?)?;
            report.clipped_pixels += clipped;
            report.layer_count += 1;
            entries.push(OraLayerEntry {
                name,
                src,
                visible,
                op,
                locked: false,
            });
            if visible {
                backdrop = target;
            }
        }

        entries.reverse();
        ora.add("stack.xml", ora_stack_xml(w, h, &entries).as_bytes())?;
        Ok(report)
    }
}
