//! Hybrid 3-layer GPU watercolor & insoluble dry graphite medium (`WatercolorMedium`)
//! implementing `MediumModule` with live 16-slot GPU brush reservoir, 4 lazy pigment banks,
//! sparse `RG16F` graphite + kneaded eraser, conservative face-flux pigment transport,
//! granulation, edge darkening, backruns, and Kubelka-Munk dry baking (ADR-0003/0004/0005).

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;

/// Monotonic generation bumped whenever `write_pigment_table_buffer` updates custom pigment slots
/// so `CeramicMixingTray` knows when to re-render the full tray instead of only its dirty bbox.
pub(crate) static PIGMENT_TABLE_GEN: AtomicU64 = AtomicU64::new(0);

use bytemuck::{Pod, Zeroable};
use engine_core::{
    BrushDynamics, LayerWetState, PigmentCatalog, PigmentGpuData, PigmentRecipe, SupportMap,
    ToolKind, HALF_TILE_SIZE, MAX_PIGMENT_SLOTS, MAX_SLOT_BANKS, TILE_SIZE,
};
use engine_stroke::{
    FootprintDab, DAB_FLAG_DRY_MEDIA, DAB_FLAG_ERASE_GRAPHITE, DAB_FLAG_GOUACHE_BODY,
    DAB_FLAG_LIFTING, DAB_FLAG_MASK_APPLY, DAB_FLAG_MASK_REMOVE,
};
use glam::Vec2;

use crate::support_gpu::SupportGpuResources;
use crate::tile_pool::{
    SparseTileManager, TileBitset, TilePoolStats, MAX_DRY_RT_SLABS, TILE_FLAG_DRY_RT_NEEDS_INIT,
    UNALLOCATED_SLOT,
};
use crate::{
    DryingMode, MediumKind, MediumModule, OpticalDescriptor, TileChannelFamily, TileCoord,
    WatercolorSimParams,
};

pub const COMMON_WGSL: &str = include_str!("shaders/common.wgsl");

/// GPU pass a footprint dab is routed to inside `apply_dabs`.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
enum DabRoute {
    Watercolor,
    Graphite,
    /// Masking-fluid apply/remove (ADR-0009): writes only the `R8` reserve channel.
    Mask,
}

/// `true` when `dab` applies or removes masking fluid (ADR-0009).
#[inline]
pub fn is_mask_dab(dab: &FootprintDab) -> bool {
    (dab.flags & (DAB_FLAG_MASK_APPLY | DAB_FLAG_MASK_REMOVE)) != 0
        || dab.tool_kind == ToolKind::MaskingFluid as u32
        || dab.tool_kind == ToolKind::MaskRemover as u32
}

/// `true` when `dab` rubs masking fluid off (ADR-0009).
#[inline]
pub fn is_mask_remove_dab(dab: &FootprintDab) -> bool {
    (dab.flags & DAB_FLAG_MASK_REMOVE) != 0 || dab.tool_kind == ToolKind::MaskRemover as u32
}
const BRUSH_DAB_WGSL: &str = include_str!("shaders/brush_dab.wgsl");
const GRAPHITE_DAB_WGSL: &str = include_str!("shaders/graphite_dab.wgsl");
const FLUID_HALF_WGSL: &str = include_str!("shaders/fluid_half.wgsl");
const FLUID_FULL_WGSL: &str = include_str!("shaders/fluid_full.wgsl");
const PIGMENT_TRANSPORT_WGSL: &str = include_str!("shaders/pigment_transport.wgsl");
const PIGMENT_TRANSPORT_MULTI_WGSL: &str = include_str!("shaders/pigment_transport_multi.wgsl");
const BAKE_DRY_WGSL: &str = include_str!("shaders/bake_dry.wgsl");

const TILE_STAT_EDGE_TOP: u32 = 1 << 0;
const TILE_STAT_EDGE_RIGHT: u32 = 1 << 1;
const TILE_STAT_EDGE_BOTTOM: u32 = 1 << 2;
const TILE_STAT_EDGE_LEFT: u32 = 1 << 3;
const TILE_STAT_HAS_WET_PIGMENT: u32 = 1 << 4;
const TILE_STAT_HAS_SETTLED_SHIFT: u32 = 8;
const TILE_STAT_CHECKED_SETTLED_SHIFT: u32 = 12;
const SIM_FLAG_HAS_MASK: u32 = 1 << 16;
const UPLOAD_RING_INITIAL_BYTES: u64 = 256 * 1024;

/// Maximum CFL-safe physics substep duration (`1/60 s`). Larger frame deltas (e.g. 30 Hz = `1/30 s`)
/// are automatically subdivided into uniform substeps so wash flow, capillary spreading, drying,
/// and pigment settling remain rate-independent.
pub const MAX_SIM_SUBSTEP_DT: f32 = 1.0 / 60.0;

/// Compute `(substep_count, sub_dt)` enforcing `sub_dt <= MAX_SIM_SUBSTEP_DT` (with a small
/// floating-point tolerance so nominal 60 Hz steps stay single-substep).
pub fn compute_cfl_substeps(dt_sec: f32) -> (u32, f32) {
    let clamped = if dt_sec.is_finite() {
        dt_sec.clamp(0.0005, 0.25)
    } else {
        MAX_SIM_SUBSTEP_DT
    };
    if clamped <= MAX_SIM_SUBSTEP_DT * 1.005 {
        return (1, clamped);
    }
    let substeps = (clamped / MAX_SIM_SUBSTEP_DT).ceil().clamp(1.0, 16.0) as u32;
    (substeps, clamped / substeps as f32)
}

/// Compute the inclusive, 2x2-aligned canvas pixel bounding box `[min_x, min_y, max_x, max_y]`
/// covering `dab`. The 2x2 alignment guarantees that every half-res velocity cell written at even
/// `(lx, ly)` coordinates inside the dab footprint is dispatched.
pub fn compute_dab_bbox_pixels(dab: &FootprintDab, canvas_w: u32, canvas_h: u32) -> [u32; 4] {
    let cw = canvas_w.max(1);
    let ch = canvas_h.max(1);
    let r_max = dab.radius_major.max(dab.radius_minor).max(1.5) * 1.38 + 4.0;
    let min_x = ((dab.pos[0] - r_max).floor().max(0.0) as u32).min(cw - 1) & !1;
    let min_y = ((dab.pos[1] - r_max).floor().max(0.0) as u32).min(ch - 1) & !1;
    let max_x = (((dab.pos[0] + r_max).ceil().clamp(0.0, (cw - 1) as f32) as u32) | 1).min(cw - 1);
    let max_y = (((dab.pos[1] + r_max).ceil().clamp(0.0, (ch - 1) as f32) as u32) | 1).min(ch - 1);
    [min_x, min_y, max_x.max(min_x), max_y.max(min_y)]
}

const RESERVOIR_BUFFER_BYTES: u64 = 160;
const RESERVOIR_READBACK_BYTES: u64 = 80;

/// Bitmask flags returned by `step_simulation_batch_with_timestamps` indicating which simulation
/// GPU timestamp query pairs were written in the encoder.
pub const SIM_TS_BIT_FLUID_HALF: u8 = 1 << 0;
pub const SIM_TS_BIT_FLUID_FULL: u8 = 1 << 1;
pub const SIM_TS_BIT_PIGMENT: u8 = 1 << 2;

/// Optional per-phase GPU timestamp query indices for profiling simulation passes
/// (`fluid_half`, `fluid_full`, `pigment_transport`).
#[derive(Copy, Clone)]
pub struct SimPassTimestampQueries<'a> {
    pub query_set: &'a wgpu::QuerySet,
    pub fluid_half: (u32, u32),
    pub fluid_full: (u32, u32),
    pub pigment: (u32, u32),
}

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
struct BankUniformGpu {
    bank_index: u32,
    _pad0: u32,
    _pad1: u32,
    _pad2: u32,
}

#[repr(C)]
#[derive(Copy, Clone, Debug, Pod, Zeroable)]
struct DabDispatchUniformGpu {
    dab: FootprintDab,
    tile_offset: u32,
    tile_count: u32,
    wet_amount_override: f32,
    _pad2: u32,
    recipe: [f32; MAX_PIGMENT_SLOTS],
    /// `[opacity, flow, granulation_boost, 0.0]`
    dynamics: [f32; 4],
    /// Inclusive canvas-pixel bounding box `[min_x, min_y, max_x, max_y]`.
    bbox: [u32; 4],
}

const _: () = assert!(core::mem::size_of::<DabDispatchUniformGpu>() == 176);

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
    /// `step_index` when the statistics were copied: they know nothing of later dabs.
    recorded_step: u32,
    /// `SparseTileManager::content_epoch` when the statistics were copied.
    recorded_epoch: u64,
}

/// Shared compiled GPU compute pipelines & static uniforms reused across all layers (`Arc`).
pub struct WatercolorPipelines {
    dab_bgl: wgpu::BindGroupLayout,
    reservoir_prepare_pipeline: wgpu::ComputePipeline,
    apply_dab_pipeline: wgpu::ComputePipeline,
    reservoir_commit_pipeline: wgpu::ComputePipeline,
    wet_support_pipeline: wgpu::ComputePipeline,

    graphite_bgl: wgpu::BindGroupLayout,
    graphite_dab_pipeline: wgpu::ComputePipeline,
    /// Masking-fluid apply/remove dab (ADR-0009), sharing the graphite bind group layout.
    mask_dab_pipeline: wgpu::ComputePipeline,

    fluid_half_bgl: wgpu::BindGroupLayout,
    fluid_half_advect_pipeline: wgpu::ComputePipeline,
    fluid_half_div_rbgs_3x_pipeline: wgpu::ComputePipeline,
    fluid_half_rbgs_3x_pipeline: wgpu::ComputePipeline,
    fluid_half_project_pipeline: wgpu::ComputePipeline,

    fluid_full_bgl: wgpu::BindGroupLayout,
    fluid_full_pipeline: wgpu::ComputePipeline,

    pigment_bgl: wgpu::BindGroupLayout,
    pigment_pipeline: wgpu::ComputePipeline,
    bank_uniform_buffers: [wgpu::Buffer; MAX_SLOT_BANKS],

    pigment_multi_bgl: Option<wgpu::BindGroupLayout>,
    pigment_multi_pipeline: Option<wgpu::ComputePipeline>,
    bank_mask_uniform_buffers: Vec<wgpu::Buffer>,

    bake_bgl: wgpu::BindGroupLayout,
    bake_pipeline: wgpu::ComputePipeline,
}

impl WatercolorPipelines {
    pub fn new(device: &wgpu::Device, queue: &wgpu::Queue) -> Self {
        let make_bank_buf = |bank_index: u32| {
            let buf = device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("pigment_bank_uniform"),
                size: std::mem::size_of::<BankUniformGpu>() as u64,
                usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
                mapped_at_creation: false,
            });
            let u = BankUniformGpu {
                bank_index,
                _pad0: 0,
                _pad1: 0,
                _pad2: 0,
            };
            queue.write_buffer(&buf, 0, bytemuck::bytes_of(&u));
            buf
        };
        let bank_uniform_buffers = [
            make_bank_buf(0),
            make_bank_buf(1),
            make_bank_buf(2),
            make_bank_buf(3),
        ];
        let supports_multi = device.limits().max_storage_buffers_per_shader_stage >= 19;
        let bank_mask_uniform_buffers: Vec<wgpu::Buffer> = if supports_multi {
            (0u32..16u32).map(make_bank_buf).collect()
        } else {
            Vec::new()
        };

        // Compile all 7 independent WGSL shader modules and Metal compute pipeline groups in
        // parallel across CPU cores so startup utilizes the full machine instead of serializing.
        std::thread::scope(|scope| {
            let h_dab = scope.spawn(|| {
                let dab_module = Self::create_shader(device, "brush_dab", BRUSH_DAB_WGSL);
                let dab_bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
                    label: Some("dab_bgl"),
                    entries: &[
                        bgl_uniform(0, false, None),
                        bgl_uniform(1, false, None),
                        bgl_uniform(
                            2,
                            true,
                            std::num::NonZeroU64::new(
                                std::mem::size_of::<DabDispatchUniformGpu>() as u64
                            ),
                        ),
                        bgl_uniform(3, false, None),
                        bgl_storage(4, true),
                        bgl_storage(5, false),
                        bgl_storage(6, false),
                        bgl_storage(7, false),
                        bgl_storage(8, false),
                        bgl_storage(9, false),
                        bgl_storage(10, false),
                        bgl_storage(11, false),
                        bgl_storage(12, false),
                        bgl_storage(13, false),
                        bgl_storage(14, false),
                        bgl_storage(15, false),
                        bgl_tex2d(16),
                        bgl_tex2d(17),
                        bgl_sampler(18),
                        bgl_storage(19, false),
                        bgl_tex2d(20),
                        bgl_storage(21, true),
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
                (
                    dab_bgl,
                    reservoir_prepare_pipeline,
                    apply_dab_pipeline,
                    reservoir_commit_pipeline,
                    wet_support_pipeline,
                )
            });

            let h_graphite = scope.spawn(|| {
                let graphite_module =
                    Self::create_shader(device, "graphite_dab", GRAPHITE_DAB_WGSL);
                let graphite_bgl =
                    device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
                        label: Some("graphite_bgl"),
                        entries: &[
                            bgl_uniform(0, false, None),
                            bgl_uniform(1, false, None),
                            bgl_uniform(
                                2,
                                true,
                                std::num::NonZeroU64::new(
                                    std::mem::size_of::<DabDispatchUniformGpu>() as u64,
                                ),
                            ),
                            bgl_storage(3, true),
                            bgl_storage(4, false),
                            bgl_tex2d(5),
                            bgl_tex2d(6),
                            bgl_sampler(7),
                            bgl_tex2d(8),
                            bgl_storage(9, false),
                        ],
                    });
                let graphite_pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                    label: Some("graphite_pl"),
                    bind_group_layouts: &[Some(&graphite_bgl)],
                    immediate_size: 0,
                });
                let graphite_dab_pipeline = make_compute_pipeline(
                    device,
                    "apply_graphite_dab",
                    &graphite_pl,
                    &graphite_module,
                );
                let mask_dab_pipeline =
                    make_compute_pipeline(device, "apply_mask_dab", &graphite_pl, &graphite_module);
                (graphite_bgl, graphite_dab_pipeline, mask_dab_pipeline)
            });

            let h_fhalf = scope.spawn(|| {
                let fluid_half_module = Self::create_shader(device, "fluid_half", FLUID_HALF_WGSL);
                let fluid_half_bgl =
                    device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
                        label: Some("fluid_half_bgl"),
                        entries: &[
                            bgl_uniform(
                                0,
                                true,
                                std::num::NonZeroU64::new(
                                    std::mem::size_of::<SimUniformsGpu>() as u64
                                ),
                            ),
                            bgl_uniform(1, false, None),
                            bgl_storage(2, true),
                            bgl_storage(3, true),
                            bgl_storage(4, true),
                            bgl_storage(5, true),
                            bgl_storage(6, false),
                            bgl_tex2d(7),
                            bgl_sampler(8),
                            bgl_storage(9, true),
                            bgl_tex2d(10),
                            bgl_storage(11, true),
                        ],
                    });
                let fluid_half_pl =
                    device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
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
                let fluid_half_div_rbgs_3x_pipeline = make_compute_pipeline(
                    device,
                    "fluid_half_div_rbgs_3x",
                    &fluid_half_pl,
                    &fluid_half_module,
                );
                let fluid_half_rbgs_3x_pipeline = make_compute_pipeline(
                    device,
                    "fluid_half_rbgs_3x",
                    &fluid_half_pl,
                    &fluid_half_module,
                );
                let fluid_half_project_pipeline = make_compute_pipeline(
                    device,
                    "fluid_half_project",
                    &fluid_half_pl,
                    &fluid_half_module,
                );
                (
                    fluid_half_bgl,
                    fluid_half_advect_pipeline,
                    fluid_half_div_rbgs_3x_pipeline,
                    fluid_half_rbgs_3x_pipeline,
                    fluid_half_project_pipeline,
                )
            });

            let h_ffull = scope.spawn(|| {
                let fluid_full_module = Self::create_shader(device, "fluid_full", FLUID_FULL_WGSL);
                let fluid_full_bgl =
                    device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
                        label: Some("fluid_full_bgl"),
                        entries: &[
                            bgl_uniform(
                                0,
                                true,
                                std::num::NonZeroU64::new(
                                    std::mem::size_of::<SimUniformsGpu>() as u64
                                ),
                            ),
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
                            bgl_storage(12, true),
                            bgl_storage(13, false),
                            bgl_tex2d(14),
                            bgl_storage(15, true),
                        ],
                    });
                let fluid_full_pl =
                    device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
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
                (fluid_full_bgl, fluid_full_pipeline)
            });

            let h_pigment = scope.spawn(|| {
                let pigment_module =
                    Self::create_shader(device, "pigment_transport", PIGMENT_TRANSPORT_WGSL);
                let pigment_bgl =
                    device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
                        label: Some("pigment_bgl"),
                        entries: &[
                            bgl_uniform(
                                0,
                                true,
                                std::num::NonZeroU64::new(
                                    std::mem::size_of::<SimUniformsGpu>() as u64
                                ),
                            ),
                            bgl_uniform(1, false, None),
                            bgl_uniform(2, false, None),
                            bgl_uniform(3, false, None),
                            bgl_storage(4, true),
                            bgl_storage(5, true),
                            bgl_storage(6, true),
                            bgl_storage(7, true),
                            bgl_storage(8, true),
                            bgl_storage(9, false),
                            bgl_storage(10, false),
                            bgl_storage(11, false),
                            bgl_tex2d(12),
                            bgl_sampler(13),
                            bgl_storage(14, true),
                            bgl_tex2d(15),
                            bgl_storage(16, true),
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
                (pigment_bgl, pigment_pipeline)
            });

            let h_multi = scope.spawn(|| {
                if !supports_multi {
                    return (None, None);
                }
                let multi_module = Self::create_shader(
                    device,
                    "pigment_transport_multi",
                    PIGMENT_TRANSPORT_MULTI_WGSL,
                );
                let multi_bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
                    label: Some("pigment_multi_bgl"),
                    entries: &[
                        bgl_uniform(
                            0,
                            true,
                            std::num::NonZeroU64::new(std::mem::size_of::<SimUniformsGpu>() as u64),
                        ),
                        bgl_uniform(1, false, None),
                        bgl_uniform(2, false, None),
                        bgl_uniform(3, false, None),
                        bgl_storage(4, true),
                        bgl_storage(5, true),
                        bgl_storage(6, true),
                        bgl_storage(7, true),
                        bgl_storage(8, true),
                        bgl_storage(9, true),
                        bgl_storage(10, true),
                        bgl_storage(11, true),
                        bgl_storage(12, false),
                        bgl_storage(13, false),
                        bgl_storage(14, false),
                        bgl_storage(15, false),
                        bgl_storage(16, false),
                        bgl_storage(17, false),
                        bgl_storage(18, false),
                        bgl_storage(19, false),
                        bgl_storage(20, false),
                        bgl_tex2d(21),
                        bgl_sampler(22),
                        bgl_storage(23, true),
                        bgl_tex2d(24),
                        bgl_storage(25, true),
                    ],
                });
                let multi_pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                    label: Some("pigment_multi_pl"),
                    bind_group_layouts: &[Some(&multi_bgl)],
                    immediate_size: 0,
                });
                let multi_pipeline = make_compute_pipeline(
                    device,
                    "pigment_transport_multi_step",
                    &multi_pl,
                    &multi_module,
                );
                (Some(multi_bgl), Some(multi_pipeline))
            });

            // Compile `bake_dry` directly on the calling thread while the 6 workers run in parallel.
            let bake_module = Self::create_shader(device, "bake_dry", BAKE_DRY_WGSL);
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
                    bgl_storage(10, false),
                    bgl_storage(11, false),
                    bgl_storage(12, false),
                    bgl_storage(13, false),
                    bgl_storage(14, false),
                    bgl_storage(15, false),
                    bgl_storage(16, false),
                    bgl_storage(17, false),
                    bgl_storage(18, true),
                ],
            });
            let bake_pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                label: Some("bake_pl"),
                bind_group_layouts: &[Some(&bake_bgl)],
                immediate_size: 0,
            });
            let bake_pipeline =
                make_compute_pipeline(device, "bake_dry_tiles", &bake_pl, &bake_module);

            // All spawned tasks only touch `device` and cannot panic; fall back cleanly if needed.
            let (
                dab_bgl,
                reservoir_prepare_pipeline,
                apply_dab_pipeline,
                reservoir_commit_pipeline,
                wet_support_pipeline,
            ) = h_dab
                .join()
                .unwrap_or_else(|_| std::panic::resume_unwind(Box::new("dab pipeline init panic")));
            let (graphite_bgl, graphite_dab_pipeline, mask_dab_pipeline) =
                h_graphite.join().unwrap_or_else(|_| {
                    std::panic::resume_unwind(Box::new("graphite pipeline init panic"))
                });
            let (
                fluid_half_bgl,
                fluid_half_advect_pipeline,
                fluid_half_div_rbgs_3x_pipeline,
                fluid_half_rbgs_3x_pipeline,
                fluid_half_project_pipeline,
            ) = h_fhalf.join().unwrap_or_else(|_| {
                std::panic::resume_unwind(Box::new("fluid_half pipeline init panic"))
            });
            let (fluid_full_bgl, fluid_full_pipeline) = h_ffull.join().unwrap_or_else(|_| {
                std::panic::resume_unwind(Box::new("fluid_full pipeline init panic"))
            });
            let (pigment_bgl, pigment_pipeline) = h_pigment.join().unwrap_or_else(|_| {
                std::panic::resume_unwind(Box::new("pigment pipeline init panic"))
            });
            let (pigment_multi_bgl, pigment_multi_pipeline) = h_multi.join().unwrap_or_else(|_| {
                std::panic::resume_unwind(Box::new("pigment_multi pipeline init panic"))
            });

            Self {
                dab_bgl,
                reservoir_prepare_pipeline,
                apply_dab_pipeline,
                reservoir_commit_pipeline,
                wet_support_pipeline,
                graphite_bgl,
                graphite_dab_pipeline,
                mask_dab_pipeline,
                fluid_half_bgl,
                fluid_half_advect_pipeline,
                fluid_half_div_rbgs_3x_pipeline,
                fluid_half_rbgs_3x_pipeline,
                fluid_half_project_pipeline,
                fluid_full_bgl,
                fluid_full_pipeline,
                pigment_bgl,
                pigment_pipeline,
                bank_uniform_buffers,
                pigment_multi_bgl,
                pigment_multi_pipeline,
                bank_mask_uniform_buffers,
                bake_bgl,
                bake_pipeline,
            }
        })
    }

    fn create_shader(device: &wgpu::Device, label: &str, body: &str) -> wgpu::ShaderModule {
        let source = format!("{COMMON_WGSL}\n{body}");
        device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some(label),
            source: wgpu::ShaderSource::Wgsl(source.into()),
        })
    }
}

