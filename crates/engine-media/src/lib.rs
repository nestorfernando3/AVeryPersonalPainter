//! Extensible medium modules (`MediumModule` trait per ADR-0005),
//! sparse multi-slab `64x64` storage pools, hybrid 3-layer 16-slot GPU watercolor solver,
//! observational dry graphite + kneaded eraser, and `512x512` GPU ceramic mixing tray.

pub mod mixing_tray;
pub mod support_gpu;
pub mod tile_pool;
pub mod watercolor;

use engine_core::{LayerWetState, PAPER_MACRO_SEED, TILE_SIZE};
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
    decode_slab_slot, encode_slab_slot, pack_f16x2, unpack_f16x2,
    unpack_fluid_full_tile_to_water_f32, CapturedTileEntry, DryRtMultiSlabPool, GpuTileEntry,
    PingPongSlabPool, PixelPhysicalReadback, RestoreTileEntry, SingleSlabPool, SparseTileChannelId,
    SparseTileManager, TileChannelKind, TilePoolStats, CONC_BANK_TILE_BYTES, DRY_RT_TILE_BYTES,
    FLUID_FULL_TILE_BYTES, FLUID_HALF_TILE_BYTES, FLUID_WATER_F32_TILE_BYTES, GRAPHITE_TILE_BYTES,
    MAX_DRY_RT_SLABS, MAX_SLAB_BYTES, MAX_TILES_PER_DRY_SLAB, TILE_FLAG_ACTIVE_WET,
    TILE_FLAG_DIRTY_COMPOSITE, TILE_FLAG_DRY_RT_NEEDS_INIT, TILE_FLAG_HAS_DRY_PAINT,
    TILE_FLAG_HAS_GRAPHITE, UNALLOCATED_SLOT,
};
pub use watercolor::{
    compute_cfl_substeps, compute_dab_bbox_pixels, create_pigment_table_buffer,
    write_pigment_table_buffer, BrushReservoirState, SimUniformsGpu, WatercolorMedium,
    WatercolorPipelines, COMMON_WGSL, MAX_SIM_SUBSTEP_DT,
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
    /// Full-resolution `64x64` `RGBA16F`: free water, capillary water, wet mask, evap edge.
    FluidFull,
    /// Active wet pigment concentration bank of 4 slots (`RGBA16F`, bank `0..4`).
    WetConcBank(u8),
    /// Liftable settled pigment concentration bank of 4 slots (`RGBA16F`, bank `0..4`).
    SettledConcBank(u8),
    /// Stratified fixed dry optical pair `(R(λ), T(λ))` in 8 bands (`4xRGBA16F`).
    DryRt,
    /// Dry-media insoluble graphite channel (`RG16F`, density + burnish).
    Graphite,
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

/// Extensible medium module contract (ADR-0005) projecting each real medium
/// onto the unified optical descriptor `(R(λ), T(λ), normal_delta, gloss_k2, specular_mask)`.
pub trait MediumModule {
    fn id(&self) -> &'static str;
    fn wet_state(&self) -> LayerWetState;
    fn active_tile_count(&self) -> u32;
    fn total_tile_count(&self) -> u32;
    fn estimated_vram_bytes(&self) -> u64;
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
    fn clear(&mut self, queue: &wgpu::Queue);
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
}
