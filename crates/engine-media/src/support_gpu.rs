//! GPU upload and physical-scale uniform calibration for `SupportMap` textures
//! (`R16Unorm` heightfield + `RG8Unorm` absorbency & micro-roughness).

use bytemuck::{Pod, Zeroable};
use engine_core::{SupportDescriptor, SupportMap};
use half::f16;

/// GPU-side support parameters uploaded as a uniform buffer (`64` bytes, 16-byte aligned).
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq, Pod, Zeroable)]
pub struct SupportGpuUniform {
    /// `[paper_reflectance[0..4]]`
    pub paper_refl_lo: [f32; 4],
    /// `[paper_reflectance[4..8]]`
    pub paper_refl_hi: [f32; 4],
    /// `[px_per_mm, tile_physical_mm, absorbency, sizing]`
    pub phys_params: [f32; 4],
    /// `[height_bias, height_gain, warmth, seed_f32]`
    pub grain_params: [f32; 4],
}

/// GPU textures, sampler, and calibrated physical metadata for the active paper support.
pub struct SupportGpuResources {
    pub height_texture: wgpu::Texture,
    pub height_view: wgpu::TextureView,
    pub aux_texture: wgpu::Texture,
    pub aux_view: wgpu::TextureView,
    pub sampler: wgpu::Sampler,
    pub uniform_buffer: wgpu::Buffer,
    descriptor: std::sync::RwLock<SupportDescriptor>,
    height_bias: f32,
    height_gain: f32,
    pub vram_bytes: u64,
}

impl SupportGpuResources {
    /// Upload any [`SupportMap`] (`ProceduralColdPressSupport` or `Cc0SupportMap`) to the GPU.
    /// Uses native `R16Unorm` whenever `TEXTURE_FORMAT_16BIT_NORM` is enabled on `device`,
    /// transparently falling back to `R16Float` otherwise.
    pub fn upload(device: &wgpu::Device, queue: &wgpu::Queue, support: &dyn SupportMap) -> Self {
        let w = support.width();
        let h = support.height();
        let heights = support.height_r16_unorm();
        let aux = support.aux_rg8_unorm();
        let desc = support.descriptor().clone();

        // Calibrate subtle height contrast normalization so tactile cotton tooth spans ~[0.05..0.95]
        // both with baseline and upgraded high-dynamic-range support maps without clipping.
        let (height_bias, height_gain) = compute_height_calibration(heights);

        let use_r16_unorm = device
            .features()
            .contains(wgpu::Features::TEXTURE_FORMAT_16BIT_NORM);
        let height_format = if use_r16_unorm {
            wgpu::TextureFormat::R16Unorm
        } else {
            wgpu::TextureFormat::R16Float
        };

        let height_texture = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("support_height_texture"),
            size: wgpu::Extent3d {
                width: w,
                height: h,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: height_format,
            usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
            view_formats: &[],
            texture_binding_view_dimension: None,
        });

        let height_f16_owned: Vec<u16>;
        let height_bytes: &[u8] = if use_r16_unorm {
            bytemuck::cast_slice(heights)
        } else {
            height_f16_owned = heights
                .iter()
                .map(|&v| f16::from_f32(v as f32 / 65535.0).to_bits())
                .collect();
            bytemuck::cast_slice(&height_f16_owned)
        };

        queue.write_texture(
            wgpu::TexelCopyTextureInfo {
                texture: &height_texture,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            height_bytes,
            wgpu::TexelCopyBufferLayout {
                offset: 0,
                bytes_per_row: Some(w * 2),
                rows_per_image: Some(h),
            },
            wgpu::Extent3d {
                width: w,
                height: h,
                depth_or_array_layers: 1,
            },
        );

        let aux_texture = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("support_aux_rg8_texture"),
            size: wgpu::Extent3d {
                width: w,
                height: h,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rg8Unorm,
            usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
            view_formats: &[],
            texture_binding_view_dimension: None,
        });

