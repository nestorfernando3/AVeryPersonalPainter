//! Modular `impl WatercolorEngine` submodules partitioned by responsibility:
//! - [`init`]: constructors, surface lifecycle, reset, support & telemetry settings
//! - [`stroke_ingest`]: stylus input, dab flushing, brush/tool/physics setters, wet/dry/clear
//! - [`stroke_undo`]: CoW before/after stroke capture & async staging-ring orchestration
//! - [`layers`]: layer stack CRUD, LRU/LZ4 VRAM pagination, optical medium queries, merge-down
//! - [`undo_apply`]: transactional verified undo/redo restoration
//! - [`document_io`]: `.avpp` save/load and Display P3 / sRGB image export
//! - [`tray`]: ceramic mixing tray interactions, dirty-tracked render & LZ4 snapshot cache
//! - [`render`]: frame tick, simulation pacing, sparse dirty-tile compositing, brush preview
//! - [`timelapse`]: headless replay of the undo history into time-lapse frames
//! - [`region`]: selection move/copy/erase, image import and cropping
//! - [`sampling`]: physical spectral canvas sampling & custom pigment slot 14/15 isolation

mod document_io;
mod init;
mod layers;
mod region;
mod render;
mod sampling;
mod stroke_ingest;
mod stroke_undo;
mod timelapse;
mod tray;
mod undo_apply;

pub use region::RegionEdit;
pub use timelapse::{timelapse_frame_name, TimelapseReport};

use engine_core::{
    LayerBlendMode, LayerInfo, LayerWetState, OpticalDescriptor, PigmentRecipe, SupportKind,
    MAX_PIGMENT_SLOTS,
};
use engine_media::{
    LayerMedium, MediumKind, MediumModule, TileChannelKind, WatercolorMedium, UNALLOCATED_SLOT,
};

/// LZ4-compressed CPU RAM archive of an evicted inactive layer's GPU tiles (ADR-0004/0005).
#[derive(Clone)]
pub(crate) struct PagedLayerArchive {
    pub(crate) tiles_lz4: Vec<((u32, TileChannelKind), Vec<u8>)>,
    pub(crate) non_empty_tiles: Vec<u32>,
    pub(crate) wet_state: LayerWetState,
    pub(crate) medium_kind: MediumKind,
    pub(crate) optical_descriptor: OpticalDescriptor,
    pub(crate) has_graphite: bool,
    pub(crate) has_paint: bool,
    pub(crate) has_mask: bool,
    pub(crate) has_bank3_wet_or_settled: bool,
    pub(crate) compressed_bytes: u64,
}

/// Per-layer runtime container backed polymorphically by [`LayerMedium`] (`MediumModule` contract).
pub(crate) struct LayerState {
    pub(crate) id: u64,
    pub(crate) name: String,
    pub(crate) visible: bool,
    pub(crate) opacity: f32,
    pub(crate) locked: bool,
    pub(crate) blend_mode: LayerBlendMode,
    pub(crate) medium: LayerMedium,
    pub(crate) last_used_epoch: u64,
    /// Bit 0 = custom slot 14 painted since last dry bake; Bit 1 = custom slot 15 painted.
    pub(crate) custom_slots_dirty_mask: u8,
    pub(crate) paged_out: Option<PagedLayerArchive>,
}

impl LayerState {
    pub(crate) fn info(&self) -> LayerInfo {
        let (wet_state, has_graphite, has_paint, has_mask) =
            if let Some(paged) = self.paged_out.as_ref() {
                (
                    paged.wet_state,
                    paged.has_graphite,
                    paged.has_paint,
                    paged.has_mask,
                )
            } else {
                (
                    self.medium.wet_state(),
                    self.medium.tile_pool().has_any_graphite(),
                    self.medium.tile_pool().has_any_paint(),
                    self.medium.tile_pool().has_any_mask(),
                )
            };
        LayerInfo {
            id: self.id,
            name: self.name.clone(),
            visible: self.visible,
            opacity: self.opacity,
            locked: self.locked,
            blend_mode: self.blend_mode,
            wet_state,
            has_graphite,
            has_paint,
            has_mask,
        }
    }

    pub(crate) fn medium_kind(&self) -> MediumKind {
        if let Some(paged) = self.paged_out.as_ref() {
            paged.medium_kind
        } else {
            self.medium.kind()
        }
    }

    pub(crate) fn optical_descriptor(&self) -> OpticalDescriptor {
        if let Some(paged) = self.paged_out.as_ref() {
            paged.optical_descriptor
        } else {
            self.medium.optical_descriptor()
        }
    }

    pub(crate) fn non_empty_tile_indices(&self) -> Vec<u32> {
        if let Some(paged) = self.paged_out.as_ref() {
            paged.non_empty_tiles.clone()
        } else {
            self.medium.tile_pool().non_empty_tile_indices()
        }
    }

