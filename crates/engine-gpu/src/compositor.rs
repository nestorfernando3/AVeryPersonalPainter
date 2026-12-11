//! True 3-Level Dirty-Tile Spectral Display P3 Compositor & GPU Layer Merge (ADR-0003/0004/0005).
//! Maintains:
//! - `below_cache_RT` (`Rgba16Float` 5-slice 2D array: `R_lo, R_hi, T_lo, T_hi, aux`) allocated lazily
//! - `above_cache_RT` (`Rgba16Float` 5-slice 2D array) allocated lazily
//! - `composite_texture` (`Rgba16Float` Linear Display P3) updated incrementally ONLY for dirty `64x64` tiles!

use bytemuck::{Pod, Zeroable};
use engine_core::{spectral_to_linear_p3_matrix, LayerBlendMode, TILE_SIZE};
use engine_media::{
    TileChannelFamily, WatercolorMedium, COMMON_WGSL, TILE_FLAG_DRY_RT_NEEDS_INIT, UNALLOCATED_SLOT,
};
use half::f16;

use crate::{EngineError, RenderMode};

const COMPOSITE_WGSL: &str = include_str!("shaders/composite_dirty_tiles.wgsl");
const BAKE_LEVEL_CACHE_WGSL: &str = include_str!("shaders/bake_level_cache.wgsl");
const MERGE_LAYERS_WGSL: &str = include_str!("shaders/merge_layers.wgsl");
const DOWNSAMPLE_MIP_WGSL: &str = r#"
struct MipRectUniform {
    origin_x: u32,
    origin_y: u32,
    width: u32,
    height: u32,
};

@group(0) @binding(0) var src_mip: texture_2d<f32>;
@group(0) @binding(1) var dst_mip: texture_storage_2d<rgba16float, write>;
@group(0) @binding(2) var<uniform> mip_rect: MipRectUniform;

@compute @workgroup_size(8, 8, 1)
fn downsample_composite_mip(@builtin(global_invocation_id) gid: vec3<u32>) {
    if (gid.x >= mip_rect.width || gid.y >= mip_rect.height) {
        return;
    }
    let dst_x = mip_rect.origin_x + gid.x;
    let dst_y = mip_rect.origin_y + gid.y;
    let dst_dims = textureDimensions(dst_mip);
    if (dst_x >= dst_dims.x || dst_y >= dst_dims.y) {
        return;
    }
    let src_dims = textureDimensions(src_mip);
    let max_src = vec2<i32>(i32(src_dims.x) - 1, i32(src_dims.y) - 1);
    let base = vec2<i32>(i32(dst_x * 2u), i32(dst_y * 2u));
    let c00 = textureLoad(src_mip, clamp(base, vec2<i32>(0), max_src), 0);
    let c10 = textureLoad(src_mip, clamp(base + vec2<i32>(1, 0), vec2<i32>(0), max_src), 0);
    let c01 = textureLoad(src_mip, clamp(base + vec2<i32>(0, 1), vec2<i32>(0), max_src), 0);
    let c11 = textureLoad(src_mip, clamp(base + vec2<i32>(1, 1), vec2<i32>(0), max_src), 0);
    textureStore(dst_mip, vec2<i32>(i32(dst_x), i32(dst_y)), 0.25 * (c00 + c10 + c01 + c11));
}
"#;

const LEVEL_CACHE_SLICES: u32 = 5;
const MAX_COMPOSITE_MIPS: u32 = 6;
const MIP_RECT_STRIDE: usize = 256;

#[repr(C)]
#[derive(Copy, Clone, Debug, Pod, Zeroable)]
struct MipRectUniformGpu {
    origin_x: u32,
    origin_y: u32,
    width: u32,
    height: u32,
}

type PreviewBgKey = (u64, usize, usize, usize, usize, [usize; 4]);

struct StandalonePreviewScratch {
    width: u32,
    height: u32,
    padded_bpr: u32,
    uniform_buf: wgpu::Buffer,
    out_tex: wgpu::Texture,
    out_view: wgpu::TextureView,
    staging: wgpu::Buffer,
    cached_bgs: Vec<(PreviewBgKey, wgpu::BindGroup)>,
}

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
    has_below: u32,
    has_above: u32,
    active_blend_mode: u32,

    active_opacity: f32,
    _pad1: f32,
    _pad2: f32,
    _pad3: f32,

    p3_r_lo: [f32; 4],
    p3_r_hi: [f32; 4],
    p3_g_lo: [f32; 4],
    p3_g_hi: [f32; 4],
    p3_b_lo: [f32; 4],
    p3_b_hi: [f32; 4],
}

#[repr(C)]
#[derive(Copy, Clone, Debug, Pod, Zeroable)]
struct LevelCacheUniformsGpu {
    canvas_w: u32,
    canvas_h: u32,
    grid_w: u32,
    grid_h: u32,

    has_prev: u32,
    blend_mode: u32,
    _pad1: u32,
    _pad2: u32,

    layer_opacity: f32,
    _pad3: f32,
    _pad4: f32,
    _pad5: f32,
}

#[repr(C)]
#[derive(Copy, Clone, Debug, Pod, Zeroable)]
struct MergeUniformsGpu {
    tile_count: u32,
    top_blend_mode: u32,
    _pad1: u32,
    _pad2: u32,
    top_opacity: f32,
    _pad3: f32,
    _pad4: f32,
    _pad5: f32,
}

struct LevelCacheTexture {
    _texture: wgpu::Texture,
    view: wgpu::TextureView,
    vram_bytes: u64,
}

impl LevelCacheTexture {
    fn new(device: &wgpu::Device, label: &'static str, width: u32, height: u32) -> Self {
        let w = width.max(1);
        let h = height.max(1);
        let texture = device.create_texture(&wgpu::TextureDescriptor {
            label: Some(label),
            size: wgpu::Extent3d {
                width: w,
                height: h,
                depth_or_array_layers: LEVEL_CACHE_SLICES,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba16Float,
            usage: wgpu::TextureUsages::STORAGE_BINDING | wgpu::TextureUsages::TEXTURE_BINDING,
            view_formats: &[],
            texture_binding_view_dimension: Some(wgpu::TextureViewDimension::D2Array),
        });
        let view = texture.create_view(&wgpu::TextureViewDescriptor {
            dimension: Some(wgpu::TextureViewDimension::D2Array),
            ..Default::default()
        });
        let vram_bytes = (w as u64) * (h as u64) * (LEVEL_CACHE_SLICES as u64) * 8;
        Self {
            _texture: texture,
            view,
            vram_bytes,
        }
    }
}

type CompCacheKey = (u64, u64, usize, usize, [usize; 4], u64);

/// Incremental 3-level dirty-tile spectral compositor outputting Linear Display P3 `Rgba16Float`
/// with a GPU-generated mipmap pyramid (`<= 6` levels) for zero-moiré trilinear viewport sampling.
pub struct SpectralCompositor {
    canvas_width: u32,
    canvas_height: u32,
    composite_texture: wgpu::Texture,
    composite_mip_count: u32,
    composite_full_view: wgpu::TextureView,
    composite_mip_views: Vec<wgpu::TextureView>,

