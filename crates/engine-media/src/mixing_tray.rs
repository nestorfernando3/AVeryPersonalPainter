//! Dedicated `672x672` Retina GPU Sculpted Glazed-Porcelain Mixing Table running the exact same
//! 16-slot 8-band Kubelka-Munk spectral model with zero paper absorption, zero drying,
//! strict per-well ceramic divider containment, crisp surface-tension watercolor puddles,
//! all 4 interactive tool modes (MixBrush / WaterDropper / CleanWipe / SampleOnly),
//! zero-lag single-submit GPU execution, bidirectional recipe pickup, Display P3 RGBA8
//! porcelain rendering, and LZ4 snapshot/restore (native `672x672` + legacy `512x512` upsampling).

use std::cell::Cell;
use std::sync::atomic::Ordering;
use std::sync::Arc;

use bytemuck::{Pod, Zeroable};
use engine_core::{
    spectral_to_linear_p3_matrix, MixingTrayToolMode, PigmentRecipe, MAX_PIGMENT_SLOTS,
};

use crate::tile_pool::{pack_f16x2, unpack_f16x2};
use crate::watercolor::{COMMON_WGSL, PIGMENT_TABLE_GEN};

const MIXING_TRAY_WGSL: &str = include_str!("shaders/mixing_tray.wgsl");

/// Canonical Retina-native resolution of the studio sculpted porcelain mixing table (`672x672`,
/// exact 2x backing match for the 336x336 pt square porcelain canvas, divisible by 8).
pub const MIXING_TRAY_SIZE: u32 = 672;
/// Logical coordinate span `[0.0, 512.0]` accepted by FFI & API methods (scaled cleanly to `MIXING_TRAY_SIZE`).
pub const MIXING_TRAY_LOGICAL_SIZE: f32 = 512.0;
/// Number of distinct sculpted porcelain wells (4 upper cups + 1 wide lower wash terrace).
pub const MIXING_TRAY_WELL_COUNT: usize = 5;
/// Exact logical `[0.0, 512.0]` centers of all 5 porcelain bays matching `mixing_tray.wgsl` (`well_sdf`).
pub const MIXING_TRAY_WELL_CENTERS: [[f32; 2]; MIXING_TRAY_WELL_COUNT] = [
    [
        0.1425 * MIXING_TRAY_LOGICAL_SIZE,
        0.25 * MIXING_TRAY_LOGICAL_SIZE,
    ],
    [
        0.3725 * MIXING_TRAY_LOGICAL_SIZE,
        0.25 * MIXING_TRAY_LOGICAL_SIZE,
    ],
    [
        0.6275 * MIXING_TRAY_LOGICAL_SIZE,
        0.25 * MIXING_TRAY_LOGICAL_SIZE,
    ],
    [
        0.8575 * MIXING_TRAY_LOGICAL_SIZE,
        0.25 * MIXING_TRAY_LOGICAL_SIZE,
    ],
    [
        0.50 * MIXING_TRAY_LOGICAL_SIZE,
        0.73 * MIXING_TRAY_LOGICAL_SIZE,
    ],
];
/// Sentinel well id for raised porcelain dividers / outer rim matching `WELL_NONE` in WGSL.
pub const MIXING_TRAY_WELL_NONE: u32 = 255;

/// Analytic geometry descriptor `(center_uv, half_ext_uv, corner_r_uv)` mirroring `well_sdf` in `mixing_tray.wgsl`.
const WELL_SPECS_UV: [([f32; 2], [f32; 2], f32); MIXING_TRAY_WELL_COUNT] = [
    ([0.1425, 0.25], [0.1025, 0.20], 0.042),
    ([0.3725, 0.25], [0.1025, 0.20], 0.042),
    ([0.6275, 0.25], [0.1025, 0.20], 0.042),
    ([0.8575, 0.25], [0.1025, 0.20], 0.042),
    ([0.50, 0.73], [0.46, 0.22], 0.048),
];

#[inline]
fn sd_rounded_box_cpu(px: f32, py: f32, bx: f32, by: f32, r: f32) -> f32 {
    let qx = px.abs() - bx + r;
    let qy = py.abs() - by + r;
    let ox = qx.max(0.0);
    let oy = qy.max(0.0);
    ox.hypot(oy) + qx.max(qy).min(0.0) - r
}

/// Exact CPU mirror of `well_sdf(uv, id)` in `mixing_tray.wgsl`.
pub fn mixing_tray_well_sdf(u: f32, v: f32, id: u32) -> f32 {
    let Some(&(center, half_ext, corner_r)) = WELL_SPECS_UV.get(id as usize) else {
        return 1.0;
    };
    sd_rounded_box_cpu(
        u - center[0],
        v - center[1],
        half_ext[0],
        half_ext[1],
        corner_r,
    )
}

/// Exact CPU mirror of `well_id_at(uv)` in `mixing_tray.wgsl` (`0..=4`, or `255` on dividers).
pub fn mixing_tray_well_id_at_uv(u: f32, v: f32) -> u32 {
    for id in 0..MIXING_TRAY_WELL_COUNT as u32 {
        if mixing_tray_well_sdf(u, v, id) <= -0.006 {
            return id;
        }
    }
    MIXING_TRAY_WELL_NONE
}

/// Snap any logical `[0..512]` tray point (e.g. a pan dropped on a divider wall) cleanly to the
/// closest point strictly inside the nearest porcelain well (`sdf <= -margin_uv`), returning
/// `([snapped_x, snapped_y], well_id)`.
pub fn snap_logical_point_into_nearest_well(x: f32, y: f32) -> ([f32; 2], u32) {
    let cx = if x.is_finite() {
        x.clamp(0.0, MIXING_TRAY_LOGICAL_SIZE)
    } else {
        MIXING_TRAY_WELL_CENTERS[4][0]
    };
    let cy = if y.is_finite() {
        y.clamp(0.0, MIXING_TRAY_LOGICAL_SIZE)
    } else {
        MIXING_TRAY_WELL_CENTERS[4][1]
    };
    let u = cx / MIXING_TRAY_LOGICAL_SIZE;
    let v = cy / MIXING_TRAY_LOGICAL_SIZE;

    // Pick the well with smallest signed distance (strictly negative when already inside).
    let mut best_id = 0u32;
    let mut best_d = f32::INFINITY;
    for id in 0..MIXING_TRAY_WELL_COUNT as u32 {
        let d = mixing_tray_well_sdf(u, v, id);
        if d < best_d {
            best_d = d;
            best_id = id;
        }
    }

    // Require at least ~0.045 UV (~23 logical px) interior clearance from well wall so a deposited dollop
    // lands comfortably inside the porcelain cup without clipping against dividers.
    let min_clearance_uv = 0.045f32;
    let (center, half_ext, corner_r) = WELL_SPECS_UV[best_id as usize];
    let inner_hx = (half_ext[0] - min_clearance_uv).max(0.01);
    let inner_hy = (half_ext[1] - min_clearance_uv).max(0.01);
    let mut su = u.clamp(center[0] - inner_hx, center[0] + inner_hx);
    let mut sv = v.clamp(center[1] - inner_hy, center[1] + inner_hy);
    // Also tuck rounded corners slightly inward if needed so `well_sdf <= -min_clearance_uv`.
    if mixing_tray_well_sdf(su, sv, best_id) > -(min_clearance_uv * 0.65) {
        let dx = su - center[0];
        let dy = sv - center[1];
        let shrink = ((half_ext[0] - corner_r * 0.5) / half_ext[0]).clamp(0.65, 0.92);
        su = center[0] + dx * shrink;
        sv = center[1] + dy * shrink;
    }

    (
        [su * MIXING_TRAY_LOGICAL_SIZE, sv * MIXING_TRAY_LOGICAL_SIZE],
        best_id,
    )
}
/// Legacy ceramic mixing tray resolution (`512x512`, supported for `.avpp` backward compatibility).
pub const LEGACY_TRAY_SIZE: u32 = 512;
const TRAY_STRIDE_U32: usize = 10;
const TRAY_PIXEL_BYTES: u64 = (TRAY_STRIDE_U32 * 4) as u64;
/// Exact uncompressed byte size of the native `MIXING_TRAY_SIZE x MIXING_TRAY_SIZE` (`672x672`) tray buffer.
pub const TRAY_BUFFER_BYTES: u64 =
    (MIXING_TRAY_SIZE as u64) * (MIXING_TRAY_SIZE as u64) * TRAY_PIXEL_BYTES;