        let aux_bytes: &[u8] = bytemuck::cast_slice(aux);
        queue.write_texture(
            wgpu::TexelCopyTextureInfo {
                texture: &aux_texture,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            aux_bytes,
            wgpu::TexelCopyBufferLayout {
                offset: 0,
                bytes_per_row: Some(w * 2),
                rows_per_image: Some(h),
            },
            wgpu::Extent3d {
                width: w,
                height: h,
                depth_or_array_layers: 1,
            },
        );

        let height_view = height_texture.create_view(&wgpu::TextureViewDescriptor::default());
        let aux_view = aux_texture.create_view(&wgpu::TextureViewDescriptor::default());

        let sampler = device.create_sampler(&wgpu::SamplerDescriptor {
            label: Some("support_repeat_linear_sampler"),
            address_mode_u: wgpu::AddressMode::Repeat,
            address_mode_v: wgpu::AddressMode::Repeat,
            address_mode_w: wgpu::AddressMode::Repeat,
            mag_filter: wgpu::FilterMode::Linear,
            min_filter: wgpu::FilterMode::Linear,
            mipmap_filter: wgpu::MipmapFilterMode::Nearest,
            ..Default::default()
        });

        let uniform = Self::build_uniform(&desc, height_bias, height_gain);
        let uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("support_gpu_uniform"),
            size: std::mem::size_of::<SupportGpuUniform>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        queue.write_buffer(&uniform_buffer, 0, bytemuck::bytes_of(&uniform));

        // 2 bytes/px height + 2 bytes/px aux
        let vram_bytes =
            (w as u64) * (h as u64) * 4 + std::mem::size_of::<SupportGpuUniform>() as u64;

        log::info!(
            "Uploaded cold-press support {}x{} ({:?}, px/mm={:.2}, gain={:.2})",
            w,
            h,
            height_format,
            desc.px_per_mm,
            height_gain
        );

        Self {
            height_texture,
            height_view,
            aux_texture,
            aux_view,
            sampler,
            uniform_buffer,
            descriptor: std::sync::RwLock::new(desc),
            height_bias,
            height_gain,
            vram_bytes,
        }
    }

    /// Snapshot the current calibrated [`SupportDescriptor`] (interior-mutable so shared `Arc`s
    /// update live paper warmth without regenerating 1024² maps).
    pub fn descriptor(&self) -> SupportDescriptor {
        self.descriptor
            .read()
            .expect("support descriptor lock")
            .clone()
    }

    /// Update only the GPU uniform buffer and cached descriptor (e.g., live warmth slider)
    /// without re-uploading 1024² maps or recreating BindGroups.
    pub fn write_descriptor_uniform(&self, queue: &wgpu::Queue, desc: &SupportDescriptor) {
        if let Ok(mut guard) = self.descriptor.write() {
            *guard = desc.clone();
        }
        let uniform = Self::build_uniform(desc, self.height_bias, self.height_gain);
        queue.write_buffer(&self.uniform_buffer, 0, bytemuck::bytes_of(&uniform));
    }

    pub fn update_scale_and_seed(&self, queue: &wgpu::Queue, px_per_mm: f32, seed: u64) {
        let desc = {
            let mut guard = self.descriptor.write().expect("support descriptor lock");
            guard.px_per_mm = px_per_mm;
            guard.seed = seed;
            guard.clone()
        };
        let uniform = Self::build_uniform(&desc, self.height_bias, self.height_gain);
        queue.write_buffer(&self.uniform_buffer, 0, bytemuck::bytes_of(&uniform));
    }

    fn build_uniform(desc: &SupportDescriptor, bias: f32, gain: f32) -> SupportGpuUniform {
        let r = desc.paper_reflectance.bands;
        SupportGpuUniform {
            paper_refl_lo: [r[0], r[1], r[2], r[3]],
            paper_refl_hi: [r[4], r[5], r[6], r[7]],
            phys_params: [
                desc.px_per_mm.max(0.5),
                desc.tile_physical_mm.max(4.0),
                desc.absorbency.clamp(0.05, 1.0),
                desc.sizing.clamp(0.05, 1.0),
            ],
            grain_params: [
                bias,
                gain,
                desc.warmth.clamp(0.0, 1.0),
                ((desc.seed & 0xFFFF) as f32) * 0.001,
            ],
        }
    }
}

/// Compute `(center, gain)` stretching narrow procedural histograms toward `[0.06..0.94]`
/// while leaving already full-range maps untouched (`gain ≈ 1.0`).
fn compute_height_calibration(heights: &[u16]) -> (f32, f32) {
    if heights.is_empty() {
        return (0.5, 1.0);
    }
    let mut hist = [0u32; 256];
    for &v in heights {
        hist[(v >> 8) as usize] += 1;
    }
    let total = heights.len() as u32;
    let lo_target = total / 50; // 2nd percentile
    let hi_target = total - lo_target; // 98th percentile
    let mut acc = 0u32;
    let mut p02 = 0.0f32;
    let mut p98 = 1.0f32;
    let mut found_lo = false;
    for (bin, &count) in hist.iter().enumerate() {
        acc += count;
        if !found_lo && acc >= lo_target {
            p02 = bin as f32 / 255.0;
            found_lo = true;
        }
        if acc >= hi_target {
            p98 = bin as f32 / 255.0;
            break;
        }
    }
    let span = (p98 - p02).max(0.12);
    let center = 0.5 * (p02 + p98);
    let gain = if span < 0.78 {
        (0.84 / span).clamp(1.0, 2.8)
    } else {
        1.0
    };
    (center, gain)
}
