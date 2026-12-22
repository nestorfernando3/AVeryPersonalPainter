//! Owns the `wgpu` runtime (`Instance`, `Device`, `Queue`, optional `SurfaceContext`),
//! non-panicking device-lost / uncaptured-error telemetry, blocking staging readback helper,
//! and optional `TIMESTAMP_QUERY` GPU pass profiler.

use core::ffi::c_void;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use serde::Serialize;

use crate::{DisplayColorSpace, EngineError};

const TIMESTAMP_QUERY_COUNT: u32 = 14;
const TIMESTAMP_BUFFER_BYTES: u64 = (TIMESTAMP_QUERY_COUNT as u64) * 8;

pub(crate) const TS_MASK_COMPOSITE: u16 = 1 << 0;
pub(crate) const TS_MASK_MIPMAP: u16 = 1 << 1;
pub(crate) const TS_MASK_VIEWPORT: u16 = 1 << 2;
pub(crate) const TS_MASK_FILTER_DIRTY: u16 = 1 << 3;
pub(crate) const TS_MASK_FLUID_HALF: u16 = 1 << 4;
pub(crate) const TS_MASK_FLUID_FULL: u16 = 1 << 5;
pub(crate) const TS_MASK_PIGMENT: u16 = 1 << 6;

/// Optional GPU pass timings collected via `wgpu::Features::TIMESTAMP_QUERY` when enabled (`BL-001b`).
#[derive(Copy, Clone, Debug, Default, PartialEq, Serialize)]
pub struct GpuPassTimings {
    pub fluid_half_ms: f64,
    pub fluid_full_ms: f64,
    pub pigment_ms: f64,
    pub filter_dirty_ms: f64,
    pub composite_ms: f64,
    pub mipmap_ms: f64,
    pub viewport_ms: f64,
    pub total_gpu_ms: f64,
    pub sample_count: u64,
}

/// Shared blocking GPU->CPU staging buffer readback helper deduplicating `map_async` + `mpsc` + `device.poll`.
/// Always checks `device.poll(...)`, validates the mapping callback, and unmaps the buffer before returning.
pub(crate) fn read_buffer_blocking<R, F>(
    device: &wgpu::Device,
    buffer: &wgpu::Buffer,
    label: &str,
    f: F,
) -> Result<R, EngineError>
where
    F: FnOnce(&[u8]) -> Result<R, EngineError>,
{
    let (tx, rx) = std::sync::mpsc::channel();
    buffer.slice(..).map_async(wgpu::MapMode::Read, move |res| {
        let _ = tx.send(res);
    });
    if let Err(err) = device.poll(wgpu::PollType::wait_indefinitely()) {
        buffer.unmap();
        return Err(EngineError::Readback(format!(
            "{label} device.poll failed: {err}"
        )));
    }
    match rx.recv() {
        Ok(Ok(())) => {}
        Ok(Err(e)) => {
            buffer.unmap();
            return Err(EngineError::Readback(format!(
                "{label} map_async failed: {e}"
            )));
        }
        Err(e) => {
            buffer.unmap();
            return Err(EngineError::Readback(format!(
                "{label} readback channel error: {e}"
            )));
        }
    }
    let result = {
        let mapped = match buffer.slice(..).get_mapped_range() {
            Ok(m) => m,
            Err(e) => {
                buffer.unmap();
                return Err(EngineError::Readback(format!(
                    "{label} get_mapped_range failed: {e}"
                )));
            }
        };
        f(&mapped)
    };
    buffer.unmap();
    result
}

pub(crate) struct GpuErrorState {
    device_lost: AtomicBool,
    last_error: Mutex<Option<String>>,
}

impl GpuErrorState {
    pub(crate) fn new() -> Self {
        Self {
            device_lost: AtomicBool::new(false),
            last_error: Mutex::new(None),
        }
    }

    pub(crate) fn record_error(&self, msg: String) {
        let mut guard = self.last_error.lock().unwrap_or_else(|e| e.into_inner());
        *guard = Some(msg);
    }

