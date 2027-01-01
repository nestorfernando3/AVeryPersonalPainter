//! Extensible medium modules (`MediumModule` trait + `LayerMedium` per ADR-0005),
//! sparse multi-slab `64x64` storage pools, hybrid 3-layer 16-slot GPU watercolor solver,
//! observational dry graphite + kneaded eraser, and `672x672` GPU ceramic mixing tray.

#![cfg_attr(not(test), deny(clippy::unwrap_used))]

pub mod mixing_tray;
pub mod support_gpu;
pub mod tile_pool;
pub mod watercolor;

use std::sync::Arc;

pub use engine_core::OpticalDescriptor;
use engine_core::{
    saunderson_k2_for_water, BrushDynamics, LayerWetState, PigmentRecipe, Spectral8,
    PAPER_MACRO_SEED, TILE_SIZE,
};
use engine_stroke::FootprintDab;

pub use mixing_tray::{
    mixing_tray_well_id_at_uv, mixing_tray_well_sdf, snap_logical_point_into_nearest_well,
    CeramicMixingTray, MIXING_TRAY_LOGICAL_SIZE, MIXING_TRAY_SIZE, MIXING_TRAY_WELL_CENTERS,
    MIXING_TRAY_WELL_COUNT, MIXING_TRAY_WELL_NONE,
};
pub use support_gpu::{
    SupportGpuResources, SupportGpuUniform, MACRO_NOISE_PHYSICAL_MM, MACRO_NOISE_TEXTURE_SIZE,
};
pub use tile_pool::{
    decode_slab_slot, encode_slab_slot, pack_f16x2, split_legacy_fluid_full_tile, unpack_f16x2,
    unpack_fluid_full_tile_to_water_f32, CapturedTileEntry, DryRtMultiSlabPool, GpuTileEntry,
    PingPongSlabPool, PixelPhysicalReadback, RestoreTileEntry, SingleSlabPool, SparseTileChannelId,
    SparseTileManager, TileChannelKind, TilePoolStats, CONC_BANK_TILE_BYTES, DRY_RT_TILE_BYTES,
    FLUID_FULL_TILE_BYTES, FLUID_HALF_TILE_BYTES, FLUID_WATER_F32_TILE_BYTES, GRAPHITE_TILE_BYTES,
    LEGACY_FLUID_FULL_TILE_BYTES, MAX_DRY_RT_SLABS, MAX_SLAB_BYTES, MAX_TILES_PER_DRY_SLAB,
    TILE_FLAG_ACTIVE_WET, TILE_FLAG_DIRTY_COMPOSITE, TILE_FLAG_DRY_RT_NEEDS_INIT,
    TILE_FLAG_HAS_DRY_PAINT, TILE_FLAG_HAS_GRAPHITE, UNALLOCATED_SLOT,
};
pub use watercolor::{
    compute_cfl_substeps, compute_dab_bbox_pixels, create_pigment_table_buffer,
    write_pigment_table_buffer, BrushReservoirState, SimPassTimestampQueries, SimUniformsGpu,
    WatercolorMedium, WatercolorPipelines, COMMON_WGSL, MAX_SIM_SUBSTEP_DT, SIM_TS_BIT_FLUID_FULL,
    SIM_TS_BIT_FLUID_HALF, SIM_TS_BIT_PIGMENT,
};

/// Coordinates of a `64x64` sparse tile on the canvas grid.
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash)]
pub struct TileCoord {
    pub tx: u32,
    pub ty: u32,
}

