//! Extensible medium modules (`MediumModule` trait per ADR-0005),
//! sparse multi-slab `64x64` storage pools, and hybrid 3-layer GPU watercolor solver.

use engine_core::{LayerWetState, TILE_SIZE};
use engine_stroke::FootprintDab;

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
    /// Reserved dry-media insoluble graphite channel (`RG16F`, density + burnish).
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
            paper_seed: 0x51A7_E90D,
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