    downsample_bgl: wgpu::BindGroupLayout,
    downsample_pipeline: wgpu::ComputePipeline,
    downsample_rect_buffer: wgpu::Buffer,
    downsample_bgs: Vec<wgpu::BindGroup>,
    mipmaps_dirty: bool,
    mip_dirty_rect: Option<[u32; 4]>,
    mipmap_regen_count: u64,

    below_cache: Option<LevelCacheTexture>,
    above_cache: Option<LevelCacheTexture>,
    dummy_cache: LevelCacheTexture,
    has_below: bool,
    has_above: bool,
    cache_generation: u64,

    uniform_buffer: wgpu::Buffer,
    bgl: wgpu::BindGroupLayout,
    pipeline: wgpu::ComputePipeline,
    cached_bgs: Vec<(CompCacheKey, wgpu::BindGroup)>,
    preview_scratch: std::cell::RefCell<Option<StandalonePreviewScratch>>,

    level_cache_uniform_buffer: wgpu::Buffer,
    level_cache_bgl: wgpu::BindGroupLayout,
    level_cache_pipeline: wgpu::ComputePipeline,

    merge_uniform_buffer: wgpu::Buffer,
    merge_tiles_buffer: wgpu::Buffer,
    merge_tiles_capacity: usize,
    merge_bgl: wgpu::BindGroupLayout,
    merge_pipeline: wgpu::ComputePipeline,