/// Independent lazy channel families allocated per tile (ADR-0005).
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash)]
pub enum TileChannelFamily {
    /// Half-resolution `32x32` velocity `RG16F` + pressure/divergence `R16F`.
    FluidHalf,
    /// Full-resolution `64x64` `RG16F` `(wet_m, evap_e)` + lockstep `2 x f32` `(free_w, cap_w)`.
    FluidFull,
    /// Active wet pigment concentration bank of 4 slots (`RGBA16F`, bank `0..4`).
    WetConcBank(u8),
    /// Liftable settled pigment concentration bank of 4 slots (`RGBA16F`, bank `0..4`).
    SettledConcBank(u8),
    /// Stratified fixed dry optical pair `(R(λ), T(λ))` in 8 bands (`4xRGBA16F`).
    DryRt,
    /// Dry-media insoluble graphite channel (`RG16F`, density + burnish).
    Graphite,
    /// Masking-fluid reserve coverage (`R8` packed, ADR-0009).
    Mask,
}

/// Primary physical and optical medium family implemented behind [`MediumModule`] (ADR-0005).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum MediumKind {
    /// Translucent aqueous watercolor glaze with active shallow-water capillary transport.
    #[default]
    Watercolor = 0,
    /// High-body opaque gouache with chalky matte scattering and high diffuse reflectance.
    Gouache = 1,
    /// Permanent carbon/sumi ink with deep broadband absorption and subtle binder sheen.
    Ink = 2,
    /// Insoluble dry graphite/charcoal mineral strata with satin burnish highlight.
    Graphite = 3,
}

impl MediumKind {
    /// Stable lowercase identifier for diagnostics and telemetry.
    pub const fn id(self) -> &'static str {
        match self {
            Self::Watercolor => "watercolor",
            Self::Gouache => "gouache",
            Self::Ink => "ink",
            Self::Graphite => "graphite",
        }
    }

    /// Parse from a raw `u32` discriminant (falls back to `None` on out-of-range values).
    pub const fn from_u32(v: u32) -> Option<Self> {
        match v {
            0 => Some(Self::Watercolor),
            1 => Some(Self::Gouache),
            2 => Some(Self::Ink),
            3 => Some(Self::Graphite),
            _ => None,
        }
    }

    /// Compute the representative ADR-0005 [`OpticalDescriptor`] `(R(λ), T(λ), normal_delta,
    /// gloss_k2, specular_mask)` reflecting this medium's optical profile and current wet/graphite
    /// surface state.
    pub fn optical_descriptor_for_state(
        self,
        wet_state: LayerWetState,
        has_graphite: bool,
        active_tile_fraction: f32,
    ) -> OpticalDescriptor {
        let is_wet = matches!(
            wet_state,
            LayerWetState::WetActive | LayerWetState::WetPaused
        );
        let frac = if active_tile_fraction.is_finite() {
            active_tile_fraction.clamp(0.0, 1.0)
        } else {
            0.0
        };
        let wet_sheen = if is_wet { 0.35 + 0.65 * frac } else { 0.0 };
        let k2_dry = saunderson_k2_for_water(0.0);
        let k2_wet = saunderson_k2_for_water(0.45 + 0.45 * frac);
        let graphite_burnish = if has_graphite { 0.14 } else { 0.0 };

        match self {
            Self::Watercolor => OpticalDescriptor {
                r: Spectral8::new([if is_wet { 0.06 } else { 0.04 }; 8]),
                t: Spectral8::new([if is_wet { 0.90 } else { 0.94 }; 8]),
                normal_delta: if is_wet { [0.015, -0.015] } else { [0.0, 0.0] },
                gloss_k2: if is_wet { k2_wet } else { k2_dry },
                specular_mask: (0.04 + 0.42 * wet_sheen + graphite_burnish).clamp(0.0, 1.0),
            },
            Self::Gouache => OpticalDescriptor {
                r: Spectral8::new([0.46; 8]),
                t: Spectral8::new([0.14; 8]),
                normal_delta: [0.03, -0.02],
                gloss_k2: if is_wet {
                    (k2_dry + 0.35 * (k2_wet - k2_dry)).clamp(0.0, 0.65)
                } else {
                    (k2_dry * 0.72).clamp(0.02, 0.60)
                },
                specular_mask: (0.03 + 0.16 * wet_sheen + 0.5 * graphite_burnish).clamp(0.0, 1.0),
            },
            Self::Ink => OpticalDescriptor {
                r: Spectral8::new([0.025; 8]),
                t: Spectral8::new([0.10; 8]),
                normal_delta: if is_wet {
                    [0.01, -0.01]
                } else {
                    [0.005, -0.005]
                },
                gloss_k2: if is_wet {
                    (k2_wet * 1.04).clamp(0.05, 0.65)
                } else {
                    (k2_dry * 1.35).clamp(0.05, 0.60)
                },
                specular_mask: (0.14 + 0.36 * wet_sheen + 0.5 * graphite_burnish).clamp(0.0, 1.0),
            },
            Self::Graphite => OpticalDescriptor {
                r: Spectral8::new([0.20; 8]),
                t: Spectral8::new([0.42; 8]),
                normal_delta: [0.025, -0.025],
                gloss_k2: (k2_dry * 1.55).clamp(0.06, 0.60),
                specular_mask: (0.28f32 + if has_graphite { 0.16 } else { 0.0 }).clamp(0.0, 1.0),
            },
        }
    }
}