/// Upload a 16-slot pigment table (`14` traditional + `2` custom slots) to a shared GPU uniform buffer.
pub fn create_pigment_table_buffer(
    device: &wgpu::Device,
    queue: &wgpu::Queue,
    slots: &[PigmentGpuData; MAX_PIGMENT_SLOTS],
) -> Arc<wgpu::Buffer> {
    let table = PigmentTableGpu { slots: *slots };
    let buffer = device.create_buffer(&wgpu::BufferDescriptor {
        label: Some("watercolor_pigment_table_uniform"),
        size: std::mem::size_of::<PigmentTableGpu>() as u64,
        usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
        mapped_at_creation: false,
    });
    queue.write_buffer(&buffer, 0, bytemuck::bytes_of(&table));
    Arc::new(buffer)
}

/// Update an existing shared 16-slot pigment GPU uniform buffer (e.g. after setting a custom `+` pigment).
pub fn write_pigment_table_buffer(
    queue: &wgpu::Queue,
    buffer: &wgpu::Buffer,
    slots: &[PigmentGpuData; MAX_PIGMENT_SLOTS],
) {
    let table = PigmentTableGpu { slots: *slots };
    queue.write_buffer(buffer, 0, bytemuck::bytes_of(&table));
    PIGMENT_TABLE_GEN.fetch_add(1, Ordering::Relaxed);
}

type DabBindGroupKey = (usize, usize, [usize; MAX_SLOT_BANKS]);
type PigmentMultiBindGroupKey = (usize, usize, [usize; MAX_SLOT_BANKS], u8);

/// Cached ping-pong compute BindGroups for [`WatercolorMedium`], automatically invalidated
/// whenever sparse pool buffers reallocate, support textures swap, or staging buffers grow.
#[derive(Default)]
struct MediumBindGroupCache {
    valid_key: (u64, usize, u64),
    fluid_half: [Option<wgpu::BindGroup>; 4],
    fluid_full: [Option<wgpu::BindGroup>; 4],
    pigment: [[Option<wgpu::BindGroup>; 8]; MAX_SLOT_BANKS],
    pigment_multi: Vec<(PigmentMultiBindGroupKey, wgpu::BindGroup)>,
    dab: Vec<(DabBindGroupKey, wgpu::BindGroup)>,
    graphite: Option<wgpu::BindGroup>,
    bake: Option<(usize, [usize; MAX_SLOT_BANKS], wgpu::BindGroup)>,
}

impl MediumBindGroupCache {
    fn sync_key(&mut self, key: (u64, usize, u64)) {
        if self.valid_key != key {
            self.valid_key = key;
            self.fluid_half = [None, None, None, None];
            self.fluid_full = [None, None, None, None];
            self.pigment = std::array::from_fn(|_| std::array::from_fn(|_| None));
            self.pigment_multi.clear();
            self.dab.clear();
            self.graphite = None;
            self.bake = None;
        }
    }
}

/// GPU watercolor & dry graphite simulation module owning per-layer sparse multi-slab pools,
/// sharing compiled pipelines, physical support textures, and 16-slot pigment uniforms across layers.
pub struct WatercolorMedium {
    medium_kind: MediumKind,
    tiles: SparseTileManager,
    support: Arc<SupportGpuResources>,
    pigment_uniform_buffer: Arc<wgpu::Buffer>,
    pipelines: Arc<WatercolorPipelines>,

    active_recipe: Option<PigmentRecipe>,
    active_dynamics: BrushDynamics,
    params: WatercolorSimParams,
    drying_mode: DryingMode,
    paused_inactive: bool,
    step_index: u32,
    steps_since_readback: u32,
    wet_state: LayerWetState,
    reservoir_state: BrushReservoirState,
    tile_dry_streak: Vec<u8>,
    tile_last_dab_step: Vec<u32>,

