//! Physical spectral eyedropper sampling across active wet/settled and dried multi-layer stacks,
//! plus custom pigment slot 14/15 baking & GPU uniform table management.

use engine_core::{
    kubelka_compose_layers, nnls_match_pigments, recipe_preview_p3, saunderson_apply,
    saunderson_inverse, saunderson_k2_for_water, ColorP3, CustomOpacityLevel, CustomPigmentEntry,
    LayerBlendMode, PigmentGpuData, PigmentRecipe, SampledRecipeResult, Spectral8, SpectralPair,
    MAX_PIGMENT_SLOTS, MAX_SLOT_BANKS, TILE_SIZE,
};
use engine_media::tile_pool::{unpack_f16x2, PixelPhysicalReadback};
use engine_media::{write_pigment_table_buffer, MediumModule, TileChannelKind};

use crate::compositor;
use crate::engine::PagedLayerArchive;
use crate::gpu_context::read_buffer_blocking;
use crate::snapshot::MAX_SNAPSHOT_TILE_BYTES;
use crate::{EngineError, WatercolorEngine};

/// Decode ONLY the single pixel `(lx, ly)` of `tile_idx` directly from a paginated layer's LZ4
/// CPU archive without hydrating or evicting the entire layer into GPU VRAM.
fn sample_paged_layer_pixel_cpu(
    paged: &PagedLayerArchive,
    tile_idx: u32,
    lx: u32,
    ly: u32,
    scratch: &mut Vec<u8>,
) -> Option<PixelPhysicalReadback> {
    if paged.non_empty_tiles.binary_search(&tile_idx).is_err() {
        return None;
    }
    let pix_off = (ly * TILE_SIZE + lx) as usize;
    let mut out = PixelPhysicalReadback {
        dry_t: [1.0; 8],
        ..Default::default()
    };
    let mut any_channel = false;

    for ((ti, ch), lz4) in &paged.tiles_lz4 {
        if *ti != tile_idx {
            continue;
        }
        let needed_ch = matches!(
            ch,
            TileChannelKind::DryRt | TileChannelKind::WetBank(_) | TileChannelKind::SettledBank(_)
        );
        if !needed_ch || lz4.len() < 4 {
            continue;
        }
        let expected = ch.raw_byte_len();
        let declared = u32::from_le_bytes([lz4[0], lz4[1], lz4[2], lz4[3]]) as usize;
        if declared != expected || expected > MAX_SNAPSHOT_TILE_BYTES {
            continue;
        }
        if scratch.len() < expected {
            scratch.resize(expected, 0);
        }
        let Ok(written) = lz4_flex::block::decompress_into(&lz4[4..], &mut scratch[..expected])
        else {
            continue;
        };
        if written != expected {
            continue;
        }
        match *ch {
            TileChannelKind::DryRt => {
                let byte_off = pix_off * 32;
                let words: &[u32] = bytemuck::cast_slice(&scratch[byte_off..byte_off + 32]);
                out.has_dry_rt = true;
                for i in 0..4 {
                    let [a, b] = unpack_f16x2(words[i]);
                    out.dry_r[i * 2] = a.clamp(0.0, 1.0);
                    out.dry_r[i * 2 + 1] = b.clamp(0.0, 1.0);
                }
                for i in 0..4 {
                    let [a, b] = unpack_f16x2(words[4 + i]);
                    out.dry_t[i * 2] = a.clamp(0.0, 1.0);
                    out.dry_t[i * 2 + 1] = b.clamp(0.0, 1.0);
                }
                any_channel = true;
            }
            TileChannelKind::WetBank(bank) => {
                let b = usize::from(bank);
                if b < MAX_SLOT_BANKS {
                    let byte_off = pix_off * 8;
                    let words: &[u32] = bytemuck::cast_slice(&scratch[byte_off..byte_off + 8]);
                    let [c0, c1] = unpack_f16x2(words[0]);
                    let [c2, c3] = unpack_f16x2(words[1]);
                    out.wet_conc[b * 4] = c0.max(0.0);
                    out.wet_conc[b * 4 + 1] = c1.max(0.0);
                    out.wet_conc[b * 4 + 2] = c2.max(0.0);
                    out.wet_conc[b * 4 + 3] = c3.max(0.0);
                    any_channel = true;
                }
            }
            TileChannelKind::SettledBank(bank) => {
                let b = usize::from(bank);
                if b < MAX_SLOT_BANKS {
                    let byte_off = pix_off * 8;
                    let words: &[u32] = bytemuck::cast_slice(&scratch[byte_off..byte_off + 8]);
                    let [c0, c1] = unpack_f16x2(words[0]);
                    let [c2, c3] = unpack_f16x2(words[1]);
                    out.settled_conc[b * 4] = c0.max(0.0);
                    out.settled_conc[b * 4 + 1] = c1.max(0.0);
                    out.settled_conc[b * 4 + 2] = c2.max(0.0);
                    out.settled_conc[b * 4 + 3] = c3.max(0.0);
                    any_channel = true;
                }
            }
            _ => {}
        }
    }

    any_channel.then_some(out)
}