/// Drying control mode of the watercolor medium.
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum DryingMode {
    #[default]
    Normal,
    Paused,
    InstantBurst,
}

/// Physical parameters governing the hybrid 3-layer watercolor simulation.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct WatercolorSimParams {
    pub drying_rate: f32,
    /// Gravity vector in canvas space (`(0.0, 0.0)` = flat `0°`).
    pub gravity: [f32; 2],
    pub granulation_strength: f32,
    pub edge_darkening_strength: f32,
    pub backrun_strength: f32,
    pub rewet_rate: f32,
    pub paper_px_per_mm: f32,
    pub paper_seed: u32,
}

impl Default for WatercolorSimParams {
    fn default() -> Self {
        Self {
            drying_rate: 1.0,
            gravity: [0.0, 0.0],
            granulation_strength: 1.0,
            edge_darkening_strength: 1.0,
            backrun_strength: 1.0,
            rewet_rate: 1.0,
            paper_px_per_mm: 2048.0 / 260.0,
            paper_seed: PAPER_MACRO_SEED,
        }
    }
}

/// Extensible, object-safe medium module contract (ADR-0005) projecting each real medium
/// onto the unified optical descriptor `(R(λ), T(λ), normal_delta, gloss_k2, specular_mask)`
/// and driving GPU simulation, sparse tile storage, drying, VRAM accounting, and compositing.
pub trait MediumModule {
    fn id(&self) -> &'static str;
    fn kind(&self) -> MediumKind;
    fn set_kind(&mut self, kind: MediumKind);
    fn optical_descriptor(&self) -> OpticalDescriptor;

    fn wet_state(&self) -> LayerWetState;
    fn refresh_wet_state(&mut self);
    fn active_tile_count(&self) -> u32;
    fn total_tile_count(&self) -> u32;
    fn has_active_wet_tiles(&self) -> bool {
        self.active_tile_count() > 0
    }
    fn active_tile_fraction(&self) -> f32 {
        self.active_tile_count() as f32 / self.total_tile_count().max(1) as f32
    }
    fn estimated_vram_bytes(&self) -> u64;
    fn tile_stats(&self) -> TilePoolStats;
    fn reservoir_state(&self) -> BrushReservoirState;

    fn tile_pool(&self) -> &SparseTileManager;
    fn tile_pool_mut(&mut self) -> &mut SparseTileManager;
    fn support_gpu(&self) -> &SupportGpuResources;
    fn pigment_uniform_buffer(&self) -> &wgpu::Buffer;
    fn dry_rt_slab_buffers(&self) -> [&wgpu::Buffer; MAX_DRY_RT_SLABS];
    fn sim_params(&self) -> WatercolorSimParams;
    fn mark_all_tiles_dirty(&mut self);
    fn flush_dirty_tiles_to_gpu_with_bounds(&mut self, queue: &wgpu::Queue) -> (u32, [u32; 4]);

