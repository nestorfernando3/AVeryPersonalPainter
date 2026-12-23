//! GPU upload and physical-scale uniform calibration for `SupportMap` textures
//! (`R16Unorm` heightfield + `RG8Unorm` absorbency & micro-roughness).

use std::sync::atomic::{AtomicU32, Ordering};

use bytemuck::{Pod, Zeroable};
use engine_core::{SupportDescriptor, SupportKind, SupportMap};
use half::f16;

/// Resolution of the baked tileable low-frequency paper macro-noise & fiber anisotropy texture.
pub const MACRO_NOISE_TEXTURE_SIZE: u32 = 256;
/// Physical span in millimeters covered by one seamless period of the baked macro-noise map.
pub const MACRO_NOISE_PHYSICAL_MM: f32 = 286.0;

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
    pub macro_noise_texture: wgpu::Texture,
    pub macro_noise_view: wgpu::TextureView,
    pub sampler: wgpu::Sampler,
    pub uniform_buffer: wgpu::Buffer,
    descriptor: std::sync::RwLock<SupportDescriptor>,
    fiber_aniso_ba: Vec<[u8; 2]>,
    baked_macro_seed: AtomicU32,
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

        // Respect the physical relief range calibrated by procedural `SupportMap` implementations
        // (`(0.5, 1.0)`), while still auto-normalizing narrow uncalibrated external maps toward
        // the target relief span of `desc.kind`.
        let (height_bias, height_gain) =
            compute_height_calibration(heights, desc.kind, support.has_calibrated_height_range());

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
            usage: wgpu::TextureUsages::TEXTURE_BINDING
                | wgpu::TextureUsages::COPY_DST
                | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
            texture_binding_view_dimension: None,
        });

        let height_f16_buf: Vec<u16>;
        let height_bytes: &[u8] = if use_r16_unorm {
            bytemuck::cast_slice(heights)
        } else {
            height_f16_buf = heights
                .iter()
                .map(|&v| f16::from_f32(v as f32 / 65535.0).to_bits())
                .collect();
            bytemuck::cast_slice(&height_f16_buf)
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
            usage: wgpu::TextureUsages::TEXTURE_BINDING
                | wgpu::TextureUsages::COPY_DST
                | wgpu::TextureUsages::COPY_SRC,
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

        let macro_noise_texture = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("support_macro_noise_256_texture"),
            size: wgpu::Extent3d {
                width: MACRO_NOISE_TEXTURE_SIZE,
                height: MACRO_NOISE_TEXTURE_SIZE,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba8Unorm,
            usage: wgpu::TextureUsages::TEXTURE_BINDING
                | wgpu::TextureUsages::COPY_DST
                | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
            texture_binding_view_dimension: None,
        });
        let macro_noise_view =
            macro_noise_texture.create_view(&wgpu::TextureViewDescriptor::default());

        let fiber_aniso_ba = compute_fiber_anisotropy_map(w, h, heights, desc.seed as u32);
        let seed_u32 = desc.seed as u32;
        let macro_rgba = bake_macro_noise_rgba8(seed_u32, &fiber_aniso_ba);
        queue.write_texture(
            wgpu::TexelCopyTextureInfo {
                texture: &macro_noise_texture,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            &macro_rgba,
            wgpu::TexelCopyBufferLayout {
                offset: 0,
                bytes_per_row: Some(MACRO_NOISE_TEXTURE_SIZE * 4),
                rows_per_image: Some(MACRO_NOISE_TEXTURE_SIZE),
            },
            wgpu::Extent3d {
                width: MACRO_NOISE_TEXTURE_SIZE,
                height: MACRO_NOISE_TEXTURE_SIZE,
                depth_or_array_layers: 1,
            },
        );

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

        // 2 bytes/px height + 2 bytes/px aux + 256^2 * 4 bytes baked macro-noise/anisotropy
        let macro_bytes = (MACRO_NOISE_TEXTURE_SIZE as u64) * (MACRO_NOISE_TEXTURE_SIZE as u64) * 4;
        let vram_bytes = (w as u64) * (h as u64) * 4
            + macro_bytes
            + std::mem::size_of::<SupportGpuUniform>() as u64;

        log::info!(
            "Uploaded {:?} support {}x{} ({:?}, px/mm={:.2}, gain={:.2}, baked macro {}x{})",
            desc.kind,
            w,
            h,
            height_format,
            desc.px_per_mm,
            height_gain,
            MACRO_NOISE_TEXTURE_SIZE,
            MACRO_NOISE_TEXTURE_SIZE,
        );

        Self {
            height_texture,
            height_view,
            aux_texture,
            aux_view,
            macro_noise_texture,
            macro_noise_view,
            sampler,
            uniform_buffer,
            descriptor: std::sync::RwLock::new(desc),
            fiber_aniso_ba,
            baked_macro_seed: AtomicU32::new(seed_u32),
            height_bias,
            height_gain,
            vram_bytes,
        }
    }

    /// Clone this support resource for an isolated replay engine sharing the same `wgpu::Device`:
    /// reuses the immutable 4 MiB `height_texture` & `aux_texture` directly (zero CPU synthesis or
    /// upload!) while giving the clone its own 48-byte `uniform_buffer` and 256 KiB `macro_noise`
    /// texture so paper warmth/seed undo steps on the clone never mutate the live engine.
    pub fn clone_for_isolated_replay(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
    ) -> Self {
        let desc = self.descriptor();
        let macro_noise_texture = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("support_macro_noise_256_replay"),
            size: wgpu::Extent3d {
                width: MACRO_NOISE_TEXTURE_SIZE,
                height: MACRO_NOISE_TEXTURE_SIZE,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba8Unorm,
            usage: wgpu::TextureUsages::TEXTURE_BINDING
                | wgpu::TextureUsages::COPY_DST
                | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
            texture_binding_view_dimension: None,
        });
        let macro_noise_view =
            macro_noise_texture.create_view(&wgpu::TextureViewDescriptor::default());
        encoder.copy_texture_to_texture(
            self.macro_noise_texture.as_image_copy(),
            macro_noise_texture.as_image_copy(),
            wgpu::Extent3d {
                width: MACRO_NOISE_TEXTURE_SIZE,
                height: MACRO_NOISE_TEXTURE_SIZE,
                depth_or_array_layers: 1,
            },
        );
        let uniform = Self::build_uniform(&desc, self.height_bias, self.height_gain);
        let uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("support_gpu_uniform_replay"),
            size: std::mem::size_of::<SupportGpuUniform>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        queue.write_buffer(&uniform_buffer, 0, bytemuck::bytes_of(&uniform));
        let seed_u32 = self.baked_macro_seed.load(Ordering::Relaxed);
        Self {
            height_texture: self.height_texture.clone(),
            height_view: self.height_view.clone(),
            aux_texture: self.aux_texture.clone(),
            aux_view: self.aux_view.clone(),
            macro_noise_texture,
            macro_noise_view,
            sampler: self.sampler.clone(),
            uniform_buffer,
            descriptor: std::sync::RwLock::new(desc),
            fiber_aniso_ba: self.fiber_aniso_ba.clone(),
            baked_macro_seed: AtomicU32::new(seed_u32),
            height_bias: self.height_bias,
            height_gain: self.height_gain,
            vram_bytes: self.vram_bytes,
        }
    }

    /// Baked tileable `256x256` low-frequency paper macro-noise & fiber anisotropy texture view.
    ///
    /// Channels (`Rgba8Unorm`, seamless over [`MACRO_NOISE_PHYSICAL_MM`]):
    /// - `R`: primary macro sheet variation (`[0, 1]`, replaces 12-hash `low_freq_sheet_variation`)
    /// - `G`: secondary tone macro variation (`seed ^ 0x7712`, reusable by compositor)
    /// - `B, A`: nematic fiber orientation tensor `0.5 + 0.5 * aniso * (cos 2θ, sin 2θ)`
    pub fn macro_noise_view(&self) -> &wgpu::TextureView {
        &self.macro_noise_view
    }

    fn rebake_macro_noise_if_seed_changed(&self, queue: &wgpu::Queue, new_seed: u32) {
        if self.baked_macro_seed.swap(new_seed, Ordering::AcqRel) != new_seed {
            let rgba = bake_macro_noise_rgba8(new_seed, &self.fiber_aniso_ba);
            queue.write_texture(
                wgpu::TexelCopyTextureInfo {
                    texture: &self.macro_noise_texture,
                    mip_level: 0,
                    origin: wgpu::Origin3d::ZERO,
                    aspect: wgpu::TextureAspect::All,
                },
                &rgba,
                wgpu::TexelCopyBufferLayout {
                    offset: 0,
                    bytes_per_row: Some(MACRO_NOISE_TEXTURE_SIZE * 4),
                    rows_per_image: Some(MACRO_NOISE_TEXTURE_SIZE),
                },
                wgpu::Extent3d {
                    width: MACRO_NOISE_TEXTURE_SIZE,
                    height: MACRO_NOISE_TEXTURE_SIZE,
                    depth_or_array_layers: 1,
                },
            );
        }
    }

    /// Snapshot the current calibrated [`SupportDescriptor`] (interior-mutable so shared `Arc`s
    /// update live paper warmth without regenerating 1024² maps).
    pub fn descriptor(&self) -> SupportDescriptor {
        // A poisoned lock still holds a valid plain-data descriptor; recover it rather than panic.
        self.descriptor
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone()
    }

    /// Update only the GPU uniform buffer and cached descriptor (e.g., live warmth slider)
    /// without re-uploading 1024² maps or recreating BindGroups. Re-bakes the `256x256` macro-noise
    /// map in-place only if `desc.seed` actually changed.
    pub fn write_descriptor_uniform(&self, queue: &wgpu::Queue, desc: &SupportDescriptor) {
        *self
            .descriptor
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = desc.clone();
        self.rebake_macro_noise_if_seed_changed(queue, desc.seed as u32);
        let uniform = Self::build_uniform(desc, self.height_bias, self.height_gain);
        queue.write_buffer(&self.uniform_buffer, 0, bytemuck::bytes_of(&uniform));
    }

    pub fn update_scale_and_seed(&self, queue: &wgpu::Queue, px_per_mm: f32, seed: u64) {
        let desc = {
            let mut guard = self
                .descriptor
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            guard.px_per_mm = px_per_mm;
            guard.seed = seed;
            guard.clone()
        };
        self.rebake_macro_noise_if_seed_changed(queue, seed as u32);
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

/// Compute `(center, gain)` for GPU heightfield sampling (`clamp(0.5 + (raw - bias) * gain, 0.02, 0.98)`).
///
/// - Pre-calibrated procedural studio supports (`precalibrated == true`, ADR-0005) already encode
///   their physical relief amplitude (`HotPressCotton` `[0.30, 0.70]`, `WarmCreamCotton`
///   `[0.14, 0.86]`, `ColdPressCotton` `[0.04, 0.96]`, `RoughCotton` `[0.01, 0.99]`) directly in
///   `height_r16_unorm`, so they use identity `(0.5, 1.0)` without histogram re-stretching.
/// - Uncalibrated external/photometric maps (`precalibrated == false`, e.g., raw `Cc0SupportMap`
///   scans) gently stretch narrow `[p02, p98]` histograms toward the physical target span of
///   `kind` without inflating smooth papers to cold-press amplitude.
fn compute_height_calibration(
    heights: &[u16],
    kind: SupportKind,
    precalibrated: bool,
) -> (f32, f32) {
    if precalibrated || heights.is_empty() {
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
    let (threshold, target_span) = match kind {
        SupportKind::HotPressCotton => (0.28, 0.32),
        SupportKind::WarmCreamCotton => (0.52, 0.58),
        SupportKind::ColdPressCotton => (0.70, 0.76),
        SupportKind::RoughCotton => (0.80, 0.86),
    };
    let gain = if span < threshold {
        (target_span / span).clamp(1.0, 2.8)
    } else {
        1.0
    };
    (center, gain)
}

#[inline]
fn hash21_periodic(ix: u32, iy: u32, period: u32, seed: u32) -> f32 {
    let x = ix % period;
    let y = iy % period;
    let mut n = x
        .wrapping_mul(374_761_393)
        .wrapping_add(y.wrapping_mul(668_265_263))
        .wrapping_add(seed.wrapping_mul(2_246_822_519));
    n = (n ^ (n >> 13)).wrapping_mul(1_274_126_177);
    n ^= n >> 16;
    ((n & 0x00FF_FFFF) as f32) / 16_777_215.0
}

#[inline]
fn periodic_value_noise_2d(u: f32, v: f32, period: u32, seed: u32) -> f32 {
    let px = (u - u.floor()) * period as f32;
    let py = (v - v.floor()) * period as f32;
    let ix = (px.floor() as u32) % period;
    let iy = (py.floor() as u32) % period;
    let fx = px - px.floor();
    let fy = py - py.floor();
    let sx = fx * fx * (3.0 - 2.0 * fx);
    let sy = fy * fy * (3.0 - 2.0 * fy);

    let a = hash21_periodic(ix, iy, period, seed);
    let b = hash21_periodic(ix + 1, iy, period, seed);
    let c = hash21_periodic(ix, iy + 1, period, seed);
    let d = hash21_periodic(ix + 1, iy + 1, period, seed);
    let row0 = a + (b - a) * sx;
    let row1 = c + (d - c) * sx;
    row0 + (row1 - row0) * sy
}

#[inline]
fn periodic_low_freq_sheet_variation(u: f32, v: f32, seed: u32) -> f32 {
    // Periods (8, 21, 47) over 286 mm match (0.0280, 0.0734, 0.1643) cycles/mm seamlessly.
    let n1 = periodic_value_noise_2d(u, v, 8, seed ^ 0x19B4_A31D);
    let n2 = periodic_value_noise_2d(u + 0.173, v + 0.091, 21, seed ^ 0x5E21_74A9);
    let n3 = periodic_value_noise_2d(u + 0.037, v + 0.294, 47, seed ^ 0x8F4C_103B);
    (0.50 * n1 + 0.32 * n2 + 0.18 * n3).clamp(0.0, 1.0)
}

/// Extract a tileable `256x256` local fiber orientation nematic tensor `(c2, s2)` from the
/// support heightfield structure tensor (tangent perpendicular to height gradients), gently
/// blended with low-frequency cellulose grain direction so even smooth/hot-press supports
/// exhibit organic directional fiber preference.
fn compute_fiber_anisotropy_map(w: u32, h: u32, heights: &[u16], seed: u32) -> Vec<[u8; 2]> {
    let n = MACRO_NOISE_TEXTURE_SIZE as usize;
    let total = n * n;
    let mut jxx = vec![0.0f32; total];
    let mut jxy = vec![0.0f32; total];
    let mut jyy = vec![0.0f32; total];

    let wi = w as usize;
    let hi = h as usize;
    let threads = std::thread::available_parallelism()
        .map(|t| t.get())
        .unwrap_or(4)
        .clamp(1, 8)
        .min(n);

    if wi >= 2 && hi >= 2 && heights.len() == wi * hi {
        let inv_65535 = 0.5 / 65535.0;
        let exact_div = wi.is_multiple_of(n) && hi.is_multiple_of(n);
        if exact_div {
            let sx = wi / n;
            let sy = hi / n;
            let inv_cnt = 1.0 / (sx * sy) as f32;
            let chunk_rows = n.div_ceil(threads);
            let chunk_elems = chunk_rows * n;
            std::thread::scope(|scope| {
                for (ci, ((cxx, cxy), cyy)) in jxx
                    .chunks_mut(chunk_elems)
                    .zip(jxy.chunks_mut(chunk_elems))
                    .zip(jyy.chunks_mut(chunk_elems))
                    .enumerate()
                {
                    let by_start = ci * chunk_rows;
                    let rows_here = cxx.len() / n;
                    scope.spawn(move || {
                        for lby in 0..rows_here {
                            let by = by_start + lby;
                            let out_off = lby * n;
                            let y0 = by * sy;
                            for y in y0..y0 + sy {
                                let ym = if y == 0 { hi - 1 } else { y - 1 };
                                let yp = if y + 1 == hi { 0 } else { y + 1 };
                                let row = y * wi;
                                let row_m = ym * wi;
                                let row_p = yp * wi;
                                for bx in 0..n {
                                    let x0 = bx * sx;
                                    let mut acc_xx = 0.0f32;
                                    let mut acc_xy = 0.0f32;
                                    let mut acc_yy = 0.0f32;
                                    for x in x0..x0 + sx {
                                        let xm = if x == 0 { wi - 1 } else { x - 1 };
                                        let xp = if x + 1 == wi { 0 } else { x + 1 };
                                        let gx = (heights[row + xp] as f32
                                            - heights[row + xm] as f32)
                                            * inv_65535;
                                        let gy = (heights[row_p + x] as f32
                                            - heights[row_m + x] as f32)
                                            * inv_65535;
                                        acc_xx += gx * gx;
                                        acc_xy += gx * gy;
                                        acc_yy += gy * gy;
                                    }
                                    cxx[out_off + bx] += acc_xx;
                                    cxy[out_off + bx] += acc_xy;
                                    cyy[out_off + bx] += acc_yy;
                                }
                            }
                            for bx in 0..n {
                                cxx[out_off + bx] *= inv_cnt;
                                cxy[out_off + bx] *= inv_cnt;
                                cyy[out_off + bx] *= inv_cnt;
                            }
                        }
                    });
                }
            });
        } else {
            let mut counts = vec![0u32; total];
            for y in 0..hi {
                let ym = if y == 0 { hi - 1 } else { y - 1 };
                let yp = if y + 1 == hi { 0 } else { y + 1 };
                let by = (y * n) / hi;
                let row = y * wi;
                let row_m = ym * wi;
                let row_p = yp * wi;
                for x in 0..wi {
                    let xm = if x == 0 { wi - 1 } else { x - 1 };
                    let xp = if x + 1 == wi { 0 } else { x + 1 };
                    let gx = (heights[row + xp] as f32 - heights[row + xm] as f32) * inv_65535;
                    let gy = (heights[row_p + x] as f32 - heights[row_m + x] as f32) * inv_65535;
                    let bx = (x * n) / wi;
                    let dst = by * n + bx;
                    jxx[dst] += gx * gx;
                    jxy[dst] += gx * gy;
                    jyy[dst] += gy * gy;
                    counts[dst] += 1;
                }
            }
            for i in 0..total {
                if counts[i] > 0 {
                    let inv = 1.0 / counts[i] as f32;
                    jxx[i] *= inv;
                    jxy[i] *= inv;
                    jyy[i] *= inv;
                }
            }
        }

        // Two periodic 3x3 smoothing passes (parallelized across rows, zero inner modulo).
        let mut txx = vec![0.0f32; total];
        let mut txy = vec![0.0f32; total];
        let mut tyy = vec![0.0f32; total];
        let chunk_rows = n.div_ceil(threads);
        let chunk_elems = chunk_rows * n;
        for _ in 0..2 {
            let rxx: &[f32] = &jxx;
            let rxy: &[f32] = &jxy;
            let ryy: &[f32] = &jyy;
            std::thread::scope(|scope| {
                for (ci, ((oxx, oxy), oyy)) in txx
                    .chunks_mut(chunk_elems)
                    .zip(txy.chunks_mut(chunk_elems))
                    .zip(tyy.chunks_mut(chunk_elems))
                    .enumerate()
                {
                    let y_start = ci * chunk_rows;
                    let rows_here = oxx.len() / n;
                    scope.spawn(move || {
                        let inv9 = 1.0 / 9.0;
                        for ly in 0..rows_here {
                            let y = y_start + ly;
                            let ym = if y == 0 { n - 1 } else { y - 1 };
                            let yp = if y + 1 == n { 0 } else { y + 1 };
                            let rm = ym * n;
                            let rc = y * n;
                            let rp = yp * n;
                            let dst_row = ly * n;
                            for x in 0..n {
                                let xm = if x == 0 { n - 1 } else { x - 1 };
                                let xp = if x + 1 == n { 0 } else { x + 1 };
                                oxx[dst_row + x] = (rxx[rm + xm]
                                    + rxx[rm + x]
                                    + rxx[rm + xp]
                                    + rxx[rc + xm]
                                    + rxx[rc + x]
                                    + rxx[rc + xp]
                                    + rxx[rp + xm]
                                    + rxx[rp + x]
                                    + rxx[rp + xp])
                                    * inv9;
                                oxy[dst_row + x] = (rxy[rm + xm]
                                    + rxy[rm + x]
                                    + rxy[rm + xp]
                                    + rxy[rc + xm]
                                    + rxy[rc + x]
                                    + rxy[rc + xp]
                                    + rxy[rp + xm]
                                    + rxy[rp + x]
                                    + rxy[rp + xp])
                                    * inv9;
                                oyy[dst_row + x] = (ryy[rm + xm]
                                    + ryy[rm + x]
                                    + ryy[rm + xp]
                                    + ryy[rc + xm]
                                    + ryy[rc + x]
                                    + ryy[rc + xp]
                                    + ryy[rp + xm]
                                    + ryy[rp + x]
                                    + ryy[rp + xp])
                                    * inv9;
                            }
                        }
                    });
                }
            });
            core::mem::swap(&mut jxx, &mut txx);
            core::mem::swap(&mut jxy, &mut txy);
            core::mem::swap(&mut jyy, &mut tyy);
        }
    }

    let inv_n = 1.0 / n as f32;
    let mut out = vec![[128u8, 128u8]; total];
    let chunk_rows = n.div_ceil(threads);
    let chunk_elems = chunk_rows * n;
    let jxx_ref: &[f32] = &jxx;
    let jxy_ref: &[f32] = &jxy;
    let jyy_ref: &[f32] = &jyy;
    std::thread::scope(|scope| {
        for (ci, out_chunk) in out.chunks_mut(chunk_elems).enumerate() {
            let y_start = ci * chunk_rows;
            let rows_here = out_chunk.len() / n;
            scope.spawn(move || {
                for ly in 0..rows_here {
                    let y = y_start + ly;
                    let v = (y as f32 + 0.5) * inv_n;
                    let row_global = y * n;
                    let row_local = ly * n;
                    for x in 0..n {
                        let u = (x as f32 + 0.5) * inv_n;
                        let idx = row_global + x;
                        let trace = jxx_ref[idx] + jyy_ref[idx];
                        let (st_c2, st_s2) = if trace > 1e-9 {
                            let d1 = jyy_ref[idx] - jxx_ref[idx];
                            let d2 = -2.0 * jxy_ref[idx];
                            let mag = d1.hypot(d2);
                            let coh = (mag / trace).clamp(0.0, 1.0);
                            if mag > 1e-12 {
                                (coh * (d1 / mag), coh * (d2 / mag))
                            } else {
                                (0.0, 0.0)
                            }
                        } else {
                            (0.0, 0.0)
                        };

                        let grain_theta = periodic_value_noise_2d(u, v, 11, seed ^ 0x6A09_E667)
                            * core::f32::consts::TAU;
                        let (gs, gc) = (2.0 * grain_theta).sin_cos();
                        let gr_c2 = gc * 0.45;
                        let gr_s2 = gs * 0.45;

                        let mut c2 = 0.72 * st_c2 + 0.28 * gr_c2;
                        let mut s2 = 0.72 * st_s2 + 0.28 * gr_s2;
                        let mag = c2.hypot(s2);
                        if mag > 0.85 {
                            let scale = 0.85 / mag;
                            c2 *= scale;
                            s2 *= scale;
                        }
                        let b_u8 = ((0.5 + 0.5 * c2).clamp(0.0, 1.0) * 255.0 + 0.5) as u8;
                        let a_u8 = ((0.5 + 0.5 * s2).clamp(0.0, 1.0) * 255.0 + 0.5) as u8;
                        out_chunk[row_local + x] = [b_u8, a_u8];
                    }
                }
            });
        }
    });
    out
}

fn bake_macro_noise_rgba8(seed: u32, fiber_aniso_ba: &[[u8; 2]]) -> Vec<u8> {
    let n = MACRO_NOISE_TEXTURE_SIZE as usize;
    let inv_n = 1.0 / n as f32;
    let mut out = vec![0u8; n * n * 4];
    let threads = std::thread::available_parallelism()
        .map(|t| t.get())
        .unwrap_or(4)
        .clamp(1, 8)
        .min(n);
    let chunk_rows = n.div_ceil(threads);
    let chunk_bytes = chunk_rows * n * 4;
    std::thread::scope(|scope| {
        for (ci, out_chunk) in out.chunks_mut(chunk_bytes).enumerate() {
            let y_start = ci * chunk_rows;
            let rows_here = out_chunk.len() / (n * 4);
            scope.spawn(move || {
                for ly in 0..rows_here {
                    let y = y_start + ly;
                    let v = (y as f32 + 0.5) * inv_n;
                    let row_global = y * n;
                    let row_out = ly * n * 4;
                    for x in 0..n {
                        let u = (x as f32 + 0.5) * inv_n;
                        let idx = row_global + x;
                        let macro_primary = periodic_low_freq_sheet_variation(u, v, seed);
                        let macro_tone = periodic_low_freq_sheet_variation(u, v, seed ^ 0x7712);
                        let [b_u8, a_u8] = fiber_aniso_ba[idx];
                        let base = row_out + x * 4;
                        out_chunk[base] = (macro_primary * 255.0 + 0.5) as u8;
                        out_chunk[base + 1] = (macro_tone * 255.0 + 0.5) as u8;
                        out_chunk[base + 2] = b_u8;
                        out_chunk[base + 3] = a_u8;
                    }
                }
            });
        }
    });
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use engine_core::{ProceduralCottonSupport, SupportKind, SUPPORT_TEXTURE_SIZE};

    /// Measure `(p02, p98, span)` on a `u16` heightfield mapped through the exact WGSL shader
    /// calibration formula (`common.wgsl:270`): `clamp(0.5 + (raw_h - bias) * gain, 0.02, 0.98)`.
    fn eval_gpu_height_percentiles(heights: &[u16], bias: f32, gain: f32) -> (f32, f32, f32) {
        let mut hist = [0u32; 1024];
        for &v in heights {
            let raw_h = v as f32 / 65535.0;
            let gpu_h = (0.5 + (raw_h - bias) * gain).clamp(0.02, 0.98);
            let bin = ((gpu_h * 1023.0).round() as usize).min(1023);
            hist[bin] += 1;
        }
        let total = heights.len() as u32;
        let lo_target = total / 50;
        let hi_target = total - lo_target;
        let mut acc = 0u32;
        let mut p02 = 0.0f32;
        let mut p98 = 1.0f32;
        let mut found_lo = false;
        for (bin, &count) in hist.iter().enumerate() {
            acc += count;
            if !found_lo && acc >= lo_target {
                p02 = bin as f32 / 1023.0;
                found_lo = true;
            }
            if acc >= hi_target {
                p98 = bin as f32 / 1023.0;
                break;
            }
        }
        (p02, p98, p98 - p02)
    }

    #[test]
    fn gpu_height_calibration_preserves_distinct_relief_for_all_four_supports() {
        let px_per_mm = 7.88;
        let seed = 0x51A7_E90D;

        let mut spans = [0.0f32; 4];
        for (idx, kind) in [
            SupportKind::HotPressCotton,
            SupportKind::WarmCreamCotton,
            SupportKind::ColdPressCotton,
            SupportKind::RoughCotton,
        ]
        .into_iter()
        .enumerate()
        {
            let desc = SupportDescriptor::for_kind(kind, px_per_mm, kind.default_warmth(), seed);
            let paper = ProceduralCottonSupport::generate(SUPPORT_TEXTURE_SIZE, desc);
            let heights = paper.height_r16_unorm();
            let (raw_p02, raw_p98, raw_span) = eval_gpu_height_percentiles(heights, 0.5, 1.0);
            let (bias, gain) = compute_height_calibration(
                heights,
                paper.descriptor().kind,
                paper.has_calibrated_height_range(),
            );
            let (gpu_p02, gpu_p98, gpu_span) = eval_gpu_height_percentiles(heights, bias, gain);
            eprintln!(
                "{kind:?}: raw=[{raw_p02:.4}, {raw_p98:.4}] (span={raw_span:.4}) | \
                 cal=(bias={bias:.4}, gain={gain:.4}) -> gpu=[{gpu_p02:.4}, {gpu_p98:.4}] (span={gpu_span:.4})"
            );
            spans[idx] = gpu_span;
        }

        let [span_hot, span_warm, span_cold, span_rough] = spans;
        assert!(
            span_hot <= 0.45,
            "HotPressCotton calendered relief must stay fine (<= 0.45), got {span_hot:.4}"
        );
        assert!(
            span_hot < 0.65 * span_cold,
            "HotPressCotton ({span_hot:.4}) must have < 65% of ColdPressCotton GPU span ({span_cold:.4})"
        );
        assert!(
            0.65 * span_cold < span_rough && span_cold < span_rough,
            "RoughCotton ({span_rough:.4}) must have deeper GPU span than ColdPressCotton ({span_cold:.4})"
        );
        assert!(
            span_warm > span_hot + 0.15 && span_warm < span_cold - 0.08,
            "WarmCreamCotton ({span_warm:.4}) must retain intermediate relief between HotPress ({span_hot:.4}) and ColdPress ({span_cold:.4})"
        );
    }

    #[test]
    fn uncalibrated_external_maps_normalize_toward_kind_target_span_and_handle_empty() {
        use engine_core::Cc0SupportMap;

        assert_eq!(
            compute_height_calibration(&[], SupportKind::ColdPressCotton, false),
            (0.5, 1.0)
        );

        // Synthetic compressed photometric scan in [0.35, 0.65] (span ~0.29).
        let w = 64u32;
        let h = 64u32;
        let n = (w * h) as usize;
        let heights: Vec<u16> = (0..n)
            .map(|i| {
                let t = (i as f32) / ((n - 1) as f32);
                let v = 0.35 + 0.30 * t;
                (v * 65535.0 + 0.5) as u16
            })
            .collect();
        let aux = vec![[140u8, 80u8]; n];

        let mut spans = [0.0f32; 4];
        for (idx, kind) in [
            SupportKind::HotPressCotton,
            SupportKind::WarmCreamCotton,
            SupportKind::ColdPressCotton,
            SupportKind::RoughCotton,
        ]
        .into_iter()
        .enumerate()
        {
            let desc = SupportDescriptor::for_kind(kind, 7.88, kind.default_warmth(), 1);
            let map = Cc0SupportMap::from_raw_r16_and_aux(w, h, heights.clone(), aux.clone(), desc)
                .expect("valid synthetic Cc0SupportMap");
            assert!(
                !map.has_calibrated_height_range(),
                "external Cc0SupportMap defaults to uncalibrated"
            );
            let (bias, gain) = compute_height_calibration(
                map.height_r16_unorm(),
                map.descriptor().kind,
                map.has_calibrated_height_range(),
            );
            let (_, _, gpu_span) = eval_gpu_height_percentiles(map.height_r16_unorm(), bias, gain);
            spans[idx] = gpu_span;
        }
        let [hot, warm, cold, rough] = spans;
        assert!(
            hot <= 0.40 && hot < warm && warm < cold && cold <= rough,
            "uncalibrated external scans must preserve per-kind relief ordering: \
             hot={hot:.4}, warm={warm:.4}, cold={cold:.4}, rough={rough:.4}"
        );
    }
}