/// Exact uncompressed byte size of a legacy `LEGACY_TRAY_SIZE x LEGACY_TRAY_SIZE` (`512x512`) tray buffer.
pub const LEGACY_TRAY_BUFFER_BYTES: u64 =
    (LEGACY_TRAY_SIZE as u64) * (LEGACY_TRAY_SIZE as u64) * TRAY_PIXEL_BYTES;
const TRAY_RGBA8_BYTES: u64 = (MIXING_TRAY_SIZE as u64) * (MIXING_TRAY_SIZE as u64) * 4;
const SAMPLE_TAP_COUNT: usize = 5;

#[repr(C)]
#[derive(Copy, Clone, Debug, Pod, Zeroable)]
struct TrayStrokeUniformGpu {
    pos: [f32; 2],
    prev_pos: [f32; 2],
    radius: f32,
    pressure: f32,
    water: f32,
    load: f32,

    mode: u32,
    _pad0: u32,
    _pad1: u32,
    _pad2: u32,

    recipe: [f32; MAX_PIGMENT_SLOTS],

    p3_r_lo: [f32; 4],
    p3_r_hi: [f32; 4],
    p3_g_lo: [f32; 4],
    p3_g_hi: [f32; 4],
    p3_b_lo: [f32; 4],
    p3_b_hi: [f32; 4],

    /// Inclusive pixel bounding box `[min_x, min_y, max_x, max_y]` for dirty-region dispatch.
    bbox: [u32; 4],
}

const _: () = assert!(core::mem::size_of::<TrayStrokeUniformGpu>() == 224);

const FULL_TRAY_BBOX: [u32; 4] = [0, 0, MIXING_TRAY_SIZE - 1, MIXING_TRAY_SIZE - 1];

/// Live `672x672` (`MIXING_TRAY_SIZE`) non-absorbent GPU sculpted porcelain mixing table.
pub struct CeramicMixingTray {
    _pigment_uniform_buffer: Arc<wgpu::Buffer>,
    uniform_buffer: wgpu::Buffer,
    tray_buffers: [wgpu::Buffer; 2],
    read_idx: usize,
    rgba8_buffer: wgpu::Buffer,
    _porcelain_static_buffer: wgpu::Buffer,
    porcelain_baked: Cell<bool>,
    dirty_render_bbox: Cell<Option<[u32; 4]>>,
    last_pigment_gen: Cell<u64>,
    sample_staging: wgpu::Buffer,
    rgba8_staging: wgpu::Buffer,
    bind_groups: [wgpu::BindGroup; 2],
    precompute_bg0: wgpu::BindGroup,
    precompute_bg1: wgpu::BindGroup,
    precompute_pipeline: wgpu::ComputePipeline,
    stroke_pipeline: wgpu::ComputePipeline,
    relax_pipeline: wgpu::ComputePipeline,
    sync_bbox_pipeline: wgpu::ComputePipeline,
    render_pipeline: wgpu::ComputePipeline,
    p3_matrix: [[f32; 8]; 3],
}