    fn predict_touched_tiles(&self, dabs: &[FootprintDab]) -> Vec<u32>;
    fn apply_dabs(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        dabs: &[FootprintDab],
    );
    fn step_simulation(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        dt_sec: f32,
    );
    fn step_simulation_batch(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        steps: u32,
        dt_sec: f32,
    );
    /// Advance `steps` simulation steps with optional per-phase GPU timestamp queries
    /// (`fluid_half`, `fluid_full`, `pigment_transport`). Returns a bitmask of
    /// `SIM_TS_BIT_*` indicating which timestamp query pairs were actually written.
    fn step_simulation_batch_with_timestamps(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        steps: u32,
        dt_sec: f32,
        _timestamps: Option<SimPassTimestampQueries<'_>>,
    ) -> u8 {
        self.step_simulation_batch(device, queue, encoder, steps, dt_sec);
        0
    }
    fn wet_entire_support(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        amount: f32,
    );
    fn dry_instantly(&mut self, device: &wgpu::Device, queue: &wgpu::Queue);
    fn consolidate_settled_into_dry_rt(&mut self, device: &wgpu::Device, queue: &wgpu::Queue);

    fn set_support_gpu(&mut self, support: Arc<SupportGpuResources>);
    fn set_active_recipe(&mut self, recipe: Option<PigmentRecipe>);
    fn set_active_dynamics(&mut self, dynamics: BrushDynamics);
    fn reset_reservoir_for_rinse(&mut self, queue: &wgpu::Queue);
    fn set_drying_speed(&mut self, speed: f32);
    fn set_gravity(&mut self, tilt_x: f32, tilt_y: f32);
    fn set_drying_mode(&mut self, mode: DryingMode);
    fn set_paused_inactive(&mut self, paused: bool);

    fn poll_async_readback(&mut self, device: &wgpu::Device, queue: &wgpu::Queue);
    fn encode_stats_readback_if_due(
        &mut self,
        encoder: &mut wgpu::CommandEncoder,
        force: bool,
    ) -> Option<usize>;
    fn arm_stats_readback(&mut self, slot_idx: usize);
    fn sync_tile_stats_blocking(&mut self, device: &wgpu::Device, queue: &wgpu::Queue);

    fn clear(&mut self, queue: &wgpu::Queue);
    fn clear_all(&mut self, device: &wgpu::Device, queue: &wgpu::Queue);
    fn clone_layer_state(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        dst: &mut dyn MediumModule,
    );
}

/// Polymorphic per-layer medium container stored in `engine-gpu`'s `LayerState` (ADR-0005).
///
/// Supports zero-overhead concrete dispatch for the built-in [`WatercolorMedium`] while also
/// accepting arbitrary boxed [`MediumModule`] implementations (`Custom`) without redesigning
/// layers, history, or the spectral compositor.
pub enum LayerMedium {
    Watercolor(Box<WatercolorMedium>),
    Custom(Box<dyn MediumModule + Send>),
}

impl LayerMedium {
    /// Wrap a concrete [`WatercolorMedium`] inside [`LayerMedium`].
    pub fn watercolor(medium: WatercolorMedium) -> Self {
        Self::Watercolor(Box::new(medium))
    }

    /// Wrap any custom [`MediumModule`] implementation inside [`LayerMedium`].
    pub fn custom(module: Box<dyn MediumModule + Send>) -> Self {
        Self::Custom(module)
    }

    /// Clone GPU state directly via `copy_buffer_to_buffer` when backed by [`WatercolorMedium`].
    /// Returns `None` for custom polymorphic modules so callers can fall back cleanly.
    pub fn clone_gpu(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        support: std::sync::Arc<SupportGpuResources>,
        pigment_uniform_buffer: std::sync::Arc<wgpu::Buffer>,
    ) -> Option<Self> {
        match self {
            Self::Watercolor(m) => Some(Self::Watercolor(Box::new(m.clone_gpu(
                device,
                queue,
                encoder,
                support,
                pigment_uniform_buffer,
            )))),
            Self::Custom(_) => None,
        }
    }

