//! Hybrid 3-layer GPU watercolor medium (`WatercolorMedium`) implementing `MediumModule`
//! with live GPU brush reservoir, sparse multi-slab storage pools, conservative face-flux
//! pigment transport, granulation, edge darkening, backruns, and Kubelka-Munk dry baking.

use std::collections::HashSet;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use bytemuck::{Pod, Zeroable};
use engine_core::{
    LayerWetState, PigmentCatalog, PigmentGpuData, SupportMap, HALF_TILE_SIZE, MAX_PIGMENT_SLOTS,
    TILE_SIZE,
};
use engine_stroke::FootprintDab;
use glam::Vec2;

use crate::support_gpu::SupportGpuResources;
use crate::tile_pool::{
    SparseTileManager, TilePoolStats, MAX_DRY_RT_SLABS, TILE_FLAG_DRY_RT_NEEDS_INIT,
};
use crate::{DryingMode, MediumModule, TileChannelFamily, TileCoord, WatercolorSimParams};

pub const COMMON_WGSL: &str = include_str!("shaders/common.wgsl");
const BRUSH_DAB_WGSL: &str = include_str!("shaders/brush_dab.wgsl");
const FLUID_HALF_WGSL: &str = include_str!("shaders/fluid_half.wgsl");
const FLUID_FULL_WGSL: &str = include_str!("shaders/fluid_full.wgsl");
const PIGMENT_TRANSPORT_WGSL: &str = include_str!("shaders/pigment_transport.wgsl");
const BAKE_DRY_WGSL: &str = include_str!("shaders/bake_dry.wgsl");

const TILE_STAT_EDGE_TOP: u32 = 1 << 0;
const TILE_STAT_EDGE_RIGHT: u32 = 1 << 1;
const TILE_STAT_EDGE_BOTTOM: u32 = 1 << 2;
const TILE_STAT_EDGE_LEFT: u32 = 1 << 3;
const TILE_STAT_HAS_WET_PIGMENT: u32 = 1 << 4;

/// Simulation uniform block matching `SimUniforms` in `common.wgsl` (`64` bytes).
#[repr(C)]
#[derive(Copy, Clone, Debug, Pod, Zeroable)]
pub struct SimUniformsGpu {
    pub canvas_w: u32,
    pub canvas_h: u32,
    pub grid_w: u32,
    pub grid_h: u32,
    pub gravity: [f32; 2],
    pub dt_sec: f32,
    pub drying_rate: f32,
    pub granulation_strength: f32,
    pub edge_darkening_strength: f32,
    pub backrun_strength: f32,
    pub rewet_rate: f32,
    pub drying_mode: u32,
    pub paper_seed: u32,
    pub active_count: u32,
    pub step_index: u32,
}

#[repr(C)]
#[derive(Copy, Clone, Debug, Pod, Zeroable)]
struct DabDispatchUniformGpu {
    dab: FootprintDab,
    tile_offset: u32,
    tile_count: u32,
    wet_amount_override: f32,
    _pad2: u32,
}

#[repr(C)]
#[derive(Copy, Clone, Debug, Pod, Zeroable)]
struct PigmentTableGpu {
    slots: [PigmentGpuData; MAX_PIGMENT_SLOTS],
}

/// Snapshot of live GPU brush reservoir telemetry.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct BrushReservoirState {
    pub water_remaining: f32,
    pub pigment_remaining: f32,
}

impl Default for BrushReservoirState {
    fn default() -> Self {
        Self {
            water_remaining: 1.0,
            pigment_remaining: 1.0,
        }
    }
}

enum StagingState {
    Idle,
    Pending(Arc<AtomicBool>),
}

struct ReadbackSlot {
    buffer: wgpu::Buffer,
    state: StagingState,
}

/// GPU watercolor simulation module owning sparse multi-slab pools, compute pipelines,
/// live GPU brush reservoir, and physical cold-press support resources.
pub struct WatercolorMedium {
    tiles: SparseTileManager,
    support: SupportGpuResources,
    params: WatercolorSimParams,
    drying_mode: DryingMode,
    step_index: u32,
    steps_since_readback: u32,
    wet_state: LayerWetState,
    reservoir_state: BrushReservoirState,
    /// Per-tile consecutive dry readback count (prevents premature retirement).
    tile_dry_streak: Vec<u8>,
    /// Per-tile step index when last touched by a dab (grace period before dry retirement).
    tile_last_dab_step: Vec<u32>,

    // Uniforms & auxiliary buffers
    sim_uniform_buffer: wgpu::Buffer,
    pigment_uniform_buffer: wgpu::Buffer,
    reservoir_buffer: wgpu::Buffer,
    dab_dispatch_buffer: wgpu::Buffer,
    dab_dispatch_capacity: usize,
    dab_uniform_stride: usize,
    dab_tiles_buffer: wgpu::Buffer,
    dab_tiles_capacity: usize,
    bake_tiles_buffer: wgpu::Buffer,
    tile_stats_water_buffer: wgpu::Buffer,
    tile_stats_flags_buffer: wgpu::Buffer,
    readback_slots: [ReadbackSlot; 2],
    next_readback_slot: usize,

    // Compute pipelines & layouts
    dab_bgl: wgpu::BindGroupLayout,
    reservoir_prepare_pipeline: wgpu::ComputePipeline,
    apply_dab_pipeline: wgpu::ComputePipeline,
    reservoir_commit_pipeline: wgpu::ComputePipeline,
    wet_support_pipeline: wgpu::ComputePipeline,

    fluid_half_bgl: wgpu::BindGroupLayout,
    fluid_half_advect_pipeline: wgpu::ComputePipeline,
    fluid_half_div_pipeline: wgpu::ComputePipeline,
    fluid_half_jacobi_pipeline: wgpu::ComputePipeline,
    fluid_half_project_pipeline: wgpu::ComputePipeline,

    fluid_full_bgl: wgpu::BindGroupLayout,
    fluid_full_pipeline: wgpu::ComputePipeline,

    pigment_bgl: wgpu::BindGroupLayout,
    pigment_pipeline: wgpu::ComputePipeline,

    bake_bgl: wgpu::BindGroupLayout,
    bake_pipeline: wgpu::ComputePipeline,
}