    // Per-layer uniforms & auxiliary staging buffers
    sim_uniform_buffer: wgpu::Buffer,
    sim_step_uniform_buffer: wgpu::Buffer,
    sim_step_uniform_capacity: usize,
    sim_step_uniform_stride: usize,
    sim_step_ring_cursor: usize,
    dab_sim_uniform_buffer: wgpu::Buffer,
    reservoir_buffer: wgpu::Buffer,
    dab_dispatch_buffer: wgpu::Buffer,
    dab_dispatch_capacity: usize,
    dab_ring_cursor: usize,
    dab_uniform_stride: usize,
    /// Persistent `COPY_SRC | COPY_DST` staging ring eliminating per-step & per-dab `MTLBuffer` churn.
    upload_ring_buffer: wgpu::Buffer,
    upload_ring_size: u64,
    upload_ring_cursor: u64,
    bake_tiles_buffer: wgpu::Buffer,
    tile_stats_water_buffer: wgpu::Buffer,
    tile_stats_flags_buffer: wgpu::Buffer,
    readback_slots: [ReadbackSlot; 2],
    next_readback_slot: usize,
    aux_buffer_gen: u64,
    bg_cache: MediumBindGroupCache,
    scratch_packed_uniforms: Vec<u8>,
    scratch_touched: TileBitset,
    scratch_water_stats: Vec<u32>,
    scratch_flags_stats: Vec<u32>,
    scratch_expand_banks: Vec<u8>,
    /// Pigment banks picked up from local wet/settled tiles along the current stroke
    /// (reset on `DAB_FLAG_STROKE_START`, rinse, clear, or canvas reset).
    stroke_picked_banks_mask: u8,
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
        let support = Arc::new(SupportGpuResources::upload(device, queue, support_map));
        let slots = catalog.to_gpu_slot_table();
        let pigment_uniform_buffer = create_pigment_table_buffer(device, queue, &slots);
        let pipelines = Arc::new(WatercolorPipelines::new(device, queue));
        Self::new_shared(
            device,
            queue,
            canvas_width,
            canvas_height,
            support,
            pigment_uniform_buffer,
            pipelines,
            params,
        )
    }

    /// Create a lightweight layer sharing compiled pipelines, support maps, and pigment table.
    #[allow(clippy::too_many_arguments)]
    pub fn new_shared(
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        canvas_width: u32,
        canvas_height: u32,
        support: Arc<SupportGpuResources>,
        pigment_uniform_buffer: Arc<wgpu::Buffer>,
        pipelines: Arc<WatercolorPipelines>,
        params: WatercolorSimParams,
    ) -> Self {
        let tiles = SparseTileManager::new(device, canvas_width, canvas_height);
        let total_tiles = tiles.total_tiles() as usize;

        let sim_uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("watercolor_sim_uniform"),
            size: std::mem::size_of::<SimUniformsGpu>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let sim_align = device.limits().min_uniform_buffer_offset_alignment.max(4) as usize;
        let sim_u_size = std::mem::size_of::<SimUniformsGpu>();
        let sim_step_uniform_stride = sim_u_size.div_ceil(sim_align) * sim_align;
        let sim_step_uniform_capacity = 256usize;
        let sim_step_uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("watercolor_sim_step_uniforms"),
            size: (sim_step_uniform_capacity * sim_step_uniform_stride) as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let dab_sim_uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("watercolor_dab_sim_uniform"),
            size: std::mem::size_of::<SimUniformsGpu>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let reservoir_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("watercolor_brush_reservoir"),
            size: RESERVOIR_BUFFER_BYTES,
            usage: wgpu::BufferUsages::STORAGE
                | wgpu::BufferUsages::COPY_SRC
                | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        Self::write_default_reservoir(queue, &reservoir_buffer, 0.65, 0.72);

        let dab_uniform_stride =
            (device.limits().min_uniform_buffer_offset_alignment.max(256)) as usize;
        let dab_dispatch_capacity = 256usize;
        let dab_dispatch_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("watercolor_dab_dispatch_uniforms"),
            size: (dab_dispatch_capacity * dab_uniform_stride) as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let upload_ring_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("watercolor_upload_ring"),
            size: UPLOAD_RING_INITIAL_BYTES,
            usage: wgpu::BufferUsages::COPY_SRC | wgpu::BufferUsages::COPY_DST,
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

        let staging_bytes = stats_bytes * 2 + RESERVOIR_READBACK_BYTES;
        let make_slot = |label| ReadbackSlot {
            buffer: device.create_buffer(&wgpu::BufferDescriptor {
                label: Some(label),
                size: staging_bytes,
                usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
                mapped_at_creation: false,
            }),
            state: StagingState::Idle,
            recorded_step: 0,
            recorded_epoch: 0,
        };
        let readback_slots = [
            make_slot("watercolor_stats_staging_0"),
            make_slot("watercolor_stats_staging_1"),
        ];

        let mut medium = Self {
            medium_kind: MediumKind::Watercolor,
            tiles,
            support,
            pigment_uniform_buffer,
            pipelines,
            active_recipe: None,
            active_dynamics: BrushDynamics::default(),
            params,
            drying_mode: DryingMode::Normal,
            paused_inactive: false,
            step_index: 0,
            steps_since_readback: 0,
            wet_state: LayerWetState::Dry,
            reservoir_state: BrushReservoirState::default(),
            tile_dry_streak: vec![0u8; total_tiles],
            tile_last_dab_step: vec![0u32; total_tiles],
            sim_uniform_buffer,
            sim_step_uniform_buffer,
            sim_step_uniform_capacity,
            sim_step_uniform_stride,
            sim_step_ring_cursor: 0,
            dab_sim_uniform_buffer,
            reservoir_buffer,
            dab_dispatch_buffer,
            dab_dispatch_capacity,
            dab_ring_cursor: 0,
            dab_uniform_stride,
            upload_ring_buffer,
            upload_ring_size: UPLOAD_RING_INITIAL_BYTES,
            upload_ring_cursor: 0,
            bake_tiles_buffer,
            tile_stats_water_buffer,
            tile_stats_flags_buffer,
            readback_slots,
            next_readback_slot: 0,
            aux_buffer_gen: 1,
            bg_cache: MediumBindGroupCache::default(),
            scratch_packed_uniforms: Vec::new(),
            scratch_touched: TileBitset::new(),
            scratch_water_stats: Vec::new(),
            scratch_flags_stats: Vec::new(),
            scratch_expand_banks: vec![0u8; total_tiles],
            stroke_picked_banks_mask: 0,
        };
        medium.tiles.sync_gpu_metadata(queue);
        medium.write_sim_uniforms(queue, 1.0 / 60.0, 0, None);
        medium
    }

    fn write_default_reservoir(queue: &wgpu::Queue, buf: &wgpu::Buffer, water: f32, load: f32) {
        let mut init_res = [0.0f32; 40];
        init_res[0] = water;
        init_res[1] = water.max(0.01);
        init_res[2] = load.max(0.01);
        init_res[4] = load;
        queue.write_buffer(buf, 0, bytemuck::cast_slice(&init_res));
    }

    pub fn pipelines_arc(&self) -> Arc<WatercolorPipelines> {
        Arc::clone(&self.pipelines)
    }

    pub fn support_gpu_arc(&self) -> Arc<SupportGpuResources> {
        Arc::clone(&self.support)
    }

    pub fn pigment_uniform_arc(&self) -> Arc<wgpu::Buffer> {
        Arc::clone(&self.pigment_uniform_buffer)
    }

    /// Hot-swap shared support GPU textures/uniform without disturbing existing dried paint!
    pub fn set_support_gpu(&mut self, support: Arc<SupportGpuResources>) {
        let desc = support.descriptor();
        self.params.paper_px_per_mm = desc.px_per_mm;
        self.params.paper_seed = desc.seed as u32;
        self.support = support;
        self.tiles.mark_all_tiles_dirty();
    }

    /// Set the active 16-slot pigment recipe driven into subsequent watercolor strokes.
    pub fn set_active_recipe(&mut self, recipe: Option<PigmentRecipe>) {
        self.active_recipe = recipe;
    }

    /// Set active per-brush dynamics (`opacity`, `flow`, `granulation_boost`) passed to GPU dab shaders.
    pub fn set_active_dynamics(&mut self, dynamics: BrushDynamics) {
        self.active_dynamics = dynamics.sanitized();
    }

    /// Reset GPU brush reservoir cleanly after rinsing in the water jar (`rinse_brush`).
    pub fn reset_reservoir_for_rinse(&mut self, queue: &wgpu::Queue) {
        Self::write_default_reservoir(queue, &self.reservoir_buffer, 0.78, 0.0);
        self.stroke_picked_banks_mask = 0;
        self.reservoir_state = BrushReservoirState {
            water_remaining: 1.0,
            pigment_remaining: 0.0,
        };
    }

    /// Reinitialize sparse pools and support scale when switching canvas presets.
    pub fn reset_for_canvas(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        canvas_width: u32,
        canvas_height: u32,
        support_map: &dyn SupportMap,
    ) {
        let support = Arc::new(SupportGpuResources::upload(device, queue, support_map));
        self.reset_for_canvas_shared(device, queue, canvas_width, canvas_height, support);
    }

    /// Reinitialize sparse pools using an already uploaded shared `SupportGpuResources`.
    pub fn reset_for_canvas_shared(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        canvas_width: u32,
        canvas_height: u32,
        support: Arc<SupportGpuResources>,
    ) {
        self.tiles = SparseTileManager::new(device, canvas_width, canvas_height);
        let desc = support.descriptor();
        self.params.paper_px_per_mm = desc.px_per_mm;
        self.params.paper_seed = desc.seed as u32;
        self.support = support;
        let total = self.tiles.total_tiles() as usize;
        self.tile_dry_streak = vec![0u8; total];
        self.tile_last_dab_step = vec![0u32; total];
        self.scratch_expand_banks = vec![0u8; total];
        self.wet_state = LayerWetState::Dry;
        self.step_index = 0;
        self.steps_since_readback = 0;
        self.stroke_picked_banks_mask = 0;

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
        let staging_bytes = stats_bytes * 2 + RESERVOIR_READBACK_BYTES;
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
        self.aux_buffer_gen = self.aux_buffer_gen.wrapping_add(1);
        self.tiles.sync_gpu_metadata(queue);
        self.write_sim_uniforms(queue, 1.0 / 60.0, 0, None);
    }

    pub fn medium_kind(&self) -> MediumKind {
        self.medium_kind
    }

    pub fn set_medium_kind(&mut self, kind: MediumKind) {
        self.medium_kind = kind;
        self.tiles.mark_all_tiles_dirty();
    }

    pub fn params(&self) -> WatercolorSimParams {
        self.params
    }

    pub fn set_params(&mut self, params: WatercolorSimParams) {
        self.params = params;
    }

    pub fn set_drying_speed(&mut self, speed: f32) {
        self.params.drying_rate = if speed.is_finite() {
            speed.clamp(0.25, 3.0)
        } else {
            1.0
        };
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

    /// ADR-0003: Mark a wet layer paused when another layer is selected (preserving water & wet pigment intact!).
    pub fn set_paused_inactive(&mut self, paused: bool) {
        self.paused_inactive = paused;
        self.refresh_wet_state();
    }

    pub fn reservoir_state(&self) -> BrushReservoirState {
        self.reservoir_state
    }

    pub fn tile_stats(&self) -> TilePoolStats {
        self.tiles.stats()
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

    pub fn flush_dirty_tiles_to_gpu_with_bounds(&mut self, queue: &wgpu::Queue) -> (u32, [u32; 4]) {
        self.tiles.sync_gpu_metadata(queue);
        self.tiles.flush_dirty_tiles_to_gpu_with_bounds(queue)
    }

    pub fn refresh_wet_state(&mut self) {
        if self.tiles.active_tiles().is_empty() {
            self.wet_state = LayerWetState::Dry;
        } else if self.paused_inactive || self.drying_mode == DryingMode::Paused {
            self.wet_state = LayerWetState::WetPaused;
        } else {
            self.wet_state = LayerWetState::WetActive;
        }
    }

    /// Compute the sorted deduplicated list of tile indices (including 1-tile halo for watercolor)
    /// that a batch of dabs will touch — used by CoW Undo to capture pre-stroke tiles before mutation.
    pub fn predict_touched_tiles(&self, dabs: &[FootprintDab]) -> Vec<u32> {
        let (cw, ch) = self.tiles.canvas_dims();
        let (gw, gh) = self.tiles.grid_dims();
        let mut set = TileBitset::new();
        for dab in dabs {
            // Dry media and masking fluid never spread: no 1-tile wet halo.
            let is_dry = (dab.flags & DAB_FLAG_DRY_MEDIA) != 0 || is_mask_dab(dab);
            let [min_x, min_y, max_x, max_y] = compute_dab_bbox_pixels(dab, cw, ch);

            let tx0 = (min_x / TILE_SIZE).min(gw - 1);
            let ty0 = (min_y / TILE_SIZE).min(gh - 1);
            let tx1 = (max_x / TILE_SIZE).min(gw - 1);
            let ty1 = (max_y / TILE_SIZE).min(gh - 1);

            let (htx0, hty0, htx1, hty1) = if is_dry {
                (tx0, ty0, tx1, ty1)
            } else {
                (
                    tx0.saturating_sub(1),
                    ty0.saturating_sub(1),
                    (tx1 + 1).min(gw - 1),
                    (ty1 + 1).min(gh - 1),
                )
            };
            for ty in hty0..=hty1 {
                for tx in htx0..=htx1 {
                    set.insert(ty * gw + tx);
                }
            }
        }
        let mut out = Vec::with_capacity(set.len());
        set.drain_each(|idx| out.push(idx));
        out
    }

    fn build_sim_uniforms(
        &self,
        dt_sec: f32,
        active_count: u32,
        mode_override: Option<u32>,
    ) -> SimUniformsGpu {
        let (cw, ch) = self.tiles.canvas_dims();
        let (gw, gh) = self.tiles.grid_dims();
        let mut drying_mode = mode_override.unwrap_or(match self.drying_mode {
            DryingMode::Normal => 0,
            DryingMode::Paused => 1,
            DryingMode::InstantBurst => 2,
        });
        if self.tiles.has_any_mask() {
            drying_mode |= SIM_FLAG_HAS_MASK;
        }
        SimUniformsGpu {
            canvas_w: cw,
            canvas_h: ch,
            grid_w: gw,
            grid_h: gh,
            gravity: self.params.gravity,
            dt_sec: dt_sec.clamp(0.0005, 0.05),
            drying_rate: self.params.drying_rate,
            granulation_strength: self.params.granulation_strength,
            edge_darkening_strength: self.params.edge_darkening_strength,
            backrun_strength: self.params.backrun_strength,
            rewet_rate: self.params.rewet_rate,
            drying_mode,
            paper_seed: self.params.paper_seed,
            active_count,
            step_index: self.step_index,
        }
    }

    fn write_sim_uniforms(
        &self,
        queue: &wgpu::Queue,
        dt_sec: f32,
        active_count: u32,
        mode_override: Option<u32>,
    ) {
        let u = self.build_sim_uniforms(dt_sec, active_count, mode_override);
        let bytes = bytemuck::bytes_of(&u);
        queue.write_buffer(&self.sim_uniform_buffer, 0, bytes);
        queue.write_buffer(&self.dab_sim_uniform_buffer, 0, bytes);
    }

    /// Command-stream-ordered upload via a bump-allocated `COPY_SRC | COPY_DST` staging chunk.
    /// Each chunk is written monotonically and rotated to a fresh buffer upon exhaustion so
    /// `queue.write_buffer` (which runs prior to unsubmitted `CommandEncoder` execution) can NEVER
    /// clobber earlier bytes encoded into the same `CommandEncoder`, while amortizing allocations
    /// across hundreds to thousands of step/dab uploads (~256 KiB per chunk).
    fn encode_ring_upload(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        dst: &wgpu::Buffer,
        dst_offset: u64,
        data: &[u8],
    ) {
        if data.is_empty() {
            return;
        }
        let aligned_len = (data.len() as u64 + 3) & !3;
        if self.upload_ring_cursor.saturating_add(aligned_len) > self.upload_ring_size {
            let new_size = aligned_len
                .next_power_of_two()
                .max(UPLOAD_RING_INITIAL_BYTES);
            self.upload_ring_buffer = device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("watercolor_upload_ring"),
                size: new_size,
                usage: wgpu::BufferUsages::COPY_SRC | wgpu::BufferUsages::COPY_DST,
                mapped_at_creation: false,
            });
            self.upload_ring_size = new_size;
            self.upload_ring_cursor = 0;
        }
        let src_offset = self.upload_ring_cursor;
        self.upload_ring_cursor += aligned_len;
        if aligned_len as usize == data.len() {
            queue.write_buffer(&self.upload_ring_buffer, src_offset, data);
        } else {
            let mut padded = Vec::with_capacity(aligned_len as usize);
            padded.extend_from_slice(data);
            padded.resize(aligned_len as usize, 0);
            queue.write_buffer(&self.upload_ring_buffer, src_offset, &padded);
        }
        encoder.copy_buffer_to_buffer(
            &self.upload_ring_buffer,
            src_offset,
            dst,
            dst_offset,
            aligned_len,
        );
    }

    fn encode_sim_uniforms(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        dt_sec: f32,
        active_count: u32,
        mode_override: Option<u32>,
    ) {
        let u = self.build_sim_uniforms(dt_sec, active_count, mode_override);
        let sim_buf = self.sim_uniform_buffer.clone();
        self.encode_ring_upload(device, queue, encoder, &sim_buf, 0, bytemuck::bytes_of(&u));
    }

    fn ensure_sim_step_staging_capacity(&mut self, device: &wgpu::Device, step_count: usize) {
        if step_count > self.sim_step_uniform_capacity {
            let new_cap = step_count.next_power_of_two().max(256);
            self.sim_step_uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("watercolor_sim_step_uniforms"),
                size: (new_cap * self.sim_step_uniform_stride) as u64,
                usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
                mapped_at_creation: false,
            });
            self.sim_step_uniform_capacity = new_cap;
            self.sim_step_ring_cursor = 0;
            self.aux_buffer_gen = self.aux_buffer_gen.wrapping_add(1);
        }
    }

    fn alloc_sim_step_ring_base(&mut self, count: usize) -> usize {
        debug_assert!(count <= self.sim_step_uniform_capacity);
        let base = if self.sim_step_ring_cursor + count <= self.sim_step_uniform_capacity {
            self.sim_step_ring_cursor
        } else {
            0
        };
        self.sim_step_ring_cursor = (base + count) % self.sim_step_uniform_capacity;
        base
    }

    fn ensure_dab_staging_capacity(&mut self, device: &wgpu::Device, dab_count: usize) {
        if dab_count > self.dab_dispatch_capacity {
            let new_cap = dab_count.next_power_of_two().max(256);
            self.dab_dispatch_buffer = device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("watercolor_dab_dispatch_uniforms"),
                size: (new_cap * self.dab_uniform_stride) as u64,
                usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
                mapped_at_creation: false,
            });
            self.dab_dispatch_capacity = new_cap;
            self.dab_ring_cursor = 0;
            self.aux_buffer_gen = self.aux_buffer_gen.wrapping_add(1);
        }
    }

    /// Reserve `count` contiguous dynamic-uniform slots from the ring buffer, wrapping cleanly at
    /// the end of `dab_dispatch_buffer`.
    fn alloc_dab_ring_base(&mut self, count: usize) -> usize {
        debug_assert!(count <= self.dab_dispatch_capacity);
        let base = if self.dab_ring_cursor + count <= self.dab_dispatch_capacity {
            self.dab_ring_cursor
        } else {
            0
        };
        self.dab_ring_cursor = (base + count) % self.dab_dispatch_capacity;
        base
    }

    #[inline]
    fn bg_cache_key(&self) -> (u64, usize, u64) {
        (
            self.tiles.pool_generation(),
            Arc::as_ptr(&self.support) as usize,
            self.aux_buffer_gen,
        )
    }

    fn ensure_dab_bg_cached(&mut self, device: &wgpu::Device) -> usize {
        let key = self.bg_cache_key();
        self.bg_cache.sync_key(key);
        let (_, fh_idx, ff_idx, wc_idxs) = self.tiles.pool_state_key();
        let sub_key = (fh_idx, ff_idx, wc_idxs);
        if let Some(pos) = self.bg_cache.dab.iter().position(|(k, _)| *k == sub_key) {
            return pos;
        }
        let bg = self.create_dab_bind_group(device);
        if self.bg_cache.dab.len() >= 4 {
            self.bg_cache.dab.remove(0);
        }
        self.bg_cache.dab.push((sub_key, bg));
        self.bg_cache.dab.len() - 1
    }

    fn ensure_graphite_bg_cached(&mut self, device: &wgpu::Device) {
        let key = self.bg_cache_key();
        self.bg_cache.sync_key(key);
        if self.bg_cache.graphite.is_none() {
            self.bg_cache.graphite = Some(self.create_graphite_bind_group(device));
        }
    }

    fn ensure_fluid_half_bg_cached(&mut self, device: &wgpu::Device) -> usize {
        let key = self.bg_cache_key();
        self.bg_cache.sync_key(key);
        let (_, fh_idx, ff_idx, _) = self.tiles.pool_state_key();
        let slot = ((ff_idx & 1) << 1) | (fh_idx & 1);
        if self.bg_cache.fluid_half[slot].is_none() {
            self.bg_cache.fluid_half[slot] = Some(self.create_fluid_half_bind_group(device));
        }
        slot
    }

    fn ensure_fluid_full_bg_cached(&mut self, device: &wgpu::Device) -> usize {
        let key = self.bg_cache_key();
        self.bg_cache.sync_key(key);
        let (_, fh_idx, ff_idx, _) = self.tiles.pool_state_key();
        let slot = ((fh_idx & 1) << 1) | (ff_idx & 1);
        if self.bg_cache.fluid_full[slot].is_none() {
            self.bg_cache.fluid_full[slot] = Some(self.create_fluid_full_bind_group(device));
        }
        slot
    }

    fn ensure_pigment_bg_cached(&mut self, device: &wgpu::Device, bank: usize) -> usize {
        let key = self.bg_cache_key();
        self.bg_cache.sync_key(key);
        let (_, fh_idx, ff_idx, wc_idxs) = self.tiles.pool_state_key();
        let slot = ((fh_idx & 1) << 2) | ((ff_idx & 1) << 1) | (wc_idxs[bank] & 1);
        if self.bg_cache.pigment[bank][slot].is_none() {
            self.bg_cache.pigment[bank][slot] = Some(self.create_pigment_bind_group(device, bank));
        }
        slot
    }

    fn ensure_pigment_multi_bg_cached(
        &mut self,
        device: &wgpu::Device,
        active_banks: u8,
    ) -> Option<usize> {
        let bgl = self.pipelines.pigment_multi_bgl.as_ref()?;
        let key = self.bg_cache_key();
        self.bg_cache.sync_key(key);
        let (_, fh_idx, ff_idx, wc_idxs) = self.tiles.pool_state_key();
        let sub_key = (fh_idx & 1, ff_idx & 1, wc_idxs, active_banks);
        if let Some(pos) = self
            .bg_cache
            .pigment_multi
            .iter()
            .position(|(k, _)| *k == sub_key)
        {
            return Some(pos);
        }
        let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("pigment_multi_bg"),
            layout: bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: wgpu::BindingResource::Buffer(wgpu::BufferBinding {
                        buffer: &self.sim_step_uniform_buffer,
                        offset: 0,
                        size: std::num::NonZeroU64::new(
                            std::mem::size_of::<SimUniformsGpu>() as u64
                        ),
                    }),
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
                    resource: self.pipelines.bank_mask_uniform_buffers
                        [(active_banks as usize) & 0xF]
                        .as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 4,
                    resource: self.tiles.tile_table_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 5,
                    resource: self.tiles.pigment_active_tiles_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 6,
                    resource: self.tiles.fluid_half_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 7,
                    resource: self.tiles.fluid_full_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 8,
                    resource: self.tiles.wet_conc_read_buffer(0).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 9,
                    resource: self.tiles.wet_conc_read_buffer(1).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 10,
                    resource: self.tiles.wet_conc_read_buffer(2).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 11,
                    resource: self.tiles.wet_conc_read_buffer(3).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 12,
                    resource: self.tiles.wet_conc_write_buffer(0).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 13,
                    resource: self.tiles.wet_conc_write_buffer(1).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 14,
                    resource: self.tiles.wet_conc_write_buffer(2).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 15,
                    resource: self.tiles.wet_conc_write_buffer(3).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 16,
                    resource: self.tiles.settled_buffer(0).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 17,
                    resource: self.tiles.settled_buffer(1).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 18,
                    resource: self.tiles.settled_buffer(2).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 19,
                    resource: self.tiles.settled_buffer(3).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 20,
                    resource: self.tile_stats_flags_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 21,
                    resource: wgpu::BindingResource::TextureView(&self.support.height_view),
                },
                wgpu::BindGroupEntry {
                    binding: 22,
                    resource: wgpu::BindingResource::Sampler(&self.support.sampler),
                },
                wgpu::BindGroupEntry {
                    binding: 23,
                    resource: self.tiles.fluid_water_f32_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 24,
                    resource: wgpu::BindingResource::TextureView(self.support.macro_noise_view()),
                },
                wgpu::BindGroupEntry {
                    binding: 25,
                    resource: self.tiles.mask_buffer().as_entire_binding(),
                },
            ],
        });
        if self.bg_cache.pigment_multi.len() >= 8 {
            self.bg_cache.pigment_multi.remove(0);
        }
        self.bg_cache.pigment_multi.push((sub_key, bg));
        Some(self.bg_cache.pigment_multi.len() - 1)
    }

    fn ensure_bake_bg_cached(&mut self, device: &wgpu::Device) {
        let key = self.bg_cache_key();
        self.bg_cache.sync_key(key);
        let (_, _, ff_idx, wc_idxs) = self.tiles.pool_state_key();
        let hit = self
            .bg_cache
            .bake
            .as_ref()
            .is_some_and(|(ff, wc, _)| *ff == ff_idx && *wc == wc_idxs);
        if !hit {
            self.bg_cache.bake = Some((ff_idx, wc_idxs, self.create_bake_bind_group(device)));
        }
    }

    fn create_dab_bind_group(&self, device: &wgpu::Device) -> wgpu::BindGroup {
        device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("dab_bg"),
            layout: &self.pipelines.dab_bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: self.dab_sim_uniform_buffer.as_entire_binding(),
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
                    resource: self.reservoir_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 6,
                    resource: self.tiles.fluid_full_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 7,
                    resource: self.tiles.fluid_half_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 8,
                    resource: self.tiles.wet_conc_read_buffer(0).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 9,
                    resource: self.tiles.wet_conc_read_buffer(1).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 10,
                    resource: self.tiles.wet_conc_read_buffer(2).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 11,
                    resource: self.tiles.wet_conc_read_buffer(3).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 12,
                    resource: self.tiles.settled_buffer(0).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 13,
                    resource: self.tiles.settled_buffer(1).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 14,
                    resource: self.tiles.settled_buffer(2).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 15,
                    resource: self.tiles.settled_buffer(3).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 16,
                    resource: wgpu::BindingResource::TextureView(&self.support.height_view),
                },
                wgpu::BindGroupEntry {
                    binding: 17,
                    resource: wgpu::BindingResource::TextureView(&self.support.aux_view),
                },
                wgpu::BindGroupEntry {
                    binding: 18,
                    resource: wgpu::BindingResource::Sampler(&self.support.sampler),
                },
                wgpu::BindGroupEntry {
                    binding: 19,
                    resource: self.tiles.fluid_water_f32_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 20,
                    resource: wgpu::BindingResource::TextureView(self.support.macro_noise_view()),
                },
                wgpu::BindGroupEntry {
                    binding: 21,
                    resource: self.tiles.mask_buffer().as_entire_binding(),
                },
            ],
        })
    }

    fn create_graphite_bind_group(&self, device: &wgpu::Device) -> wgpu::BindGroup {
        device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("graphite_dab_bg"),
            layout: &self.pipelines.graphite_bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: self.dab_sim_uniform_buffer.as_entire_binding(),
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
                    resource: self.tiles.tile_table_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 4,
                    resource: self.tiles.graphite_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 5,
                    resource: wgpu::BindingResource::TextureView(&self.support.height_view),
                },
                wgpu::BindGroupEntry {
                    binding: 6,
                    resource: wgpu::BindingResource::TextureView(&self.support.aux_view),
                },
                wgpu::BindGroupEntry {
                    binding: 7,
                    resource: wgpu::BindingResource::Sampler(&self.support.sampler),
                },
                wgpu::BindGroupEntry {
                    binding: 8,
                    resource: wgpu::BindingResource::TextureView(self.support.macro_noise_view()),
                },
                wgpu::BindGroupEntry {
                    binding: 9,
                    resource: self.tiles.mask_buffer().as_entire_binding(),
                },
            ],
        })
    }

    fn create_fluid_half_bind_group(&self, device: &wgpu::Device) -> wgpu::BindGroup {
        device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("fluid_half_bg"),
            layout: &self.pipelines.fluid_half_bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: wgpu::BindingResource::Buffer(wgpu::BufferBinding {
                        buffer: &self.sim_step_uniform_buffer,
                        offset: 0,
                        size: std::num::NonZeroU64::new(
                            std::mem::size_of::<SimUniformsGpu>() as u64
                        ),
                    }),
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
                    resource: self.tiles.fluid_full_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 5,
                    resource: self.tiles.fluid_half_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 6,
                    resource: self.tiles.fluid_half_write_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 7,
                    resource: wgpu::BindingResource::TextureView(&self.support.height_view),
                },
                wgpu::BindGroupEntry {
                    binding: 8,
                    resource: wgpu::BindingResource::Sampler(&self.support.sampler),
                },
                wgpu::BindGroupEntry {
                    binding: 9,
                    resource: self.tiles.fluid_water_f32_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 10,
                    resource: wgpu::BindingResource::TextureView(self.support.macro_noise_view()),
                },
                wgpu::BindGroupEntry {
                    binding: 11,
                    resource: self.tiles.mask_buffer().as_entire_binding(),
                },
            ],
        })
    }

    fn create_fluid_full_bind_group(&self, device: &wgpu::Device) -> wgpu::BindGroup {
        device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("fluid_full_bg"),
            layout: &self.pipelines.fluid_full_bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: wgpu::BindingResource::Buffer(wgpu::BufferBinding {
                        buffer: &self.sim_step_uniform_buffer,
                        offset: 0,
                        size: std::num::NonZeroU64::new(
                            std::mem::size_of::<SimUniformsGpu>() as u64
                        ),
                    }),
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
                    resource: self.tiles.fluid_half_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 5,
                    resource: self.tiles.fluid_full_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 6,
                    resource: self.tiles.fluid_full_write_buffer().as_entire_binding(),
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
                wgpu::BindGroupEntry {
                    binding: 12,
                    resource: self.tiles.fluid_water_f32_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 13,
                    resource: self
                        .tiles
                        .fluid_water_f32_write_buffer()
                        .as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 14,
                    resource: wgpu::BindingResource::TextureView(self.support.macro_noise_view()),
                },
                wgpu::BindGroupEntry {
                    binding: 15,
                    resource: self.tiles.mask_buffer().as_entire_binding(),
                },
            ],
        })
    }

    fn create_pigment_bind_group(&self, device: &wgpu::Device, bank: usize) -> wgpu::BindGroup {
        device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("pigment_bg"),
            layout: &self.pipelines.pigment_bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: wgpu::BindingResource::Buffer(wgpu::BufferBinding {
                        buffer: &self.sim_step_uniform_buffer,
                        offset: 0,
                        size: std::num::NonZeroU64::new(
                            std::mem::size_of::<SimUniformsGpu>() as u64
                        ),
                    }),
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
                    resource: self.pipelines.bank_uniform_buffers[bank].as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 4,
                    resource: self.tiles.tile_table_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 5,
                    resource: self.tiles.pigment_active_tiles_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 6,
                    resource: self.tiles.fluid_half_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 7,
                    resource: self.tiles.fluid_full_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 8,
                    resource: self.tiles.wet_conc_read_buffer(bank).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 9,
                    resource: self.tiles.wet_conc_write_buffer(bank).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 10,
                    resource: self.tiles.settled_buffer(bank).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 11,
                    resource: self.tile_stats_flags_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 12,
                    resource: wgpu::BindingResource::TextureView(&self.support.height_view),
                },
                wgpu::BindGroupEntry {
                    binding: 13,
                    resource: wgpu::BindingResource::Sampler(&self.support.sampler),
                },
                wgpu::BindGroupEntry {
                    binding: 14,
                    resource: self.tiles.fluid_water_f32_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 15,
                    resource: wgpu::BindingResource::TextureView(self.support.macro_noise_view()),
                },
                wgpu::BindGroupEntry {
                    binding: 16,
                    resource: self.tiles.mask_buffer().as_entire_binding(),
                },
            ],
        })
    }

    fn create_bake_bind_group(&self, device: &wgpu::Device) -> wgpu::BindGroup {
        device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("bake_dry_bg"),
            layout: &self.pipelines.bake_bgl,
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
                    resource: self.tiles.wet_conc_read_buffer(0).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 5,
                    resource: self.tiles.wet_conc_read_buffer(1).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 6,
                    resource: self.tiles.wet_conc_read_buffer(2).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 7,
                    resource: self.tiles.wet_conc_read_buffer(3).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 8,
                    resource: self.tiles.settled_buffer(0).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 9,
                    resource: self.tiles.settled_buffer(1).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 10,
                    resource: self.tiles.settled_buffer(2).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 11,
                    resource: self.tiles.settled_buffer(3).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 12,
                    resource: self.tiles.dry_rt.slab_buffer(0).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 13,
                    resource: self.tiles.dry_rt.slab_buffer(1).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 14,
                    resource: self.tiles.dry_rt.slab_buffer(2).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 15,
                    resource: self.tiles.dry_rt.slab_buffer(3).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 16,
                    resource: self.tiles.fluid_water_f32_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 17,
                    resource: self.tile_stats_flags_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 18,
                    resource: self.tiles.mask_buffer().as_entire_binding(),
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
        let (gw, gh) = self.tiles.grid_dims();
        let any_existing_pigment =
            (self.tiles.active_wet_banks_mask() | self.tiles.active_settled_banks_mask()) != 0;

        // Pre-reserve exact missing fluid (and any locally-needed pigment bank) capacity in one
        // shot so 4K pre-wet never triggers cascading power-of-two reallocs or spikes VRAM.
        let mut missing_half = 0u32;
        let mut missing_full = 0u32;
        let mut missing_wet = [0u32; MAX_SLOT_BANKS];
        let mut missing_settled = [0u32; MAX_SLOT_BANKS];
        if any_existing_pigment {
            self.scratch_expand_banks.resize(total as usize, 0);
            self.scratch_expand_banks.fill(0);
            for ty in 0..gh {
                for tx in 0..gw {
                    let idx = (ty * gw + tx) as usize;
                    let local = self.tiles.tile_wet_banks_mask(idx as u32)
                        | self.tiles.tile_settled_banks_mask(idx as u32);
                    if local == 0 {
                        continue;
                    }
                    self.scratch_expand_banks[idx] |= local;
                    if ty > 0 {
                        self.scratch_expand_banks[((ty - 1) * gw + tx) as usize] |= local;
                    }
                    if ty + 1 < gh {
                        self.scratch_expand_banks[((ty + 1) * gw + tx) as usize] |= local;
                    }
                    if tx > 0 {
                        self.scratch_expand_banks[(ty * gw + (tx - 1)) as usize] |= local;
                    }
                    if tx + 1 < gw {
                        self.scratch_expand_banks[(ty * gw + (tx + 1)) as usize] |= local;
                    }
                }
            }
        }
        for idx in 0..total as usize {
            let e = self.tiles.entries()[idx];
            if e.fluid_half_slot == UNALLOCATED_SLOT {
                missing_half += 1;
            }
            if e.fluid_full_slot == UNALLOCATED_SLOT {
                missing_full += 1;
            }
            if any_existing_pigment {
                let bm = self.scratch_expand_banks[idx];
                if bm != 0 {
                    for b in 0..MAX_SLOT_BANKS {
                        if (bm & (1u8 << b)) != 0 {
                            if e.wet_conc_slots[b] == UNALLOCATED_SLOT {
                                missing_wet[b] += 1;
                            }
                            if e.settled_slots[b] == UNALLOCATED_SLOT {
                                missing_settled[b] += 1;
                            }
                        }
                    }
                }
            }
        }
        self.tiles.reserve_channel_family(
            TileChannelFamily::FluidHalf,
            missing_half,
            device,
            encoder,
        );
        self.tiles.reserve_channel_family(
            TileChannelFamily::FluidFull,
            missing_full,
            device,
            encoder,
        );
        if any_existing_pigment {
            for b in 0..MAX_SLOT_BANKS {
                self.tiles.reserve_channel_family(
                    TileChannelFamily::WetConcBank(b as u8),
                    missing_wet[b],
                    device,
                    encoder,
                );
                self.tiles.reserve_channel_family(
                    TileChannelFamily::SettledConcBank(b as u8),
                    missing_settled[b],
                    device,
                    encoder,
                );
            }
        }

        for idx in 0..total {
            // Lazy pigment banks: clean water allocates ZERO pigment banks (saves 384 MiB on 4K!).
            // Existing painted tiles and their 4-connected neighbors still get their banks eagerly.
            let bm = if any_existing_pigment {
                self.scratch_expand_banks[idx as usize]
            } else {
                0
            };
            self.tiles
                .ensure_wet_tile_with_banks(idx, bm, device, encoder);
            self.tile_dry_streak[idx as usize] = 0;
            self.tile_last_dab_step[idx as usize] = self.step_index;
        }
        self.tiles.sync_gpu_metadata(queue);
        self.ensure_dab_staging_capacity(device, 1);
        let ring_base = self.alloc_dab_ring_base(1);
        let (cw, ch) = self.tiles.canvas_dims();

        let disp = DabDispatchUniformGpu {
            dab: FootprintDab::zeroed(),
            tile_offset: 0,
            tile_count: total,
            wet_amount_override: amount.clamp(0.05, 1.2),
            _pad2: 0,
            recipe: [0.0; MAX_PIGMENT_SLOTS],
            dynamics: [1.0, 1.0, 0.0, 0.0],
            bbox: [0, 0, cw.saturating_sub(1), ch.saturating_sub(1)],
        };
        let sim_u = self.build_sim_uniforms(1.0 / 60.0, total, None);
        let dab_sim_buf = self.dab_sim_uniform_buffer.clone();
        let dab_disp_buf = self.dab_dispatch_buffer.clone();
        self.encode_ring_upload(
            device,
            queue,
            encoder,
            &dab_sim_buf,
            0,
            bytemuck::bytes_of(&sim_u),
        );
        self.encode_ring_upload(
            device,
            queue,
            encoder,
            &dab_disp_buf,
            (ring_base * self.dab_uniform_stride) as u64,
            bytemuck::bytes_of(&disp),
        );

        let dab_bg_idx = self.ensure_dab_bg_cached(device);
        let dyn_offset = (ring_base * self.dab_uniform_stride) as u32;
        {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("wet_entire_support_pass"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.pipelines.wet_support_pipeline);
            pass.set_bind_group(0, &self.bg_cache.dab[dab_bg_idx].1, &[dyn_offset]);
            pass.dispatch_workgroups(TILE_SIZE / 8, TILE_SIZE / 8, total);
        }
        self.tiles.mark_all_tiles_dirty();
        self.refresh_wet_state();
    }

    /// Clone this medium and its live GPU tile slabs onto the same `wgpu::Device` via
    /// `copy_buffer_to_buffer` (zero CPU readback or LZ4 compression; used for time-lapse replay).
    pub fn clone_gpu(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        support: Arc<SupportGpuResources>,
        pigment_uniform_buffer: Arc<wgpu::Buffer>,
    ) -> Self {
        let (cw, ch) = self.tiles.canvas_dims();
        let mut cloned = Self::new_shared(
            device,
            queue,
            cw,
            ch,
            support,
            pigment_uniform_buffer,
            Arc::clone(&self.pipelines),
            self.params,
        );
        cloned.medium_kind = self.medium_kind;
        cloned.tiles = self.tiles.clone_gpu(device, queue, encoder);
        cloned.active_recipe = self.active_recipe;
        cloned.active_dynamics = self.active_dynamics;
        cloned.drying_mode = self.drying_mode;
        cloned.paused_inactive = self.paused_inactive;
        cloned.step_index = self.step_index;
        cloned.wet_state = self.wet_state;
        cloned.reservoir_state = self.reservoir_state;
        cloned.tile_dry_streak = self.tile_dry_streak.clone();
        cloned.tile_last_dab_step = self.tile_last_dab_step.clone();
        cloned.stroke_picked_banks_mask = self.stroke_picked_banks_mask;
        cloned
    }

    /// Non-blocking single-encoder instant dry for small brush preview strips (`256x64` / `448x96`):
    /// encodes `burst_steps` of `DRYING_INSTANT_BURST` simulation followed immediately by `bake_dry`
    /// into caller's `encoder` with zero blocking `device.poll` or staging readbacks!
    /// Caller must submit `encoder` before issuing subsequent dabs so `tile_table` updates apply cleanly.
    pub fn dry_instantly_preview_encoded(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        burst_steps: u32,
    ) {
        if self.tiles.active_tiles().is_empty() {
            self.wet_state = LayerWetState::Dry;
            return;
        }
        let prev_mode = self.drying_mode;
        self.drying_mode = DryingMode::InstantBurst;
        self.tiles.sync_gpu_metadata(queue);

        let active_snapshot: Vec<u32> = self.tiles.active_tiles().to_vec();
        let active_count = active_snapshot.len() as u32;
        let pigment_count = self.tiles.pigment_active_tiles().len() as u32;
        if burst_steps > 0 {
            self.ensure_sim_step_staging_capacity(device, burst_steps as usize);
            self.encode_sim_steps_coalesced(
                device,
                queue,
                encoder,
                1.0 / 60.0,
                active_count,
                pigment_count,
                burst_steps,
                false,
                None,
            );
        }

        let mut to_bake: Vec<u32> = Vec::new();
        for &idx in &active_snapshot {
            let e = self.tiles.entries()[idx as usize];
            let needs_init = (e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) != 0;
            let has_pigment = (self.tiles.tile_wet_banks_mask(idx)
                | self.tiles.tile_settled_banks_mask(idx))
                != 0;
            if needs_init || has_pigment {
                to_bake.push(idx);
            }
        }

        if !to_bake.is_empty() {
            let mut missing_settled = [0u32; MAX_SLOT_BANKS];
            for &idx in &to_bake {
                if let Some(e) = self.tiles.entries().get(idx as usize) {
                    for b in 0..MAX_SLOT_BANKS {
                        if e.wet_conc_slots[b] != UNALLOCATED_SLOT
                            && e.settled_slots[b] == UNALLOCATED_SLOT
                        {
                            missing_settled[b] += 1;
                        }
                    }
                }
            }
            for (b, &cnt) in missing_settled.iter().enumerate() {
                self.tiles.reserve_channel_family(
                    TileChannelFamily::SettledConcBank(b as u8),
                    cnt,
                    device,
                    encoder,
                );
            }
            for &idx in &to_bake {
                self.tiles.ensure_dry_rt_uninitialized(idx, device, encoder);
                if let Some((wet_slots, settled_slots)) = self
                    .tiles
                    .entries()
                    .get(idx as usize)
                    .map(|e| (e.wet_conc_slots, e.settled_slots))
                {
                    for b in 0..MAX_SLOT_BANKS {
                        if wet_slots[b] != UNALLOCATED_SLOT && settled_slots[b] == UNALLOCATED_SLOT
                        {
                            self.tiles.ensure_channel_family(
                                idx,
                                TileChannelFamily::SettledConcBank(b as u8),
                                device,
                                encoder,
                            );
                        }
                    }
                }
            }
            self.tiles.sync_gpu_metadata(queue);

            let bake_buf = self.bake_tiles_buffer.clone();
            self.encode_ring_upload(
                device,
                queue,
                encoder,
                &bake_buf,
                0,
                bytemuck::cast_slice(&to_bake),
            );
            self.encode_sim_uniforms(
                device,
                queue,
                encoder,
                1.0 / 60.0,
                to_bake.len() as u32,
                None,
            );
            self.ensure_bake_bg_cached(device);
            if let Some((_, _, bake_bg)) = self.bg_cache.bake.as_ref() {
                let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                    label: Some("preview_bake_dry_tiles_pass"),
                    timestamp_writes: None,
                });
                pass.set_pipeline(&self.pipelines.bake_pipeline);
                pass.set_bind_group(0, bake_bg, &[]);
                pass.dispatch_workgroups(TILE_SIZE / 8, TILE_SIZE / 8, to_bake.len() as u32);
            }
            self.tiles.mark_dry_rt_initialized(&to_bake);
        }

        self.tiles.mark_active_tiles_dirty();
        for &idx in &active_snapshot {
            self.tiles.retire_wet_tile(idx);
            if let Some(s) = self.tile_dry_streak.get_mut(idx as usize) {
                *s = 0;
            }
        }
        self.drying_mode = if prev_mode == DryingMode::Paused {
            DryingMode::Paused
        } else {
            DryingMode::Normal
        };
        self.refresh_wet_state();
    }

    /// Execute accelerated physical drying burst (up to 60 CFL-safe sub-steps at `1/60 s` with
    /// damped velocity & 18x evaporation in chunked active-tile convergence steps), followed by
    /// clean 16-slot baking into `dry_RT` + `settled_conc` and release/compaction of all active
    /// wet tile buffers and empty settled bank slots.
    pub fn dry_instantly(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        if self.tiles.active_tiles().is_empty() {
            self.wet_state = LayerWetState::Dry;
            return;
        }

        let prev_mode = self.drying_mode;
        self.drying_mode = DryingMode::InstantBurst;

        const BURST_STEPS: u32 = 60;
        // Adaptive convergence checkpoints (sum = 60): Chunk 1 runs 10 steps to obtain exact GPU
        // `TILE_STAT_HAS_WET_PIGMENT` flags, then immediately exits if no wet pigment remains or
        // shrinks Chunks 2-4 to ONLY the live wet-pigment core + Chebyshev-1 halo (64 px > 17*1.85 px).
        const CHUNK_SCHEDULE: [u32; 4] = [10, 16, 17, 17];
        const BURST_DT: f32 = 1.0 / 60.0;
        let total = self.tiles.total_tiles() as usize;
        let (gw, gh) = self.tiles.grid_dims();
        let active_banks = self.tiles.active_wet_banks_mask();

        let active_snapshot: Vec<u32> = self.tiles.active_tiles().to_vec();
        let mut in_snapshot = vec![false; total];
        for &ti in &active_snapshot {
            if let Some(slot) = in_snapshot.get_mut(ti as usize) {
                *slot = true;
            }
        }

        // Exact causal light-cone compaction:
        // During `DRYING_INSTANT_BURST`, `settled_conc` never re-wets (`drying_mode != DRYING_INSTANT_BURST`)
        // and `dry_RT` is read-only until `bake_dry_tiles`. Only tiles carrying active `wet_conc`
        // can evolve or emit pigment during the 60-step burst; at CFL-clamped max speed 0.85 px/step
        // plus 1 px/step diffusion (<= 111 px over 60 steps < 128 px = 2 tiles), a Chebyshev radius-2
        // halo around all `wet_conc` tiles strictly encloses the entire causal cone.
        // Any active tile outside that cone can retire its transient water slots immediately
        // (leaving `settled_slots` and `dry_rt_slot` intact for post-burst `bake_dry_tiles`)!
        let mut keep_mask = vec![false; total];
        let mut any_wet_pigment_seed = false;
        if active_banks != 0 {
            for &ti in &active_snapshot {
                if self.tiles.tile_wet_banks_mask(ti) != 0 {
                    any_wet_pigment_seed = true;
                    let tx = ti % gw;
                    let ty = ti / gw;
                    let ny0 = ty.saturating_sub(2);
                    let ny1 = (ty + 2).min(gh - 1);
                    let nx0 = tx.saturating_sub(2);
                    let nx1 = (tx + 2).min(gw - 1);
                    for ny in ny0..=ny1 {
                        let row = (ny * gw) as usize;
                        for nx in nx0..=nx1 {
                            let nb = row + nx as usize;
                            if in_snapshot[nb] {
                                keep_mask[nb] = true;
                            }
                        }
                    }
                }
            }
        }

        let mut retired_early = vec![false; total];
        let mut burst_tiles: Vec<u32> = Vec::new();
        let mut burst_pigment_tiles: Vec<u32> = Vec::new();
        if any_wet_pigment_seed {
            burst_tiles.reserve(active_snapshot.len());
            for &ti in &active_snapshot {
                let idx = ti as usize;
                if keep_mask[idx] {
                    burst_tiles.push(ti);
                    if self.tiles.tile_wet_banks_mask(ti) != 0 {
                        burst_pigment_tiles.push(ti);
                    }
                } else {
                    self.tiles.retire_wet_tile(ti);
                    retired_early[idx] = true;
                    if let Some(s) = self.tile_dry_streak.get_mut(idx) {
                        *s = 0;
                    }
                }
            }
        }
        self.tiles.sync_gpu_metadata(queue);

        let mut accum_flags = vec![0u32; total];
        let mut has_accum_flags = vec![false; total];

        if !burst_tiles.is_empty() {
            let stats_len = total.max(1);
            let stats_bytes = (stats_len as u64) * 4;
            let staging = device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("dry_instantly_chunk_stats_readback"),
                size: stats_bytes * 2,
                usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
                mapped_at_creation: false,
            });

            let mut still_live = vec![false; total];
            let mut remaining = BURST_STEPS;
            let mut chunk_idx = 0usize;

            while remaining > 0 && !burst_tiles.is_empty() {
                let chunk = remaining.min(CHUNK_SCHEDULE.get(chunk_idx).copied().unwrap_or(17));
                chunk_idx += 1;
                let burst_count = burst_tiles.len() as u32;
                let burst_pigment_count = burst_pigment_tiles.len() as u32;

                // Each chunk owns a fresh submitted CommandEncoder: reset the dynamic uniform slot
                // cursor and ensure capacity for `head_steps + tail_steps` so both occupy disjoint
                // slots while `step_index` advances continuously across substeps, tails, and chunks.
                self.sim_step_ring_cursor = 0;
                self.ensure_sim_step_staging_capacity(device, chunk as usize);

                let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("instant_dry_burst_chunk"),
                });

                // Run `chunk - 2` steps coalesced, then clear water+flags stats and run the last 2
                // steps so `water == 0 && wet_pigment == 0` proves BOTH ping-pong buffers are zero!
                let tail_steps = chunk.min(2);
                let head_steps = chunk - tail_steps;
                if head_steps > 0 {
                    self.encode_sim_steps_coalesced(
                        device,
                        queue,
                        &mut enc,
                        BURST_DT,
                        burst_count,
                        burst_pigment_count,
                        head_steps,
                        false,
                        None,
                    );
                }
                enc.clear_buffer(&self.tile_stats_water_buffer, 0, None);
                enc.clear_buffer(&self.tile_stats_flags_buffer, 0, None);
                self.encode_sim_steps_coalesced(
                    device,
                    queue,
                    &mut enc,
                    BURST_DT,
                    burst_count,
                    burst_pigment_count,
                    tail_steps,
                    false,
                    None,
                );
                enc.copy_buffer_to_buffer(
                    &self.tile_stats_water_buffer,
                    0,
                    &staging,
                    0,
                    stats_bytes,
                );
                enc.copy_buffer_to_buffer(
                    &self.tile_stats_flags_buffer,
                    0,
                    &staging,
                    stats_bytes,
                    stats_bytes,
                );
                queue.submit(Some(enc.finish()));
                remaining -= chunk;

                let done = Arc::new(AtomicBool::new(false));
                let done_cb = Arc::clone(&done);
                staging
                    .slice(..)
                    .map_async(wgpu::MapMode::Read, move |res| {
                        if res.is_ok() {
                            done_cb.store(true, Ordering::Release);
                        }
                    });
                let _ = device.poll(wgpu::PollType::wait_indefinitely());

                let mut readback_ok = false;
                still_live.fill(false);
                let mut any_live = false;

                if done.load(Ordering::Acquire) {
                    if let Ok(view) = staging.slice(..).get_mapped_range() {
                        let sb = stats_bytes as usize;
                        let water_slice: &[u32] = bytemuck::cast_slice(&view[0..sb]);
                        let flags_slice: &[u32] = bytemuck::cast_slice(&view[sb..sb * 2]);
                        for &ti in &burst_tiles {
                            let idx = ti as usize;
                            let w = water_slice.get(idx).copied().unwrap_or(1);
                            let f = flags_slice.get(idx).copied().unwrap_or(0);
                            accum_flags[idx] = f;
                            has_accum_flags[idx] = true;
                            // During `DRYING_INSTANT_BURST`, `settled_conc` cannot re-wet and all
                            // remaining water is discarded on retirement: only tiles that STILL
                            // carry nonzero wet pigment (`TILE_STAT_HAS_WET_PIGMENT`) and water
                            // can evolve any surviving pixel in subsequent chunks!
                            let has_wet_pigment = (f & TILE_STAT_HAS_WET_PIGMENT) != 0;
                            if has_wet_pigment && w > 0 {
                                still_live[idx] = true;
                                any_live = true;
                            } else if has_wet_pigment {
                                // Zero water with residual wet pigment: settles completely on next step.
                                still_live[idx] = true;
                                any_live = true;
                            }
                        }
                        readback_ok = true;
                    }
                    staging.unmap();
                }

                if !readback_ok || remaining == 0 {
                    continue;
                }
                if !any_live {
                    // Zero wet pigment remains anywhere on the canvas in both ping-pong buffers:
                    // `settled_conc` never re-wets during `DRYING_INSTANT_BURST` and all water is
                    // discarded on retirement, so exiting early is bit-exact on all surviving data!
                    break;
                }

                // Compact next chunk to live wet-pigment tiles plus their 8-connected (Chebyshev-1,
                // 64 px) halo inside the causal subset (17 steps * (0.85 + 1.0) = 31.5 px < 64 px).
                keep_mask.fill(false);
                for &ti in &burst_tiles {
                    if still_live[ti as usize] {
                        let tx = ti % gw;
                        let ty = ti / gw;
                        let ny0 = ty.saturating_sub(1);
                        let ny1 = (ty + 1).min(gh - 1);
                        let nx0 = tx.saturating_sub(1);
                        let nx1 = (tx + 1).min(gw - 1);
                        for ny in ny0..=ny1 {
                            let row = (ny * gw) as usize;
                            for nx in nx0..=nx1 {
                                let nb = row + nx as usize;
                                if in_snapshot[nb] && !retired_early[nb] {
                                    keep_mask[nb] = true;
                                }
                            }
                        }
                    }
                }

                let mut next_burst_tiles = Vec::with_capacity(burst_tiles.len());
                let mut next_burst_pigment_tiles = Vec::with_capacity(burst_pigment_tiles.len());
                for &ti in &burst_tiles {
                    if keep_mask[ti as usize] {
                        next_burst_tiles.push(ti);
                        if self.tiles.tile_wet_banks_mask(ti) != 0 {
                            next_burst_pigment_tiles.push(ti);
                        }
                    }
                }
                if next_burst_tiles != burst_tiles {
                    self.tiles.upload_burst_active_subset(
                        queue,
                        &active_snapshot,
                        &keep_mask,
                        &next_burst_tiles,
                        &next_burst_pigment_tiles,
                    );
                    burst_tiles = next_burst_tiles;
                    burst_pigment_tiles = next_burst_pigment_tiles;
                }
            }
        }
        self.tiles.mark_active_tiles_dirty();

        let mut to_bake: Vec<u32> = Vec::new();
        for &idx in &active_snapshot {
            let e = self.tiles.entries()[idx as usize];
            let needs_init = (e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) != 0;
            let wet_mask = self.tiles.tile_wet_banks_mask(idx);
            let settled_mask = self.tiles.tile_settled_banks_mask(idx);
            let has_any_pigment_slot = (wet_mask | settled_mask) != 0;
            let needs_bake = if needs_init {
                true
            } else if !has_any_pigment_slot {
                // Pure water-only tile: skip DryRt allocation & bake completely!
                false
            } else if active_banks != 0 && has_accum_flags[idx as usize] {
                let f = accum_flags[idx as usize];
                let has_wet_pigment = (f & TILE_STAT_HAS_WET_PIGMENT) != 0;
                let checked = ((f >> TILE_STAT_CHECKED_SETTLED_SHIFT) & 0xF) as u8;
                let nonempty = ((f >> TILE_STAT_HAS_SETTLED_SHIFT) & 0xF) as u8;
                let might_have_settled = (settled_mask & ((!checked & 0xF) | nonempty)) != 0;
                has_wet_pigment || might_have_settled
            } else {
                true
            };

            if needs_bake {
                to_bake.push(idx);
            } else if !retired_early[idx as usize] {
                self.tiles.retire_wet_tile(idx);
                if active_banks != 0 && has_accum_flags[idx as usize] {
                    let f = accum_flags[idx as usize];
                    let checked = ((f >> TILE_STAT_CHECKED_SETTLED_SHIFT) & 0xF) as u8;
                    let nonempty = ((f >> TILE_STAT_HAS_SETTLED_SHIFT) & 0xF) as u8;
                    let keep_mask = (!checked & 0xF) | nonempty;
                    self.tiles.release_empty_settled_banks(idx, keep_mask);
                }
                if let Some(s) = self.tile_dry_streak.get_mut(idx as usize) {
                    *s = 0;
                }
            }
        }

        if !to_bake.is_empty() {
            self.bake_and_retire_tiles(device, queue, &to_bake, false, true);
        }
        self.tiles.compact_empty_pools();
        if self.tiles.needs_settled_pool_shrink() {
            let mut shrink_enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("dry_instantly_shrink_settled_pools"),
            });
            if self
                .tiles
                .maybe_shrink_settled_pools(device, &mut shrink_enc)
            {
                queue.submit(Some(shrink_enc.finish()));
            }
        }
        self.tiles.sync_gpu_metadata(queue);

        self.drying_mode = if prev_mode == DryingMode::Paused {
            DryingMode::Paused
        } else {
            DryingMode::Normal
        };
        self.refresh_wet_state();
    }

    /// Fold 100% of remaining `settled_conc[0..4]` into `dry_RT` and release settled slots
    /// (used by `merge_layer_down` per ADR-0003/0004 before Kubelka merging two layers).
    pub fn consolidate_settled_into_dry_rt(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        if !self.tiles.active_tiles().is_empty() {
            self.dry_instantly(device, queue);
        }
        let settled_tiles = self.tiles.tiles_with_settled_or_wet();
        if settled_tiles.is_empty() {
            return;
        }
        self.bake_and_retire_tiles(device, queue, &settled_tiles, true, false);
        self.tiles.clear_settled_slots(&settled_tiles);
        self.tiles.compact_empty_pools();
        self.tiles.sync_gpu_metadata(queue);
        self.refresh_wet_state();
    }

    fn bake_and_retire_tiles(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        tile_indices: &[u32],
        consolidate_all: bool,
        prune_empty_settled_via_readback: bool,
    ) {
        if tile_indices.is_empty() {
            return;
        }
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("bake_and_retire_tiles"),
        });

        // Pre-reserve exact missing SettledConcBank deltas before allocating to avoid PoT churn.
        if !consolidate_all {
            let mut missing_settled = [0u32; MAX_SLOT_BANKS];
            for &idx in tile_indices {
                if let Some(e) = self.tiles.entries().get(idx as usize) {
                    for b in 0..MAX_SLOT_BANKS {
                        if e.wet_conc_slots[b] != UNALLOCATED_SLOT
                            && e.settled_slots[b] == UNALLOCATED_SLOT
                        {
                            missing_settled[b] += 1;
                        }
                    }
                }
            }
            for (b, &cnt) in missing_settled.iter().enumerate() {
                self.tiles.reserve_channel_family(
                    TileChannelFamily::SettledConcBank(b as u8),
                    cnt,
                    device,
                    &mut enc,
                );
            }
        }

        for &idx in tile_indices {
            // `bake_dry_tiles` overwrites every pixel of a newly-allocated `DryRt` slot
            // (`TILE_FLAG_DRY_RT_NEEDS_INIT`), so skip the dead 128 KiB `clear_buffer` zero-fill!
            self.tiles
                .ensure_dry_rt_uninitialized(idx, device, &mut enc);
            if !consolidate_all {
                if let Some((wet_slots, settled_slots)) = self
                    .tiles
                    .entries()
                    .get(idx as usize)
                    .map(|e| (e.wet_conc_slots, e.settled_slots))
                {
                    for b in 0..MAX_SLOT_BANKS {
                        if wet_slots[b] != UNALLOCATED_SLOT && settled_slots[b] == UNALLOCATED_SLOT
                        {
                            self.tiles.ensure_channel_family(
                                idx,
                                TileChannelFamily::SettledConcBank(b as u8),
                                device,
                                &mut enc,
                            );
                        }
                    }
                }
            }
        }
        self.tiles.sync_gpu_metadata(queue);

        let bake_buf = self.bake_tiles_buffer.clone();
        self.encode_ring_upload(
            device,
            queue,
            &mut enc,
            &bake_buf,
            0,
            bytemuck::cast_slice(tile_indices),
        );
        self.encode_sim_uniforms(
            device,
            queue,
            &mut enc,
            1.0 / 60.0,
            tile_indices.len() as u32,
            if consolidate_all { Some(3) } else { None },
        );

        let prune_staging = if prune_empty_settled_via_readback {
            enc.clear_buffer(&self.tile_stats_flags_buffer, 0, None);
            let stats_bytes = (self.tiles.total_tiles().max(1) as u64) * 4;
            Some(device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("bake_settled_prune_readback"),
                size: stats_bytes,
                usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
                mapped_at_creation: false,
            }))
        } else {
            None
        };

        self.ensure_bake_bg_cached(device);
        if let Some((_, _, bake_bg)) = self.bg_cache.bake.as_ref() {
            let mut pass = enc.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("bake_dry_tiles_pass"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.pipelines.bake_pipeline);
            pass.set_bind_group(0, bake_bg, &[]);
            pass.dispatch_workgroups(TILE_SIZE / 8, TILE_SIZE / 8, tile_indices.len() as u32);
        }

        if let Some(staging) = prune_staging.as_ref() {
            let stats_bytes = (self.tiles.total_tiles().max(1) as u64) * 4;
            enc.copy_buffer_to_buffer(&self.tile_stats_flags_buffer, 0, staging, 0, stats_bytes);
        }
        queue.submit(Some(enc.finish()));

        self.tiles.mark_dry_rt_initialized(tile_indices);
        for &idx in tile_indices {
            self.tiles.retire_wet_tile(idx);
            if let Some(s) = self.tile_dry_streak.get_mut(idx as usize) {
                *s = 0;
            }
        }

        if let Some(staging) = prune_staging {
            let done = Arc::new(AtomicBool::new(false));
            let done_cb = Arc::clone(&done);
            staging
                .slice(..)
                .map_async(wgpu::MapMode::Read, move |res| {
                    if res.is_ok() {
                        done_cb.store(true, Ordering::Release);
                    }
                });
            let _ = device.poll(wgpu::PollType::wait_indefinitely());
            if done.load(Ordering::Acquire) {
                if let Ok(view) = staging.slice(..).get_mapped_range() {
                    let flags_vec: Vec<u32> = bytemuck::cast_slice::<u8, u32>(&view).to_vec();
                    drop(view);
                    staging.unmap();
                    for &idx in tile_indices {
                        if let Some(&f) = flags_vec.get(idx as usize) {
                            let checked = ((f >> TILE_STAT_CHECKED_SETTLED_SHIFT) & 0xF) as u8;
                            let nonempty = ((f >> TILE_STAT_HAS_SETTLED_SHIFT) & 0xF) as u8;
                            let keep_mask = (!checked & 0xF) | nonempty;
                            self.tiles.release_empty_settled_banks(idx, keep_mask);
                        }
                    }
                } else {
                    staging.unmap();
                }
            }
        }

        self.tiles.sync_gpu_metadata(queue);
        self.refresh_wet_state();
    }

    /// Non-blocking poll of any completed async tile-stats & reservoir readback.
    pub fn poll_async_readback(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        if !self
            .readback_slots
            .iter()
            .any(|s| matches!(s.state, StagingState::Pending(_)))
        {
            return;
        }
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
                    RESERVOIR_READBACK_BYTES,
                );
                self.readback_slots[idx].recorded_step = self.step_index;
                self.readback_slots[idx].recorded_epoch = self.tiles.content_epoch();
                self.next_readback_slot = (idx + 1) % 2;
                self.steps_since_readback = 0;
                return Some(idx);
            }
        }
        None
    }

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

    pub fn sync_tile_stats_blocking(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        let mut drained = false;
        let start = self.next_readback_slot;
        for offset in 0..2 {
            let i = (start + offset) % 2;
            if matches!(self.readback_slots[i].state, StagingState::Pending(_)) {
                let _ = device.poll(wgpu::PollType::wait_indefinitely());
                if let StagingState::Pending(flag) = &self.readback_slots[i].state {
                    if flag.load(Ordering::Acquire) {
                        drained |= self.consume_mapped_readback(i, device, queue);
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

    /// Apply one completed statistics readback. Returns `false` when it could not be used because
    /// mapping failed or the tiles were replaced (clear, undo, load) after it was recorded.
    fn consume_mapped_readback(
        &mut self,
        slot_idx: usize,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
    ) -> bool {
        let recorded_step = self.readback_slots[slot_idx].recorded_step;
        if self.readback_slots[slot_idx].recorded_epoch != self.tiles.content_epoch() {
            self.readback_slots[slot_idx].buffer.unmap();
            self.readback_slots[slot_idx].state = StagingState::Idle;
            return false;
        }
        let total = self.tiles.total_tiles() as usize;
        let stats_bytes = total.max(1) * 4;

        let mut res_floats = [0.0f32; 20];
        let mut has_res = false;
        self.scratch_water_stats.clear();
        self.scratch_flags_stats.clear();
        {
            let Ok(view) = self.readback_slots[slot_idx]
                .buffer
                .slice(..)
                .get_mapped_range()
            else {
                self.readback_slots[slot_idx].state = StagingState::Idle;
                return false;
            };
            let water_slice: &[u32] = bytemuck::cast_slice(&view[0..stats_bytes]);
            let flags_slice: &[u32] = bytemuck::cast_slice(&view[stats_bytes..stats_bytes * 2]);
            let res_slice: &[f32] = bytemuck::cast_slice(
                &view[stats_bytes * 2..stats_bytes * 2 + RESERVOIR_READBACK_BYTES as usize],
            );
            self.scratch_water_stats.extend_from_slice(water_slice);
            self.scratch_flags_stats.extend_from_slice(flags_slice);
            if res_slice.len() >= 20 {
                res_floats.copy_from_slice(&res_slice[..20]);
                has_res = true;
            }
        }
        self.readback_slots[slot_idx].buffer.unmap();
        self.readback_slots[slot_idx].state = StagingState::Idle;

        if has_res {
            let init_w = res_floats[1].max(0.01);
            let init_p = res_floats[2].max(0.01);
            let total_p: f32 = res_floats[4..20].iter().copied().sum::<f32>().max(0.0);
            self.reservoir_state = BrushReservoirState {
                water_remaining: (res_floats[0] / init_w).clamp(0.0, 1.0),
                pigment_remaining: (total_p / init_p).clamp(0.0, 1.0),
            };
        }

        let (gw, gh) = self.tiles.grid_dims();
        let active_snapshot: Vec<u32> = self.tiles.active_tiles().to_vec();
        let mut expand_set = TileBitset::new();
        let mut to_retire: Vec<u32> = Vec::new();
        if self.scratch_expand_banks.len() < total {
            self.scratch_expand_banks.resize(total, 0);
        }

        for &tile_idx in &active_snapshot {
            let idx = tile_idx as usize;
            let max_w = self.scratch_water_stats[idx];
            let f = self.scratch_flags_stats[idx];
            let coord = self.tiles.tile_coord(tile_idx);
            let prop_banks = if (f & TILE_STAT_HAS_WET_PIGMENT) != 0 {
                self.tiles.tile_wet_banks_mask(tile_idx)
            } else {
                0
            };

            let mut consider_nb = |nb: u32| {
                if !self.tiles.is_active_tile(nb) {
                    if expand_set.insert(nb) {
                        self.scratch_expand_banks[nb as usize] = prop_banks;
                    } else {
                        self.scratch_expand_banks[nb as usize] |= prop_banks;
                    }
                } else if prop_banks != 0 {
                    // Propagate pigment banks into already-wet neighbors (e.g. from pre-wetting)
                    // so advecting pigment never hits a bank-unallocated wall!
                    let missing = prop_banks & !self.tiles.tile_wet_banks_mask(nb);
                    if missing != 0 {
                        if expand_set.insert(nb) {
                            self.scratch_expand_banks[nb as usize] = missing;
                        } else {
                            self.scratch_expand_banks[nb as usize] |= missing;
                        }
                    }
                }
            };

            if (f & TILE_STAT_EDGE_TOP) != 0 && coord.ty > 0 {
                consider_nb((coord.ty - 1) * gw + coord.tx);
            }
            if (f & TILE_STAT_EDGE_RIGHT) != 0 && coord.tx + 1 < gw {
                consider_nb(coord.ty * gw + (coord.tx + 1));
            }
            if (f & TILE_STAT_EDGE_BOTTOM) != 0 && coord.ty + 1 < gh {
                consider_nb((coord.ty + 1) * gw + coord.tx);
            }
            if (f & TILE_STAT_EDGE_LEFT) != 0 && coord.tx > 0 {
                consider_nb(coord.ty * gw + (coord.tx - 1));
            }

            // A late readback may predate the last dab on this tile. Its "dry" verdict only counts
            // when at least one simulation step ran between that dab and the recording.
            let last_dab_step = self.tile_last_dab_step[idx];
            let recently_dabbed =
                self.step_index.saturating_sub(last_dab_step) < 8 || recorded_step <= last_dab_step;
            if max_w == 0 && (f & TILE_STAT_HAS_WET_PIGMENT) == 0 && !recently_dabbed {
                self.tile_dry_streak[idx] = self.tile_dry_streak[idx].saturating_add(1);
                if self.tile_dry_streak[idx] >= 2 {
                    to_retire.push(tile_idx);
                }
            } else {
                self.tile_dry_streak[idx] = 0;
            }
        }

        if !expand_set.is_empty() {
            let mut to_expand: Vec<(u32, u8)> = Vec::with_capacity(expand_set.len());
            let mut missing_half = 0u32;
            let mut missing_full = 0u32;
            let mut missing_wet = [0u32; MAX_SLOT_BANKS];
            let mut missing_settled = [0u32; MAX_SLOT_BANKS];
            expand_set.drain_each(|nb| {
                let bm = self.scratch_expand_banks[nb as usize];
                self.scratch_expand_banks[nb as usize] = 0;
                let e = self.tiles.entries()[nb as usize];
                if e.fluid_half_slot == UNALLOCATED_SLOT {
                    missing_half += 1;
                }
                if e.fluid_full_slot == UNALLOCATED_SLOT {
                    missing_full += 1;
                }
                for b in 0..MAX_SLOT_BANKS {
                    if (bm & (1u8 << b)) != 0 {
                        if e.wet_conc_slots[b] == UNALLOCATED_SLOT {
                            missing_wet[b] += 1;
                        }
                        if e.settled_slots[b] == UNALLOCATED_SLOT {
                            missing_settled[b] += 1;
                        }
                    }
                }
                to_expand.push((nb, bm));
            });

            let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("expand_wet_frontier"),
            });
            self.tiles.reserve_channel_family(
                TileChannelFamily::FluidHalf,
                missing_half,
                device,
                &mut enc,
            );
            self.tiles.reserve_channel_family(
                TileChannelFamily::FluidFull,
                missing_full,
                device,
                &mut enc,
            );
            for b in 0..MAX_SLOT_BANKS {
                self.tiles.reserve_channel_family(
                    TileChannelFamily::WetConcBank(b as u8),
                    missing_wet[b],
                    device,
                    &mut enc,
                );
                self.tiles.reserve_channel_family(
                    TileChannelFamily::SettledConcBank(b as u8),
                    missing_settled[b],
                    device,
                    &mut enc,
                );
            }
            for &(nb, bm) in &to_expand {
                self.tiles
                    .ensure_wet_tile_with_banks(nb, bm, device, &mut enc);
                self.tile_dry_streak[nb as usize] = 0;
                self.tile_last_dab_step[nb as usize] = self.step_index;
            }
            self.tiles.sync_gpu_metadata(queue);
            queue.submit(Some(enc.finish()));
        }

        if !to_retire.is_empty() {
            // Partition retiring tiles: pure water / pigment-free tiles retire directly without
            // allocating permanent 128 KiB `DryRt` slots!
            let mut to_bake: Vec<u32> = Vec::new();
            let mut retired_direct = false;
            for &tile_idx in &to_retire {
                let e = self.tiles.entries()[tile_idx as usize];
                let needs_init = (e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) != 0;
                let wet_mask = self.tiles.tile_wet_banks_mask(tile_idx);
                let settled_mask = self.tiles.tile_settled_banks_mask(tile_idx);
                let has_any_pigment_slot = (wet_mask | settled_mask) != 0;
                let f = self.scratch_flags_stats[tile_idx as usize];
                let has_wet_pigment = (f & TILE_STAT_HAS_WET_PIGMENT) != 0;
                let checked = ((f >> TILE_STAT_CHECKED_SETTLED_SHIFT) & 0xF) as u8;
                let nonempty = ((f >> TILE_STAT_HAS_SETTLED_SHIFT) & 0xF) as u8;
                let might_have_settled = (settled_mask & ((!checked & 0xF) | nonempty)) != 0;
                let needs_bake =
                    needs_init || (has_any_pigment_slot && (has_wet_pigment || might_have_settled));
                if needs_bake {
                    to_bake.push(tile_idx);
                } else {
                    self.tiles.retire_wet_tile(tile_idx);
                    let keep_mask = (!checked & 0xF) | nonempty;
                    self.tiles.release_empty_settled_banks(tile_idx, keep_mask);
                    self.tile_dry_streak[tile_idx as usize] = 0;
                    retired_direct = true;
                }
            }

            let mut freed_settled = 0u32;
            if !to_bake.is_empty() {
                self.bake_and_retire_tiles(device, queue, &to_bake, false, false);
                for &tile_idx in &to_bake {
                    let f = self.scratch_flags_stats[tile_idx as usize];
                    let checked = ((f >> TILE_STAT_CHECKED_SETTLED_SHIFT) & 0xF) as u8;
                    let nonempty = ((f >> TILE_STAT_HAS_SETTLED_SHIFT) & 0xF) as u8;
                    let keep_mask = (!checked & 0xF) | nonempty;
                    freed_settled += self.tiles.release_empty_settled_banks(tile_idx, keep_mask);
                }
            }
            self.tiles.compact_empty_pools();

            // Hysteretic wet-slab shrink when active wet count drops below 25% of capacity.
            let mut shrunk_wet = false;
            if self.tiles.needs_wet_pool_shrink() {
                let mut shrink_enc =
                    device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                        label: Some("shrink_wet_pools"),
                    });
                if self.tiles.maybe_shrink_wet_pools(device, &mut shrink_enc) {
                    queue.submit(Some(shrink_enc.finish()));
                    shrunk_wet = true;
                }
            }
            if retired_direct || freed_settled > 0 || shrunk_wet {
                self.tiles.sync_gpu_metadata(queue);
            }
        }

        self.refresh_wet_state();
        true
    }
}