impl WatercolorEngine {
    pub(crate) fn custom_gpu_slots(&self) -> [PigmentGpuData; 2] {
        [
            self.custom_pigments[0]
                .as_ref()
                .map(CustomPigmentEntry::to_gpu_data)
                .unwrap_or_default(),
            self.custom_pigments[1]
                .as_ref()
                .map(CustomPigmentEntry::to_gpu_data)
                .unwrap_or_default(),
        ]
    }

    /// Linear Display P3 preview of arbitrary `recipes` using the exact same 8-band Kubelka-Munk
    /// model (catalog + custom slots `14`/`15` + active paper reflectance) as the telemetry
    /// `active_recipe_p3`, so UI palettes can show precisely what the brush will paint.
    pub fn preview_recipes_p3(&self, recipes: &[PigmentRecipe], out: &mut [ColorP3]) {
        let custom = self.custom_gpu_slots();
        let paper = self.support_gpu.descriptor().paper_reflectance;
        for (dst, recipe) in out.iter_mut().zip(recipes.iter()) {
            *dst = recipe_preview_p3(recipe, &self.catalog, &custom, &paper);
        }
    }

    pub(crate) fn upload_pigment_table(&self) {
        let custom = self.custom_gpu_slots();
        let table = self.catalog.to_gpu_slot_table_with_custom(&custom);
        write_pigment_table_buffer(&self.gpu.queue, &self.pigment_uniform_buffer, &table);
    }

    /// Bake any painted wet/settled Bank 3 tiles referencing custom slot `target_slot` (14 or 15)
    /// into `dry_RT` across ALL layers (transparently paging in paginated layers when needed)
    /// BEFORE `pigment_uniform_buffer` is overwritten with the new custom pigment K/S!
    pub(crate) fn bake_custom_pigment_slot_across_all_layers(&mut self, target_slot: usize) {
        let slot_bit = 1u8 << target_slot.saturating_sub(14).min(1);
        let mut layers_to_bake = Vec::new();
        for (idx, layer) in self.layers.iter().enumerate() {
            let dirty = (layer.custom_slots_dirty_mask & slot_bit) != 0;
            if dirty && layer.has_bank3_wet_or_settled() {
                layers_to_bake.push((idx, layer.is_paged_out()));
            }
        }
        if layers_to_bake.is_empty() {
            return;
        }
        for (idx, was_paged_out) in layers_to_bake {
            if let Err(err) = self.ensure_layer_resident(idx) {
                self.record_gpu_error(format!(
                    "failed to page in layer {idx} before baking custom slot {target_slot}: {err}"
                ));
                continue;
            }
            self.layers[idx]
                .medium
                .consolidate_settled_into_dry_rt(&self.gpu.device, &self.gpu.queue);
            self.layers[idx].custom_slots_dirty_mask = 0;
            self.compositor.bump_dry_rt_gen();
            if was_paged_out && idx != self.layers.active_index() {
                let _ = self.page_out_layer(idx);
            }
        }
        self.sync_active_layer_controls();
    }