    pub(crate) fn has_bank3_wet_or_settled(&self) -> bool {
        if let Some(paged) = self.paged_out.as_ref() {
            paged.has_bank3_wet_or_settled
        } else {
            self.medium.tile_pool().entries().iter().any(|e| {
                e.wet_conc_slots[3] != UNALLOCATED_SLOT || e.settled_slots[3] != UNALLOCATED_SLOT
            })
        }
    }

    pub(crate) fn is_paged_out(&self) -> bool {
        self.paged_out.is_some()
    }
}

pub(crate) struct BrushPreviewScratch {
    pub(crate) width: u32,
    pub(crate) height: u32,
    pub(crate) support_ptr: usize,
    pub(crate) medium: WatercolorMedium,
}

/// Reusable offscreen RGBA8 render target + staging readback buffer (eliminates multi-GB
/// texture/buffer churn across timelapse replay frames and repeated thumbnail renders).
pub(crate) struct OffscreenRgba8Scratch {
    pub(crate) width: u32,
    pub(crate) height: u32,
    pub(crate) padded_bpr: u32,
    pub(crate) target_tex: wgpu::Texture,
    pub(crate) target_view: wgpu::TextureView,
    pub(crate) staging: wgpu::Buffer,
}

pub(crate) type RecipePreviewCacheKey = ([u32; MAX_PIGMENT_SLOTS], u32, u32, u32, u32, u64);

pub(crate) fn recipe_preview_cache_key(
    recipe: &PigmentRecipe,
    support_kind: SupportKind,
    support_warmth: f32,
    custom_pigment_gen: u64,
) -> RecipePreviewCacheKey {
    let mut slot_bits = [0u32; MAX_PIGMENT_SLOTS];
    for (dst, &v) in slot_bits.iter_mut().zip(recipe.slots.iter()) {
        *dst = v.to_bits();
    }
    (
        slot_bits,
        recipe.water.to_bits(),
        recipe.load.to_bits(),
        support_kind as u32,
        support_warmth.to_bits(),
        custom_pigment_gen,
    )
}

#[cfg(test)]
pub(super) mod test_helpers {
    use engine_core::{PigmentId, ToolKind};
    use engine_media::{LayerMedium, MediumKind, MediumModule, TileChannelKind};
    use engine_stroke::{PointerKind, StrokePhase, StrokeSample};
    use half::f16;

    use crate::{EngineConfig, WatercolorEngine};

    pub(crate) fn helper_stroke_line(
        engine: &mut WatercolorEngine,
        p0: [f32; 2],
        p1: [f32; 2],
        steps: usize,
        pressure: f32,
        altitude: f32,
        t: &mut f64,
    ) {
        let mut samples = Vec::with_capacity(steps + 1);
        let dx = p1[0] - p0[0];
        let dy = p1[1] - p0[1];
        let az = dy.atan2(dx);
        for i in 0..=steps {
            let u = i as f32 / steps.max(1) as f32;
            *t += 0.01;
            let phase = if i == 0 {
                StrokePhase::Down
            } else if i == steps {
                StrokePhase::Up
            } else {
                StrokePhase::Move
            };
            samples.push(StrokeSample {
                x: p0[0] + dx * u,
                y: p0[1] + dy * u,
                pressure,
                altitude,
                azimuth: az,
                barrel_rotation: 0.0,
                time_sec: *t,
                phase,
                pointer_kind: PointerKind::Pen,
                buttons_mask: 1,
            });
        }
        engine.push_stroke_samples(&samples);
    }

    pub(crate) fn helper_mean_luma_rect(
        rgba: &[u8],
        w: u32,
        h: u32,
        x0: u32,
        y0: u32,
        x1: u32,
        y1: u32,
    ) -> f32 {
        let xa = x0.min(w - 1);
        let ya = y0.min(h - 1);
        let xb = x1.min(w - 1);
        let yb = y1.min(h - 1);
        let mut sum = 0.0f64;
        let mut count = 0usize;
        for y in ya..=yb {
            for x in xa..=xb {
                let idx = ((y * w + x) * 4) as usize;
                sum += 0.2290 * rgba[idx] as f64
                    + 0.6917 * rgba[idx + 1] as f64
                    + 0.0793 * rgba[idx + 2] as f64;
                count += 1;
            }
        }
        (sum / count.max(1) as f64) as f32
    }

