//! wgpu v31 engine runtime, multi-layer independent wet layers (ADR-0003),
//! 16-slot watercolor & insoluble graphite/eraser, 512x512 GPU ceramic mixing tray,
//! true 3-level spectral Display P3 compositor, CoW LZ4 undo/redo, physical sampling,
//! `.avpp` persistence, and 60–120 fps viewport presenter.

mod compositor;
pub mod document;
pub mod history;
pub mod layer_stack;
pub mod snapshot;
mod viewport;

use core::ffi::c_void;
use std::collections::{BTreeMap, HashMap, VecDeque};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use engine_core::{
    kubelka_compose_layers, nnls_match_pigments, recipe_preview_p3, saunderson_apply,
    saunderson_k2_for_water, BrushConfig, BrushDynamics, CanvasSizePreset, ColorP3,
    CustomOpacityLevel, CustomPigmentEntry, EngineTelemetry, ExportFormat, LayerBlendMode,
    LayerInfo, LayerWetState, MixingTrayToolMode, PigmentCatalog, PigmentGpuData, PigmentId,
    PigmentRecipe, PigmentSetKind, ProceduralColdPressSupport, SampledRecipeResult, Spectral8,
    SpectralPair, StudioTheme, SupportDescriptor, SupportKind, ToolKind, ViewportSafeInsets,
    MAX_PIGMENT_SLOTS, SUPPORT_TEXTURE_SIZE,
};
use engine_media::{
    create_pigment_table_buffer, snap_logical_point_into_nearest_well, tile_grid_dims,
    write_pigment_table_buffer, CeramicMixingTray, DryingMode, MediumModule, SupportGpuResources,
    TileChannelKind, WatercolorMedium, WatercolorPipelines, WatercolorSimParams, MIXING_TRAY_SIZE,
    MIXING_TRAY_WELL_CENTERS, MIXING_TRAY_WELL_COUNT, UNALLOCATED_SLOT,
};
use engine_stroke::{
    FootprintDab, PressureCurvePreset, PressureSpline, StabilizationMode, StrokePhase,
    StrokePipeline, StrokePipelineConfig, StrokeSample,
};
use glam::Vec2;
use half::f16;
use thiserror::Error;

use crate::compositor::SpectralCompositor;
use crate::history::{decompress_tile_delta_checked, UndoHistory};
use crate::layer_stack::LayerStack;
use crate::snapshot::{
    AvppArchiveData, CompressedTilePayload, DocumentManifest, LayerTileArchive, MixingTraySnapshot,
    SnapshotChannel, StructuralStateSnapshot, TileChannelKey, UndoDelta,
};
use crate::viewport::ViewportRenderer;

/// Display visualization mode for the canvas viewport.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum RenderMode {
    /// Natural studio paper + oblique lighting + wet specular sheen.
    #[default]
    StudioPaper = 0,
    /// On-demand auxiliary moisture heat/overlay map.
    MoistureMap = 1,
}

impl RenderMode {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::MoistureMap,
            _ => Self::StudioPaper,
        }
    }
}

/// Target display color space for viewport presentation.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum DisplayColorSpace {
    /// Wide-gamut Apple Display P3 output (matches Display P3 `CAMetalLayer` surfaces).
    #[default]
    DisplayP3 = 0,
    /// Standard sRGB / Rec.709 display output (converts Linear Display P3 -> Linear sRGB and
    /// clamps to prevent oversaturation on non-P3 displays).
    Srgb = 1,
}

impl DisplayColorSpace {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::Srgb,
            _ => Self::DisplayP3,
        }
    }
}

/// Default soft VRAM residency budget for inactive GPU layers (512 MiB — safe on 8 GB unified-memory Macs).
pub const DEFAULT_INACTIVE_LAYER_VRAM_BUDGET_BYTES: u64 = 512 * 1024 * 1024;
/// Default memory-aware total VRAM budget ceiling for layer creation (3 GiB).
pub const DEFAULT_MAX_TOTAL_VRAM_BUDGET_BYTES: u64 = 3 * 1024 * 1024 * 1024;

/// Optional GPU pass timings collected via `wgpu::Features::TIMESTAMP_QUERY` when enabled.
#[derive(Copy, Clone, Debug, Default, PartialEq)]
pub struct GpuPassTimings {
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

/// Camera transform for smooth 60–120 fps pan, zoom, free rotation, horizontal flip,
/// and optional safe margins for floating studio chrome.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct ViewportTransform {
    pub pan_x: f32,
    pub pan_y: f32,
    pub zoom: f32,
    pub rotation_rad: f32,
    pub flip_x: bool,
    pub safe_insets: ViewportSafeInsets,
}

impl Default for ViewportTransform {
    fn default() -> Self {
        Self {
            pan_x: 0.0,
            pan_y: 0.0,
            zoom: 1.0,
            rotation_rad: 0.0,
            flip_x: false,
            safe_insets: ViewportSafeInsets::default(),
        }
    }
}

impl ViewportTransform {
    /// Exact screen-to-canvas inverse transform matching `viewport.wgsl` and macOS `CanvasNSView`.
    pub fn screen_to_canvas(self, screen_px: Vec2, view_size: Vec2, canvas_size: Vec2) -> Vec2 {
        let insets = self.safe_insets.sanitized();
        let safe_w = (view_size.x - insets.left - insets.right).max(64.0);
        let safe_h = (view_size.y - insets.top - insets.bottom).max(64.0);
        let safe_center = Vec2::new(insets.left + safe_w * 0.5, insets.top + safe_h * 0.5);
        let fit_scale =
            0.90 * (safe_w / canvas_size.x.max(1.0)).min(safe_h / canvas_size.y.max(1.0));
        let eff_scale = (fit_scale * self.zoom.max(0.05)).max(1e-4);
        let mut d = (screen_px - safe_center) / eff_scale;
        if self.flip_x {
            d.x = -d.x;
        }
        let (s, c) = self.rotation_rad.sin_cos();
        let r = Vec2::new(d.x * c + d.y * s, -d.x * s + d.y * c);
        canvas_size * 0.5 + r - Vec2::new(self.pan_x, self.pan_y)
    }

    /// Exact physical canvas-to-screen scale factor matching `viewport.wgsl` (`eff_scale`).
    pub fn effective_scale_physical(
        self,
        view_size_px: Vec2,
        canvas_size: Vec2,
        scale_factor: f32,
    ) -> f32 {
        let sf = scale_factor.max(1.0);
        let insets = self.safe_insets.sanitized();
        let safe_w = (view_size_px.x - (insets.left + insets.right) * sf).max(64.0);
        let safe_h = (view_size_px.y - (insets.top + insets.bottom) * sf).max(64.0);
        let fit_scale =
            0.90 * (safe_w / canvas_size.x.max(1.0)).min(safe_h / canvas_size.y.max(1.0));
        (fit_scale * self.zoom.max(0.05)).max(1e-4)
    }
}

/// Initialization configuration for [`WatercolorEngine`].
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct EngineConfig {
    pub canvas_preset: CanvasSizePreset,
    pub surface_width: u32,
    pub surface_height: u32,
    pub scale_factor: f32,
    pub paper_seed: u64,
}

impl Default for EngineConfig {
    fn default() -> Self {
        Self {
            canvas_preset: CanvasSizePreset::Canvas2K,
            surface_width: 1440,
            surface_height: 900,
            scale_factor: 2.0,
            paper_seed: 0x51A7_E90D,
        }
    }
}

/// Errors returned by GPU initialization or rendering.
#[derive(Debug, Error)]
pub enum EngineError {
    #[error("no compatible wgpu adapter found")]
    NoAdapter,
    #[error("failed to request wgpu device: {0}")]
    RequestDevice(#[from] wgpu::RequestDeviceError),
    #[error("failed to create wgpu surface: {0}")]
    CreateSurface(#[from] wgpu::CreateSurfaceError),
    #[error("invalid null CAMetalLayer pointer")]
    NullLayerPointer,
    #[error("failed to read back rendered frame: {0}")]
    Readback(String),
    #[error("document or image I/O error: {0}")]
    Io(String),
}

struct GpuErrorState {
    device_lost: AtomicBool,
    last_error: Mutex<Option<String>>,
}

impl GpuErrorState {
    fn new() -> Self {
        Self {
            device_lost: AtomicBool::new(false),
            last_error: Mutex::new(None),
        }
    }

    fn record_error(&self, msg: String) {
        let mut guard = self.last_error.lock().unwrap_or_else(|e| e.into_inner());
        *guard = Some(msg);
    }

    fn mark_device_lost(&self, msg: String) {
        self.device_lost.store(true, Ordering::Release);
        self.record_error(msg);
    }
}

struct SurfaceContext {
    surface: wgpu::Surface<'static>,
    config: wgpu::SurfaceConfiguration,
    needs_reconfigure: bool,
    surface_supports_transparent_desk: bool,
}

/// LZ4-compressed CPU RAM archive of an evicted inactive layer's GPU tiles (ADR-0004/0005).
struct PagedLayerArchive {
    tiles_lz4: Vec<((u32, TileChannelKind), Vec<u8>)>,
    non_empty_tiles: Vec<u32>,
    wet_state: LayerWetState,
    has_graphite: bool,
    has_paint: bool,
    has_bank3_wet_or_settled: bool,
    compressed_bytes: u64,
}

struct LayerState {
    id: u64,
    name: String,
    visible: bool,
    opacity: f32,
    locked: bool,
    blend_mode: LayerBlendMode,
    medium: WatercolorMedium,
    last_used_epoch: u64,
    /// Bit 0 = custom slot 14 painted since last dry bake; Bit 1 = custom slot 15 painted.
    custom_slots_dirty_mask: u8,
    paged_out: Option<PagedLayerArchive>,
}

impl LayerState {
    fn info(&self) -> LayerInfo {
        let (wet_state, has_graphite, has_paint) = if let Some(paged) = self.paged_out.as_ref() {
            (paged.wet_state, paged.has_graphite, paged.has_paint)
        } else {
            (
                self.medium.wet_state(),
                self.medium.tiles().has_any_graphite(),
                self.medium.tiles().has_any_paint(),
            )
        };
        LayerInfo {
            id: self.id,
            name: self.name.clone(),
            visible: self.visible,
            opacity: self.opacity,
            locked: self.locked,
            blend_mode: self.blend_mode,
            wet_state,
            has_graphite,
            has_paint,
        }
    }

    fn non_empty_tile_indices(&self) -> Vec<u32> {
        if let Some(paged) = self.paged_out.as_ref() {
            paged.non_empty_tiles.clone()
        } else {
            self.medium.tiles().non_empty_tile_indices()
        }
    }

    fn has_bank3_wet_or_settled(&self) -> bool {
        if let Some(paged) = self.paged_out.as_ref() {
            paged.has_bank3_wet_or_settled
        } else {
            self.medium.tiles().entries().iter().any(|e| {
                e.wet_conc_slots[3] != UNALLOCATED_SLOT || e.settled_slots[3] != UNALLOCATED_SLOT
            })
        }
    }

    fn is_paged_out(&self) -> bool {
        self.paged_out.is_some()
    }
}

/// Reusable ring pool of `COPY_DST | MAP_READ` staging buffers for non-blocking stroke-end CoW undo.
struct StagingBufferRing {
    free: Vec<wgpu::Buffer>,
    pooled_bytes: u64,
}

const MAX_STAGING_RING_BUFFERS: usize = 8;
const MAX_STAGING_RING_BYTES: u64 = 64 * 1024 * 1024;
const MAX_INFLIGHT_ASYNC_UNDO: usize = 4;

impl StagingBufferRing {
    fn new() -> Self {
        Self {
            free: Vec::with_capacity(MAX_STAGING_RING_BUFFERS),
            pooled_bytes: 0,
        }
    }

    fn acquire(&mut self, device: &wgpu::Device, min_bytes: u64, label: &str) -> wgpu::Buffer {
        let req = min_bytes.max(16);
        let max_reuse = req.saturating_mul(2).max(256 * 1024);
        if let Some((idx, _)) = self
            .free
            .iter()
            .enumerate()
            .filter(|(_, b)| b.size() >= req && b.size() <= max_reuse)
            .min_by_key(|(_, b)| b.size())
        {
            let buf = self.free.swap_remove(idx);
            self.pooled_bytes = self.pooled_bytes.saturating_sub(buf.size());
            return buf;
        }
        device.create_buffer(&wgpu::BufferDescriptor {
            label: Some(label),
            size: req,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        })
    }

    fn release(&mut self, buffer: wgpu::Buffer) {
        let sz = buffer.size();
        if self.free.len() < MAX_STAGING_RING_BUFFERS
            && self.pooled_bytes.saturating_add(sz) <= MAX_STAGING_RING_BYTES
        {
            self.pooled_bytes = self.pooled_bytes.saturating_add(sz);
            self.free.push(buffer);
        }
    }

    fn vram_bytes(&self) -> u64 {
        self.pooled_bytes
    }
}

struct PendingTileCapture {
    staging: wgpu::Buffer,
    entries: Vec<(TileChannelKey, u64, u64)>,
}

struct ArmedStagingCapture {
    staging: wgpu::Buffer,
    entries: Vec<(TileChannelKey, u64, u64)>,
    ready: Arc<AtomicBool>,
    failed: Arc<AtomicBool>,
}

impl ArmedStagingCapture {
    fn arm(cap: PendingTileCapture) -> Self {
        let ready = Arc::new(AtomicBool::new(false));
        let failed = Arc::new(AtomicBool::new(false));
        let ready_cb = Arc::clone(&ready);
        let failed_cb = Arc::clone(&failed);
        cap.staging
            .slice(..)
            .map_async(wgpu::MapMode::Read, move |res| {
                if res.is_err() {
                    failed_cb.store(true, Ordering::Release);
                }
                ready_cb.store(true, Ordering::Release);
            });
        Self {
            staging: cap.staging,
            entries: cap.entries,
            ready,
            failed,
        }
    }

    fn is_ready(&self) -> bool {
        self.ready.load(Ordering::Acquire)
    }

    fn is_failed(&self) -> bool {
        self.failed.load(Ordering::Acquire)
    }
}

struct PendingAsyncUndoCapture {
    label: String,
    before_empty_keys: Vec<TileChannelKey>,
    before_captures: Vec<ArmedStagingCapture>,
    after_capture: Option<ArmedStagingCapture>,
    estimated_bytes: u64,
    staging_bytes: u64,
}

impl PendingAsyncUndoCapture {
    fn is_ready(&self) -> bool {
        self.before_captures
            .iter()
            .all(ArmedStagingCapture::is_ready)
            && self
                .after_capture
                .as_ref()
                .is_none_or(ArmedStagingCapture::is_ready)
    }

    fn any_failed(&self) -> bool {
        self.before_captures
            .iter()
            .any(ArmedStagingCapture::is_failed)
            || self
                .after_capture
                .as_ref()
                .is_some_and(ArmedStagingCapture::is_failed)
    }
}

const TIMESTAMP_QUERY_COUNT: u32 = 6;
const TIMESTAMP_BUFFER_BYTES: u64 = (TIMESTAMP_QUERY_COUNT as u64) * 8;

struct TimestampStagingSlot {
    buffer: wgpu::Buffer,
    pending_ready: Option<Arc<AtomicBool>>,
    mask: u8,
}

struct GpuTimestampProfiler {
    query_set: wgpu::QuerySet,
    resolve_buffer: wgpu::Buffer,
    staging_slots: [TimestampStagingSlot; 2],
    next_slot: usize,
    timestamp_period_ns: f64,
    enabled: bool,
    last_timings: GpuPassTimings,
}

impl GpuTimestampProfiler {
    fn new(device: &wgpu::Device, queue: &wgpu::Queue) -> Self {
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

    fn poll_readbacks(&mut self, device: &wgpu::Device, blocking: bool) {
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
                    let comp_ms = if (slot.mask & 1) != 0 {
                        delta_ms(ticks[0], ticks[1])
                    } else {
                        0.0
                    };
                    let mip_ms = if (slot.mask & 2) != 0 {
                        delta_ms(ticks[2], ticks[3])
                    } else {
                        0.0
                    };
                    let vp_ms = if (slot.mask & 4) != 0 {
                        delta_ms(ticks[4], ticks[5])
                    } else {
                        0.0
                    };
                    self.last_timings = GpuPassTimings {
                        composite_ms: comp_ms,
                        mipmap_ms: mip_ms,
                        viewport_ms: vp_ms,
                        total_gpu_ms: comp_ms + mip_ms + vp_ms,
                        sample_count: self.last_timings.sample_count.saturating_add(1),
                    };
                }
            }
            slot.buffer.unmap();
            slot.pending_ready = None;
            slot.mask = 0;
        }
    }

    fn encode_resolve(&mut self, encoder: &mut wgpu::CommandEncoder, mask: u8) -> Option<usize> {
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

    fn arm_slot(&mut self, slot_idx: usize) {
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

struct ActiveStrokeUndo {
    layer_id: u64,
    label: String,
    dry_media_only: bool,
    captured_tiles: std::collections::HashSet<u32>,
    before_tiles: BTreeMap<TileChannelKey, CompressedTilePayload>,
    pending_before_captures: Vec<PendingTileCapture>,
}

const GRAPHITE_ONLY_CHANNELS: [TileChannelKind; 1] = [TileChannelKind::Graphite];

impl ActiveStrokeUndo {
    fn channels(&self) -> &'static [TileChannelKind] {
        if self.dry_media_only {
            &GRAPHITE_ONLY_CHANNELS
        } else {
            &ALL_TILE_CHANNELS
        }
    }
}

struct BrushPreviewScratch {
    width: u32,
    height: u32,
    support_ptr: usize,
    medium: WatercolorMedium,
}

type RecipePreviewCacheKey = ([u32; MAX_PIGMENT_SLOTS], u32, u32, u32, u32, u64);

fn recipe_preview_cache_key(
    recipe: &PigmentRecipe,
    support_kind: SupportKind,
    support_warmth: f32,
    custom_pigment_gen: u64,
) -> RecipePreviewCacheKey {
    let mut slot_bits = [0u32; MAX_PIGMENT_SLOTS];
    for (dst, &v) in slot_bits.iter_mut().zip(recipe.slots.iter()) {
        *dst = v.to_bits();
    }
    (
        slot_bits,
        recipe.water.to_bits(),
        recipe.load.to_bits(),
        support_kind as u32,
        support_warmth.to_bits(),
        custom_pigment_gen,
    )
}

const ALL_TILE_CHANNELS: [TileChannelKind; 12] = [
    TileChannelKind::DryRt,
    TileChannelKind::SettledBank(0),
    TileChannelKind::SettledBank(1),
    TileChannelKind::SettledBank(2),
    TileChannelKind::SettledBank(3),
    TileChannelKind::Graphite,
    TileChannelKind::FluidHalf,
    TileChannelKind::FluidFull,
    TileChannelKind::WetBank(0),
    TileChannelKind::WetBank(1),
    TileChannelKind::WetBank(2),
    TileChannelKind::WetBank(3),
];

fn to_snapshot_channel(ch: TileChannelKind) -> SnapshotChannel {
    match ch {
        TileChannelKind::DryRt => SnapshotChannel::DryRt,
        TileChannelKind::SettledBank(b) => SnapshotChannel::SettledBank(b),
        TileChannelKind::Graphite => SnapshotChannel::Graphite,
        TileChannelKind::FluidHalf => SnapshotChannel::FluidHalf,
        TileChannelKind::FluidFull => SnapshotChannel::FluidFull,
        TileChannelKind::WetBank(b) => SnapshotChannel::WetBank(b),
    }
}

fn from_snapshot_channel(ch: SnapshotChannel) -> TileChannelKind {
    match ch {
        SnapshotChannel::DryRt => TileChannelKind::DryRt,
        SnapshotChannel::SettledBank(b) => TileChannelKind::SettledBank(b),
        SnapshotChannel::Graphite => TileChannelKind::Graphite,
        SnapshotChannel::FluidHalf => TileChannelKind::FluidHalf,
        SnapshotChannel::FluidFull => TileChannelKind::FluidFull,
        SnapshotChannel::WetBank(b) => TileChannelKind::WetBank(b),
    }
}

/// Main GPU watercolor & mixed-media studio engine (wgpu v31 sparse storage pools,
/// 16-slot WGSL hybrid solver, insoluble graphite/eraser, independent wet layers with
/// 3-level spectral Display P3 cache, 512x512 ceramic mixing tray, CoW LZ4 undo/redo,
/// physical sampling, `.avpp` I/O, and 60–120 fps viewport).
pub struct WatercolorEngine {
    config: EngineConfig,
    brush: BrushConfig,
    viewport: ViewportTransform,
    render_mode: RenderMode,
    studio_theme: StudioTheme,
    display_color_space: DisplayColorSpace,
    stroke_pipeline: StrokePipeline,
    pending_dabs: Vec<FootprintDab>,
    gravity: Vec2,
    drying_paused: bool,
    drying_speed: f32,
    support_kind: SupportKind,
    support_warmth: f32,
    pigment_set: PigmentSetKind,
    catalog: PigmentCatalog,
    custom_pigments: [Option<CustomPigmentEntry>; 2],
    telemetry: EngineTelemetry,

    // wgpu v31 runtime & shared resources
    _instance: wgpu::Instance,
    device: wgpu::Device,
    queue: wgpu::Queue,
    gpu_errors: Arc<GpuErrorState>,
    surface_ctx: Option<SurfaceContext>,
    support_gpu: Arc<SupportGpuResources>,
    support_cache: HashMap<(SupportKind, u64), Arc<SupportGpuResources>>,
    pigment_uniform_buffer: Arc<wgpu::Buffer>,
    pipelines: Arc<WatercolorPipelines>,
    preview_scratch: std::cell::RefCell<Option<BrushPreviewScratch>>,
    support_state_gen: u64,
    custom_pigment_gen: u64,
    cached_recipe_preview_key: RecipePreviewCacheKey,
    cached_recipe_preview_p3: ColorP3,

    // Multi-layer stack (bottom = 0 .. top = len-1), guaranteed non-empty (ADR-0003)
    layers: LayerStack<LayerState>,
    next_layer_id: u64,
    layer_lru_epoch: u64,
    inactive_layer_vram_budget_bytes: u64,
    max_vram_budget_bytes: u64,
    layer_eviction_count: u64,
    layer_page_in_count: u64,

    // Live ceramic mixing tray (dirty-tracked readback cache) & non-blocking CoW LZ4 Undo/Redo
    mixing_tray: CeramicMixingTray,
    tray_render_dirty: bool,
    cached_tray_rgba8: Option<Vec<u8>>,
    tray_snapshot_dirty: bool,
    cached_tray_lz4: Option<Vec<u8>>,
    tray_render_readback_count: u64,
    tray_snapshot_readback_count: u64,
    pending_tray_undo: Option<StructuralStateSnapshot>,
    undo_history: UndoHistory,
    active_stroke_undo: Option<ActiveStrokeUndo>,
    undo_staging_ring: StagingBufferRing,
    pending_async_undo: VecDeque<PendingAsyncUndoCapture>,
    async_undo_finalized_count: u64,

    compositor: SpectralCompositor,
    viewport_renderer: ViewportRenderer,
    gpu_profiler: Option<GpuTimestampProfiler>,
    sim_accumulator: f32,
    ema_fps: f32,
    ema_frame_ms: f32,
}

impl WatercolorEngine {
    /// Initialize a headless GPU watercolor engine (used for testing, validation, and offline export).
    pub fn new_headless(config: EngineConfig) -> Result<Self, EngineError> {
        Self::init_internal(None, config)
    }

    /// Create an engine attached to a macOS `CAMetalLayer` pointer (`SurfaceTargetUnsafe::CoreAnimationLayer`).
    ///
    /// # Safety
    /// `layer_ptr` must be a valid, live `CAMetalLayer` pointer that outlives this engine.
    pub unsafe fn new_with_metal_layer(
        layer_ptr: *mut c_void,
        config: EngineConfig,
    ) -> Result<Self, EngineError> {
        if layer_ptr.is_null() {
            return Err(EngineError::NullLayerPointer);
        }
        Self::init_internal(Some(layer_ptr), config)
    }

    fn init_internal(
        metal_layer_ptr: Option<*mut c_void>,
        mut config: EngineConfig,
    ) -> Result<Self, EngineError> {
        config.surface_width = config.surface_width.max(1);
        config.surface_height = config.surface_height.max(1);
        config.scale_factor = config.scale_factor.max(1.0);

        // Kick off CPU procedural paper generation immediately on a background thread so its
        // ~21 ms synthesis overlaps 100% with wgpu/Metal adapter, device, and pipeline compilation!
        let (cw, ch) = config.canvas_preset.dimensions();
        let px_per_mm = config.canvas_preset.px_per_mm();
        let support_kind = SupportKind::ColdPressCotton;
        let support_warmth = support_kind.default_warmth();
        let support_desc =
            SupportDescriptor::for_kind(support_kind, px_per_mm, support_warmth, config.paper_seed);
        let paper_desc = support_desc.clone();
        let paper_thread = std::thread::spawn(move || {
            ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, paper_desc)
        });

        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle());

        let surface = if let Some(layer_ptr) = metal_layer_ptr {
            // SAFETY: Caller guarantees `layer_ptr` is a live `CAMetalLayer` pointer outliving `WatercolorEngine`.
            let s = unsafe {
                instance
                    .create_surface_unsafe(wgpu::SurfaceTargetUnsafe::CoreAnimationLayer(layer_ptr))
            }?;
            Some(s)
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

        let gpu_errors = Arc::new(GpuErrorState::new());
        {
            let err_state = Arc::clone(&gpu_errors);
            device.on_uncaptured_error(Arc::new(move |err: wgpu::Error| {
                let msg = format!("wgpu uncaptured error: {err}");
                log::error!("{msg}");
                err_state.record_error(msg);
            }));
        }
        {
            let err_state = Arc::clone(&gpu_errors);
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
                    .unwrap_or(caps.formats[0])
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
                caps.present_modes[0]
            };
            let surf_cfg = wgpu::SurfaceConfiguration {
                usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
                format,
                width: config.surface_width,
                height: config.surface_height,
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

        let catalog = PigmentCatalog::v1_full();
        let gpu_slots = catalog.to_gpu_slot_table();
        let pigment_uniform_buffer = create_pigment_table_buffer(&device, &queue, &gpu_slots);
        let surface_format = surface_ctx
            .as_ref()
            .map(|c| c.config.format)
            .unwrap_or(wgpu::TextureFormat::Bgra8UnormSrgb);
        let display_color_space = match surface_ctx.as_ref() {
            Some(ctx) if ctx.config.color_space != wgpu::SurfaceColorSpace::DisplayP3 => {
                DisplayColorSpace::Srgb
            }
            _ => DisplayColorSpace::DisplayP3,
        };
        let gpu_profiler = if device.features().contains(wgpu::Features::TIMESTAMP_QUERY) {
            Some(GpuTimestampProfiler::new(&device, &queue))
        } else {
            None
        };

        // Compile independent WGSL/Metal pipeline groups in parallel across threads while the
        // background paper thread finishes synthesizing the 1024x1024 cotton sheet!
        let paper_seed_u32 = config.paper_seed as u32;
        let (pipelines, mut compositor, viewport_renderer, mixing_tray) =
            std::thread::scope(|scope| {
                let comp_handle = scope.spawn(|| {
                    let comp = SpectralCompositor::new(&device, &queue, cw, ch, paper_seed_u32);
                    let mut vp = ViewportRenderer::new(&device, surface_format);
                    vp.bind_composite(&device, comp.composite_view());
                    (comp, vp)
                });
                let tray_buf = Arc::clone(&pigment_uniform_buffer);
                let tray_handle = scope.spawn(|| CeramicMixingTray::new(&device, tray_buf));
                let pipes = Arc::new(WatercolorPipelines::new(&device, &queue));
                let (comp, vp) = comp_handle.join().expect("compositor init thread panicked");
                let tray = tray_handle
                    .join()
                    .expect("mixing tray init thread panicked");
                (pipes, comp, vp, tray)
            });

        let support_map = paper_thread.join().unwrap_or_else(|_| {
            ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, support_desc)
        });
        let support_gpu = Arc::new(SupportGpuResources::upload(&device, &queue, &support_map));
        let mut support_cache = HashMap::with_capacity(4);
        support_cache.insert((support_kind, config.paper_seed), Arc::clone(&support_gpu));

        let sim_params = WatercolorSimParams {
            paper_px_per_mm: px_per_mm,
            paper_seed: config.paper_seed as u32,
            ..WatercolorSimParams::default()
        };

        let brush = BrushConfig::default();
        let mut layer0_medium = WatercolorMedium::new_shared(
            &device,
            &queue,
            cw,
            ch,
            Arc::clone(&support_gpu),
            Arc::clone(&pigment_uniform_buffer),
            Arc::clone(&pipelines),
            sim_params,
        );
        layer0_medium.set_active_recipe(Some(brush.recipe));
        layer0_medium.set_active_dynamics(brush.dynamics);

        {
            let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("initial_paper_composite"),
            });
            compositor.composite_dirty(
                &device,
                &queue,
                &mut enc,
                &mut layer0_medium,
                1,
                1.0,
                LayerBlendMode::Normal,
                RenderMode::StudioPaper,
            );
            compositor.ensure_mipmaps_fresh(&queue, &mut enc);
            queue.submit(Some(enc.finish()));
        }