impl MediumModule for WatercolorMedium {
    fn id(&self) -> &'static str {
        self.medium_kind.id()
    }

    fn kind(&self) -> MediumKind {
        self.medium_kind
    }

    fn set_kind(&mut self, kind: MediumKind) {
        self.set_medium_kind(kind);
    }

    fn optical_descriptor(&self) -> OpticalDescriptor {
        self.medium_kind.optical_descriptor_for_state(
            self.wet_state,
            self.tiles.has_any_graphite(),
            self.active_tile_fraction(),
        )
    }

    fn wet_state(&self) -> LayerWetState {
        self.wet_state
    }

    fn refresh_wet_state(&mut self) {
        WatercolorMedium::refresh_wet_state(self);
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

    fn tile_stats(&self) -> TilePoolStats {
        WatercolorMedium::tile_stats(self)
    }

    fn reservoir_state(&self) -> BrushReservoirState {
        WatercolorMedium::reservoir_state(self)
    }

    fn tile_pool(&self) -> &SparseTileManager {
        WatercolorMedium::tiles(self)
    }

    fn tile_pool_mut(&mut self) -> &mut SparseTileManager {
        WatercolorMedium::tiles_mut(self)
    }

    fn support_gpu(&self) -> &SupportGpuResources {
        WatercolorMedium::support_gpu(self)
    }

    fn pigment_uniform_buffer(&self) -> &wgpu::Buffer {
        WatercolorMedium::pigment_uniform_buffer(self)
    }

    fn dry_rt_slab_buffers(&self) -> [&wgpu::Buffer; MAX_DRY_RT_SLABS] {
        WatercolorMedium::dry_rt_slab_buffers(self)
    }

    fn sim_params(&self) -> WatercolorSimParams {
        WatercolorMedium::params(self)
    }

    fn mark_all_tiles_dirty(&mut self) {
        WatercolorMedium::mark_all_tiles_dirty(self);
    }

    fn flush_dirty_tiles_to_gpu_with_bounds(&mut self, queue: &wgpu::Queue) -> (u32, [u32; 4]) {
        WatercolorMedium::flush_dirty_tiles_to_gpu_with_bounds(self, queue)
    }

    fn predict_touched_tiles(&self, dabs: &[FootprintDab]) -> Vec<u32> {
        WatercolorMedium::predict_touched_tiles(self, dabs)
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

        let mut dispatch_list: Vec<(DabRoute, DabDispatchUniformGpu)> =
            Vec::with_capacity(dabs.len());
        let mut touched_set = core::mem::take(&mut self.scratch_touched);
        touched_set.clear();
        let mut any_watercolor = false;
        let mut any_graphite = false;
        let mut any_mask = false;

        let recipe_slots = self
            .active_recipe
            .map(|r| r.slots)
            .unwrap_or([0.0; MAX_PIGMENT_SLOTS]);
        let mut recipe_bank_mask = 0u8;
        for (i, &w) in recipe_slots.iter().enumerate() {
            if w > 1e-5 {
                recipe_bank_mask |= 1u8 << (i / 4);
            }
        }

        for dab in dabs {
            let is_mask = is_mask_dab(dab);
            let is_dry = !is_mask && (dab.flags & DAB_FLAG_DRY_MEDIA) != 0;
            let is_erase_graphite = (dab.flags & DAB_FLAG_ERASE_GRAPHITE) != 0
                || dab.tool_kind == ToolKind::KneadedEraser as u32;

            let bbox = compute_dab_bbox_pixels(dab, cw, ch);
            let [min_x, min_y, max_x, max_y] = bbox;

            let tx0 = (min_x / TILE_SIZE).min(gw - 1);
            let ty0 = (min_y / TILE_SIZE).min(gh - 1);
            let tx1 = (max_x / TILE_SIZE).min(gw - 1);
            let ty1 = (max_y / TILE_SIZE).min(gh - 1);

            let mut tile_count = 0u32;
            let route = if is_mask {
                DabRoute::Mask
            } else if is_dry {
                DabRoute::Graphite
            } else {
                DabRoute::Watercolor
            };
            if is_mask {
                any_mask = true;
                let is_remove = is_mask_remove_dab(dab);
                for ty in ty0..=ty1 {
                    for tx in tx0..=tx1 {
                        let idx = ty * gw + tx;
                        if is_remove {
                            // Rubbing bare paper never allocates a reserve tile.
                            if self.tiles.entries()[idx as usize].mask_slot != UNALLOCATED_SLOT {
                                tile_count += 1;
                                touched_set.insert(idx);
                            }
                        } else {
                            self.tiles.ensure_mask_tile(idx, device, encoder);
                            tile_count += 1;
                            touched_set.insert(idx);
                        }
                    }
                }
            } else if is_dry {
                any_graphite = true;
                for ty in ty0..=ty1 {
                    for tx in tx0..=tx1 {
                        let idx = ty * gw + tx;
                        if is_erase_graphite {
                            // Never allocate graphite tiles when erasing empty canvas!
                            if self.tiles.entries()[idx as usize].graphite_slot != UNALLOCATED_SLOT
                            {
                                tile_count += 1;
                                touched_set.insert(idx);
                            }
                        } else {
                            self.tiles.ensure_graphite_tile(idx, device, encoder);
                            tile_count += 1;
                            touched_set.insert(idx);
                        }
                    }
                }
            } else {
                any_watercolor = true;
                for ty in ty0..=ty1 {
                    for tx in tx0..=tx1 {
                        let idx = ty * gw + tx;
                        tile_count += 1;
                        touched_set.insert(idx);
                    }
                }

                if (dab.flags & engine_stroke::DAB_FLAG_STROKE_START) != 0 {
                    self.stroke_picked_banks_mask = 0;
                }
                let is_lifting = (dab.flags & DAB_FLAG_LIFTING) != 0
                    || dab.tool_kind == ToolKind::AbsorbentSponge as u32;
                let is_water_brush = !is_lifting && dab.tool_kind == ToolKind::WaterBrush as u32;
                let is_gouache = (dab.flags & DAB_FLAG_GOUACHE_BODY) != 0
                    || dab.tool_kind == ToolKind::GouacheOpaque as u32;

                // Pre-allocate a precision pixel-space wet halo (`>= 24 px` beyond `bbox`, which
                // already includes `1.38*r + 4 px`) so spreading never clips before dynamic edge
                // expansion triggers (~4 px from tile border) while avoiding dead 64 px outer rings.
                const WET_HALO_MARGIN_PX: u32 = 24;
                let htx0 = (min_x.saturating_sub(WET_HALO_MARGIN_PX) / TILE_SIZE).min(gw - 1);
                let hty0 = (min_y.saturating_sub(WET_HALO_MARGIN_PX) / TILE_SIZE).min(gh - 1);
                let htx1 =
                    (max_x.saturating_add(WET_HALO_MARGIN_PX).min(cw - 1) / TILE_SIZE).min(gw - 1);
                let hty1 =
                    (max_y.saturating_add(WET_HALO_MARGIN_PX).min(ch - 1) / TILE_SIZE).min(gh - 1);
                let mut wet_banks_in_halo = 0u8;
                let mut settled_banks_in_halo = 0u8;
                let mut missing_half = 0u32;
                let mut missing_full = 0u32;
                for ty in hty0..=hty1 {
                    for tx in htx0..=htx1 {
                        let idx = (ty * gw + tx) as usize;
                        let entry = self.tiles.entries()[idx];
                        if entry.fluid_half_slot == UNALLOCATED_SLOT {
                            missing_half += 1;
                        }
                        if entry.fluid_full_slot == UNALLOCATED_SLOT {
                            missing_full += 1;
                        }
                        for (b, &slot) in entry.wet_conc_slots.iter().enumerate() {
                            if slot != UNALLOCATED_SLOT {
                                wet_banks_in_halo |= 1u8 << b;
                            }
                        }
                        for (b, &slot) in entry.settled_slots.iter().enumerate() {
                            if slot != UNALLOCATED_SLOT {
                                settled_banks_in_halo |= 1u8 << b;
                            }
                        }
                    }
                }
                if !is_lifting {
                    self.stroke_picked_banks_mask |= wet_banks_in_halo | settled_banks_in_halo;
                }
                // Local-halo lazy pigment bank allocation:
                // - AbsorbentSponge / lifting only attenuates already-allocated slots (`0` new banks).
                // - WaterBrush only allocates banks actually present in its local wet/settled halo.
                // - GouacheOpaque allocates its own pigment + banks encountered during this stroke.
                // - Watercolor brushes allocate their own recipe/slot + local settled banks to rewet.
                let effective_bank_mask = if is_lifting {
                    0
                } else if is_water_brush {
                    wet_banks_in_halo | settled_banks_in_halo
                } else if is_gouache {
                    recipe_bank_mask
                        | (1u8 << ((dab.pigment_slot as usize).min(15) / 4))
                        | wet_banks_in_halo
                        | settled_banks_in_halo
                        | self.stroke_picked_banks_mask
                } else {
                    recipe_bank_mask
                        | (1u8 << ((dab.pigment_slot as usize).min(15) / 4))
                        | settled_banks_in_halo
                };
                self.tiles.reserve_channel_family(
                    TileChannelFamily::FluidHalf,
                    missing_half,
                    device,
                    encoder,
                );
                self.tiles.reserve_channel_family(
                    TileChannelFamily::FluidFull,
                    missing_full,
                    device,
                    encoder,
                );
                if effective_bank_mask != 0 {
                    let mut missing_wet = [0u32; MAX_SLOT_BANKS];
                    let mut missing_settled = [0u32; MAX_SLOT_BANKS];
                    for ty in hty0..=hty1 {
                        for tx in htx0..=htx1 {
                            let entry = self.tiles.entries()[(ty * gw + tx) as usize];
                            for b in 0..MAX_SLOT_BANKS {
                                if (effective_bank_mask & (1u8 << b)) != 0 {
                                    if entry.wet_conc_slots[b] == UNALLOCATED_SLOT {
                                        missing_wet[b] += 1;
                                    }
                                    if entry.settled_slots[b] == UNALLOCATED_SLOT {
                                        missing_settled[b] += 1;
                                    }
                                }
                            }
                        }
                    }
                    for b in 0..MAX_SLOT_BANKS {
                        self.tiles.reserve_channel_family(
                            TileChannelFamily::WetConcBank(b as u8),
                            missing_wet[b],
                            device,
                            encoder,
                        );
                        self.tiles.reserve_channel_family(
                            TileChannelFamily::SettledConcBank(b as u8),
                            missing_settled[b],
                            device,
                            encoder,
                        );
                    }
                }
                for ty in hty0..=hty1 {
                    for tx in htx0..=htx1 {
                        let idx = ty * gw + tx;
                        self.tiles.ensure_wet_tile_with_banks(
                            idx,
                            effective_bank_mask,
                            device,
                            encoder,
                        );
                        self.tile_dry_streak[idx as usize] = 0;
                        self.tile_last_dab_step[idx as usize] = self.step_index;
                    }
                }
            }

            let dyn_cfg = self.active_dynamics.sanitized();
            dispatch_list.push((
                route,
                DabDispatchUniformGpu {
                    dab: *dab,
                    tile_offset: 0,
                    tile_count,
                    wet_amount_override: 0.0,
                    _pad2: 0,
                    recipe: recipe_slots,
                    dynamics: [
                        dyn_cfg.opacity,
                        dyn_cfg.flow,
                        dyn_cfg.granulation_boost,
                        0.0,
                    ],
                    bbox,
                },
            ));
        }

        touched_set.drain_each(|idx| {
            self.tiles.mark_tile_dirty(idx);
        });
        self.scratch_touched = touched_set;
        self.tiles.sync_gpu_metadata(queue);
        self.ensure_dab_staging_capacity(device, dispatch_list.len());
        let ring_base = self.alloc_dab_ring_base(dispatch_list.len());

        let sim_u =
            self.build_sim_uniforms(1.0 / 60.0, self.tiles.active_tiles().len() as u32, None);
        let needed_bytes = dispatch_list.len() * self.dab_uniform_stride;
        let mut packed_uniforms = core::mem::take(&mut self.scratch_packed_uniforms);
        packed_uniforms.clear();
        packed_uniforms.resize(needed_bytes, 0);
        for (i, (_, disp)) in dispatch_list.iter().enumerate() {
            let start = i * self.dab_uniform_stride;
            let bytes = bytemuck::bytes_of(disp);
            packed_uniforms[start..start + bytes.len()].copy_from_slice(bytes);
        }

        // Command-stream-ordered upload via persistent ring buffer (zero `MTLBuffer` allocs/batch!).
        let dab_sim_buf = self.dab_sim_uniform_buffer.clone();
        let dab_disp_buf = self.dab_dispatch_buffer.clone();
        self.encode_ring_upload(
            device,
            queue,
            encoder,
            &dab_sim_buf,
            0,
            bytemuck::bytes_of(&sim_u),
        );
        self.encode_ring_upload(
            device,
            queue,
            encoder,
            &dab_disp_buf,
            (ring_base * self.dab_uniform_stride) as u64,
            &packed_uniforms,
        );
        self.scratch_packed_uniforms = packed_uniforms;

        let wc_bg_idx = if any_watercolor {
            Some(self.ensure_dab_bg_cached(device))
        } else {
            None
        };
        if any_graphite || any_mask {
            self.ensure_graphite_bg_cached(device);
        }

        {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("brush_dab_batch_pass"),
                timestamp_writes: None,
            });
            let wc_bg = wc_bg_idx.map(|i| &self.bg_cache.dab[i].1);
            let gr_bg = if any_graphite || any_mask {
                self.bg_cache.graphite.as_ref()
            } else {
                None
            };
            for (i, (route, disp)) in dispatch_list.iter().enumerate() {
                if disp.tile_count == 0 {
                    continue;
                }
                let dyn_offset = ((ring_base + i) * self.dab_uniform_stride) as u32;
                let bw = disp.bbox[2].saturating_sub(disp.bbox[0]) + 1;
                let bh = disp.bbox[3].saturating_sub(disp.bbox[1]) + 1;
                let wg_x = bw.div_ceil(8);
                let wg_y = bh.div_ceil(8);
                if *route == DabRoute::Mask {
                    if let Some(bg) = gr_bg {
                        // One invocation per packed `R8x4` word (4 pixels from the aligned left edge).
                        let words = (disp.bbox[2].saturating_sub(disp.bbox[0] & !3u32)) / 4 + 1;
                        pass.set_pipeline(&self.pipelines.mask_dab_pipeline);
                        pass.set_bind_group(0, bg, &[dyn_offset]);
                        pass.dispatch_workgroups(words.div_ceil(8), wg_y, 1);
                    }
                } else if *route == DabRoute::Graphite {
                    if let Some(bg) = gr_bg {
                        pass.set_pipeline(&self.pipelines.graphite_dab_pipeline);
                        pass.set_bind_group(0, bg, &[dyn_offset]);
                        pass.dispatch_workgroups(wg_x, wg_y, 1);
                    }
                } else if let Some(bg) = wc_bg {
                    pass.set_pipeline(&self.pipelines.reservoir_prepare_pipeline);
                    pass.set_bind_group(0, bg, &[dyn_offset]);
                    pass.dispatch_workgroups(1, 1, 1);

                    pass.set_pipeline(&self.pipelines.apply_dab_pipeline);
                    pass.set_bind_group(0, bg, &[dyn_offset]);
                    pass.dispatch_workgroups(wg_x, wg_y, 1);

                    pass.set_pipeline(&self.pipelines.reservoir_commit_pipeline);
                    pass.set_bind_group(0, bg, &[dyn_offset]);
                    pass.dispatch_workgroups(1, 1, 1);
                }
            }
        }

        if any_watercolor {
            if let Some(last) = dabs.iter().rev().find(|d| {
                (d.flags & (DAB_FLAG_DRY_MEDIA | engine_stroke::DAB_FLAG_MIRRORED)) == 0
                    && !is_mask_dab(d)
            }) {
                if (last.flags & engine_stroke::DAB_FLAG_STROKE_START) != 0 {
                    self.reservoir_state = BrushReservoirState {
                        water_remaining: 1.0,
                        pigment_remaining: if last.pigment_load > 0.0 { 1.0 } else { 0.0 },
                    };
                }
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

        let (substeps, sub_dt) = compute_cfl_substeps(dt_sec);
        self.tiles.sync_gpu_metadata(queue);
        let pigment_active_count = self.tiles.pigment_active_tiles().len() as u32;
        self.encode_sim_steps_coalesced(
            device,
            queue,
            encoder,
            sub_dt,
            active_count,
            pigment_active_count,
            substeps,
            true,
            None,
        );
        self.tiles.mark_active_tiles_dirty();
        self.refresh_wet_state();
    }

    fn step_simulation_batch(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        steps: u32,
        dt_sec: f32,
    ) {
        WatercolorMedium::step_simulation_batch(self, device, queue, encoder, steps, dt_sec);
    }

    fn step_simulation_batch_with_timestamps(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        steps: u32,
        dt_sec: f32,
        timestamps: Option<SimPassTimestampQueries<'_>>,
    ) -> u8 {
        WatercolorMedium::step_simulation_batch_with_timestamps(
            self, device, queue, encoder, steps, dt_sec, timestamps,
        )
    }

    fn wet_entire_support(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        amount: f32,
    ) {
        WatercolorMedium::wet_entire_support(self, device, queue, encoder, amount);
    }

    fn dry_instantly(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        WatercolorMedium::dry_instantly(self, device, queue);
    }

    fn consolidate_settled_into_dry_rt(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        WatercolorMedium::consolidate_settled_into_dry_rt(self, device, queue);
    }

    fn set_support_gpu(&mut self, support: Arc<SupportGpuResources>) {
        WatercolorMedium::set_support_gpu(self, support);
    }

    fn set_active_recipe(&mut self, recipe: Option<PigmentRecipe>) {
        WatercolorMedium::set_active_recipe(self, recipe);
    }

    fn set_active_dynamics(&mut self, dynamics: BrushDynamics) {
        WatercolorMedium::set_active_dynamics(self, dynamics);
    }

    fn reset_reservoir_for_rinse(&mut self, queue: &wgpu::Queue) {
        WatercolorMedium::reset_reservoir_for_rinse(self, queue);
    }

    fn set_drying_speed(&mut self, speed: f32) {
        WatercolorMedium::set_drying_speed(self, speed);
    }

    fn set_gravity(&mut self, tilt_x: f32, tilt_y: f32) {
        WatercolorMedium::set_gravity(self, tilt_x, tilt_y);
    }

    fn set_drying_mode(&mut self, mode: DryingMode) {
        WatercolorMedium::set_drying_mode(self, mode);
    }

    fn set_paused_inactive(&mut self, paused: bool) {
        WatercolorMedium::set_paused_inactive(self, paused);
    }

    fn poll_async_readback(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        WatercolorMedium::poll_async_readback(self, device, queue);
    }

    fn encode_stats_readback_if_due(
        &mut self,
        encoder: &mut wgpu::CommandEncoder,
        force: bool,
    ) -> Option<usize> {
        WatercolorMedium::encode_stats_readback_if_due(self, encoder, force)
    }

    fn arm_stats_readback(&mut self, slot_idx: usize) {
        WatercolorMedium::arm_stats_readback(self, slot_idx);
    }

    fn sync_tile_stats_blocking(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        WatercolorMedium::sync_tile_stats_blocking(self, device, queue);
    }

    fn clear(&mut self, queue: &wgpu::Queue) {
        self.tiles.bump_content_epoch();
        self.tiles.mark_all_tiles_dirty();
        self.tile_dry_streak.fill(0);
        self.tile_last_dab_step.fill(0);
        self.wet_state = LayerWetState::Dry;
        self.step_index = 0;
        self.steps_since_readback = 0;
        self.stroke_picked_banks_mask = 0;
        let active: Vec<u32> = self.tiles.active_tiles().to_vec();
        for idx in active {
            self.tiles.retire_wet_tile(idx);
        }
        self.tiles.compact_empty_pools();
        Self::write_default_reservoir(queue, &self.reservoir_buffer, 0.65, 0.72);
        self.reservoir_state = BrushReservoirState::default();
        self.tiles.sync_gpu_metadata(queue);
    }

    fn clear_all(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        WatercolorMedium::clear_with_device(self, device, queue);
    }

    fn clone_layer_state(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        dst: &mut dyn MediumModule,
    ) {
        dst.set_kind(self.medium_kind);
        self.tiles
            .clone_gpu_tiles_into(device, queue, encoder, dst.tile_pool_mut());
        dst.refresh_wet_state();
    }
}