    pub fn set_custom_pigment(
        &mut self,
        slot: usize,
        color_p3: ColorP3,
        opacity: CustomOpacityLevel,
        name: &str,
    ) -> Result<PigmentGpuData, EngineError> {
        let target_slot = if slot >= 15 { 15 } else { 14 };
        // Flush pending work and bake any existing painted tiles referencing `target_slot` into
        // `dry_RT` across ALL layers (including paginated layers!) BEFORE redefining the global
        // custom K/S slot so existing strokes on any layer are NEVER recolored!
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();
        self.bake_custom_pigment_slot_across_all_layers(target_slot);

        let (k, s) = engine_core::upsample_p3_to_pigment_ks(color_p3, opacity);
        let clean_name = if name.trim().is_empty() {
            if target_slot == 14 {
                "Personalizado 1".to_string()
            } else {
                "Personalizado 2".to_string()
            }
        } else {
            name.trim().to_string()
        };
        let entry = CustomPigmentEntry {
            slot: target_slot as u32,
            name: clean_name,
            k,
            s,
            opacity,
            preview_p3: color_p3,
        };
        let gpu_data = entry.to_gpu_data();
        self.custom_pigments[target_slot - 14] = Some(entry);
        self.custom_pigment_gen = self.custom_pigment_gen.wrapping_add(1);
        self.upload_pigment_table();
        self.tray_render_dirty = true;
        self.compositor
            .set_optical_state_generations(self.support_state_gen, self.custom_pigment_gen);

        // Automatically load the newly created custom pigment into the active brush recipe!
        let recipe =
            PigmentRecipe::single_slot(target_slot, self.brush.water, self.brush.load.max(0.65));
        self.set_pigment_recipe(recipe);
        // Invalidate & rebuild ALL layer caches (below, above, and active), not just active layer!
        self.rebuild_caches_and_recomposite();
        self.enforce_inactive_layer_vram_budget();
        self.refresh_telemetry(self.target_sim_hz());
        Ok(gpu_data)
    }