        let (tx, ty) = tile_grid_dims(cw, ch);
        let vram_bytes = layer0_medium.estimated_vram_bytes()
            + support_gpu.vram_bytes
            + compositor.estimated_vram_bytes()
            + mixing_tray.vram_bytes();
        log::info!(
            "Initialized WatercolorEngine v1 ({}x{}, adapter={:?}, vram={:.1} MiB, rgba16f_px_bytes={})",
            cw,
            ch,
            adapter.get_info().name,
            vram_bytes as f64 / (1024.0 * 1024.0),
            4 * core::mem::size_of::<f16>(),
        );

        let layers = LayerStack::new(LayerState {
            id: 1,
            name: "Capa 1".to_string(),
            visible: true,
            opacity: 1.0,
            locked: false,
            blend_mode: LayerBlendMode::Normal,
            medium: layer0_medium,
            last_used_epoch: 1,
            custom_slots_dirty_mask: 0,
            paged_out: None,
        });

        let active_recipe_p3 = recipe_preview_p3(
            &brush.recipe,
            &catalog,
            &[],
            &support_gpu.descriptor().paper_reflectance,
        );
        let cached_recipe_preview_key =
            recipe_preview_cache_key(&brush.recipe, support_kind, support_warmth, 0);

        Ok(Self {
            config,
            brush,
            viewport: ViewportTransform::default(),
            render_mode: RenderMode::StudioPaper,
            studio_theme: StudioTheme::LightStone,
            display_color_space,
            stroke_pipeline: StrokePipeline::new(StrokePipelineConfig::default()),
            pending_dabs: Vec::new(),
            gravity: Vec2::ZERO,
            drying_paused: false,
            drying_speed: 1.0,
            support_kind,
            support_warmth,
            pigment_set: PigmentSetKind::Classic14,
            catalog,
            custom_pigments: [None, None],
            telemetry: EngineTelemetry {
                fps: 120.0,
                gpu_frame_ms: 0.0,
                sim_hz: 60.0,
                active_tiles: 0,
                total_tiles: tx * ty,
                vram_bytes,
                wet_state: LayerWetState::Dry,
                canvas_width: cw,
                canvas_height: ch,
                brush_water_remaining: 1.0,
                brush_pigment_remaining: 1.0,
                layer_count: 1,
                active_layer_index: 0,
                can_undo: false,
                can_redo: false,
                undo_steps: 0,
                redo_steps: 0,
                undo_ram_bytes: 0,
                active_recipe_p3,
            },
            _instance: instance,
            device,
            queue,
            gpu_errors,
            surface_ctx,
            support_gpu,
            support_cache,
            pigment_uniform_buffer,
            pipelines,
            preview_scratch: std::cell::RefCell::new(None),
            support_state_gen: 1,
            custom_pigment_gen: 0,
            cached_recipe_preview_key,
            cached_recipe_preview_p3: active_recipe_p3,
            layers,
            next_layer_id: 2,
            layer_lru_epoch: 1,
            inactive_layer_vram_budget_bytes: DEFAULT_INACTIVE_LAYER_VRAM_BUDGET_BYTES,
            max_vram_budget_bytes: DEFAULT_MAX_TOTAL_VRAM_BUDGET_BYTES,
            layer_eviction_count: 0,
            layer_page_in_count: 0,
            mixing_tray,
            tray_render_dirty: true,
            cached_tray_rgba8: None,
            tray_snapshot_dirty: true,
            cached_tray_lz4: None,
            tray_render_readback_count: 0,
            tray_snapshot_readback_count: 0,
            pending_tray_undo: None,
            undo_history: UndoHistory::default(),
            active_stroke_undo: None,
            undo_staging_ring: StagingBufferRing::new(),
            pending_async_undo: VecDeque::new(),
            async_undo_finalized_count: 0,
            compositor,
            viewport_renderer,
            gpu_profiler,
            sim_accumulator: 0.0,
            ema_fps: 120.0,
            ema_frame_ms: 0.0,
        })
    }

    /// Returns `true` if the underlying wgpu GPU device has been lost or destroyed.
    pub fn is_device_lost(&self) -> bool {
        self.gpu_errors.device_lost.load(Ordering::Acquire)
    }

    /// Returns the most recent uncaptured wgpu GPU error or device-lost diagnostic message, if any.
    pub fn last_gpu_error(&self) -> Option<String> {
        self.gpu_errors
            .last_error
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }

    fn record_gpu_error(&self, msg: String) {
        log::error!("{msg}");
        self.gpu_errors.record_error(msg);
    }

    /// Estimated total GPU VRAM currently allocated by this engine (bytes):
    /// resident layers' GPU tile slabs + cotton paper support textures + sparse compositor
    /// (composite mip pyramid + sparse below/above level caches + macro-noise + dirty filter)
    /// + ceramic mixing tray + staging ring buffers.
    pub fn estimated_vram_bytes(&self) -> u64 {
        let layers_vram: u64 = self
            .layers
            .iter()
            .map(|l| l.medium.estimated_vram_bytes())
            .sum();
        let pending_undo_staging: u64 = self
            .pending_async_undo
            .iter()
            .map(|p| p.staging_bytes)
            .sum();
        layers_vram
            + self.support_gpu.vram_bytes
            + self.compositor.estimated_vram_bytes()
            + self.mixing_tray.vram_bytes()
            + self.undo_staging_ring.vram_bytes()
            + pending_undo_staging
    }

    /// Total GPU VRAM currently held by inactive (non-selected) layers (bytes).
    pub fn inactive_layers_vram_bytes(&self) -> u64 {
        let active_idx = self.layers.active_index();
        self.layers
            .iter()
            .enumerate()
            .filter(|&(i, _)| i != active_idx)
            .map(|(_, l)| l.medium.estimated_vram_bytes())
            .sum()
    }

    /// Number of inactive layers currently paginated out to LZ4-compressed CPU RAM.
    pub fn paged_out_layer_count(&self) -> usize {
        self.layers.iter().filter(|l| l.is_paged_out()).count()
    }

    /// Total LZ4-compressed CPU RAM bytes currently held by paginated inactive layers.
    pub fn paged_out_ram_bytes(&self) -> u64 {
        self.layers
            .iter()
            .filter_map(|l| l.paged_out.as_ref().map(|p| p.compressed_bytes))
            .sum()
    }

    /// Returns `true` if layer `idx` is currently paginated out to CPU LZ4 RAM.
    pub fn is_layer_paged_out(&self, idx: usize) -> bool {
        self.layers.get(idx).is_some_and(LayerState::is_paged_out)
    }

    /// Total number of LRU inactive-layer evictions performed by this engine instance.
    pub fn layer_eviction_count(&self) -> u64 {
        self.layer_eviction_count
    }

    /// Total number of on-demand inactive-layer page-ins performed by this engine instance.
    pub fn layer_page_in_count(&self) -> u64 {
        self.layer_page_in_count
    }

    /// Configure the soft GPU VRAM residency budget for inactive layers (bytes) and immediately
    /// run LRU/LZ4 pagination if inactive layers currently exceed `budget_bytes`.
    pub fn set_inactive_layer_vram_budget(&mut self, budget_bytes: u64) {
        self.inactive_layer_vram_budget_bytes = budget_bytes;
        self.enforce_inactive_layer_vram_budget();
        self.refresh_telemetry(self.target_sim_hz());
    }

    /// Configure the memory-aware total VRAM budget ceiling (bytes) used to cap layer creation.
    pub fn set_max_vram_budget(&mut self, budget_bytes: u64) {
        self.max_vram_budget_bytes = budget_bytes;
    }

    /// Memory-aware maximum layer count permitted under the current canvas size & VRAM budget
    /// (bounded above by `crate::document::MAX_LAYERS`, always `>= 1`).
    pub fn effective_max_layers(&self) -> usize {
        let base_overhead = self.support_gpu.vram_bytes
            + self.compositor.estimated_vram_bytes()
            + self.mixing_tray.vram_bytes();
        let per_layer_floor = self.per_layer_metadata_vram_bytes().max(64 * 1024);
        if self.max_vram_budget_bytes <= base_overhead {
            return 1;
        }
        let headroom = self.max_vram_budget_bytes - base_overhead;
        let mem_cap = (headroom / per_layer_floor).max(1) as usize;
        mem_cap.min(crate::document::MAX_LAYERS)
    }

    fn per_layer_metadata_vram_bytes(&self) -> u64 {
        let total_tiles = self.active_layer().medium.tiles().total_tiles().max(1) as u64;
        // Each layer keeps a tile_table (64 B/tile) + active/dirty lists (8 B/tile).
        total_tiles * 72
    }

    /// VRAM bytes currently consumed exclusively by the compositor's sparse `below`/`above` caches.
    pub fn compositor_level_cache_vram_bytes(&self) -> u64 {
        self.compositor.level_cache_vram_bytes()
    }

    /// Count of allocated sparse tile slots in `(below_cache, above_cache)`.
    pub fn compositor_level_cache_allocated_tiles(&self) -> (u32, u32) {
        self.compositor.level_cache_allocated_tiles()
    }

    /// Read back the exact number of tiles that passed GPU dirty-tile fingerprint filtering
    /// in the most recent `composite_dirty` dispatch.
    pub fn last_filtered_dirty_tile_count(&self) -> Result<u32, EngineError> {
        self.compositor
            .read_last_filtered_dirty_tile_count(&self.device, &self.queue)
    }

    /// Number of stroke-end CoW undo captures currently in flight in the non-blocking staging ring.
    pub fn pending_async_undo_count(&self) -> usize {
        self.pending_async_undo.len()
    }

    /// Cumulative number of stroke-end undo captures finalized from the async staging ring.
    pub fn async_undo_finalized_count(&self) -> u64 {
        self.async_undo_finalized_count
    }

    /// Synchronously flush all pending async stroke-end undo captures into `undo_history`.
    pub fn flush_pending_undo(&mut self) {
        self.flush_pending_async_undo_blocking();
        self.refresh_telemetry(self.target_sim_hz());
    }

    /// Number of blocking GPU readbacks performed by `render_mixing_tray_rgba8`.
    pub fn tray_render_readback_count(&self) -> u64 {
        self.tray_render_readback_count
    }

    /// Number of blocking GPU readbacks performed for mixing-tray LZ4 snapshots.
    pub fn tray_snapshot_readback_count(&self) -> u64 {
        self.tray_snapshot_readback_count
    }

    /// Set the target display color space (`DisplayP3` vs `Srgb`) for viewport presentation.
    pub fn set_display_color_space(&mut self, color_space: DisplayColorSpace) {
        self.display_color_space = color_space;
    }

    /// Current target display color space for viewport presentation.
    pub fn display_color_space(&self) -> DisplayColorSpace {
        self.display_color_space
    }

    /// Returns `true` if the active GPU adapter/device supports `wgpu::Features::TIMESTAMP_QUERY`.
    pub fn supports_gpu_timestamps(&self) -> bool {
        self.gpu_profiler.is_some()
    }

    /// Enable or disable optional GPU pass timestamp profiling (`wgpu::Features::TIMESTAMP_QUERY`).
    /// Returns `true` if GPU timestamp profiling is active after the call (always `false` on
    /// adapters that do not expose `TIMESTAMP_QUERY`).
    pub fn set_gpu_profiling_enabled(&mut self, enabled: bool) -> bool {
        if let Some(profiler) = self.gpu_profiler.as_mut() {
            profiler.enabled = enabled;
            profiler.enabled
        } else {
            false
        }
    }

    /// Whether optional GPU timestamp profiling is currently enabled.
    pub fn gpu_profiling_enabled(&self) -> bool {
        self.gpu_profiler.as_ref().is_some_and(|p| p.enabled)
    }

    /// Most recently measured GPU pass timings (zeros if profiling is disabled or unsupported).
    pub fn last_gpu_pass_timings(&self) -> GpuPassTimings {
        self.gpu_profiler
            .as_ref()
            .map(|p| p.last_timings)
            .unwrap_or_default()
    }

    /// Flush any in-flight GPU timestamp readbacks synchronously and return updated timings.
    pub fn flush_gpu_timings(&mut self) -> GpuPassTimings {
        if let Some(profiler) = self.gpu_profiler.as_mut() {
            profiler.poll_readbacks(&self.device, true);
            profiler.last_timings
        } else {
            GpuPassTimings::default()
        }
    }

    fn touch_layer(&mut self, idx: usize) {
        self.layer_lru_epoch = self.layer_lru_epoch.saturating_add(1);
        let epoch = self.layer_lru_epoch;
        if let Some(layer) = self.layers.get_mut(idx) {
            layer.last_used_epoch = epoch;
        }
    }

    /// Evict an inactive layer's GPU tile pools into LZ4-compressed CPU RAM to reclaim VRAM.
    fn page_out_layer(&mut self, idx: usize) -> bool {
        if idx == self.layers.active_index() || idx >= self.layers.len() {
            return false;
        }
        if self.layers[idx].is_paged_out() {
            return false;
        }
        let non_empty_tiles = self.layers[idx].medium.tiles().non_empty_tile_indices();
        if non_empty_tiles.is_empty() {
            return false;
        }

        let wet_state = self.layers[idx].medium.wet_state();
        let has_graphite = self.layers[idx].medium.tiles().has_any_graphite();
        let has_paint = self.layers[idx].medium.tiles().has_any_paint();
        let has_bank3_wet_or_settled = self.layers[idx].has_bank3_wet_or_settled();
        let tiles_lz4 = self.layers[idx]
            .medium
            .tiles()
            .capture_layer_tile_lz4(&self.device, &self.queue);
        let compressed_bytes: u64 = tiles_lz4.iter().map(|(_, b)| b.len() as u64).sum();

        // Drop all GPU slab pools for this inactive layer!
        self.layers[idx]
            .medium
            .clear_with_device(&self.device, &self.queue);
        self.layers[idx].paged_out = Some(PagedLayerArchive {
            tiles_lz4,
            non_empty_tiles,
            wet_state,
            has_graphite,
            has_paint,
            has_bank3_wet_or_settled,
            compressed_bytes,
        });
        self.layer_eviction_count = self.layer_eviction_count.saturating_add(1);
        self.compositor.invalidate_bind_group();
        true
    }

    /// Transparently page a paginated layer back into GPU tile pools on demand.
    fn ensure_layer_resident(&mut self, idx: usize) -> Result<(), EngineError> {
        if idx >= self.layers.len() {
            return Ok(());
        }
        if let Some(archive) = self.layers[idx].paged_out.take() {
            let work: Vec<((u32, TileChannelKind), &[u8])> = archive
                .tiles_lz4
                .iter()
                .map(|(k, v)| (*k, v.as_slice()))
                .collect();
            if let Err(err) = self.layers[idx].medium.tiles_mut().restore_layer_tile_lz4(
                &self.device,
                &self.queue,
                &work,
            ) {
                // Restore archive on error so no user layer data is ever lost.
                self.layers[idx].paged_out = Some(archive);
                return Err(EngineError::Io(format!(
                    "failed to page layer {idx} back into GPU VRAM: {err}"
                )));
            }
            let active_idx = self.layers.active_index();
            self.layers[idx]
                .medium
                .set_paused_inactive(idx != active_idx);
            self.layers[idx].medium.refresh_wet_state();
            self.layer_page_in_count = self.layer_page_in_count.saturating_add(1);
            self.compositor.invalidate_bind_group();
        }
        self.touch_layer(idx);
        Ok(())
    }

    /// Enforce `inactive_layer_vram_budget_bytes` by evicting the least-recently-used inactive
    /// painted layers to LZ4 CPU RAM until resident inactive GPU memory fits within budget.
    fn enforce_inactive_layer_vram_budget(&mut self) {
        let active_idx = self.layers.active_index();
        while self.inactive_layers_vram_bytes() > self.inactive_layer_vram_budget_bytes {
            let victim = self
                .layers
                .iter()
                .enumerate()
                .filter(|&(i, l)| {
                    i != active_idx
                        && !l.is_paged_out()
                        && !l.medium.tiles().non_empty_tile_indices().is_empty()
                })
                .min_by_key(|&(_, l)| l.last_used_epoch)
                .map(|(i, _)| i);
            let Some(victim_idx) = victim else {
                break;
            };
            if !self.page_out_layer(victim_idx) {
                break;
            }
        }
    }

    fn evict_all_evictable_inactive_layers(&mut self) {
        let active_idx = self.layers.active_index();
        loop {
            let victim = self
                .layers
                .iter()
                .enumerate()
                .filter(|&(i, l)| {
                    i != active_idx
                        && !l.is_paged_out()
                        && !l.medium.tiles().non_empty_tile_indices().is_empty()
                })
                .min_by_key(|&(_, l)| l.last_used_epoch)
                .map(|(i, _)| i);
            let Some(victim_idx) = victim else {
                break;
            };
            if !self.page_out_layer(victim_idx) {
                break;
            }
        }
    }

    /// Bake any painted wet/settled Bank 3 tiles referencing custom slot `target_slot` (14 or 15)
    /// into `dry_RT` across ALL layers (transparently paging in paginated layers when needed)
    /// BEFORE `pigment_uniform_buffer` is overwritten with the new custom pigment K/S!
    fn bake_custom_pigment_slot_across_all_layers(&mut self, target_slot: usize) {
        let slot_bit = 1u8 << target_slot.saturating_sub(14).min(1);
        let mut layers_to_bake = Vec::new();
        for (idx, layer) in self.layers.iter().enumerate() {
            let dirty = (layer.custom_slots_dirty_mask & slot_bit) != 0;
            if dirty && layer.has_bank3_wet_or_settled() {
                layers_to_bake.push((idx, layer.is_paged_out()));
            }
        }
        if layers_to_bake.is_empty() {
            return;
        }
        for (idx, was_paged_out) in layers_to_bake {
            if let Err(err) = self.ensure_layer_resident(idx) {
                self.record_gpu_error(format!(
                    "failed to page in layer {idx} before baking custom slot {target_slot}: {err}"
                ));
                continue;
            }
            self.layers[idx]
                .medium
                .consolidate_settled_into_dry_rt(&self.device, &self.queue);
            self.layers[idx].custom_slots_dirty_mask = 0;
            if was_paged_out && idx != self.layers.active_index() {
                let _ = self.page_out_layer(idx);
            }
        }
        self.sync_active_layer_controls();
    }

    #[inline]
    fn active_layer(&self) -> &LayerState {
        self.layers.active()
    }

    #[inline]
    fn active_layer_mut(&mut self) -> &mut LayerState {
        self.layers.active_mut()
    }

    fn custom_gpu_slots(&self) -> [PigmentGpuData; 2] {
        [
            self.custom_pigments[0]
                .as_ref()
                .map(CustomPigmentEntry::to_gpu_data)
                .unwrap_or_default(),
            self.custom_pigments[1]
                .as_ref()
                .map(CustomPigmentEntry::to_gpu_data)
                .unwrap_or_default(),
        ]
    }

    fn upload_pigment_table(&self) {
        let custom = self.custom_gpu_slots();
        let table = self.catalog.to_gpu_slot_table_with_custom(&custom);
        write_pigment_table_buffer(&self.queue, &self.pigment_uniform_buffer, &table);
    }

    fn current_sim_params(&self) -> WatercolorSimParams {
        WatercolorSimParams {
            drying_rate: self.drying_speed,
            gravity: [self.gravity.x, self.gravity.y],
            paper_px_per_mm: self.config.canvas_preset.px_per_mm(),
            paper_seed: self.config.paper_seed as u32,
            ..WatercolorSimParams::default()
        }
    }

    fn create_layer_with_params(
        &self,
        id: u64,
        name: String,
        canvas_dims: (u32, u32),
        support_gpu: Arc<SupportGpuResources>,
        sim_params: WatercolorSimParams,
        recipe: PigmentRecipe,
    ) -> LayerState {
        let (cw, ch) = canvas_dims;
        let mut medium = WatercolorMedium::new_shared(
            &self.device,
            &self.queue,
            cw,
            ch,
            support_gpu,
            Arc::clone(&self.pigment_uniform_buffer),
            Arc::clone(&self.pipelines),
            sim_params,
        );
        medium.set_active_recipe(Some(recipe));
        medium.set_active_dynamics(self.brush.dynamics);
        medium.set_drying_mode(if self.drying_paused {
            DryingMode::Paused
        } else {
            DryingMode::Normal
        });
        LayerState {
            id,
            name,
            visible: true,
            opacity: 1.0,
            locked: false,
            blend_mode: LayerBlendMode::Normal,
            medium,
            last_used_epoch: self.layer_lru_epoch.saturating_add(1),
            custom_slots_dirty_mask: 0,
            paged_out: None,
        }
    }

    fn create_fresh_layer(&self, id: u64, name: String) -> LayerState {
        self.create_layer_with_params(
            id,
            name,
            self.config.canvas_preset.dimensions(),
            Arc::clone(&self.support_gpu),
            self.current_sim_params(),
            self.brush.recipe,
        )
    }

    fn sync_active_layer_controls(&mut self) {
        let gravity = self.gravity;
        let drying_mode = if self.drying_paused {
            DryingMode::Paused
        } else {
            DryingMode::Normal
        };
        let speed = self.drying_speed;
        let recipe = self.brush.recipe;
        let dynamics = self.brush.dynamics;
        let active_idx = self.layers.active_index();
        for (i, layer) in self.layers.iter_mut().enumerate() {
            layer.medium.set_paused_inactive(i != active_idx);
            layer.medium.set_drying_speed(speed);
        }
        let active = self.active_layer_mut();
        active.medium.set_gravity(gravity.x, gravity.y);
        active.medium.set_drying_mode(drying_mode);
        active.medium.set_active_recipe(Some(recipe));
        active.medium.set_active_dynamics(dynamics);
    }

    fn current_effective_scale(&self) -> f32 {
        let (cw, ch) = self.active_layer().medium.tiles().canvas_dims();
        let (vw, vh) = self
            .surface_ctx
            .as_ref()
            .map(|ctx| (ctx.config.width, ctx.config.height))
            .unwrap_or((self.config.surface_width, self.config.surface_height));
        self.viewport.effective_scale_physical(
            Vec2::new(vw as f32, vh as f32),
            Vec2::new(cw as f32, ch as f32),
            self.config.scale_factor,
        )
    }

    fn rebuild_level_caches(&mut self) {
        let active_idx = self.layers.active_index();
        let below_indices: Vec<usize> = (0..active_idx)
            .filter(|&i| self.layers[i].visible && self.layers[i].opacity > 0.001)
            .collect();
        let above_indices: Vec<usize> = ((active_idx + 1)..self.layers.len())
            .filter(|&i| self.layers[i].visible && self.layers[i].opacity > 0.001)
            .collect();

        self.bake_sparse_level_stack(true, &below_indices);
        self.bake_sparse_level_stack(false, &above_indices);
    }

    /// Stream-bake visible layers in `layer_indices` into sparse `below_cache` (`is_below=true`)
    /// or `above_cache` (`is_below=false`). Paginated inactive layers are hydrated one at a time
    /// and immediately dropped again after their GPU bake pass is submitted, preventing VRAM spikes!
    fn bake_sparse_level_stack(&mut self, is_below: bool, layer_indices: &[usize]) {
        let mut union_tiles = Vec::new();
        for &idx in layer_indices {
            union_tiles.extend_from_slice(&self.layers[idx].non_empty_tile_indices());
        }
        union_tiles.sort_unstable();
        union_tiles.dedup();

        let session = self.compositor.begin_level_cache_bake(
            &self.device,
            &self.queue,
            is_below,
            &union_tiles,
            layer_indices.len(),
        );
        if let Some(ref sess) = session {
            for (pass_idx, &layer_idx) in layer_indices.iter().enumerate() {
                let opacity = self.layers[layer_idx].opacity;
                let blend_mode = self.layers[layer_idx].blend_mode;
                let was_paged_out = self.layers[layer_idx].is_paged_out();
                if was_paged_out {
                    let layer = &mut self.layers[layer_idx];
                    if let Some(archive) = layer.paged_out.as_ref() {
                        let work: Vec<((u32, TileChannelKind), &[u8])> = archive
                            .tiles_lz4
                            .iter()
                            .map(|(k, v)| (*k, v.as_slice()))
                            .collect();
                        // Temporarily restore tiles onto GPU while keeping `paged_out` intact.
                        let _ = layer.medium.tiles_mut().restore_layer_tile_lz4(
                            &self.device,
                            &self.queue,
                            &work,
                        );
                    }
                }
                self.compositor.bake_layer_into_session(
                    &self.device,
                    &self.queue,
                    sess,
                    pass_idx,
                    &self.layers[layer_idx].medium,
                    opacity,
                    blend_mode,
                );
                if was_paged_out {
                    // Release transient GPU pools immediately; Metal retains submitted command buffers.
                    self.layers[layer_idx]
                        .medium
                        .clear_with_device(&self.device, &self.queue);
                }
            }
        }
        self.compositor.finish_level_cache_bake(is_below, session);
    }

    fn composite_active_dirty_internal(&mut self, force_mipmaps: bool) {
        let active_id = self.active_layer().id;
        let active_opacity = if self.active_layer().visible {
            self.active_layer().opacity
        } else {
            0.0
        };
        let active_blend = self.active_layer().blend_mode;
        let render_mode = self.render_mode;
        let eff_scale = self.current_effective_scale();
        let mut enc = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("composite_active_dirty_now"),
            });
        self.compositor.composite_dirty(
            &self.device,
            &self.queue,
            &mut enc,
            &mut self.layers.active_mut().medium,
            active_id,
            active_opacity,
            active_blend,
            render_mode,
        );
        if force_mipmaps || eff_scale < 0.88 {
            self.compositor.ensure_mipmaps_fresh(&self.queue, &mut enc);
        }
        self.queue.submit(Some(enc.finish()));
    }

    fn composite_active_dirty_now(&mut self) {
        self.composite_active_dirty_internal(false);
    }

    fn rebuild_caches_and_recomposite(&mut self) {
        self.rebuild_level_caches();
        self.support_state_gen = self.support_state_gen.wrapping_add(1);
        self.compositor
            .set_optical_state_generations(self.support_state_gen, self.custom_pigment_gen);
        self.active_layer_mut().medium.mark_all_tiles_dirty();
        self.composite_active_dirty_now();
    }

    fn capture_tray_lz4_cached(&mut self) -> Vec<u8> {
        if !self.tray_snapshot_dirty {
            if let Some(cached) = self.cached_tray_lz4.as_ref() {
                return cached.clone();
            }
        }
        let lz4 = self
            .mixing_tray
            .capture_lz4_snapshot(&self.device, &self.queue);
        self.tray_snapshot_readback_count = self.tray_snapshot_readback_count.saturating_add(1);
        self.cached_tray_lz4 = Some(lz4.clone());
        self.tray_snapshot_dirty = false;
        lz4
    }

    fn capture_structural_snapshot(&mut self, include_tray: bool) -> StructuralStateSnapshot {
        let tray = if include_tray {
            let tray_lz4 = self.capture_tray_lz4_cached();
            Some(MixingTraySnapshot {
                width: MIXING_TRAY_SIZE,
                height: MIXING_TRAY_SIZE,
                pigment_set: self.pigment_set,
                active_recipe: self.brush.recipe,
                tray_lz4,
            })
        } else {
            None
        };
        StructuralStateSnapshot {
            support_kind: self.support_kind,
            support_warmth: self.support_warmth,
            active_layer_index: self.layers.active_index(),
            layers: self.layers.iter().map(LayerState::info).collect(),
            tray,
        }
    }

    fn capture_layer_tiles_compressed(
        &self,
        layer_idx: usize,
        tile_indices: &[u32],
    ) -> BTreeMap<TileChannelKey, CompressedTilePayload> {
        let layer = &self.layers[layer_idx];
        let mut reqs = Vec::with_capacity(tile_indices.len() * ALL_TILE_CHANNELS.len());
        for &ti in tile_indices {
            for &ch in &ALL_TILE_CHANNELS {
                reqs.push((ti, ch));
            }
        }
        let captured = layer
            .medium
            .tiles()
            .capture_tiles_bytes(&self.device, &self.queue, &reqs);
        let mut map = BTreeMap::new();
        for ((ti, ch), bytes_opt) in captured {
            let key = TileChannelKey {
                layer_id: layer.id,
                tile_idx: ti,
                channel: to_snapshot_channel(ch),
            };
            let payload = match bytes_opt {
                Some(raw) => CompressedTilePayload::from_raw(&raw),
                None => CompressedTilePayload::empty(),
            };
            map.insert(key, payload);
        }
        map
    }

    fn capture_all_layer_tiles_compressed(
        &self,
        layer_idx: usize,
    ) -> BTreeMap<TileChannelKey, CompressedTilePayload> {
        let layer = &self.layers[layer_idx];
        if let Some(paged) = layer.paged_out.as_ref() {
            let mut map = BTreeMap::new();
            for ((ti, ch), lz4_bytes) in &paged.tiles_lz4 {
                map.insert(
                    TileChannelKey {
                        layer_id: layer.id,
                        tile_idx: *ti,
                        channel: to_snapshot_channel(*ch),
                    },
                    CompressedTilePayload {
                        lz4_bytes: Some(lz4_bytes.clone()),
                    },
                );
            }
            return map;
        }
        let captured = layer
            .medium
            .tiles()
            .capture_layer_tile_bytes(&self.device, &self.queue);
        let mut map = BTreeMap::new();
        for ((ti, ch), raw) in captured {
            map.insert(
                TileChannelKey {
                    layer_id: layer.id,
                    tile_idx: ti,
                    channel: to_snapshot_channel(ch),
                },
                CompressedTilePayload::from_raw(&raw),
            );
        }
        map
    }

    fn expand_tiles_with_halo(&self, tiles: &[u32]) -> Vec<u32> {
        let (gw, gh) = self.active_layer().medium.tiles().grid_dims();
        if gw == 0 || gh == 0 || tiles.is_empty() {
            return Vec::new();
        }
        let max_tx = gw - 1;
        let max_ty = gh - 1;
        let mut halo = std::collections::HashSet::with_capacity(tiles.len().saturating_mul(2));
        for &ti in tiles {
            let tx = ti % gw;
            let ty = ti / gw;
            if ty >= gh {
                continue;
            }
            let x0 = tx.saturating_sub(1);
            let y0 = ty.saturating_sub(1);
            let x1 = (tx + 1).min(max_tx);
            let y1 = (ty + 1).min(max_ty);
            for ny in y0..=y1 {
                for nx in x0..=x1 {
                    halo.insert(ny * gw + nx);
                }
            }
        }
        let mut out: Vec<u32> = halo.into_iter().collect();
        out.sort_unstable();
        out
    }

    /// Zero-stall async CoW before-tile capture: encodes GPU->staging copies directly into the
    /// active frame's `CommandEncoder` BEFORE `apply_dabs` / `step_simulation`, with ZERO
    /// `device.poll` stalls during painting! Unallocated channels are recorded as empty immediately.
    fn encode_before_tiles_for_active_stroke(
        &mut self,
        encoder: &mut wgpu::CommandEncoder,
        tile_indices: &[u32],
    ) {
        let Some(active_undo) = self.active_stroke_undo.as_ref() else {
            return;
        };
        let target_layer_id = active_undo.layer_id;
        let tracked_channels = active_undo.channels();
        let Some(layer_idx) = self.layers.iter().position(|l| l.id == target_layer_id) else {
            return;
        };
        let mut new_tiles: Vec<u32> = Vec::new();
        for &ti in tile_indices {
            if !active_undo.captured_tiles.contains(&ti) {
                new_tiles.push(ti);
            }
        }
        if new_tiles.is_empty() {
            return;
        }
        new_tiles.sort_unstable();
        new_tiles.dedup();

        let tiles = self.layers[layer_idx].medium.tiles();
        let mut copy_plan: Vec<(TileChannelKey, u32, TileChannelKind, u64, u64)> = Vec::new();
        let mut empty_keys: Vec<TileChannelKey> = Vec::new();
        let mut total_bytes = 0u64;

        for &ti in &new_tiles {
            for &ch in tracked_channels {
                let key = TileChannelKey {
                    layer_id: target_layer_id,
                    tile_idx: ti,
                    channel: to_snapshot_channel(ch),
                };
                if let Some((_, _, len)) = tiles.locate_channel_buffer(ti, ch) {
                    copy_plan.push((key, ti, ch, total_bytes, len));
                    total_bytes += len;
                } else {
                    empty_keys.push(key);
                }
            }
        }

        let pending_capture = if total_bytes > 0 {
            let staging = self.undo_staging_ring.acquire(
                &self.device,
                total_bytes,
                "cow_before_tile_staging",
            );
            let mut entries = Vec::with_capacity(copy_plan.len());
            let tiles = self.layers[layer_idx].medium.tiles();
            for (key, ti, ch, dst_off, len) in copy_plan {
                if let Some((src_buf, src_off, _)) = tiles.locate_channel_buffer(ti, ch) {
                    encoder.copy_buffer_to_buffer(src_buf, src_off, &staging, dst_off, len);
                    entries.push((key, dst_off, len));
                }
            }
            Some(PendingTileCapture { staging, entries })
        } else {
            None
        };

        if let Some(active_undo) = self.active_stroke_undo.as_mut() {
            for ti in new_tiles {
                active_undo.captured_tiles.insert(ti);
            }
            for key in empty_keys {
                active_undo
                    .before_tiles
                    .entry(key)
                    .or_insert_with(CompressedTilePayload::empty);
            }
            if let Some(cap) = pending_capture {
                active_undo.pending_before_captures.push(cap);
            }
        }
    }

    fn record_active_custom_slot_usage(&mut self) {
        let mut mask = 0u8;
        if self.brush.recipe.slots[14] > 1e-6 {
            mask |= 1 << 0;
        }
        if self.brush.recipe.slots[15] > 1e-6 {
            mask |= 1 << 1;
        }
        if mask != 0 && !self.brush.tool.is_dry_media() {
            self.active_layer_mut().custom_slots_dirty_mask |= mask;
        }
    }

    fn flush_pending_dabs_on_active(&mut self) {
        if self.pending_dabs.is_empty() {
            return;
        }
        self.record_active_custom_slot_usage();
        let dabs = core::mem::take(&mut self.pending_dabs);
        let touched = self.active_layer().medium.predict_touched_tiles(&dabs);

        let mut enc = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("flush_pending_dabs"),
            });
        self.encode_before_tiles_for_active_stroke(&mut enc, &touched);
        self.layers
            .active_mut()
            .medium
            .apply_dabs(&self.device, &self.queue, &mut enc, &dabs);
        self.queue.submit(Some(enc.finish()));
    }

    /// Non-blocking stroke-end CoW undo capture: encodes the after-state GPU tile copies into a
    /// reusable staging-ring buffer, submits, arms `map_async`, and enqueues into
    /// `pending_async_undo` WITHOUT calling blocking `device.poll(wait_indefinitely)` on pen-up!
    fn enqueue_active_stroke_undo_async(&mut self) {
        let Some(active_undo) = self.active_stroke_undo.take() else {
            return;
        };
        if active_undo.captured_tiles.is_empty() {
            for cap in active_undo.pending_before_captures {
                self.undo_staging_ring.release(cap.staging);
            }
            return;
        }
        let Some(layer_idx) = self
            .layers
            .iter()
            .position(|l| l.id == active_undo.layer_id)
        else {
            for cap in active_undo.pending_before_captures {
                self.undo_staging_ring.release(cap.staging);
            }
            return;
        };
        let tracked_channels = active_undo.channels();
        let mut tiles_list: Vec<u32> = active_undo.captured_tiles.into_iter().collect();
        tiles_list.sort_unstable();

        let mut after_plan: Vec<(TileChannelKey, u32, TileChannelKind, u64, u64)> = Vec::new();
        let mut after_total_bytes = 0u64;
        {
            let layer_tiles = self.layers[layer_idx].medium.tiles();
            for &ti in &tiles_list {
                for &ch in tracked_channels {
                    if let Some((_, _, len)) = layer_tiles.locate_channel_buffer(ti, ch) {
                        let key = TileChannelKey {
                            layer_id: active_undo.layer_id,
                            tile_idx: ti,
                            channel: to_snapshot_channel(ch),
                        };
                        after_plan.push((key, ti, ch, after_total_bytes, len));
                        after_total_bytes += len;
                    }
                }
            }
        }

        let after_capture = if after_total_bytes > 0 {
            let staging = self.undo_staging_ring.acquire(
                &self.device,
                after_total_bytes,
                "cow_after_tile_staging",
            );
            let mut enc = self
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("cow_after_tile_capture"),
                });
            let mut entries = Vec::with_capacity(after_plan.len());
            let layer_tiles = self.layers[layer_idx].medium.tiles();
            for (key, ti, ch, dst_off, len) in after_plan {
                if let Some((src_buf, src_off, _)) = layer_tiles.locate_channel_buffer(ti, ch) {
                    enc.copy_buffer_to_buffer(src_buf, src_off, &staging, dst_off, len);
                    entries.push((key, dst_off, len));
                }
            }
            self.queue.submit(Some(enc.finish()));
            Some(PendingTileCapture { staging, entries })
        } else {
            None
        };

        if active_undo.pending_before_captures.is_empty() && after_capture.is_none() {
            return;
        }

        let before_staging_bytes: u64 = active_undo
            .pending_before_captures
            .iter()
            .map(|c| c.staging.size())
            .sum();
        let after_staging_bytes = after_capture.as_ref().map_or(0, |c| c.staging.size());
        let staging_bytes = before_staging_bytes.saturating_add(after_staging_bytes);
        let raw_payload_bytes: u64 = active_undo
            .pending_before_captures
            .iter()
            .flat_map(|c| c.entries.iter().map(|e| e.2))
            .sum::<u64>()
            .saturating_add(after_total_bytes);
        // Realistic compressed estimate while in-flight (LZ4 typically achieves ~3-6x on sparse tiles).
        let estimated_bytes = (raw_payload_bytes / 4).max(64);

        let armed_before: Vec<ArmedStagingCapture> = active_undo
            .pending_before_captures
            .into_iter()
            .map(ArmedStagingCapture::arm)
            .collect();
        let armed_after = after_capture.map(ArmedStagingCapture::arm);
        let before_empty_keys: Vec<TileChannelKey> = active_undo.before_tiles.into_keys().collect();

        // A newly completed stroke immediately supersedes any redo future.
        self.undo_history.clear_redo();
        self.pending_async_undo.push_back(PendingAsyncUndoCapture {
            label: active_undo.label,
            before_empty_keys,
            before_captures: armed_before,
            after_capture: armed_after,
            estimated_bytes,
            staging_bytes,
        });

        // Bound maximum simultaneous in-flight staging captures if caller fires rapid strokes without ticking.
        while self.pending_async_undo.len() > MAX_INFLIGHT_ASYNC_UNDO {
            self.flush_oldest_pending_async_undo_blocking();
        }
    }

    /// Non-blocking poll invoked each `tick_and_render`: finalizes any completed stroke-end CoW
    /// staging captures from the front of the FIFO ring into `undo_history`.
    fn poll_pending_async_undo_nonblocking(&mut self) {
        if self.pending_async_undo.is_empty() {
            return;
        }
        let _ = self.device.poll(wgpu::PollType::Poll);
        while self
            .pending_async_undo
            .front()
            .is_some_and(PendingAsyncUndoCapture::is_ready)
        {
            if let Some(pending) = self.pending_async_undo.pop_front() {
                self.finalize_mapped_undo_capture(pending);
            }
        }
    }

    fn flush_oldest_pending_async_undo_blocking(&mut self) {
        let Some(pending) = self.pending_async_undo.pop_front() else {
            return;
        };
        if !pending.is_ready() {
            if let Err(err) = self.device.poll(wgpu::PollType::wait_indefinitely()) {
                self.record_gpu_error(format!(
                    "device.poll failed while flushing oldest async undo capture: {err}"
                ));
                self.release_pending_undo_buffers(pending);
                return;
            }
        }
        self.finalize_mapped_undo_capture(pending);
    }

    /// Synchronously flush ALL in-flight async stroke-end undo captures in FIFO order before any
    /// undo/redo, save/load, export, or layer topology mutation so semantics stay 100% deterministic.
    fn flush_pending_async_undo_blocking(&mut self) {
        if self.active_stroke_undo.is_some() {
            self.enqueue_active_stroke_undo_async();
        }
        if self.pending_async_undo.is_empty() {
            return;
        }
        let needs_poll = self.pending_async_undo.iter().any(|p| !p.is_ready());
        if needs_poll {
            if let Err(err) = self.device.poll(wgpu::PollType::wait_indefinitely()) {
                self.record_gpu_error(format!(
                    "device.poll failed during async undo ring flush: {err}"
                ));
                while let Some(pending) = self.pending_async_undo.pop_front() {
                    self.release_pending_undo_buffers(pending);
                }
                return;
            }
        }
        while let Some(pending) = self.pending_async_undo.pop_front() {
            self.finalize_mapped_undo_capture(pending);
        }
    }

    fn release_pending_undo_buffers(&mut self, pending: PendingAsyncUndoCapture) {
        for cap in pending.before_captures {
            cap.staging.unmap();
            self.undo_staging_ring.release(cap.staging);
        }
        if let Some(cap) = pending.after_capture {
            cap.staging.unmap();
            self.undo_staging_ring.release(cap.staging);
        }
    }

    fn finalize_mapped_undo_capture(&mut self, pending: PendingAsyncUndoCapture) {
        if pending.any_failed() || !pending.is_ready() {
            self.release_pending_undo_buffers(pending);
            return;
        }

        // Compare raw mapped byte slices BEFORE LZ4 compression so unchanged halo/dry/settled
        // channels skip LZ4 completely while producing the exact same CoW delta!
        let mut trimmed_before = BTreeMap::new();
        let mut trimmed_after = BTreeMap::new();
        {
            let before_views: Vec<_> = pending
                .before_captures
                .iter()
                .filter_map(|c| {
                    c.staging
                        .slice(..)
                        .get_mapped_range()
                        .ok()
                        .map(|view| (view, &c.entries))
                })
                .collect();
            let after_view = pending.after_capture.as_ref().and_then(|c| {
                c.staging
                    .slice(..)
                    .get_mapped_range()
                    .ok()
                    .map(|view| (view, &c.entries))
            });

            let mut before_raw: HashMap<TileChannelKey, Option<&[u8]>> = HashMap::with_capacity(
                pending.before_empty_keys.len()
                    + pending
                        .before_captures
                        .iter()
                        .map(|c| c.entries.len())
                        .sum::<usize>(),
            );
            for &key in &pending.before_empty_keys {
                before_raw.insert(key, None);
            }
            for (view, entries) in &before_views {
                let slice: &[u8] = view;
                for &(key, off, len) in *entries {
                    let s = off as usize;
                    before_raw
                        .entry(key)
                        .or_insert(Some(&slice[s..s + len as usize]));
                }
            }

            let mut after_raw: HashMap<TileChannelKey, &[u8]> =
                HashMap::with_capacity(after_view.as_ref().map_or(0, |(_, e)| e.len()));
            if let Some((view, entries)) = after_view.as_ref() {
                let slice: &[u8] = view;
                for &(key, off, len) in *entries {
                    let s = off as usize;
                    after_raw.insert(key, &slice[s..s + len as usize]);
                }
            }

            type RawTileDiff<'a> = (TileChannelKey, Option<&'a [u8]>, Option<&'a [u8]>);
            let mut changed: Vec<RawTileDiff<'_>> = Vec::new();
            for (key, b_opt) in before_raw {
                let a_opt = after_raw.get(&key).copied();
                if b_opt != a_opt {
                    changed.push((key, b_opt, a_opt));
                }
            }

            if changed.len() < 8 {
                for (key, b_opt, a_opt) in changed {
                    let b_val = b_opt
                        .map(CompressedTilePayload::from_raw)
                        .unwrap_or_else(CompressedTilePayload::empty);
                    let a_val = a_opt
                        .map(CompressedTilePayload::from_raw)
                        .unwrap_or_else(CompressedTilePayload::empty);
                    trimmed_before.insert(key, b_val);
                    trimmed_after.insert(key, a_val);
                }
            } else {
                let threads = std::thread::available_parallelism()
                    .map(|n| n.get())
                    .unwrap_or(4)
                    .min(8)
                    .min(changed.len());
                let chunk_size = changed.len().div_ceil(threads);
                std::thread::scope(|scope| {
                    let handles: Vec<_> = changed
                        .chunks(chunk_size)
                        .map(|chunk| {
                            scope.spawn(move || {
                                chunk
                                    .iter()
                                    .map(|&(key, b_opt, a_opt)| {
                                        let b_val = b_opt
                                            .map(CompressedTilePayload::from_raw)
                                            .unwrap_or_else(CompressedTilePayload::empty);
                                        let a_val = a_opt
                                            .map(CompressedTilePayload::from_raw)
                                            .unwrap_or_else(CompressedTilePayload::empty);
                                        (key, b_val, a_val)
                                    })
                                    .collect::<Vec<_>>()
                            })
                        })
                        .collect();
                    for h in handles {
                        if let Ok(part) = h.join() {
                            for (key, b_val, a_val) in part {
                                trimmed_before.insert(key, b_val);
                                trimmed_after.insert(key, a_val);
                            }
                        }
                    }
                });
            }
        }

        let label = pending.label.clone();
        self.release_pending_undo_buffers(pending);

        if !trimmed_before.is_empty() {
            self.undo_history.push(UndoDelta {
                label,
                before_tiles: trimmed_before,
                after_tiles: trimmed_after,
                before_meta: None,
                after_meta: None,
            });
            self.async_undo_finalized_count = self.async_undo_finalized_count.saturating_add(1);
        }
    }

    fn finalize_active_stroke_undo(&mut self) {
        self.flush_pending_async_undo_blocking();
    }

    pub fn resize_surface(&mut self, width: u32, height: u32, scale_factor: f32) {
        self.config.surface_width = width.max(1);
        self.config.surface_height = height.max(1);
        self.config.scale_factor = scale_factor.max(1.0);
        if let Some(ctx) = self.surface_ctx.as_mut() {
            if ctx.config.width != self.config.surface_width
                || ctx.config.height != self.config.surface_height
            {
                ctx.config.width = self.config.surface_width;
                ctx.config.height = self.config.surface_height;
                ctx.surface.configure(&self.device, &ctx.config);
                ctx.needs_reconfigure = false;
                self.viewport_renderer
                    .ensure_surface_format(&self.device, ctx.config.format);
            }
        }
    }

    pub fn set_canvas_preset(&mut self, preset: CanvasSizePreset) {
        if self.config.canvas_preset == preset {
            return;
        }
        self.reset_document_internal(
            preset,
            self.support_kind,
            self.support_warmth,
            self.config.paper_seed,
        );
    }

    fn reset_document_internal(
        &mut self,
        preset: CanvasSizePreset,
        support: SupportKind,
        warmth: f32,
        seed: u64,
    ) {
        self.flush_pending_async_undo_blocking();
        self.config.canvas_preset = preset;
        self.config.paper_seed = seed;
        self.support_kind = support;
        self.support_warmth = warmth.clamp(0.0, 1.0);
        self.support_state_gen = self.support_state_gen.wrapping_add(1);

        let (cw, ch) = preset.dimensions();
        let px_per_mm = preset.px_per_mm();
        let support_desc =
            SupportDescriptor::for_kind(self.support_kind, px_per_mm, self.support_warmth, seed);
        self.support_gpu = self.get_or_upload_support_gpu(support_desc);

        self.pending_dabs.clear();
        self.stroke_pipeline.reset();
        self.active_stroke_undo = None;
        self.pending_tray_undo = None;
        self.undo_history.clear();
        self.sim_accumulator = 0.0;

        self.compositor.resize_canvas(&self.device, cw, ch);
        self.compositor
            .ensure_paper_macro_noise_seed(&self.queue, seed as u32);
        self.compositor
            .set_optical_state_generations(self.support_state_gen, self.custom_pigment_gen);
        self.viewport_renderer
            .bind_composite(&self.device, self.compositor.composite_view());

        self.next_layer_id = 2;
        self.layer_lru_epoch = self.layer_lru_epoch.saturating_add(1);
        let layer0 = self.create_fresh_layer(1, "Capa 1".to_string());
        self.layers.replace(LayerStack::new(layer0));
        self.sync_active_layer_controls();

        self.rebuild_caches_and_recomposite();
        self.refresh_telemetry(60.0);
    }

    pub fn set_viewport(&mut self, mut viewport: ViewportTransform) {
        // Preserve engine-tracked safe insets when caller only updates pan/zoom/rotation/flip.
        if viewport.safe_insets == ViewportSafeInsets::default() {
            viewport.safe_insets = self.viewport.safe_insets;
        }
        self.viewport = viewport;
    }

    pub fn set_viewport_safe_insets(&mut self, insets: ViewportSafeInsets) {
        self.viewport.safe_insets = insets.sanitized();
    }

    pub fn set_brush_dynamics(&mut self, dynamics: BrushDynamics) {
        let sanitized = dynamics.sanitized();
        self.brush.dynamics = sanitized;
        self.layers
            .active_mut()
            .medium
            .set_active_dynamics(sanitized);
    }

    pub fn brush_dynamics(&self) -> BrushDynamics {
        self.brush.dynamics
    }

    pub fn deposit_pigment_on_mixing_tray(
        &mut self,
        slot: u32,
        x: f32,
        y: f32,
        water: f32,
        load: f32,
    ) {
        self.flush_pending_async_undo_blocking();
        if self.pending_tray_undo.is_some() {
            self.commit_mixing_tray_stroke();
        }
        let before_meta = self.capture_structural_snapshot(true);
        let picked = self.mixing_tray.deposit_pigment_dollop(
            &self.device,
            &self.queue,
            slot,
            x,
            y,
            water,
            load,
        );
        self.tray_render_dirty = true;
        self.tray_snapshot_dirty = true;
        self.set_pigment_recipe(picked);
        let after_meta = self.capture_structural_snapshot(true);
        self.undo_history.push(UndoDelta {
            label: "Depositar pigmento en porcelana".to_string(),
            before_tiles: BTreeMap::new(),
            after_tiles: BTreeMap::new(),
            before_meta: Some(before_meta),
            after_meta: Some(after_meta),
        });
        self.refresh_telemetry(self.target_sim_hz());
    }

    pub fn mixing_tray_dimension() -> u32 {
        MIXING_TRAY_SIZE
    }

    /// Exact logical `[0..512]` `(x, y)` centers for all 5 sculpted porcelain mixing wells
    /// (4 upper mixing cups + 1 wide lower wash terrace), guaranteed strictly inside each basin.
    pub fn mixing_tray_well_centers() -> [[f32; 2]; MIXING_TRAY_WELL_COUNT] {
        MIXING_TRAY_WELL_CENTERS
    }

    /// Snap any logical `[0..512]` mixing tray coordinate cleanly inside the nearest porcelain well.
    /// Returns `([snapped_x, snapped_y], well_id)`.
    pub fn snap_mixing_tray_point(x: f32, y: f32) -> ([f32; 2], u32) {
        snap_logical_point_into_nearest_well(x, y)
    }

    pub fn mixing_tray_brush_radius_norm(pressure: f32, mode: MixingTrayToolMode) -> f32 {
        CeramicMixingTray::brush_radius_normalized(pressure, mode)
    }

    pub fn viewport(&self) -> ViewportTransform {
        self.viewport
    }

    pub fn set_tool(&mut self, tool: ToolKind) {
        self.brush.tool = tool;
    }

    pub fn set_pigment(&mut self, pigment: PigmentId) {
        self.brush.pigment = pigment;
        let recipe = PigmentRecipe::single(pigment, self.brush.water, self.brush.load);
        self.brush.recipe = recipe;
        self.layers
            .active_mut()
            .medium
            .set_active_recipe(Some(recipe));
        self.refresh_telemetry(self.telemetry.sim_hz.max(30.0));
    }

    pub fn set_brush_size(&mut self, size_px: f32) {
        self.brush.size_px = size_px.clamp(2.0, 320.0);
    }

    pub fn set_brush_water(&mut self, water: f32) {
        let w = water.clamp(0.0, 1.0);
        self.brush.water = w;
        self.brush.recipe.water = w;
        let recipe = self.brush.recipe;
        self.layers
            .active_mut()
            .medium
            .set_active_recipe(Some(recipe));
    }

    pub fn set_brush_load(&mut self, load: f32) {
        let l = load.clamp(0.0, 1.0);
        self.brush.load = l;
        self.brush.recipe.load = l;
        let recipe = self.brush.recipe;
        self.layers
            .active_mut()
            .medium
            .set_active_recipe(Some(recipe));
    }

    pub fn set_stabilization(&mut self, mode: StabilizationMode) {
        self.stroke_pipeline.set_stabilization(mode);
    }

    pub fn set_pressure_preset(&mut self, preset: PressureCurvePreset) {
        self.stroke_pipeline.set_pressure_preset(preset);
    }

    pub fn set_gravity(&mut self, tilt_x: f32, tilt_y: f32) {
        let g = Vec2::new(tilt_x, tilt_y).clamp(Vec2::splat(-1.0), Vec2::splat(1.0));
        self.gravity = g;
        self.layers.active_mut().medium.set_gravity(g.x, g.y);
    }

    pub fn set_drying_paused(&mut self, paused: bool) {
        self.drying_paused = paused;
        self.active_layer_mut().medium.set_drying_mode(if paused {
            DryingMode::Paused
        } else {
            DryingMode::Normal
        });
        self.telemetry.wet_state = self.active_layer().medium.wet_state();
    }

    pub fn set_render_mode(&mut self, mode: RenderMode) {
        if self.render_mode != mode {
            self.render_mode = mode;
            self.active_layer_mut().medium.mark_all_tiles_dirty();
        }
    }

    pub fn push_stroke_samples(&mut self, samples: &[StrokeSample]) {
        if samples.is_empty() || self.active_layer().locked {
            return;
        }
        // Process sample-by-sample around Down/Up/Cancel boundaries so single-call strokes
        // and multi-frame streaming strokes both record exact CoW LZ4 Undo deltas!
        for sample in samples {
            match sample.phase {
                StrokePhase::Hover => continue,
                StrokePhase::Cancel => {
                    self.stroke_pipeline.process_samples(
                        &[*sample],
                        &self.brush,
                        &mut self.pending_dabs,
                    );
                    if let Some(active_undo) = self.active_stroke_undo.take() {
                        for cap in active_undo.pending_before_captures {
                            self.undo_staging_ring.release(cap.staging);
                        }
                    }
                    continue;
                }
                StrokePhase::Down => {
                    if self.active_stroke_undo.is_some() {
                        self.flush_pending_dabs_on_active();
                        self.enqueue_active_stroke_undo_async();
                    }
                    let label = if self.brush.tool.is_dry_media() {
                        format!("Trazo {}", self.brush.tool.profile().name)
                    } else {
                        format!("Pincelada {}", self.brush.tool.profile().name)
                    };
                    let dry_media_only = self.brush.tool.is_dry_media()
                        && self.active_layer().medium.active_tile_count() == 0;
                    self.active_stroke_undo = Some(ActiveStrokeUndo {
                        layer_id: self.active_layer().id,
                        label,
                        dry_media_only,
                        captured_tiles: std::collections::HashSet::new(),
                        before_tiles: BTreeMap::new(),
                        pending_before_captures: Vec::new(),
                    });
                    self.stroke_pipeline.process_samples(
                        &[*sample],
                        &self.brush,
                        &mut self.pending_dabs,
                    );
                }
                StrokePhase::Move => {
                    if self.active_stroke_undo.is_none() {
                        let dry_media_only = self.brush.tool.is_dry_media()
                            && self.active_layer().medium.active_tile_count() == 0;
                        self.active_stroke_undo = Some(ActiveStrokeUndo {
                            layer_id: self.active_layer().id,
                            label: "Trazo".to_string(),
                            dry_media_only,
                            captured_tiles: std::collections::HashSet::new(),
                            before_tiles: BTreeMap::new(),
                            pending_before_captures: Vec::new(),
                        });
                    }
                    self.stroke_pipeline.process_samples(
                        &[*sample],
                        &self.brush,
                        &mut self.pending_dabs,
                    );
                }
                StrokePhase::Up => {
                    self.stroke_pipeline.process_samples(
                        &[*sample],
                        &self.brush,
                        &mut self.pending_dabs,
                    );
                    self.flush_pending_dabs_on_active();
                    // Non-blocking staging-buffer ring capture (ZERO blocking `device.poll` on pen-up!).
                    self.enqueue_active_stroke_undo_async();
                    // Refresh deferred mipmaps cleanly on stroke end so zoomed-out views stay crisp.
                    self.composite_active_dirty_internal(true);
                    self.refresh_telemetry(self.target_sim_hz());
                }
            }
        }
    }

    pub fn wet_entire_support(&mut self, amount: f32) {
        if self.active_layer().locked {
            return;
        }
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();
        let active_idx = self.layers.active_index();
        let before_tiles = self.capture_all_layer_tiles_compressed(active_idx);

        let mut enc = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("wet_entire_support"),
            });
        self.layers.active_mut().medium.wet_entire_support(
            &self.device,
            &self.queue,
            &mut enc,
            amount,
        );
        self.queue.submit(Some(enc.finish()));
        self.composite_active_dirty_now();

        let after_tiles = self.capture_all_layer_tiles_compressed(active_idx);
        let mut diff_before = BTreeMap::new();
        let mut diff_after = BTreeMap::new();
        for (k, a_val) in after_tiles {
            let b_val = before_tiles
                .get(&k)
                .cloned()
                .unwrap_or_else(CompressedTilePayload::empty);
            if b_val != a_val {
                diff_before.insert(k, b_val);
                diff_after.insert(k, a_val);
            }
        }
        if !diff_before.is_empty() {
            self.undo_history.push(UndoDelta {
                label: "Humedecer soporte".to_string(),
                before_tiles: diff_before,
                after_tiles: diff_after,
                before_meta: None,
                after_meta: None,
            });
        }
        self.refresh_telemetry(self.target_sim_hz());
    }

    pub fn dry_instantly(&mut self) {
        if self.active_layer().locked {
            return;
        }
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();
        let wet_tiles: Vec<u32> = self.active_layer().medium.tiles().active_tiles().to_vec();
        if wet_tiles.is_empty() {
            self.layers
                .active_mut()
                .medium
                .dry_instantly(&self.device, &self.queue);
            self.refresh_telemetry(60.0);
            return;
        }

        let active_idx = self.layers.active_index();
        let before_tiles = self.capture_layer_tiles_compressed(active_idx, &wet_tiles);

        self.layers
            .active_mut()
            .medium
            .dry_instantly(&self.device, &self.queue);
        self.sim_accumulator = 0.0;
        self.composite_active_dirty_now();

        let after_tiles = self.capture_layer_tiles_compressed(active_idx, &wet_tiles);
        let mut diff_before = BTreeMap::new();
        let mut diff_after = BTreeMap::new();
        for (k, b_val) in before_tiles {
            let a_val = after_tiles
                .get(&k)
                .cloned()
                .unwrap_or_else(CompressedTilePayload::empty);
            if b_val != a_val {
                diff_before.insert(k, b_val);
                diff_after.insert(k, a_val);
            }
        }
        if !diff_before.is_empty() {
            self.undo_history.push(UndoDelta {
                label: "Secar al instante".to_string(),
                before_tiles: diff_before,
                after_tiles: diff_after,
                before_meta: None,
                after_meta: None,
            });
        }
        self.refresh_telemetry(60.0);
    }

    pub fn clear_canvas(&mut self) {
        if self.active_layer().locked {
            return;
        }
        self.pending_dabs.clear();
        self.stroke_pipeline.reset();
        self.active_stroke_undo = None;
        self.flush_pending_async_undo_blocking();
        self.pending_tray_undo = None;
        self.sim_accumulator = 0.0;

        let before_tiles = self.capture_all_layer_tiles_compressed(self.layers.active_index());
        self.layers
            .active_mut()
            .medium
            .clear_with_device(&self.device, &self.queue);
        self.active_layer_mut().custom_slots_dirty_mask = 0;
        self.compositor.invalidate_bind_group();
        self.composite_active_dirty_now();

        if !before_tiles.is_empty() {
            let after_tiles: BTreeMap<TileChannelKey, CompressedTilePayload> = before_tiles
                .keys()
                .map(|&k| (k, CompressedTilePayload::empty()))
                .collect();
            self.undo_history.push(UndoDelta {
                label: "Limpiar capa".to_string(),
                before_tiles,
                after_tiles,
                before_meta: None,
                after_meta: None,
            });
        }
        self.refresh_telemetry(60.0);
    }

    fn target_sim_hz(&self) -> f32 {
        if self.config.canvas_preset == CanvasSizePreset::Canvas4K
            && self.active_layer().medium.active_tile_fraction() > 0.65
        {
            30.0
        } else {
            60.0
        }
    }

    pub fn tick_and_render(&mut self, dt_sec: f32) -> Result<(), EngineError> {
        let frame_start = Instant::now();
        let dt_clamped = if dt_sec.is_finite() {
            dt_sec.clamp(0.0, 0.05)
        } else {
            1.0 / 60.0
        };

        // 1. Poll async tile-stats & reservoir readback on the SINGLE active layer (ADR-0003),
        //    plus non-blocking completion of any in-flight stroke-end CoW undo staging buffers
        //    and optional GPU timestamp query readbacks!
        self.layers
            .active_mut()
            .medium
            .poll_async_readback(&self.device, &self.queue);
        self.poll_pending_async_undo_nonblocking();
        if let Some(profiler) = self.gpu_profiler.as_mut() {
            profiler.poll_readbacks(&self.device, false);
        }

        let sim_hz = self.target_sim_hz();
        let step_dt = 1.0 / sim_hz;

        let mut encoder = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("watercolor_frame_encoder"),
            });

        // If a stroke is active in-flight, encode pre-stroke CoW tile copies directly into this
        // frame's CommandEncoder BEFORE mutating GPU pools (ZERO mid-stroke `device.poll` stalls!).
        if let Some(dry_media_only) = self.active_stroke_undo.as_ref().map(|u| u.dry_media_only) {
            if !self.pending_dabs.is_empty() {
                let touched = self
                    .active_layer()
                    .medium
                    .predict_touched_tiles(&self.pending_dabs);
                if dry_media_only {
                    self.encode_before_tiles_for_active_stroke(&mut encoder, &touched);
                } else {
                    let halo = self.expand_tiles_with_halo(&touched);
                    self.encode_before_tiles_for_active_stroke(&mut encoder, &halo);
                }
            }
            if !dry_media_only {
                let active_count = self.active_layer().medium.active_tile_count();
                if active_count > 0 && active_count <= 64 {
                    let active_list = self.active_layer().medium.tiles().active_tiles().to_vec();
                    self.encode_before_tiles_for_active_stroke(&mut encoder, &active_list);
                }
            }
        }

        // 2. Apply queued brush dabs into sparse pools + live GPU brush reservoir.
        if !self.pending_dabs.is_empty() {
            self.record_active_custom_slot_usage();
            let dabs = core::mem::take(&mut self.pending_dabs);
            self.layers.active_mut().medium.apply_dabs(
                &self.device,
                &self.queue,
                &mut encoder,
                &dabs,
            );
        }

        // 3. Single Active Simulation Invariant (ADR-0003): ONLY active layer advances physics!
        let mut stepped = false;
        if self.active_layer().medium.active_tile_count() > 0 {
            self.sim_accumulator = (self.sim_accumulator + dt_clamped).min(step_dt * 3.0);
            let substeps = ((self.sim_accumulator / step_dt).floor() as u32).min(3);
            if substeps > 0 {
                self.layers.active_mut().medium.step_simulation_batch(
                    &self.device,
                    &self.queue,
                    &mut encoder,
                    substeps,
                    step_dt,
                );
                self.sim_accumulator -= step_dt * (substeps as f32);
                stepped = true;
            }
        } else {
            self.sim_accumulator = 0.0;
        }

        let readback_slot = if stepped {
            self.layers
                .active_mut()
                .medium
                .encode_stats_readback_if_due(&mut encoder, false)
        } else {
            None
        };

        // 4. Incrementally composite ONLY genuinely changed dirty tiles via GPU fingerprint filter
        //    + indirect dispatch + sparse 3-level spectral caches!
        let active_id = self.active_layer().id;
        let active_opacity = if self.active_layer().visible {
            self.active_layer().opacity
        } else {
            0.0
        };
        let active_blend = self.active_layer().blend_mode;
        let eff_scale = self.current_effective_scale();
        let profiling_active = self.gpu_profiler.as_ref().is_some_and(|p| p.enabled);
        let mut ts_mask = 0u8;

        let comp_ts = if profiling_active {
            self.gpu_profiler
                .as_ref()
                .map(|p| (&p.query_set, 0u32, 1u32))
        } else {
            None
        };
        let dirty_dispatched = self.compositor.composite_dirty_with_timestamps(
            &self.device,
            &self.queue,
            &mut encoder,
            &mut self.layers.active_mut().medium,
            active_id,
            active_opacity,
            active_blend,
            self.render_mode,
            comp_ts,
        );
        if profiling_active && dirty_dispatched > 0 {
            ts_mask |= 1;
        }

        // Lazy mipmap pyramid update: ONLY regenerate when viewport actually minifies (`eff_scale < 0.88`),
        // avoiding wasted full-4K mip dispatches while painting zoomed-in at 120 Hz!
        if eff_scale < 0.88 {
            let mip_ts = if profiling_active {
                self.gpu_profiler
                    .as_ref()
                    .map(|p| (&p.query_set, 2u32, 3u32))
            } else {
                None
            };
            if self.compositor.ensure_mipmaps_fresh_with_timestamps(
                &self.queue,
                &mut encoder,
                mip_ts,
            ) && profiling_active
            {
                ts_mask |= 2;
            }
        }

        // 5. Present O(1) viewport quad if attached to a live `CAMetalLayer` surface.
        let mut acquired_frame: Option<wgpu::SurfaceTexture> = None;
        if let Some(ctx) = self.surface_ctx.as_mut() {
            if ctx.needs_reconfigure {
                ctx.surface.configure(&self.device, &ctx.config);
                ctx.needs_reconfigure = false;
            }
            match ctx.surface.get_current_texture() {
                wgpu::CurrentSurfaceTexture::Success(tex) => {
                    acquired_frame = Some(tex);
                }
                wgpu::CurrentSurfaceTexture::Suboptimal(tex) => {
                    ctx.needs_reconfigure = true;
                    acquired_frame = Some(tex);
                }
                wgpu::CurrentSurfaceTexture::Outdated | wgpu::CurrentSurfaceTexture::Lost => {
                    ctx.surface.configure(&self.device, &ctx.config);
                    ctx.needs_reconfigure = false;
                }
                wgpu::CurrentSurfaceTexture::Timeout | wgpu::CurrentSurfaceTexture::Occluded => {}
                wgpu::CurrentSurfaceTexture::Validation => {
                    log::warn!("wgpu surface validation warning during get_current_texture");
                }
            }

            if let Some(frame) = acquired_frame.as_ref() {
                let view = frame
                    .texture
                    .create_view(&wgpu::TextureViewDescriptor::default());
                let (cw, ch) = self.layers.active().medium.tiles().canvas_dims();
                let is_premultiplied =
                    ctx.config.alpha_mode == wgpu::CompositeAlphaMode::PreMultiplied;
                let vp_ts = if profiling_active {
                    self.gpu_profiler
                        .as_ref()
                        .map(|p| (&p.query_set, 4u32, 5u32))
                } else {
                    None
                };
                self.viewport_renderer.render_to_view_configured(
                    &self.queue,
                    &mut encoder,
                    &view,
                    ctx.config.width,
                    ctx.config.height,
                    cw,
                    ch,
                    self.viewport,
                    self.config.scale_factor,
                    self.studio_theme,
                    false,
                    false,
                    ctx.surface_supports_transparent_desk,
                    is_premultiplied,
                    self.display_color_space,
                    true,
                    vp_ts,
                );
                if profiling_active {
                    ts_mask |= 4;
                }
            }
        }

        let ts_slot = self
            .gpu_profiler
            .as_mut()
            .and_then(|p| p.encode_resolve(&mut encoder, ts_mask));

        self.queue.submit(Some(encoder.finish()));

        if let Some(slot_idx) = readback_slot {
            self.layers.active_mut().medium.arm_stats_readback(slot_idx);
        }
        if let (Some(profiler), Some(slot_idx)) = (self.gpu_profiler.as_mut(), ts_slot) {
            profiler.arm_slot(slot_idx);
        }
        if let Some(frame) = acquired_frame {
            self.queue.present(frame);
        }

        let elapsed_ms = frame_start.elapsed().as_secs_f32() * 1000.0;
        let inst_fps = if dt_clamped > 1e-4 {
            (1.0 / dt_clamped).clamp(1.0, 240.0)
        } else {
            self.ema_fps
        };
        self.ema_fps = 0.88 * self.ema_fps + 0.12 * inst_fps;
        self.ema_frame_ms = 0.85 * self.ema_frame_ms + 0.15 * elapsed_ms;
        self.refresh_telemetry(sim_hz);

        Ok(())
    }

    pub fn step_simulation_headless(&mut self, steps: u32, dt_sec: f32) {
        let step_dt = if dt_sec.is_finite() {
            dt_sec.clamp(0.002, 0.05)
        } else {
            1.0 / 60.0
        };

        self.flush_pending_dabs_on_active();

        let mut remaining = steps;
        while remaining > 0 && self.active_layer().medium.active_tile_count() > 0 {
            let batch = remaining.min(8);
            let mut enc = self
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("headless_sim_batch"),
                });
            self.layers.active_mut().medium.step_simulation_batch(
                &self.device,
                &self.queue,
                &mut enc,
                batch,
                step_dt,
            );
            self.queue.submit(Some(enc.finish()));
            self.layers
                .active_mut()
                .medium
                .sync_tile_stats_blocking(&self.device, &self.queue);
            remaining -= batch;
        }

        self.composite_active_dirty_now();
        if let Err(err) = self.device.poll(wgpu::PollType::wait_indefinitely()) {
            self.record_gpu_error(format!(
                "device.poll failed during step_simulation_headless: {err}"
            ));
        }
        self.refresh_telemetry(1.0 / step_dt);
    }

    /// Render the active canvas sheet directly to an 8-bit Display P3 / sRGB-transfer RGBA buffer.
    pub fn render_to_rgba8_display_p3(
        &mut self,
        out_width: u32,
        out_height: u32,
    ) -> Result<Vec<u8>, EngineError> {
        self.render_offscreen_rgba8_with_space(
            out_width,
            out_height,
            true,
            DisplayColorSpace::DisplayP3,
        )
    }

    /// Render the active canvas sheet directly to an 8-bit standard sRGB RGBA buffer (converting
    /// Linear Display P3 -> Linear sRGB and clamping so non-P3 displays never oversaturate).
    pub fn render_to_rgba8_srgb(
        &mut self,
        out_width: u32,
        out_height: u32,
    ) -> Result<Vec<u8>, EngineError> {
        self.render_offscreen_rgba8_with_space(out_width, out_height, true, DisplayColorSpace::Srgb)
    }

    /// Render the full studio viewport (desk surround, safe-inset framing, scale-invariant shadows,
    /// and trilinear mipmapped cotton sheet) offscreen into Display P3 RGBA8 bytes.
    pub fn render_viewport_rgba8_display_p3(
        &mut self,
        out_width: u32,
        out_height: u32,
    ) -> Result<Vec<u8>, EngineError> {
        self.render_offscreen_rgba8_with_space(
            out_width,
            out_height,
            false,
            DisplayColorSpace::DisplayP3,
        )
    }

    /// Number of mipmap levels currently allocated on the GPU composite texture (`<= 6`).
    pub fn composite_mip_count(&self) -> u32 {
        self.compositor.composite_mip_count()
    }

    #[allow(dead_code)]
    fn render_offscreen_rgba8(
        &mut self,
        out_width: u32,
        out_height: u32,
        direct_canvas_mode: bool,
    ) -> Result<Vec<u8>, EngineError> {
        self.render_offscreen_rgba8_with_space(
            out_width,
            out_height,
            direct_canvas_mode,
            self.display_color_space,
        )
    }

    fn render_offscreen_rgba8_with_space(
        &mut self,
        out_width: u32,
        out_height: u32,
        direct_canvas_mode: bool,
        color_space: DisplayColorSpace,
    ) -> Result<Vec<u8>, EngineError> {
        let w = out_width.max(1);
        let h = out_height.max(1);

        self.flush_pending_dabs_on_active();

        let mut encoder = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("render_to_rgba8_offscreen"),
            });

        let active_id = self.active_layer().id;
        let active_opacity = if self.active_layer().visible {
            self.active_layer().opacity
        } else {
            0.0
        };
        let active_blend = self.active_layer().blend_mode;
        self.compositor.composite_dirty(
            &self.device,
            &self.queue,
            &mut encoder,
            &mut self.layers.active_mut().medium,
            active_id,
            active_opacity,
            active_blend,
            self.render_mode,
        );
        self.compositor
            .ensure_mipmaps_fresh(&self.queue, &mut encoder);

        let target_tex = self.device.create_texture(&wgpu::TextureDescriptor {
            label: Some("offscreen_export_rgba8_srgb"),
            size: wgpu::Extent3d {
                width: w,
                height: h,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba8UnormSrgb,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
            texture_binding_view_dimension: None,
        });
        let target_view = target_tex.create_view(&wgpu::TextureViewDescriptor::default());

        let (cw, ch) = self.active_layer().medium.tiles().canvas_dims();
        self.viewport_renderer.render_to_view_configured(
            &self.queue,
            &mut encoder,
            &target_view,
            w,
            h,
            cw,
            ch,
            self.viewport,
            self.config.scale_factor,
            self.studio_theme,
            direct_canvas_mode,
            true,
            false,
            false,
            color_space,
            true,
            None,
        );

        let unpadded_bpr = w * 4;
        let align = wgpu::COPY_BYTES_PER_ROW_ALIGNMENT;
        let padded_bpr = unpadded_bpr.div_ceil(align) * align;
        let buf_size = (padded_bpr as u64) * (h as u64);

        let staging = self.device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("offscreen_export_readback"),
            size: buf_size,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });

        encoder.copy_texture_to_buffer(
            wgpu::TexelCopyTextureInfo {
                texture: &target_tex,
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

        self.queue.submit(Some(encoder.finish()));

        let res = read_buffer_blocking(&self.device, &staging, "offscreen_rgba8", |mapped| {
            let mut out = vec![0u8; (w as usize) * (h as usize) * 4];
            for row in 0..h as usize {
                let src_start = row * padded_bpr as usize;
                let dst_start = row * unpadded_bpr as usize;
                out[dst_start..dst_start + unpadded_bpr as usize]
                    .copy_from_slice(&mapped[src_start..src_start + unpadded_bpr as usize]);
            }
            Ok(out)
        });
        if let Err(ref err) = res {
            self.record_gpu_error(err.to_string());
        }
        res
    }

    pub fn telemetry(&self) -> EngineTelemetry {
        self.telemetry
    }

    fn refresh_telemetry(&mut self, sim_hz: f32) {
        let preview_key = recipe_preview_cache_key(
            &self.brush.recipe,
            self.support_kind,
            self.support_warmth,
            self.custom_pigment_gen,
        );
        let active_recipe_p3 = if preview_key == self.cached_recipe_preview_key {
            self.cached_recipe_preview_p3
        } else {
            let custom = self.custom_gpu_slots();
            let computed = recipe_preview_p3(
                &self.brush.recipe,
                &self.catalog,
                &custom,
                &self.support_gpu.descriptor().paper_reflectance,
            );
            self.cached_recipe_preview_key = preview_key;
            self.cached_recipe_preview_p3 = computed;
            computed
        };

        let active = self.active_layer();
        let (cw, ch) = active.medium.tiles().canvas_dims();
        let res = active.medium.reservoir_state();
        let vram_bytes = self.estimated_vram_bytes();
        let pending_undo_steps = self.pending_async_undo.len();
        let pending_undo_bytes: u64 = self
            .pending_async_undo
            .iter()
            .map(|p| p.estimated_bytes)
            .sum();

        self.telemetry = EngineTelemetry {
            fps: self.ema_fps,
            gpu_frame_ms: self.ema_frame_ms,
            sim_hz,
            active_tiles: active.medium.active_tile_count(),
            total_tiles: active.medium.total_tile_count(),
            vram_bytes,
            wet_state: active.medium.wet_state(),
            canvas_width: cw,
            canvas_height: ch,
            brush_water_remaining: res.water_remaining,
            brush_pigment_remaining: res.pigment_remaining,
            layer_count: self.layers.len() as u32,
            active_layer_index: self.layers.active_index() as u32,
            can_undo: self.undo_history.can_undo() || pending_undo_steps > 0,
            can_redo: self.undo_history.can_redo(),
            undo_steps: (self.undo_history.undo_len() + pending_undo_steps) as u32,
            redo_steps: self.undo_history.redo_len() as u32,
            undo_ram_bytes: self
                .undo_history
                .total_bytes()
                .saturating_add(pending_undo_bytes),
            active_recipe_p3,
        };
    }

    // ---- Complete v1 Studio Public API ----

    pub fn set_pigment_recipe(&mut self, recipe: PigmentRecipe) {
        self.brush.recipe = recipe;
        let dom = recipe.dominant_slot();
        if dom < 14 {
            self.brush.pigment = PigmentId::from_u32(dom as u32);
        }
        self.brush.water = recipe.water.clamp(0.0, 1.0);
        self.brush.load = recipe.load.clamp(0.0, 1.0);
        self.layers
            .active_mut()
            .medium
            .set_active_recipe(Some(recipe));
        self.refresh_telemetry(self.telemetry.sim_hz.max(30.0));
    }

    pub fn active_recipe(&self) -> PigmentRecipe {
        self.brush.recipe
    }

    pub fn set_custom_pigment(
        &mut self,
        slot: usize,
        color_p3: ColorP3,
        opacity: CustomOpacityLevel,
        name: &str,
    ) -> Result<PigmentGpuData, EngineError> {
        let target_slot = if slot >= 15 { 15 } else { 14 };
        // Flush pending work and bake any existing painted tiles referencing `target_slot` into
        // `dry_RT` across ALL layers (including paginated layers!) BEFORE redefining the global
        // custom K/S slot so existing strokes on any layer are NEVER recolored!
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();
        self.bake_custom_pigment_slot_across_all_layers(target_slot);

        let (k, s) = engine_core::upsample_p3_to_pigment_ks(color_p3, opacity);
        let clean_name = if name.trim().is_empty() {
            if target_slot == 14 {
                "Personalizado 1".to_string()
            } else {
                "Personalizado 2".to_string()
            }
        } else {
            name.trim().to_string()
        };
        let entry = CustomPigmentEntry {
            slot: target_slot as u32,
            name: clean_name,
            k,
            s,
            opacity,
            preview_p3: color_p3,
        };
        let gpu_data = entry.to_gpu_data();
        self.custom_pigments[target_slot - 14] = Some(entry);
        self.custom_pigment_gen = self.custom_pigment_gen.wrapping_add(1);
        self.upload_pigment_table();
        self.tray_render_dirty = true;
        self.compositor
            .set_optical_state_generations(self.support_state_gen, self.custom_pigment_gen);

        // Automatically load the newly created custom pigment into the active brush recipe!
        let recipe =
            PigmentRecipe::single_slot(target_slot, self.brush.water, self.brush.load.max(0.65));
        self.set_pigment_recipe(recipe);
        // Invalidate & rebuild ALL layer caches (below, above, and active), not just active layer!
        self.rebuild_caches_and_recomposite();
        self.enforce_inactive_layer_vram_budget();
        self.refresh_telemetry(self.target_sim_hz());
        Ok(gpu_data)
    }

    pub fn rinse_brush(&mut self) {
        self.brush.load = 0.0;
        self.brush.water = 0.78;
        self.brush.recipe = PigmentRecipe {
            slots: [0.0; MAX_PIGMENT_SLOTS],
            water: 0.78,
            load: 0.0,
        };
        let q = &self.queue;
        let active = self.layers.active_mut();
        active.medium.set_active_recipe(Some(self.brush.recipe));
        active.medium.reset_reservoir_for_rinse(q);
        self.refresh_telemetry(self.telemetry.sim_hz.max(30.0));
    }

    pub fn set_drying_speed(&mut self, speed: f32) {
        let clamped = if speed.is_finite() {
            speed.clamp(0.25, 3.0)
        } else {
            1.0
        };
        self.drying_speed = clamped;
        for layer in &mut self.layers {
            layer.medium.set_drying_speed(clamped);
        }
    }

    pub fn set_pressure_spline(
        &mut self,
        p1_x: f32,
        p1_y: f32,
        p2_x: f32,
        p2_y: f32,
        deadzone: f32,
    ) {
        self.stroke_pipeline.set_pressure_spline(PressureSpline {
            p1_x,
            p1_y,
            p2_x,
            p2_y,
            deadzone,
        });
    }

    pub fn set_studio_theme(&mut self, theme: StudioTheme) {
        self.studio_theme = theme;
    }

    pub fn set_support(&mut self, kind: SupportKind, warmth: f32) {
        let w = if warmth.is_finite() {
            warmth.clamp(0.0, 1.0)
        } else {
            kind.default_warmth()
        };
        if self.support_kind == kind && (self.support_warmth - w).abs() < 1e-4 {
            return;
        }
        self.flush_pending_async_undo_blocking();
        let before_meta = self.capture_structural_snapshot(false);
        self.apply_support_internal(kind, w);
        let after_meta = self.capture_structural_snapshot(false);
        self.undo_history.push(UndoDelta {
            label: "Cambiar soporte".to_string(),
            before_tiles: BTreeMap::new(),
            after_tiles: BTreeMap::new(),
            before_meta: Some(before_meta),
            after_meta: Some(after_meta),
        });
        self.refresh_telemetry(self.telemetry.sim_hz.max(30.0));
    }

    fn get_or_upload_support_gpu(&mut self, desc: SupportDescriptor) -> Arc<SupportGpuResources> {
        let key = (desc.kind, desc.seed);
        if let Some(cached) = self.support_cache.get(&key) {
            cached.write_descriptor_uniform(&self.queue, &desc);
            return Arc::clone(cached);
        }
        let support_map = ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, desc);
        let uploaded = Arc::new(SupportGpuResources::upload(
            &self.device,
            &self.queue,
            &support_map,
        ));
        if self.support_cache.len() >= 8 {
            self.support_cache.clear();
        }
        self.support_cache.insert(key, Arc::clone(&uploaded));
        uploaded
    }

    fn apply_support_internal(&mut self, kind: SupportKind, warmth: f32) {
        let w = warmth.clamp(0.0, 1.0);
        let px_per_mm = self.config.canvas_preset.px_per_mm();
        let desc = SupportDescriptor::for_kind(kind, px_per_mm, w, self.config.paper_seed);

        if kind == self.support_kind {
            // Live warmth slider fast path: rewrites the shared 64-byte uniform buffer and
            // interior-mutable descriptor in <0.01ms without regenerating 1024² maps or BindGroups!
            self.support_warmth = w;
            self.support_gpu
                .write_descriptor_uniform(&self.queue, &desc);
        } else {
            self.support_kind = kind;
            self.support_warmth = w;
            self.support_gpu = self.get_or_upload_support_gpu(desc);
            for layer in &mut self.layers {
                layer.medium.set_support_gpu(Arc::clone(&self.support_gpu));
            }
            self.compositor.invalidate_bind_group();
        }
        self.support_state_gen = self.support_state_gen.wrapping_add(1);
        self.compositor
            .set_optical_state_generations(self.support_state_gen, self.custom_pigment_gen);
        self.active_layer_mut().medium.mark_all_tiles_dirty();
        self.composite_active_dirty_now();
    }

    pub fn support_kind(&self) -> SupportKind {
        self.support_kind
    }

    pub fn support_warmth(&self) -> f32 {
        self.support_warmth
    }

    pub fn layer_count(&self) -> usize {
        self.layers.len()
    }

    pub fn active_layer_index(&self) -> usize {
        self.layers.active_index()
    }

    pub fn layer_info(&self, idx: usize) -> Option<LayerInfo> {
        self.layers.get(idx).map(LayerState::info)
    }

    pub fn add_layer(&mut self, name: &str) -> usize {
        if self.layers.len() >= crate::document::MAX_LAYERS {
            log::warn!(
                "add_layer rejected: layer stack already at maximum limit ({})",
                crate::document::MAX_LAYERS
            );
            return usize::MAX;
        }
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();

        let min_new = self.per_layer_metadata_vram_bytes();
        if self.estimated_vram_bytes().saturating_add(min_new) > self.max_vram_budget_bytes
            || self.layers.len() >= self.effective_max_layers()
        {
            self.evict_all_evictable_inactive_layers();
        }
        if self.estimated_vram_bytes().saturating_add(min_new) > self.max_vram_budget_bytes
            || self.layers.len() >= self.effective_max_layers()
        {
            log::warn!(
                "add_layer rejected: memory-aware layer cap reached (layers={}, effective_max={}, est_vram={} B, max_budget={} B)",
                self.layers.len(),
                self.effective_max_layers(),
                self.estimated_vram_bytes(),
                self.max_vram_budget_bytes
            );
            return usize::MAX;
        }

        let before_meta = self.capture_structural_snapshot(false);

        let id = self.next_layer_id;
        self.next_layer_id += 1;
        let clean_name = if name.trim().is_empty() {
            format!("Capa {}", self.layers.len() + 1)
        } else {
            name.trim().to_string()
        };
        let new_layer = self.create_fresh_layer(id, clean_name);
        let insert_idx = self.layers.insert_above_active(new_layer);
        self.touch_layer(insert_idx);
        self.sync_active_layer_controls();
        self.rebuild_caches_and_recomposite();
        self.enforce_inactive_layer_vram_budget();

        let after_meta = self.capture_structural_snapshot(false);
        self.undo_history.push(UndoDelta {
            label: "Nueva capa".to_string(),
            before_tiles: BTreeMap::new(),
            after_tiles: BTreeMap::new(),
            before_meta: Some(before_meta),
            after_meta: Some(after_meta),
        });
        self.refresh_telemetry(self.target_sim_hz());
        insert_idx
    }

    pub fn duplicate_layer(&mut self, idx: usize) -> Option<usize> {
        if idx >= self.layers.len() || self.layers.len() >= crate::document::MAX_LAYERS {
            return None;
        }
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();

        let min_new = self.per_layer_metadata_vram_bytes();
        if self.estimated_vram_bytes().saturating_add(min_new) > self.max_vram_budget_bytes
            || self.layers.len() >= self.effective_max_layers()
        {
            self.evict_all_evictable_inactive_layers();
        }
        if self.estimated_vram_bytes().saturating_add(min_new) > self.max_vram_budget_bytes
            || self.layers.len() >= self.effective_max_layers()
        {
            log::warn!(
                "duplicate_layer rejected: memory-aware layer cap reached (layers={}, effective_max={}, est_vram={} B, max_budget={} B)",
                self.layers.len(),
                self.effective_max_layers(),
                self.estimated_vram_bytes(),
                self.max_vram_budget_bytes
            );
            return None;
        }

        let before_meta = self.capture_structural_snapshot(false);

        let id = self.next_layer_id;
        self.next_layer_id += 1;
        let src_info = self.layers[idx].info();
        let src_custom_mask = self.layers[idx].custom_slots_dirty_mask;
        let mut dup = self.create_fresh_layer(id, format!("{} copia", src_info.name));
        dup.visible = src_info.visible;
        dup.opacity = src_info.opacity;
        dup.blend_mode = src_info.blend_mode;
        dup.locked = false;
        dup.custom_slots_dirty_mask = src_custom_mask;

        if let Some(paged) = self.layers[idx].paged_out.as_ref() {
            let work: Vec<((u32, TileChannelKind), &[u8])> = paged
                .tiles_lz4
                .iter()
                .map(|(k, v)| (*k, v.as_slice()))
                .collect();
            if let Err(err) =
                dup.medium
                    .tiles_mut()
                    .restore_layer_tile_lz4(&self.device, &self.queue, &work)
            {
                self.record_gpu_error(format!(
                    "duplicate_layer failed restoring paged layer {idx}: {err}"
                ));
                return None;
            }
            dup.medium.refresh_wet_state();
        } else {
            let mut enc = self
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("duplicate_layer_gpu_clone"),
                });
            self.layers[idx].medium.tiles().clone_gpu_tiles_into(
                &self.device,
                &self.queue,
                &mut enc,
                dup.medium.tiles_mut(),
            );
            self.queue.submit(Some(enc.finish()));
            dup.medium.refresh_wet_state();
        }

        let insert_idx = self.layers.insert_at(idx + 1, dup, true);
        self.touch_layer(insert_idx);
        self.sync_active_layer_controls();
        self.rebuild_caches_and_recomposite();
        self.enforce_inactive_layer_vram_budget();

        let after_tiles = self.capture_all_layer_tiles_compressed(insert_idx);
        let after_meta = self.capture_structural_snapshot(false);
        self.undo_history.push(UndoDelta {
            label: "Duplicar capa".to_string(),
            before_tiles: BTreeMap::new(),
            after_tiles,
            before_meta: Some(before_meta),
            after_meta: Some(after_meta),
        });
        self.refresh_telemetry(self.target_sim_hz());
        Some(insert_idx)
    }

    pub fn delete_layer(&mut self, idx: usize) -> bool {
        if self.layers.len() <= 1 || idx >= self.layers.len() {
            return false;
        }
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();
        let before_meta = self.capture_structural_snapshot(false);
        let before_tiles = self.capture_all_layer_tiles_compressed(idx);

        if self.layers.remove(idx).is_none() {
            return false;
        }
        let active_idx = self.layers.active_index();
        if let Err(err) = self.ensure_layer_resident(active_idx) {
            self.record_gpu_error(err.to_string());
        }
        self.sync_active_layer_controls();
        self.rebuild_caches_and_recomposite();
        self.enforce_inactive_layer_vram_budget();

        let after_meta = self.capture_structural_snapshot(false);
        self.undo_history.push(UndoDelta {
            label: "Eliminar capa".to_string(),
            before_tiles,
            after_tiles: BTreeMap::new(),
            before_meta: Some(before_meta),
            after_meta: Some(after_meta),
        });
        self.refresh_telemetry(self.target_sim_hz());
        true
    }

    pub fn select_layer(&mut self, idx: usize) -> bool {
        if idx >= self.layers.len() {
            return false;
        }
        if idx == self.layers.active_index() {
            return true;
        }
        self.flush_pending_dabs_on_active();
        self.finalize_active_stroke_undo();
        if let Err(err) = self.ensure_layer_resident(idx) {
            self.record_gpu_error(err.to_string());
            return false;
        }
        self.layers.select(idx);
        self.touch_layer(idx);
        self.sync_active_layer_controls();
        self.rebuild_caches_and_recomposite();
        self.enforce_inactive_layer_vram_budget();
        self.refresh_telemetry(self.target_sim_hz());
        true
    }

    pub fn move_layer(&mut self, from: usize, to: usize) -> bool {
        if from >= self.layers.len() || to >= self.layers.len() || from == to {
            return false;
        }
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();
        let before_meta = self.capture_structural_snapshot(false);

        if !self.layers.move_item(from, to) {
            return false;
        }
        self.sync_active_layer_controls();
        self.rebuild_caches_and_recomposite();
        self.enforce_inactive_layer_vram_budget();

        let after_meta = self.capture_structural_snapshot(false);
        self.undo_history.push(UndoDelta {
            label: "Reordenar capa".to_string(),
            before_tiles: BTreeMap::new(),
            after_tiles: BTreeMap::new(),
            before_meta: Some(before_meta),
            after_meta: Some(after_meta),
        });
        self.refresh_telemetry(self.target_sim_hz());
        true
    }

    pub fn set_layer_visibility(&mut self, idx: usize, visible: bool) {
        let Some(layer) = self.layers.get_mut(idx) else {
            return;
        };
        if layer.visible == visible {
            return;
        }
        layer.visible = visible;
        if idx == self.layers.active_index() {
            self.active_layer_mut().medium.mark_all_tiles_dirty();
            self.composite_active_dirty_now();
        } else {
            self.rebuild_caches_and_recomposite();
        }
    }

    pub fn set_layer_opacity(&mut self, idx: usize, opacity: f32) {
        let op = if opacity.is_finite() {
            opacity.clamp(0.0, 1.0)
        } else {
            1.0
        };
        let Some(layer) = self.layers.get_mut(idx) else {
            return;
        };
        if (layer.opacity - op).abs() < 1e-4 {
            return;
        }
        layer.opacity = op;
        if idx == self.layers.active_index() {
            self.active_layer_mut().medium.mark_all_tiles_dirty();
            self.composite_active_dirty_now();
        } else {
            self.rebuild_caches_and_recomposite();
        }
    }

    pub fn set_layer_locked(&mut self, idx: usize, locked: bool) {
        if let Some(layer) = self.layers.get_mut(idx) {
            layer.locked = locked;
        }
    }

    pub fn set_layer_blend_mode(&mut self, idx: usize, blend_mode: LayerBlendMode) -> bool {
        let Some(layer) = self.layers.get_mut(idx) else {
            return false;
        };
        if layer.blend_mode == blend_mode {
            return true;
        }
        layer.blend_mode = blend_mode;
        if idx == self.layers.active_index() {
            self.active_layer_mut().medium.mark_all_tiles_dirty();
            self.composite_active_dirty_now();
        } else {
            self.rebuild_caches_and_recomposite();
        }
        true
    }

    pub fn rename_layer(&mut self, idx: usize, name: &str) {
        if let Some(layer) = self.layers.get_mut(idx) {
            let trimmed = name.trim();
            if !trimmed.is_empty() {
                layer.name = trimmed.to_string();
            }
        }
    }

    pub fn merge_layer_down(&mut self, idx: usize) -> bool {
        if idx == 0 || idx >= self.layers.len() {
            return false;
        }
        if self.layers[idx].locked || self.layers[idx - 1].locked {
            return false;
        }
        self.flush_pending_dabs_on_active();
        self.finalize_active_stroke_undo();

        let before_meta = self.capture_structural_snapshot(false);
        let mut before_tiles = self.capture_all_layer_tiles_compressed(idx - 1);
        before_tiles.extend(self.capture_all_layer_tiles_compressed(idx));

        // Transparently page both layers back into VRAM before GPU Kubelka merge.
        if let Err(err) = self.ensure_layer_resident(idx) {
            self.record_gpu_error(err.to_string());
            return false;
        }
        if let Err(err) = self.ensure_layer_resident(idx - 1) {
            self.record_gpu_error(err.to_string());
            return false;
        }

        // ADR-0003: Run dry_instantly + full settled->dry_RT consolidation on BOTH layers before merging!
        self.layers[idx]
            .medium
            .consolidate_settled_into_dry_rt(&self.device, &self.queue);
        self.layers[idx].custom_slots_dirty_mask = 0;
        self.layers[idx - 1]
            .medium
            .consolidate_settled_into_dry_rt(&self.device, &self.queue);
        self.layers[idx - 1].custom_slots_dirty_mask = 0;

        let top_opacity = if self.layers[idx].visible {
            self.layers[idx].opacity
        } else {
            0.0
        };
        let top_blend_mode = self.layers[idx].blend_mode;
        if top_opacity > 0.001 {
            if let Some((bottom_layer, top_layer)) = self.layers.split_adjacent_pair_mut(idx) {
                self.compositor.merge_layer_down_gpu(
                    &self.device,
                    &self.queue,
                    &mut bottom_layer.medium,
                    &top_layer.medium,
                    top_opacity,
                    top_blend_mode,
                );
            }
        }

        self.layers.remove(idx);
        self.layers.select(idx - 1);
        self.touch_layer(idx - 1);
        self.sync_active_layer_controls();
        self.rebuild_caches_and_recomposite();
        self.enforce_inactive_layer_vram_budget();

        let after_tiles = self.capture_all_layer_tiles_compressed(self.layers.active_index());
        let after_meta = self.capture_structural_snapshot(false);
        self.undo_history.push(UndoDelta {
            label: "Fusionar hacia abajo".to_string(),
            before_tiles,
            after_tiles,
            before_meta: Some(before_meta),
            after_meta: Some(after_meta),
        });
        self.refresh_telemetry(self.target_sim_hz());
        true
    }

    pub fn stroke_mixing_tray(
        &mut self,
        x: f32,
        y: f32,
        prev_x: f32,
        prev_y: f32,
        pressure: f32,
        is_start: bool,
    ) {
        self.stroke_mixing_tray_with_mode(
            x,
            y,
            prev_x,
            prev_y,
            pressure,
            is_start,
            MixingTrayToolMode::MixBrush,
        );
    }

    #[allow(clippy::too_many_arguments)]
    pub fn stroke_mixing_tray_with_mode(
        &mut self,
        x: f32,
        y: f32,
        prev_x: f32,
        prev_y: f32,
        pressure: f32,
        is_start: bool,
        mode: MixingTrayToolMode,
    ) {
        if is_start && mode != MixingTrayToolMode::SampleOnly {
            self.flush_pending_async_undo_blocking();
            if self.pending_tray_undo.is_some() {
                self.commit_mixing_tray_stroke();
            }
            self.pending_tray_undo = Some(self.capture_structural_snapshot(true));
        }
        let picked = self.mixing_tray.stroke_with_mode(
            &self.device,
            &self.queue,
            x,
            y,
            prev_x,
            prev_y,
            pressure,
            is_start,
            mode,
            &self.brush.recipe,
        );
        if mode != MixingTrayToolMode::SampleOnly {
            self.tray_render_dirty = true;
            self.tray_snapshot_dirty = true;
        }
        if matches!(
            mode,
            MixingTrayToolMode::MixBrush | MixingTrayToolMode::SampleOnly
        ) {
            self.set_pigment_recipe(picked);
        }
    }

    /// Commit any pending interactive mixing-tray stroke snapshot into the document Undo history.
    pub fn commit_mixing_tray_stroke(&mut self) {
        if let Some(before_meta) = self.pending_tray_undo.take() {
            self.flush_pending_async_undo_blocking();
            let after_meta = self.capture_structural_snapshot(true);
            self.undo_history.push(UndoDelta {
                label: "Mezcla en porcelana".to_string(),
                before_tiles: BTreeMap::new(),
                after_tiles: BTreeMap::new(),
                before_meta: Some(before_meta),
                after_meta: Some(after_meta),
            });
            self.refresh_telemetry(self.target_sim_hz());
        }
    }

    /// Render a real-media GPU stroke preview strip (`width * height * 4` Display P3 RGBA8 bytes)
    /// for any of the 18 studio instruments on the active cotton paper support without mutating document state.
    /// - Watercolor & Gouache instruments tint naturally with `self.brush.recipe` when pigmented,
    ///   falling back to curated studio defaults when clean/unpigmented.
    /// - Retina requests (`width > 256`) render natively at `448x96` internally for zero upscaling softness!
    pub fn render_brush_preview_rgba8(
        &self,
        tool: ToolKind,
        width: u32,
        height: u32,
    ) -> Result<Vec<u8>, EngineError> {
        let out_w = width.clamp(64, 512);
        let out_h = height.clamp(24, 256);

        let (preview_w, preview_h) = if out_w > 256 {
            (448u32, out_h.clamp(96, 128))
        } else if out_h > 64 {
            (256u32, out_h.clamp(64, 128))
        } else {
            (256u32, 64u32)
        };
        let sx = preview_w as f32 / 256.0;
        let sy = preview_h as f32 / 64.0;
        let size_scale = sy;

        let support_ptr = Arc::as_ptr(&self.support_gpu) as usize;
        let mut scratch = self.preview_scratch.borrow_mut().take();
        let needs_new = scratch
            .as_ref()
            .is_none_or(|s| s.width != preview_w || s.height != preview_h);
        let mut enc = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("brush_preview_fused"),
            });
        let mut medium = if needs_new {
            let sim_params = WatercolorSimParams {
                drying_rate: 1.0,
                gravity: [0.0, 0.0],
                paper_px_per_mm: self.support_gpu.descriptor().px_per_mm,
                paper_seed: self.config.paper_seed as u32,
                ..WatercolorSimParams::default()
            };
            WatercolorMedium::new_shared(
                &self.device,
                &self.queue,
                preview_w,
                preview_h,
                Arc::clone(&self.support_gpu),
                Arc::clone(&self.pigment_uniform_buffer),
                Arc::clone(&self.pipelines),
                sim_params,
            )
        } else {
            let mut s = scratch.take().unwrap();
            s.medium.clear_preserving_pools(&mut enc, &self.queue);
            if s.support_ptr != support_ptr {
                s.medium.set_support_gpu(Arc::clone(&self.support_gpu));
            }
            s.medium
        };

        let mut stroke_pipe = StrokePipeline::new(StrokePipelineConfig {
            stabilization: StabilizationMode::DirectOneEuro,
            pressure_preset: PressureCurvePreset::Balanced,
            dab_spacing_ratio: 0.16,
        });

        let encode_stroke_and_sim =
            |med: &mut WatercolorMedium,
             pipe: &mut StrokePipeline,
             brush: &BrushConfig,
             samples: &[StrokeSample],
             sim_steps: u32,
             encoder: &mut wgpu::CommandEncoder| {
                pipe.reset();
                let mut dabs = Vec::with_capacity(samples.len() * 3);
                pipe.process_samples(samples, brush, &mut dabs);
                med.set_active_recipe(Some(brush.recipe));
                med.set_active_dynamics(brush.dynamics);
                if !dabs.is_empty() {
                    med.apply_dabs(&self.device, &self.queue, encoder, &dabs);
                }
                if sim_steps > 0 {
                    med.step_simulation_batch(
                        &self.device,
                        &self.queue,
                        encoder,
                        sim_steps,
                        1.0 / 60.0,
                    );
                }
            };

        #[allow(clippy::too_many_arguments)]
        let build_s_curve = |x0: f32,
                             x1: f32,
                             y_mid: f32,
                             amp: f32,
                             steps: usize,
                             p_start: f32,
                             p_peak: f32,
                             p_end: f32,
                             alt_start: f32,
                             alt_end: f32,
                             az_override: Option<f32>,
                             dt_start: f64,
                             dt_end: f64,
                             t_cursor: &mut f64|
         -> Vec<StrokeSample> {
            let x0s = x0 * sx;
            let x1s = x1 * sx;
            let y_mids = y_mid * sy;
            let amps = amp * sy;
            let mut samples = Vec::with_capacity(steps + 1);
            let n = steps.max(2) as f32;
            for i in 0..=steps {
                let u = i as f32 / n;
                let x = x0s + (x1s - x0s) * u;
                let y = y_mids - amps * (u * core::f32::consts::TAU).sin();
                let dx = x1s - x0s;
                let dy = -amps * core::f32::consts::TAU * (u * core::f32::consts::TAU).cos();
                let azimuth = az_override.unwrap_or_else(|| dy.atan2(dx));
                let bell = (u * core::f32::consts::PI).sin().max(0.0).powf(0.85);
                let edge_p = p_start + (p_end - p_start) * u;
                let pressure = (edge_p + (p_peak - edge_p) * bell).clamp(0.10, 1.0);
                let altitude = alt_start + (alt_end - alt_start) * u;
                let dt = dt_start + (dt_end - dt_start) * (u as f64) * (u as f64);
                *t_cursor += dt;
                let phase = if i == 0 {
                    StrokePhase::Down
                } else if i == steps {
                    StrokePhase::Up
                } else {
                    StrokePhase::Move
                };
                samples.push(StrokeSample {
                    x,
                    y,
                    pressure,
                    altitude,
                    azimuth,
                    barrel_rotation: 0.0,
                    time_sec: *t_cursor,
                    phase,
                    pointer_kind: engine_stroke::PointerKind::Pen,
                    buttons_mask: 1,
                });
            }
            samples
        };

        let build_band = |x0: f32,
                          x1: f32,
                          y0: f32,
                          y1: f32,
                          steps: usize,
                          pressure: f32,
                          altitude: f32,
                          az_override: Option<f32>,
                          t_cursor: &mut f64|
         -> Vec<StrokeSample> {
            let x0s = x0 * sx;
            let x1s = x1 * sx;
            let y0s = y0 * sy;
            let y1s = y1 * sy;
            let mut samples = Vec::with_capacity(steps + 1);
            let n = steps.max(2) as f32;
            let az = az_override.unwrap_or_else(|| (y1s - y0s).atan2(x1s - x0s));
            for i in 0..=steps {
                let u = i as f32 / n;
                *t_cursor += 0.012;
                let phase = if i == 0 {
                    StrokePhase::Down
                } else if i == steps {
                    StrokePhase::Up
                } else {
                    StrokePhase::Move
                };
                samples.push(StrokeSample {
                    x: x0s + (x1s - x0s) * u,
                    y: y0s + (y1s - y0s) * u,
                    pressure,
                    altitude,
                    azimuth: az,
                    barrel_rotation: 0.0,
                    time_sec: *t_cursor,
                    phase,
                    pointer_kind: engine_stroke::PointerKind::Pen,
                    buttons_mask: 1,
                });
            }
            samples
        };

        let has_active_pigment =
            self.brush.recipe.total_weight() > 0.05 && self.brush.recipe.load > 0.05;
        let make_brush = |tk: ToolKind,
                          default_pigment: PigmentId,
                          size_px: f32,
                          water: f32,
                          load: f32,
                          use_active_tint: bool|
         -> BrushConfig {
            let (pigment, recipe) = if use_active_tint && has_active_pigment {
                let mut r = self.brush.recipe;
                r.water = water;
                r.load = load;
                (self.brush.pigment, r)
            } else {
                (
                    default_pigment,
                    PigmentRecipe::single(default_pigment, water, load),
                )
            };
            BrushConfig {
                tool: tk,
                pigment,
                size_px: size_px * size_scale,
                water,
                load,
                recipe,
                dynamics: BrushDynamics::default(),
            }
        };

        let mut t = 0.0f64;
        match tool {
            ToolKind::WatercolorRound => {
                let b = make_brush(tool, PigmentId::UltramarineBlue, 22.0, 0.74, 0.82, true);
                let s = build_s_curve(
                    24.0, 232.0, 32.0, 13.0, 36, 0.22, 0.95, 0.18, 1.32, 1.15, None, 0.012, 0.012,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 10, &mut enc);
            }
            ToolKind::WatercolorMop => {
                let b = make_brush(tool, PigmentId::CobaltBlue, 36.0, 0.86, 0.70, true);
                let s = build_s_curve(
                    24.0, 232.0, 32.0, 10.0, 34, 0.30, 0.94, 0.24, 1.28, 1.18, None, 0.014, 0.014,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 12, &mut enc);
            }
            ToolKind::WatercolorFlat => {
                let b = make_brush(tool, PigmentId::ViridianGreen, 28.0, 0.62, 0.86, true);
                let s = build_s_curve(
                    24.0,
                    232.0,
                    32.0,
                    12.5,
                    36,
                    0.42,
                    0.94,
                    0.32,
                    0.75,
                    0.75,
                    Some(0.68),
                    0.012,
                    0.012,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 8, &mut enc);
            }
            ToolKind::WatercolorLiner => {
                let b = make_brush(tool, PigmentId::BurntSienna, 12.0, 0.56, 0.92, true);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 15.0, 44, 0.18, 0.95, 0.14, 1.44, 1.38, None, 0.010, 0.010,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 8, &mut enc);
            }
            ToolKind::WatercolorFilbert => {
                let b = make_brush(tool, PigmentId::AlizarinCrimson, 28.0, 0.70, 0.82, true);
                let s = build_s_curve(
                    24.0, 232.0, 32.0, 12.5, 36, 0.26, 0.95, 0.20, 1.24, 1.05, None, 0.012, 0.012,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 10, &mut enc);
            }
            ToolKind::WatercolorFan => {
                let b = make_brush(tool, PigmentId::ViridianGreen, 44.0, 0.44, 0.88, true);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 10.5, 38, 0.46, 0.96, 0.42, 1.30, 1.25, None, 0.012, 0.012,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 6, &mut enc);
            }
            ToolKind::WatercolorDryBristle => {
                let b = make_brush(tool, PigmentId::BurntUmber, 34.0, 0.12, 0.92, true);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 10.5, 38, 0.42, 0.92, 0.34, 0.92, 0.78, None, 0.010, 0.010,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 4, &mut enc);
            }
            ToolKind::WatercolorSplatter => {
                let b = make_brush(tool, PigmentId::PyrrolRed, 42.0, 0.84, 0.88, true);
                let s = build_s_curve(
                    34.0, 222.0, 32.0, 9.0, 24, 0.42, 0.95, 0.38, 1.35, 1.25, None, 0.014, 0.014,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 10, &mut enc);
            }
            ToolKind::WaterBrush => {
                // Iconic contrast setup: semi-wet Ultramarine wash -> luminous WaterBrush bloom!
                let wash_b = make_brush(
                    ToolKind::WatercolorMop,
                    PigmentId::UltramarineBlue,
                    38.0,
                    0.70,
                    0.88,
                    false,
                );
                let wash_s = build_band(20.0, 236.0, 32.0, 32.0, 26, 0.88, 1.30, None, &mut t);
                encode_stroke_and_sim(
                    &mut medium,
                    &mut stroke_pipe,
                    &wash_b,
                    &wash_s,
                    28,
                    &mut enc,
                );
                self.queue.submit(Some(enc.finish()));
                enc = self
                    .device
                    .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                        label: Some("brush_preview_waterbrush_pass2"),
                    });

                let wb = make_brush(
                    ToolKind::WaterBrush,
                    PigmentId::UltramarineBlue,
                    30.0,
                    1.0,
                    0.0,
                    false,
                );
                let ws = build_s_curve(
                    54.0, 202.0, 32.0, 7.0, 32, 0.85, 1.0, 0.78, 1.28, 1.20, None, 0.012, 0.012,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &wb, &ws, 24, &mut enc);
            }
            ToolKind::AbsorbentSponge => {
                // Iconic contrast setup: rich Ultramarine wash -> porous sea-sponge lift!
                let wash_b = make_brush(
                    ToolKind::WatercolorMop,
                    PigmentId::UltramarineBlue,
                    40.0,
                    0.76,
                    0.86,
                    false,
                );
                let wash_s = build_band(20.0, 236.0, 32.0, 32.0, 28, 0.88, 1.30, None, &mut t);
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &wash_b, &wash_s, 8, &mut enc);
                self.queue.submit(Some(enc.finish()));
                enc = self
                    .device
                    .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                        label: Some("brush_preview_sponge_pass2"),
                    });

                let sb = make_brush(
                    ToolKind::AbsorbentSponge,
                    PigmentId::UltramarineBlue,
                    34.0,
                    0.0,
                    0.0,
                    false,
                );
                let ss = build_s_curve(
                    52.0, 204.0, 32.0, 8.0, 22, 0.68, 0.94, 0.62, 1.25, 1.25, None, 0.016, 0.016,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &sb, &ss, 4, &mut enc);
            }
            ToolKind::GouacheOpaque => {
                // Pick contrasting dried underwash so active-tinted gouache always reads clearly!
                let dom = self.brush.recipe.dominant_slot();
                let under_pigment = if has_active_pigment && matches!(dom, 0 | 7 | 8 | 11 | 12) {
                    PigmentId::YellowOchre
                } else {
                    PigmentId::UltramarineBlue
                };
                let under_b = make_brush(
                    ToolKind::WatercolorMop,
                    under_pigment,
                    38.0,
                    0.72,
                    0.88,
                    false,
                );
                let under_s = build_band(22.0, 142.0, 32.0, 32.0, 20, 0.88, 1.30, None, &mut t);
                encode_stroke_and_sim(
                    &mut medium,
                    &mut stroke_pipe,
                    &under_b,
                    &under_s,
                    8,
                    &mut enc,
                );
                self.queue.submit(Some(enc.finish()));
                medium.dry_instantly(&self.device, &self.queue);
                enc = self
                    .device
                    .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                        label: Some("brush_preview_gouache_pass2"),
                    });

                let gb = make_brush(
                    ToolKind::GouacheOpaque,
                    PigmentId::YellowOchre,
                    24.0,
                    0.30,
                    0.96,
                    true,
                );
                let gs = build_s_curve(
                    24.0, 232.0, 32.0, 11.0, 38, 0.48, 0.96, 0.40, 1.25, 1.15, None, 0.012, 0.012,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &gb, &gs, 6, &mut enc);
            }
            ToolKind::SumiCalligraphy => {
                // Expressive Eastern ink: plush dark slow start -> fast flying-white ("feibai") split across right half!
                let b = make_brush(tool, PigmentId::PaynesGrey, 28.0, 0.58, 0.98, false);
                let s = build_s_curve(
                    24.0, 234.0, 32.0, 13.0, 34, 0.28, 0.98, 0.48, 1.36, 1.02, None, 0.036, 0.0018,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 6, &mut enc);
            }
            ToolKind::DipPenInk => {
                let b = make_brush(tool, PigmentId::PaynesGrey, 7.5, 0.34, 0.98, false);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 15.0, 48, 0.24, 0.92, 0.20, 1.46, 1.42, None, 0.010, 0.010,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 4, &mut enc);
            }
            ToolKind::Graphite2H => {
                let b = make_brush(tool, PigmentId::PaynesGrey, 9.0, 0.0, 0.52, false);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 14.0, 44, 0.28, 0.88, 0.22, 1.42, 1.32, None, 0.010, 0.010,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 0, &mut enc);
            }
            ToolKind::Graphite2B => {
                let b = make_brush(tool, PigmentId::PaynesGrey, 14.0, 0.0, 0.74, false);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 13.5, 42, 0.26, 0.92, 0.22, 1.32, 0.72, None, 0.010, 0.010,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 0, &mut enc);
            }
            ToolKind::Graphite6B => {
                let b = make_brush(tool, PigmentId::PaynesGrey, 22.0, 0.0, 0.92, false);
                let s1 = build_s_curve(
                    22.0, 234.0, 32.0, 12.0, 42, 0.30, 0.98, 0.24, 1.18, 0.38, None, 0.010, 0.010,
                    &mut t,
                );
                // Second burnished core pass for authentic satin 6B lead sheen
                let s2 = build_s_curve(
                    44.0, 198.0, 32.0, 10.5, 30, 0.50, 0.98, 0.40, 1.15, 0.55, None, 0.010, 0.010,
                    &mut t,
                );
                let mut dabs = Vec::with_capacity((s1.len() + s2.len()) * 3);
                stroke_pipe.reset();
                stroke_pipe.process_samples(&s1, &b, &mut dabs);
                stroke_pipe.reset();
                stroke_pipe.process_samples(&s2, &b, &mut dabs);
                medium.set_active_recipe(Some(b.recipe));
                medium.set_active_dynamics(b.dynamics);
                if !dabs.is_empty() {
                    medium.apply_dabs(&self.device, &self.queue, &mut enc, &dabs);
                }
            }
            ToolKind::WillowCharcoal => {
                let b = make_brush(tool, PigmentId::PaynesGrey, 26.0, 0.0, 0.98, false);
                let s = build_s_curve(
                    22.0, 234.0, 32.0, 11.5, 42, 0.36, 0.96, 0.28, 0.68, 0.44, None, 0.010, 0.010,
                    &mut t,
                );
                encode_stroke_and_sim(&mut medium, &mut stroke_pipe, &b, &s, 0, &mut enc);
            }
            ToolKind::KneadedEraser => {
                // Broad tilted 6B graphite shading band -> tactile kneaded eraser lifts soft cotton diagonal!
                let g6 = make_brush(
                    ToolKind::Graphite6B,
                    PigmentId::PaynesGrey,
                    36.0,
                    0.0,
                    0.92,
                    false,
                );
                let eb = make_brush(
                    ToolKind::KneadedEraser,
                    PigmentId::PaynesGrey,
                    28.0,
                    0.0,
                    0.0,
                    false,
                );
                let mut dabs = Vec::with_capacity(400);
                for pass_y in [24.0f32, 32.0, 40.0] {
                    let gs = build_band(
                        22.0,
                        234.0,
                        pass_y,
                        pass_y,
                        28,
                        0.82,
                        0.32,
                        Some(0.28),
                        &mut t,
                    );
                    stroke_pipe.reset();
                    stroke_pipe.process_samples(&gs, &g6, &mut dabs);
                }
                for _ in 0..2 {
                    let es = build_band(54.0, 202.0, 46.0, 18.0, 24, 0.78, 1.30, None, &mut t);
                    stroke_pipe.reset();
                    stroke_pipe.process_samples(&es, &eb, &mut dabs);
                }
                medium.set_active_recipe(Some(eb.recipe));
                medium.set_active_dynamics(eb.dynamics);
                if !dabs.is_empty() {
                    medium.apply_dabs(&self.device, &self.queue, &mut enc, &dabs);
                }
            }
        }

        self.compositor.encode_standalone_medium_composite_and_copy(
            &self.device,
            &self.queue,
            &mut enc,
            &mut medium,
            RenderMode::StudioPaper,
        );
        self.queue.submit(Some(enc.finish()));
        *self.preview_scratch.borrow_mut() = Some(BrushPreviewScratch {
            width: preview_w,
            height: preview_h,
            support_ptr,
            medium,
        });
        self.compositor
            .finish_standalone_preview_rgba8(&self.device, out_w, out_h)
    }

    pub fn sample_mixing_tray(&mut self, x: f32, y: f32) -> PigmentRecipe {
        let sampled = self
            .mixing_tray
            .sample(&self.device, &self.queue, x, y, &self.brush.recipe);
        self.set_pigment_recipe(sampled);
        sampled
    }

    pub fn clear_mixing_tray(&mut self) {
        self.flush_pending_async_undo_blocking();
        if self.pending_tray_undo.is_some() {
            self.commit_mixing_tray_stroke();
        }
        let before_meta = self.capture_structural_snapshot(true);
        self.mixing_tray.clear(&self.device, &self.queue);
        self.tray_render_dirty = true;
        self.tray_snapshot_dirty = true;
        let after_meta = self.capture_structural_snapshot(true);
        self.undo_history.push(UndoDelta {
            label: "Limpiar bandeja de mezcla".to_string(),
            before_tiles: BTreeMap::new(),
            after_tiles: BTreeMap::new(),
            before_meta: Some(before_meta),
            after_meta: Some(after_meta),
        });
        self.refresh_telemetry(self.telemetry.sim_hz.max(30.0));
    }

    pub fn render_mixing_tray_rgba8(&mut self) -> Result<Vec<u8>, EngineError> {
        if !self.tray_render_dirty {
            if let Some(cached) = self.cached_tray_rgba8.as_ref() {
                return Ok(cached.clone());
            }
        }
        let rendered = self
            .mixing_tray
            .render_rgba8(&self.device, &self.queue)
            .map_err(EngineError::Readback)?;
        self.tray_render_readback_count = self.tray_render_readback_count.saturating_add(1);
        self.cached_tray_rgba8 = Some(rendered.clone());
        self.tray_render_dirty = false;
        Ok(rendered)
    }

    pub fn sample_canvas_physical(&mut self, x: f32, y: f32) -> SampledRecipeResult {
        self.flush_pending_dabs_on_active();
        let (cw, ch) = self.active_layer().medium.tiles().canvas_dims();
        let px = if x.is_finite() {
            (x.floor() as i32).clamp(0, cw.saturating_sub(1) as i32) as u32
        } else {
            cw / 2
        };
        let py = if y.is_finite() {
            (y.floor() as i32).clamp(0, ch.saturating_sub(1) as i32) as u32
        } else {
            ch / 2
        };

        let paper_refl = self.support_gpu.descriptor().paper_reflectance;
        let custom_slots = self.custom_gpu_slots();

        // 1. Check active layer first for exact wet or liftable settled pigment concentrations!
        let active_read = self.active_layer().medium.tiles().read_pixel_physical(
            &self.device,
            &self.queue,
            px,
            py,
        );
        let mut combined_conc = [0.0f32; MAX_PIGMENT_SLOTS];
        let mut conc_sum = 0.0f32;
        for i in 0..MAX_PIGMENT_SLOTS {
            let v = active_read.wet_conc[i] + active_read.settled_conc[i];
            combined_conc[i] = v;
            conc_sum += v;
        }
        // Only treat as exact wet sample if there is significant wet/settled pigment and no heavy dry layer obscuring it,
        // OR if active wet fluid is present!
        if conc_sum > 0.02 && (!active_read.has_dry_rt || active_read.free_water > 0.01) {
            let mut slots = [0.0f32; MAX_PIGMENT_SLOTS];
            for (dst, &v) in slots.iter_mut().zip(combined_conc.iter()) {
                *dst = v / conc_sum;
            }
            let recipe = PigmentRecipe {
                slots,
                water: (active_read.free_water * 0.85 + active_read.cap_water * 0.45)
                    .clamp(0.35, 0.95),
                load: (conc_sum / 1.1).clamp(0.25, 0.98),
            };
            let preview_p3 = recipe_preview_p3(&recipe, &self.catalog, &custom_slots, &paper_refl);
            self.set_pigment_recipe(recipe);
            return SampledRecipeResult {
                recipe,
                preview_p3,
                exact_wet_sample: true,
                used_custom_fallback: false,
                perceptual_delta: 0.0,
                fallback_ks: None,
            };
        }

        // 2. Otherwise compose 8-band dried reflectance across all visible layers and run CPU NNLS (< 0.2 ms)!
        let mut stack = SpectralPair::CLEAR;
        let mut any_paint = false;
        let mut paged_in_any = false;
        let (gw, _) = self.active_layer().medium.tiles().grid_dims();
        let sample_tile_idx = (py / engine_core::TILE_SIZE) * gw + (px / engine_core::TILE_SIZE);
        let gpu_table = self.catalog.to_gpu_slot_table_with_custom(&custom_slots);
        let layer_count = self.layers.len();
        for layer_idx in 0..layer_count {
            if !self.layers[layer_idx].visible || self.layers[layer_idx].opacity <= 0.001 {
                continue;
            }
            if let Some(paged) = self.layers[layer_idx].paged_out.as_ref() {
                // Skip blank tiles on paginated layers without paging them back into VRAM.
                if paged
                    .non_empty_tiles
                    .binary_search(&sample_tile_idx)
                    .is_err()
                {
                    continue;
                }
                if let Err(err) = self.ensure_layer_resident(layer_idx) {
                    self.record_gpu_error(err.to_string());
                    continue;
                }
                paged_in_any = true;
            }
            let layer = &self.layers[layer_idx];
            let r = layer
                .medium
                .tiles()
                .read_pixel_physical(&self.device, &self.queue, px, py);
            let mut layer_pair = SpectralPair::CLEAR;
            if r.has_dry_rt {
                layer_pair = SpectralPair {
                    r: Spectral8::new(r.dry_r),
                    t: Spectral8::new(r.dry_t),
                };
                any_paint = true;
            }
            let mut k_sum = [0.0f32; 8];
            let mut s_sum = [0.0f32; 8];
            let mut w_tot = 0.0f32;
            for i in 0..MAX_PIGMENT_SLOTS {
                let c = r.wet_conc[i] + r.settled_conc[i];
                if c > 1e-5 {
                    w_tot += c;
                    for b in 0..8 {
                        k_sum[b] += c * gpu_table[i].k[b];
                        s_sum[b] += c * gpu_table[i].s[b];
                    }
                }
            }
            if w_tot > 1e-4 {
                let ws_pair = engine_core::kubelka_munk_layer(
                    &Spectral8::new(k_sum),
                    &Spectral8::new(s_sum),
                    1.0,
                );
                layer_pair = kubelka_compose_layers(&layer_pair, &ws_pair);
                any_paint = true;
            }
            if layer.opacity < 0.999 {
                layer_pair = compositor::scale_spectral_pair_ks_cpu(&layer_pair, layer.opacity);
            }
            stack = match layer.blend_mode {
                LayerBlendMode::Normal => kubelka_compose_layers(&stack, &layer_pair),
                // Artistic blend mode (non-KM): deepened glaze multiplication.
                LayerBlendMode::MultiplyGlaze => {
                    let mut glaze = layer_pair;
                    for b in 0..8 {
                        glaze.r.bands[b] = (glaze.r.bands[b] * 0.12).clamp(0.0, 0.9999);
                        glaze.t.bands[b] = (glaze.t.bands[b] * glaze.t.bands[b]).clamp(0.0, 1.0);
                    }
                    kubelka_compose_layers(&stack, &glaze)
                }
                // Artistic blend mode (non-KM): luminous screen highlight lift.
                LayerBlendMode::ScreenLight => {
                    let top_cov = (0..8)
                        .map(|b| {
                            (1.0 - layer_pair.t.bands[b] + layer_pair.r.bands[b]).clamp(0.0, 1.0)
                        })
                        .fold(0.0f32, f32::max);
                    if top_cov < 1e-5 {
                        stack
                    } else {
                        let mut r_out = [0.0f32; 8];
                        let mut t_out = [0.0f32; 8];
                        for b in 0..8 {
                            let rb = stack.r.bands[b].clamp(0.0, 0.96);
                            let tb = stack.t.bands[b].clamp(0.0, 1.0);
                            let rt = layer_pair.r.bands[b].clamp(0.0, 0.96);
                            let tt = layer_pair.t.bands[b].clamp(0.0, 1.0);
                            let illum = (rt + tt * tt * 0.95).clamp(0.0, 1.0);
                            let src = rt.max(illum * top_cov).clamp(0.0, 0.96);
                            let ro = (1.0 - (1.0 - rb) * (1.0 - 0.85 * src)).clamp(0.0, 0.96);
                            r_out[b] = ro;
                            t_out[b] = tb.min(1.0 - ro).clamp(0.0, 1.0);
                        }
                        SpectralPair {
                            r: Spectral8::new(r_out),
                            t: Spectral8::new(t_out),
                        }
                    }
                }
            };
        }

        if !any_paint {
            if paged_in_any {
                self.enforce_inactive_layer_vram_budget();
            }
            // Bare paper sampled -> return current brush recipe unchanged without fallback noise.
            let preview_p3 = recipe_preview_p3(
                &self.brush.recipe,
                &self.catalog,
                &custom_slots,
                &paper_refl,
            );
            return SampledRecipeResult {
                recipe: self.brush.recipe,
                preview_p3,
                exact_wet_sample: false,
                used_custom_fallback: false,
                perceptual_delta: 0.0,
                fallback_ks: None,
            };
        }

        let k2_dry = saunderson_k2_for_water(0.0);
        let paper_internal = compositor::saunderson_inverse_spectral8(&paper_refl, 0.03, k2_dry);
        let over_paper = kubelka_compose_layers(&SpectralPair::opaque(paper_internal), &stack);
        let dry_refl = saunderson_apply(&over_paper.r, 0.03, k2_dry);
        let mut matched =
            nnls_match_pigments(&dry_refl, &paper_refl, self.catalog.all_pigments(), 2.0);

        if matched.used_custom_fallback {
            if let Some((fk, fs)) = matched.fallback_ks {
                self.flush_pending_async_undo_blocking();
                // Isolate existing strokes referencing slot 15 across ALL layers before redefining.
                self.bake_custom_pigment_slot_across_all_layers(15);
                let entry = CustomPigmentEntry {
                    slot: 15,
                    name: "Muestra".to_string(),
                    k: fk,
                    s: fs,
                    opacity: CustomOpacityLevel::Transparent,
                    preview_p3: matched.preview_p3,
                };
                self.custom_pigments[1] = Some(entry);
                self.custom_pigment_gen = self.custom_pigment_gen.wrapping_add(1);
                self.upload_pigment_table();
                self.compositor
                    .set_optical_state_generations(self.support_state_gen, self.custom_pigment_gen);
                self.tray_render_dirty = true;
                self.rebuild_caches_and_recomposite();
                matched.recipe =
                    PigmentRecipe::single_slot(15, matched.recipe.water, matched.recipe.load);
            }
        }
        if paged_in_any || matched.used_custom_fallback {
            self.enforce_inactive_layer_vram_budget();
        }
        self.set_pigment_recipe(matched.recipe);
        matched
    }

    fn apply_undo_state(
        &mut self,
        target_meta: Option<&StructuralStateSnapshot>,
        target_tiles: &BTreeMap<TileChannelKey, CompressedTilePayload>,
    ) -> Result<(), EngineError> {
        // Phase 1: Validate & decompress ALL tile deltas and structural metadata BEFORE mutating
        // any engine state so a corrupted undo/redo step aborts cleanly with zero partial corruption.
        let (gw, gh) = self.active_layer().medium.tiles().grid_dims();
        let total_tiles = gw.saturating_mul(gh);

        if let Some(meta) = target_meta {
            if meta.layers.is_empty() {
                return Err(EngineError::Io(
                    "corrupted undo/redo structural snapshot: empty layer stack".to_string(),
                ));
            }
        }

        let decoded_tray: Option<Option<Vec<u8>>> = match target_meta.and_then(|m| m.tray.as_ref())
        {
            Some(tray) => Some(
                CeramicMixingTray::decode_lz4_snapshot(&tray.tray_lz4).map_err(EngineError::Io)?,
            ),
            None => None,
        };

        let mut per_layer: BTreeMap<u64, Vec<engine_media::CapturedTileEntry>> = BTreeMap::new();
        if target_tiles.len() >= 16 {
            let work: Vec<(TileChannelKey, &CompressedTilePayload)> =
                target_tiles.iter().map(|(&k, v)| (k, v)).collect();
            let threads = std::thread::available_parallelism()
                .map(|n| n.get())
                .unwrap_or(4)
                .min(8)
                .min(work.len());
            let chunk_size = work.len().div_ceil(threads);
            let decoded_all: Vec<(TileChannelKey, Option<Vec<u8>>)> = std::thread::scope(
                |scope| -> Result<Vec<_>, EngineError> {
                    let handles: Vec<_> = work
                        .chunks(chunk_size)
                        .map(|chunk| {
                            scope.spawn(move || -> Result<Vec<_>, EngineError> {
                                let mut local = Vec::with_capacity(chunk.len());
                                for &(k, payload) in chunk {
                                    if k.tile_idx >= total_tiles {
                                        return Err(EngineError::Io(format!(
                                            "corrupted undo tile_idx {} out of bounds (max {total_tiles})",
                                            k.tile_idx
                                        )));
                                    }
                                    let decompressed =
                                        decompress_tile_delta_checked(k.channel, payload)?;
                                    local.push((k, decompressed));
                                }
                                Ok(local)
                            })
                        })
                        .collect();
                    let mut combined = Vec::with_capacity(work.len());
                    for h in handles {
                        let part = h.join().map_err(|_| {
                            EngineError::Io("undo tile decompression worker panicked".to_string())
                        })??;
                        combined.extend(part);
                    }
                    Ok(combined)
                },
            )?;
            for (key, decompressed) in decoded_all {
                per_layer.entry(key.layer_id).or_default().push((
                    (key.tile_idx, from_snapshot_channel(key.channel)),
                    decompressed,
                ));
            }
        } else {
            for (&key, payload) in target_tiles {
                if key.tile_idx >= total_tiles {
                    return Err(EngineError::Io(format!(
                        "corrupted undo tile_idx {} out of bounds (max {total_tiles})",
                        key.tile_idx
                    )));
                }
                let decompressed = decompress_tile_delta_checked(key.channel, payload)?;
                per_layer.entry(key.layer_id).or_default().push((
                    (key.tile_idx, from_snapshot_channel(key.channel)),
                    decompressed,
                ));
            }
        }

        // Phase 2: All tile deltas and metadata validated — apply atomically.
        self.pending_dabs.clear();
        self.stroke_pipeline.reset();
        self.active_stroke_undo = None;
        self.pending_tray_undo = None;
        self.sim_accumulator = 0.0;

        let mut rebuild_caches = false;
        if let Some(meta) = target_meta {
            if meta.support_kind != self.support_kind
                || (meta.support_warmth - self.support_warmth).abs() > 1e-4
            {
                self.apply_support_internal(meta.support_kind, meta.support_warmth);
            }
            if let (Some(tray), Some(tray_opt)) = (meta.tray.as_ref(), decoded_tray) {
                match tray_opt {
                    Some(raw) => {
                        if let Err(err) = self.mixing_tray.upload_raw_snapshot(&self.queue, &raw) {
                            log::error!("unexpected tray upload mismatch during undo/redo: {err}");
                        }
                    }
                    None => self.mixing_tray.clear(&self.device, &self.queue),
                }
                self.tray_render_dirty = true;
                self.tray_snapshot_dirty = true;
                self.cached_tray_rgba8 = None;
                self.cached_tray_lz4 = None;
                self.pigment_set = tray.pigment_set;
                self.set_pigment_recipe(tray.active_recipe);
            }

            // Reconstruct exact layer list order, metadata, and IDs while preserving GPU layers
            // and enforcing LayerStack's non-empty invariant!
            let (cw, ch) = self.config.canvas_preset.dimensions();
            let sim_params = self.current_sim_params();
            let recipe = self.brush.recipe;
            let dynamics = self.brush.dynamics;
            let drying_paused = self.drying_paused;
            let new_epoch = self.layer_lru_epoch.saturating_add(1);
            self.layer_lru_epoch = new_epoch;
            let device = &self.device;
            let queue = &self.queue;
            let support_gpu = &self.support_gpu;
            let pigment_uniform_buffer = &self.pigment_uniform_buffer;
            let pipelines = &self.pipelines;

            self.layers
                .reconcile_by_key(
                    &meta.layers,
                    meta.active_layer_index,
                    |l| l.id,
                    |info| info.id,
                    |layer, info| {
                        layer.name = info.name.clone();
                        layer.visible = info.visible;
                        layer.opacity = info.opacity;
                        layer.locked = info.locked;
                        layer.blend_mode = info.blend_mode;
                    },
                    |info| {
                        let mut medium = WatercolorMedium::new_shared(
                            device,
                            queue,
                            cw,
                            ch,
                            Arc::clone(support_gpu),
                            Arc::clone(pigment_uniform_buffer),
                            Arc::clone(pipelines),
                            sim_params,
                        );
                        medium.set_active_recipe(Some(recipe));
                        medium.set_active_dynamics(dynamics);
                        medium.set_drying_mode(if drying_paused {
                            DryingMode::Paused
                        } else {
                            DryingMode::Normal
                        });
                        LayerState {
                            id: info.id,
                            name: info.name.clone(),
                            visible: info.visible,
                            opacity: info.opacity,
                            locked: info.locked,
                            blend_mode: info.blend_mode,
                            medium,
                            last_used_epoch: new_epoch,
                            custom_slots_dirty_mask: 0,
                            paged_out: None,
                        }
                    },
                )
                .map_err(|e| EngineError::Io(format!("undo layer reconciliation failed: {e}")))?;
            rebuild_caches = true;
        }

        let active_idx = self.layers.active_index();
        self.ensure_layer_resident(active_idx)?;
        for (layer_id, entries) in per_layer {
            if let Some(idx) = self.layers.position(|l| l.id == layer_id) {
                self.ensure_layer_resident(idx)?;
                let restored_bank3 = entries.iter().any(|((_, ch), v)| {
                    v.is_some()
                        && matches!(
                            ch,
                            TileChannelKind::WetBank(3) | TileChannelKind::SettledBank(3)
                        )
                });
                let borrowed: Vec<engine_media::RestoreTileEntry<'_>> =
                    entries.iter().map(|(k, v)| (*k, v.as_deref())).collect();
                self.layers[idx].medium.tiles_mut().restore_tiles_bytes(
                    &self.device,
                    &self.queue,
                    &borrowed,
                );
                if restored_bank3 {
                    self.layers[idx].custom_slots_dirty_mask |= 0b11;
                }
                self.layers[idx].medium.refresh_wet_state();
                if idx != active_idx {
                    rebuild_caches = true;
                }
            }
        }

        self.sync_active_layer_controls();
        self.compositor.invalidate_bind_group();
        if rebuild_caches {
            self.rebuild_caches_and_recomposite();
        } else {
            self.composite_active_dirty_now();
        }
        self.enforce_inactive_layer_vram_budget();
        self.refresh_telemetry(self.target_sim_hz());
        Ok(())
    }

    pub fn undo(&mut self) -> bool {
        self.flush_pending_dabs_on_active();
        self.finalize_active_stroke_undo();
        self.commit_mixing_tray_stroke();
        let Some(delta) = self.undo_history.pop_undo() else {
            return false;
        };
        if let Err(err) = self.apply_undo_state(delta.before_meta.as_ref(), &delta.before_tiles) {
            log::error!(
                "undo step '{}' aborted due to corrupted delta: {err}",
                delta.label
            );
            self.undo_history.push_undo_without_clearing_redo(delta);
            self.refresh_telemetry(self.target_sim_hz());
            return false;
        }
        self.undo_history.push_redo(delta);
        self.refresh_telemetry(self.target_sim_hz());
        true
    }

    pub fn redo(&mut self) -> bool {
        self.flush_pending_dabs_on_active();
        self.finalize_active_stroke_undo();
        self.commit_mixing_tray_stroke();
        let Some(delta) = self.undo_history.pop_redo() else {
            return false;
        };
        if let Err(err) = self.apply_undo_state(delta.after_meta.as_ref(), &delta.after_tiles) {
            log::error!(
                "redo step '{}' aborted due to corrupted delta: {err}",
                delta.label
            );
            self.undo_history.push_redo(delta);
            self.refresh_telemetry(self.target_sim_hz());
            return false;
        }
        self.undo_history.push_undo_without_clearing_redo(delta);
        self.refresh_telemetry(self.target_sim_hz());
        true
    }

    pub fn can_undo(&self) -> bool {
        self.undo_history.can_undo() || !self.pending_async_undo.is_empty()
    }

    pub fn can_redo(&self) -> bool {
        self.undo_history.can_redo()
    }

    pub fn save_avpp(&mut self, path: &Path) -> Result<(), EngineError> {
        self.flush_pending_dabs_on_active();
        self.finalize_active_stroke_undo();
        self.commit_mixing_tray_stroke();
        self.composite_active_dirty_internal(true);

        let (cw, ch) = self.config.canvas_preset.dimensions();
        let max_dim = cw.max(ch).max(1) as f32;
        let preview_w = ((cw as f32 / max_dim) * 512.0).round().max(64.0) as u32;
        let preview_h = ((ch as f32 / max_dim) * 512.0).round().max(64.0) as u32;
        let preview_rgba8_p3 = self.render_to_rgba8_display_p3(preview_w, preview_h)?;

        let custom_pigments: Vec<CustomPigmentEntry> = self
            .custom_pigments
            .iter()
            .filter_map(Clone::clone)
            .collect();

        let manifest = DocumentManifest {
            schema_version: crate::document::AVPP_SCHEMA_VERSION,
            app_version: env!("CARGO_PKG_VERSION").to_string(),
            canvas_preset: self.config.canvas_preset,
            width: cw,
            height: ch,
            px_per_mm: self.config.canvas_preset.px_per_mm(),
            support_kind: self.support_kind,
            support_warmth: self.support_warmth,
            support_seed: self.config.paper_seed,
            pigment_set: self.pigment_set,
            custom_pigments,
            active_layer_index: self.layers.active_index(),
            layers: self.layers.iter().map(LayerState::info).collect(),
        };

        let tray_lz4 = self.capture_tray_lz4_cached();
        let mixing_tray = MixingTraySnapshot {
            width: MIXING_TRAY_SIZE,
            height: MIXING_TRAY_SIZE,
            pigment_set: self.pigment_set,
            active_recipe: self.brush.recipe,
            tray_lz4,
        };

        let mut layer_archives = Vec::with_capacity(self.layers.len());
        for layer in &self.layers {
            let mut tiles = BTreeMap::new();
            if let Some(paged) = layer.paged_out.as_ref() {
                // Paginated inactive layers already hold lossless LZ4 tiles in RAM — zero GPU page-in needed!
                for ((ti, ch), lz4_bytes) in &paged.tiles_lz4 {
                    tiles.insert((*ti, to_snapshot_channel(*ch)), lz4_bytes.clone());
                }
            } else {
                let lz4_tiles = layer
                    .medium
                    .tiles()
                    .capture_layer_tile_lz4(&self.device, &self.queue);
                for ((ti, ch), lz4_bytes) in lz4_tiles {
                    tiles.insert((ti, to_snapshot_channel(ch)), lz4_bytes);
                }
            }
            layer_archives.push(LayerTileArchive {
                info: layer.info(),
                tiles,
            });
        }

        let archive = AvppArchiveData {
            manifest,
            preview_width: preview_w,
            preview_height: preview_h,
            preview_rgba8_p3,
            mixing_tray,
            layer_archives,
        };
        crate::document::save_avpp_atomic(path, &archive)
    }

    /// Transactionally load an `.avpp` document from `path`.
    ///
    /// Decodes and validates the entire archive, custom pigments, mixing tray LZ4 buffer, and all
    /// sparse layer tile pools into local temporaries FIRST, and ONLY swaps into `self` once every
    /// fallible step succeeds. On any error, the previously open document, layers, tray, and undo
    /// history remain completely intact and renderable.
    pub fn load_avpp(&mut self, path: &Path) -> Result<(), EngineError> {
        let archive = crate::document::load_avpp_for_engine(path)?;
        let m = &archive.manifest;

        // 1. Strictly validate custom `+` pigments (slots 14..=15) without mutating `self`.
        let mut new_custom_pigments: [Option<CustomPigmentEntry>; 2] = [None, None];
        for cp in &m.custom_pigments {
            let idx = match cp.slot {
                crate::document::CUSTOM_PIGMENT_SLOT_MIN => 0usize,
                crate::document::CUSTOM_PIGMENT_SLOT_MAX => 1usize,
                other => {
                    return Err(EngineError::Io(format!(
                        "invalid custom pigment slot {other} in .avpp manifest (expected 14 or 15)"
                    )));
                }
            };
            if new_custom_pigments[idx].is_some() {
                return Err(EngineError::Io(format!(
                    "duplicate custom pigment slot {} in .avpp manifest",
                    cp.slot
                )));
            }
            new_custom_pigments[idx] = Some(cp.clone());
        }

        // 2. Decode & validate ceramic mixing tray LZ4 purely on CPU without touching GPU tray buffers.
        let decoded_tray = CeramicMixingTray::decode_lz4_snapshot(&archive.mixing_tray.tray_lz4)
            .map_err(EngineError::Io)?;

        // 3. Prepare local support GPU resources without mutating cached GPU uniforms yet.
        let (cw, ch) = m.canvas_preset.dimensions();
        let support_warmth = if m.support_warmth.is_finite() {
            m.support_warmth.clamp(0.0, 1.0)
        } else {
            m.support_kind.default_warmth()
        };
        let support_desc = SupportDescriptor::for_kind(
            m.support_kind,
            m.canvas_preset.px_per_mm(),
            support_warmth,
            m.support_seed,
        );
        let support_key = (m.support_kind, m.support_seed);
        let (new_support_gpu, support_was_cached) = if let Some(cached) =
            self.support_cache.get(&support_key)
        {
            (Arc::clone(cached), true)
        } else {
            let support_map =
                ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, support_desc.clone());
            let uploaded = Arc::new(SupportGpuResources::upload(
                &self.device,
                &self.queue,
                &support_map,
            ));
            (uploaded, false)
        };

        // 4. Build all restored layers and decompress/upload their LZ4 tiles into fresh local GPU pools.
        let load_sim_params = WatercolorSimParams {
            drying_rate: self.drying_speed,
            gravity: [self.gravity.x, self.gravity.y],
            paper_px_per_mm: m.canvas_preset.px_per_mm(),
            paper_seed: m.support_seed as u32,
            ..WatercolorSimParams::default()
        };
        let mut restored_layers = Vec::with_capacity(archive.layer_archives.len());
        let mut max_id = 0u64;
        for la in &archive.layer_archives {
            max_id = max_id.max(la.info.id);
            let mut layer = self.create_layer_with_params(
                la.info.id,
                la.info.name.clone(),
                (cw, ch),
                Arc::clone(&new_support_gpu),
                load_sim_params,
                archive.mixing_tray.active_recipe,
            );
            layer.visible = la.info.visible;
            layer.opacity = if la.info.opacity.is_finite() {
                la.info.opacity.clamp(0.0, 1.0)
            } else {
                1.0
            };
            layer.locked = la.info.locked;
            layer.blend_mode = la.info.blend_mode;

            let has_bank3_tiles = la.tiles.keys().any(|&(_, ch)| {
                matches!(
                    ch,
                    SnapshotChannel::WetBank(3) | SnapshotChannel::SettledBank(3)
                )
            });
            let work: Vec<((u32, TileChannelKind), &[u8])> = la
                .tiles
                .iter()
                .map(|(&(ti, ch), v)| ((ti, from_snapshot_channel(ch)), v.as_slice()))
                .collect();
            layer
                .medium
                .tiles_mut()
                .restore_layer_tile_lz4(&self.device, &self.queue, &work)
                .map_err(EngineError::Io)?;
            if has_bank3_tiles {
                layer.custom_slots_dirty_mask = 0b11;
            }
            layer.medium.refresh_wet_state();
            restored_layers.push(layer);
        }

        let new_layer_stack = LayerStack::try_from_vec(restored_layers, m.active_layer_index)
            .map_err(|e| EngineError::Io(format!("invalid restored layer stack: {e}")))?;

        // 5. Infallible transactional commit — every fallible operation has already succeeded!
        self.flush_pending_async_undo_blocking();
        self.config.canvas_preset = m.canvas_preset;
        self.config.paper_seed = m.support_seed;
        self.support_kind = m.support_kind;
        self.support_warmth = support_warmth;
        self.support_state_gen = self.support_state_gen.wrapping_add(1);
        if support_was_cached {
            new_support_gpu.write_descriptor_uniform(&self.queue, &support_desc);
        } else {
            if self.support_cache.len() >= 8 {
                self.support_cache.clear();
            }
            self.support_cache
                .insert(support_key, Arc::clone(&new_support_gpu));
        }
        self.support_gpu = new_support_gpu;

        self.pending_dabs.clear();
        self.stroke_pipeline.reset();
        self.active_stroke_undo = None;
        self.pending_tray_undo = None;
        self.undo_history.clear();
        self.sim_accumulator = 0.0;

        self.compositor.resize_canvas(&self.device, cw, ch);
        self.compositor
            .ensure_paper_macro_noise_seed(&self.queue, m.support_seed as u32);
        self.viewport_renderer
            .bind_composite(&self.device, self.compositor.composite_view());

        self.pigment_set = m.pigment_set;
        self.custom_pigments = new_custom_pigments;
        self.custom_pigment_gen = self.custom_pigment_gen.wrapping_add(1);
        self.upload_pigment_table();
        self.compositor
            .set_optical_state_generations(self.support_state_gen, self.custom_pigment_gen);

        match decoded_tray {
            Some(raw) => {
                if let Err(err) = self.mixing_tray.upload_raw_snapshot(&self.queue, &raw) {
                    log::error!("unexpected tray upload mismatch after decode: {err}");
                    self.mixing_tray.clear(&self.device, &self.queue);
                }
            }
            None => self.mixing_tray.clear(&self.device, &self.queue),
        }
        self.tray_render_dirty = true;
        self.tray_snapshot_dirty = true;
        self.cached_tray_rgba8 = None;
        self.cached_tray_lz4 = None;

        self.layers.replace(new_layer_stack);
        self.next_layer_id = max_id.saturating_add(1);
        let active_idx = self.layers.active_index();
        self.touch_layer(active_idx);
        self.sync_active_layer_controls();
        self.set_pigment_recipe(archive.mixing_tray.active_recipe);
        self.rebuild_caches_and_recomposite();
        self.enforce_inactive_layer_vram_budget();
        self.refresh_telemetry(self.target_sim_hz());
        Ok(())
    }

    pub fn export_image(&mut self, path: &Path, format: ExportFormat) -> Result<(), EngineError> {
        self.flush_pending_dabs_on_active();
        self.flush_pending_async_undo_blocking();
        self.composite_active_dirty_internal(true);
        self.compositor.with_composite_f16_mapped(
            &self.device,
            &self.queue,
            |cw, ch, padded_bpr, bytes| {
                crate::document::export_rgba16f_p3_image(path, cw, ch, bytes, padded_bpr, format)
            },
        )
    }

    pub fn new_document(&mut self, preset: CanvasSizePreset, support: SupportKind, warmth: f32) {
        self.flush_pending_async_undo_blocking();
        self.mixing_tray.clear(&self.device, &self.queue);
        self.tray_render_dirty = true;
        self.tray_snapshot_dirty = true;
        self.cached_tray_rgba8 = None;
        self.cached_tray_lz4 = None;
        self.custom_pigments = [None, None];
        self.custom_pigment_gen = self.custom_pigment_gen.wrapping_add(1);
        self.upload_pigment_table();
        self.reset_document_internal(preset, support, warmth, self.config.paper_seed);
    }

    /// Expose active-layer active bank count for verification/diagnostics.
    pub fn active_layer_wet_banks_mask(&self) -> u8 {
        self.active_layer().medium.tiles().active_wet_banks_mask()
    }

    /// Expose active-layer graphite tile count for verification/diagnostics.
    pub fn active_layer_graphite_tiles(&self) -> u32 {
        self.active_layer().medium.tile_stats().graphite_tiles
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn viewport_transform_roundtrip_alignment() {
        let view = Vec2::new(1440.0, 900.0);
        let canvas = Vec2::new(2048.0, 2048.0);
        let vt = ViewportTransform::default();
        let center = vt.screen_to_canvas(view * 0.5, view, canvas);
        assert!((center.x - 1024.0).abs() < 1e-3);
        assert!((center.y - 1024.0).abs() < 1e-3);

        let vt_flip = ViewportTransform {
            pan_x: 100.0,
            pan_y: -50.0,
            zoom: 2.0,
            rotation_rad: core::f32::consts::FRAC_PI_2,
            flip_x: true,
            safe_insets: ViewportSafeInsets::default(),
        };
        let c2 = vt_flip.screen_to_canvas(view * 0.5, view, canvas);
        assert!((c2.x - (1024.0 - 100.0)).abs() < 1e-3);
        assert!((c2.y - (1024.0 + 50.0)).abs() < 1e-3);
    }

    #[test]
    fn headless_studio_viewport_renders_both_themes_and_paper() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");

        // Default LightStone theme: warm stone desk (~185..230 sRGB), lighter cotton paper in center (>220).
        let light_rgba = engine
            .render_offscreen_rgba8(320, 200, false)
            .expect("light viewport render");
        let light_corner = &light_rgba[0..4];
        assert!(
            light_corner[0] > 180 && light_corner[0] < 235,
            "LightStone corner desk={light_corner:?}"
        );
        let center_idx = (100 * 320 + 160) * 4;
        let center = &light_rgba[center_idx..center_idx + 4];
        assert!(
            center[0] > 215 && center[1] > 215 && center[2] > 205,
            "center paper={center:?}"
        );

        // DarkNeutral theme: calm dark desk (~35..105 sRGB).
        engine.set_studio_theme(StudioTheme::DarkNeutral);
        let dark_rgba = engine
            .render_offscreen_rgba8(320, 200, false)
            .expect("dark viewport render");
        let dark_corner = &dark_rgba[0..4];
        assert!(
            dark_corner[0] > 35 && dark_corner[0] < 105,
            "DarkNeutral corner desk={dark_corner:?}"
        );
    }

    #[test]
    fn preset_switch_2k_4k_and_clear_work_cleanly() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
        assert_eq!(engine.telemetry().canvas_width, 2048);
        assert_eq!(engine.telemetry().total_tiles, 1024);

        engine.set_canvas_preset(CanvasSizePreset::Canvas4K);
        assert_eq!(engine.telemetry().canvas_width, 4096);
        assert_eq!(engine.telemetry().total_tiles, 4096);
        assert!(engine.telemetry().vram_bytes > 100 * 1024 * 1024);

        engine.wet_entire_support(0.6);
        assert_eq!(engine.telemetry().wet_state, LayerWetState::WetActive);
        assert_eq!(engine.telemetry().active_tiles, 4096);
        assert!((engine.telemetry().sim_hz - 30.0).abs() < 0.1);

        engine.clear_canvas();
        assert_eq!(engine.telemetry().active_tiles, 0);
        assert_eq!(engine.telemetry().wet_state, LayerWetState::Dry);
    }

    #[test]
    fn drying_pause_and_sponge_lifting_work_physically() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");

        engine.set_tool(ToolKind::WatercolorRound);
        engine.set_pigment(PigmentId::UltramarineBlue);
        engine.set_brush_size(120.0);
        engine.set_brush_water(0.80);
        engine.set_brush_load(0.85);
        engine.set_drying_paused(true);

        let mut samples = Vec::new();
        for i in 0..=12 {
            let t = i as f32 / 12.0;
            samples.push(StrokeSample {
                x: 800.0 + 400.0 * t,
                y: 1024.0,
                pressure: 0.85,
                altitude: 1.2,
                azimuth: 0.0,
                barrel_rotation: 0.0,
                time_sec: i as f64 * 0.01,
                phase: if i == 0 {
                    StrokePhase::Down
                } else if i == 12 {
                    StrokePhase::Up
                } else {
                    StrokePhase::Move
                },
                pointer_kind: engine_stroke::PointerKind::Pen,
                buttons_mask: 1,
            });
        }
        engine.push_stroke_samples(&samples);
        engine.step_simulation_headless(40, 1.0 / 60.0);
        assert_eq!(engine.telemetry().wet_state, LayerWetState::WetPaused);
        assert!(engine.telemetry().active_tiles > 0);

        let before = engine
            .render_to_rgba8_display_p3(512, 512)
            .expect("before sponge");
        let idx = (256 * 512 + 256) * 4;
        let luma_before = 0.229 * before[idx] as f32
            + 0.6917 * before[idx + 1] as f32
            + 0.0793 * before[idx + 2] as f32;

        engine.set_tool(ToolKind::AbsorbentSponge);
        engine.set_brush_size(110.0);
        let mut sponge = Vec::new();
        for i in 0..=10 {
            let t = i as f32 / 10.0;
            sponge.push(StrokeSample {
                x: 980.0 + 90.0 * t,
                y: 1024.0,
                pressure: 0.90,
                altitude: 1.2,
                azimuth: 0.0,
                barrel_rotation: 0.0,
                time_sec: 1.0 + i as f64 * 0.01,
                phase: if i == 0 {
                    StrokePhase::Down
                } else if i == 10 {
                    StrokePhase::Up
                } else {
                    StrokePhase::Move
                },
                pointer_kind: engine_stroke::PointerKind::Eraser,
                buttons_mask: 1,
            });
        }
        engine.push_stroke_samples(&sponge);
        engine.step_simulation_headless(8, 1.0 / 60.0);

        let after = engine
            .render_to_rgba8_display_p3(512, 512)
            .expect("after sponge");
        let luma_after = 0.229 * after[idx] as f32
            + 0.6917 * after[idx + 1] as f32
            + 0.0793 * after[idx + 2] as f32;
        assert!(
            luma_after > luma_before + 15.0,
            "sponge should visibly lift low-staining Ultramarine (before={luma_before:.1}, after={luma_after:.1})"
        );

        engine.set_drying_paused(false);
        assert_eq!(engine.telemetry().wet_state, LayerWetState::WetActive);
        engine.dry_instantly();
        assert_eq!(engine.telemetry().wet_state, LayerWetState::Dry);
        assert_eq!(engine.telemetry().active_tiles, 0);
    }

    fn helper_stroke_line(
        engine: &mut WatercolorEngine,
        p0: [f32; 2],
        p1: [f32; 2],
        steps: usize,
        pressure: f32,
        altitude: f32,
        t: &mut f64,
    ) {
        let mut samples = Vec::with_capacity(steps + 1);
        let dx = p1[0] - p0[0];
        let dy = p1[1] - p0[1];
        let az = dy.atan2(dx);
        for i in 0..=steps {
            let u = i as f32 / steps.max(1) as f32;
            *t += 0.01;
            let phase = if i == 0 {
                StrokePhase::Down
            } else if i == steps {
                StrokePhase::Up
            } else {
                StrokePhase::Move
            };
            samples.push(StrokeSample {
                x: p0[0] + dx * u,
                y: p0[1] + dy * u,
                pressure,
                altitude,
                azimuth: az,
                barrel_rotation: 0.0,
                time_sec: *t,
                phase,
                pointer_kind: engine_stroke::PointerKind::Pen,
                buttons_mask: 1,
            });
        }
        engine.push_stroke_samples(&samples);
    }

    fn helper_mean_luma_rect(
        rgba: &[u8],
        w: u32,
        h: u32,
        x0: u32,
        y0: u32,
        x1: u32,
        y1: u32,
    ) -> f32 {
        let xa = x0.min(w - 1);
        let ya = y0.min(h - 1);
        let xb = x1.min(w - 1);
        let yb = y1.min(h - 1);
        let mut sum = 0.0f64;
        let mut count = 0usize;
        for y in ya..=yb {
            for x in xa..=xb {
                let idx = ((y * w + x) * 4) as usize;
                sum += 0.2290 * rgba[idx] as f64
                    + 0.6917 * rgba[idx + 1] as f64
                    + 0.0793 * rgba[idx + 2] as f64;
                count += 1;
            }
        }
        (sum / count.max(1) as f64) as f32
    }

    fn sum_layer_wet_and_settled_mass(engine: &WatercolorEngine, layer_idx: usize) -> (f64, f64) {
        let captured = engine.layers[layer_idx]
            .medium
            .tiles()
            .capture_layer_tile_bytes(&engine.device, &engine.queue);
        let mut wet_mass = 0.0f64;
        let mut settled_mass = 0.0f64;
        for ((_, ch), raw) in captured {
            let is_wet = matches!(ch, TileChannelKind::WetBank(_));
            let is_settled = matches!(ch, TileChannelKind::SettledBank(_));
            if !is_wet && !is_settled {
                continue;
            }
            let halves: &[u16] = bytemuck::cast_slice(&raw);
            let mut sum = 0.0f64;
            for &bits in halves {
                let v = f16::from_bits(bits).to_f32();
                if v.is_finite() && v > 0.0 {
                    sum += v as f64;
                }
            }
            if is_wet {
                wet_mass += sum;
            } else {
                settled_mass += sum;
            }
        }
        (wet_mass, settled_mass)
    }

    #[test]
    fn mixing_tray_divider_drop_snaps_into_nearest_well_with_positive_gpu_concentration() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");

        let divider_coords = [
            (132.0f32, 128.0f32),
            (256.0, 128.0),
            (380.0, 128.0),
            (256.0, 250.0),
        ];

        for (i, &(x, y)) in divider_coords.iter().enumerate() {
            engine.clear_mixing_tray();
            let ([sx, sy], well_id) = snap_logical_point_into_nearest_well(x, y);
            engine.deposit_pigment_on_mixing_tray(PigmentId::PyrrolRed as u32, x, y, 0.76, 0.90);
            let conc_snapped = engine.mixing_tray.sample_total_concentration_at(
                &engine.device,
                &engine.queue,
                sx,
                sy,
            );
            let conc_divider = engine.mixing_tray.sample_total_concentration_at(
                &engine.device,
                &engine.queue,
                x,
                y,
            );
            assert!(
                conc_snapped > 0.05,
                "case {i}: divider drop ({x}, {y}) -> snapped ({sx:.1}, {sy:.1}) well {well_id} must deposit pigment conc > 0.05, got {conc_snapped:.4}"
            );
            assert!(
                conc_divider < 1e-4,
                "case {i}: raised porcelain divider crest at ({x}, {y}) must stay spotless (conc={conc_divider:.4})"
            );
        }
    }

    #[test]
    fn water_brush_strictly_conserves_total_pigment_mass_when_rewetting_settled_only_tile() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
        let mut t = 0.0f64;

        // Paint both a Bank 0 pigment (UltramarineBlue, slot 0) and a Bank 1 pigment (PhthaloBlue, slot 4)
        // in the center tile region, then dry_instantly() so ONLY settled_slots remain (wet_conc_slots == UNALLOCATED).
        engine.set_tool(ToolKind::WatercolorRound);
        engine.set_brush_size(140.0);
        engine.set_brush_water(0.76);
        engine.set_brush_load(0.88);
        engine.set_pigment(PigmentId::UltramarineBlue);
        helper_stroke_line(
            &mut engine,
            [920.0, 1024.0],
            [1128.0, 1024.0],
            16,
            0.88,
            1.25,
            &mut t,
        );
        engine.set_pigment(PigmentId::PhthaloBlue);
        helper_stroke_line(
            &mut engine,
            [1024.0, 920.0],
            [1024.0, 1128.0],
            16,
            0.88,
            1.25,
            &mut t,
        );
        engine.step_simulation_headless(12, 1.0 / 60.0);
        engine.dry_instantly();

        assert_eq!(engine.telemetry().active_tiles, 0);
        let (wet_before, settled_before) = sum_layer_wet_and_settled_mass(&engine, 0);
        assert!(
            wet_before < 1e-3,
            "dried tile must have zero wet mass before rewetting, got {wet_before}"
        );
        assert!(
            settled_before > 50.0,
            "dried tile must retain substantial liftable settled pigment mass, got {settled_before}"
        );

        // Apply WaterBrush directly onto the dried/settled-only pigment patch!
        engine.set_tool(ToolKind::WaterBrush);
        engine.set_brush_size(150.0);
        engine.set_brush_water(0.95);
        helper_stroke_line(
            &mut engine,
            [960.0, 1024.0],
            [1088.0, 1024.0],
            14,
            0.90,
            1.28,
            &mut t,
        );

        let (wet_after_dab, settled_after_dab) = sum_layer_wet_and_settled_mass(&engine, 0);
        let mass_after_dab = wet_after_dab + settled_after_dab;
        let rel_err_dab = (mass_after_dab - settled_before).abs() / settled_before;
        assert!(
            wet_after_dab > 10.0 && settled_after_dab < settled_before - 10.0,
            "WaterBrush must visibly resuspend settled pigment into wet_conc (wet={wet_after_dab:.2}, settled={settled_after_dab:.2} vs before={settled_before:.2})"
        );
        assert!(
            rel_err_dab < 0.005,
            "WaterBrush must strictly conserve total pigment mass (before={settled_before:.3}, after={mass_after_dab:.3}, rel_err={rel_err_dab:.5})"
        );

        // Advance simulation 15 steps: conservative face-flux transport + rewetting must still conserve total mass!
        engine.step_simulation_headless(15, 1.0 / 60.0);
        let (wet_after_sim, settled_after_sim) = sum_layer_wet_and_settled_mass(&engine, 0);
        let mass_after_sim = wet_after_sim + settled_after_sim;
        let rel_err_sim = (mass_after_sim - settled_before).abs() / settled_before;
        assert!(
            rel_err_sim < 0.01,
            "post-WaterBrush transport must preserve total pigment mass (before={settled_before:.3}, after_sim={mass_after_sim:.3}, rel_err={rel_err_sim:.5})"
        );
    }

    #[test]
    fn mixing_tray_deposit_and_stroke_undo_redo_restore_clean_porcelain() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");

        let clean_rgba = engine
            .render_mixing_tray_rgba8()
            .expect("render clean porcelain tray");
        let [cx, cy] = MIXING_TRAY_WELL_CENTERS[0];

        // 1. Deposit a pigment dollop -> pushes an undo delta automatically.
        engine.deposit_pigment_on_mixing_tray(PigmentId::PyrrolRed as u32, cx, cy, 0.78, 0.90);
        assert!(engine.can_undo());
        assert_eq!(engine.telemetry().undo_steps, 1);
        let conc_after_deposit =
            engine
                .mixing_tray
                .sample_total_concentration_at(&engine.device, &engine.queue, cx, cy);
        assert!(
            conc_after_deposit > 0.15,
            "expected positive pigment concentration after deposit, got {conc_after_deposit}"
        );
        let after_deposit_rgba = engine
            .render_mixing_tray_rgba8()
            .expect("render post-deposit tray");
        assert_ne!(after_deposit_rgba, clean_rgba);

        // 2. Interactive stroke + commit_mixing_tray_stroke -> pushes second undo delta.
        let [tx, ty] = MIXING_TRAY_WELL_CENTERS[4];
        engine.set_pigment(PigmentId::UltramarineBlue);
        engine.stroke_mixing_tray_with_mode(
            tx - 30.0,
            ty,
            tx - 30.0,
            ty,
            0.85,
            true,
            MixingTrayToolMode::MixBrush,
        );
        engine.stroke_mixing_tray_with_mode(
            tx + 30.0,
            ty,
            tx - 30.0,
            ty,
            0.85,
            false,
            MixingTrayToolMode::MixBrush,
        );
        engine.commit_mixing_tray_stroke();
        assert_eq!(engine.telemetry().undo_steps, 2);
        let after_stroke_rgba = engine
            .render_mixing_tray_rgba8()
            .expect("render post-stroke tray");
        assert_ne!(after_stroke_rgba, after_deposit_rgba);

        // 3. Undo stroke -> exact post-deposit state.
        assert!(engine.undo());
        let after_undo1_rgba = engine
            .render_mixing_tray_rgba8()
            .expect("render after first undo");
        assert_eq!(
            after_undo1_rgba, after_deposit_rgba,
            "first undo must restore exact pre-stroke dollop state"
        );

        // 4. Undo dollop -> pristine clean white porcelain!
        assert!(engine.undo());
        let after_undo2_rgba = engine
            .render_mixing_tray_rgba8()
            .expect("render after second undo");
        assert_eq!(
            after_undo2_rgba, clean_rgba,
            "second undo must restore pristine clean white porcelain"
        );
        let conc_clean =
            engine
                .mixing_tray
                .sample_total_concentration_at(&engine.device, &engine.queue, cx, cy);
        assert!(
            conc_clean < 1e-4,
            "undone porcelain must have 0 concentration"
        );

        // 5. Redo both steps -> exact restoration!
        assert!(engine.redo());
        assert_eq!(
            engine.render_mixing_tray_rgba8().unwrap(),
            after_deposit_rgba
        );
        assert!(engine.redo());
        assert_eq!(
            engine.render_mixing_tray_rgba8().unwrap(),
            after_stroke_rgba
        );
    }

    #[test]
    fn clean_wipe_reaches_porcelain_inner_wall_without_ghost_ring_or_cross_well_bleed() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");

        // Paint Ultramarine Blue right up to Well 0's right inner wall (wall is at u=0.245 -> x=125.44).
        engine.set_pigment(PigmentId::UltramarineBlue);
        engine.set_brush_water(0.78);
        engine.set_brush_load(0.90);
        for i in 0..=8 {
            let y = 96.0 + i as f32 * 8.0;
            engine.stroke_mixing_tray_with_mode(
                114.0,
                y,
                114.0,
                if i == 0 { y } else { y - 8.0 },
                0.90,
                i == 0,
                MixingTrayToolMode::MixBrush,
            );
        }
        engine.commit_mixing_tray_stroke();

        // Paint Pyrrol Red in neighboring Well 1 across the porcelain divider (Well 1 starts at x=138.24).
        engine.deposit_pigment_on_mixing_tray(
            PigmentId::PyrrolRed as u32,
            168.0,
            128.0,
            0.78,
            0.90,
        );

        let before_rim_conc = engine.mixing_tray.sample_total_concentration_at(
            &engine.device,
            &engine.queue,
            118.0,
            128.0,
        );
        assert!(
            before_rim_conc > 0.10,
            "Well 0 near-wall rim must start pigmented before CleanWipe, got {before_rim_conc}"
        );

        // Sweep CleanWipe with cursor sitting right on the curved inner wall (`x = 123.5` => `u = 0.2412`,
        // `well_sdf = -0.0038`, which is in `(-0.006, 0.0]`!).
        for pass in 0..2 {
            for i in 0..=10 {
                let y = 88.0 + i as f32 * 8.0;
                let x = if pass == 0 { 123.5 } else { 116.0 };
                engine.stroke_mixing_tray_with_mode(
                    x,
                    y,
                    x,
                    if i == 0 { y } else { y - 8.0 },
                    0.95,
                    i == 0,
                    MixingTrayToolMode::CleanWipe,
                );
            }
            engine.commit_mixing_tray_stroke();
        }

        let after_rim_conc = engine.mixing_tray.sample_total_concentration_at(
            &engine.device,
            &engine.queue,
            118.0,
            128.0,
        );
        let after_wall_conc = engine.mixing_tray.sample_total_concentration_at(
            &engine.device,
            &engine.queue,
            121.0,
            128.0,
        );
        let neighbor_well1_conc = engine.mixing_tray.sample_total_concentration_at(
            &engine.device,
            &engine.queue,
            168.0,
            128.0,
        );
        assert!(
            after_rim_conc < 0.005 && after_wall_conc < 0.005,
            "CleanWipe must wipe cleanly up to Well 0 inner wall with zero ghost ring (rim={after_rim_conc:.4}, wall={after_wall_conc:.4})"
        );
        assert!(
            neighbor_well1_conc > 0.15,
            "CleanWipe on Well 0 inner wall must NEVER bleed across divider into Well 1 (conc={neighbor_well1_conc:.4})"
        );
    }

    #[test]
    fn viewport_studio_north_light_stays_screen_fixed_under_rotation_and_flip() {
        let mut engine = WatercolorEngine::new_headless(EngineConfig {
            canvas_preset: CanvasSizePreset::Canvas2K,
            surface_width: 640,
            surface_height: 480,
            scale_factor: 1.0,
            paper_seed: 0x51A7_E90D,
        })
        .expect("headless GPU init");
        engine.set_studio_theme(StudioTheme::DarkNeutral);

        // At 640x480 with zoom=0.72, fit_scale = 0.90 * 480 / 2048 = 0.2109375,
        // eff_scale = 0.151875 -> 2048x2048 square sheet spans ~311x311 px centered at (320, 240):
        // sheet edges sit at x = 164..476 and y = 84..396 regardless of 90° rotation or flip_x!
        let cases = [
            ("identity", 0.0f32, false),
            ("rot_90", core::f32::consts::FRAC_PI_2, false),
            ("flip_x", 0.0f32, true),
            ("rot_90_flip_x", core::f32::consts::FRAC_PI_2, true),
        ];

        for (label, rot, flip_x) in cases {
            engine.set_viewport(ViewportTransform {
                pan_x: 0.0,
                pan_y: 0.0,
                zoom: 0.72,
                rotation_rad: rot,
                flip_x,
                safe_insets: ViewportSafeInsets::default(),
            });
            let rgba = engine
                .render_viewport_rgba8_display_p3(640, 480)
                .expect("render viewport");

            // Sample desk strips ~12px outside each of the 4 screen edges of the centered square sheet:
            let left_desk = helper_mean_luma_rect(&rgba, 640, 480, 146, 180, 156, 300);
            let right_desk = helper_mean_luma_rect(&rgba, 640, 480, 484, 180, 494, 300);
            let top_desk = helper_mean_luma_rect(&rgba, 640, 480, 260, 64, 380, 74);
            let bottom_desk = helper_mean_luma_rect(&rgba, 640, 480, 260, 404, 380, 414);

            assert!(
                right_desk < left_desk - 4.0,
                "[{label}] drop shadow must fall to screen RIGHT (right={right_desk:.2} < left={left_desk:.2})"
            );
            assert!(
                bottom_desk < top_desk - 8.0,
                "[{label}] drop shadow must fall to screen BOTTOM (bottom={bottom_desk:.2} < top={top_desk:.2})"
            );
        }
    }

    #[test]
    fn lazy_mipmaps_skip_zoomed_in_strokes_and_regenerate_on_minify_or_stroke_end() {
        let mut engine = WatercolorEngine::new_headless(EngineConfig {
            canvas_preset: CanvasSizePreset::Canvas2K,
            surface_width: 1440,
            surface_height: 900,
            scale_factor: 1.0,
            paper_seed: 0x51A7_E90D,
        })
        .expect("headless GPU init");

        // Zoom in so eff_scale >= 0.88 (fit_scale = 0.9*900/2048 = 0.3955 -> zoom 3.0 => eff_scale = 1.19).
        engine.set_viewport(ViewportTransform {
            zoom: 3.0,
            ..ViewportTransform::default()
        });
        assert!(engine.current_effective_scale() >= 0.88);
        let regen_start = engine.compositor.mipmap_regen_count();

        // Mid-stroke Down + Move while zoomed in: composite updates mip 0, defers mip chain!
        engine.set_tool(ToolKind::WatercolorRound);
        engine.set_pigment(PigmentId::UltramarineBlue);
        engine.push_stroke_samples(&[
            StrokeSample {
                x: 900.0,
                y: 1024.0,
                pressure: 0.8,
                altitude: 1.2,
                azimuth: 0.0,
                barrel_rotation: 0.0,
                time_sec: 0.01,
                phase: StrokePhase::Down,
                pointer_kind: engine_stroke::PointerKind::Pen,
                buttons_mask: 1,
            },
            StrokeSample {
                x: 960.0,
                y: 1024.0,
                pressure: 0.8,
                altitude: 1.2,
                azimuth: 0.0,
                barrel_rotation: 0.0,
                time_sec: 0.02,
                phase: StrokePhase::Move,
                pointer_kind: engine_stroke::PointerKind::Pen,
                buttons_mask: 1,
            },
        ]);
        for _ in 0..3 {
            engine.tick_and_render(1.0 / 60.0).expect("zoomed-in tick");
        }
        assert!(
            engine.compositor.mipmaps_dirty(),
            "zoomed-in painting must defer mipmap regeneration (mipmaps_dirty == true)"
        );
        assert_eq!(
            engine.compositor.mipmap_regen_count(),
            regen_start,
            "zoomed-in painting must perform ZERO mipmap regeneration dispatches"
        );

        // Zoom out so eff_scale < 0.88 -> next tick immediately regenerates stale mip chain!
        engine.set_viewport(ViewportTransform {
            zoom: 0.8,
            ..ViewportTransform::default()
        });
        assert!(engine.current_effective_scale() < 0.88);
        engine.tick_and_render(1.0 / 60.0).expect("zoomed-out tick");
        assert!(
            !engine.compositor.mipmaps_dirty(),
            "zoomed-out presentation must regenerate mipmaps cleanly"
        );
        assert_eq!(engine.compositor.mipmap_regen_count(), regen_start + 1);

        // Zoom back in, push another Move (marks dirty, skips regen), then finish stroke with Up -> regenerates!
        engine.set_viewport(ViewportTransform {
            zoom: 3.0,
            ..ViewportTransform::default()
        });
        engine.push_stroke_samples(&[StrokeSample {
            x: 1020.0,
            y: 1024.0,
            pressure: 0.8,
            altitude: 1.2,
            azimuth: 0.0,
            barrel_rotation: 0.0,
            time_sec: 0.03,
            phase: StrokePhase::Move,
            pointer_kind: engine_stroke::PointerKind::Pen,
            buttons_mask: 1,
        }]);
        engine
            .tick_and_render(1.0 / 60.0)
            .expect("zoomed-in move tick");
        assert!(engine.compositor.mipmaps_dirty());
        assert_eq!(engine.compositor.mipmap_regen_count(), regen_start + 1);

        engine.push_stroke_samples(&[StrokeSample {
            x: 1050.0,
            y: 1024.0,
            pressure: 0.8,
            altitude: 1.2,
            azimuth: 0.0,
            barrel_rotation: 0.0,
            time_sec: 0.04,
            phase: StrokePhase::Up,
            pointer_kind: engine_stroke::PointerKind::Pen,
            buttons_mask: 0,
        }]);
        assert!(
            !engine.compositor.mipmaps_dirty(),
            "stroke end (StrokePhase::Up) must refresh deferred mipmaps cleanly"
        );
        assert_eq!(engine.compositor.mipmap_regen_count(), regen_start + 2);
    }

    #[test]
    fn kneaded_eraser_soft_lift_vs_high_pressure_pinch_lift() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
        let mut t = 0.0f64;

        // Lay down two identical dense WillowCharcoal patches at x=640 and x=1408 (y=1024).
        engine.set_tool(ToolKind::WillowCharcoal);
        engine.set_brush_size(140.0);
        for _ in 0..3 {
            helper_stroke_line(
                &mut engine,
                [560.0, 1024.0],
                [720.0, 1024.0],
                18,
                0.90,
                0.70,
                &mut t,
            );
            helper_stroke_line(
                &mut engine,
                [1328.0, 1024.0],
                [1488.0, 1024.0],
                18,
                0.90,
                0.70,
                &mut t,
            );
        }

        let d_left_before = engine.layers[0]
            .medium
            .tiles()
            .read_pixel_physical(&engine.device, &engine.queue, 640, 1024)
            .graphite_density;
        let d_right_before = engine.layers[0]
            .medium
            .tiles()
            .read_pixel_physical(&engine.device, &engine.queue, 1408, 1024)
            .graphite_density;
        assert!(
            d_left_before > 1.2 && d_right_before > 1.2,
            "initial charcoal patches must be dense (left={d_left_before:.2}, right={d_right_before:.2})"
        );

        // Single stationary tap with KneadedEraser: soft lift at p=0.50 on left vs pinch lift at p=0.96 on right.
        engine.set_tool(ToolKind::KneadedEraser);
        engine.set_brush_size(140.0);
        for (x, p) in [(640.0f32, 0.50f32), (1408.0f32, 0.96f32)] {
            t += 0.10;
            engine.push_stroke_samples(&[
                StrokeSample {
                    x,
                    y: 1024.0,
                    pressure: p,
                    altitude: 1.30,
                    azimuth: 0.0,
                    barrel_rotation: 0.0,
                    time_sec: t,
                    phase: StrokePhase::Down,
                    pointer_kind: engine_stroke::PointerKind::Pen,
                    buttons_mask: 1,
                },
                StrokeSample {
                    x,
                    y: 1024.0,
                    pressure: p,
                    altitude: 1.30,
                    azimuth: 0.0,
                    barrel_rotation: 0.0,
                    time_sec: t + 0.016,
                    phase: StrokePhase::Up,
                    pointer_kind: engine_stroke::PointerKind::Pen,
                    buttons_mask: 0,
                },
            ]);
        }

        let d_left_after = engine.layers[0]
            .medium
            .tiles()
            .read_pixel_physical(&engine.device, &engine.queue, 640, 1024)
            .graphite_density;
        let d_right_after = engine.layers[0]
            .medium
            .tiles()
            .read_pixel_physical(&engine.device, &engine.queue, 1408, 1024)
            .graphite_density;

        let soft_removed_frac = (d_left_before - d_left_after) / d_left_before;
        let pinch_removed_frac = (d_right_before - d_right_after) / d_right_before;

        assert!(
            (0.10..=0.35).contains(&soft_removed_frac),
            "normal-pressure p=0.50 tap must perform gentle ~18-26% soft lift, removed={:.1}% (before={d_left_before:.2} -> after={d_left_after:.2})",
            soft_removed_frac * 100.0
        );
        assert!(
            pinch_removed_frac >= 0.78,
            "high-pressure p=0.96 pinch lift must carve crisp specular highlight (>=78% lift), removed={:.1}% (before={d_right_before:.2} -> after={d_right_after:.2})",
            pinch_removed_frac * 100.0
        );

        let rgba = engine
            .render_to_rgba8_display_p3(512, 512)
            .expect("render kneaded eraser comparison");
        let soft_luma = helper_mean_luma_rect(&rgba, 512, 512, 156, 252, 164, 260);
        let pinch_luma = helper_mean_luma_rect(&rgba, 512, 512, 348, 252, 356, 260);
        assert!(
            pinch_luma > soft_luma + 40.0,
            "high-pressure pinch highlight ({pinch_luma:.1}) must be dramatically brighter than soft lift ({soft_luma:.1})"
        );
    }

    #[test]
    fn layer_blend_modes_normal_multiply_glaze_screen_light_and_merge_down() {
        let setup_two_layer_engine = || -> WatercolorEngine {
            let mut engine =
                WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
            let mut t = 0.0f64;

            // Layer 0: rich dried Ultramarine Blue base across center.
            engine.set_tool(ToolKind::WatercolorMop);
            engine.set_pigment(PigmentId::UltramarineBlue);
            engine.set_brush_size(220.0);
            engine.set_brush_water(0.74);
            engine.set_brush_load(0.90);
            helper_stroke_line(
                &mut engine,
                [760.0, 1024.0],
                [1288.0, 1024.0],
                20,
                0.90,
                1.25,
                &mut t,
            );
            engine.step_simulation_headless(12, 1.0 / 60.0);
            engine.dry_instantly();

            // Layer 1: semi-opaque Yellow Ochre Gouache overlapping Layer 0.
            engine.add_layer("Veladura / Luz");
            engine.set_tool(ToolKind::GouacheOpaque);
            engine.set_pigment(PigmentId::YellowOchre);
            engine.set_brush_size(200.0);
            engine.set_brush_water(0.32);
            engine.set_brush_load(0.94);
            helper_stroke_line(
                &mut engine,
                [760.0, 1024.0],
                [1288.0, 1024.0],
                20,
                0.90,
                1.25,
                &mut t,
            );
            engine.step_simulation_headless(6, 1.0 / 60.0);
            engine.dry_instantly();
            engine
        };

        let mut engine = setup_two_layer_engine();

        // 1. Active Layer 1: compare Normal vs MultiplyGlaze vs ScreenLight.
        assert!(engine.set_layer_blend_mode(1, LayerBlendMode::Normal));
        let rgba_normal = engine.render_to_rgba8_display_p3(512, 512).unwrap();
        let luma_normal = helper_mean_luma_rect(&rgba_normal, 512, 512, 232, 244, 280, 268);

        assert!(engine.set_layer_blend_mode(1, LayerBlendMode::MultiplyGlaze));
        let rgba_multiply = engine.render_to_rgba8_display_p3(512, 512).unwrap();
        let luma_multiply = helper_mean_luma_rect(&rgba_multiply, 512, 512, 232, 244, 280, 268);

        assert!(engine.set_layer_blend_mode(1, LayerBlendMode::ScreenLight));
        let rgba_screen = engine.render_to_rgba8_display_p3(512, 512).unwrap();
        let luma_screen = helper_mean_luma_rect(&rgba_screen, 512, 512, 232, 244, 280, 268);

        assert!(
            luma_multiply < luma_normal - 18.0,
            "MultiplyGlaze ({luma_multiply:.1}) must richly deepen shadows below Normal ({luma_normal:.1})"
        );
        assert!(
            luma_screen > luma_normal + 18.0,
            "ScreenLight ({luma_screen:.1}) must luminously lift highlights above Normal ({luma_normal:.1})"
        );
        for (tag, buf) in [
            ("Normal", &rgba_normal),
            ("MultiplyGlaze", &rgba_multiply),
            ("ScreenLight", &rgba_screen),
        ] {
            for px in buf.as_chunks::<4>().0 {
                assert_eq!(px[3], 255, "{tag}: alpha must remain opaque 255");
            }
        }

        // 2. Inactive Layer 1 baked into `above_cache_RT` (select Layer 0) preserves blend semantics!
        assert!(engine.select_layer(0));
        assert!(engine.set_layer_blend_mode(1, LayerBlendMode::MultiplyGlaze));
        let above_multiply_luma = helper_mean_luma_rect(
            &engine.render_to_rgba8_display_p3(512, 512).unwrap(),
            512,
            512,
            232,
            244,
            280,
            268,
        );
        assert!(engine.set_layer_blend_mode(1, LayerBlendMode::ScreenLight));
        let above_screen_luma = helper_mean_luma_rect(
            &engine.render_to_rgba8_display_p3(512, 512).unwrap(),
            512,
            512,
            232,
            244,
            280,
            268,
        );
        assert!(
            above_multiply_luma < luma_normal - 15.0,
            "above_cache_RT MultiplyGlaze ({above_multiply_luma:.1}) must deepen below Normal ({luma_normal:.1})"
        );
        assert!(
            above_screen_luma > luma_normal + 15.0,
            "above_cache_RT ScreenLight ({above_screen_luma:.1}) must lift above Normal ({luma_normal:.1})"
        );

        // 3. `merge_layer_down(1)` with MultiplyGlaze preserves the deepened glaze cleanly!
        {
            let mut eng_mul = setup_two_layer_engine();
            assert!(eng_mul.set_layer_blend_mode(1, LayerBlendMode::MultiplyGlaze));
            let pre_luma = helper_mean_luma_rect(
                &eng_mul.render_to_rgba8_display_p3(512, 512).unwrap(),
                512,
                512,
                232,
                244,
                280,
                268,
            );
            assert!(eng_mul.merge_layer_down(1));
            assert_eq!(eng_mul.layer_count(), 1);
            let post_luma = helper_mean_luma_rect(
                &eng_mul.render_to_rgba8_display_p3(512, 512).unwrap(),
                512,
                512,
                232,
                244,
                280,
                268,
            );
            assert!(
                (post_luma - pre_luma).abs() < 8.0,
                "merge_layer_down(MultiplyGlaze) must preserve blended look (pre={pre_luma:.1}, post={post_luma:.1})"
            );
        }

        // 4. `merge_layer_down(1)` with ScreenLight preserves the luminous screen lift cleanly!
        {
            let mut eng_scr = setup_two_layer_engine();
            assert!(eng_scr.set_layer_blend_mode(1, LayerBlendMode::ScreenLight));
            let pre_luma = helper_mean_luma_rect(
                &eng_scr.render_to_rgba8_display_p3(512, 512).unwrap(),
                512,
                512,
                232,
                244,
                280,
                268,
            );
            assert!(eng_scr.merge_layer_down(1));
            assert_eq!(eng_scr.layer_count(), 1);
            let post_luma = helper_mean_luma_rect(
                &eng_scr.render_to_rgba8_display_p3(512, 512).unwrap(),
                512,
                512,
                232,
                244,
                280,
                268,
            );
            assert!(
                (post_luma - pre_luma).abs() < 8.0,
                "merge_layer_down(ScreenLight) must preserve blended look (pre={pre_luma:.1}, post={post_luma:.1})"
            );
        }
    }

    #[test]
    fn transparent_desk_live_surface_keeps_cotton_sheet_opaque_and_surround_clear() {
        let mut engine = WatercolorEngine::new_headless(EngineConfig {
            canvas_preset: CanvasSizePreset::Canvas2K,
            surface_width: 640,
            surface_height: 480,
            scale_factor: 1.0,
            paper_seed: 0x51A7_E90D,
        })
        .expect("headless GPU init");
        engine.set_studio_theme(StudioTheme::LightStone);
        engine.set_viewport(ViewportTransform {
            pan_x: 0.0,
            pan_y: 0.0,
            zoom: 0.72,
            rotation_rad: 0.0,
            flip_x: false,
            safe_insets: ViewportSafeInsets::default(),
        });

        // Offscreen export path MUST remain 100% opaque LightStone desk surround.
        let opaque_rgba = engine
            .render_viewport_rgba8_display_p3(640, 480)
            .expect("opaque viewport render");
        assert_eq!(
            opaque_rgba[3], 255,
            "offscreen export corner must stay opaque"
        );
        assert!(
            opaque_rgba[0] > 180 && opaque_rgba[1] > 180 && opaque_rgba[2] > 170,
            "offscreen LightStone desk corner must remain warm stone"
        );

        let render_live_surface_bgra = |eng: &WatercolorEngine, is_premul: bool| -> Vec<u8> {
            let (w, h) = (640u32, 480u32);
            let target_tex = eng.device.create_texture(&wgpu::TextureDescriptor {
                label: Some("test_transparent_surface_bgra8_srgb"),
                size: wgpu::Extent3d {
                    width: w,
                    height: h,
                    depth_or_array_layers: 1,
                },
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format: wgpu::TextureFormat::Bgra8UnormSrgb,
                usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
                view_formats: &[],
                texture_binding_view_dimension: None,
            });
            let target_view = target_tex.create_view(&wgpu::TextureViewDescriptor::default());
            let mut encoder = eng
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("test_transparent_viewport"),
                });
            let (cw, ch) = eng.active_layer().medium.tiles().canvas_dims();
            eng.viewport_renderer.render_to_view(
                &eng.queue,
                &mut encoder,
                &target_view,
                w,
                h,
                cw,
                ch,
                eng.viewport,
                eng.config.scale_factor,
                eng.studio_theme,
                false,
                false,
                true,
                is_premul,
            );
            let unpadded_bpr = w * 4;
            let align = wgpu::COPY_BYTES_PER_ROW_ALIGNMENT;
            let padded_bpr = unpadded_bpr.div_ceil(align) * align;
            let staging = eng.device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("test_transparent_readback"),
                size: (padded_bpr as u64) * (h as u64),
                usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
                mapped_at_creation: false,
            });
            encoder.copy_texture_to_buffer(
                wgpu::TexelCopyTextureInfo {
                    texture: &target_tex,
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
            eng.queue.submit(Some(encoder.finish()));
            read_buffer_blocking(
                &eng.device,
                &staging,
                "transparent surface readback",
                |mapped: &[u8]| {
                    let mut out = vec![0u8; (w * h * 4) as usize];
                    for row in 0..h as usize {
                        let src = row * padded_bpr as usize;
                        let dst = row * unpadded_bpr as usize;
                        out[dst..dst + unpadded_bpr as usize]
                            .copy_from_slice(&mapped[src..src + unpadded_bpr as usize]);
                    }
                    Ok(out)
                },
            )
            .expect("read back transparent surface")
        };

        for is_premul in [true, false] {
            let bgra = render_live_surface_bgra(&engine, is_premul);

            // Far desk corners outside shadow must be 100% transparent (0, 0, 0, 0).
            for &(x, y) in &[(8usize, 8usize), (630, 8), (8, 470), (630, 470)] {
                let i = (y * 640 + x) * 4;
                assert_eq!(
                    &bgra[i..i + 4],
                    &[0, 0, 0, 0],
                    "is_premul={is_premul}: desk pixel ({x},{y}) must be fully transparent"
                );
            }

            // Drop shadow below & right of centered 311x311 sheet (edges ~x=164..476, y=84..396)
            // must be non-zero translucent shadow alpha, stronger on SE than NW.
            let sample_alpha = |x: usize, y: usize| -> u8 { bgra[(y * 640 + x) * 4 + 3] };
            let se_bottom_a = sample_alpha(320, 404);
            let nw_top_a = sample_alpha(320, 72);
            assert!(
                (20..=185).contains(&se_bottom_a),
                "is_premul={is_premul}: SE drop shadow alpha={se_bottom_a} must be translucent"
            );
            assert!(
                se_bottom_a > nw_top_a + 15,
                "is_premul={is_premul}: drop shadow must fall toward bottom/right (se={se_bottom_a}, nw={nw_top_a})"
            );

            // Every interior pixel of the cotton paper sheet (x=180..460, y=100..380) MUST be
            // 100% opaque (alpha == 255) and match the opaque render's Display P3 RGB identically.
            for y in (100usize..380).step_by(7) {
                for x in (180usize..460).step_by(7) {
                    let i = (y * 640 + x) * 4;
                    assert_eq!(
                        bgra[i + 3],
                        255,
                        "is_premul={is_premul}: cotton sheet interior ({x},{y}) must be 100% opaque"
                    );
                    // BGRA vs RGBA channel comparison
                    assert_eq!(
                        [bgra[i + 2], bgra[i + 1], bgra[i]],
                        [opaque_rgba[i], opaque_rgba[i + 1], opaque_rgba[i + 2]],
                        "is_premul={is_premul}: cotton sheet RGB at ({x},{y}) must match Display P3 opaque render"
                    );
                }
            }
        }
    }

    #[test]
    fn corrupted_undo_and_redo_deltas_abort_without_partial_tile_corruption() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
        engine.set_tool(ToolKind::WatercolorMop);
        engine.set_pigment(PigmentId::UltramarineBlue);
        engine.set_brush_size(180.0);
        engine.set_brush_water(0.75);
        engine.set_brush_load(0.90);

        // Paint a long stroke spanning many tiles (>= 16 tile-channel entries so BOTH parallel
        // and sequential decompression paths can be exercised).
        let mut t = 0.0f64;
        helper_stroke_line(
            &mut engine,
            [200.0, 1024.0],
            [1800.0, 1024.0],
            40,
            0.90,
            1.25,
            &mut t,
        );
        engine.dry_instantly();
        assert!(engine.can_undo());

        // Paint a second smaller stroke (< 16 tile-channel entries if graphite, or wet stroke).
        engine.set_tool(ToolKind::Graphite6B);
        engine.set_brush_size(64.0);
        helper_stroke_line(
            &mut engine,
            [400.0, 500.0],
            [700.0, 500.0],
            12,
            0.85,
            0.90,
            &mut t,
        );
        engine.flush_pending_undo();
        assert!(engine.undo_history.undo_len() >= 2);

        // 1. Corrupt ONE tile in the top (sequential <16 tiles) undo delta while keeping all other
        //    entries valid; undo() MUST return false with ZERO partial tile changes.
        let canvas_before_seq = engine
            .render_to_rgba8_display_p3(256, 256)
            .expect("snapshot before seq undo");
        let undo_len_before = engine.undo_history.undo_len();
        let mut seq_delta = engine.undo_history.pop_undo().expect("pop seq delta");
        assert!(
            seq_delta.before_tiles.len() >= 2,
            "expected multi-tile graphite stroke delta, got {}",
            seq_delta.before_tiles.len()
        );
        let (&corrupt_key, _) = seq_delta.before_tiles.iter().last().unwrap();
        let original_payload = seq_delta.before_tiles.get(&corrupt_key).unwrap().clone();
        // Inject a forged 2 GiB LZ4 prefix into the last tile entry.
        let mut forged = Vec::new();
        forged.extend_from_slice(&(2u32 * 1024 * 1024 * 1024).to_le_bytes());
        forged.extend_from_slice(&[0xDE, 0xAD, 0xBE, 0xEF]);
        seq_delta.before_tiles.insert(
            corrupt_key,
            CompressedTilePayload {
                lz4_bytes: Some(forged),
            },
        );
        engine
            .undo_history
            .push_undo_without_clearing_redo(seq_delta);

        assert!(
            !engine.undo(),
            "undo with corrupted 2 GiB LZ4 prefix must abort and return false"
        );
        assert!(
            !engine.can_redo(),
            "aborted undo must not push onto redo stack"
        );
        assert_eq!(
            engine.undo_history.undo_len(),
            undo_len_before,
            "aborted undo must leave undo stack length unchanged"
        );
        let canvas_after_failed_seq = engine
            .render_to_rgba8_display_p3(256, 256)
            .expect("snapshot after failed seq undo");
        assert_eq!(
            canvas_after_failed_seq, canvas_before_seq,
            "aborted undo must not partially corrupt ANY tile on canvas"
        );
        engine
            .tick_and_render(1.0 / 60.0)
            .expect("tick_and_render after aborted undo");

        // Restore the original valid payload so we can test redo corruption cleanly.
        let mut fixed_delta = engine.undo_history.pop_undo().expect("pop seq delta");
        fixed_delta
            .before_tiles
            .insert(corrupt_key, original_payload);
        // Corrupt ONE entry in `after_tiles` with a truncated/wrong-length LZ4 payload!
        let (&after_corrupt_key, _) = fixed_delta.after_tiles.iter().last().unwrap();
        fixed_delta.after_tiles.insert(
            after_corrupt_key,
            CompressedTilePayload::from_raw(&[0xAAu8; 64]), // valid LZ4, wrong byte length for tile!
        );
        engine
            .undo_history
            .push_undo_without_clearing_redo(fixed_delta);

        assert!(engine.undo(), "valid undo must succeed");
        let canvas_after_valid_undo = engine
            .render_to_rgba8_display_p3(256, 256)
            .expect("snapshot after valid undo");
        assert_ne!(
            canvas_after_valid_undo, canvas_before_seq,
            "valid undo must visibly revert the graphite stroke"
        );

        // Now redo() must detect the wrong-length tile via `decompress_tile_delta_checked` and abort!
        assert!(
            !engine.redo(),
            "redo with mismatched decompressed tile length must abort and return false"
        );
        let canvas_after_failed_redo = engine
            .render_to_rgba8_display_p3(256, 256)
            .expect("snapshot after failed redo");
        assert_eq!(
            canvas_after_failed_redo, canvas_after_valid_undo,
            "aborted redo must leave canvas completely unchanged"
        );

        // 2. Also test the parallel decompression path (>= 16 tiles in before_tiles).
        let canvas_before_par = engine
            .render_to_rgba8_display_p3(256, 256)
            .expect("snapshot before parallel undo");
        let mut par_delta = engine.undo_history.pop_undo().expect("pop dry/wet delta");
        // Ensure >= 16 entries exist in before_tiles so the parallel worker path executes.
        let layer_id = engine.active_layer().id;
        let valid_tile = CompressedTilePayload::from_raw(&vec![0u8; 8192]);
        for ti in 0..18u32 {
            par_delta
                .before_tiles
                .entry(TileChannelKey {
                    layer_id,
                    tile_idx: ti,
                    channel: SnapshotChannel::FluidHalf,
                })
                .or_insert_with(|| valid_tile.clone());
        }
        assert!(par_delta.before_tiles.len() >= 16);
        let (&par_corrupt_key, _) = par_delta.before_tiles.iter().last().unwrap();
        par_delta.before_tiles.insert(
            par_corrupt_key,
            CompressedTilePayload {
                lz4_bytes: Some(vec![0x00, 0x20, 0x00, 0x00, 0xFF, 0xFF, 0xFF]), // corrupt LZ4 stream
            },
        );
        engine
            .undo_history
            .push_undo_without_clearing_redo(par_delta);

        assert!(
            !engine.undo(),
            "parallel undo with one corrupt tile among >=16 entries must abort and return false"
        );
        let canvas_after_failed_par = engine
            .render_to_rgba8_display_p3(256, 256)
            .expect("snapshot after failed parallel undo");
        assert_eq!(
            canvas_after_failed_par, canvas_before_par,
            "aborted parallel undo must leave canvas bit-for-bit intact"
        );
    }

    #[test]
    fn wgpu_uncaptured_error_and_device_lost_callbacks_record_state_without_panicking() {
        let engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
        assert!(!engine.is_device_lost());
        assert_eq!(engine.last_gpu_error(), None);

        // 1. Trigger a harmless uncaptured wgpu validation error (copy out-of-bounds) without an
        //    error scope: must NOT panic and must populate `last_gpu_error()`.
        let small_buf = engine.device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("test_uncaptured_err_src"),
            size: 16,
            usage: wgpu::BufferUsages::COPY_SRC | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let mut enc = engine
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("test_uncaptured_err_enc"),
            });
        // Intentional invalid copy size (64 > 16) raises a wgpu validation error.
        enc.copy_buffer_to_buffer(&small_buf, 0, &small_buf, 0, 64);
        let _ = enc.finish();
        let _ = engine.device.poll(wgpu::PollType::Poll);

        let err_msg = engine
            .last_gpu_error()
            .expect("uncaptured wgpu validation error must be recorded");
        assert!(
            err_msg.contains("wgpu uncaptured error"),
            "unexpected GPU error message: {err_msg}"
        );
        assert!(
            !engine.is_device_lost(),
            "validation error alone must not mark device lost"
        );

        // 2. Destroying the device and draining its queues via `wait_indefinitely` must invoke
        //    `set_device_lost_callback` without panicking and flip `is_device_lost()` to true.
        engine.device.destroy();
        let _ = engine.device.poll(wgpu::PollType::wait_indefinitely());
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

    #[test]
    fn restore_layer_tile_lz4_rejects_out_of_range_tile_idx_without_wiping_layer() {
        let mut engine =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init");
        let mut t = 0.0f64;
        engine.set_tool(ToolKind::Graphite6B);
        engine.set_brush_size(80.0);
        helper_stroke_line(
            &mut engine,
            [900.0, 1024.0],
            [1150.0, 1024.0],
            12,
            0.90,
            1.0,
            &mut t,
        );
        let graphite_before = engine.active_layer_graphite_tiles();
        assert!(graphite_before > 0);

        let total_tiles = engine.active_layer().medium.tiles().total_tiles();
        let valid_graphite_lz4 =
            lz4_flex::compress_prepend_size(&vec![0u8; engine_media::GRAPHITE_TILE_BYTES as usize]);
        let res = engine
            .layers
            .active_mut()
            .medium
            .tiles_mut()
            .restore_layer_tile_lz4(
                &engine.device,
                &engine.queue,
                &[(
                    (total_tiles, TileChannelKind::Graphite),
                    valid_graphite_lz4.as_slice(),
                )],
            );
        assert!(
            res.is_err(),
            "out-of-range tile_idx {total_tiles} must return Err instead of silently continuing"
        );
        assert_eq!(
            engine.active_layer_graphite_tiles(),
            graphite_before,
            "failed restore_layer_tile_lz4 must leave existing layer tiles intact"
        );
    }
}