impl WatercolorMedium {
    pub fn new(
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        canvas_width: u32,
        canvas_height: u32,
        support_map: &dyn SupportMap,
        catalog: &PigmentCatalog,
        params: WatercolorSimParams,
    ) -> Self {
        let tiles = SparseTileManager::new(device, canvas_width, canvas_height);
        let support = SupportGpuResources::upload(device, queue, support_map);
        let total_tiles = tiles.total_tiles() as usize;

        let sim_uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("watercolor_sim_uniform"),
            size: std::mem::size_of::<SimUniformsGpu>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let pigment_table = PigmentTableGpu {
            slots: catalog.to_gpu_slot_table(),
        };
        let pigment_uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("watercolor_pigment_table_uniform"),
            size: std::mem::size_of::<PigmentTableGpu>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        queue.write_buffer(
            &pigment_uniform_buffer,
            0,
            bytemuck::bytes_of(&pigment_table),
        );

        let reservoir_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("watercolor_brush_reservoir"),
            size: 64,
            usage: wgpu::BufferUsages::STORAGE
                | wgpu::BufferUsages::COPY_SRC
                | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        // Initialize reservoir with full neutral defaults.
        let init_res: [f32; 16] = [
            0.65, 0.65, 0.72, 0.0, 0.72, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        ];
        queue.write_buffer(&reservoir_buffer, 0, bytemuck::cast_slice(&init_res));

        let dab_uniform_stride =
            (device.limits().min_uniform_buffer_offset_alignment.max(256)) as usize;
        let dab_dispatch_capacity = 128usize;
        let dab_dispatch_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("watercolor_dab_dispatch_uniforms"),
            size: (dab_dispatch_capacity * dab_uniform_stride) as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let dab_tiles_capacity = 4096usize;
        let dab_tiles_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("watercolor_dab_tiles"),
            size: (dab_tiles_capacity * std::mem::size_of::<u32>()) as u64,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let bake_tiles_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("watercolor_bake_tiles"),
            size: (total_tiles.max(1) * std::mem::size_of::<u32>()) as u64,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let stats_bytes = (total_tiles.max(1) * std::mem::size_of::<u32>()) as u64;
        let tile_stats_water_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("watercolor_tile_stats_water"),
            size: stats_bytes,
            usage: wgpu::BufferUsages::STORAGE
                | wgpu::BufferUsages::COPY_SRC
                | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let tile_stats_flags_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("watercolor_tile_stats_flags"),
            size: stats_bytes,
            usage: wgpu::BufferUsages::STORAGE
                | wgpu::BufferUsages::COPY_SRC
                | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let staging_bytes = stats_bytes * 2 + 32;
        let make_slot = |label| ReadbackSlot {
            buffer: device.create_buffer(&wgpu::BufferDescriptor {
                label: Some(label),
                size: staging_bytes,
                usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
                mapped_at_creation: false,
            }),
            state: StagingState::Idle,
        };
        let readback_slots = [
            make_slot("watercolor_stats_staging_0"),
            make_slot("watercolor_stats_staging_1"),
        ];

        // Compile WGSL modules cleanly concatenated with shared `common.wgsl`.
        let dab_module = Self::create_shader(device, "brush_dab", BRUSH_DAB_WGSL);
        let fluid_half_module = Self::create_shader(device, "fluid_half", FLUID_HALF_WGSL);
        let fluid_full_module = Self::create_shader(device, "fluid_full", FLUID_FULL_WGSL);
        let pigment_module =
            Self::create_shader(device, "pigment_transport", PIGMENT_TRANSPORT_WGSL);
        let bake_module = Self::create_shader(device, "bake_dry", BAKE_DRY_WGSL);

        // --- Bind group layouts & compute pipelines ---
        let dab_bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("dab_bgl"),
            entries: &[
                bgl_uniform(0, false, None),
                bgl_uniform(1, false, None),
                bgl_uniform(
                    2,
                    true,
                    std::num::NonZeroU64::new(std::mem::size_of::<DabDispatchUniformGpu>() as u64),
                ),
                bgl_uniform(3, false, None),
                bgl_storage(4, true),
                bgl_storage(5, true),
                bgl_storage(6, false),
                bgl_storage(7, false),
                bgl_storage(8, false),
                bgl_storage(9, false),
                bgl_storage(10, false),
                bgl_tex2d(11),
                bgl_tex2d(12),
                bgl_sampler(13),
            ],
        });
        let dab_pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("dab_pl"),
            bind_group_layouts: &[Some(&dab_bgl)],
            immediate_size: 0,
        });
        let reservoir_prepare_pipeline =
            make_compute_pipeline(device, "reservoir_prepare_dab", &dab_pl, &dab_module);
        let apply_dab_pipeline =
            make_compute_pipeline(device, "apply_dab_tiles", &dab_pl, &dab_module);
        let reservoir_commit_pipeline =
            make_compute_pipeline(device, "reservoir_commit_dab", &dab_pl, &dab_module);
        let wet_support_pipeline =
            make_compute_pipeline(device, "wet_entire_support_pass", &dab_pl, &dab_module);

        let fluid_half_bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("fluid_half_bgl"),
            entries: &[
                bgl_uniform(0, false, None),
                bgl_uniform(1, false, None),
                bgl_storage(2, true),
                bgl_storage(3, true),
                bgl_storage(4, true),
                bgl_storage(5, true),
                bgl_storage(6, false),
                bgl_tex2d(7),
                bgl_tex2d(8),
                bgl_sampler(9),
            ],
        });
        let fluid_half_pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("fluid_half_pl"),
            bind_group_layouts: &[Some(&fluid_half_bgl)],
            immediate_size: 0,
        });
        let fluid_half_advect_pipeline = make_compute_pipeline(
            device,
            "fluid_half_advect_force",
            &fluid_half_pl,
            &fluid_half_module,
        );
        let fluid_half_div_pipeline = make_compute_pipeline(
            device,
            "fluid_half_divergence",
            &fluid_half_pl,
            &fluid_half_module,
        );
        let fluid_half_jacobi_pipeline = make_compute_pipeline(
            device,
            "fluid_half_jacobi",
            &fluid_half_pl,
            &fluid_half_module,
        );
        let fluid_half_project_pipeline = make_compute_pipeline(
            device,
            "fluid_half_project",
            &fluid_half_pl,
            &fluid_half_module,
        );

        let fluid_full_bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("fluid_full_bgl"),
            entries: &[
                bgl_uniform(0, false, None),
                bgl_uniform(1, false, None),
                bgl_storage(2, true),
                bgl_storage(3, true),
                bgl_storage(4, true),
                bgl_storage(5, true),
                bgl_storage(6, false),
                bgl_storage(7, false),
                bgl_storage(8, false),
                bgl_tex2d(9),
                bgl_tex2d(10),
                bgl_sampler(11),
            ],
        });
        let fluid_full_pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("fluid_full_pl"),
            bind_group_layouts: &[Some(&fluid_full_bgl)],
            immediate_size: 0,
        });
        let fluid_full_pipeline = make_compute_pipeline(
            device,
            "fluid_full_step",
            &fluid_full_pl,
            &fluid_full_module,
        );

        let pigment_bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("pigment_bgl"),
            entries: &[
                bgl_uniform(0, false, None),
                bgl_uniform(1, false, None),
                bgl_uniform(2, false, None),
                bgl_storage(3, true),
                bgl_storage(4, true),
                bgl_storage(5, true),
                bgl_storage(6, true),
                bgl_storage(7, true),
                bgl_storage(8, false),
                bgl_storage(9, false),
                bgl_storage(10, false),
                bgl_tex2d(11),
                bgl_tex2d(12),
                bgl_sampler(13),
            ],
        });
        let pigment_pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("pigment_pl"),
            bind_group_layouts: &[Some(&pigment_bgl)],
            immediate_size: 0,
        });
        let pigment_pipeline = make_compute_pipeline(
            device,
            "pigment_transport_step",
            &pigment_pl,
            &pigment_module,
        );

        let bake_bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("bake_bgl"),
            entries: &[
                bgl_uniform(0, false, None),
                bgl_uniform(1, false, None),
                bgl_storage(2, true),
                bgl_storage(3, true),
                bgl_storage(4, false),
                bgl_storage(5, false),
                bgl_storage(6, false),
                bgl_storage(7, false),
                bgl_storage(8, false),
                bgl_storage(9, false),
            ],
        });
        let bake_pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("bake_pl"),
            bind_group_layouts: &[Some(&bake_bgl)],
            immediate_size: 0,
        });
        let bake_pipeline = make_compute_pipeline(device, "bake_dry_tiles", &bake_pl, &bake_module);

        let mut medium = Self {
            tiles,
            support,
            params,
            drying_mode: DryingMode::Normal,
            step_index: 0,
            steps_since_readback: 0,
            wet_state: LayerWetState::Dry,
            reservoir_state: BrushReservoirState::default(),
            tile_dry_streak: vec![0u8; total_tiles],
            tile_last_dab_step: vec![0u32; total_tiles],
            sim_uniform_buffer,
            pigment_uniform_buffer,
            reservoir_buffer,
            dab_dispatch_buffer,
            dab_dispatch_capacity,
            dab_uniform_stride,
            dab_tiles_buffer,
            dab_tiles_capacity,
            bake_tiles_buffer,
            tile_stats_water_buffer,
            tile_stats_flags_buffer,
            readback_slots,
            next_readback_slot: 0,
            dab_bgl,
            reservoir_prepare_pipeline,
            apply_dab_pipeline,
            reservoir_commit_pipeline,
            wet_support_pipeline,
            fluid_half_bgl,
            fluid_half_advect_pipeline,
            fluid_half_div_pipeline,
            fluid_half_jacobi_pipeline,
            fluid_half_project_pipeline,
            fluid_full_bgl,
            fluid_full_pipeline,
            pigment_bgl,
            pigment_pipeline,
            bake_bgl,
            bake_pipeline,
        };
        medium.tiles.sync_gpu_metadata(queue);
        medium.write_sim_uniforms(queue, 1.0 / 60.0, 0);
        medium
    }

    fn create_shader(device: &wgpu::Device, label: &str, body: &str) -> wgpu::ShaderModule {
        let source = format!("{COMMON_WGSL}\n{body}");
        device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some(label),
            source: wgpu::ShaderSource::Wgsl(source.into()),
        })
    }

    /// Reinitialize sparse pools and support scale when switching canvas presets (2K / 4K).
    pub fn reset_for_canvas(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        canvas_width: u32,
        canvas_height: u32,
        support_map: &dyn SupportMap,
    ) {
        self.tiles = SparseTileManager::new(device, canvas_width, canvas_height);
        self.support = SupportGpuResources::upload(device, queue, support_map);
        self.params.paper_px_per_mm = support_map.descriptor().px_per_mm;
        self.params.paper_seed = support_map.descriptor().seed as u32;
        let total = self.tiles.total_tiles() as usize;
        self.tile_dry_streak = vec![0u8; total];
        self.tile_last_dab_step = vec![0u32; total];
        self.wet_state = LayerWetState::Dry;
        self.step_index = 0;
        self.steps_since_readback = 0;

        let stats_bytes = (total.max(1) * std::mem::size_of::<u32>()) as u64;
        self.bake_tiles_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("watercolor_bake_tiles"),
            size: stats_bytes,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        self.tile_stats_water_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("watercolor_tile_stats_water"),
            size: stats_bytes,
            usage: wgpu::BufferUsages::STORAGE
                | wgpu::BufferUsages::COPY_SRC
                | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        self.tile_stats_flags_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("watercolor_tile_stats_flags"),
            size: stats_bytes,
            usage: wgpu::BufferUsages::STORAGE
                | wgpu::BufferUsages::COPY_SRC
                | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let staging_bytes = stats_bytes * 2 + 32;
        for (i, slot) in self.readback_slots.iter_mut().enumerate() {
            slot.state = StagingState::Idle;
            slot.buffer = device.create_buffer(&wgpu::BufferDescriptor {
                label: Some(if i == 0 {
                    "watercolor_stats_staging_0"
                } else {
                    "watercolor_stats_staging_1"
                }),
                size: staging_bytes,
                usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
                mapped_at_creation: false,
            });
        }
        self.tiles.sync_gpu_metadata(queue);
        self.write_sim_uniforms(queue, 1.0 / 60.0, 0);
    }

    pub fn params(&self) -> WatercolorSimParams {
        self.params
    }

    pub fn set_params(&mut self, params: WatercolorSimParams) {
        self.params = params;
    }

    pub fn set_gravity(&mut self, tilt_x: f32, tilt_y: f32) {
        let g = Vec2::new(tilt_x, tilt_y).clamp(Vec2::splat(-1.0), Vec2::splat(1.0));
        self.params.gravity = [g.x, g.y];
    }

    pub fn drying_mode(&self) -> DryingMode {
        self.drying_mode
    }

    pub fn set_drying_mode(&mut self, mode: DryingMode) {
        self.drying_mode = mode;
        self.refresh_wet_state();
    }

    pub fn reservoir_state(&self) -> BrushReservoirState {
        self.reservoir_state
    }

    pub fn tile_stats(&self) -> TilePoolStats {
        let mut s = self.tiles.stats();
        s.vram_bytes += self.support.vram_bytes;
        s
    }

    pub fn active_tile_fraction(&self) -> f32 {
        let total = self.tiles.total_tiles().max(1) as f32;
        self.tiles.active_tiles().len() as f32 / total
    }

    pub fn support_gpu(&self) -> &SupportGpuResources {
        &self.support
    }

    pub fn tiles(&self) -> &SparseTileManager {
        &self.tiles
    }

    pub fn tiles_mut(&mut self) -> &mut SparseTileManager {
        &mut self.tiles
    }

    pub fn pigment_uniform_buffer(&self) -> &wgpu::Buffer {
        &self.pigment_uniform_buffer
    }

    pub fn dry_rt_slab_buffers(&self) -> [&wgpu::Buffer; MAX_DRY_RT_SLABS] {
        [
            self.tiles.dry_rt.slab_buffer(0),
            self.tiles.dry_rt.slab_buffer(1),
            self.tiles.dry_rt.slab_buffer(2),
            self.tiles.dry_rt.slab_buffer(3),
        ]
    }

    pub fn mark_all_tiles_dirty(&mut self) {
        self.tiles.mark_all_tiles_dirty();
    }

    pub fn flush_dirty_tiles_to_gpu(&mut self, queue: &wgpu::Queue) -> u32 {
        self.tiles.sync_gpu_metadata(queue);
        self.tiles.flush_dirty_tiles_to_gpu(queue)
    }

    fn refresh_wet_state(&mut self) {
        if self.tiles.active_tiles().is_empty() {
            self.wet_state = LayerWetState::Dry;
        } else if self.drying_mode == DryingMode::Paused {
            self.wet_state = LayerWetState::WetPaused;
        } else {
            self.wet_state = LayerWetState::WetActive;
        }
    }

    fn write_sim_uniforms(&self, queue: &wgpu::Queue, dt_sec: f32, active_count: u32) {
        let (cw, ch) = self.tiles.canvas_dims();
        let (gw, gh) = self.tiles.grid_dims();
        let u = SimUniformsGpu {
            canvas_w: cw,
            canvas_h: ch,
            grid_w: gw,
            grid_h: gh,
            gravity: self.params.gravity,
            dt_sec: dt_sec.clamp(0.002, 0.05),
            drying_rate: self.params.drying_rate,
            granulation_strength: self.params.granulation_strength,
            edge_darkening_strength: self.params.edge_darkening_strength,
            backrun_strength: self.params.backrun_strength,
            rewet_rate: self.params.rewet_rate,
            drying_mode: match self.drying_mode {
                DryingMode::Normal => 0,
                DryingMode::Paused => 1,
                DryingMode::InstantBurst => 2,
            },
            paper_seed: self.params.paper_seed,
            active_count,
            step_index: self.step_index,
        };
        queue.write_buffer(&self.sim_uniform_buffer, 0, bytemuck::bytes_of(&u));
    }

    fn ensure_dab_staging_capacity(
        &mut self,
        device: &wgpu::Device,
        dab_count: usize,
        tile_ref_count: usize,
    ) {
        if dab_count > self.dab_dispatch_capacity {
            let new_cap = dab_count.next_power_of_two().max(128);
            self.dab_dispatch_buffer = device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("watercolor_dab_dispatch_uniforms"),
                size: (new_cap * self.dab_uniform_stride) as u64,
                usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
                mapped_at_creation: false,
            });
            self.dab_dispatch_capacity = new_cap;
        }
        if tile_ref_count > self.dab_tiles_capacity {
            let new_cap = tile_ref_count.next_power_of_two().max(4096);
            self.dab_tiles_buffer = device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("watercolor_dab_tiles"),
                size: (new_cap * std::mem::size_of::<u32>()) as u64,
                usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
                mapped_at_creation: false,
            });
            self.dab_tiles_capacity = new_cap;
        }
    }

    fn create_dab_bind_group(&self, device: &wgpu::Device) -> wgpu::BindGroup {
        device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("dab_bg"),
            layout: &self.dab_bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: self.sim_uniform_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: self.support.uniform_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: wgpu::BindingResource::Buffer(wgpu::BufferBinding {
                        buffer: &self.dab_dispatch_buffer,
                        offset: 0,
                        size: std::num::NonZeroU64::new(
                            std::mem::size_of::<DabDispatchUniformGpu>() as u64,
                        ),
                    }),
                },
                wgpu::BindGroupEntry {
                    binding: 3,
                    resource: self.pigment_uniform_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 4,
                    resource: self.tiles.tile_table_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 5,
                    resource: self.dab_tiles_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 6,
                    resource: self.reservoir_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 7,
                    resource: self.tiles.fluid_full.read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 8,
                    resource: self
                        .tiles
                        .wet_conc_bank0()
                        .read_buffer()
                        .as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 9,
                    resource: self.tiles.settled_bank0().buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 10,
                    resource: self.tiles.fluid_half.read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 11,
                    resource: wgpu::BindingResource::TextureView(&self.support.height_view),
                },
                wgpu::BindGroupEntry {
                    binding: 12,
                    resource: wgpu::BindingResource::TextureView(&self.support.aux_view),
                },
                wgpu::BindGroupEntry {
                    binding: 13,
                    resource: wgpu::BindingResource::Sampler(&self.support.sampler),
                },
            ],
        })
    }

    fn create_fluid_half_bind_group(&self, device: &wgpu::Device) -> wgpu::BindGroup {
        device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("fluid_half_bg"),
            layout: &self.fluid_half_bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: self.sim_uniform_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: self.support.uniform_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: self.tiles.tile_table_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 3,
                    resource: self.tiles.active_tiles_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 4,
                    resource: self.tiles.fluid_full.read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 5,
                    resource: self.tiles.fluid_half.read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 6,
                    resource: self.tiles.fluid_half.write_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 7,
                    resource: wgpu::BindingResource::TextureView(&self.support.height_view),
                },
                wgpu::BindGroupEntry {
                    binding: 8,
                    resource: wgpu::BindingResource::TextureView(&self.support.aux_view),
                },
                wgpu::BindGroupEntry {
                    binding: 9,
                    resource: wgpu::BindingResource::Sampler(&self.support.sampler),
                },
            ],
        })
    }

    fn create_fluid_full_bind_group(&self, device: &wgpu::Device) -> wgpu::BindGroup {
        device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("fluid_full_bg"),
            layout: &self.fluid_full_bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: self.sim_uniform_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: self.support.uniform_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: self.tiles.tile_table_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 3,
                    resource: self.tiles.active_tiles_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 4,
                    resource: self.tiles.fluid_half.read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 5,
                    resource: self.tiles.fluid_full.read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 6,
                    resource: self.tiles.fluid_full.write_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 7,
                    resource: self.tile_stats_water_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 8,
                    resource: self.tile_stats_flags_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 9,
                    resource: wgpu::BindingResource::TextureView(&self.support.height_view),
                },
                wgpu::BindGroupEntry {
                    binding: 10,
                    resource: wgpu::BindingResource::TextureView(&self.support.aux_view),
                },
                wgpu::BindGroupEntry {
                    binding: 11,
                    resource: wgpu::BindingResource::Sampler(&self.support.sampler),
                },
            ],
        })
    }

    fn create_pigment_bind_group(&self, device: &wgpu::Device) -> wgpu::BindGroup {
        device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("pigment_bg"),
            layout: &self.pigment_bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: self.sim_uniform_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: self.support.uniform_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: self.pigment_uniform_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 3,
                    resource: self.tiles.tile_table_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 4,
                    resource: self.tiles.active_tiles_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 5,
                    resource: self.tiles.fluid_half.read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 6,
                    resource: self.tiles.fluid_full.read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 7,
                    resource: self
                        .tiles
                        .wet_conc_bank0()
                        .read_buffer()
                        .as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 8,
                    resource: self
                        .tiles
                        .wet_conc_bank0()
                        .write_buffer()
                        .as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 9,
                    resource: self.tiles.settled_bank0().buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 10,
                    resource: self.tile_stats_flags_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 11,
                    resource: wgpu::BindingResource::TextureView(&self.support.height_view),
                },
                wgpu::BindGroupEntry {
                    binding: 12,
                    resource: wgpu::BindingResource::TextureView(&self.support.aux_view),
                },
                wgpu::BindGroupEntry {
                    binding: 13,
                    resource: wgpu::BindingResource::Sampler(&self.support.sampler),
                },
            ],
        })
    }

    fn create_bake_bind_group(&self, device: &wgpu::Device) -> wgpu::BindGroup {
        device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("bake_dry_bg"),
            layout: &self.bake_bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: self.sim_uniform_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: self.pigment_uniform_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: self.tiles.tile_table_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 3,
                    resource: self.bake_tiles_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 4,
                    resource: self
                        .tiles
                        .wet_conc_bank0()
                        .read_buffer()
                        .as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 5,
                    resource: self.tiles.settled_bank0().buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 6,
                    resource: self.tiles.dry_rt.slab_buffer(0).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 7,
                    resource: self.tiles.dry_rt.slab_buffer(1).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 8,
                    resource: self.tiles.dry_rt.slab_buffer(2).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 9,
                    resource: self.tiles.dry_rt.slab_buffer(3).as_entire_binding(),
                },
            ],
        })
    }

    /// Pre-wet the entire cotton paper support uniformly (`wet_entire_support`).
    pub fn wet_entire_support(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        amount: f32,
    ) {
        let total = self.tiles.total_tiles();
        let all_tiles: Vec<u32> = (0..total).collect();
        for &idx in &all_tiles {
            self.tiles.ensure_wet_tile(idx, device, encoder);
            self.tile_dry_streak[idx as usize] = 0;
            self.tile_last_dab_step[idx as usize] = self.step_index;
        }
        self.tiles.sync_gpu_metadata(queue);
        self.ensure_dab_staging_capacity(device, 1, all_tiles.len());

        let disp = DabDispatchUniformGpu {
            dab: FootprintDab::zeroed(),
            tile_offset: 0,
            tile_count: all_tiles.len() as u32,
            wet_amount_override: amount.clamp(0.05, 1.2),
            _pad2: 0,
        };
        queue.write_buffer(&self.dab_dispatch_buffer, 0, bytemuck::bytes_of(&disp));
        queue.write_buffer(&self.dab_tiles_buffer, 0, bytemuck::cast_slice(&all_tiles));
        self.write_sim_uniforms(queue, 1.0 / 60.0, total);

        let bg = self.create_dab_bind_group(device);
        {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("wet_entire_support_pass"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.wet_support_pipeline);
            pass.set_bind_group(0, &bg, &[0]);
            pass.dispatch_workgroups(TILE_SIZE / 8, TILE_SIZE / 8, total);
        }
        self.tiles.mark_all_tiles_dirty();
        self.refresh_wet_state();
    }

    /// Execute accelerated physical drying burst (~30 sub-steps with damped velocity & 18x
    /// evaporation so organic granulation and edge darkening settle naturally), followed by
    /// clean baking into `dry_RT` + `settled_conc` and release of all active wet tile buffers.
    pub fn dry_instantly(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        if self.tiles.active_tiles().is_empty() {
            self.wet_state = LayerWetState::Dry;
            return;
        }

        let prev_mode = self.drying_mode;
        self.drying_mode = DryingMode::InstantBurst;

        // Run 30 accelerated physical burst steps (~18x evaporation, damped velocity)
        // in compact GPU batches so granulation and coffee-ring edges mature naturally!
        const BURST_STEPS: u32 = 30;
        const BURST_DT: f32 = 1.0 / 30.0;
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("instant_dry_burst"),
        });
        for _ in 0..BURST_STEPS {
            self.step_simulation(device, queue, &mut enc, BURST_DT);
        }
        queue.submit(Some(enc.finish()));

        // Bake all remaining active tiles cleanly into multi-slab `dry_RT` + liftable `settled_conc`,
        // then free all transient wet fluid/conc buffers!
        let to_bake: Vec<u32> = self.tiles.active_tiles().to_vec();
        self.bake_and_retire_tiles(device, queue, &to_bake);

        // Restore non-burst drying mode (`Paused` stays paused for future strokes if user toggled it).
        self.drying_mode = if prev_mode == DryingMode::Paused {
            DryingMode::Paused
        } else {
            DryingMode::Normal
        };
        self.refresh_wet_state();
        log::debug!(
            "dry_instantly completed: baked {} tiles, active_tiles={}, wet_state={:?}",
            to_bake.len(),
            self.tiles.active_tiles().len(),
            self.wet_state
        );
    }

    /// Bake specified tiles into `dry_RT` (Kubelka 1948) + liftable `settled_conc`, then release
    /// their transient wet buffers (`FluidHalf`, `FluidFull`, `WetConc`).
    fn bake_and_retire_tiles(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        tile_indices: &[u32],
    ) {
        if tile_indices.is_empty() {
            return;
        }
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("bake_and_retire_tiles"),
        });

        for &idx in tile_indices {
            self.tiles
                .ensure_channel_family(idx, TileChannelFamily::DryRt, device, &mut enc);
        }
        self.tiles.sync_gpu_metadata(queue);

        queue.write_buffer(
            &self.bake_tiles_buffer,
            0,
            bytemuck::cast_slice(tile_indices),
        );
        self.write_sim_uniforms(queue, 1.0 / 60.0, tile_indices.len() as u32);

        let bg = self.create_bake_bind_group(device);
        {
            let mut pass = enc.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("bake_dry_tiles_pass"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.bake_pipeline);
            pass.set_bind_group(0, &bg, &[]);
            pass.dispatch_workgroups(TILE_SIZE / 8, TILE_SIZE / 8, tile_indices.len() as u32);
        }
        queue.submit(Some(enc.finish()));

        // Mark `DryRt` initialized so future glazes compose on top instead of overwriting,
        // and retire wet fluid/conc slots back to the sparse pools!
        self.tiles.mark_dry_rt_initialized(tile_indices);
        for &idx in tile_indices {
            self.tiles.retire_wet_tile(idx);
            if let Some(s) = self.tile_dry_streak.get_mut(idx as usize) {
                *s = 0;
            }
        }
        self.tiles.sync_gpu_metadata(queue);
        self.refresh_wet_state();
    }

    /// Non-blocking poll of any completed async tile-stats & reservoir readback,
    /// expanding sparse frontier tiles and retiring fully dry tiles with zero GPU stalls.
    pub fn poll_async_readback(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        let _ = device.poll(wgpu::PollType::Poll);
        let mut completed_idx = None;
        for (i, slot) in self.readback_slots.iter().enumerate() {
            if let StagingState::Pending(flag) = &slot.state {
                if flag.load(Ordering::Acquire) {
                    completed_idx = Some(i);
                    break;
                }
            }
        }
        if let Some(slot_idx) = completed_idx {
            self.consume_mapped_readback(slot_idx, device, queue);
        }
    }

    /// Encode a non-blocking copy of `tile_stats` + `reservoir` into an idle staging buffer
    /// and schedule `map_async` once the encoder is submitted. Returns slot index to map after submit.
    pub fn encode_stats_readback_if_due(
        &mut self,
        encoder: &mut wgpu::CommandEncoder,
        force: bool,
    ) -> Option<usize> {
        if self.tiles.active_tiles().is_empty() && !force {
            return None;
        }
        if !force && self.steps_since_readback < 4 {
            return None;
        }
        for offset in 0..2 {
            let idx = (self.next_readback_slot + offset) % 2;
            if matches!(self.readback_slots[idx].state, StagingState::Idle) {
                let total = self.tiles.total_tiles() as u64;
                let stats_bytes = total.max(1) * 4;
                encoder.copy_buffer_to_buffer(
                    &self.tile_stats_water_buffer,
                    0,
                    &self.readback_slots[idx].buffer,
                    0,
                    stats_bytes,
                );
                encoder.copy_buffer_to_buffer(
                    &self.tile_stats_flags_buffer,
                    0,
                    &self.readback_slots[idx].buffer,
                    stats_bytes,
                    stats_bytes,
                );
                encoder.copy_buffer_to_buffer(
                    &self.reservoir_buffer,
                    0,
                    &self.readback_slots[idx].buffer,
                    stats_bytes * 2,
                    32,
                );
                self.next_readback_slot = (idx + 1) % 2;
                self.steps_since_readback = 0;
                return Some(idx);
            }
        }
        None
    }

    /// Start async mapping for a staging slot right after `queue.submit`.
    pub fn arm_stats_readback(&mut self, slot_idx: usize) {
        let flag = Arc::new(AtomicBool::new(false));
        let flag_cb = Arc::clone(&flag);
        self.readback_slots[slot_idx]
            .buffer
            .slice(..)
            .map_async(wgpu::MapMode::Read, move |res| {
                if res.is_ok() {
                    flag_cb.store(true, Ordering::Release);
                }
            });
        self.readback_slots[slot_idx].state = StagingState::Pending(flag);
    }

    /// Blocking sync of tile stats & frontier expansion (used in headless tests / validation).
    pub fn sync_tile_stats_blocking(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        // First drain any already-pending readback.
        let mut drained = false;
        for i in 0..2 {
            if matches!(self.readback_slots[i].state, StagingState::Pending(_)) {
                let _ = device.poll(wgpu::PollType::wait_indefinitely());
                if let StagingState::Pending(flag) = &self.readback_slots[i].state {
                    if flag.load(Ordering::Acquire) {
                        self.consume_mapped_readback(i, device, queue);
                        drained = true;
                    }
                }
            }
        }
        if !drained && !self.tiles.active_tiles().is_empty() {
            let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("sync_tile_stats_blocking"),
            });
            if let Some(slot_idx) = self.encode_stats_readback_if_due(&mut enc, true) {
                queue.submit(Some(enc.finish()));
                self.arm_stats_readback(slot_idx);
                let _ = device.poll(wgpu::PollType::wait_indefinitely());
                self.consume_mapped_readback(slot_idx, device, queue);
            }
        }
    }

    fn consume_mapped_readback(
        &mut self,
        slot_idx: usize,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
    ) {
        let total = self.tiles.total_tiles() as usize;
        let stats_bytes = total.max(1) * 4;

        let (water_vec, flags_vec, res_floats) = {
            let Ok(view) = self.readback_slots[slot_idx]
                .buffer
                .slice(..)
                .get_mapped_range()
            else {
                self.readback_slots[slot_idx].state = StagingState::Idle;
                return;
            };
            let water_slice: &[u32] = bytemuck::cast_slice(&view[0..stats_bytes]);
            let flags_slice: &[u32] = bytemuck::cast_slice(&view[stats_bytes..stats_bytes * 2]);
            let res_slice: &[f32] =
                bytemuck::cast_slice(&view[stats_bytes * 2..stats_bytes * 2 + 32]);
            (
                water_slice.to_vec(),
                flags_slice.to_vec(),
                [
                    res_slice[0],
                    res_slice[1],
                    res_slice[2],
                    res_slice[4],
                    res_slice[5],
                    res_slice[6],
                    res_slice[7],
                ],
            )
        };
        self.readback_slots[slot_idx].buffer.unmap();
        self.readback_slots[slot_idx].state = StagingState::Idle;

        // Update live reservoir telemetry snapshot.
        let init_w = res_floats[1].max(0.01);
        let init_p = res_floats[2].max(0.01);
        let total_p = (res_floats[3] + res_floats[4] + res_floats[5] + res_floats[6]).max(0.0);
        self.reservoir_state = BrushReservoirState {
            water_remaining: (res_floats[0] / init_w).clamp(0.0, 1.0),
            pigment_remaining: (total_p / init_p).clamp(0.0, 1.0),
        };

        let (gw, gh) = self.tiles.grid_dims();
        let active_snapshot: Vec<u32> = self.tiles.active_tiles().to_vec();
        let mut to_expand: Vec<u32> = Vec::new();
        let mut to_retire: Vec<u32> = Vec::new();
        let active_lookup: HashSet<u32> = active_snapshot.iter().copied().collect();

        for &tile_idx in &active_snapshot {
            let idx = tile_idx as usize;
            let max_w = water_vec[idx];
            let f = flags_vec[idx];
            let coord = self.tiles.tile_coord(tile_idx);

            // Expand sparse wet frontier seamlessly whenever wet fluid approaches a tile border!
            if (f & TILE_STAT_EDGE_TOP) != 0 && coord.ty > 0 {
                let nb = (coord.ty - 1) * gw + coord.tx;
                if !active_lookup.contains(&nb) {
                    to_expand.push(nb);
                }
            }
            if (f & TILE_STAT_EDGE_RIGHT) != 0 && coord.tx + 1 < gw {
                let nb = coord.ty * gw + (coord.tx + 1);
                if !active_lookup.contains(&nb) {
                    to_expand.push(nb);
                }
            }
            if (f & TILE_STAT_EDGE_BOTTOM) != 0 && coord.ty + 1 < gh {
                let nb = (coord.ty + 1) * gw + coord.tx;
                if !active_lookup.contains(&nb) {
                    to_expand.push(nb);
                }
            }
            if (f & TILE_STAT_EDGE_LEFT) != 0 && coord.tx > 0 {
                let nb = coord.ty * gw + (coord.tx - 1);
                if !active_lookup.contains(&nb) {
                    to_expand.push(nb);
                }
            }

            // Retire tile cleanly once water & wet pigment drop to zero after grace period.
            let recently_dabbed = self.step_index.saturating_sub(self.tile_last_dab_step[idx]) < 8;
            if max_w == 0 && (f & TILE_STAT_HAS_WET_PIGMENT) == 0 && !recently_dabbed {
                self.tile_dry_streak[idx] = self.tile_dry_streak[idx].saturating_add(1);
                if self.tile_dry_streak[idx] >= 2 {
                    to_retire.push(tile_idx);
                }
            } else {
                self.tile_dry_streak[idx] = 0;
            }
        }

        if !to_expand.is_empty() {
            to_expand.sort_unstable();
            to_expand.dedup();
            let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("expand_wet_frontier"),
            });
            for &nb in &to_expand {
                self.tiles.ensure_wet_tile(nb, device, &mut enc);
                self.tile_dry_streak[nb as usize] = 0;
                self.tile_last_dab_step[nb as usize] = self.step_index;
            }
            self.tiles.sync_gpu_metadata(queue);
            queue.submit(Some(enc.finish()));
        }

        if !to_retire.is_empty() {
            self.bake_and_retire_tiles(device, queue, &to_retire);
        }

        self.refresh_wet_state();
    }
}