    pub(crate) fn mark_device_lost(&self, msg: String) {
        self.device_lost.store(true, Ordering::Release);
        self.record_error(msg);
    }

    pub(crate) fn is_device_lost(&self) -> bool {
        self.device_lost.load(Ordering::Acquire)
    }

    pub(crate) fn last_error(&self) -> Option<String> {
        self.last_error
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }
}

pub(crate) struct SurfaceContext {
    pub(crate) surface: wgpu::Surface<'static>,
    pub(crate) config: wgpu::SurfaceConfiguration,
    pub(crate) needs_reconfigure: bool,
    pub(crate) surface_supports_transparent_desk: bool,
}

struct TimestampStagingSlot {
    buffer: wgpu::Buffer,
    pending_ready: Option<Arc<AtomicBool>>,
    mask: u16,
}

pub(crate) struct GpuTimestampProfiler {
    pub(crate) query_set: wgpu::QuerySet,
    resolve_buffer: wgpu::Buffer,
    staging_slots: [TimestampStagingSlot; 2],
    next_slot: usize,
    timestamp_period_ns: f64,
    pub(crate) enabled: bool,
    pub(crate) last_timings: GpuPassTimings,
}

impl GpuTimestampProfiler {
    pub(crate) fn new(device: &wgpu::Device, queue: &wgpu::Queue) -> Self {
        let query_set = device.create_query_set(&wgpu::QuerySetDescriptor {
            label: Some("avpp_gpu_timestamp_queries"),
            ty: wgpu::QueryType::Timestamp,
            count: TIMESTAMP_QUERY_COUNT,
        });
        let resolve_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("avpp_gpu_timestamp_resolve"),
            size: TIMESTAMP_BUFFER_BYTES,
            usage: wgpu::BufferUsages::QUERY_RESOLVE | wgpu::BufferUsages::COPY_SRC,
            mapped_at_creation: false,
        });
        let make_slot = |label: &'static str| TimestampStagingSlot {
            buffer: device.create_buffer(&wgpu::BufferDescriptor {
                label: Some(label),
                size: TIMESTAMP_BUFFER_BYTES,
                usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
                mapped_at_creation: false,
            }),
            pending_ready: None,
            mask: 0,
        };
        Self {
            query_set,
            resolve_buffer,
            staging_slots: [
                make_slot("avpp_gpu_timestamp_staging_0"),
                make_slot("avpp_gpu_timestamp_staging_1"),
            ],
            next_slot: 0,
            timestamp_period_ns: queue.get_timestamp_period() as f64,
            enabled: false,
            last_timings: GpuPassTimings::default(),
        }
    }

    pub(crate) fn poll_readbacks(&mut self, device: &wgpu::Device, blocking: bool) {
        if !self.staging_slots.iter().any(|s| s.pending_ready.is_some()) {
            return;
        }
        let poll_ty = if blocking {
            wgpu::PollType::wait_indefinitely()
        } else {
            wgpu::PollType::Poll
        };
        let _ = device.poll(poll_ty);
        for slot in &mut self.staging_slots {
            let ready = slot
                .pending_ready
                .as_ref()
                .is_some_and(|f| f.load(Ordering::Acquire));
            if !ready {
                continue;
            }
            if let Ok(mapped) = slot.buffer.slice(..).get_mapped_range() {
                let ticks: &[u64] = bytemuck::cast_slice(&mapped);
                if ticks.len() >= TIMESTAMP_QUERY_COUNT as usize {
                    let ns_to_ms = self.timestamp_period_ns / 1_000_000.0;
                    let delta_ms = |start: u64, end: u64| -> f64 {
                        if end >= start {
                            (end - start) as f64 * ns_to_ms
                        } else {
                            0.0
                        }
                    };
                    let comp_ms = if (slot.mask & TS_MASK_COMPOSITE) != 0 {
                        delta_ms(ticks[0], ticks[1])
                    } else {
                        0.0
                    };
                    let mip_ms = if (slot.mask & TS_MASK_MIPMAP) != 0 {
                        delta_ms(ticks[2], ticks[3])
                    } else {
                        0.0
                    };
                    let vp_ms = if (slot.mask & TS_MASK_VIEWPORT) != 0 {
                        delta_ms(ticks[4], ticks[5])
                    } else {
                        0.0
                    };
                    let filter_ms = if (slot.mask & TS_MASK_FILTER_DIRTY) != 0 {
                        delta_ms(ticks[6], ticks[7])
                    } else {
                        0.0
                    };
                    let fluid_half_ms = if (slot.mask & TS_MASK_FLUID_HALF) != 0 {
                        delta_ms(ticks[8], ticks[9])
                    } else {
                        0.0
                    };
                    let fluid_full_ms = if (slot.mask & TS_MASK_FLUID_FULL) != 0 {
                        delta_ms(ticks[10], ticks[11])
                    } else {
                        0.0
                    };
                    let pigment_ms = if (slot.mask & TS_MASK_PIGMENT) != 0 {
                        delta_ms(ticks[12], ticks[13])
                    } else {
                        0.0
                    };
                    self.last_timings = GpuPassTimings {
                        fluid_half_ms,
                        fluid_full_ms,
                        pigment_ms,
                        filter_dirty_ms: filter_ms,
                        composite_ms: comp_ms,
                        mipmap_ms: mip_ms,
                        viewport_ms: vp_ms,
                        total_gpu_ms: fluid_half_ms
                            + fluid_full_ms
                            + pigment_ms
                            + filter_ms
                            + comp_ms
                            + mip_ms
                            + vp_ms,
                        sample_count: self.last_timings.sample_count.saturating_add(1),
                    };
                }
            }
            slot.buffer.unmap();
            slot.pending_ready = None;
            slot.mask = 0;
        }
    }

    pub(crate) fn encode_resolve(
        &mut self,
        encoder: &mut wgpu::CommandEncoder,
        mask: u16,
    ) -> Option<usize> {
        if !self.enabled || mask == 0 {
            return None;
        }
        for offset in 0..2 {
            let idx = (self.next_slot + offset) % 2;
            if self.staging_slots[idx].pending_ready.is_none() {
                encoder.resolve_query_set(
                    &self.query_set,
                    0..TIMESTAMP_QUERY_COUNT,
                    &self.resolve_buffer,
                    0,
                );
                encoder.copy_buffer_to_buffer(
                    &self.resolve_buffer,
                    0,
                    &self.staging_slots[idx].buffer,
                    0,
                    TIMESTAMP_BUFFER_BYTES,
                );
                self.staging_slots[idx].mask = mask;
                self.next_slot = (idx + 1) % 2;
                return Some(idx);
            }
        }
        None
    }

    pub(crate) fn arm_slot(&mut self, slot_idx: usize) {
        let ready = Arc::new(AtomicBool::new(false));
        let ready_cb = Arc::clone(&ready);
        self.staging_slots[slot_idx]
            .buffer
            .slice(..)
            .map_async(wgpu::MapMode::Read, move |_res| {
                ready_cb.store(true, Ordering::Release);
            });
        self.staging_slots[slot_idx].pending_ready = Some(ready);
    }
}