    pub fn sample_canvas_physical(&mut self, x: f32, y: f32) -> SampledRecipeResult {
        self.flush_pending_dabs_on_active();
        let (cw, ch) = self.active_layer().medium.tile_pool().canvas_dims();
        let px = if x.is_finite() {
            (x.floor() as i32).clamp(0, cw.saturating_sub(1) as i32) as u32
        } else {
            cw / 2
        };
        let py = if y.is_finite() {
            (y.floor() as i32).clamp(0, ch.saturating_sub(1) as i32) as u32
        } else {
            ch / 2
        };

        let paper_refl = self.support_gpu.descriptor().paper_reflectance;
        let custom_slots = self.custom_gpu_slots();

        // 1. Check active layer first for exact wet or liftable settled pigment concentrations!
        let active_read = self.active_layer().medium.tile_pool().read_pixel_physical(
            &self.gpu.device,
            &self.gpu.queue,
            px,
            py,
        );
        let mut combined_conc = [0.0f32; MAX_PIGMENT_SLOTS];
        let mut conc_sum = 0.0f32;
        for i in 0..MAX_PIGMENT_SLOTS {
            let v = active_read.wet_conc[i] + active_read.settled_conc[i];
            combined_conc[i] = v;
            conc_sum += v;
        }
        // Only treat as exact wet sample if there is significant wet/settled pigment and no heavy dry layer obscuring it,
        // OR if active wet fluid is present!
        if conc_sum > 0.02 && (!active_read.has_dry_rt || active_read.free_water > 0.01) {
            let mut slots = [0.0f32; MAX_PIGMENT_SLOTS];
            for (dst, &v) in slots.iter_mut().zip(combined_conc.iter()) {
                *dst = v / conc_sum;
            }
            let recipe = PigmentRecipe {
                slots,
                water: (active_read.free_water * 0.85 + active_read.cap_water * 0.45)
                    .clamp(0.35, 0.95),
                load: (conc_sum / 1.1).clamp(0.25, 0.98),
            };
            let preview_p3 = recipe_preview_p3(&recipe, &self.catalog, &custom_slots, &paper_refl);
            self.set_pigment_recipe(recipe);
            return SampledRecipeResult {
                recipe,
                preview_p3,
                exact_wet_sample: true,
                used_custom_fallback: false,
                perceptual_delta: 0.0,
                fallback_ks: None,
            };
        }

        // 2. Otherwise compose 8-band dried reflectance across all visible layers and run CPU NNLS (< 0.2 ms)!
        //    - Reuse `active_read` (no redundant second readback of the active layer).
        //    - Batch all other visible resident layers into ONE encoder + ONE tiny staging buffer + ONE `device.poll`.
        //    - Decode paginated layers' single target tile directly on CPU (zero VRAM spike or eviction!).
        let mut stack = SpectralPair::CLEAR;
        let mut any_paint = false;
        let (gw, _) = self.active_layer().medium.tile_pool().grid_dims();
        let sample_tile_idx = (py / TILE_SIZE) * gw + (px / TILE_SIZE);
        let lx = px % TILE_SIZE;
        let ly = py % TILE_SIZE;
        let pix_off_in_tile = (ly * TILE_SIZE + lx) as u64;
        let active_idx = self.layers.active_index();
        let layer_count = self.layers.len();

        let mut layer_reads: Vec<Option<PixelPhysicalReadback>> = vec![None; layer_count];
        if self.layers[active_idx].visible && self.layers[active_idx].opacity > 0.001 {
            layer_reads[active_idx] = Some(active_read);
        }

        // Layout per batched resident layer: 96 bytes
        //   0..32:  wet_conc[0..4] (4 * 8 B)
        //  32..64:  settled[0..4]  (4 * 8 B)
        //  64..96:  dry_rt         (32 B)
        const BATCH_LAYER_STRIDE: u64 = 96;
        struct BatchedResidentLayer {
            layer_idx: usize,
            slot_offset: u64,
            has_dry_rt: bool,
            wet_mask: u8,
            settled_mask: u8,
        }
        let mut batched_resident: Vec<BatchedResidentLayer> = Vec::new();
        let mut paged_scratch: Vec<u8> = Vec::new();

        for layer_idx in 0..layer_count {
            if layer_idx == active_idx {
                continue;
            }
            let layer = &self.layers[layer_idx];
            if !layer.visible || layer.opacity <= 0.001 {
                continue;
            }
            if let Some(paged) = layer.paged_out.as_ref() {
                layer_reads[layer_idx] = sample_paged_layer_pixel_cpu(
                    paged,
                    sample_tile_idx,
                    lx,
                    ly,
                    &mut paged_scratch,
                );
                continue;
            }
            let pool = layer.medium.tile_pool();
            let has_dry_rt = pool
                .locate_channel_buffer(sample_tile_idx, TileChannelKind::DryRt)
                .is_some();
            let mut wet_mask = 0u8;
            let mut settled_mask = 0u8;
            for b in 0..MAX_SLOT_BANKS {
                if pool
                    .locate_channel_buffer(sample_tile_idx, TileChannelKind::WetBank(b as u8))
                    .is_some()
                {
                    wet_mask |= 1u8 << b;
                }
                if pool
                    .locate_channel_buffer(sample_tile_idx, TileChannelKind::SettledBank(b as u8))
                    .is_some()
                {
                    settled_mask |= 1u8 << b;
                }
            }
            if has_dry_rt || wet_mask != 0 || settled_mask != 0 {
                let slot_offset = (batched_resident.len() as u64) * BATCH_LAYER_STRIDE;
                batched_resident.push(BatchedResidentLayer {
                    layer_idx,
                    slot_offset,
                    has_dry_rt,
                    wet_mask,
                    settled_mask,
                });
            }
        }

        if !batched_resident.is_empty() {
            let total_bytes = (batched_resident.len() as u64) * BATCH_LAYER_STRIDE;
            let staging = self.gpu.device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("sample_canvas_physical_batched"),
                size: total_bytes,
                usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
                mapped_at_creation: false,
            });
            let mut enc = self
                .gpu
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("sample_canvas_physical_batched"),
                });
            for item in &batched_resident {
                let pool = self.layers[item.layer_idx].medium.tile_pool();
                for b in 0..MAX_SLOT_BANKS {
                    if (item.wet_mask & (1u8 << b)) != 0 {
                        if let Some((buf, base, _)) = pool.locate_channel_buffer(
                            sample_tile_idx,
                            TileChannelKind::WetBank(b as u8),
                        ) {
                            enc.copy_buffer_to_buffer(
                                buf,
                                base + pix_off_in_tile * 8,
                                &staging,
                                item.slot_offset + (b as u64) * 8,
                                8,
                            );
                        }
                    }
                    if (item.settled_mask & (1u8 << b)) != 0 {
                        if let Some((buf, base, _)) = pool.locate_channel_buffer(
                            sample_tile_idx,
                            TileChannelKind::SettledBank(b as u8),
                        ) {
                            enc.copy_buffer_to_buffer(
                                buf,
                                base + pix_off_in_tile * 8,
                                &staging,
                                item.slot_offset + 32 + (b as u64) * 8,
                                8,
                            );
                        }
                    }
                }
                if item.has_dry_rt {
                    if let Some((buf, base, _)) =
                        pool.locate_channel_buffer(sample_tile_idx, TileChannelKind::DryRt)
                    {
                        enc.copy_buffer_to_buffer(
                            buf,
                            base + pix_off_in_tile * 32,
                            &staging,
                            item.slot_offset + 64,
                            32,
                        );
                    }
                }
            }
            self.gpu.queue.submit(Some(enc.finish()));
            let _ = read_buffer_blocking(
                &self.gpu.device,
                &staging,
                "sample_canvas_physical_batched",
                |mapped| {
                    let words: &[u32] = bytemuck::cast_slice(mapped);
                    for item in &batched_resident {
                        let base_word = (item.slot_offset / 4) as usize;
                        let mut out = PixelPhysicalReadback {
                            dry_t: [1.0; 8],
                            ..Default::default()
                        };
                        for b in 0..MAX_SLOT_BANKS {
                            if (item.wet_mask & (1u8 << b)) != 0 {
                                let w = base_word + b * 2;
                                let [c0, c1] = unpack_f16x2(words[w]);
                                let [c2, c3] = unpack_f16x2(words[w + 1]);
                                out.wet_conc[b * 4] = c0.max(0.0);
                                out.wet_conc[b * 4 + 1] = c1.max(0.0);
                                out.wet_conc[b * 4 + 2] = c2.max(0.0);
                                out.wet_conc[b * 4 + 3] = c3.max(0.0);
                            }
                            if (item.settled_mask & (1u8 << b)) != 0 {
                                let w = base_word + 8 + b * 2;
                                let [c0, c1] = unpack_f16x2(words[w]);
                                let [c2, c3] = unpack_f16x2(words[w + 1]);
                                out.settled_conc[b * 4] = c0.max(0.0);
                                out.settled_conc[b * 4 + 1] = c1.max(0.0);
                                out.settled_conc[b * 4 + 2] = c2.max(0.0);
                                out.settled_conc[b * 4 + 3] = c3.max(0.0);
                            }
                        }
                        if item.has_dry_rt {
                            out.has_dry_rt = true;
                            let w = base_word + 16;
                            for i in 0..4 {
                                let [a, b] = unpack_f16x2(words[w + i]);
                                out.dry_r[i * 2] = a.clamp(0.0, 1.0);
                                out.dry_r[i * 2 + 1] = b.clamp(0.0, 1.0);
                            }
                            for i in 0..4 {
                                let [a, b] = unpack_f16x2(words[w + 4 + i]);
                                out.dry_t[i * 2] = a.clamp(0.0, 1.0);
                                out.dry_t[i * 2 + 1] = b.clamp(0.0, 1.0);
                            }
                        }
                        layer_reads[item.layer_idx] = Some(out);
                    }
                    Ok(())
                },
            );
        }

        let gpu_table = self.catalog.to_gpu_slot_table_with_custom(&custom_slots);
        for (layer_idx, read_opt) in layer_reads.into_iter().enumerate() {
            let Some(r) = read_opt else {
                continue;
            };
            let layer = &self.layers[layer_idx];
            let mut layer_pair = SpectralPair::CLEAR;
            if r.has_dry_rt {
                layer_pair = SpectralPair {
                    r: Spectral8::new(r.dry_r),
                    t: Spectral8::new(r.dry_t),
                };
                any_paint = true;
            }
            let mut k_sum = [0.0f32; 8];
            let mut s_sum = [0.0f32; 8];
            let mut w_tot = 0.0f32;
            for i in 0..MAX_PIGMENT_SLOTS {
                let c = r.wet_conc[i] + r.settled_conc[i];
                if c > 1e-5 {
                    w_tot += c;
                    for b in 0..8 {
                        k_sum[b] += c * gpu_table[i].k[b];
                        s_sum[b] += c * gpu_table[i].s[b];
                    }
                }
            }
            if w_tot > 1e-4 {
                let ws_pair = engine_core::kubelka_munk_layer(
                    &Spectral8::new(k_sum),
                    &Spectral8::new(s_sum),
                    1.0,
                );
                layer_pair = kubelka_compose_layers(&layer_pair, &ws_pair);
                any_paint = true;
            }
            if layer.opacity < 0.999 {
                layer_pair = compositor::scale_spectral_pair_ks_cpu(&layer_pair, layer.opacity);
            }
            stack = match layer.blend_mode {
                LayerBlendMode::Normal => kubelka_compose_layers(&stack, &layer_pair),
                // Artistic blend mode (non-KM): deepened glaze multiplication.
                LayerBlendMode::MultiplyGlaze => {
                    let mut glaze = layer_pair;
                    for b in 0..8 {
                        glaze.r.bands[b] = (glaze.r.bands[b] * 0.12).clamp(0.0, 0.9999);
                        glaze.t.bands[b] = (glaze.t.bands[b] * glaze.t.bands[b]).clamp(0.0, 1.0);
                    }
                    kubelka_compose_layers(&stack, &glaze)
                }
                // Artistic blend mode (non-KM): luminous screen highlight lift.
                LayerBlendMode::ScreenLight => {
                    let top_cov = (0..8)
                        .map(|b| {
                            (1.0 - layer_pair.t.bands[b] + layer_pair.r.bands[b]).clamp(0.0, 1.0)
                        })
                        .fold(0.0f32, f32::max);
                    if top_cov < 1e-5 {
                        stack
                    } else {
                        let mut r_out = [0.0f32; 8];
                        let mut t_out = [0.0f32; 8];
                        for b in 0..8 {
                            let rb = stack.r.bands[b].clamp(0.0, 0.96);
                            let tb = stack.t.bands[b].clamp(0.0, 1.0);
                            let rt = layer_pair.r.bands[b].clamp(0.0, 0.96);
                            let tt = layer_pair.t.bands[b].clamp(0.0, 1.0);
                            let illum = (rt + tt * tt * 0.95).clamp(0.0, 1.0);
                            let src = rt.max(illum * top_cov).clamp(0.0, 0.96);
                            let ro = (1.0 - (1.0 - rb) * (1.0 - 0.85 * src)).clamp(0.0, 0.96);
                            r_out[b] = ro;
                            t_out[b] = tb.min(1.0 - ro).clamp(0.0, 1.0);
                        }
                        SpectralPair {
                            r: Spectral8::new(r_out),
                            t: Spectral8::new(t_out),
                        }
                    }
                }
            };
        }

        if !any_paint {
            // Bare paper sampled -> return current brush recipe unchanged without fallback noise.
            let preview_p3 = recipe_preview_p3(
                &self.brush.recipe,
                &self.catalog,
                &custom_slots,
                &paper_refl,
            );
            return SampledRecipeResult {
                recipe: self.brush.recipe,
                preview_p3,
                exact_wet_sample: false,
                used_custom_fallback: false,
                perceptual_delta: 0.0,
                fallback_ks: None,
            };
        }

        let k2_dry = saunderson_k2_for_water(0.0);
        let paper_internal = saunderson_inverse(&paper_refl, 0.03, k2_dry);
        let over_paper = kubelka_compose_layers(&SpectralPair::opaque(paper_internal), &stack);
        let dry_refl = saunderson_apply(&over_paper.r, 0.03, k2_dry);
        let mut matched =
            nnls_match_pigments(&dry_refl, &paper_refl, self.catalog.all_pigments(), 2.0);

        if matched.used_custom_fallback {
            if let Some((fk, fs)) = matched.fallback_ks {
                self.flush_pending_async_undo_blocking();
                // Isolate existing strokes referencing slot 15 across ALL layers before redefining.
                self.bake_custom_pigment_slot_across_all_layers(15);
                let entry = CustomPigmentEntry {
                    slot: 15,
                    name: "Muestra".to_string(),
                    k: fk,
                    s: fs,
                    opacity: CustomOpacityLevel::Transparent,
                    preview_p3: matched.preview_p3,
                };
                self.custom_pigments[1] = Some(entry);
                self.custom_pigment_gen = self.custom_pigment_gen.wrapping_add(1);
                self.upload_pigment_table();
                self.compositor
                    .set_optical_state_generations(self.support_state_gen, self.custom_pigment_gen);
                self.tray_render_dirty = true;
                self.rebuild_caches_and_recomposite();
                matched.recipe =
                    PigmentRecipe::single_slot(15, matched.recipe.water, matched.recipe.load);
            }
        }
        if matched.used_custom_fallback {
            self.enforce_inactive_layer_vram_budget();
        }
        self.set_pigment_recipe(matched.recipe);
        matched
    }
}
