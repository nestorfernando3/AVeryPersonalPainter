//! 3-Level Dirty-Tile Spectral Display P3 Compositor (ADR-0005).
//! Maintains an `Rgba16Float` Linear Display P3 canvas composite texture updated
//! incrementally ONLY for dirty `64x64` tiles.

use bytemuck::{Pod, Zeroable};
use engine_core::{spectral_to_linear_p3_matrix, TILE_SIZE};
use engine_media::{WatercolorMedium, COMMON_WGSL};

use crate::RenderMode;

const COMPOSITE_WGSL: &str = include_str!("shaders/composite_dirty_tiles.wgsl");

#[repr(C)]
#[derive(Copy, Clone, Debug, Pod, Zeroable)]
struct CompositorUniformsGpu {
    canvas_w: u32,
    canvas_h: u32,
    grid_w: u32,
    grid_h: u32,

    gravity: [f32; 2],
    render_mode: u32,
    paper_seed: u32,

    dirty_count: u32,
    _pad0: u32,
    _pad1: u32,
    _pad2: u32,

    p3_r_lo: [f32; 4],
    p3_r_hi: [f32; 4],
    p3_g_lo: [f32; 4],
    p3_g_hi: [f32; 4],
    p3_b_lo: [f32; 4],
    p3_b_hi: [f32; 4],
}

/// Incremental dirty-tile spectral compositor outputting Linear Display P3 `Rgba16Float`.
pub struct SpectralCompositor {
    canvas_width: u32,
    canvas_height: u32,
    composite_texture: wgpu::Texture,
    composite_view: wgpu::TextureView,
    uniform_buffer: wgpu::Buffer,
    bgl: wgpu::BindGroupLayout,
    pipeline: wgpu::ComputePipeline,
    cached_bg: Option<wgpu::BindGroup>,
    cached_key: (u64, usize, usize),
    p3_matrix: [[f32; 8]; 3],
}