/// Encapsulated wgpu runtime context owned by [`crate::WatercolorEngine`].
pub(crate) struct GpuContext {
    _instance: wgpu::Instance,
    pub(crate) device: wgpu::Device,
    pub(crate) queue: wgpu::Queue,
    pub(crate) adapter_name: String,
    pub(crate) errors: Arc<GpuErrorState>,
    pub(crate) surface_ctx: Option<SurfaceContext>,
    pub(crate) profiler: Option<GpuTimestampProfiler>,
}

impl GpuContext {
    /// Initialize `wgpu` instance, optional `CAMetalLayer` surface, adapter, device, queue,
    /// error/device-lost callbacks, and optional timestamp profiler.
    ///
    /// # Safety
    /// If `metal_layer_ptr` is `Some(ptr)`, `ptr` must be a valid, live `CAMetalLayer` pointer
    /// outliving the returned [`GpuContext`].
    pub(crate) unsafe fn new(
        metal_layer_ptr: Option<*mut c_void>,
        surface_width: u32,
        surface_height: u32,
    ) -> Result<Self, EngineError> {
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle());

        let surface: Option<wgpu::Surface<'static>> = if let Some(layer_ptr) = metal_layer_ptr {
            #[cfg(any(target_os = "macos", target_os = "ios"))]
            {
                // SAFETY: Caller guarantees `layer_ptr` is a live `CAMetalLayer` pointer outliving `GpuContext`.
                let s = unsafe {
                    instance.create_surface_unsafe(wgpu::SurfaceTargetUnsafe::CoreAnimationLayer(
                        layer_ptr,
                    ))
                }?;
                Some(s)
            }
            #[cfg(not(any(target_os = "macos", target_os = "ios")))]
            {
                let _ = layer_ptr;
                return Err(EngineError::Io(
                    "CoreAnimationLayer surface is only supported on macOS/iOS".to_string(),
                ));
            }
        } else {
            None
        };

        let adapter = pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions {
            power_preference: wgpu::PowerPreference::HighPerformance,
            compatible_surface: surface.as_ref(),
            force_fallback_adapter: false,
            apply_limit_buckets: false,
        }))
        .map_err(|_| EngineError::NoAdapter)?;

        let adapter_name = adapter.get_info().name;
        let optional_features = adapter.features()
            & (wgpu::Features::TEXTURE_FORMAT_16BIT_NORM | wgpu::Features::TIMESTAMP_QUERY);
        let (device, queue) =
            pollster::block_on(adapter.request_device(&wgpu::DeviceDescriptor {
                label: Some("avpp_watercolor_device"),
                required_features: optional_features,
                required_limits: adapter.limits(),
                experimental_features: wgpu::ExperimentalFeatures::disabled(),
                memory_hints: wgpu::MemoryHints::Performance,
                trace: wgpu::Trace::Off,
                ..Default::default()
            }))?;

        let errors = Arc::new(GpuErrorState::new());
        {
            let err_state = Arc::clone(&errors);
            device.on_uncaptured_error(Arc::new(move |err: wgpu::Error| {
                let msg = format!("wgpu uncaptured error: {err}");
                log::error!("{msg}");
                err_state.record_error(msg);
            }));
        }
        {
            let err_state = Arc::clone(&errors);
            device.set_device_lost_callback(
                move |reason: wgpu::DeviceLostReason, message: String| {
                    let msg = format!("wgpu device lost ({reason:?}): {message}");
                    if reason == wgpu::DeviceLostReason::Destroyed {
                        log::info!("{msg}");
                    } else {
                        log::error!("{msg}");
                    }
                    err_state.mark_device_lost(msg);
                },
            );
        }

        let surface_ctx = if let Some(surface) = surface {
            let caps = surface.get_capabilities(&adapter);
            let format = if caps.formats.contains(&wgpu::TextureFormat::Bgra8UnormSrgb) {
                wgpu::TextureFormat::Bgra8UnormSrgb
            } else {
                caps.formats
                    .iter()
                    .copied()
                    .find(|f| {
                        matches!(
                            f,
                            wgpu::TextureFormat::Bgra8UnormSrgb
                                | wgpu::TextureFormat::Rgba8UnormSrgb
                        )
                    })
                    .or_else(|| caps.formats.first().copied())
                    .ok_or_else(|| {
                        EngineError::Io("surface reported no supported texture formats".to_string())
                    })?
            };
            let color_space = if caps
                .color_spaces(format)
                .contains(wgpu::SurfaceColorSpaces::DISPLAY_P3)
            {
                wgpu::SurfaceColorSpace::DisplayP3
            } else {
                wgpu::SurfaceColorSpace::Auto
            };
            let alpha_mode = if caps
                .alpha_modes
                .contains(&wgpu::CompositeAlphaMode::PreMultiplied)
            {
                wgpu::CompositeAlphaMode::PreMultiplied
            } else if caps
                .alpha_modes
                .contains(&wgpu::CompositeAlphaMode::PostMultiplied)
            {
                wgpu::CompositeAlphaMode::PostMultiplied
            } else {
                caps.alpha_modes
                    .first()
                    .copied()
                    .unwrap_or(wgpu::CompositeAlphaMode::Auto)
            };
            let surface_supports_transparent_desk = matches!(
                alpha_mode,
                wgpu::CompositeAlphaMode::PreMultiplied | wgpu::CompositeAlphaMode::PostMultiplied
            );
            let present_mode = if caps.present_modes.contains(&wgpu::PresentMode::Fifo) {
                wgpu::PresentMode::Fifo
            } else {
                caps.present_modes
                    .first()
                    .copied()
                    .unwrap_or(wgpu::PresentMode::Fifo)
            };
            let surf_cfg = wgpu::SurfaceConfiguration {
                usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
                format,
                width: surface_width,
                height: surface_height,
                present_mode,
                desired_maximum_frame_latency: 2,
                alpha_mode,
                view_formats: vec![],
                color_space,
            };
            surface.configure(&device, &surf_cfg);
            Some(SurfaceContext {
                surface,
                config: surf_cfg,
                needs_reconfigure: false,
                surface_supports_transparent_desk,
            })
        } else {
            None
        };

        let profiler = if device.features().contains(wgpu::Features::TIMESTAMP_QUERY) {
            Some(GpuTimestampProfiler::new(&device, &queue))
        } else {
            None
        };

        Ok(Self {
            _instance: instance,
            device,
            queue,
            adapter_name,
            errors,
            surface_ctx,
            profiler,
        })
    }

    pub(crate) fn surface_format(&self) -> wgpu::TextureFormat {
        self.surface_ctx
            .as_ref()
            .map(|c| c.config.format)
            .unwrap_or(wgpu::TextureFormat::Bgra8UnormSrgb)
    }

    pub(crate) fn initial_display_color_space(&self) -> DisplayColorSpace {
        match self.surface_ctx.as_ref() {
            Some(ctx) if ctx.config.color_space != wgpu::SurfaceColorSpace::DisplayP3 => {
                DisplayColorSpace::Srgb
            }
            _ => DisplayColorSpace::DisplayP3,
        }
    }

    pub(crate) fn surface_size_or(&self, fallback_w: u32, fallback_h: u32) -> (u32, u32) {
        self.surface_ctx
            .as_ref()
            .map(|ctx| (ctx.config.width, ctx.config.height))
            .unwrap_or((fallback_w, fallback_h))
    }

    pub(crate) fn resize_surface(
        &mut self,
        width: u32,
        height: u32,
    ) -> Option<wgpu::TextureFormat> {
        if let Some(ctx) = self.surface_ctx.as_mut() {
            if ctx.config.width != width || ctx.config.height != height {
                ctx.config.width = width;
                ctx.config.height = height;
                ctx.surface.configure(&self.device, &ctx.config);
                ctx.needs_reconfigure = false;
                return Some(ctx.config.format);
            }
        }
        None
    }

    pub(crate) fn is_device_lost(&self) -> bool {
        self.errors.is_device_lost()
    }

    pub(crate) fn last_error(&self) -> Option<String> {
        self.errors.last_error()
    }

    pub(crate) fn record_error(&self, msg: String) {
        log::error!("{msg}");
        self.errors.record_error(msg);
    }

    pub(crate) fn supports_timestamps(&self) -> bool {
        self.profiler.is_some()
    }

    pub(crate) fn set_profiling_enabled(&mut self, enabled: bool) -> bool {
        if let Some(profiler) = self.profiler.as_mut() {
            profiler.enabled = enabled;
            profiler.enabled
        } else {
            false
        }
    }

    pub(crate) fn profiling_enabled(&self) -> bool {
        self.profiler.as_ref().is_some_and(|p| p.enabled)
    }

    pub(crate) fn last_pass_timings(&self) -> GpuPassTimings {
        self.profiler
            .as_ref()
            .map(|p| p.last_timings)
            .unwrap_or_default()
    }

    pub(crate) fn flush_timings(&mut self) -> GpuPassTimings {
        if let Some(profiler) = self.profiler.as_mut() {
            profiler.poll_readbacks(&self.device, true);
            profiler.last_timings
        } else {
            GpuPassTimings::default()
        }
    }

    pub(crate) fn poll_timings_nonblocking(&mut self) {
        if let Some(profiler) = self.profiler.as_mut() {
            profiler.poll_readbacks(&self.device, false);
        }
    }

    pub(crate) fn timestamp_query_ref(
        &self,
        start: u32,
        end: u32,
    ) -> Option<(&wgpu::QuerySet, u32, u32)> {
        self.profiler
            .as_ref()
            .filter(|p| p.enabled)
            .map(|p| (&p.query_set, start, end))
    }

    pub(crate) fn sim_timestamp_queries(
        &self,
    ) -> Option<engine_media::SimPassTimestampQueries<'_>> {
        self.profiler.as_ref().filter(|p| p.enabled).map(|p| {
            engine_media::SimPassTimestampQueries {
                query_set: &p.query_set,
                fluid_half: (8, 9),
                fluid_full: (10, 11),
                pigment: (12, 13),
            }
        })
    }

    pub(crate) fn encode_timestamp_resolve(
        &mut self,
        encoder: &mut wgpu::CommandEncoder,
        mask: u16,
    ) -> Option<usize> {
        self.profiler
            .as_mut()
            .and_then(|p| p.encode_resolve(encoder, mask))
    }

    pub(crate) fn arm_timestamp_slot(&mut self, slot_idx: usize) {
        if let Some(profiler) = self.profiler.as_mut() {
            profiler.arm_slot(slot_idx);
        }
    }

    /// Share the underlying `wgpu::Instance`/`Device`/`Queue` handles for an isolated headless
    /// replay engine (zero Metal adapter/device init cost and zero surface coupling).
    pub(crate) fn clone_headless(&self) -> Self {
        Self {
            _instance: self._instance.clone(),
            device: self.device.clone(),
            queue: self.queue.clone(),
            adapter_name: self.adapter_name.clone(),
            errors: Arc::new(GpuErrorState::new()),
            surface_ctx: None,
            profiler: None,
        }
    }
}

