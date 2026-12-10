//! Dedicated `512x512` GPU Sculpted Glazed-Porcelain Mixing Table running the exact same
//! 16-slot 8-band Kubelka-Munk spectral model with zero paper absorption, zero drying,
//! sculpted porcelain cups + wash terrace, 2-pass smooth surface-tension relaxation,
//! all 4 interactive tool modes (MixBrush / WaterDropper / CleanWipe / SampleOnly),
//! zero-lag single-submit GPU execution, bidirectional recipe pickup, Display P3 RGBA8
//! porcelain rendering, and LZ4 snapshot/restore for `.avpp` persistence & undo (ADR-0005/0006).

use std::sync::Arc;

use bytemuck::{Pod, Zeroable};
use engine_core::{
    spectral_to_linear_p3_matrix, MixingTrayToolMode, PigmentRecipe, MAX_PIGMENT_SLOTS,
};

use crate::tile_pool::unpack_f16x2;
use crate::watercolor::COMMON_WGSL;

const MIXING_TRAY_WGSL: &str = include_str!("shaders/mixing_tray.wgsl");

/// Canonical Retina-native resolution of the studio sculpted porcelain mixing table (`672x672`,
/// exact 2x backing match for the 336x336 pt square porcelain canvas, divisible by 8).
pub const MIXING_TRAY_SIZE: u32 = 672;
/// Logical coordinate span `[0.0, 512.0]` accepted by FFI & API methods (scaled cleanly to `MIXING_TRAY_SIZE`).
pub const MIXING_TRAY_LOGICAL_SIZE: f32 = 512.0;
const TRAY_STRIDE_U32: usize = 10;
const TRAY_PIXEL_BYTES: u64 = (TRAY_STRIDE_U32 * 4) as u64;
const TRAY_BUFFER_BYTES: u64 =
    (MIXING_TRAY_SIZE as u64) * (MIXING_TRAY_SIZE as u64) * TRAY_PIXEL_BYTES;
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
}

const _: () = assert!(core::mem::size_of::<TrayStrokeUniformGpu>() == 208);