impl CeramicMixingTray {
    pub fn new(device: &wgpu::Device, pigment_uniform_buffer: Arc<wgpu::Buffer>) -> Self {
        let uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("mixing_tray_uniform"),
            size: std::mem::size_of::<TrayStrokeUniformGpu>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let make_tray_buf = |label| {
            device.create_buffer(&wgpu::BufferDescriptor {
                label: Some(label),
                size: TRAY_BUFFER_BYTES,
                usage: wgpu::BufferUsages::STORAGE
                    | wgpu::BufferUsages::COPY_SRC
                    | wgpu::BufferUsages::COPY_DST,
                mapped_at_creation: false,
            })
        };
        let tray_buffers = [
            make_tray_buf("mixing_tray_buf_a"),
            make_tray_buf("mixing_tray_buf_b"),
        ];

        let rgba8_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("mixing_tray_rgba8_out"),
            size: TRAY_RGBA8_BYTES,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_SRC,
            mapped_at_creation: false,
        });

        let porcelain_static_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("mixing_tray_porcelain_static"),
            size: (MIXING_TRAY_SIZE as u64) * (MIXING_TRAY_SIZE as u64) * 16,
            usage: wgpu::BufferUsages::STORAGE,
            mapped_at_creation: false,
        });

        let sample_staging = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("mixing_tray_sample_staging"),
            size: TRAY_PIXEL_BYTES * SAMPLE_TAP_COUNT as u64,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });

        let rgba8_staging = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("mixing_tray_rgba8_staging"),
            size: TRAY_RGBA8_BYTES,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });

        let source = format!("{COMMON_WGSL}\n{MIXING_TRAY_WGSL}");
        let module = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("mixing_tray_shader"),
            source: wgpu::ShaderSource::Wgsl(source.into()),
        });

        let bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("mixing_tray_bgl"),
            entries: &[
                wgpu::BindGroupLayoutEntry {
                    binding: 0,
                    visibility: wgpu::ShaderStages::COMPUTE,
                    ty: wgpu::BindingType::Buffer {
                        ty: wgpu::BufferBindingType::Uniform,
                        has_dynamic_offset: false,
                        min_binding_size: None,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 1,
                    visibility: wgpu::ShaderStages::COMPUTE,
                    ty: wgpu::BindingType::Buffer {
                        ty: wgpu::BufferBindingType::Uniform,
                        has_dynamic_offset: false,
                        min_binding_size: None,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 2,
                    visibility: wgpu::ShaderStages::COMPUTE,
                    ty: wgpu::BindingType::Buffer {
                        ty: wgpu::BufferBindingType::Storage { read_only: true },
                        has_dynamic_offset: false,
                        min_binding_size: None,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 3,
                    visibility: wgpu::ShaderStages::COMPUTE,
                    ty: wgpu::BindingType::Buffer {
                        ty: wgpu::BufferBindingType::Storage { read_only: false },
                        has_dynamic_offset: false,
                        min_binding_size: None,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 4,
                    visibility: wgpu::ShaderStages::COMPUTE,
                    ty: wgpu::BindingType::Buffer {
                        ty: wgpu::BufferBindingType::Storage { read_only: false },
                        has_dynamic_offset: false,
                        min_binding_size: None,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 5,
                    visibility: wgpu::ShaderStages::COMPUTE,
                    ty: wgpu::BindingType::Buffer {
                        ty: wgpu::BufferBindingType::Storage { read_only: true },
                        has_dynamic_offset: false,
                        min_binding_size: None,
                    },
                    count: None,
                },
            ],
        });

        let precompute_bgl0 = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("mixing_tray_precompute_bgl0"),
            entries: &[wgpu::BindGroupLayoutEntry {
                binding: 0,
                visibility: wgpu::ShaderStages::COMPUTE,
                ty: wgpu::BindingType::Buffer {
                    ty: wgpu::BufferBindingType::Uniform,
                    has_dynamic_offset: false,
                    min_binding_size: None,
                },
                count: None,
            }],
        });

        let precompute_bgl1 = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("mixing_tray_precompute_bgl1"),
            entries: &[wgpu::BindGroupLayoutEntry {
                binding: 0,
                visibility: wgpu::ShaderStages::COMPUTE,
                ty: wgpu::BindingType::Buffer {
                    ty: wgpu::BufferBindingType::Storage { read_only: false },
                    has_dynamic_offset: false,
                    min_binding_size: None,
                },
                count: None,
            }],
        });

        let pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("mixing_tray_pl"),
            bind_group_layouts: &[Some(&bgl)],
            immediate_size: 0,
        });

        let precompute_pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("mixing_tray_precompute_pl"),
            bind_group_layouts: &[Some(&precompute_bgl0), Some(&precompute_bgl1)],
            immediate_size: 0,
        });

        let precompute_pipeline =
            device.create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
                label: Some("tray_precompute_porcelain"),
                layout: Some(&precompute_pl),
                module: &module,
                entry_point: Some("tray_precompute_porcelain"),
                compilation_options: wgpu::PipelineCompilationOptions::default(),
                cache: None,
            });

        let stroke_pipeline = device.create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
            label: Some("tray_stroke_pass"),
            layout: Some(&pl),
            module: &module,
            entry_point: Some("tray_stroke_pass"),
            compilation_options: wgpu::PipelineCompilationOptions::default(),
            cache: None,
        });

        let relax_pipeline = device.create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
            label: Some("tray_relax_pass"),
            layout: Some(&pl),
            module: &module,
            entry_point: Some("tray_relax_pass"),
            compilation_options: wgpu::PipelineCompilationOptions::default(),
            cache: None,
        });

        let sync_bbox_pipeline = device.create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
            label: Some("tray_sync_bbox"),
            layout: Some(&pl),
            module: &module,
            entry_point: Some("tray_sync_bbox"),
            compilation_options: wgpu::PipelineCompilationOptions::default(),
            cache: None,
        });

        let render_pipeline = device.create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
            label: Some("tray_render_rgba8"),
            layout: Some(&pl),
            module: &module,
            entry_point: Some("tray_render_rgba8"),
            compilation_options: wgpu::PipelineCompilationOptions::default(),
            cache: None,
        });

        let make_bg = |read_i: usize| {
            device.create_bind_group(&wgpu::BindGroupDescriptor {
                label: Some(if read_i == 0 {
                    "mixing_tray_bg_0_to_1"
                } else {
                    "mixing_tray_bg_1_to_0"
                }),
                layout: &bgl,
                entries: &[
                    wgpu::BindGroupEntry {
                        binding: 0,
                        resource: uniform_buffer.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 1,
                        resource: pigment_uniform_buffer.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 2,
                        resource: tray_buffers[read_i].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 3,
                        resource: tray_buffers[1 - read_i].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 4,
                        resource: rgba8_buffer.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 5,
                        resource: porcelain_static_buffer.as_entire_binding(),
                    },
                ],
            })
        };
        let bind_groups = [make_bg(0), make_bg(1)];
        let precompute_bg0 = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("mixing_tray_precompute_bg0"),
            layout: &precompute_bgl0,
            entries: &[wgpu::BindGroupEntry {
                binding: 0,
                resource: uniform_buffer.as_entire_binding(),
            }],
        });
        let precompute_bg1 = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("mixing_tray_precompute_bg1"),
            layout: &precompute_bgl1,
            entries: &[wgpu::BindGroupEntry {
                binding: 0,
                resource: porcelain_static_buffer.as_entire_binding(),
            }],
        });

        Self {
            _pigment_uniform_buffer: pigment_uniform_buffer,
            uniform_buffer,
            tray_buffers,
            read_idx: 0,
            rgba8_buffer,
            _porcelain_static_buffer: porcelain_static_buffer,
            porcelain_baked: Cell::new(false),
            dirty_render_bbox: Cell::new(Some(FULL_TRAY_BBOX)),
            last_pigment_gen: Cell::new(PIGMENT_TABLE_GEN.load(Ordering::Relaxed)),
            sample_staging,
            rgba8_staging,
            bind_groups,
            precompute_bg0,
            precompute_bg1,
            precompute_pipeline,
            stroke_pipeline,
            relax_pipeline,
            sync_bbox_pipeline,
            render_pipeline,
            p3_matrix: spectral_to_linear_p3_matrix(),
        }
    }

    fn mark_render_bbox_dirty(&self, bbox: [u32; 4]) {
        let max_px = MIXING_TRAY_SIZE - 1;
        // Expand by 3 px to cover the 3-px liquid meniscus normal stencil in `tray_render_rgba8`.
        let exp = [
            bbox[0].saturating_sub(3),
            bbox[1].saturating_sub(3),
            (bbox[2] + 3).min(max_px),
            (bbox[3] + 3).min(max_px),
        ];
        let next = match self.dirty_render_bbox.get() {
            Some(cur) => [
                cur[0].min(exp[0]),
                cur[1].min(exp[1]),
                cur[2].max(exp[2]),
                cur[3].max(exp[3]),
            ],
            None => exp,
        };
        self.dirty_render_bbox.set(Some(next));
    }

    fn ensure_porcelain_baked(&self, enc: &mut wgpu::CommandEncoder) {
        if self.porcelain_baked.get() {
            return;
        }
        let mut pass = enc.begin_compute_pass(&wgpu::ComputePassDescriptor {
            label: Some("tray_precompute_porcelain"),
            timestamp_writes: None,
        });
        pass.set_pipeline(&self.precompute_pipeline);
        pass.set_bind_group(0, &self.precompute_bg0, &[]);
        pass.set_bind_group(1, &self.precompute_bg1, &[]);
        pass.dispatch_workgroups(MIXING_TRAY_SIZE / 8, MIXING_TRAY_SIZE / 8, 1);
        self.porcelain_baked.set(true);
    }

    pub fn vram_bytes(&self) -> u64 {
        TRAY_BUFFER_BYTES * 2
            + TRAY_RGBA8_BYTES * 2
            + (MIXING_TRAY_SIZE as u64) * (MIXING_TRAY_SIZE as u64) * 16
    }

    #[allow(clippy::too_many_arguments)]
    fn build_uniform(
        &self,
        pos: [f32; 2],
        prev_pos: [f32; 2],
        radius: f32,
        pressure: f32,
        mode: MixingTrayToolMode,
        recipe: &PigmentRecipe,
        bbox: [u32; 4],
    ) -> TrayStrokeUniformGpu {
        let mut slots = [0.0f32; MAX_PIGMENT_SLOTS];
        let sum: f32 = recipe
            .slots
            .iter()
            .copied()
            .filter(|w| w.is_finite() && *w > 0.0)
            .sum();
        if sum > 1e-5 {
            for (dst, &w) in slots.iter_mut().zip(recipe.slots.iter()) {
                if w.is_finite() && w > 0.0 {
                    *dst = w / sum;
                }
            }
        }
        let m = self.p3_matrix;
        TrayStrokeUniformGpu {
            pos,
            prev_pos,
            radius,
            pressure: pressure.clamp(0.05, 1.0),
            water: recipe.water.clamp(0.05, 1.0),
            load: recipe.load.clamp(0.0, 1.0),
            mode: mode as u32,
            _pad0: 0,
            _pad1: 0,
            _pad2: 0,
            recipe: slots,
            p3_r_lo: [m[0][0], m[0][1], m[0][2], m[0][3]],
            p3_r_hi: [m[0][4], m[0][5], m[0][6], m[0][7]],
            p3_g_lo: [m[1][0], m[1][1], m[1][2], m[1][3]],
            p3_g_hi: [m[1][4], m[1][5], m[1][6], m[1][7]],
            p3_b_lo: [m[2][0], m[2][1], m[2][2], m[2][3]],
            p3_b_hi: [m[2][4], m[2][5], m[2][6], m[2][7]],
            bbox,
        }
    }

    /// Exact shader brush radius as a normalized fraction of tray width (`radius_px / MIXING_TRAY_SIZE`),
    /// shared as single source of truth between WGSL and the macOS hover cursor ring.
    pub fn brush_radius_normalized(pressure: f32, mode: MixingTrayToolMode) -> f32 {
        let press = if pressure.is_finite() {
            pressure.clamp(0.10, 1.0)
        } else {
            0.68
        };
        let logical_radius = match mode {
            MixingTrayToolMode::WaterDropper => 20.0 + 14.0 * press,
            MixingTrayToolMode::CleanWipe => 24.0 + 18.0 * press,
            MixingTrayToolMode::SampleOnly => 10.0,
            MixingTrayToolMode::MixBrush => 22.0 + 16.0 * press,
        };
        logical_radius / MIXING_TRAY_LOGICAL_SIZE
    }

    /// Directly deposit a fresh luminous dollop of a single pigment pan (`slot 0..15`) onto the porcelain tray
    /// at logical coordinate `(x, y)` in `[0.0, 512.0]`. Any point landing on a porcelain divider wall or outer
    /// rim is snapped cleanly inside the nearest basin before depositing so pigment never vanishes silently.
    #[allow(clippy::too_many_arguments)]
    pub fn deposit_pigment_dollop(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        slot: u32,
        x: f32,
        y: f32,
        water: f32,
        load: f32,
    ) -> PigmentRecipe {
        let idx = (slot as usize).min(MAX_PIGMENT_SLOTS - 1);
        let ([sx, sy], _well) = snap_logical_point_into_nearest_well(x, y);
        let recipe =
            PigmentRecipe::single_slot(idx, water.clamp(0.25, 0.95), load.clamp(0.35, 1.0));
        self.stroke_with_mode(
            device,
            queue,
            sx,
            sy,
            sx,
            sy,
            0.85,
            true,
            MixingTrayToolMode::MixBrush,
            &recipe,
        )
    }

    /// Read back the exact mean total pigment concentration across a 5-tap cross at logical `(x, y)`
    /// in `[0.0, 512.0]` (used for diagnostics and GPU regression verification).
    pub fn sample_total_concentration_at(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        x: f32,
        y: f32,
    ) -> f32 {
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("mixing_tray_sample_conc"),
        });
        self.encode_sample_taps(&mut enc, x, y);
        queue.submit(Some(enc.finish()));

        let (tx, rx) = std::sync::mpsc::channel();
        self.sample_staging
            .slice(..)
            .map_async(wgpu::MapMode::Read, move |r| {
                let _ = tx.send(r);
            });
        if let Err(err) = device.poll(wgpu::PollType::wait_indefinitely()) {
            log::warn!("mixing tray sample_total_concentration_at device.poll failed: {err}");
            self.sample_staging.unmap();
            return 0.0;
        }
        if !matches!(rx.recv(), Ok(Ok(()))) {
            return 0.0;
        }
        let mut total = 0.0f32;
        if let Ok(mapped) = self.sample_staging.slice(..).get_mapped_range() {
            let u32s: &[u32] = bytemuck::cast_slice(&mapped);
            for i in 0..SAMPLE_TAP_COUNT {
                let base = i * TRAY_STRIDE_U32;
                for b in 0..4 {
                    let [a, c] = unpack_f16x2(u32s[base + b * 2]);
                    let [d, e] = unpack_f16x2(u32s[base + b * 2 + 1]);
                    total += a.max(0.0) + c.max(0.0) + d.max(0.0) + e.max(0.0);
                }
            }
        }
        self.sample_staging.unmap();
        total / (SAMPLE_TAP_COUNT as f32)
    }

    fn sample_tap_coords(x: f32, y: f32) -> [(i32, i32); SAMPLE_TAP_COUNT] {
        let scale = (MIXING_TRAY_SIZE as f32) / MIXING_TRAY_LOGICAL_SIZE;
        let max_i = (MIXING_TRAY_SIZE - 1) as i32;
        let cx = if x.is_finite() {
            ((x.clamp(0.0, MIXING_TRAY_LOGICAL_SIZE) * scale).round() as i32).clamp(0, max_i)
        } else {
            (MIXING_TRAY_SIZE / 2) as i32
        };
        let cy = if y.is_finite() {
            ((y.clamp(0.0, MIXING_TRAY_LOGICAL_SIZE) * scale).round() as i32).clamp(0, max_i)
        } else {
            (MIXING_TRAY_SIZE / 2) as i32
        };
        [
            (cx, cy),
            ((cx - 2).clamp(0, max_i), cy),
            ((cx + 2).clamp(0, max_i), cy),
            (cx, (cy - 2).clamp(0, max_i)),
            (cx, (cy + 2).clamp(0, max_i)),
        ]
    }

    fn encode_sample_taps(&self, enc: &mut wgpu::CommandEncoder, x: f32, y: f32) {
        let offsets = Self::sample_tap_coords(x, y);
        let src_buf = &self.tray_buffers[self.read_idx];
        for (i, &(sx, sy)) in offsets.iter().enumerate() {
            let src_off =
                ((sy as u64) * (MIXING_TRAY_SIZE as u64) + (sx as u64)) * TRAY_PIXEL_BYTES;
            enc.copy_buffer_to_buffer(
                src_buf,
                src_off,
                &self.sample_staging,
                (i as u64) * TRAY_PIXEL_BYTES,
                TRAY_PIXEL_BYTES,
            );
        }
    }

    fn read_mapped_sample_staging(
        &self,
        device: &wgpu::Device,
        fallback: &PigmentRecipe,
    ) -> PigmentRecipe {
        let (tx, rx) = std::sync::mpsc::channel();
        self.sample_staging
            .slice(..)
            .map_async(wgpu::MapMode::Read, move |r| {
                let _ = tx.send(r);
            });
        if let Err(err) = device.poll(wgpu::PollType::wait_indefinitely()) {
            log::warn!("mixing tray read_mapped_sample_staging device.poll failed: {err}");
            self.sample_staging.unmap();
            return *fallback;
        }
        if !matches!(rx.recv(), Ok(Ok(()))) {
            return *fallback;
        }

        let mut acc_slots = [0.0f32; MAX_PIGMENT_SLOTS];
        let mut acc_water = 0.0f32;
        if let Ok(mapped) = self.sample_staging.slice(..).get_mapped_range() {
            let u32s: &[u32] = bytemuck::cast_slice(&mapped);
            for i in 0..SAMPLE_TAP_COUNT {
                let base = i * TRAY_STRIDE_U32;
                for b in 0..4 {
                    let [a, c] = unpack_f16x2(u32s[base + b * 2]);
                    let [d, e] = unpack_f16x2(u32s[base + b * 2 + 1]);
                    acc_slots[b * 4] += a.max(0.0);
                    acc_slots[b * 4 + 1] += c.max(0.0);
                    acc_slots[b * 4 + 2] += d.max(0.0);
                    acc_slots[b * 4 + 3] += e.max(0.0);
                }
                let [w, _] = unpack_f16x2(u32s[base + 8]);
                acc_water += w.max(0.0);
            }
        }
        self.sample_staging.unmap();

        let n = SAMPLE_TAP_COUNT as f32;
        for v in &mut acc_slots {
            *v /= n;
        }
        let avg_water = (acc_water / n).clamp(0.0, 1.0);
        let total_conc: f32 = acc_slots.iter().copied().sum();
        if total_conc < 1e-3 {
            // Bare clean porcelain -> keep fallback pigments or return clean water if wet.
            return if avg_water > 0.05 {
                PigmentRecipe {
                    slots: [0.0; MAX_PIGMENT_SLOTS],
                    water: avg_water.clamp(0.25, 1.0),
                    load: 0.0,
                }
            } else {
                *fallback
            };
        }

        let mut norm_slots = [0.0f32; MAX_PIGMENT_SLOTS];
        for (dst, &v) in norm_slots.iter_mut().zip(acc_slots.iter()) {
            *dst = v / total_conc;
        }
        PigmentRecipe {
            slots: norm_slots,
            water: avg_water.max(0.35).clamp(0.10, 1.0),
            load: (total_conc / 0.88).clamp(0.25, 1.0),
        }
    }

    /// Stroke the `672x672` (`MIXING_TRAY_SIZE`) sculpted porcelain mixing table in logical
    /// coordinates `[0.0, MIXING_TRAY_LOGICAL_SIZE]` (Y-down), blending `active_recipe` smoothly on
    /// porcelain and returning the bidirectionally picked-up recipe!
    #[allow(clippy::too_many_arguments)]
    pub fn stroke(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        x: f32,
        y: f32,
        prev_x: f32,
        prev_y: f32,
        pressure: f32,
        is_start: bool,
        active_recipe: &PigmentRecipe,
    ) -> PigmentRecipe {
        self.stroke_with_mode(
            device,
            queue,
            x,
            y,
            prev_x,
            prev_y,
            pressure,
            is_start,
            MixingTrayToolMode::MixBrush,
            active_recipe,
        )
    }

    /// Mode-aware zero-lag single-submit stroke on the `672x672` sculpted porcelain mixing table
    /// (accepting logical coordinates in `[0.0, 512.0]` scaled cleanly to `672x672`):
    /// - `MixBrush`: swirl + luminous watercolor equilibrium + 2x wet-only relaxation + bidirectional pickup
    /// - `WaterDropper`: drop glistening clean water that softly dilutes & radially expands puddles + 2x relaxation
    /// - `CleanWipe`: wipe touched porcelain well cleanly back to pristine white glaze (skips relaxation!)
    /// - `SampleOnly`: pure eyedropper pickup without modifying tray pixels
    #[allow(clippy::too_many_arguments)]
    pub fn stroke_with_mode(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        x: f32,
        y: f32,
        prev_x: f32,
        prev_y: f32,
        pressure: f32,
        is_start: bool,
        mode: MixingTrayToolMode,
        active_recipe: &PigmentRecipe,
    ) -> PigmentRecipe {
        if mode == MixingTrayToolMode::SampleOnly {
            return self.sample(device, queue, x, y, active_recipe);
        }
        let scale = (MIXING_TRAY_SIZE as f32) / MIXING_TRAY_LOGICAL_SIZE;
        let max_c = (MIXING_TRAY_SIZE - 1) as f32;
        let lx = if x.is_finite() {
            x.clamp(0.0, MIXING_TRAY_LOGICAL_SIZE)
        } else {
            MIXING_TRAY_LOGICAL_SIZE * 0.5
        };
        let ly = if y.is_finite() {
            y.clamp(0.0, MIXING_TRAY_LOGICAL_SIZE)
        } else {
            MIXING_TRAY_LOGICAL_SIZE * 0.5
        };
        let cx = (lx * scale).clamp(0.0, max_c);
        let cy = (ly * scale).clamp(0.0, max_c);
        let px = if is_start || !prev_x.is_finite() {
            cx
        } else {
            (prev_x.clamp(0.0, MIXING_TRAY_LOGICAL_SIZE) * scale).clamp(0.0, max_c)
        };
        let py = if is_start || !prev_y.is_finite() {
            cy
        } else {
            (prev_y.clamp(0.0, MIXING_TRAY_LOGICAL_SIZE) * scale).clamp(0.0, max_c)
        };
        let press = if pressure.is_finite() {
            pressure.clamp(0.10, 1.0)
        } else {
            0.68
        };

        // Exact 1:1 radius shared between the macOS hover cursor ring and the WGSL mixing kernel.
        let radius = Self::brush_radius_normalized(press, mode) * (MIXING_TRAY_SIZE as f32);
        // Tight dirty stroke bounding box covering stroke reach (or 2x relax reach + 1px halo).
        let reach = if mode == MixingTrayToolMode::CleanWipe {
            radius.max(8.0) * 1.35 + 3.0
        } else {
            radius.max(10.0) * 2.10 + 4.0
        };
        let bbox = [
            (cx.min(px) - reach).floor().max(0.0) as u32,
            (cy.min(py) - reach).floor().max(0.0) as u32,
            (cx.max(px) + reach).ceil().clamp(0.0, max_c) as u32,
            (cy.max(py) + reach).ceil().clamp(0.0, max_c) as u32,
        ];
        let wg_x = (bbox[2] - bbox[0] + 1).div_ceil(8);
        let wg_y = (bbox[3] - bbox[1] + 1).div_ceil(8);

        let u = self.build_uniform([cx, cy], [px, py], radius, press, mode, active_recipe, bbox);
        queue.write_buffer(&self.uniform_buffer, 0, bytemuck::bytes_of(&u));

        // Combine tray_stroke_pass + optional 2x tray_relax_pass + dirty-bbox sync into ONE
        // single ComputePass (and ONE queue.submit), keeping both ping-pong buffers 100% synced
        // everywhere at `read_idx == 0` while dispatching ONLY the ~7% dirty stroke bbox!
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("mixing_tray_stroke_and_relax"),
        });
        self.ensure_porcelain_baked(&mut enc);

        {
            let mut pass = enc.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("tray_stroke_relax_sync_pass"),
                timestamp_writes: None,
            });
            // Pass 1: stroke / water drop / sponge wipe (buf[0] -> buf[1] across bbox).
            pass.set_pipeline(&self.stroke_pipeline);
            pass.set_bind_group(0, &self.bind_groups[0], &[]);
            pass.dispatch_workgroups(wg_x, wg_y, 1);

            // Passes 2 & 3: wet-only surface-tension leveling strictly within wells (skipped for CleanWipe).
            if mode != MixingTrayToolMode::CleanWipe {
                pass.set_pipeline(&self.relax_pipeline);
                pass.set_bind_group(0, &self.bind_groups[1], &[]);
                pass.dispatch_workgroups(wg_x, wg_y, 1);

                pass.set_bind_group(0, &self.bind_groups[0], &[]);
                pass.dispatch_workgroups(wg_x, wg_y, 1);
            }

            // Pass 4: sync updated bbox from buf[1] -> buf[0] so both buffers remain identical everywhere.
            pass.set_pipeline(&self.sync_bbox_pipeline);
            pass.set_bind_group(0, &self.bind_groups[1], &[]);
            pass.dispatch_workgroups(wg_x, wg_y, 1);
        }
        self.read_idx = 0;
        self.mark_render_bbox_dirty(bbox);

        if mode == MixingTrayToolMode::MixBrush {
            self.encode_sample_taps(&mut enc, lx, ly);
        }
        queue.submit(Some(enc.finish()));

        if mode != MixingTrayToolMode::MixBrush {
            return *active_recipe;
        }

        // Read back the relaxed swirled mixture at `(cx, cy)` for authentic bidirectional pickup!
        let picked = self.read_mapped_sample_staging(device, active_recipe);
        if picked.total_weight() > 1e-4 {
            if active_recipe.load > 0.05 {
                let mut blended = picked;
                blended.load = (active_recipe.load * 0.72 + picked.load * 0.28)
                    .max(picked.load)
                    .clamp(0.20, 1.0);
                blended.water = (active_recipe.water * 0.5 + picked.water * 0.5).clamp(0.10, 1.0);
                blended
            } else {
                picked
            }
        } else {
            *active_recipe
        }
    }

    /// Sample exact 16-slot pigment recipe at logical coordinate `(x, y)` in
    /// `[0.0, MIXING_TRAY_LOGICAL_SIZE]`.
    pub fn sample(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        x: f32,
        y: f32,
        fallback: &PigmentRecipe,
    ) -> PigmentRecipe {
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("mixing_tray_sample"),
        });
        self.encode_sample_taps(&mut enc, x, y);
        queue.submit(Some(enc.finish()));
        self.read_mapped_sample_staging(device, fallback)
    }

    /// Clear all pools on the ceramic tray back to pristine porcelain white.
    pub fn clear(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("mixing_tray_clear"),
        });
        enc.clear_buffer(&self.tray_buffers[0], 0, None);
        enc.clear_buffer(&self.tray_buffers[1], 0, None);
        queue.submit(Some(enc.finish()));
        self.read_idx = 0;
        self.dirty_render_bbox.set(Some(FULL_TRAY_BBOX));
    }

    /// Render the `672x672` (`MIXING_TRAY_SIZE`) sculpted porcelain mixing table directly into
    /// Display P3 RGBA8 bytes (`MIXING_TRAY_SIZE * MIXING_TRAY_SIZE * 4`).
    pub fn render_rgba8(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
    ) -> Result<Vec<u8>, String> {
        let mut out = Vec::with_capacity(TRAY_RGBA8_BYTES as usize);
        self.render_rgba8_into(device, queue, &mut out)?;
        Ok(out)
    }

    /// Render the `672x672` sculpted porcelain mixing table into a caller-reusable `Vec<u8>`,
    /// avoiding repeated 1.8 MiB heap allocations while incrementally re-shading only the dirty bbox.
    pub fn render_rgba8_into(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        out: &mut Vec<u8>,
    ) -> Result<(), String> {
        let cur_pigment_gen = PIGMENT_TABLE_GEN.load(Ordering::Relaxed);
        if cur_pigment_gen != self.last_pigment_gen.get() {
            self.last_pigment_gen.set(cur_pigment_gen);
            self.dirty_render_bbox.set(Some(FULL_TRAY_BBOX));
        }

        let render_bbox = self.dirty_render_bbox.get();
        let need_bake = !self.porcelain_baked.get();

        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("mixing_tray_render_rgba8"),
        });

        if need_bake || render_bbox.is_some() {
            let bbox = if need_bake {
                FULL_TRAY_BBOX
            } else {
                render_bbox.unwrap_or(FULL_TRAY_BBOX)
            };
            let u = self.build_uniform(
                [0.0, 0.0],
                [0.0, 0.0],
                16.0,
                0.5,
                MixingTrayToolMode::SampleOnly,
                &PigmentRecipe::default(),
                bbox,
            );
            queue.write_buffer(&self.uniform_buffer, 0, bytemuck::bytes_of(&u));
            self.ensure_porcelain_baked(&mut enc);
            let wg_x = (bbox[2] - bbox[0] + 1).div_ceil(8);
            let wg_y = (bbox[3] - bbox[1] + 1).div_ceil(8);
            {
                let mut pass = enc.begin_compute_pass(&wgpu::ComputePassDescriptor {
                    label: Some("tray_render_rgba8"),
                    timestamp_writes: None,
                });
                pass.set_pipeline(&self.render_pipeline);
                pass.set_bind_group(0, &self.bind_groups[self.read_idx], &[]);
                pass.dispatch_workgroups(wg_x, wg_y, 1);
            }
        }
        enc.copy_buffer_to_buffer(
            &self.rgba8_buffer,
            0,
            &self.rgba8_staging,
            0,
            TRAY_RGBA8_BYTES,
        );
        queue.submit(Some(enc.finish()));
        self.dirty_render_bbox.set(None);

        let (tx, rx) = std::sync::mpsc::channel();
        self.rgba8_staging
            .slice(..)
            .map_async(wgpu::MapMode::Read, move |r| {
                let _ = tx.send(r);
            });
        device
            .poll(wgpu::PollType::wait_indefinitely())
            .map_err(|e| format!("mixing tray device.poll failed: {e}"))?;
        match rx.recv() {
            Ok(Ok(())) => {}
            Ok(Err(e)) => return Err(format!("mixing tray map_async failed: {e}")),
            Err(e) => return Err(format!("mixing tray channel error: {e}")),
        }

        let mapped = self
            .rgba8_staging
            .slice(..)
            .get_mapped_range()
            .map_err(|e| format!("mixing tray get_mapped_range failed: {e}"))?;
        out.clear();
        out.extend_from_slice(&mapped);
        drop(mapped);
        self.rgba8_staging.unmap();
        Ok(())
    }

    /// Capture the full `672x672` (`MIXING_TRAY_SIZE`) 16-slot ceramic tray GPU state as
    /// LZ4-compressed bytes (for `.avpp` & undo).
    pub fn capture_lz4_snapshot(&self, device: &wgpu::Device, queue: &wgpu::Queue) -> Vec<u8> {
        let staging = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("mixing_tray_snapshot_staging"),
            size: TRAY_BUFFER_BYTES,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("mixing_tray_snapshot"),
        });
        enc.copy_buffer_to_buffer(
            &self.tray_buffers[self.read_idx],
            0,
            &staging,
            0,
            TRAY_BUFFER_BYTES,
        );
        queue.submit(Some(enc.finish()));

        let (tx, rx) = std::sync::mpsc::channel();
        staging.slice(..).map_async(wgpu::MapMode::Read, move |r| {
            let _ = tx.send(r);
        });
        if let Err(err) = device.poll(wgpu::PollType::wait_indefinitely()) {
            log::warn!("mixing tray capture_lz4_snapshot device.poll failed: {err}");
            staging.unmap();
            return Vec::new();
        }
        let compressed = if matches!(rx.recv(), Ok(Ok(()))) {
            if let Ok(mapped) = staging.slice(..).get_mapped_range() {
                lz4_flex::compress_prepend_size(&mapped)
            } else {
                Vec::new()
            }
        } else {
            Vec::new()
        };
        staging.unmap();
        compressed
    }

    /// Decode and validate a size-prepended LZ4 ceramic tray snapshot purely on CPU BEFORE
    /// allocating or touching GPU state.
    ///
    /// Strictly validates the 4-byte little-endian uncompressed size prefix against
    /// `TRAY_BUFFER_BYTES` (native `672x672`) or `LEGACY_TRAY_BUFFER_BYTES` (legacy `512x512`,
    /// bilinearly upsampled to `672x672`) before allocating any buffer.
    /// Returns `Ok(None)` when `lz4_bytes` is empty (representing a clean empty tray).
    pub fn decode_lz4_snapshot(lz4_bytes: &[u8]) -> Result<Option<Vec<u8>>, String> {
        if lz4_bytes.is_empty() {
            return Ok(None);
        }
        if lz4_bytes.len() < 4 {
            return Err(format!(
                "mixing tray lz4 payload truncated ({} bytes < 4-byte size prefix)",
                lz4_bytes.len()
            ));
        }
        let declared_len =
            u32::from_le_bytes([lz4_bytes[0], lz4_bytes[1], lz4_bytes[2], lz4_bytes[3]]) as u64;
        if declared_len != TRAY_BUFFER_BYTES && declared_len != LEGACY_TRAY_BUFFER_BYTES {
            return Err(format!(
                "mixing tray snapshot declared size {declared_len} rejected: expected {TRAY_BUFFER_BYTES} ({MIXING_TRAY_SIZE}x{MIXING_TRAY_SIZE}) or {LEGACY_TRAY_BUFFER_BYTES} (legacy {LEGACY_TRAY_SIZE}x{LEGACY_TRAY_SIZE})"
            ));
        }
        let expected = declared_len as usize;
        let mut raw = vec![0u8; expected];
        let written = lz4_flex::block::decompress_into(&lz4_bytes[4..], &mut raw)
            .map_err(|e| format!("mixing tray lz4 decompress failed: {e}"))?;
        if written != expected {
            return Err(format!(
                "mixing tray lz4 decompressed size mismatch: declared {expected}, got {written}"
            ));
        }
        if declared_len == LEGACY_TRAY_BUFFER_BYTES {
            Ok(Some(Self::upsample_legacy_512_to_672(&raw)))
        } else {
            Ok(Some(raw))
        }
    }

    /// Upload an already-validated native `TRAY_BUFFER_BYTES` raw tray buffer into both GPU ping-pong
    /// buffers (infallible once length matches `TRAY_BUFFER_BYTES`; used by transactional `.avpp` load).
    pub fn upload_raw_snapshot(&mut self, queue: &wgpu::Queue, raw: &[u8]) -> Result<(), String> {
        if raw.len() as u64 != TRAY_BUFFER_BYTES {
            return Err(format!(
                "mixing tray raw upload size mismatch: got {}, expected {TRAY_BUFFER_BYTES}",
                raw.len()
            ));
        }
        queue.write_buffer(&self.tray_buffers[0], 0, raw);
        queue.write_buffer(&self.tray_buffers[1], 0, raw);
        self.read_idx = 0;
        self.dirty_render_bbox.set(Some(FULL_TRAY_BBOX));
        Ok(())
    }

    /// Restore a previously captured LZ4-compressed ceramic tray snapshot back to GPU.
    /// Accepts BOTH native `672x672` snapshots AND legacy `512x512` snapshots (bilinearly upsampled
    /// to `672x672` for seamless backward compatibility with older `.avpp` files).
    pub fn restore_lz4_snapshot(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        lz4_bytes: &[u8],
    ) -> Result<(), String> {
        match Self::decode_lz4_snapshot(lz4_bytes)? {
            None => {
                self.clear(device, queue);
                Ok(())
            }
            Some(native_raw) => self.upload_raw_snapshot(queue, &native_raw),
        }
    }

    fn upsample_legacy_512_to_672(raw_512: &[u8]) -> Vec<u8> {
        let src_u32: &[u32] = bytemuck::cast_slice(raw_512);
        let src_dim = LEGACY_TRAY_SIZE as usize;
        let dst_dim = MIXING_TRAY_SIZE as usize;
        let mut dst_u32 = vec![0u32; dst_dim * dst_dim * TRAY_STRIDE_U32];

        let scale = (src_dim as f32) / (dst_dim as f32);
        let read_pair = |x: usize, y: usize, word: usize| -> [f32; 2] {
            let base = (y * src_dim + x) * TRAY_STRIDE_U32;
            unpack_f16x2(src_u32[base + word])
        };

        for dy in 0..dst_dim {
            let fy = ((dy as f32 + 0.5) * scale - 0.5).clamp(0.0, (src_dim - 1) as f32);
            let y0 = fy.floor() as usize;
            let y1 = (y0 + 1).min(src_dim - 1);
            let wy = fy - y0 as f32;
            for dx in 0..dst_dim {
                let fx = ((dx as f32 + 0.5) * scale - 0.5).clamp(0.0, (src_dim - 1) as f32);
                let x0 = fx.floor() as usize;
                let x1 = (x0 + 1).min(src_dim - 1);
                let wx = fx - x0 as f32;
                let dst_base = (dy * dst_dim + dx) * TRAY_STRIDE_U32;

                for word in 0..TRAY_STRIDE_U32 {
                    let p00 = read_pair(x0, y0, word);
                    let p10 = read_pair(x1, y0, word);
                    let p01 = read_pair(x0, y1, word);
                    let p11 = read_pair(x1, y1, word);
                    let a = (p00[0] * (1.0 - wx) + p10[0] * wx) * (1.0 - wy)
                        + (p01[0] * (1.0 - wx) + p11[0] * wx) * wy;
                    let b = (p00[1] * (1.0 - wx) + p10[1] * wx) * (1.0 - wy)
                        + (p01[1] * (1.0 - wx) + p11[1] * wx) * wy;
                    dst_u32[dst_base + word] = pack_f16x2(a.max(0.0), b.max(0.0));
                }
            }
        }
        bytemuck::cast_slice(&dst_u32).to_vec()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn legacy_512_snapshot_upsamples_cleanly_to_672() {
        let src_dim = LEGACY_TRAY_SIZE as usize;
        let mut src_u32 = vec![0u32; src_dim * src_dim * TRAY_STRIDE_U32];
        // Fill center region of legacy 512x512 tray with slot 5 (PyrrolRed: bank 1 lane 1 -> word 2 high) + water.
        for y in 200..300 {
            for x in 200..300 {
                let base = (y * src_dim + x) * TRAY_STRIDE_U32;
                src_u32[base + 2] = pack_f16x2(0.0, 0.75);
                src_u32[base + 8] = pack_f16x2(0.85, 0.0);
            }
        }
        let upsampled =
            CeramicMixingTray::upsample_legacy_512_to_672(bytemuck::cast_slice(&src_u32));
        assert_eq!(upsampled.len() as u64, TRAY_BUFFER_BYTES);

        let dst_u32: &[u32] = bytemuck::cast_slice(&upsampled);
        let cx = (MIXING_TRAY_SIZE / 2) as usize;
        let cy = (MIXING_TRAY_SIZE / 2) as usize;
        let base = (cy * MIXING_TRAY_SIZE as usize + cx) * TRAY_STRIDE_U32;
        let [s4, s5] = unpack_f16x2(dst_u32[base + 2]);
        let [w, _] = unpack_f16x2(dst_u32[base + 8]);
        assert!(s4.abs() < 1e-3);
        assert!((s5 - 0.75).abs() < 1e-2, "expected 0.75, got {s5}");
        assert!((w - 0.85).abs() < 1e-2, "expected 0.85, got {w}");
    }

    #[test]
    fn brush_radius_normalized_scales_monotonically_with_pressure() {
        let r_lo = CeramicMixingTray::brush_radius_normalized(0.2, MixingTrayToolMode::MixBrush);
        let r_hi = CeramicMixingTray::brush_radius_normalized(0.9, MixingTrayToolMode::MixBrush);
        assert!(r_hi > r_lo && r_lo > 0.02 && r_hi < 0.12);
    }

    #[test]
    fn all_well_centers_are_strictly_inside_their_porcelain_basins() {
        for (expected_id, &[cx, cy]) in MIXING_TRAY_WELL_CENTERS.iter().enumerate() {
            let u = cx / MIXING_TRAY_LOGICAL_SIZE;
            let v = cy / MIXING_TRAY_LOGICAL_SIZE;
            let resolved = mixing_tray_well_id_at_uv(u, v);
            assert_ne!(
                resolved, MIXING_TRAY_WELL_NONE,
                "well {expected_id} center ({cx}, {cy}) must not land on divider"
            );
            assert_eq!(
                resolved, expected_id as u32,
                "well {expected_id} center ({cx}, {cy}) resolved to wrong well {resolved}"
            );
            let sdf = mixing_tray_well_sdf(u, v, expected_id as u32);
            assert!(
                sdf <= -0.02,
                "well {expected_id} center ({cx}, {cy}) must have strictly negative SDF <= -0.02, got {sdf}"
            );
        }
    }

    #[test]
    fn divider_and_rim_points_snap_strictly_inside_nearest_well() {
        let divider_points = [
            (132.0f32, 128.0f32),
            (256.0, 128.0),
            (380.0, 128.0),
            (256.0, 250.0),
            (0.0, 0.0),
            (MIXING_TRAY_LOGICAL_SIZE, MIXING_TRAY_LOGICAL_SIZE),
            (f32::NAN, f32::INFINITY),
        ];
        for (x, y) in divider_points {
            if x.is_finite() && y.is_finite() {
                assert_eq!(
                    mixing_tray_well_id_at_uv(
                        x / MIXING_TRAY_LOGICAL_SIZE,
                        y / MIXING_TRAY_LOGICAL_SIZE
                    ),
                    MIXING_TRAY_WELL_NONE,
                    "input ({x}, {y}) should lie on a porcelain divider or outer rim"
                );
            }
            let ([sx, sy], well_id) = snap_logical_point_into_nearest_well(x, y);
            let su = sx / MIXING_TRAY_LOGICAL_SIZE;
            let sv = sy / MIXING_TRAY_LOGICAL_SIZE;
            assert!(well_id < MIXING_TRAY_WELL_COUNT as u32);
            assert_eq!(
                mixing_tray_well_id_at_uv(su, sv),
                well_id,
                "snapped point ({sx}, {sy}) from ({x}, {y}) must lie inside well {well_id}"
            );
            let sdf = mixing_tray_well_sdf(su, sv, well_id);
            assert!(
                sdf <= -0.02,
                "snapped point ({sx}, {sy}) from ({x}, {y}) has insufficient interior clearance sdf={sdf}"
            );
        }
    }

    #[test]
    fn decode_lz4_snapshot_rejects_malicious_huge_prefix_and_accepts_native_or_legacy() {
        // 2 GiB forged uncompressed size prefix must return Err immediately without allocating.
        let mut forged_2gib = Vec::new();
        forged_2gib.extend_from_slice(&(2u32 * 1024 * 1024 * 1024).to_le_bytes());
        forged_2gib.extend_from_slice(&[0u8; 16]);
        let err = CeramicMixingTray::decode_lz4_snapshot(&forged_2gib)
            .expect_err("2 GiB prefix must be rejected");
        assert!(err.contains("rejected"), "unexpected error: {err}");

        // Arbitrary unsupported size prefix (e.g. 4096 bytes) must be rejected before decompression.
        let wrong_size = lz4_flex::compress_prepend_size(&vec![0u8; 4096]);
        assert!(CeramicMixingTray::decode_lz4_snapshot(&wrong_size).is_err());

        // Truncated <4 byte payload returns Err.
        assert!(CeramicMixingTray::decode_lz4_snapshot(&[0x01, 0x02]).is_err());

        // Valid size prefix with corrupt LZ4 body returns Err.
        let mut corrupt_body = Vec::new();
        corrupt_body.extend_from_slice(&(TRAY_BUFFER_BYTES as u32).to_le_bytes());
        corrupt_body.extend_from_slice(&[0xFF, 0xFF, 0xFF, 0xFF]);
        assert!(CeramicMixingTray::decode_lz4_snapshot(&corrupt_body).is_err());

        // Empty slice decodes to Ok(None) (clean empty tray).
        assert_eq!(CeramicMixingTray::decode_lz4_snapshot(&[]).unwrap(), None);

        // Native 672x672 and legacy 512x512 both decode to exact TRAY_BUFFER_BYTES.
        let native_raw = vec![0u8; TRAY_BUFFER_BYTES as usize];
        let native_lz4 = lz4_flex::compress_prepend_size(&native_raw);
        let decoded_native = CeramicMixingTray::decode_lz4_snapshot(&native_lz4)
            .expect("native 672x672 must decode")
            .expect("Some");
        assert_eq!(decoded_native.len() as u64, TRAY_BUFFER_BYTES);

        let legacy_raw = vec![0u8; LEGACY_TRAY_BUFFER_BYTES as usize];
        let legacy_lz4 = lz4_flex::compress_prepend_size(&legacy_raw);
        let decoded_legacy = CeramicMixingTray::decode_lz4_snapshot(&legacy_lz4)
            .expect("legacy 512x512 must decode and upsample")
            .expect("Some");
        assert_eq!(decoded_legacy.len() as u64, TRAY_BUFFER_BYTES);
    }
}