    pub(crate) fn sum_layer_wet_and_settled_mass(
        engine: &WatercolorEngine,
        layer_idx: usize,
    ) -> (f64, f64) {
        let captured = engine.layers[layer_idx]
            .medium
            .tile_pool()
            .capture_layer_tile_bytes(&engine.gpu.device, &engine.gpu.queue);
        let mut wet_mass = 0.0f64;
        let mut settled_mass = 0.0f64;
        for ((_, ch), raw) in captured {
            let is_wet = matches!(ch, TileChannelKind::WetBank(_));
            let is_settled = matches!(ch, TileChannelKind::SettledBank(_));
            if !is_wet && !is_settled {
                continue;
            }
            let halves: &[u16] = bytemuck::cast_slice(&raw);
            let mut sum = 0.0f64;
            for &bits in halves {
                let v = f16::from_bits(bits).to_f32();
                if v.is_finite() && v > 0.0 {
                    sum += v as f64;
                }
            }
            if is_wet {
                wet_mass += sum;
            } else {
                settled_mass += sum;
            }
        }
        (wet_mass, settled_mass)
    }

    #[test]
    fn engine_routes_simulation_optics_vram_and_pagination_through_medium_module() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");

        // Verify polymorphic `&dyn MediumModule` access on layer 0 via `LayerMedium`.
        let dry_opt = engine.active_layer_optical_descriptor();
        assert_eq!(engine.layer_medium_kind(0), Some(MediumKind::Watercolor));
        {
            let m: &dyn MediumModule = engine.active_layer().medium.as_module();
            assert_eq!(m.kind(), MediumKind::Watercolor);
            assert!(!m.has_active_wet_tiles());
            assert_eq!(m.optical_descriptor(), dry_opt);
        }

        // Paint a wet watercolor stroke and advance via `MediumModule::step_simulation_batch`.
        let mut t = 0.0f64;
        engine.set_tool(ToolKind::WatercolorRound);
        engine.set_pigment(PigmentId::UltramarineBlue);
        engine.set_brush_size(96.0);
        engine.set_brush_water(0.80);
        engine.set_brush_load(0.85);
        helper_stroke_line(
            &mut engine,
            [900.0, 1024.0],
            [1140.0, 1024.0],
            12,
            0.85,
            1.25,
            &mut t,
        );
        engine.step_simulation_headless(6, 1.0 / 60.0);

        let wet_opt = engine.active_layer_optical_descriptor();
        assert!(
            wet_opt.gloss_k2 > dry_opt.gloss_k2 && wet_opt.specular_mask > dry_opt.specular_mask,
            "active wet layer OpticalDescriptor must reflect wet surface gloss"
        );
        assert!(engine.active_layer().medium.has_active_wet_tiles());

        // Add a second layer configured as Gouache and verify distinct OpticalDescriptor + kind
        // survives pagination out to CPU LZ4 RAM and page-in back to GPU.
        let gouache_idx = engine.add_layer("Gouache");
        assert_eq!(gouache_idx, 1);
        assert!(engine.set_layer_medium_kind(gouache_idx, MediumKind::Gouache));
        assert_eq!(
            engine.layer_medium_kind(gouache_idx),
            Some(MediumKind::Gouache)
        );
        let gouache_opt = engine
            .layer_optical_descriptor(gouache_idx)
            .expect("gouache optical descriptor");
        assert!(gouache_opt.r.bands[0] > dry_opt.r.bands[0] * 5.0);
        assert!(gouache_opt.t.bands[0] < dry_opt.t.bands[0] * 0.3);

        // Paint on layer 1, switch back to layer 0, force LRU pagination, and verify metadata!
        engine.set_tool(ToolKind::GouacheOpaque);
        helper_stroke_line(
            &mut engine,
            [800.0, 800.0],
            [1100.0, 800.0],
            10,
            0.90,
            1.20,
            &mut t,
        );
        engine.dry_instantly();
        assert!(engine.select_layer(0));
        engine.set_inactive_layer_vram_budget(0);
        assert!(engine.is_layer_paged_out(1));
        assert_eq!(engine.layer_medium_kind(1), Some(MediumKind::Gouache));
        assert_eq!(
            engine.layer_optical_descriptor(1).unwrap().r.bands[0],
            gouache_opt.r.bands[0]
        );

        // Also exercise `LayerMedium::Custom(Box<dyn MediumModule + Send>)` directly inside a layer!
        let custom_wc = engine_media::WatercolorMedium::new_shared(
            &engine.gpu.device,
            &engine.gpu.queue,
            2048,
            2048,
            std::sync::Arc::clone(&engine.support_gpu),
            std::sync::Arc::clone(&engine.pigment_uniform_buffer),
            std::sync::Arc::clone(&engine.pipelines),
            engine.current_sim_params(),
        );
        let mut custom_layer = LayerMedium::custom(Box::new(custom_wc));
        custom_layer.set_kind(MediumKind::Ink);
        engine.layers[0].medium = custom_layer;
        assert_eq!(engine.layer_medium_kind(0), Some(MediumKind::Ink));
        let ink_opt = engine.active_layer_optical_descriptor();
        assert!(ink_opt.t.bands[0] < 0.2);
        engine
            .tick_and_render(1.0 / 60.0)
            .expect("tick_and_render must render LayerMedium::Custom seamlessly");
    }
}