impl SpectralCompositor {
    pub fn new(device: &wgpu::Device, canvas_width: u32, canvas_height: u32) -> Self {
        let (composite_texture, composite_view) =
            Self::create_composite_texture(device, canvas_width, canvas_height);

        let uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("compositor_uniform_buffer"),
            size: std::mem::size_of::<CompositorUniformsGpu>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let source = format!("{COMMON_WGSL}\n{COMPOSITE_WGSL}");
        let module = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("composite_dirty_tiles_shader"),
            source: wgpu::ShaderSource::Wgsl(source.into()),
        });

        let bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("compositor_bgl"),
            entries: &[
                bgl_uniform(0),
                bgl_uniform(1),
                bgl_uniform(2),
                bgl_storage_ro(3),
                bgl_storage_ro(4),
                bgl_storage_ro(5),
                bgl_storage_ro(6),
                bgl_storage_ro(7),
                bgl_storage_ro(8),
                bgl_storage_ro(9),
                bgl_storage_ro(10),
                bgl_storage_ro(11),
                bgl_tex2d(12),
                bgl_tex2d(13),
                bgl_sampler(14),
                wgpu::BindGroupLayoutEntry {
                    binding: 15,
                    visibility: wgpu::ShaderStages::COMPUTE,
                    ty: wgpu::BindingType::StorageTexture {
                        access: wgpu::StorageTextureAccess::WriteOnly,
                        format: wgpu::TextureFormat::Rgba16Float,
                        view_dimension: wgpu::TextureViewDimension::D2,
                    },
                    count: None,
                },
            ],
        });

        let pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("compositor_pl"),
            bind_group_layouts: &[Some(&bgl)],
            immediate_size: 0,
        });

        let pipeline = device.create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
            label: Some("composite_dirty_tiles"),
            layout: Some(&pl),
            module: &module,
            entry_point: Some("composite_dirty_tiles"),
            compilation_options: wgpu::PipelineCompilationOptions::default(),
            cache: None,
        });

        Self {
            canvas_width,
            canvas_height,
            composite_texture,
            composite_view,
            uniform_buffer,
            bgl,
            pipeline,
            cached_bg: None,
            cached_key: (0, 0, 0),
            p3_matrix: spectral_to_linear_p3_matrix(),
        }
    }

    fn create_composite_texture(
        device: &wgpu::Device,
        width: u32,
        height: u32,
    ) -> (wgpu::Texture, wgpu::TextureView) {
        let tex = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("canvas_composite_linear_p3"),
            size: wgpu::Extent3d {
                width: width.max(1),
                height: height.max(1),
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba16Float,
            usage: wgpu::TextureUsages::STORAGE_BINDING | wgpu::TextureUsages::TEXTURE_BINDING,
            view_formats: &[],
            texture_binding_view_dimension: None,
        });
        let view = tex.create_view(&wgpu::TextureViewDescriptor::default());
        (tex, view)
    }

    pub fn resize_canvas(&mut self, device: &wgpu::Device, width: u32, height: u32) {
        self.canvas_width = width;
        self.canvas_height = height;
        let (tex, view) = Self::create_composite_texture(device, width, height);
        self.composite_texture = tex;
        self.composite_view = view;
        self.cached_bg = None;
    }

    pub fn composite_view(&self) -> &wgpu::TextureView {
        &self.composite_view
    }

    pub fn vram_bytes(&self) -> u64 {
        // Rgba16Float = 8 bytes/pixel
        (self.canvas_width as u64) * (self.canvas_height as u64) * 8
    }

    /// Incrementally composite ONLY dirty tiles into the Linear Display P3 texture.
    /// Returns the number of tiles dispatched (`0` when completely clean!).
    pub fn composite_dirty(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        medium: &mut WatercolorMedium,
        render_mode: RenderMode,
    ) -> u32 {
        let dirty_count = medium.flush_dirty_tiles_to_gpu(queue);
        if dirty_count == 0 {
            return 0;
        }

        let (cw, ch) = medium.tiles().canvas_dims();
        let (gw, gh) = medium.tiles().grid_dims();
        let params = medium.params();
        let m = self.p3_matrix;

        let u = CompositorUniformsGpu {
            canvas_w: cw,
            canvas_h: ch,
            grid_w: gw,
            grid_h: gh,
            gravity: params.gravity,
            render_mode: render_mode as u32,
            paper_seed: params.paper_seed,
            dirty_count,
            _pad0: 0,
            _pad1: 0,
            _pad2: 0,
            p3_r_lo: [m[0][0], m[0][1], m[0][2], m[0][3]],
            p3_r_hi: [m[0][4], m[0][5], m[0][6], m[0][7]],
            p3_g_lo: [m[1][0], m[1][1], m[1][2], m[1][3]],
            p3_g_hi: [m[1][4], m[1][5], m[1][6], m[1][7]],
            p3_b_lo: [m[2][0], m[2][1], m[2][2], m[2][3]],
            p3_b_hi: [m[2][4], m[2][5], m[2][6], m[2][7]],
        };
        queue.write_buffer(&self.uniform_buffer, 0, bytemuck::bytes_of(&u));

        let key = (
            medium.tiles().pool_generation(),
            medium.tiles().fluid_full.read_idx(),
            medium.tiles().wet_conc_bank0().read_idx(),
        );
        if self.cached_bg.is_none() || self.cached_key != key {
            let slabs = medium.dry_rt_slab_buffers();
            let support = medium.support_gpu();
            let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
                label: Some("compositor_bg"),
                layout: &self.bgl,
                entries: &[
                    wgpu::BindGroupEntry {
                        binding: 0,
                        resource: self.uniform_buffer.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 1,
                        resource: support.uniform_buffer.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 2,
                        resource: medium.pigment_uniform_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 3,
                        resource: medium.tiles().tile_table_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 4,
                        resource: medium.tiles().dirty_tiles_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 5,
                        resource: medium.tiles().fluid_full.read_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 6,
                        resource: medium
                            .tiles()
                            .wet_conc_bank0()
                            .read_buffer()
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 7,
                        resource: medium.tiles().settled_bank0().buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 8,
                        resource: slabs[0].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 9,
                        resource: slabs[1].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 10,
                        resource: slabs[2].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 11,
                        resource: slabs[3].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 12,
                        resource: wgpu::BindingResource::TextureView(&support.height_view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 13,
                        resource: wgpu::BindingResource::TextureView(&support.aux_view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 14,
                        resource: wgpu::BindingResource::Sampler(&support.sampler),
                    },
                    wgpu::BindGroupEntry {
                        binding: 15,
                        resource: wgpu::BindingResource::TextureView(&self.composite_view),
                    },
                ],
            });
            self.cached_bg = Some(bg);
            self.cached_key = key;
        }

        let bg = self.cached_bg.as_ref().unwrap();
        let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
            label: Some("composite_dirty_tiles_pass"),
            timestamp_writes: None,
        });
        pass.set_pipeline(&self.pipeline);
        pass.set_bind_group(0, bg, &[]);
        pass.dispatch_workgroups(TILE_SIZE / 8, TILE_SIZE / 8, dirty_count);

        dirty_count
    }

    pub fn invalidate_bind_group(&mut self) {
        self.cached_bg = None;
    }
}

fn bgl_uniform(binding: u32) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry {
        binding,
        visibility: wgpu::ShaderStages::COMPUTE,
        ty: wgpu::BindingType::Buffer {
            ty: wgpu::BufferBindingType::Uniform,
            has_dynamic_offset: false,
            min_binding_size: None,
        },
        count: None,
    }
}

fn bgl_storage_ro(binding: u32) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry {
        binding,
        visibility: wgpu::ShaderStages::COMPUTE,
        ty: wgpu::BindingType::Buffer {
            ty: wgpu::BufferBindingType::Storage { read_only: true },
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
