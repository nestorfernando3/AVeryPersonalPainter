//! O(1) Full-Screen Triangle Viewport Presenter (60–120 fps) with `StudioTheme`
//! (`LightStone` warm studio linen/stone vs `DarkNeutral` calm dark desk), Direct Canvas Blitter,
//! Display P3 vs sRGB color-space presentation, and perceptual 8-bit TPDF micro-dithering.

use bytemuck::{Pod, Zeroable};
use engine_core::StudioTheme;

use crate::{DisplayColorSpace, ViewportTransform};

const VIEWPORT_WGSL: &str = include_str!("shaders/viewport.wgsl");

#[repr(C)]
#[derive(Copy, Clone, Debug, Pod, Zeroable)]
struct ViewportUniformsGpu {
    view_size: [f32; 2],
    canvas_size: [f32; 2],
    inv_view_size: [f32; 2],
    inv_canvas_size: [f32; 2],
    pan: [f32; 2],
    safe_center: [f32; 2],
    cos_sin_rot: [f32; 2],
    inv_eff_scale: f32,
    px_scale: f32,
    shadow_off_canvas: [f32; 2],
    lod: f32,
    inv_scale_factor: f32,
    rim_weights: [f32; 4],
    flip_x: u32,
    /// Bit 0: `direct_canvas_mode`; Bit 1: `transparent_desk`; Bit 2: `is_premultiplied_alpha`;
    /// Bit 3: `output_srgb` (`DisplayColorSpace::Srgb`); Bit 4: `enable_tpdf_dither`;
    /// Bit 5: `show_mask_overlay` (live viewport masking-fluid film, ADR-0009).
    direct_canvas_mode: u32,
    studio_theme: u32,
    _pad: u32,
}

const _: () = assert!(core::mem::size_of::<ViewportUniformsGpu>() == 112);

/// Renders the Linear Display P3 composite texture into either an interactive `CAMetalLayer`
/// swapchain (`Bgra8UnormSrgb`) with studio desk surround, or an offscreen RGBA8 export texture.
pub struct ViewportRenderer {
    uniform_buffer: wgpu::Buffer,
    sampler: wgpu::Sampler,
    bgl: wgpu::BindGroupLayout,
    pipeline_layout: wgpu::PipelineLayout,
    shader: wgpu::ShaderModule,
    surface_pipeline: wgpu::RenderPipeline,
    surface_format: wgpu::TextureFormat,
    rgba_export_pipeline: wgpu::RenderPipeline,
    bind_group: Option<wgpu::BindGroup>,
}

impl ViewportRenderer {
    pub fn new(device: &wgpu::Device, surface_format: wgpu::TextureFormat) -> Self {
        let uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("viewport_uniform_buffer"),
            size: std::mem::size_of::<ViewportUniformsGpu>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let sampler = device.create_sampler(&wgpu::SamplerDescriptor {
            label: Some("viewport_trilinear_sampler"),
            address_mode_u: wgpu::AddressMode::ClampToEdge,
            address_mode_v: wgpu::AddressMode::ClampToEdge,
            address_mode_w: wgpu::AddressMode::ClampToEdge,
            mag_filter: wgpu::FilterMode::Linear,
            min_filter: wgpu::FilterMode::Linear,
            mipmap_filter: wgpu::MipmapFilterMode::Linear,
            ..Default::default()
        });

        let bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("viewport_bgl"),
            entries: &[
                wgpu::BindGroupLayoutEntry {
                    binding: 0,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Buffer {
                        ty: wgpu::BufferBindingType::Uniform,
                        has_dynamic_offset: false,
                        min_binding_size: None,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 1,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Float { filterable: true },
                        view_dimension: wgpu::TextureViewDimension::D2,
                        multisampled: false,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 2,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
                    count: None,
                },
            ],
        });