#[cfg(test)]
mod tests {
    use crate::{EngineConfig, WatercolorEngine};

    #[test]
    fn wgpu_uncaptured_error_and_device_lost_callbacks_record_state_without_panicking() {
        let engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("init headless engine");
        assert!(!engine.is_device_lost());
        assert_eq!(engine.last_gpu_error(), None);

        // 1. Trigger a deliberate wgpu validation error (out-of-bounds buffer copy).
        //    Our `on_uncaptured_error` handler must record it cleanly instead of panicking.
        let small_buf = engine.gpu.device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("small_err_test_buf"),
            size: 16,
            usage: wgpu::BufferUsages::COPY_SRC | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let mut enc = engine
            .gpu
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("deliberate_validation_err"),
            });
        enc.copy_buffer_to_buffer(&small_buf, 0, &small_buf, 0, 64);
        let _ = enc.finish();
        let _ = engine.gpu.device.poll(wgpu::PollType::Poll);

        let err_msg = engine
            .last_gpu_error()
            .expect("uncaptured wgpu validation error must be recorded");
        assert!(
            err_msg.contains("wgpu uncaptured error"),
            "unexpected recorded GPU error: {err_msg}"
        );
        assert!(
            !engine.is_device_lost(),
            "validation error alone must not mark device lost"
        );

        // 2. Destroying the device and draining its queues via `wait_indefinitely` must invoke
        //    `set_device_lost_callback` without panicking and flip `is_device_lost()` to true.
        engine.gpu.device.destroy();
        let _ = engine.gpu.device.poll(wgpu::PollType::wait_indefinitely());
        assert!(
            engine.is_device_lost(),
            "device.destroy() must mark engine.is_device_lost() == true"
        );
        let lost_msg = engine
            .last_gpu_error()
            .expect("device lost message must be recorded");
        assert!(
            lost_msg.contains("wgpu device lost"),
            "unexpected device-lost message: {lost_msg}"
        );
    }
}
