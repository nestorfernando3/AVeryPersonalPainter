//! Physical spectral eyedropper sampling across active wet/settled and dried multi-layer stacks,
//! plus custom pigment slot 14/15 baking & GPU uniform table management.

use engine_core::{
    kubelka_compose_layers, nnls_match_pigments, recipe_preview_p3, saunderson_apply,
    saunderson_inverse, saunderson_k2_for_water, ColorP3, CustomOpacityLevel, CustomPigmentEntry,
    LayerBlendMode, PigmentGpuData, PigmentRecipe, SampledRecipeResult, Spectral8, SpectralPair,
    MAX_PIGMENT_SLOTS,
};
use engine_media::{write_pigment_table_buffer, MediumModule};

use crate::compositor;
use crate::{EngineError, WatercolorEngine};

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
        let mut stack = SpectralPair::CLEAR;
        let mut any_paint = false;
        let mut paged_in_any = false;
        let (gw, _) = self.active_layer().medium.tile_pool().grid_dims();
        let sample_tile_idx = (py / engine_core::TILE_SIZE) * gw + (px / engine_core::TILE_SIZE);
        let gpu_table = self.catalog.to_gpu_slot_table_with_custom(&custom_slots);
        let layer_count = self.layers.len();
        for layer_idx in 0..layer_count {
            if !self.layers[layer_idx].visible || self.layers[layer_idx].opacity <= 0.001 {
                continue;
            }
            if let Some(paged) = self.layers[layer_idx].paged_out.as_ref() {
                // Skip blank tiles on paginated layers without paging them back into VRAM.
                if paged
                    .non_empty_tiles
                    .binary_search(&sample_tile_idx)
                    .is_err()
                {
                    continue;
                }
                if let Err(err) = self.ensure_layer_resident(layer_idx) {
                    self.record_gpu_error(err.to_string());
                    continue;
                }
                paged_in_any = true;
            }
            let layer = &self.layers[layer_idx];
            let r = layer.medium.tile_pool().read_pixel_physical(
                &self.gpu.device,
                &self.gpu.queue,
                px,
                py,
            );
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
            if paged_in_any {
                self.enforce_inactive_layer_vram_budget();
            }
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
        if paged_in_any || matched.used_custom_fallback {
            self.enforce_inactive_layer_vram_budget();
        }
        self.set_pigment_recipe(matched.recipe);
        matched
    }
}