impl MediumModule for WatercolorMedium {
    fn id(&self) -> &'static str {
        "watercolor"
    }

    fn wet_state(&self) -> LayerWetState {
        self.wet_state
    }

    fn active_tile_count(&self) -> u32 {
        self.tiles.active_tiles().len() as u32
    }

    fn total_tile_count(&self) -> u32 {
        self.tiles.total_tiles()
    }

    fn estimated_vram_bytes(&self) -> u64 {
        self.tile_stats().vram_bytes
    }

    fn apply_dabs(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        dabs: &[FootprintDab],
    ) {
        if dabs.is_empty() {
            return;
        }
        let (cw, ch) = self.tiles.canvas_dims();
        let (gw, gh) = self.tiles.grid_dims();

        let mut dispatch_list: Vec<DabDispatchUniformGpu> = Vec::with_capacity(dabs.len());
        let mut flat_dab_tiles: Vec<u32> = Vec::with_capacity(dabs.len() * 4);
        let mut touched_set: HashSet<u32> = HashSet::new();

        for dab in dabs {
            let r_max = dab.radius_major.max(dab.radius_minor).max(2.0) * 1.28 + 4.0;
            let min_x = (dab.pos[0] - r_max).floor().max(0.0) as u32;
            let min_y = (dab.pos[1] - r_max).floor().max(0.0) as u32;
            let max_x = (dab.pos[0] + r_max).ceil().clamp(0.0, (cw - 1) as f32) as u32;
            let max_y = (dab.pos[1] + r_max).ceil().clamp(0.0, (ch - 1) as f32) as u32;

            let tx0 = (min_x / TILE_SIZE).min(gw - 1);
            let ty0 = (min_y / TILE_SIZE).min(gh - 1);
            let tx1 = (max_x / TILE_SIZE).min(gw - 1);
            let ty1 = (max_y / TILE_SIZE).min(gh - 1);

            let tile_offset = flat_dab_tiles.len() as u32;
            for ty in ty0..=ty1 {
                for tx in tx0..=tx1 {
                    let idx = ty * gw + tx;
                    flat_dab_tiles.push(idx);
                    touched_set.insert(idx);
                }
            }
            let tile_count = flat_dab_tiles.len() as u32 - tile_offset;

            // Allocate a 1-tile wet halo around each dab footprint so immediate spreading never clips.
            let htx0 = tx0.saturating_sub(1);
            let hty0 = ty0.saturating_sub(1);
            let htx1 = (tx1 + 1).min(gw - 1);
            let hty1 = (ty1 + 1).min(gh - 1);
            for ty in hty0..=hty1 {
                for tx in htx0..=htx1 {
                    let idx = ty * gw + tx;
                    self.tiles.ensure_wet_tile(idx, device, encoder);
                    self.tile_dry_streak[idx as usize] = 0;
                    self.tile_last_dab_step[idx as usize] = self.step_index;
                }
            }

            dispatch_list.push(DabDispatchUniformGpu {
                dab: *dab,
                tile_offset,
                tile_count,
                wet_amount_override: 0.0,
                _pad2: 0,
            });
        }

        for idx in touched_set {
            self.tiles.mark_tile_dirty(idx);
        }
        self.tiles.sync_gpu_metadata(queue);
        self.ensure_dab_staging_capacity(device, dispatch_list.len(), flat_dab_tiles.len());

        // Pack all dab uniform slots at `dab_uniform_stride` dynamic alignment.
        let mut packed_uniforms = vec![0u8; dispatch_list.len() * self.dab_uniform_stride];
        for (i, disp) in dispatch_list.iter().enumerate() {
            let start = i * self.dab_uniform_stride;
            let bytes = bytemuck::bytes_of(disp);
            packed_uniforms[start..start + bytes.len()].copy_from_slice(bytes);
        }
        queue.write_buffer(&self.dab_dispatch_buffer, 0, &packed_uniforms);
        if !flat_dab_tiles.is_empty() {
            queue.write_buffer(
                &self.dab_tiles_buffer,
                0,
                bytemuck::cast_slice(&flat_dab_tiles),
            );
        }
        self.write_sim_uniforms(queue, 1.0 / 60.0, self.tiles.active_tiles().len() as u32);

        let bg = self.create_dab_bind_group(device);
        {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("brush_dab_batch_pass"),
                timestamp_writes: None,
            });
            for (i, disp) in dispatch_list.iter().enumerate() {
                if disp.tile_count == 0 {
                    continue;
                }
                let dyn_offset = (i * self.dab_uniform_stride) as u32;

                pass.set_pipeline(&self.reservoir_prepare_pipeline);
                pass.set_bind_group(0, &bg, &[dyn_offset]);
                pass.dispatch_workgroups(1, 1, 1);

                pass.set_pipeline(&self.apply_dab_pipeline);
                pass.set_bind_group(0, &bg, &[dyn_offset]);
                pass.dispatch_workgroups(TILE_SIZE / 8, TILE_SIZE / 8, disp.tile_count);

                pass.set_pipeline(&self.reservoir_commit_pipeline);
                pass.set_bind_group(0, &bg, &[dyn_offset]);
                pass.dispatch_workgroups(1, 1, 1);
            }
        }

        // Update optimistic CPU reservoir telemetry immediately for stroke start.
        if let Some(last) = dabs.last() {
            if (last.flags & engine_stroke::DAB_FLAG_STROKE_START) != 0 {
                self.reservoir_state = BrushReservoirState {
                    water_remaining: 1.0,
                    pigment_remaining: if last.pigment_load > 0.0 { 1.0 } else { 0.0 },
                };
            }
        }
        self.refresh_wet_state();
    }

    fn step_simulation(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        dt_sec: f32,
    ) {
        let active_count = self.tiles.active_tiles().len() as u32;
        if active_count == 0 {
            self.wet_state = LayerWetState::Dry;
            return;
        }

        self.step_index = self.step_index.wrapping_add(1);
        self.steps_since_readback = self.steps_since_readback.saturating_add(1);
        self.tiles.sync_gpu_metadata(queue);
        self.write_sim_uniforms(queue, dt_sec, active_count);

        // Clear per-tile stats before Pass B & Pass C populate fresh maxima & frontier flags.
        encoder.clear_buffer(&self.tile_stats_water_buffer, 0, None);
        encoder.clear_buffer(&self.tile_stats_flags_buffer, 0, None);

        // --- Pass A: Half-res (32x32) shallow-water velocity, divergence, Jacobi pressure & projection ---
        let half_wg = HALF_TILE_SIZE / 8; // 4x4 workgroups of 8x8 = 32x32 half-cells per tile
        {
            let bg = self.create_fluid_half_bind_group(device);
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("fluid_half_advect_force"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.fluid_half_advect_pipeline);
            pass.set_bind_group(0, &bg, &[]);
            pass.dispatch_workgroups(half_wg, half_wg, active_count);
        }
        self.tiles.fluid_half.swap();

        {
            let bg = self.create_fluid_half_bind_group(device);
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("fluid_half_divergence"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.fluid_half_div_pipeline);
            pass.set_bind_group(0, &bg, &[]);
            pass.dispatch_workgroups(half_wg, half_wg, active_count);
        }
        self.tiles.fluid_half.swap();

        // 6 Jacobi relaxation iterations (even count, alternating ping-pong cleanly).
        for _ in 0..6 {
            let bg = self.create_fluid_half_bind_group(device);
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("fluid_half_jacobi"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.fluid_half_jacobi_pipeline);
            pass.set_bind_group(0, &bg, &[]);
            pass.dispatch_workgroups(half_wg, half_wg, active_count);
            drop(pass);
            self.tiles.fluid_half.swap();
        }

        {
            let bg = self.create_fluid_half_bind_group(device);
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("fluid_half_project"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.fluid_half_project_pipeline);
            pass.set_bind_group(0, &bg, &[]);
            pass.dispatch_workgroups(half_wg, half_wg, active_count);
        }
        self.tiles.fluid_half.swap();

        // --- Pass B: Full-res (64x64) free water, capillary absorption, wet mask, backruns & evaporation ---
        let full_wg = TILE_SIZE / 8; // 8x8 workgroups of 8x8 = 64x64 pixels per tile
        {
            let bg = self.create_fluid_full_bind_group(device);
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("fluid_full_step"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.fluid_full_pipeline);
            pass.set_bind_group(0, &bg, &[]);
            pass.dispatch_workgroups(full_wg, full_wg, active_count);
        }
        self.tiles.fluid_full.swap();

        // --- Pass C: Full-res (64x64) conservative face-flux pigment transport, granulation & rewetting ---
        {
            let bg = self.create_pigment_bind_group(device);
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("pigment_transport_step"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.pigment_pipeline);
            pass.set_bind_group(0, &bg, &[]);
            pass.dispatch_workgroups(full_wg, full_wg, active_count);
        }
        self.tiles.wet_conc_bank0_mut().swap();

        self.tiles.mark_active_tiles_dirty();
        self.refresh_wet_state();
    }

    fn clear(&mut self, queue: &wgpu::Queue) {
        // Note: `clear_with_device` also shrinks oversized pools; when only `queue` is available,
        // zero existing pools and reset tile table cleanly.
        self.tiles.mark_all_tiles_dirty();
        let total = self.tiles.total_tiles() as usize;
        self.tile_dry_streak.fill(0);
        self.tile_last_dab_step.fill(0);
        self.wet_state = LayerWetState::Dry;
        self.step_index = 0;
        self.steps_since_readback = 0;
        let active: Vec<u32> = self.tiles.active_tiles().to_vec();
        for idx in active {
            self.tiles.retire_wet_tile(idx);
        }
        let init_res: [f32; 16] = [
            0.65, 0.65, 0.72, 0.0, 0.72, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        ];
        queue.write_buffer(&self.reservoir_buffer, 0, bytemuck::cast_slice(&init_res));
        self.reservoir_state = BrushReservoirState::default();
        self.tiles.sync_gpu_metadata(queue);
        let _ = total;
    }
}