impl WatercolorMedium {
    /// Full GPU clear releasing and dropping all wet, settled, dry, and graphite tile pools.
    pub fn clear_with_device(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        self.tiles.clear_all(device, queue);
        self.tile_dry_streak.fill(0);
        self.tile_last_dab_step.fill(0);
        self.wet_state = LayerWetState::Dry;
        self.step_index = 0;
        self.steps_since_readback = 0;
        self.stroke_picked_banks_mask = 0;
        Self::write_default_reservoir(queue, &self.reservoir_buffer, 0.65, 0.72);
        self.reservoir_state = BrushReservoirState::default();
        self.write_sim_uniforms(queue, 1.0 / 60.0, 0, None);
    }

    /// Clear all tile state while keeping existing GPU tile pools & BindGroup caches alive,
    /// recording any buffer clears directly into the caller's `CommandEncoder` (zero extra submit).
    pub fn clear_preserving_pools(
        &mut self,
        encoder: &mut wgpu::CommandEncoder,
        queue: &wgpu::Queue,
    ) {
        self.tiles.clear_preserving_pools(encoder, queue);
        self.tile_dry_streak.fill(0);
        self.tile_last_dab_step.fill(0);
        self.wet_state = LayerWetState::Dry;
        self.step_index = 0;
        self.steps_since_readback = 0;
        self.stroke_picked_banks_mask = 0;
        Self::write_default_reservoir(queue, &self.reservoir_buffer, 0.65, 0.72);
        self.reservoir_state = BrushReservoirState::default();
        self.write_sim_uniforms(queue, 1.0 / 60.0, 0, None);
    }