/// Live `512x512` non-absorbent GPU sculpted porcelain mixing table.
pub struct CeramicMixingTray {
    _pigment_uniform_buffer: Arc<wgpu::Buffer>,
    uniform_buffer: wgpu::Buffer,
    tray_buffers: [wgpu::Buffer; 2],
    read_idx: usize,
    rgba8_buffer: wgpu::Buffer,
    sample_staging: wgpu::Buffer,
    rgba8_staging: wgpu::Buffer,
    bind_groups: [wgpu::BindGroup; 2],
    stroke_pipeline: wgpu::ComputePipeline,
    relax_pipeline: wgpu::ComputePipeline,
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
            ],
        });

        let pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("mixing_tray_pl"),
            bind_group_layouts: &[Some(&bgl)],
            immediate_size: 0,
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
                ],
            })
        };
        let bind_groups = [make_bg(0), make_bg(1)];

        Self {
            _pigment_uniform_buffer: pigment_uniform_buffer,
            uniform_buffer,
            tray_buffers,
            read_idx: 0,
            rgba8_buffer,
            sample_staging,
            rgba8_staging,
            bind_groups,
            stroke_pipeline,
            relax_pipeline,
            render_pipeline,
            p3_matrix: spectral_to_linear_p3_matrix(),
        }
    }

    pub fn vram_bytes(&self) -> u64 {
        TRAY_BUFFER_BYTES * 2 + TRAY_RGBA8_BYTES * 2
    }

    fn build_uniform(
        &self,
        pos: [f32; 2],
        prev_pos: [f32; 2],
        radius: f32,
        pressure: f32,
        mode: MixingTrayToolMode,
        recipe: &PigmentRecipe,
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
    /// at logical coordinate `(x, y)` in `[0.0, 512.0]`.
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
        let mut recipe = PigmentRecipe::default();
        let idx = (slot as usize).min(MAX_PIGMENT_SLOTS - 1);
        recipe.slots[idx] = 1.0;
        recipe.water = water.clamp(0.25, 0.95);
        recipe.load = load.clamp(0.35, 1.0);
        self.stroke_with_mode(
            device,
            queue,
            x,
            y,
            x,
            y,
            0.85,
            true,
            MixingTrayToolMode::MixBrush,
            &recipe,
        )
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
        let _ = device.poll(wgpu::PollType::wait_indefinitely());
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

    /// Stroke the `512x512` sculpted porcelain mixing table in pixel coordinates `[0.0, 512.0]` (Y-down),
    /// blending `active_recipe` smoothly on porcelain and returning the bidirectionally picked-up recipe!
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

    /// Mode-aware zero-lag single-submit stroke on the `512x512` sculpted porcelain mixing table:
    /// - `MixBrush`: swirl + luminous watercolor equilibrium + 2x smooth surface-tension relaxation + bidirectional pickup
    /// - `WaterDropper`: drop glistening clean water that softly dilutes & radially expands puddles + 2x relaxation
    /// - `CleanWipe`: wipe touched porcelain area cleanly back to pristine bright white glaze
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
        let max_c = (MIXING_TRAY_SIZE - 1) as f32;
        let cx = if x.is_finite() {
            x.clamp(0.0, max_c)
        } else {
            256.0
        };
        let cy = if y.is_finite() {
            y.clamp(0.0, max_c)
        } else {
            256.0
        };
        let px = if is_start || !prev_x.is_finite() {
            cx
        } else {
            prev_x.clamp(0.0, max_c)
        };
        let py = if is_start || !prev_y.is_finite() {
            cy
        } else {
            prev_y.clamp(0.0, max_c)
        };
        let press = if pressure.is_finite() {
            pressure.clamp(0.10, 1.0)
        } else {
            0.75
        };

        let radius = match mode {
            MixingTrayToolMode::WaterDropper => 28.0 + 18.0 * press,
            MixingTrayToolMode::CleanWipe => 28.0 + 22.0 * press,
            _ => 24.0 + 18.0 * press,
        };
        let u = self.build_uniform([cx, cy], [px, py], radius, press, mode, active_recipe);
        queue.write_buffer(&self.uniform_buffer, 0, bytemuck::bytes_of(&u));

        // Combine tray_stroke_pass + 2x tray_relax_pass + optional 5-pixel sample copy
        // into ONE single CommandEncoder and ONE queue.submit!
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("mixing_tray_stroke_and_relax"),
        });

        // Pass 1: stroke / water drop / sponge wipe
        {
            let mut pass = enc.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("tray_stroke_pass"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.stroke_pipeline);
            pass.set_bind_group(0, &self.bind_groups[self.read_idx], &[]);
            pass.dispatch_workgroups(MIXING_TRAY_SIZE / 8, MIXING_TRAY_SIZE / 8, 1);
        }
        self.read_idx = 1 - self.read_idx;

        // Passes 2 & 3: 2x smooth surface-tension leveling guided by sculpted porcelain ridges
        for _ in 0..2 {
            {
                let mut pass = enc.begin_compute_pass(&wgpu::ComputePassDescriptor {
                    label: Some("tray_relax_pass"),
                    timestamp_writes: None,
                });
                pass.set_pipeline(&self.relax_pipeline);
                pass.set_bind_group(0, &self.bind_groups[self.read_idx], &[]);
                pass.dispatch_workgroups(MIXING_TRAY_SIZE / 8, MIXING_TRAY_SIZE / 8, 1);
            }
            self.read_idx = 1 - self.read_idx;
        }

        if mode == MixingTrayToolMode::MixBrush {
            self.encode_sample_taps(&mut enc, cx, cy);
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

    /// Sample exact 16-slot pigment recipe at tray pixel coordinate `(x, y)` in `[0.0, 512.0]`.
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
    }

    /// Render the `512x512` sculpted porcelain mixing table directly into Display P3 RGBA8 bytes (`512*512*4`).
    pub fn render_rgba8(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
    ) -> Result<Vec<u8>, String> {
        let u = self.build_uniform(
            [0.0, 0.0],
            [0.0, 0.0],
            16.0,
            0.5,
            MixingTrayToolMode::SampleOnly,
            &PigmentRecipe::default(),
        );
        queue.write_buffer(&self.uniform_buffer, 0, bytemuck::bytes_of(&u));

        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("mixing_tray_render_rgba8"),
        });
        {
            let mut pass = enc.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("tray_render_rgba8"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.render_pipeline);
            pass.set_bind_group(0, &self.bind_groups[self.read_idx], &[]);
            pass.dispatch_workgroups(MIXING_TRAY_SIZE / 8, MIXING_TRAY_SIZE / 8, 1);
        }
        enc.copy_buffer_to_buffer(
            &self.rgba8_buffer,
            0,
            &self.rgba8_staging,
            0,
            TRAY_RGBA8_BYTES,
        );
        queue.submit(Some(enc.finish()));

        let (tx, rx) = std::sync::mpsc::channel();
        self.rgba8_staging
            .slice(..)
            .map_async(wgpu::MapMode::Read, move |r| {
                let _ = tx.send(r);
            });
        let _ = device.poll(wgpu::PollType::wait_indefinitely());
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
        let out = mapped.to_vec();
        drop(mapped);
        self.rgba8_staging.unmap();
        Ok(out)
    }

    /// Capture the full `512x512` 16-slot ceramic tray GPU state as LZ4-compressed bytes (for `.avpp` & undo).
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
        let _ = device.poll(wgpu::PollType::wait_indefinitely());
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

    /// Restore a previously captured LZ4-compressed ceramic tray snapshot back to GPU.
    pub fn restore_lz4_snapshot(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        lz4_bytes: &[u8],
    ) -> Result<(), String> {
        if lz4_bytes.is_empty() {
            self.clear(device, queue);
            return Ok(());
        }
        let raw = lz4_flex::decompress_size_prepended(lz4_bytes)
            .map_err(|e| format!("mixing tray lz4 decompress failed: {e}"))?;
        if raw.len() as u64 != TRAY_BUFFER_BYTES {
            return Err(format!(
                "mixing tray snapshot size mismatch: got {}, expected {}",
                raw.len(),
                TRAY_BUFFER_BYTES
            ));
        }
        queue.write_buffer(&self.tray_buffers[0], 0, &raw);
        queue.write_buffer(&self.tray_buffers[1], 0, &raw);
        Ok(())
    }
}