impl WatercolorMedium {
    /// Full GPU clear releasing and shrinking all wet, settled, and dry tile pools.
    pub fn clear_with_device(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        self.tiles.clear_all(device, queue);
        self.tile_dry_streak.fill(0);
        self.tile_last_dab_step.fill(0);
        self.wet_state = LayerWetState::Dry;
        self.step_index = 0;
        self.steps_since_readback = 0;
        let init_res: [f32; 16] = [
            0.65, 0.65, 0.72, 0.0, 0.72, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        ];
        queue.write_buffer(&self.reservoir_buffer, 0, bytemuck::cast_slice(&init_res));
        self.reservoir_state = BrushReservoirState::default();
        self.write_sim_uniforms(queue, 1.0 / 60.0, 0);
    }

    /// Helper to query whether a canvas tile currently has `DryRt` allocated (useful in unit tests).
    pub fn tile_has_dry_rt(&self, coord: TileCoord) -> bool {
        self.tiles
            .tile_index(coord)
            .and_then(|idx| self.tiles.entries().get(idx as usize))
            .map(|e| {
                e.dry_rt_slot != crate::tile_pool::UNALLOCATED_SLOT
                    && (e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0
            })
            .unwrap_or(false)
    }
}

fn bgl_uniform(
    binding: u32,
    has_dynamic_offset: bool,
    min_binding_size: Option<std::num::NonZeroU64>,
) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry {
        binding,
        visibility: wgpu::ShaderStages::COMPUTE,
        ty: wgpu::BindingType::Buffer {
            ty: wgpu::BufferBindingType::Uniform,
            has_dynamic_offset,
            min_binding_size,
        },
        count: None,
    }
}