    /// Encode `steps` consecutive watercolor simulation steps (with CFL substepping for `dt_sec`)
    /// into ONE single `ComputePass`.
    pub fn step_simulation_batch(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        steps: u32,
        dt_sec: f32,
    ) {
        let _ =
            self.step_simulation_batch_with_timestamps(device, queue, encoder, steps, dt_sec, None);
    }

    /// Encode `steps` consecutive watercolor simulation steps with optional per-phase GPU timestamp
    /// queries (`fluid_half`, `fluid_full`, `pigment_transport`) on step 0 (`BL-001b`).
    pub fn step_simulation_batch_with_timestamps(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        steps: u32,
        dt_sec: f32,
        timestamps: Option<SimPassTimestampQueries<'_>>,
    ) -> u8 {
        if steps == 0 {
            return 0;
        }
        let active_count = self.tiles.active_tiles().len() as u32;
        if active_count == 0 {
            self.wet_state = LayerWetState::Dry;
            return 0;
        }

        let (substeps_per_step, sub_dt) = compute_cfl_substeps(dt_sec);
        let total_substeps = steps.saturating_mul(substeps_per_step);
        self.tiles.sync_gpu_metadata(queue);
        let pigment_active_count = self.tiles.pigment_active_tiles().len() as u32;
        let mask = self.encode_sim_steps_coalesced(
            device,
            queue,
            encoder,
            sub_dt,
            active_count,
            pigment_active_count,
            total_substeps,
            true,
            timestamps,
        );
        self.tiles.mark_active_tiles_dirty();
        self.refresh_wet_state();
        mask
    }