    /// Borrow the underlying polymorphic [`MediumModule`] trait object.
    #[inline]
    pub fn as_module(&self) -> &dyn MediumModule {
        match self {
            Self::Watercolor(m) => m.as_ref(),
            Self::Custom(m) => m.as_ref(),
        }
    }

    /// Mutably borrow the underlying polymorphic [`MediumModule`] trait object.
    #[inline]
    pub fn as_module_mut(&mut self) -> &mut dyn MediumModule {
        match self {
            Self::Watercolor(m) => m.as_mut(),
            Self::Custom(m) => m.as_mut(),
        }
    }
}

impl From<WatercolorMedium> for LayerMedium {
    fn from(medium: WatercolorMedium) -> Self {
        Self::watercolor(medium)
    }
}

impl MediumModule for LayerMedium {
    #[inline]
    fn id(&self) -> &'static str {
        self.as_module().id()
    }

    #[inline]
    fn kind(&self) -> MediumKind {
        self.as_module().kind()
    }

    #[inline]
    fn set_kind(&mut self, kind: MediumKind) {
        self.as_module_mut().set_kind(kind);
    }

    #[inline]
    fn optical_descriptor(&self) -> OpticalDescriptor {
        self.as_module().optical_descriptor()
    }

    #[inline]
    fn wet_state(&self) -> LayerWetState {
        self.as_module().wet_state()
    }

    #[inline]
    fn refresh_wet_state(&mut self) {
        self.as_module_mut().refresh_wet_state();
    }

    #[inline]
    fn active_tile_count(&self) -> u32 {
        self.as_module().active_tile_count()
    }

    #[inline]
    fn total_tile_count(&self) -> u32 {
        self.as_module().total_tile_count()
    }

    #[inline]
    fn has_active_wet_tiles(&self) -> bool {
        self.as_module().has_active_wet_tiles()
    }

    #[inline]
    fn active_tile_fraction(&self) -> f32 {
        self.as_module().active_tile_fraction()
    }

    #[inline]
    fn estimated_vram_bytes(&self) -> u64 {
        self.as_module().estimated_vram_bytes()
    }

    #[inline]
    fn tile_stats(&self) -> TilePoolStats {
        self.as_module().tile_stats()
    }

    #[inline]
    fn reservoir_state(&self) -> BrushReservoirState {
        self.as_module().reservoir_state()
    }

    #[inline]
    fn tile_pool(&self) -> &SparseTileManager {
        self.as_module().tile_pool()
    }

    #[inline]
    fn tile_pool_mut(&mut self) -> &mut SparseTileManager {
        self.as_module_mut().tile_pool_mut()
    }

    #[inline]
    fn support_gpu(&self) -> &SupportGpuResources {
        self.as_module().support_gpu()
    }

    #[inline]
    fn pigment_uniform_buffer(&self) -> &wgpu::Buffer {
        self.as_module().pigment_uniform_buffer()
    }

    #[inline]
    fn dry_rt_slab_buffers(&self) -> [&wgpu::Buffer; MAX_DRY_RT_SLABS] {
        self.as_module().dry_rt_slab_buffers()
    }

    #[inline]
    fn sim_params(&self) -> WatercolorSimParams {
        self.as_module().sim_params()
    }

    #[inline]
    fn mark_all_tiles_dirty(&mut self) {
        self.as_module_mut().mark_all_tiles_dirty();
    }

    #[inline]
    fn flush_dirty_tiles_to_gpu_with_bounds(&mut self, queue: &wgpu::Queue) -> (u32, [u32; 4]) {
        self.as_module_mut()
            .flush_dirty_tiles_to_gpu_with_bounds(queue)
    }

    #[inline]
    fn predict_touched_tiles(&self, dabs: &[FootprintDab]) -> Vec<u32> {
        self.as_module().predict_touched_tiles(dabs)
    }

    #[inline]
    fn apply_dabs(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        dabs: &[FootprintDab],
    ) {
        self.as_module_mut()
            .apply_dabs(device, queue, encoder, dabs);
    }

    #[inline]
    fn step_simulation(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        dt_sec: f32,
    ) {
        self.as_module_mut()
            .step_simulation(device, queue, encoder, dt_sec);
    }

    #[inline]
    fn step_simulation_batch(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        steps: u32,
        dt_sec: f32,
    ) {
        self.as_module_mut()
            .step_simulation_batch(device, queue, encoder, steps, dt_sec);
    }

    #[inline]
    fn step_simulation_batch_with_timestamps(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        steps: u32,
        dt_sec: f32,
        timestamps: Option<SimPassTimestampQueries<'_>>,
    ) -> u8 {
        self.as_module_mut().step_simulation_batch_with_timestamps(
            device, queue, encoder, steps, dt_sec, timestamps,
        )
    }

    #[inline]
    fn wet_entire_support(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        amount: f32,
    ) {
        self.as_module_mut()
            .wet_entire_support(device, queue, encoder, amount);
    }

    #[inline]
    fn dry_instantly(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        self.as_module_mut().dry_instantly(device, queue);
    }

    #[inline]
    fn consolidate_settled_into_dry_rt(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        self.as_module_mut()
            .consolidate_settled_into_dry_rt(device, queue);
    }

    #[inline]
    fn set_support_gpu(&mut self, support: Arc<SupportGpuResources>) {
        self.as_module_mut().set_support_gpu(support);
    }

    #[inline]
    fn set_active_recipe(&mut self, recipe: Option<PigmentRecipe>) {
        self.as_module_mut().set_active_recipe(recipe);
    }

    #[inline]
    fn set_active_dynamics(&mut self, dynamics: BrushDynamics) {
        self.as_module_mut().set_active_dynamics(dynamics);
    }

    #[inline]
    fn reset_reservoir_for_rinse(&mut self, queue: &wgpu::Queue) {
        self.as_module_mut().reset_reservoir_for_rinse(queue);
    }

    #[inline]
    fn set_drying_speed(&mut self, speed: f32) {
        self.as_module_mut().set_drying_speed(speed);
    }

    #[inline]
    fn set_gravity(&mut self, tilt_x: f32, tilt_y: f32) {
        self.as_module_mut().set_gravity(tilt_x, tilt_y);
    }

    #[inline]
    fn set_drying_mode(&mut self, mode: DryingMode) {
        self.as_module_mut().set_drying_mode(mode);
    }

    #[inline]
    fn set_paused_inactive(&mut self, paused: bool) {
        self.as_module_mut().set_paused_inactive(paused);
    }

    #[inline]
    fn poll_async_readback(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        self.as_module_mut().poll_async_readback(device, queue);
    }

    #[inline]
    fn encode_stats_readback_if_due(
        &mut self,
        encoder: &mut wgpu::CommandEncoder,
        force: bool,
    ) -> Option<usize> {
        self.as_module_mut()
            .encode_stats_readback_if_due(encoder, force)
    }

    #[inline]
    fn arm_stats_readback(&mut self, slot_idx: usize) {
        self.as_module_mut().arm_stats_readback(slot_idx);
    }

    #[inline]
    fn sync_tile_stats_blocking(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        self.as_module_mut().sync_tile_stats_blocking(device, queue);
    }

    #[inline]
    fn clear(&mut self, queue: &wgpu::Queue) {
        self.as_module_mut().clear(queue);
    }

    #[inline]
    fn clear_all(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        self.as_module_mut().clear_all(device, queue);
    }

    #[inline]
    fn clone_layer_state(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        dst: &mut dyn MediumModule,
    ) {
        self.as_module()
            .clone_layer_state(device, queue, encoder, dst);
    }
}