fn bgl_storage(binding: u32, read_only: bool) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry {
        binding,
        visibility: wgpu::ShaderStages::COMPUTE,
        ty: wgpu::BindingType::Buffer {
            ty: wgpu::BufferBindingType::Storage { read_only },
            has_dynamic_offset: false,
            min_binding_size: None,
        },
        count: None,
    }
}

fn bgl_tex2d(binding: u32) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry {
        binding,
        visibility: wgpu::ShaderStages::COMPUTE,
        ty: wgpu::BindingType::Texture {
            sample_type: wgpu::TextureSampleType::Float { filterable: true },
            view_dimension: wgpu::TextureViewDimension::D2,
            multisampled: false,
        },
        count: None,
    }
}

fn bgl_sampler(binding: u32) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry {
        binding,
        visibility: wgpu::ShaderStages::COMPUTE,
        ty: wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
        count: None,
    }
}

fn make_compute_pipeline(
    device: &wgpu::Device,
    entry_point: &str,
    layout: &wgpu::PipelineLayout,
    module: &wgpu::ShaderModule,
) -> wgpu::ComputePipeline {
    device.create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
        label: Some(entry_point),
        layout: Some(layout),
        module,
        entry_point: Some(entry_point),
        compilation_options: wgpu::PipelineCompilationOptions::default(),
        cache: None,
    })
}