    p3_matrix: [[f32; 8]; 3],
}

impl SpectralCompositor {
    pub fn new(device: &wgpu::Device, canvas_width: u32, canvas_height: u32) -> Self {
        let downsample_bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("composite_downsample_bgl"),
            entries: &[
                wgpu::BindGroupLayoutEntry {
                    binding: 0,
                    visibility: wgpu::ShaderStages::COMPUTE,
                    ty: wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Float { filterable: false },
                        view_dimension: wgpu::TextureViewDimension::D2,
                        multisampled: false,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 1,
                    visibility: wgpu::ShaderStages::COMPUTE,
                    ty: wgpu::BindingType::StorageTexture {
                        access: wgpu::StorageTextureAccess::WriteOnly,
                        format: wgpu::TextureFormat::Rgba16Float,
                        view_dimension: wgpu::TextureViewDimension::D2,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 2,
                    visibility: wgpu::ShaderStages::COMPUTE,
                    ty: wgpu::BindingType::Buffer {
                        ty: wgpu::BufferBindingType::Uniform,
                        has_dynamic_offset: true,
                        min_binding_size: std::num::NonZeroU64::new(std::mem::size_of::<
                            MipRectUniformGpu,
                        >()
                            as u64),
                    },
                    count: None,
                },
            ],
        });
        let downsample_rect_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("composite_downsample_rect_uniform"),
            size: (MAX_COMPOSITE_MIPS as usize * MIP_RECT_STRIDE) as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let downsample_pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("composite_downsample_pl"),
            bind_group_layouts: &[Some(&downsample_bgl)],
            immediate_size: 0,
        });
        let downsample_module = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("downsample_composite_mip_shader"),
            source: wgpu::ShaderSource::Wgsl(DOWNSAMPLE_MIP_WGSL.into()),
        });
        let downsample_pipeline =
            device.create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
                label: Some("downsample_composite_mip"),
                layout: Some(&downsample_pl),
                module: &downsample_module,
                entry_point: Some("downsample_composite_mip"),
                compilation_options: wgpu::PipelineCompilationOptions::default(),
                cache: None,
            });

        let (
            composite_texture,
            composite_mip_count,
            composite_full_view,
            composite_mip_views,
            downsample_bgs,
        ) = Self::create_mipmapped_composite(
            device,
            &downsample_bgl,
            &downsample_rect_buffer,
            canvas_width,
            canvas_height,
        );
        let dummy_cache = LevelCacheTexture::new(device, "dummy_level_cache_rt", 1, 1);

        let uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("compositor_uniform_buffer"),
            size: std::mem::size_of::<CompositorUniformsGpu>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let comp_source = format!("{COMMON_WGSL}\n{COMPOSITE_WGSL}");
        let comp_module = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("composite_dirty_tiles_shader"),
            source: wgpu::ShaderSource::Wgsl(comp_source.into()),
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
                bgl_storage_ro(12),
                bgl_storage_ro(13),
                bgl_storage_ro(14),
                bgl_storage_ro(15),
                bgl_storage_ro(16),
                bgl_storage_ro(17),
                bgl_storage_ro(18),
                bgl_tex2d(19),
                bgl_tex2d(20),
                bgl_sampler(21),
                bgl_tex2d_array(22),
                bgl_tex2d_array(23),
                wgpu::BindGroupLayoutEntry {
                    binding: 24,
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
            module: &comp_module,
            entry_point: Some("composite_dirty_tiles"),
            compilation_options: wgpu::PipelineCompilationOptions::default(),
            cache: None,
        });

        // --- 3-Level Spectral Cache Builder Pipeline ---
        let level_cache_uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("level_cache_uniform_buffer"),
            size: std::mem::size_of::<LevelCacheUniformsGpu>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let lc_source = format!("{COMMON_WGSL}\n{BAKE_LEVEL_CACHE_WGSL}");
        let lc_module = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("bake_level_cache_shader"),
            source: wgpu::ShaderSource::Wgsl(lc_source.into()),
        });
        let level_cache_bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("level_cache_bgl"),
            entries: &[
                bgl_uniform(0),
                bgl_uniform(1),
                bgl_storage_ro(2),
                bgl_storage_ro(3),
                bgl_storage_ro(4),
                bgl_storage_ro(5),
                bgl_storage_ro(6),
                bgl_storage_ro(7),
                bgl_storage_ro(8),
                bgl_storage_ro(9),
                bgl_storage_ro(10),
                bgl_storage_ro(11),
                bgl_storage_ro(12),
                bgl_storage_ro(13),
                bgl_storage_ro(14),
                bgl_storage_ro(15),
                bgl_storage_ro(16),
                bgl_tex2d_array(17),
                wgpu::BindGroupLayoutEntry {
                    binding: 18,
                    visibility: wgpu::ShaderStages::COMPUTE,
                    ty: wgpu::BindingType::StorageTexture {
                        access: wgpu::StorageTextureAccess::WriteOnly,
                        format: wgpu::TextureFormat::Rgba16Float,
                        view_dimension: wgpu::TextureViewDimension::D2Array,
                    },
                    count: None,
                },
            ],
        });
        let lc_pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("level_cache_pl"),
            bind_group_layouts: &[Some(&level_cache_bgl)],
            immediate_size: 0,
        });
        let level_cache_pipeline =
            device.create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
                label: Some("bake_level_cache"),
                layout: Some(&lc_pl),
                module: &lc_module,
                entry_point: Some("bake_level_cache"),
                compilation_options: wgpu::PipelineCompilationOptions::default(),
                cache: None,
            });

        // --- GPU Layer Merge Down Pipeline ---
        let merge_uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("merge_layers_uniform"),
            size: std::mem::size_of::<MergeUniformsGpu>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let merge_tiles_capacity = 4096usize;
        let merge_tiles_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("merge_layers_tiles"),
            size: (merge_tiles_capacity * std::mem::size_of::<u32>()) as u64,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let merge_source = format!("{COMMON_WGSL}\n{MERGE_LAYERS_WGSL}");
        let merge_module = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("merge_layers_shader"),
            source: wgpu::ShaderSource::Wgsl(merge_source.into()),
        });
        let merge_bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("merge_layers_bgl"),
            entries: &[
                bgl_uniform(0),
                bgl_storage_ro(1),
                bgl_storage_ro(2),
                bgl_storage_ro(3),
                bgl_storage_rw(4),
                bgl_storage_rw(5),
                bgl_storage_rw(6),
                bgl_storage_rw(7),
                bgl_storage_ro(8),
                bgl_storage_ro(9),
                bgl_storage_ro(10),
                bgl_storage_ro(11),
                bgl_storage_rw(12),
                bgl_storage_ro(13),
            ],
        });
        let merge_pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("merge_layers_pl"),
            bind_group_layouts: &[Some(&merge_bgl)],
            immediate_size: 0,
        });
        let merge_pipeline = device.create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
            label: Some("merge_layer_tiles"),
            layout: Some(&merge_pl),
            module: &merge_module,
            entry_point: Some("merge_layer_tiles"),
            compilation_options: wgpu::PipelineCompilationOptions::default(),
            cache: None,
        });

        Self {
            canvas_width,
            canvas_height,
            composite_texture,
            composite_mip_count,
            composite_full_view,
            composite_mip_views,
            downsample_bgl,
            downsample_pipeline,
            downsample_rect_buffer,
            downsample_bgs,
            mipmaps_dirty: true,
            mip_dirty_rect: None,
            mipmap_regen_count: 0,
            below_cache: None,
            above_cache: None,
            dummy_cache,
            has_below: false,
            has_above: false,
            cache_generation: 1,
            uniform_buffer,
            bgl,
            pipeline,
            cached_bgs: Vec::with_capacity(8),
            preview_scratch: std::cell::RefCell::new(None),
            level_cache_uniform_buffer,
            level_cache_bgl,
            level_cache_pipeline,
            merge_uniform_buffer,
            merge_tiles_buffer,
            merge_tiles_capacity,
            merge_bgl,
            merge_pipeline,
            p3_matrix: spectral_to_linear_p3_matrix(),
        }
    }

    fn max_mips(width: u32, height: u32) -> u32 {
        let max_dim = width.max(height).max(1);
        (u32::BITS - max_dim.leading_zeros()).clamp(1, MAX_COMPOSITE_MIPS)
    }

    fn create_mipmapped_composite(
        device: &wgpu::Device,
        downsample_bgl: &wgpu::BindGroupLayout,
        downsample_rect_buffer: &wgpu::Buffer,
        width: u32,
        height: u32,
    ) -> (
        wgpu::Texture,
        u32,
        wgpu::TextureView,
        Vec<wgpu::TextureView>,
        Vec<wgpu::BindGroup>,
    ) {
        let w = width.max(1);
        let h = height.max(1);
        let mip_count = Self::max_mips(w, h);
        let tex = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("canvas_composite_linear_p3"),
            size: wgpu::Extent3d {
                width: w,
                height: h,
                depth_or_array_layers: 1,
            },
            mip_level_count: mip_count,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba16Float,
            usage: wgpu::TextureUsages::STORAGE_BINDING
                | wgpu::TextureUsages::TEXTURE_BINDING
                | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
            texture_binding_view_dimension: None,
        });
        let full_view = tex.create_view(&wgpu::TextureViewDescriptor {
            label: Some("canvas_composite_full_mips_view"),
            base_mip_level: 0,
            mip_level_count: None,
            ..Default::default()
        });
        let mip_views: Vec<wgpu::TextureView> = (0..mip_count)
            .map(|lvl| {
                tex.create_view(&wgpu::TextureViewDescriptor {
                    label: Some("canvas_composite_single_mip_view"),
                    base_mip_level: lvl,
                    mip_level_count: Some(1),
                    ..Default::default()
                })
            })
            .collect();
        let downsample_bgs: Vec<wgpu::BindGroup> = (1..mip_count)
            .map(|lvl| {
                device.create_bind_group(&wgpu::BindGroupDescriptor {
                    label: Some("composite_downsample_bg"),
                    layout: downsample_bgl,
                    entries: &[
                        wgpu::BindGroupEntry {
                            binding: 0,
                            resource: wgpu::BindingResource::TextureView(
                                &mip_views[(lvl - 1) as usize],
                            ),
                        },
                        wgpu::BindGroupEntry {
                            binding: 1,
                            resource: wgpu::BindingResource::TextureView(&mip_views[lvl as usize]),
                        },
                        wgpu::BindGroupEntry {
                            binding: 2,
                            resource: wgpu::BindingResource::Buffer(wgpu::BufferBinding {
                                buffer: downsample_rect_buffer,
                                offset: 0,
                                size: std::num::NonZeroU64::new(
                                    std::mem::size_of::<MipRectUniformGpu>() as u64,
                                ),
                            }),
                        },
                    ],
                })
            })
            .collect();
        (tex, mip_count, full_view, mip_views, downsample_bgs)
    }

    fn create_single_mip_texture(
        device: &wgpu::Device,
        width: u32,
        height: u32,
    ) -> (wgpu::Texture, wgpu::TextureView) {
        let tex = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("preview_composite_linear_p3"),
            size: wgpu::Extent3d {
                width: width.max(1),
                height: height.max(1),
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba16Float,
            usage: wgpu::TextureUsages::STORAGE_BINDING
                | wgpu::TextureUsages::TEXTURE_BINDING
                | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
            texture_binding_view_dimension: None,
        });
        let view = tex.create_view(&wgpu::TextureViewDescriptor::default());
        (tex, view)
    }

    pub fn resize_canvas(&mut self, device: &wgpu::Device, width: u32, height: u32) {
        self.canvas_width = width;
        self.canvas_height = height;
        let (tex, mip_count, full_view, mip_views, downsample_bgs) =
            Self::create_mipmapped_composite(
                device,
                &self.downsample_bgl,
                &self.downsample_rect_buffer,
                width,
                height,
            );
        self.composite_texture = tex;
        self.composite_mip_count = mip_count;
        self.composite_full_view = full_view;
        self.composite_mip_views = mip_views;
        self.downsample_bgs = downsample_bgs;
        self.mipmaps_dirty = true;
        self.mip_dirty_rect = None;
        self.below_cache = None;
        self.above_cache = None;
        self.has_below = false;
        self.has_above = false;
        self.cache_generation = self.cache_generation.wrapping_add(1);
        self.cached_bgs.clear();
    }

    pub fn composite_view(&self) -> &wgpu::TextureView {
        &self.composite_full_view
    }

    pub fn composite_mip_count(&self) -> u32 {
        self.composite_mip_count
    }

    /// Whether mip levels `1..composite_mip_count` are stale relative to mip 0.
    #[cfg(test)]
    pub fn mipmaps_dirty(&self) -> bool {
        self.mipmaps_dirty
    }

    /// Total number of lazy GPU mipmap regeneration batches encoded (diagnostics/testing).
    #[cfg(test)]
    pub fn mipmap_regen_count(&self) -> u64 {
        self.mipmap_regen_count
    }

    /// Regenerate mip levels `1..composite_mip_count` strictly over the accumulated dirty tile
    /// bounding region when `mipmaps_dirty` is true (or full canvas after resize).
    /// Returns `true` if GPU downsample passes were encoded into `encoder`.
    pub fn ensure_mipmaps_fresh(
        &mut self,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
    ) -> bool {
        if !self.mipmaps_dirty || self.composite_mip_count <= 1 {
            return false;
        }
        let [px0, py0, px1, py1] =
            self.mip_dirty_rect
                .unwrap_or([0, 0, self.canvas_width, self.canvas_height]);
        if px1 <= px0 || py1 <= py0 {
            self.mipmaps_dirty = false;
            self.mip_dirty_rect = None;
            return false;
        }

        let mip_passes = (self.composite_mip_count - 1) as usize;
        let mut rect_buf = [0u8; MAX_COMPOSITE_MIPS as usize * MIP_RECT_STRIDE];
        let mut rects = [MipRectUniformGpu::zeroed(); MAX_COMPOSITE_MIPS as usize];
        for lvl in 1..self.composite_mip_count {
            let dst_w = (self.canvas_width >> lvl).max(1);
            let dst_h = (self.canvas_height >> lvl).max(1);
            let shift = 1u32 << lvl;
            let x0 = (px0 >> lvl).min(dst_w.saturating_sub(1));
            let y0 = (py0 >> lvl).min(dst_h.saturating_sub(1));
            let x1 = px1.div_ceil(shift).min(dst_w).max(x0 + 1);
            let y1 = py1.div_ceil(shift).min(dst_h).max(y0 + 1);
            let r = MipRectUniformGpu {
                origin_x: x0,
                origin_y: y0,
                width: x1 - x0,
                height: y1 - y0,
            };
            let idx = (lvl - 1) as usize;
            rects[idx] = r;
            let start = idx * MIP_RECT_STRIDE;
            let bytes = bytemuck::bytes_of(&r);
            rect_buf[start..start + bytes.len()].copy_from_slice(bytes);
        }
        queue.write_buffer(
            &self.downsample_rect_buffer,
            0,
            &rect_buf[..mip_passes * MIP_RECT_STRIDE],
        );

        for lvl in 1..self.composite_mip_count {
            let idx = (lvl - 1) as usize;
            let r = rects[idx];
            let dyn_offset = (idx * MIP_RECT_STRIDE) as u32;
            let mut mip_pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("downsample_composite_mip_pass"),
                timestamp_writes: None,
            });
            mip_pass.set_pipeline(&self.downsample_pipeline);
            mip_pass.set_bind_group(0, &self.downsample_bgs[idx], &[dyn_offset]);
            mip_pass.dispatch_workgroups(r.width.div_ceil(8), r.height.div_ceil(8), 1);
        }
        self.mipmaps_dirty = false;
        self.mip_dirty_rect = None;
        self.mipmap_regen_count = self.mipmap_regen_count.wrapping_add(1);
        true
    }

    pub fn vram_bytes(&self) -> u64 {
        let mut bytes = 0u64;
        for lvl in 0..self.composite_mip_count {
            let mw = (self.canvas_width >> lvl).max(1) as u64;
            let mh = (self.canvas_height >> lvl).max(1) as u64;
            bytes += mw * mh * 8;
        }
        if let Some(b) = self.below_cache.as_ref() {
            bytes += b.vram_bytes;
        }
        if let Some(a) = self.above_cache.as_ref() {
            bytes += a.vram_bytes;
        }
        bytes
    }

    /// Rebuild `below_cache_RT` and `above_cache_RT` whenever layer stack, selection,
    /// visibility, opacity, blend mode, merge, or undo changes (NEVER during active brush strokes!).
    pub fn rebuild_level_caches(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        below_layers: &[(&WatercolorMedium, f32, LayerBlendMode)],
        above_layers: &[(&WatercolorMedium, f32, LayerBlendMode)],
    ) {
        let visible_below: Vec<(&WatercolorMedium, f32, LayerBlendMode)> = below_layers
            .iter()
            .copied()
            .filter(|&(_, op, _)| op > 0.001)
            .collect();
        let visible_above: Vec<(&WatercolorMedium, f32, LayerBlendMode)> = above_layers
            .iter()
            .copied()
            .filter(|&(_, op, _)| op > 0.001)
            .collect();

        if visible_below.is_empty() {
            self.below_cache = None;
            self.has_below = false;
        } else {
            if self.below_cache.is_none() {
                self.below_cache = Some(LevelCacheTexture::new(
                    device,
                    "below_cache_rt",
                    self.canvas_width,
                    self.canvas_height,
                ));
            }
            let target = self.below_cache.as_ref().unwrap();
            self.bake_stack_into_cache(device, queue, &visible_below, target);
            self.has_below = true;
        }

        if visible_above.is_empty() {
            self.above_cache = None;
            self.has_above = false;
        } else {
            if self.above_cache.is_none() {
                self.above_cache = Some(LevelCacheTexture::new(
                    device,
                    "above_cache_rt",
                    self.canvas_width,
                    self.canvas_height,
                ));
            }
            let target = self.above_cache.as_ref().unwrap();
            self.bake_stack_into_cache(device, queue, &visible_above, target);
            self.has_above = true;
        }

        self.cache_generation = self.cache_generation.wrapping_add(1);
        self.cached_bgs.clear();
    }

    fn bake_stack_into_cache(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        layers: &[(&WatercolorMedium, f32, LayerBlendMode)],
        final_target: &LevelCacheTexture,
    ) {
        if layers.is_empty() {
            return;
        }
        let n = layers.len();
        let scratch = if n > 1 {
            Some(LevelCacheTexture::new(
                device,
                "level_cache_scratch_rt",
                self.canvas_width,
                self.canvas_height,
            ))
        } else {
            None
        };

        let wg_x = self.canvas_width.div_ceil(8);
        let wg_y = self.canvas_height.div_ceil(8);

        // Choose starting target parity so the final pass (`i == n - 1`) ALWAYS writes to `final_target`!
        for (i, &(medium, opacity, blend_mode)) in layers.iter().enumerate() {
            let (gw, gh) = medium.tiles().grid_dims();
            let u = LevelCacheUniformsGpu {
                canvas_w: self.canvas_width,
                canvas_h: self.canvas_height,
                grid_w: gw,
                grid_h: gh,
                has_prev: u32::from(i > 0),
                blend_mode: blend_mode as u32,
                _pad1: 0,
                _pad2: 0,
                layer_opacity: opacity.clamp(0.0, 1.0),
                _pad3: 0.0,
                _pad4: 0.0,
                _pad5: 0.0,
            };
            queue.write_buffer(&self.level_cache_uniform_buffer, 0, bytemuck::bytes_of(&u));

            let write_to_final = (n - 1 - i).is_multiple_of(2);
            let (prev_view, dst_view) = if let Some(sc) = scratch.as_ref() {
                if write_to_final {
                    (
                        if i == 0 {
                            &self.dummy_cache.view
                        } else {
                            &sc.view
                        },
                        &final_target.view,
                    )
                } else {
                    (
                        if i == 0 {
                            &self.dummy_cache.view
                        } else {
                            &final_target.view
                        },
                        &sc.view,
                    )
                }
            } else {
                (&self.dummy_cache.view, &final_target.view)
            };

            let slabs = medium.dry_rt_slab_buffers();
            let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
                label: Some("level_cache_bg"),
                layout: &self.level_cache_bgl,
                entries: &[
                    wgpu::BindGroupEntry {
                        binding: 0,
                        resource: self.level_cache_uniform_buffer.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 1,
                        resource: medium.pigment_uniform_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 2,
                        resource: medium.tiles().tile_table_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 3,
                        resource: medium.tiles().fluid_full_read_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 4,
                        resource: medium.tiles().wet_conc_read_buffer(0).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 5,
                        resource: medium.tiles().wet_conc_read_buffer(1).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 6,
                        resource: medium.tiles().wet_conc_read_buffer(2).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 7,
                        resource: medium.tiles().wet_conc_read_buffer(3).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 8,
                        resource: medium.tiles().settled_buffer(0).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 9,
                        resource: medium.tiles().settled_buffer(1).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 10,
                        resource: medium.tiles().settled_buffer(2).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 11,
                        resource: medium.tiles().settled_buffer(3).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 12,
                        resource: slabs[0].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 13,
                        resource: slabs[1].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 14,
                        resource: slabs[2].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 15,
                        resource: slabs[3].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 16,
                        resource: medium.tiles().graphite_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 17,
                        resource: wgpu::BindingResource::TextureView(prev_view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 18,
                        resource: wgpu::BindingResource::TextureView(dst_view),
                    },
                ],
            });

            let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("bake_level_cache_pass"),
            });
            {
                let mut pass = enc.begin_compute_pass(&wgpu::ComputePassDescriptor {
                    label: Some("bake_level_cache"),
                    timestamp_writes: None,
                });
                pass.set_pipeline(&self.level_cache_pipeline);
                pass.set_bind_group(0, &bg, &[]);
                pass.dispatch_workgroups(wg_x, wg_y, 1);
            }
            queue.submit(Some(enc.finish()));
        }
    }

    /// Incrementally composite ONLY dirty tiles of `active_medium` between `below_cache_RT`
    /// and `above_cache_RT` into mip 0 of the Linear Display P3 `Rgba16Float` texture, marking
    /// the mipmap pyramid dirty for lazy regeneration when the viewport actually minifies!
    #[allow(clippy::too_many_arguments)]
    pub fn composite_dirty(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        active_medium: &mut WatercolorMedium,
        active_layer_id: u64,
        active_opacity: f32,
        active_blend_mode: LayerBlendMode,
        render_mode: RenderMode,
    ) -> u32 {
        let (dirty_count, dirty_bounds) = active_medium.flush_dirty_tiles_to_gpu_with_bounds(queue);
        if dirty_count == 0 {
            return 0;
        }

        let (cw, ch) = active_medium.tiles().canvas_dims();
        let (gw, gh) = active_medium.tiles().grid_dims();
        let params = active_medium.params();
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
            has_below: u32::from(self.has_below),
            has_above: u32::from(self.has_above),
            active_blend_mode: active_blend_mode as u32,
            active_opacity: active_opacity.clamp(0.0, 1.0),
            _pad1: 0.0,
            _pad2: 0.0,
            _pad3: 0.0,
            p3_r_lo: [m[0][0], m[0][1], m[0][2], m[0][3]],
            p3_r_hi: [m[0][4], m[0][5], m[0][6], m[0][7]],
            p3_g_lo: [m[1][0], m[1][1], m[1][2], m[1][3]],
            p3_g_hi: [m[1][4], m[1][5], m[1][6], m[1][7]],
            p3_b_lo: [m[2][0], m[2][1], m[2][2], m[2][3]],
            p3_b_hi: [m[2][4], m[2][5], m[2][6], m[2][7]],
        };
        queue.write_buffer(&self.uniform_buffer, 0, bytemuck::bytes_of(&u));

        let (pool_gen, fh_idx, ff_idx, wc_idxs) = active_medium.tiles().pool_state_key();
        let key = (
            active_layer_id,
            pool_gen,
            fh_idx,
            ff_idx,
            wc_idxs,
            self.cache_generation,
        );
        let bg_idx = if let Some(pos) = self.cached_bgs.iter().position(|(k, _)| *k == key) {
            pos
        } else {
            let slabs = active_medium.dry_rt_slab_buffers();
            let support = active_medium.support_gpu();
            let below_view = self
                .below_cache
                .as_ref()
                .map(|c| &c.view)
                .unwrap_or(&self.dummy_cache.view);
            let above_view = self
                .above_cache
                .as_ref()
                .map(|c| &c.view)
                .unwrap_or(&self.dummy_cache.view);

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
                        resource: active_medium.pigment_uniform_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 3,
                        resource: active_medium
                            .tiles()
                            .tile_table_buffer()
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 4,
                        resource: active_medium
                            .tiles()
                            .dirty_tiles_buffer()
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 5,
                        resource: active_medium
                            .tiles()
                            .fluid_full_read_buffer()
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 6,
                        resource: active_medium
                            .tiles()
                            .wet_conc_read_buffer(0)
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 7,
                        resource: active_medium
                            .tiles()
                            .wet_conc_read_buffer(1)
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 8,
                        resource: active_medium
                            .tiles()
                            .wet_conc_read_buffer(2)
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 9,
                        resource: active_medium
                            .tiles()
                            .wet_conc_read_buffer(3)
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 10,
                        resource: active_medium.tiles().settled_buffer(0).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 11,
                        resource: active_medium.tiles().settled_buffer(1).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 12,
                        resource: active_medium.tiles().settled_buffer(2).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 13,
                        resource: active_medium.tiles().settled_buffer(3).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 14,
                        resource: slabs[0].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 15,
                        resource: slabs[1].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 16,
                        resource: slabs[2].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 17,
                        resource: slabs[3].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 18,
                        resource: active_medium.tiles().graphite_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 19,
                        resource: wgpu::BindingResource::TextureView(&support.height_view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 20,
                        resource: wgpu::BindingResource::TextureView(&support.aux_view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 21,
                        resource: wgpu::BindingResource::Sampler(&support.sampler),
                    },
                    wgpu::BindGroupEntry {
                        binding: 22,
                        resource: wgpu::BindingResource::TextureView(below_view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 23,
                        resource: wgpu::BindingResource::TextureView(above_view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 24,
                        resource: wgpu::BindingResource::TextureView(&self.composite_mip_views[0]),
                    },
                ],
            });
            if self.cached_bgs.len() >= 8 {
                self.cached_bgs.remove(0);
            }
            self.cached_bgs.push((key, bg));
            self.cached_bgs.len() - 1
        };

        let bg = &self.cached_bgs[bg_idx].1;
        {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("composite_dirty_tiles_pass"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.pipeline);
            pass.set_bind_group(0, bg, &[]);
            pass.dispatch_workgroups(TILE_SIZE / 8, TILE_SIZE / 8, dirty_count);
        }

        // Accumulate dirty pixel bounding box for incremental mipmap downsampling!
        if self.mipmaps_dirty {
            if let Some(prev) = self.mip_dirty_rect.as_mut() {
                prev[0] = prev[0].min(dirty_bounds[0]);
                prev[1] = prev[1].min(dirty_bounds[1]);
                prev[2] = prev[2].max(dirty_bounds[2]);
                prev[3] = prev[3].max(dirty_bounds[3]);
            }
        } else {
            self.mipmaps_dirty = true;
            self.mip_dirty_rect = Some(dirty_bounds);
        }

        dirty_count
    }

    /// Merge consolidated dry `top` layer onto `bottom` layer via spectral blend mode scaled by
    /// `top_opacity`, plus merge their insoluble graphite `RG16F` channels!
    pub fn merge_layer_down_gpu(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        bottom: &mut WatercolorMedium,
        top: &WatercolorMedium,
        top_opacity: f32,
        top_blend_mode: LayerBlendMode,
    ) {
        let mut tiles_to_merge: Vec<u32> = Vec::new();
        let mut dry_init_tiles: Vec<u32> = Vec::new();

        let mut alloc_enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("merge_layer_alloc"),
        });
        for (idx, top_e) in top.tiles().entries().iter().enumerate() {
            let ti = idx as u32;
            let top_has_dry = top_e.dry_rt_slot != UNALLOCATED_SLOT
                && (top_e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0;
            let top_has_g = top_e.graphite_slot != UNALLOCATED_SLOT;
            if !top_has_dry && !top_has_g {
                continue;
            }
            if top_has_dry {
                bottom.tiles_mut().ensure_channel_family(
                    ti,
                    TileChannelFamily::DryRt,
                    device,
                    &mut alloc_enc,
                );
                dry_init_tiles.push(ti);
            }
            if top_has_g {
                bottom
                    .tiles_mut()
                    .ensure_graphite_tile(ti, device, &mut alloc_enc);
            }
            tiles_to_merge.push(ti);
        }
        queue.submit(Some(alloc_enc.finish()));

        if tiles_to_merge.is_empty() {
            return;
        }

        bottom.tiles_mut().sync_gpu_metadata(queue);
        if tiles_to_merge.len() > self.merge_tiles_capacity {
            let cap = tiles_to_merge.len().next_power_of_two().max(4096);
            self.merge_tiles_buffer = device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("merge_layers_tiles"),
                size: (cap * std::mem::size_of::<u32>()) as u64,
                usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
                mapped_at_creation: false,
            });
            self.merge_tiles_capacity = cap;
        }

        let u = MergeUniformsGpu {
            tile_count: tiles_to_merge.len() as u32,
            top_blend_mode: top_blend_mode as u32,
            _pad1: 0,
            _pad2: 0,
            top_opacity: top_opacity.clamp(0.0, 1.0),
            _pad3: 0.0,
            _pad4: 0.0,
            _pad5: 0.0,
        };
        queue.write_buffer(&self.merge_uniform_buffer, 0, bytemuck::bytes_of(&u));
        queue.write_buffer(
            &self.merge_tiles_buffer,
            0,
            bytemuck::cast_slice(&tiles_to_merge),
        );

        let bot_slabs = bottom.dry_rt_slab_buffers();
        let top_slabs = top.dry_rt_slab_buffers();
        let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("merge_layers_bg"),
            layout: &self.merge_bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: self.merge_uniform_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: self.merge_tiles_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: bottom.tiles().tile_table_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 3,
                    resource: top.tiles().tile_table_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 4,
                    resource: bot_slabs[0].as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 5,
                    resource: bot_slabs[1].as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 6,
                    resource: bot_slabs[2].as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 7,
                    resource: bot_slabs[3].as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 8,
                    resource: top_slabs[0].as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 9,
                    resource: top_slabs[1].as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 10,
                    resource: top_slabs[2].as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 11,
                    resource: top_slabs[3].as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 12,
                    resource: bottom.tiles().graphite_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 13,
                    resource: top.tiles().graphite_buffer().as_entire_binding(),
                },
            ],
        });

        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("merge_layer_tiles"),
        });
        {
            let mut pass = enc.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("merge_layer_tiles"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.merge_pipeline);
            pass.set_bind_group(0, &bg, &[]);
            pass.dispatch_workgroups(TILE_SIZE / 8, TILE_SIZE / 8, tiles_to_merge.len() as u32);
        }
        queue.submit(Some(enc.finish()));

        bottom.tiles_mut().mark_dry_rt_initialized(&dry_init_tiles);
        for &ti in &tiles_to_merge {
            bottom.tiles_mut().mark_tile_dirty(ti);
        }
        bottom.tiles_mut().sync_gpu_metadata(queue);
        self.cached_bgs.clear();
    }

    /// Read back the full-resolution Linear Display P3 `Rgba16Float` composite texture as `Vec<f32>`
    /// (`canvas_width * canvas_height * 4` linear Display P3 floats) for 8/16-bit PNG & JPEG export!
    /// Map the composite `Rgba16Float` GPU texture into CPU-readable memory and pass `(width,
    /// height, padded_bytes_per_row, mapped_bytes)` directly to `f`, avoiding intermediate `Vec<f32>`
    /// copies during 4K export.
    pub fn with_composite_f16_mapped<R, F>(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        f: F,
    ) -> Result<R, EngineError>
    where
        F: FnOnce(u32, u32, u32, &[u8]) -> Result<R, EngineError>,
    {
        let w = self.canvas_width;
        let h = self.canvas_height;
        let unpadded_bpr = w * 8; // Rgba16Float = 8 bytes/pixel
        let align = wgpu::COPY_BYTES_PER_ROW_ALIGNMENT;
        let padded_bpr = unpadded_bpr.div_ceil(align) * align;
        let buf_size = (padded_bpr as u64) * (h as u64);

        let staging = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("composite_linear_p3_readback"),
            size: buf_size,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });

        let mut encoder = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("copy_composite_linear_p3"),
        });
        encoder.copy_texture_to_buffer(
            wgpu::TexelCopyTextureInfo {
                texture: &self.composite_texture,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            wgpu::TexelCopyBufferInfo {
                buffer: &staging,
                layout: wgpu::TexelCopyBufferLayout {
                    offset: 0,
                    bytes_per_row: Some(padded_bpr),
                    rows_per_image: Some(h),
                },
            },
            wgpu::Extent3d {
                width: w,
                height: h,
                depth_or_array_layers: 1,
            },
        );
        queue.submit(Some(encoder.finish()));

        let (tx, rx) = std::sync::mpsc::channel();
        staging.slice(..).map_async(wgpu::MapMode::Read, move |r| {
            let _ = tx.send(r);
        });
        let _ = device.poll(wgpu::PollType::wait_indefinitely());
        match rx.recv() {
            Ok(Ok(())) => {}
            Ok(Err(e)) => {
                return Err(EngineError::Readback(format!(
                    "composite map_async failed: {e}"
                )))
            }
            Err(e) => {
                return Err(EngineError::Readback(format!(
                    "composite readback channel error: {e}"
                )))
            }
        }

        let result = {
            let mapped = staging
                .slice(..)
                .get_mapped_range()
                .map_err(|e| EngineError::Readback(format!("composite get_mapped_range: {e}")))?;
            f(w, h, padded_bpr, &mapped)
        };
        staging.unmap();
        result
    }

    #[allow(dead_code)]
    pub fn readback_linear_p3_f32(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
    ) -> Result<Vec<f32>, EngineError> {
        self.with_composite_f16_mapped(device, queue, |w, h, padded_bpr, mapped_slice| {
            let wu = w as usize;
            let hu = h as usize;
            let unpadded_stride = wu * 8;
            let padded_stride = padded_bpr as usize;
            let row_floats = wu * 4;
            let mut out = vec![0.0f32; wu * hu * 4];
            if hu >= 256 {
                let threads = std::thread::available_parallelism()
                    .map(|n| n.get())
                    .unwrap_or(4)
                    .min(10)
                    .min(hu);
                let chunk_rows = hu.div_ceil(threads);
                let chunk_floats = chunk_rows * row_floats;
                std::thread::scope(|scope| {
                    for (chunk_idx, out_chunk) in out.chunks_mut(chunk_floats).enumerate() {
                        let y_start = chunk_idx * chunk_rows;
                        let rows_here = out_chunk.len() / row_floats;
                        scope.spawn(move || {
                            for ly in 0..rows_here {
                                let row = y_start + ly;
                                let row_bytes = &mapped_slice
                                    [row * padded_stride..row * padded_stride + unpadded_stride];
                                let halves: &[u16] = bytemuck::cast_slice(row_bytes);
                                let dst = &mut out_chunk[ly * row_floats..(ly + 1) * row_floats];
                                for (dst_f, &bits) in dst.iter_mut().zip(halves.iter()) {
                                    *dst_f = f16::from_bits(bits).to_f32();
                                }
                            }
                        });
                    }
                });
            } else {
                for row in 0..hu {
                    let row_bytes =
                        &mapped_slice[row * padded_stride..row * padded_stride + unpadded_stride];
                    let halves: &[u16] = bytemuck::cast_slice(row_bytes);
                    let dst_base = row * row_floats;
                    for (i, &bits) in halves.iter().enumerate() {
                        out[dst_base + i] = f16::from_bits(bits).to_f32();
                    }
                }
            }
            Ok(out)
        })
    }

    /// Encode compositing and staging copy of a standalone lightweight `WatercolorMedium` (such as
    /// a `256x64` or `448x96` brush preview strip) directly into the caller's `CommandEncoder`,
    /// caching its 25-binding `BindGroup` across previews with zero per-preview buffer allocation.
    pub fn encode_standalone_medium_composite_and_copy(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        medium: &mut WatercolorMedium,
        render_mode: RenderMode,
    ) {
        medium.mark_all_tiles_dirty();
        let dirty_count = medium.flush_dirty_tiles_to_gpu(queue);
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
            has_below: 0,
            has_above: 0,
            active_blend_mode: LayerBlendMode::Normal as u32,
            active_opacity: 1.0,
            _pad1: 0.0,
            _pad2: 0.0,
            _pad3: 0.0,
            p3_r_lo: [m[0][0], m[0][1], m[0][2], m[0][3]],
            p3_r_hi: [m[0][4], m[0][5], m[0][6], m[0][7]],
            p3_g_lo: [m[1][0], m[1][1], m[1][2], m[1][3]],
            p3_g_hi: [m[1][4], m[1][5], m[1][6], m[1][7]],
            p3_b_lo: [m[2][0], m[2][1], m[2][2], m[2][3]],
            p3_b_hi: [m[2][4], m[2][5], m[2][6], m[2][7]],
        };

        let mut scratch_guard = self.preview_scratch.borrow_mut();
        let needs_alloc = scratch_guard
            .as_ref()
            .is_none_or(|s| s.width != cw || s.height != ch);
        if needs_alloc {
            let uniform_buf = device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("preview_compositor_uniform"),
                size: std::mem::size_of::<CompositorUniformsGpu>() as u64,
                usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
                mapped_at_creation: false,
            });
            let (out_tex, out_view) = Self::create_single_mip_texture(device, cw, ch);
            let unpadded_bpr = cw * 8;
            let align = wgpu::COPY_BYTES_PER_ROW_ALIGNMENT;
            let padded_bpr = unpadded_bpr.div_ceil(align) * align;
            let buf_size = (padded_bpr as u64) * (ch as u64);
            let staging = device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("preview_composite_readback"),
                size: buf_size,
                usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
                mapped_at_creation: false,
            });
            *scratch_guard = Some(StandalonePreviewScratch {
                width: cw,
                height: ch,
                padded_bpr,
                uniform_buf,
                out_tex,
                out_view,
                staging,
                cached_bgs: Vec::with_capacity(8),
            });
        }
        let scratch = scratch_guard.as_mut().unwrap();
        queue.write_buffer(&scratch.uniform_buf, 0, bytemuck::bytes_of(&u));

        let support = medium.support_gpu();
        let tiles = medium.tiles();
        let bg_key: PreviewBgKey = (
            tiles.pool_generation(),
            tiles.tile_table_buffer() as *const wgpu::Buffer as usize,
            support as *const engine_media::SupportGpuResources as usize,
            medium.pigment_uniform_buffer() as *const wgpu::Buffer as usize,
            tiles.fluid_full_read_idx(),
            [
                tiles.wet_conc_read_idx(0),
                tiles.wet_conc_read_idx(1),
                tiles.wet_conc_read_idx(2),
                tiles.wet_conc_read_idx(3),
            ],
        );

        let bg_idx = if let Some(pos) = scratch.cached_bgs.iter().position(|(k, _)| *k == bg_key) {
            pos
        } else {
            // Evict stale entries when pool_generation or medium/support changes.
            if scratch.cached_bgs.len() >= 8 {
                scratch.cached_bgs.clear();
            }
            let slabs = medium.dry_rt_slab_buffers();
            let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
                label: Some("preview_compositor_bg"),
                layout: &self.bgl,
                entries: &[
                    wgpu::BindGroupEntry {
                        binding: 0,
                        resource: scratch.uniform_buf.as_entire_binding(),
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
                        resource: tiles.tile_table_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 4,
                        resource: tiles.dirty_tiles_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 5,
                        resource: tiles.fluid_full_read_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 6,
                        resource: tiles.wet_conc_read_buffer(0).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 7,
                        resource: tiles.wet_conc_read_buffer(1).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 8,
                        resource: tiles.wet_conc_read_buffer(2).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 9,
                        resource: tiles.wet_conc_read_buffer(3).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 10,
                        resource: tiles.settled_buffer(0).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 11,
                        resource: tiles.settled_buffer(1).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 12,
                        resource: tiles.settled_buffer(2).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 13,
                        resource: tiles.settled_buffer(3).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 14,
                        resource: slabs[0].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 15,
                        resource: slabs[1].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 16,
                        resource: slabs[2].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 17,
                        resource: slabs[3].as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 18,
                        resource: tiles.graphite_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 19,
                        resource: wgpu::BindingResource::TextureView(&support.height_view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 20,
                        resource: wgpu::BindingResource::TextureView(&support.aux_view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 21,
                        resource: wgpu::BindingResource::Sampler(&support.sampler),
                    },
                    wgpu::BindGroupEntry {
                        binding: 22,
                        resource: wgpu::BindingResource::TextureView(&self.dummy_cache.view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 23,
                        resource: wgpu::BindingResource::TextureView(&self.dummy_cache.view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 24,
                        resource: wgpu::BindingResource::TextureView(&scratch.out_view),
                    },
                ],
            });
            scratch.cached_bgs.push((bg_key, bg));
            scratch.cached_bgs.len() - 1
        };

        let padded_bpr = scratch.padded_bpr;
        if dirty_count > 0 {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("preview_composite_pass"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.pipeline);
            pass.set_bind_group(0, &scratch.cached_bgs[bg_idx].1, &[]);
            pass.dispatch_workgroups(TILE_SIZE / 8, TILE_SIZE / 8, dirty_count);
        }
        encoder.copy_texture_to_buffer(
            wgpu::TexelCopyTextureInfo {
                texture: &scratch.out_tex,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            wgpu::TexelCopyBufferInfo {
                buffer: &scratch.staging,
                layout: wgpu::TexelCopyBufferLayout {
                    offset: 0,
                    bytes_per_row: Some(padded_bpr),
                    rows_per_image: Some(ch),
                },
            },
            wgpu::Extent3d {
                width: cw,
                height: ch,
                depth_or_array_layers: 1,
            },
        );
    }

    /// Map the standalone preview staging buffer after submission and convert directly from `f16`
    /// Display P3 to RGBA8 via L1-resident LUTs (or exact linear bilinear resampling if resized).
    pub fn finish_standalone_preview_rgba8(
        &self,
        device: &wgpu::Device,
        out_w: u32,
        out_h: u32,
    ) -> Result<Vec<u8>, EngineError> {
        let scratch_guard = self.preview_scratch.borrow();
        let scratch = scratch_guard.as_ref().ok_or_else(|| {
            EngineError::Readback("preview scratch buffer not initialized".to_string())
        })?;
        let cw = scratch.width;
        let ch = scratch.height;
        let padded_bpr = scratch.padded_bpr as usize;
        let unpadded_bpr = (cw as usize) * 8;
        let staging = &scratch.staging;

        let (tx, rx) = std::sync::mpsc::channel();
        staging.slice(..).map_async(wgpu::MapMode::Read, move |r| {
            let _ = tx.send(r);
        });
        let _ = device.poll(wgpu::PollType::wait_indefinitely());
        match rx.recv() {
            Ok(Ok(())) => {}
            Ok(Err(e)) => {
                return Err(EngineError::Readback(format!(
                    "preview map_async failed: {e}"
                )))
            }
            Err(e) => {
                return Err(EngineError::Readback(format!(
                    "preview readback channel error: {e}"
                )))
            }
        }

        let mapped = staging
            .slice(..)
            .get_mapped_range()
            .map_err(|e| EngineError::Readback(format!("preview get_mapped_range: {e}")))?;

        let oetf_f16 = crate::document::f16_oetf_u8_lut();
        let mut rgba = vec![0u8; (out_w as usize) * (out_h as usize) * 4];
        if out_w == cw && out_h == ch {
            for row in 0..ch as usize {
                let row_bytes = &mapped[row * padded_bpr..row * padded_bpr + unpadded_bpr];
                let halves: &[u16] = bytemuck::cast_slice(row_bytes);
                let (src_px, _) = halves.as_chunks::<4>();
                let dst_row = &mut rgba[row * (cw as usize) * 4..(row + 1) * (cw as usize) * 4];
                let (dst_px, _) = dst_row.as_chunks_mut::<4>();
                for (src, dst) in src_px.iter().zip(dst_px.iter_mut()) {
                    dst[0] = oetf_f16[src[0] as usize];
                    dst[1] = oetf_f16[src[1] as usize];
                    dst[2] = oetf_f16[src[2] as usize];
                    dst[3] = 255;
                }
            }
        } else {
            let src_w = cw as usize;
            let src_h = ch as usize;
            let sx_scale = src_w as f32 / out_w as f32;
            let sy_scale = src_h as f32 / out_h as f32;
            for oy in 0..out_h as usize {
                let fy = ((oy as f32 + 0.5) * sy_scale - 0.5).clamp(0.0, (src_h - 1) as f32);
                let y0 = fy.floor() as usize;
                let y1 = (y0 + 1).min(src_h - 1);
                let wy = fy - y0 as f32;
                let row0: &[u16] =
                    bytemuck::cast_slice(&mapped[y0 * padded_bpr..y0 * padded_bpr + unpadded_bpr]);
                let row1: &[u16] =
                    bytemuck::cast_slice(&mapped[y1 * padded_bpr..y1 * padded_bpr + unpadded_bpr]);
                let dst_row = &mut rgba[oy * (out_w as usize) * 4..(oy + 1) * (out_w as usize) * 4];
                let (dst_px, _) = dst_row.as_chunks_mut::<4>();
                for (ox, dst) in dst_px.iter_mut().enumerate() {
                    let fx = ((ox as f32 + 0.5) * sx_scale - 0.5).clamp(0.0, (src_w - 1) as f32);
                    let x0 = fx.floor() as usize;
                    let x1 = (x0 + 1).min(src_w - 1);
                    let wx = fx - x0 as f32;
                    let i0 = x0 * 4;
                    let i1 = x1 * 4;
                    for c in 0..3 {
                        let c00 = f16::from_bits(row0[i0 + c]).to_f32();
                        let c10 = f16::from_bits(row0[i1 + c]).to_f32();
                        let c01 = f16::from_bits(row1[i0 + c]).to_f32();
                        let c11 = f16::from_bits(row1[i1 + c]).to_f32();
                        let top = c00 * (1.0 - wx) + c10 * wx;
                        let bot = c01 * (1.0 - wx) + c11 * wx;
                        let lin = top * (1.0 - wy) + bot * wy;
                        dst[c] = oetf_f16[f16::from_f32(lin).to_bits() as usize];
                    }
                    dst[3] = 255;
                }
            }
        }
        drop(mapped);
        staging.unmap();
        Ok(rgba)
    }

    pub fn invalidate_bind_group(&mut self) {
        self.cached_bgs.clear();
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

fn bgl_storage_rw(binding: u32) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry {
        binding,
        visibility: wgpu::ShaderStages::COMPUTE,
        ty: wgpu::BindingType::Buffer {
            ty: wgpu::BufferBindingType::Storage { read_only: false },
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

fn bgl_tex2d_array(binding: u32) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry {
        binding,
        visibility: wgpu::ShaderStages::COMPUTE,
        ty: wgpu::BindingType::Texture {
            sample_type: wgpu::TextureSampleType::Float { filterable: false },
            view_dimension: wgpu::TextureViewDimension::D2Array,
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