/// Compute tile grid dimensions covering a `(width, height)` canvas.
pub const fn tile_grid_dims(width: u32, height: u32) -> (u32, u32) {
    (width.div_ceil(TILE_SIZE), height.div_ceil(TILE_SIZE))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tile_grid_dims_2k_and_4k() {
        assert_eq!(tile_grid_dims(2048, 2048), (32, 32));
        assert_eq!(tile_grid_dims(4096, 4096), (64, 64));
        assert_eq!(tile_grid_dims(2049, 2048), (33, 32));
    }

    #[test]
    fn pack_unpack_f16x2_roundtrip() {
        let samples = [
            (0.0, 1.0),
            (0.375, 0.9125),
            (-0.5, 2.25),
            (12.5, 0.00390625),
        ];
        for (a, b) in samples {
            let p = pack_f16x2(a, b);
            let [ua, ub] = unpack_f16x2(p);
            assert!((ua - a).abs() < 1e-3, "a mismatch: {ua} vs {a}");
            assert!((ub - b).abs() < 1e-3, "b mismatch: {ub} vs {b}");
        }
    }

    #[test]
    fn multi_slab_handle_roundtrip() {
        for slab in 0..MAX_DRY_RT_SLABS as u32 {
            for local in [0u32, 1, 511, MAX_TILES_PER_DRY_SLAB - 1] {
                let h = encode_slab_slot(slab, local);
                assert_ne!(h, UNALLOCATED_SLOT);
                assert_eq!(decode_slab_slot(h), (slab, local));
            }
        }
        assert!(MAX_TILES_PER_DRY_SLAB as u64 * DRY_RT_TILE_BYTES <= MAX_SLAB_BYTES);
    }

    #[test]
    fn medium_kind_optical_descriptors_differentiate_media_and_wetness() {
        let wc_dry =
            MediumKind::Watercolor.optical_descriptor_for_state(LayerWetState::Dry, false, 0.0);
        let wc_wet = MediumKind::Watercolor.optical_descriptor_for_state(
            LayerWetState::WetActive,
            false,
            0.5,
        );
        let gouache_dry =
            MediumKind::Gouache.optical_descriptor_for_state(LayerWetState::Dry, false, 0.0);
        let ink_dry = MediumKind::Ink.optical_descriptor_for_state(LayerWetState::Dry, false, 0.0);
        let graphite_dry =
            MediumKind::Graphite.optical_descriptor_for_state(LayerWetState::Dry, true, 0.0);

        // Wet watercolor has higher Saunderson k2 and specular mask than dry watercolor.
        assert!(wc_wet.gloss_k2 > wc_dry.gloss_k2);
        assert!(wc_wet.specular_mask > wc_dry.specular_mask);

        // Gouache is far more reflective and opaque than translucent watercolor.
        assert!(gouache_dry.r.bands[0] > wc_dry.r.bands[0] * 5.0);
        assert!(gouache_dry.t.bands[0] < wc_dry.t.bands[0] * 0.3);
        assert!(gouache_dry.gloss_k2 < wc_dry.gloss_k2);

        // Permanent ink absorbs broadband strongly (low R and low T).
        assert!(ink_dry.r.bands[0] < 0.05 && ink_dry.t.bands[0] < 0.2);

        // Graphite exposes satin burnish specular highlight above matte dry watercolor.
        assert!(graphite_dry.specular_mask > wc_dry.specular_mask * 3.0);

        // Roundtrip u32 conversion.
        for (i, k) in [
            MediumKind::Watercolor,
            MediumKind::Gouache,
            MediumKind::Ink,
            MediumKind::Graphite,
        ]
        .into_iter()
        .enumerate()
        {
            assert_eq!(MediumKind::from_u32(i as u32), Some(k));
            assert!(!k.id().is_empty());
        }
        assert_eq!(MediumKind::from_u32(99), None);
    }
}