    /// Encode `step_count` full watercolor simulation steps (Pass A half-res shallow-water +
    /// 2× 3-iteration shared-memory RBGS + Pass B full-res fluid + Pass C fused multi-bank
    /// pigment transport) into ONE SINGLE `ComputePass` (or 3 timestamped passes for step 0
    /// when `timestamps` is `Some` for `BL-001b` GPU pass profiling).
    #[allow(clippy::too_many_arguments)]
    fn encode_sim_steps_coalesced(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        dt_sec: f32,
        active_count: u32,
        pigment_active_count: u32,
        step_count: u32,
        clear_stats: bool,
        timestamps: Option<SimPassTimestampQueries<'_>>,
    ) -> u8 {
        if step_count == 0 || active_count == 0 {
            return 0;
        }
        if clear_stats {
            encoder.clear_buffer(&self.tile_stats_water_buffer, 0, None);
            encoder.clear_buffer(&self.tile_stats_flags_buffer, 0, None);
        }

        let steps_usize = step_count as usize;
        self.ensure_sim_step_staging_capacity(device, steps_usize);
        let ring_base = self.alloc_sim_step_ring_base(steps_usize);

        let orig_step_index = self.step_index;
        let orig_steps_since_rb = self.steps_since_readback;
        let mut base_uniform = self.build_sim_uniforms(dt_sec, active_count, None);
        let stride = self.sim_step_uniform_stride;
        let needed_bytes = steps_usize * stride;
        let mut packed_uniforms = core::mem::take(&mut self.scratch_packed_uniforms);
        packed_uniforms.clear();
        packed_uniforms.resize(needed_bytes, 0);
        for step in 0..steps_usize {
            base_uniform.step_index = orig_step_index.wrapping_add(step as u32);
            let start = step * stride;
            let bytes = bytemuck::bytes_of(&base_uniform);
            packed_uniforms[start..start + bytes.len()].copy_from_slice(bytes);
        }
        let sim_step_buf = self.sim_step_uniform_buffer.clone();
        self.encode_ring_upload(
            device,
            queue,
            encoder,
            &sim_step_buf,
            (ring_base * stride) as u64,
            &packed_uniforms,
        );
        self.scratch_packed_uniforms = packed_uniforms;

        let active_banks = if pigment_active_count > 0 {
            self.tiles.active_wet_banks_mask()
        } else {
            0
        };
        let use_multi =
            active_banks.count_ones() > 1 && self.pipelines.pigment_multi_pipeline.is_some();

        // Pre-plan exact ping-pong BindGroup indices for up to 2 alternating step parities
        // (every step flips fh_idx, ff_idx, and active wc_idxs once, so parity has period 2!).
        struct StepPlan {
            fh_a: usize,
            fh_b: usize,
            ff: usize,
            pigment_multi_idx: Option<usize>,
            pigment_single: [Option<usize>; MAX_SLOT_BANKS],
        }

        let unique_parities = step_count.min(2) as usize;
        let mut plans: [Option<StepPlan>; 2] = [None, None];

        for slot in plans.iter_mut().take(unique_parities) {
            // Pass A starts at (fh, ff): advect(fh_a)->fh^1, div+rbgs1(fh_b)->fh,
            // rbgs2(fh_a)->fh^1, project(fh_b)->fh => even swaps, ends back at fh!
            let fh_a = self.ensure_fluid_half_bg_cached(device);
            self.tiles.swap_fluid_half();
            let fh_b = self.ensure_fluid_half_bg_cached(device);
            self.tiles.swap_fluid_half();
            // Pass B reads fh (current) and ff:
            let ff = self.ensure_fluid_full_bg_cached(device);
            self.tiles.swap_fluid_full();
            // Pass C reads fh^1 and ff^1:
            let (pigment_multi_idx, pigment_single) = if use_multi {
                let idx = self.ensure_pigment_multi_bg_cached(device, active_banks);
                for bank in 0..MAX_SLOT_BANKS {
                    if (active_banks & (1u8 << bank)) != 0 {
                        self.tiles.swap_wet_conc_bank(bank);
                    }
                }
                (idx, [None; MAX_SLOT_BANKS])
            } else {
                let mut single = [None; MAX_SLOT_BANKS];
                for (bank, single_slot) in single.iter_mut().enumerate() {
                    if (active_banks & (1u8 << bank)) != 0 {
                        *single_slot = Some(self.ensure_pigment_bg_cached(device, bank));
                        self.tiles.swap_wet_conc_bank(bank);
                    }
                }
                (None, single)
            };
            *slot = Some(StepPlan {
                fh_a,
                fh_b,
                ff,
                pigment_multi_idx,
                pigment_single,
            });
        }

        // Advance tiles to final ping-pong parity cleanly: we already simulated `unique_parities`
        // parity flips above; if `step_count > unique_parities` and `(step_count - unique_parities)`
        // is odd, flip once more so post-pass CPU parity matches the GPU buffers exactly!
        if (steps_usize - unique_parities) & 1 == 1 {
            self.tiles.swap_fluid_full();
            for bank in 0..MAX_SLOT_BANKS {
                if (active_banks & (1u8 << bank)) != 0 {
                    self.tiles.swap_wet_conc_bank(bank);
                }
            }
        }
        self.step_index = orig_step_index.wrapping_add(step_count);
        self.steps_since_readback = orig_steps_since_rb.saturating_add(step_count);

        struct ResolvedStepPlan<'a> {
            fh_a: &'a wgpu::BindGroup,
            fh_b: &'a wgpu::BindGroup,
            ff: &'a wgpu::BindGroup,
            pigment_multi: Option<&'a wgpu::BindGroup>,
            pigment_single: [Option<&'a wgpu::BindGroup>; MAX_SLOT_BANKS],
        }

        let mut resolved_plans: [Option<ResolvedStepPlan<'_>>; 2] = [None, None];
        for (i, plan_opt) in plans.iter().take(unique_parities).enumerate() {
            let Some(p) = plan_opt.as_ref() else {
                return 0;
            };
            let (Some(fh_a), Some(fh_b), Some(ff)) = (
                self.bg_cache.fluid_half[p.fh_a].as_ref(),
                self.bg_cache.fluid_half[p.fh_b].as_ref(),
                self.bg_cache.fluid_full[p.ff].as_ref(),
            ) else {
                debug_assert!(false, "simulation bind group cache missing expected slot");
                return 0;
            };
            let pigment_multi = p
                .pigment_multi_idx
                .and_then(|idx| self.bg_cache.pigment_multi.get(idx))
                .map(|(_, bg)| bg);
            let mut pigment_single = [None; MAX_SLOT_BANKS];
            for bank in 0..MAX_SLOT_BANKS {
                if let Some(s) = p.pigment_single[bank] {
                    let Some(bg) = self.bg_cache.pigment[bank][s].as_ref() else {
                        debug_assert!(false, "pigment bind group cache missing expected slot");
                        return 0;
                    };
                    pigment_single[bank] = Some(bg);
                }
            }
            resolved_plans[i] = Some(ResolvedStepPlan {
                fh_a,
                fh_b,
                ff,
                pigment_multi,
                pigment_single,
            });
        }

        let Some(first_plan) = resolved_plans[0].as_ref() else {
            return 0;
        };

        let half_wg = HALF_TILE_SIZE / 16;
        let jacobi_wg = HALF_TILE_SIZE / 16;
        let full_wg = TILE_SIZE / 16;
        let multi_wg = TILE_SIZE / 8;

        let mut written_mask = 0u8;
        let start_coalesced_step = if let Some(ts) = timestamps {
            let dyn_offset = (ring_base * stride) as u32;

            // Pass A: fluid_half (advect -> div -> 2x rbgs_3x -> project)
            {
                let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                    label: Some("sim_fluid_half_profiled"),
                    timestamp_writes: Some(wgpu::ComputePassTimestampWrites {
                        query_set: ts.query_set,
                        beginning_of_pass_write_index: Some(ts.fluid_half.0),
                        end_of_pass_write_index: Some(ts.fluid_half.1),
                    }),
                });
                pass.set_pipeline(&self.pipelines.fluid_half_advect_pipeline);
                pass.set_bind_group(0, first_plan.fh_a, &[dyn_offset]);
                pass.dispatch_workgroups(half_wg, half_wg, active_count);

                pass.set_pipeline(&self.pipelines.fluid_half_div_rbgs_3x_pipeline);
                pass.set_bind_group(0, first_plan.fh_b, &[dyn_offset]);
                pass.dispatch_workgroups(jacobi_wg, jacobi_wg, active_count);

                pass.set_pipeline(&self.pipelines.fluid_half_rbgs_3x_pipeline);
                pass.set_bind_group(0, first_plan.fh_a, &[dyn_offset]);
                pass.dispatch_workgroups(jacobi_wg, jacobi_wg, active_count);

                pass.set_pipeline(&self.pipelines.fluid_half_project_pipeline);
                pass.set_bind_group(0, first_plan.fh_b, &[dyn_offset]);
                pass.dispatch_workgroups(half_wg, half_wg, active_count);
            }
            written_mask |= SIM_TS_BIT_FLUID_HALF;

            // Pass B: fluid_full
            {
                let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                    label: Some("sim_fluid_full_profiled"),
                    timestamp_writes: Some(wgpu::ComputePassTimestampWrites {
                        query_set: ts.query_set,
                        beginning_of_pass_write_index: Some(ts.fluid_full.0),
                        end_of_pass_write_index: Some(ts.fluid_full.1),
                    }),
                });
                pass.set_pipeline(&self.pipelines.fluid_full_pipeline);
                pass.set_bind_group(0, first_plan.ff, &[dyn_offset]);
                pass.dispatch_workgroups(full_wg, full_wg, active_count);
            }
            written_mask |= SIM_TS_BIT_FLUID_FULL;

            // Pass C: pigment_transport (only when at least one pigment bank is active)
            let has_pigment_pass = (self.pipelines.pigment_multi_pipeline.is_some()
                && first_plan.pigment_multi.is_some())
                || first_plan.pigment_single.iter().any(Option::is_some);
            if has_pigment_pass {
                let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                    label: Some("sim_pigment_profiled"),
                    timestamp_writes: Some(wgpu::ComputePassTimestampWrites {
                        query_set: ts.query_set,
                        beginning_of_pass_write_index: Some(ts.pigment.0),
                        end_of_pass_write_index: Some(ts.pigment.1),
                    }),
                });
                if let (Some(multi_pipe), Some(multi_bg)) = (
                    self.pipelines.pigment_multi_pipeline.as_ref(),
                    first_plan.pigment_multi,
                ) {
                    pass.set_pipeline(multi_pipe);
                    pass.set_bind_group(0, multi_bg, &[dyn_offset]);
                    pass.dispatch_workgroups(multi_wg, multi_wg, pigment_active_count);
                } else {
                    pass.set_pipeline(&self.pipelines.pigment_pipeline);
                    for &bg in first_plan.pigment_single.iter().flatten() {
                        pass.set_bind_group(0, bg, &[dyn_offset]);
                        pass.dispatch_workgroups(full_wg, full_wg, pigment_active_count);
                    }
                }
                written_mask |= SIM_TS_BIT_PIGMENT;
            }
            1usize
        } else {
            0usize
        };

        if start_coalesced_step < steps_usize {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("watercolor_sim_coalesced_pass"),
                timestamp_writes: None,
            });
            for step in start_coalesced_step..steps_usize {
                let Some(p) = resolved_plans[step % unique_parities].as_ref() else {
                    return written_mask;
                };
                let dyn_offset = ((ring_base + step) * stride) as u32;

                // Pass A: advect -> div+rbgs1 -> rbgs2 -> project (4 passes, even swaps!)
                pass.set_pipeline(&self.pipelines.fluid_half_advect_pipeline);
                pass.set_bind_group(0, p.fh_a, &[dyn_offset]);
                pass.dispatch_workgroups(half_wg, half_wg, active_count);

                pass.set_pipeline(&self.pipelines.fluid_half_div_rbgs_3x_pipeline);
                pass.set_bind_group(0, p.fh_b, &[dyn_offset]);
                pass.dispatch_workgroups(jacobi_wg, jacobi_wg, active_count);

                pass.set_pipeline(&self.pipelines.fluid_half_rbgs_3x_pipeline);
                pass.set_bind_group(0, p.fh_a, &[dyn_offset]);
                pass.dispatch_workgroups(jacobi_wg, jacobi_wg, active_count);

                pass.set_pipeline(&self.pipelines.fluid_half_project_pipeline);
                pass.set_bind_group(0, p.fh_b, &[dyn_offset]);
                pass.dispatch_workgroups(half_wg, half_wg, active_count);

                // Pass B: full-res shallow-water, absorption & evaporation
                pass.set_pipeline(&self.pipelines.fluid_full_pipeline);
                pass.set_bind_group(0, p.ff, &[dyn_offset]);
                pass.dispatch_workgroups(full_wg, full_wg, active_count);

                // Pass C: conservative pigment transport (fused multi-bank or single-bank)
                if let (Some(multi_pipe), Some(multi_bg)) = (
                    self.pipelines.pigment_multi_pipeline.as_ref(),
                    p.pigment_multi,
                ) {
                    pass.set_pipeline(multi_pipe);
                    pass.set_bind_group(0, multi_bg, &[dyn_offset]);
                    pass.dispatch_workgroups(multi_wg, multi_wg, pigment_active_count);
                } else {
                    pass.set_pipeline(&self.pipelines.pigment_pipeline);
                    for &bg in p.pigment_single.iter().flatten() {
                        pass.set_bind_group(0, bg, &[dyn_offset]);
                        pass.dispatch_workgroups(full_wg, full_wg, pigment_active_count);
                    }
                }
            }
        }
        written_mask
    }

    /// Helper to query whether a canvas tile currently has `DryRt` allocated.
    pub fn tile_has_dry_rt(&self, coord: TileCoord) -> bool {
        self.tiles
            .tile_index(coord)
            .and_then(|idx| self.tiles.entries().get(idx as usize))
            .map(|e| {
                e.dry_rt_slot != UNALLOCATED_SLOT && (e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0
            })
            .unwrap_or(false)
    }

    /// Helper to query whether a canvas tile currently has `Graphite` allocated.
    pub fn tile_has_graphite(&self, coord: TileCoord) -> bool {
        self.tiles
            .tile_index(coord)
            .and_then(|idx| self.tiles.entries().get(idx as usize))
            .map(|e| e.graphite_slot != UNALLOCATED_SLOT)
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

#[cfg(test)]
mod tests {
    use super::*;
    use engine_core::{PigmentId, ProceduralColdPressSupport, SupportDescriptor};
    use engine_stroke::DAB_FLAG_STROKE_START;

    fn block_on_sync<F: std::future::Future>(future: F) -> F::Output {
        use std::pin::pin;
        use std::task::{Context, Poll, Wake, Waker};
        struct ThreadWaker(std::thread::Thread);
        impl Wake for ThreadWaker {
            fn wake(self: std::sync::Arc<Self>) {
                self.0.unpark();
            }
        }
        let waker = Waker::from(std::sync::Arc::new(ThreadWaker(std::thread::current())));
        let mut cx = Context::from_waker(&waker);
        let mut pinned = pin!(future);
        loop {
            match pinned.as_mut().poll(&mut cx) {
                Poll::Ready(val) => return val,
                Poll::Pending => std::thread::park(),
            }
        }
    }

    fn create_headless_device() -> (wgpu::Device, wgpu::Queue) {
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle());
        let adapter = block_on_sync(instance.request_adapter(&wgpu::RequestAdapterOptions {
            power_preference: wgpu::PowerPreference::HighPerformance,
            compatible_surface: None,
            force_fallback_adapter: false,
            apply_limit_buckets: false,
        }))
        .expect("headless GPU adapter");
        block_on_sync(adapter.request_device(&wgpu::DeviceDescriptor {
            label: Some("watercolor_unit_test_device"),
            required_features: wgpu::Features::empty(),
            required_limits: adapter.limits(),
            experimental_features: wgpu::ExperimentalFeatures::disabled(),
            memory_hints: wgpu::MemoryHints::Performance,
            trace: wgpu::Trace::Off,
            ..Default::default()
        }))
        .expect("headless GPU device")
    }

    fn make_wet_dab(pos: [f32; 2], radius: f32, pigment_slot: u32, start: bool) -> FootprintDab {
        FootprintDab {
            pos,
            vel: [0.0, 0.0],
            radius_major: radius,
            radius_minor: radius,
            angle_rad: 0.0,
            pressure: 0.85,
            water_amount: 0.85,
            pigment_load: 0.85,
            pigment_slot,
            tool_kind: ToolKind::WatercolorRound as u32,
            flags: if start { DAB_FLAG_STROKE_START } else { 0 },
            tilt_factor: 0.0,
            bristle_seed: 0.25,
            tool_param: 1.0,
        }
    }

    #[test]
    fn cfl_substep_computation_handles_standard_rates_extremes_and_non_finite() {
        let (n60, dt60) = compute_cfl_substeps(1.0 / 60.0);
        assert_eq!(n60, 1);
        assert!((dt60 - 1.0 / 60.0).abs() < 1e-6);

        let (n30, dt30) = compute_cfl_substeps(1.0 / 30.0);
        assert_eq!(n30, 2);
        assert!((dt30 - 1.0 / 60.0).abs() < 1e-5);

        let (n20, dt20) = compute_cfl_substeps(1.0 / 20.0);
        assert_eq!(n20, 3);
        assert!((dt20 - 1.0 / 60.0).abs() < 1e-5);

        let (n45, dt45) = compute_cfl_substeps(1.0 / 45.0);
        assert_eq!(n45, 2);
        assert!((n45 as f32 * dt45 - 1.0 / 45.0).abs() < 1e-5);
        assert!(dt45 <= MAX_SIM_SUBSTEP_DT * 1.005);

        let (n120, dt120) = compute_cfl_substeps(1.0 / 120.0);
        assert_eq!(n120, 1);
        assert!((dt120 - 1.0 / 120.0).abs() < 1e-6);

        let (n_nan, dt_nan) = compute_cfl_substeps(f32::NAN);
        assert_eq!(n_nan, 1);
        assert!(dt_nan.is_finite() && dt_nan > 0.0);

        let (n_huge, dt_huge) = compute_cfl_substeps(10.0);
        assert!(n_huge <= 16);
        assert!(dt_huge <= MAX_SIM_SUBSTEP_DT * 1.005);
    }

    #[test]
    fn dab_bbox_is_2x2_aligned_clamped_and_covers_brush_extents() {
        let dab_center = make_wet_dab([101.3, 203.7], 12.0, 0, true);
        let [x0, y0, x1, y1] = compute_dab_bbox_pixels(&dab_center, 512, 512);
        assert_eq!(x0 % 2, 0);
        assert_eq!(y0 % 2, 0);
        assert_eq!(x1 % 2, 1);
        assert_eq!(y1 % 2, 1);
        let r_expected = 12.0 * 1.38 + 4.0;
        assert!((x0 as f32) <= 101.3 - r_expected);
        assert!((x1 as f32) >= 101.3 + r_expected);
        assert!((y0 as f32) <= 203.7 - r_expected);
        assert!((y1 as f32) >= 203.7 + r_expected);

        // Canvas corner clamping never exceeds `[0..cw-1, 0..ch-1]`.
        let dab_corner = make_wet_dab([511.0, 511.0], 24.0, 0, false);
        let [cx0, cy0, cx1, cy1] = compute_dab_bbox_pixels(&dab_corner, 512, 512);
        assert!(cx0 <= cx1 && cx1 == 511);
        assert!(cy0 <= cy1 && cy1 == 511);
    }

    #[test]
    fn support_gpu_macro_noise_texture_rebakes_only_on_seed_change() {
        let (device, queue) = create_headless_device();
        let sup_a = ProceduralColdPressSupport::generate(
            256,
            SupportDescriptor::cold_press_cotton(2048.0 / 260.0, 0x1111),
        );
        let gpu = SupportGpuResources::upload(&device, &queue, &sup_a);
        let _view_ref: &wgpu::TextureView = gpu.macro_noise_view();
        assert!(
            gpu.vram_bytes
                >= (crate::MACRO_NOISE_TEXTURE_SIZE * crate::MACRO_NOISE_TEXTURE_SIZE * 4) as u64
        );
        // Same seed skips re-bake; different seed re-bakes cleanly in-place!
        gpu.update_scale_and_seed(&queue, 2048.0 / 260.0, 0x1111);
        gpu.update_scale_and_seed(&queue, 2048.0 / 260.0, 0x2222);
        assert_eq!(gpu.descriptor().seed, 0x2222);
    }

    #[test]
    fn multiple_apply_dabs_in_single_encoder_submit_do_not_overwrite_uniforms() {
        let (device, queue) = create_headless_device();
        let support = ProceduralColdPressSupport::generate(
            256,
            SupportDescriptor::cold_press_cotton(2048.0 / 260.0, 0x51A7_E90D),
        );
        let catalog = PigmentCatalog::v1_full();
        let mut medium = WatercolorMedium::new(
            &device,
            &queue,
            256,
            256,
            &support,
            &catalog,
            WatercolorSimParams::default(),
        );

        let dab_a = make_wet_dab([40.0, 40.0], 14.0, PigmentId::UltramarineBlue as u32, true);
        let dab_b = make_wet_dab([200.0, 200.0], 14.0, PigmentId::PyrrolRed as u32, true);

        // Record TWO separate `apply_dabs` calls into ONE single `CommandEncoder` before submitting!
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("multi_apply_dabs_single_submit"),
        });
        medium.apply_dabs(&device, &queue, &mut enc, &[dab_a]);
        medium.apply_dabs(&device, &queue, &mut enc, &[dab_b]);
        queue.submit(Some(enc.finish()));

        let px_a = medium.tiles().read_pixel_physical(&device, &queue, 40, 40);
        let px_b = medium
            .tiles()
            .read_pixel_physical(&device, &queue, 200, 200);
        assert!(
            px_a.free_water > 0.05 && px_a.wet_conc[PigmentId::UltramarineBlue as usize] > 0.02,
            "first apply_dabs call in shared encoder must not be overwritten (got {px_a:?})"
        );
        assert!(
            px_b.free_water > 0.05 && px_b.wet_conc[PigmentId::PyrrolRed as usize] > 0.02,
            "second apply_dabs call in shared encoder must land cleanly (got {px_b:?})"
        );
    }

    #[test]
    fn dry_instantly_releases_empty_halo_settled_bank_slots() {
        let (device, queue) = create_headless_device();
        let support = ProceduralColdPressSupport::generate(
            256,
            SupportDescriptor::cold_press_cotton(2048.0 / 260.0, 0x51A7_E90D),
        );
        let catalog = PigmentCatalog::v1_full();
        let mut medium = WatercolorMedium::new(
            &device,
            &queue,
            512,
            512,
            &support,
            &catalog,
            WatercolorSimParams::default(),
        );

        // Small dab strictly inside the center of tile (2, 2) -> allocates 3x3 = 9 halo tiles.
        let dab = make_wet_dab([160.0, 160.0], 8.0, PigmentId::UltramarineBlue as u32, true);
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("small_dab_for_settled_cleanup"),
        });
        medium.apply_dabs(&device, &queue, &mut enc, &[dab]);
        queue.submit(Some(enc.finish()));

        let settled_before = medium
            .tiles()
            .entries()
            .iter()
            .filter(|e| e.settled_slots[0] != UNALLOCATED_SLOT)
            .count();
        assert_eq!(
            settled_before, 9,
            "3x3 halo should initially allocate 9 settled bank 0 slots"
        );

        medium.dry_instantly(&device, &queue);
        assert_eq!(medium.active_tile_count(), 0);

        let settled_after = medium
            .tiles()
            .entries()
            .iter()
            .filter(|e| e.settled_slots[0] != UNALLOCATED_SLOT)
            .count();
        assert!(
            settled_after < settled_before && settled_after >= 1,
            "dry_instantly must release empty halo settled slots while preserving painted tile (before={settled_before}, after={settled_after})"
        );
    }

    #[test]
    fn polymorphic_medium_module_and_layer_medium_dispatch_end_to_end() {
        let (device, queue) = create_headless_device();
        let support = ProceduralColdPressSupport::generate(
            256,
            SupportDescriptor::cold_press_cotton(2048.0 / 260.0, 0x51A7_E90D),
        );
        let catalog = PigmentCatalog::v1_full();

        let src_wc = WatercolorMedium::new(
            &device,
            &queue,
            256,
            256,
            &support,
            &catalog,
            WatercolorSimParams::default(),
        );
        let dst_wc = WatercolorMedium::new_shared(
            &device,
            &queue,
            256,
            256,
            src_wc.support_gpu_arc(),
            src_wc.pigment_uniform_arc(),
            src_wc.pipelines_arc(),
            WatercolorSimParams::default(),
        );

        let mut layer_src = crate::LayerMedium::watercolor(src_wc);
        let mut layer_dst = crate::LayerMedium::custom(Box::new(dst_wc));

        // Drive exclusively through `&mut dyn MediumModule` trait object dispatch!
        let m_src: &mut dyn MediumModule = layer_src.as_module_mut();
        assert_eq!(m_src.kind(), MediumKind::Watercolor);
        assert_eq!(m_src.id(), "watercolor");
        assert!(!m_src.has_active_wet_tiles());
        let dry_opt = m_src.optical_descriptor();

        let dab = make_wet_dab(
            [128.0, 128.0],
            14.0,
            PigmentId::UltramarineBlue as u32,
            true,
        );
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("polymorphic_dab_and_sim"),
        });
        m_src.apply_dabs(&device, &queue, &mut enc, &[dab]);
        m_src.step_simulation_batch(&device, &queue, &mut enc, 2, 1.0 / 60.0);
        queue.submit(Some(enc.finish()));

        assert!(m_src.has_active_wet_tiles());
        assert!(m_src.estimated_vram_bytes() > 0);
        let wet_opt = m_src.optical_descriptor();
        assert!(
            wet_opt.gloss_k2 > dry_opt.gloss_k2 && wet_opt.specular_mask > dry_opt.specular_mask,
            "wet OpticalDescriptor must report higher Saunderson k2 and specular mask"
        );

        // Clone GPU layer state polymorphically into `LayerMedium::Custom(Box<dyn MediumModule>)`.
        let mut clone_enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("polymorphic_clone"),
        });
        layer_src.clone_layer_state(&device, &queue, &mut clone_enc, layer_dst.as_module_mut());
        queue.submit(Some(clone_enc.finish()));

        assert!(layer_dst.has_active_wet_tiles());
        assert_eq!(
            layer_dst.tile_pool().non_empty_tile_indices(),
            layer_src.tile_pool().non_empty_tile_indices()
        );

        // Switch optical kind on the cloned custom module and verify drying + clearing via trait.
        layer_dst.set_kind(MediumKind::Gouache);
        assert_eq!(layer_dst.kind(), MediumKind::Gouache);
        assert_eq!(layer_dst.id(), "gouache");
        let gouache_opt = layer_dst.optical_descriptor();
        assert!(gouache_opt.r.bands[0] > wet_opt.r.bands[0] * 3.0);

        layer_dst.dry_instantly(&device, &queue);
        assert!(!layer_dst.has_active_wet_tiles());
        assert_eq!(layer_dst.wet_state(), LayerWetState::Dry);

        layer_dst.clear_all(&device, &queue);
        assert!(layer_dst.tile_pool().non_empty_tile_indices().is_empty());
    }

    #[test]
    fn clean_water_prewet_and_dry_skips_pigment_and_dry_rt_allocation() {
        let (device, queue) = create_headless_device();
        let support = ProceduralColdPressSupport::generate(
            256,
            SupportDescriptor::cold_press_cotton(2048.0 / 260.0, 0x51A7_E90D),
        );
        let catalog = PigmentCatalog::v1_full();
        let mut medium = WatercolorMedium::new(
            &device,
            &queue,
            256,
            256,
            &support,
            &catalog,
            WatercolorSimParams::default(),
        );

        // 1. Pre-wetting the entire sheet with clean water must allocate 0 pigment banks.
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("test_clean_prewet"),
        });
        medium.wet_entire_support(&device, &queue, &mut enc, 0.45);
        queue.submit(Some(enc.finish()));
        assert_eq!(medium.tile_stats().active_wet_tiles, 16);
        assert_eq!(
            medium.tiles().active_wet_banks_mask(),
            0,
            "clean-water wet_entire_support must not allocate pigment banks"
        );

        // 2. Instant-drying a clean-water-only canvas must allocate 0 DryRt tiles and retire to 0 wet tiles.
        medium.dry_instantly(&device, &queue);
        let stats_after_clean_dry = medium.tile_stats();
        assert_eq!(stats_after_clean_dry.active_wet_tiles, 0);
        assert_eq!(
            stats_after_clean_dry.dry_rt_tiles, 0,
            "water-only tiles with zero pigment must retire without allocating permanent DryRt slots"
        );

        // 3. Pre-wet + pigmented dab across tile boundary (x=64) must lazily allocate banks
        //    on the dabbed tiles and propagate them across neighbors during wet simulation.
        let mut enc2 = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("test_prewet_then_pigment"),
        });
        medium.wet_entire_support(&device, &queue, &mut enc2, 0.50);
        let dab = make_wet_dab([64.0, 64.0], 20.0, PigmentId::UltramarineBlue as u32, true);
        medium.apply_dabs(&device, &queue, &mut enc2, &[dab]);
        medium.step_simulation_batch(&device, &queue, &mut enc2, 8, 1.0 / 60.0);
        queue.submit(Some(enc2.finish()));
        assert_ne!(medium.tiles().active_wet_banks_mask(), 0);
        medium.dry_instantly(&device, &queue);
        let stats_after_pigment_dry = medium.tile_stats();
        assert_eq!(stats_after_pigment_dry.active_wet_tiles, 0);
        assert!(
            stats_after_pigment_dry.dry_rt_tiles > 0 && stats_after_pigment_dry.dry_rt_tiles < 16,
            "only pigmented tiles should allocate DryRt (got {} of 16)",
            stats_after_pigment_dry.dry_rt_tiles
        );
    }

    #[test]
    fn encode_ring_upload_wrap_within_single_encoder_preserves_earlier_writes() {
        let (device, queue) = create_headless_device();
        let support = ProceduralColdPressSupport::generate(
            256,
            SupportDescriptor::cold_press_cotton(2048.0 / 260.0, 0x51A7_E90D),
        );
        let catalog = PigmentCatalog::v1_full();
        let mut medium = WatercolorMedium::new(
            &device,
            &queue,
            256,
            256,
            &support,
            &catalog,
            WatercolorSimParams::default(),
        );

        let dst_a = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("ring_test_dst_a"),
            size: 128,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::COPY_SRC,
            mapped_at_creation: false,
        });
        let dst_b = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("ring_test_dst_b"),
            size: UPLOAD_RING_INITIAL_BYTES,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::COPY_SRC,
            mapped_at_creation: false,
        });
        let rb_a = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("ring_test_rb_a"),
            size: 128,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });
        let rb_b = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("ring_test_rb_b"),
            size: 128,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });

        let payload_a = vec![0xAAu8; 128];
        let payload_b = vec![0x55u8; UPLOAD_RING_INITIAL_BYTES as usize];

        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("ring_wrap_single_encoder"),
        });
        // Upload 1 writes 128 B at offset 0 of the initial ring buffer.
        medium.encode_ring_upload(&device, &queue, &mut enc, &dst_a, 0, &payload_a);
        // Upload 2 has size == UPLOAD_RING_INITIAL_BYTES, forcing rotation inside the SAME encoder.
        medium.encode_ring_upload(&device, &queue, &mut enc, &dst_b, 0, &payload_b);
        enc.copy_buffer_to_buffer(&dst_a, 0, &rb_a, 0, 128);
        enc.copy_buffer_to_buffer(&dst_b, 0, &rb_b, 0, 128);
        queue.submit(Some(enc.finish()));

        let read_128 = |buf: &wgpu::Buffer| -> Vec<u8> {
            let slice = buf.slice(..);
            let done = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
            let flag = done.clone();
            slice.map_async(wgpu::MapMode::Read, move |res| {
                res.expect("map ring test readback");
                flag.store(true, std::sync::atomic::Ordering::Release);
            });
            while !done.load(std::sync::atomic::Ordering::Acquire) {
                let _ = device.poll(wgpu::PollType::Wait {
                    submission_index: None,
                    timeout: None,
                });
            }
            let out = slice
                .get_mapped_range()
                .expect("mapped ring readback range")
                .to_vec();
            buf.unmap();
            out
        };

        assert_eq!(
            read_128(&rb_a),
            payload_a,
            "rotating the upload ring inside one CommandEncoder must not clobber earlier uploads"
        );
        assert_eq!(read_128(&rb_b), &payload_b[..128]);
    }

    #[test]
    fn water_brush_and_sponge_away_from_four_bank_wash_allocate_zero_pigment_banks() {
        let (device, queue) = create_headless_device();
        let support = ProceduralColdPressSupport::generate(
            256,
            SupportDescriptor::cold_press_cotton(2048.0 / 260.0, 0x51A7_E90D),
        );
        let catalog = PigmentCatalog::v1_full();
        let mut medium = WatercolorMedium::new(
            &device,
            &queue,
            512,
            512,
            &support,
            &catalog,
            WatercolorSimParams::default(),
        );

        // 1. Paint all 4 pigment banks in the top-left corner (tile 0,0).
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("test_local_halo_4banks"),
        });
        let four_bank_dabs = [
            make_wet_dab([32.0, 32.0], 14.0, 0, true),  // bank 0
            make_wet_dab([32.0, 32.0], 14.0, 4, true),  // bank 1
            make_wet_dab([32.0, 32.0], 14.0, 8, true),  // bank 2
            make_wet_dab([32.0, 32.0], 14.0, 12, true), // bank 3
        ];
        medium.apply_dabs(&device, &queue, &mut enc, &four_bank_dabs);
        queue.submit(Some(enc.finish()));
        assert_eq!(medium.tiles().active_wet_banks_mask(), 0b1111);

        // 2. Dab WaterBrush and AbsorbentSponge in the bare bottom-right corner (tile 7,7 -> idx 63).
        let mut enc2 = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("test_local_halo_water_sponge"),
        });
        let mut water_dab = make_wet_dab([480.0, 480.0], 12.0, 0, true);
        water_dab.tool_kind = ToolKind::WaterBrush as u32;
        let mut sponge_dab = make_wet_dab([480.0, 350.0], 12.0, 0, true);
        sponge_dab.tool_kind = ToolKind::AbsorbentSponge as u32;
        sponge_dab.flags |= DAB_FLAG_LIFTING;
        medium.apply_dabs(&device, &queue, &mut enc2, &[water_dab, sponge_dab]);
        queue.submit(Some(enc2.finish()));

        let gw = medium.tiles().grid_dims().0;
        let water_tile = 7 * gw + 7;
        let sponge_tile = 5 * gw + 7;
        assert_eq!(
            medium.tiles().tile_wet_banks_mask(water_tile),
            0,
            "WaterBrush on bare paper must not allocate distant global pigment banks"
        );
        assert_eq!(
            medium.tiles().tile_settled_banks_mask(water_tile),
            0,
            "WaterBrush on bare paper must not allocate distant settled pigment banks"
        );
        assert_eq!(
            medium.tiles().tile_wet_banks_mask(sponge_tile),
            0,
            "AbsorbentSponge on bare paper must not allocate any pigment banks"
        );
        assert_eq!(
            medium.tiles().tile_settled_banks_mask(sponge_tile),
            0,
            "AbsorbentSponge on bare paper must not allocate any settled banks"
        );
    }
}