        let pipeline_layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("viewport_pl"),
            bind_group_layouts: &[Some(&bgl)],
            immediate_size: 0,
        });

        let shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("viewport_shader"),
            source: wgpu::ShaderSource::Wgsl(VIEWPORT_WGSL.into()),
        });

        let surface_pipeline =
            Self::build_pipeline(device, &pipeline_layout, &shader, surface_format);
        let rgba_export_pipeline = Self::build_pipeline(
            device,
            &pipeline_layout,
            &shader,
            wgpu::TextureFormat::Rgba8UnormSrgb,
        );

        Self {
            uniform_buffer,
            sampler,
            bgl,
            pipeline_layout,
            shader,
            surface_pipeline,
            surface_format,
            rgba_export_pipeline,
            bind_group: None,
        }
    }

    /// Clone compiled viewport pipelines onto the same `wgpu::Device` with a fresh uniform buffer
    /// (zero shader/pipeline compilation; used by isolated time-lapse replay).
    pub(crate) fn clone_unbound(&self, device: &wgpu::Device) -> Self {
        let uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("viewport_uniform_buffer_replay"),
            size: std::mem::size_of::<ViewportUniformsGpu>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        Self {
            uniform_buffer,
            sampler: self.sampler.clone(),
            bgl: self.bgl.clone(),
            pipeline_layout: self.pipeline_layout.clone(),
            shader: self.shader.clone(),
            surface_pipeline: self.surface_pipeline.clone(),
            surface_format: self.surface_format,
            rgba_export_pipeline: self.rgba_export_pipeline.clone(),
            bind_group: None,
        }
    }

    fn build_pipeline(
        device: &wgpu::Device,
        layout: &wgpu::PipelineLayout,
        shader: &wgpu::ShaderModule,
        format: wgpu::TextureFormat,
    ) -> wgpu::RenderPipeline {
        device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
            label: Some("viewport_render_pipeline"),
            layout: Some(layout),
            vertex: wgpu::VertexState {
                module: shader,
                entry_point: Some("vs_main"),
                compilation_options: wgpu::PipelineCompilationOptions::default(),
                buffers: &[],
            },
            fragment: Some(wgpu::FragmentState {
                module: shader,
                entry_point: Some("fs_main"),
                compilation_options: wgpu::PipelineCompilationOptions::default(),
                targets: &[Some(wgpu::ColorTargetState {
                    format,
                    blend: None,
                    write_mask: wgpu::ColorWrites::ALL,
                })],
            }),
            primitive: wgpu::PrimitiveState {
                topology: wgpu::PrimitiveTopology::TriangleList,
                ..Default::default()
            },
            depth_stencil: None,
            multisample: wgpu::MultisampleState::default(),
            multiview_mask: None,
            cache: None,
        })
    }

    pub fn ensure_surface_format(
        &mut self,
        device: &wgpu::Device,
        surface_format: wgpu::TextureFormat,
    ) {
        if self.surface_format != surface_format {
            self.surface_pipeline =
                Self::build_pipeline(device, &self.pipeline_layout, &self.shader, surface_format);
            self.surface_format = surface_format;
        }
    }

    pub fn bind_composite(&mut self, device: &wgpu::Device, composite_view: &wgpu::TextureView) {
        self.bind_group = Some(device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("viewport_bg"),
            layout: &self.bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: self.uniform_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: wgpu::BindingResource::TextureView(composite_view),
                },
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: wgpu::BindingResource::Sampler(&self.sampler),
                },
            ],
        }));
    }

    #[cfg(test)]
    #[allow(clippy::too_many_arguments)]
    pub fn render_to_view(
        &self,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        target_view: &wgpu::TextureView,
        view_width: u32,
        view_height: u32,
        canvas_width: u32,
        canvas_height: u32,
        viewport: ViewportTransform,
        scale_factor: f32,
        studio_theme: StudioTheme,
        direct_canvas_mode: bool,
        use_rgba_export_pipeline: bool,
        transparent_desk: bool,
        is_premultiplied_alpha: bool,
    ) {
        self.render_to_view_configured(
            queue,
            encoder,
            target_view,
            view_width,
            view_height,
            canvas_width,
            canvas_height,
            viewport,
            scale_factor,
            studio_theme,
            direct_canvas_mode,
            use_rgba_export_pipeline,
            transparent_desk,
            is_premultiplied_alpha,
            DisplayColorSpace::DisplayP3,
            true,
            false,
            None,
        );
    }

    #[allow(clippy::too_many_arguments)]
    pub fn render_to_view_configured(
        &self,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        target_view: &wgpu::TextureView,
        view_width: u32,
        view_height: u32,
        canvas_width: u32,
        canvas_height: u32,
        viewport: ViewportTransform,
        scale_factor: f32,
        studio_theme: StudioTheme,
        direct_canvas_mode: bool,
        use_rgba_export_pipeline: bool,
        transparent_desk: bool,
        is_premultiplied_alpha: bool,
        display_color_space: DisplayColorSpace,
        enable_tpdf_dither: bool,
        show_mask_overlay: bool,
        timestamp_query: Option<(&wgpu::QuerySet, u32, u32)>,
    ) {
        let Some(bg) = self.bind_group.as_ref() else {
            return;
        };
        let sf = scale_factor.max(1.0);
        let insets = viewport.safe_insets.sanitized();
        let effective_transparent_desk =
            transparent_desk && !use_rgba_export_pipeline && !direct_canvas_mode;
        let output_srgb = display_color_space == DisplayColorSpace::Srgb;
        let mode_flags = u32::from(direct_canvas_mode)
            | (u32::from(effective_transparent_desk) << 1)
            | (u32::from(is_premultiplied_alpha) << 2)
            | (u32::from(output_srgb) << 3)
            | (u32::from(enable_tpdf_dither) << 4)
            | (u32::from(show_mask_overlay && !direct_canvas_mode) << 5);
        let vw = view_width.max(1) as f32;
        let vh = view_height.max(1) as f32;
        let cw = canvas_width.max(1) as f32;
        let ch = canvas_height.max(1) as f32;
        let safe_top = insets.top * sf;
        let safe_left = insets.left * sf;
        let safe_bottom = insets.bottom * sf;
        let safe_right = insets.right * sf;
        let safe_w = (vw - safe_left - safe_right).max(64.0);
        let safe_h = (vh - safe_top - safe_bottom).max(64.0);
        let safe_center = [safe_left + safe_w * 0.5, safe_top + safe_h * 0.5];
        let fit_scale = 0.90 * (safe_w / cw).min(safe_h / ch);
        let zoom = viewport.zoom.clamp(0.05, 16.0);
        let eff_scale = (fit_scale * zoom).max(1e-4);
        let inv_eff_scale = 1.0 / eff_scale;
        let px_scale = sf * inv_eff_scale;
        let (sin_r, cos_r) = viewport.rotation_rad.sin_cos();
        let flip_sign = if viewport.flip_x { -1.0f32 } else { 1.0f32 };
        let sh_dx = flip_sign * (8.0 * px_scale);
        let sh_dy = 16.0 * px_scale;
        let shadow_off_canvas = [
            sh_dx * cos_r + sh_dy * sin_r,
            -sh_dx * sin_r + sh_dy * cos_r,
        ];
        // Bias -0.185 guarantees `lod == 0.0` strictly whenever `eff_scale >= 0.88`, pairing with lazy mipmaps.
        let lod = (inv_eff_scale.max(1.0).log2() - 0.185).max(0.0);
        // Fixed screen-space NW light = (-1/sqrt(2), -1/sqrt(2)); dot(v, nw_light) * sqrt(2) = -(v.x + v.y).
        let w_left = (-(-flip_sign * cos_r - sin_r)).clamp(0.0, 1.15);
        let w_right = (-(flip_sign * cos_r + sin_r)).clamp(0.0, 1.15);
        let w_top = (-(flip_sign * sin_r - cos_r)).clamp(0.0, 1.15);
        let w_bottom = (-(-flip_sign * sin_r + cos_r)).clamp(0.0, 1.15);

        let u = ViewportUniformsGpu {
            view_size: [vw, vh],
            canvas_size: [cw, ch],
            inv_view_size: [1.0 / vw, 1.0 / vh],
            inv_canvas_size: [1.0 / cw, 1.0 / ch],
            pan: [viewport.pan_x, viewport.pan_y],
            safe_center,
            cos_sin_rot: [cos_r, sin_r],
            inv_eff_scale,
            px_scale,
            shadow_off_canvas,
            lod,
            inv_scale_factor: 1.0 / sf,
            rim_weights: [w_left, w_right, w_top, w_bottom],
            flip_x: u32::from(viewport.flip_x),
            direct_canvas_mode: mode_flags,
            studio_theme: studio_theme as u32,
            _pad: 0,
        };
        queue.write_buffer(&self.uniform_buffer, 0, bytemuck::bytes_of(&u));

        let clear_color = if effective_transparent_desk {
            wgpu::Color::TRANSPARENT
        } else {
            match studio_theme {
                StudioTheme::LightStone => wgpu::Color {
                    r: 0.700,
                    g: 0.678,
                    b: 0.642,
                    a: 1.0,
                },
                StudioTheme::DarkNeutral => wgpu::Color {
                    r: 0.068,
                    g: 0.064,
                    b: 0.060,
                    a: 1.0,
                },
            }
        };

        let ts_writes =
            timestamp_query.map(|(qs, start_idx, end_idx)| wgpu::RenderPassTimestampWrites {
                query_set: qs,
                beginning_of_pass_write_index: Some(start_idx),
                end_of_pass_write_index: Some(end_idx),
            });

        let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
            label: Some("viewport_present_pass"),
            color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                view: target_view,
                depth_slice: None,
                resolve_target: None,
                ops: wgpu::Operations {
                    load: wgpu::LoadOp::Clear(clear_color),
                    store: wgpu::StoreOp::Store,
                },
            })],
            depth_stencil_attachment: None,
            timestamp_writes: ts_writes,
            occlusion_query_set: None,
            multiview_mask: None,
        });

        let pipeline = if use_rgba_export_pipeline {
            &self.rgba_export_pipeline
        } else {
            &self.surface_pipeline
        };
        pass.set_pipeline(pipeline);
        pass.set_bind_group(0, bg, &[]);
        pass.draw(0..3, 0..1);
    }
}
