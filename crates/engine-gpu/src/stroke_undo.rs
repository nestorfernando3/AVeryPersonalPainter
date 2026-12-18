//! Non-blocking Copy-on-Write (CoW) stroke undo capture:
//! reusable `COPY_DST | MAP_READ` staging buffer ring, in-flight async capture FIFO,
//! and parallel LZ4 diff compression with zero `device.poll` stalls during painting or pen-up.

use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use engine_media::{SparseTileManager, TileChannelKind};

use crate::history::UndoHistory;
use crate::snapshot::{CompressedTilePayload, SnapshotChannel, TileChannelKey, UndoDelta};

const MAX_STAGING_RING_BUFFERS: usize = 8;
const MAX_STAGING_RING_BYTES: u64 = 64 * 1024 * 1024;
/// Maximum warm idle staging VRAM retained after all strokes settle (reclaims up to 60 MiB idle!).
const IDLE_STAGING_KEEP_BYTES: u64 = 4 * 1024 * 1024;
/// Minimum chunk size for sub-allocated before-tile staging buffers (turns 100-360 tiny per-frame
/// Metal buffers per long 120 Hz stroke into 1-4 chunked buffers!).
const BEFORE_STAGING_CHUNK_MIN_BYTES: u64 = 2 * 1024 * 1024;
const MAX_INFLIGHT_ASYNC_UNDO: usize = 4;

pub(crate) const ALL_TILE_CHANNELS: [TileChannelKind; 14] = [
    TileChannelKind::DryRt,
    TileChannelKind::SettledBank(0),
    TileChannelKind::SettledBank(1),
    TileChannelKind::SettledBank(2),
    TileChannelKind::SettledBank(3),
    TileChannelKind::Graphite,
    TileChannelKind::FluidHalf,
    TileChannelKind::FluidFull,
    TileChannelKind::FluidWaterF32,
    TileChannelKind::WetBank(0),
    TileChannelKind::WetBank(1),
    TileChannelKind::WetBank(2),
    TileChannelKind::WetBank(3),
    TileChannelKind::Mask,
];

/// Channels that wet watercolor/gouache/ink/water/sponge strokes can modify (excludes immutable
/// `Graphite` & `Mask`, saving GPU copy bandwidth and undo staging VRAM on wet strokes).
pub(crate) const WET_MEDIA_CHANNELS: [TileChannelKind; 12] = [
    TileChannelKind::DryRt,
    TileChannelKind::SettledBank(0),
    TileChannelKind::SettledBank(1),
    TileChannelKind::SettledBank(2),
    TileChannelKind::SettledBank(3),
    TileChannelKind::FluidHalf,
    TileChannelKind::FluidFull,
    TileChannelKind::FluidWaterF32,
    TileChannelKind::WetBank(0),
    TileChannelKind::WetBank(1),
    TileChannelKind::WetBank(2),
    TileChannelKind::WetBank(3),
];

/// Channels mutated by `wet_entire_support` (skips immutable `DryRt`, `Graphite`, and `Mask`!).
pub(crate) const WET_ONLY_CHANNELS: [TileChannelKind; 11] = [
    TileChannelKind::SettledBank(0),
    TileChannelKind::SettledBank(1),
    TileChannelKind::SettledBank(2),
    TileChannelKind::SettledBank(3),
    TileChannelKind::FluidHalf,
    TileChannelKind::FluidFull,
    TileChannelKind::FluidWaterF32,
    TileChannelKind::WetBank(0),
    TileChannelKind::WetBank(1),
    TileChannelKind::WetBank(2),
    TileChannelKind::WetBank(3),
];

const GRAPHITE_ONLY_CHANNELS: [TileChannelKind; 1] = [TileChannelKind::Graphite];
const MASK_ONLY_CHANNELS: [TileChannelKind; 1] = [TileChannelKind::Mask];

/// Which tile channels a stroke's CoW undo capture must snapshot.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub(crate) enum StrokeCaptureScope {
    /// Dry-media or masking tool while the layer is still wet: every channel + 1-tile halo.
    AllChannels,
    /// Wet media (watercolor/gouache/ink/water/sponge): 11 fluid/pigment/dry channels + 1-tile halo
    /// (skips immutable `Graphite` & `Mask`).
    WetMedia,
    /// Dry graphite/charcoal on a dry layer: only the touched graphite tiles.
    GraphiteOnly,
    /// Masking fluid apply/remove on a dry layer: only the touched mask tiles (ADR-0009).
    MaskOnly,
}

impl StrokeCaptureScope {
    /// `true` when the stroke only touches its own footprint (no wet halo, no live simulation).
    pub(crate) fn is_footprint_only(self) -> bool {
        matches!(self, Self::GraphiteOnly | Self::MaskOnly)
    }
}

pub(crate) fn to_snapshot_channel(ch: TileChannelKind) -> SnapshotChannel {
    match ch {
        TileChannelKind::DryRt => SnapshotChannel::DryRt,
        TileChannelKind::SettledBank(b) => SnapshotChannel::SettledBank(b),
        TileChannelKind::Graphite => SnapshotChannel::Graphite,
        TileChannelKind::FluidHalf => SnapshotChannel::FluidHalf,
        TileChannelKind::FluidFull => SnapshotChannel::FluidFull,
        TileChannelKind::FluidWaterF32 => SnapshotChannel::FluidWaterF32,
        TileChannelKind::WetBank(b) => SnapshotChannel::WetBank(b),
        TileChannelKind::Mask => SnapshotChannel::Mask,
    }
}

pub(crate) fn from_snapshot_channel(ch: SnapshotChannel) -> TileChannelKind {
    match ch {
        SnapshotChannel::DryRt => TileChannelKind::DryRt,
        SnapshotChannel::SettledBank(b) => TileChannelKind::SettledBank(b),
        SnapshotChannel::Graphite => TileChannelKind::Graphite,
        SnapshotChannel::FluidHalf => TileChannelKind::FluidHalf,
        SnapshotChannel::FluidFull => TileChannelKind::FluidFull,
        SnapshotChannel::FluidWaterF32 => TileChannelKind::FluidWaterF32,
        SnapshotChannel::WetBank(b) => TileChannelKind::WetBank(b),
        SnapshotChannel::Mask => TileChannelKind::Mask,
    }
}

/// Reusable ring pool of `COPY_DST | MAP_READ` staging buffers for non-blocking stroke-end CoW undo.
pub(crate) struct StagingBufferRing {
    free: Vec<wgpu::Buffer>,
    pooled_bytes: u64,
}

impl StagingBufferRing {
    pub(crate) fn new() -> Self {
        Self {
            free: Vec::with_capacity(MAX_STAGING_RING_BUFFERS),
            pooled_bytes: 0,
        }
    }

    pub(crate) fn acquire(
        &mut self,
        device: &wgpu::Device,
        min_bytes: u64,
        label: &str,
    ) -> wgpu::Buffer {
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

    pub(crate) fn release(&mut self, buffer: wgpu::Buffer) {
        let sz = buffer.size();
        if self.free.len() < MAX_STAGING_RING_BUFFERS
            && self.pooled_bytes.saturating_add(sz) <= MAX_STAGING_RING_BYTES
        {
            self.pooled_bytes = self.pooled_bytes.saturating_add(sz);
            self.free.push(buffer);
        }
    }

    /// Release excess idle staging buffers once no stroke or async readback is in flight,
    /// keeping at most one small warm buffer (`<= IDLE_STAGING_KEEP_BYTES`) to avoid reclaiming
    /// up to 64 MiB of idle VRAM only on process exit.
    pub(crate) fn trim_idle(&mut self) {
        if self.pooled_bytes <= IDLE_STAGING_KEEP_BYTES && self.free.len() <= 1 {
            return;
        }
        let best_small = self
            .free
            .iter()
            .enumerate()
            .filter(|(_, b)| b.size() <= IDLE_STAGING_KEEP_BYTES)
            .max_by_key(|(_, b)| b.size())
            .map(|(i, _)| i);
        let kept = best_small.map(|idx| self.free.swap_remove(idx));
        self.free.clear();
        self.pooled_bytes = 0;
        if let Some(buf) = kept {
            self.pooled_bytes = buf.size();
            self.free.push(buf);
        }
    }

    pub(crate) fn vram_bytes(&self) -> u64 {
        self.pooled_bytes
    }
}

pub(crate) struct ActiveStagingChunk {
    pub(crate) staging: wgpu::Buffer,
    pub(crate) cursor: u64,
    pub(crate) entries: Vec<(TileChannelKey, u64, u64)>,
}

/// Prepared stroke-end undo capture encoded into a caller's `CommandEncoder`; call
/// [`StrokeUndoRecorder::arm_and_enqueue_prepared`] immediately after `queue.submit()`.
pub(crate) struct PreparedStrokeEnqueue {
    label: String,
    before_empty_keys: Vec<TileChannelKey>,
    before_captures: Vec<PendingTileCapture>,
    after_capture: Option<PendingTileCapture>,
    raw_payload_bytes: u64,
}

pub(crate) struct PendingTileCapture {
    pub(crate) staging: wgpu::Buffer,
    pub(crate) entries: Vec<(TileChannelKey, u64, u64)>,
}

pub(crate) struct ArmedStagingCapture {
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

pub(crate) struct PendingAsyncUndoCapture {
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

pub(crate) struct ActiveStrokeUndo {
    pub(crate) layer_id: u64,
    pub(crate) label: String,
    pub(crate) scope: StrokeCaptureScope,
    pub(crate) captured_tiles: HashSet<u32>,
    pub(crate) before_empty_keys: Vec<TileChannelKey>,
    pub(crate) current_before_chunk: Option<ActiveStagingChunk>,
    pub(crate) pending_before_captures: Vec<PendingTileCapture>,
}

impl ActiveStrokeUndo {
    fn channels(&self) -> &'static [TileChannelKind] {
        match self.scope {
            StrokeCaptureScope::AllChannels => &ALL_TILE_CHANNELS,
            StrokeCaptureScope::WetMedia => &WET_MEDIA_CHANNELS,
            StrokeCaptureScope::GraphiteOnly => &GRAPHITE_ONLY_CHANNELS,
            StrokeCaptureScope::MaskOnly => &MASK_ONLY_CHANNELS,
        }
    }

    fn flush_current_chunk(&mut self) {
        if let Some(chunk) = self.current_before_chunk.take() {
            self.pending_before_captures.push(PendingTileCapture {
                staging: chunk.staging,
                entries: chunk.entries,
            });
        }
    }
}

/// Manages active stroke CoW before-tile capture, reusable staging buffers, and the non-blocking
/// FIFO queue of in-flight stroke-end GPU->CPU undo readbacks.
pub(crate) struct StrokeUndoRecorder {
    active_stroke: Option<ActiveStrokeUndo>,
    staging_ring: StagingBufferRing,
    pending_async: VecDeque<PendingAsyncUndoCapture>,
    finalized_count: u64,
}

impl StrokeUndoRecorder {
    pub(crate) fn new() -> Self {
        Self {
            active_stroke: None,
            staging_ring: StagingBufferRing::new(),
            pending_async: VecDeque::new(),
            finalized_count: 0,
        }
    }

    pub(crate) fn is_active(&self) -> bool {
        self.active_stroke.is_some()
    }

    pub(crate) fn active_layer_id(&self) -> Option<u64> {
        self.active_stroke.as_ref().map(|s| s.layer_id)
    }

    /// `Some(true)` when the active stroke only touches its own footprint (dry graphite or
    /// masking fluid on a dry layer), `Some(false)` for wet strokes, `None` without a stroke.
    pub(crate) fn active_footprint_only(&self) -> Option<bool> {
        self.active_stroke
            .as_ref()
            .map(|s| s.scope.is_footprint_only())
    }

    pub(crate) fn begin_stroke(&mut self, layer_id: u64, label: String, scope: StrokeCaptureScope) {
        self.active_stroke = Some(ActiveStrokeUndo {
            layer_id,
            label,
            scope,
            captured_tiles: HashSet::new(),
            before_empty_keys: Vec::new(),
            current_before_chunk: None,
            pending_before_captures: Vec::new(),
        });
    }

    pub(crate) fn clear_active_stroke(&mut self) {
        if let Some(mut active) = self.active_stroke.take() {
            active.flush_current_chunk();
            for cap in active.pending_before_captures {
                self.staging_ring.release(cap.staging);
            }
        }
        if self.pending_async.is_empty() {
            self.staging_ring.trim_idle();
        }
    }

    pub(crate) fn pending_count(&self) -> usize {
        self.pending_async.len()
    }

    pub(crate) fn pending_estimated_bytes(&self) -> u64 {
        self.pending_async.iter().map(|p| p.estimated_bytes).sum()
    }

    pub(crate) fn finalized_count(&self) -> u64 {
        self.finalized_count
    }

    pub(crate) fn vram_bytes(&self) -> u64 {
        let pending_staging: u64 = self.pending_async.iter().map(|p| p.staging_bytes).sum();
        let active_staging: u64 = self.active_stroke.as_ref().map_or(0, |a| {
            a.current_before_chunk
                .as_ref()
                .map_or(0, |c| c.staging.size())
                + a.pending_before_captures
                    .iter()
                    .map(|c| c.staging.size())
                    .sum::<u64>()
        });
        self.staging_ring.vram_bytes() + pending_staging + active_staging
    }

    /// Zero-stall async CoW before-tile capture: encodes GPU->staging copies directly into the
    /// active frame's `CommandEncoder` BEFORE `apply_dabs` / `step_simulation`, sub-allocating
    /// into chunked `>= 2 MiB` staging blocks (1-4 Metal buffers per stroke instead of 100-360!).
    pub(crate) fn encode_before_tiles(
        &mut self,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
        tiles: &SparseTileManager,
        tile_indices: &[u32],
    ) {
        let Some(active_undo) = self.active_stroke.as_ref() else {
            return;
        };
        let target_layer_id = active_undo.layer_id;
        let tracked_channels = active_undo.channels();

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

        let Some(active_undo) = self.active_stroke.as_mut() else {
            return;
        };
        for ti in new_tiles {
            active_undo.captured_tiles.insert(ti);
        }
        active_undo.before_empty_keys.extend(empty_keys);

        if total_bytes > 0 {
            let fits_current = active_undo
                .current_before_chunk
                .as_ref()
                .is_some_and(|c| c.cursor.saturating_add(total_bytes) <= c.staging.size());
            if !fits_current {
                active_undo.flush_current_chunk();
                let alloc_size = total_bytes.max(BEFORE_STAGING_CHUNK_MIN_BYTES);
                let staging =
                    self.staging_ring
                        .acquire(device, alloc_size, "cow_before_tile_chunk");
                active_undo.current_before_chunk = Some(ActiveStagingChunk {
                    staging,
                    cursor: 0,
                    entries: Vec::with_capacity(copy_plan.len().max(16)),
                });
            }
            let chunk = active_undo
                .current_before_chunk
                .as_mut()
                .expect("current_before_chunk initialized above");
            let base_off = chunk.cursor;
            for (key, ti, ch, rel_off, len) in copy_plan {
                if let Some((src_buf, src_off, _)) = tiles.locate_channel_buffer(ti, ch) {
                    let dst_off = base_off + rel_off;
                    encoder.copy_buffer_to_buffer(src_buf, src_off, &chunk.staging, dst_off, len);
                    chunk.entries.push((key, dst_off, len));
                }
            }
            chunk.cursor = base_off + total_bytes;
        }
    }

    /// Encode stroke-end after-tile GPU copies into a caller-owned `CommandEncoder` so `StrokePhase::Up`
    /// can coalesce `apply_dabs` + `cow_after_tile_capture` + `composite_dirty` into ONE single
    /// `queue.submit()`. Call [`Self::arm_and_enqueue_prepared`] right after submitting `encoder`.
    pub(crate) fn encode_after_tiles_for_submit(
        &mut self,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
        layer_tiles: Option<&SparseTileManager>,
    ) -> Option<PreparedStrokeEnqueue> {
        let mut active_undo = self.active_stroke.take()?;
        active_undo.flush_current_chunk();
        if active_undo.captured_tiles.is_empty() {
            for cap in active_undo.pending_before_captures {
                self.staging_ring.release(cap.staging);
            }
            if self.pending_async.is_empty() {
                self.staging_ring.trim_idle();
            }
            return None;
        }
        let Some(layer_tiles) = layer_tiles else {
            for cap in active_undo.pending_before_captures {
                self.staging_ring.release(cap.staging);
            }
            if self.pending_async.is_empty() {
                self.staging_ring.trim_idle();
            }
            return None;
        };
        let tracked_channels = active_undo.channels();
        let mut tiles_list: Vec<u32> = active_undo.captured_tiles.into_iter().collect();
        tiles_list.sort_unstable();

        let mut after_plan: Vec<(TileChannelKey, u32, TileChannelKind, u64, u64)> = Vec::new();
        let mut after_total_bytes = 0u64;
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

        let after_capture = if after_total_bytes > 0 {
            let staging =
                self.staging_ring
                    .acquire(device, after_total_bytes, "cow_after_tile_staging");
            let mut entries = Vec::with_capacity(after_plan.len());
            for (key, ti, ch, dst_off, len) in after_plan {
                if let Some((src_buf, src_off, _)) = layer_tiles.locate_channel_buffer(ti, ch) {
                    encoder.copy_buffer_to_buffer(src_buf, src_off, &staging, dst_off, len);
                    entries.push((key, dst_off, len));
                }
            }
            Some(PendingTileCapture { staging, entries })
        } else {
            None
        };

        if active_undo.pending_before_captures.is_empty() && after_capture.is_none() {
            if self.pending_async.is_empty() {
                self.staging_ring.trim_idle();
            }
            return None;
        }

        let raw_payload_bytes: u64 = active_undo
            .pending_before_captures
            .iter()
            .flat_map(|c| c.entries.iter().map(|e| e.2))
            .sum::<u64>()
            .saturating_add(after_total_bytes);

        Some(PreparedStrokeEnqueue {
            label: active_undo.label,
            before_empty_keys: active_undo.before_empty_keys,
            before_captures: active_undo.pending_before_captures,
            after_capture,
            raw_payload_bytes,
        })
    }

    /// Arm `map_async` and enqueue a prepared stroke capture into the non-blocking FIFO ring
    /// IMMEDIATELY after the command encoder containing its copies has been submitted!
    pub(crate) fn arm_and_enqueue_prepared(
        &mut self,
        device: &wgpu::Device,
        prepared: PreparedStrokeEnqueue,
        undo_history: &mut UndoHistory,
        record_error: &mut dyn FnMut(String),
    ) {
        let before_staging_bytes: u64 = prepared
            .before_captures
            .iter()
            .map(|c| c.staging.size())
            .sum();
        let after_staging_bytes = prepared
            .after_capture
            .as_ref()
            .map_or(0, |c| c.staging.size());
        let staging_bytes = before_staging_bytes.saturating_add(after_staging_bytes);
        // Realistic compressed estimate while in-flight (LZ4 typically achieves ~3-6x on sparse tiles).
        let estimated_bytes = (prepared.raw_payload_bytes / 4).max(64);

        let armed_before: Vec<ArmedStagingCapture> = prepared
            .before_captures
            .into_iter()
            .map(ArmedStagingCapture::arm)
            .collect();
        let armed_after = prepared.after_capture.map(ArmedStagingCapture::arm);

        // A newly completed stroke immediately supersedes any redo future.
        undo_history.clear_redo();
        self.pending_async.push_back(PendingAsyncUndoCapture {
            label: prepared.label,
            before_empty_keys: prepared.before_empty_keys,
            before_captures: armed_before,
            after_capture: armed_after,
            estimated_bytes,
            staging_bytes,
        });

        // Bound maximum simultaneous in-flight staging captures if caller fires rapid strokes without ticking.
        while self.pending_async.len() > MAX_INFLIGHT_ASYNC_UNDO {
            self.flush_oldest_blocking(device, undo_history, record_error);
        }
    }

    /// Non-blocking stroke-end CoW undo capture standalone convenience wrapper.
    pub(crate) fn enqueue_active_stroke_async(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        layer_tiles: Option<&SparseTileManager>,
        undo_history: &mut UndoHistory,
        record_error: &mut dyn FnMut(String),
    ) {
        if self.active_stroke.is_none() {
            return;
        }
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("cow_after_tile_capture"),
        });
        let prepared = self.encode_after_tiles_for_submit(device, &mut enc, layer_tiles);
        if let Some(prep) = prepared {
            if prep.after_capture.is_some() {
                queue.submit(Some(enc.finish()));
            }
            self.arm_and_enqueue_prepared(device, prep, undo_history, record_error);
        }
    }

    /// Non-blocking poll invoked each `tick_and_render`: finalizes any completed stroke-end CoW
    /// staging captures from the front of the FIFO ring into `undo_history`.
    pub(crate) fn poll_nonblocking(
        &mut self,
        device: &wgpu::Device,
        undo_history: &mut UndoHistory,
    ) {
        if self.pending_async.is_empty() {
            if self.active_stroke.is_none() {
                self.staging_ring.trim_idle();
            }
            return;
        }
        let _ = device.poll(wgpu::PollType::Poll);
        while self
            .pending_async
            .front()
            .is_some_and(PendingAsyncUndoCapture::is_ready)
        {
            if let Some(pending) = self.pending_async.pop_front() {
                self.finalize_mapped_capture(pending, undo_history);
            }
        }
        if self.active_stroke.is_none() && self.pending_async.is_empty() {
            self.staging_ring.trim_idle();
        }
    }

    fn flush_oldest_blocking(
        &mut self,
        device: &wgpu::Device,
        undo_history: &mut UndoHistory,
        record_error: &mut dyn FnMut(String),
    ) {
        let Some(pending) = self.pending_async.pop_front() else {
            return;
        };
        if !pending.is_ready() {
            if let Err(err) = device.poll(wgpu::PollType::wait_indefinitely()) {
                record_error(format!(
                    "device.poll failed while flushing oldest async undo capture: {err}"
                ));
                self.release_pending_buffers(pending);
                return;
            }
        }
        self.finalize_mapped_capture(pending, undo_history);
    }

    /// Synchronously flush ALL in-flight async stroke-end undo captures in FIFO order.
    pub(crate) fn flush_pending_blocking(
        &mut self,
        device: &wgpu::Device,
        undo_history: &mut UndoHistory,
        record_error: &mut dyn FnMut(String),
    ) {
        if self.pending_async.is_empty() {
            return;
        }
        let needs_poll = self.pending_async.iter().any(|p| !p.is_ready());
        if needs_poll {
            if let Err(err) = device.poll(wgpu::PollType::wait_indefinitely()) {
                record_error(format!(
                    "device.poll failed during async undo ring flush: {err}"
                ));
                while let Some(pending) = self.pending_async.pop_front() {
                    self.release_pending_buffers(pending);
                }
                return;
            }
        }
        while let Some(pending) = self.pending_async.pop_front() {
            self.finalize_mapped_capture(pending, undo_history);
        }
        if self.active_stroke.is_none() {
            self.staging_ring.trim_idle();
        }
    }

    fn release_pending_buffers(&mut self, pending: PendingAsyncUndoCapture) {
        for cap in pending.before_captures {
            cap.staging.unmap();
            self.staging_ring.release(cap.staging);
        }
        if let Some(cap) = pending.after_capture {
            cap.staging.unmap();
            self.staging_ring.release(cap.staging);
        }
    }

    fn finalize_mapped_capture(
        &mut self,
        pending: PendingAsyncUndoCapture,
        undo_history: &mut UndoHistory,
    ) {
        if pending.any_failed() || !pending.is_ready() {
            self.release_pending_buffers(pending);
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
                        .map(|raw| Arc::new(CompressedTilePayload::from_raw(raw)))
                        .unwrap_or_else(CompressedTilePayload::empty_arc);
                    let a_val = a_opt
                        .map(|raw| Arc::new(CompressedTilePayload::from_raw(raw)))
                        .unwrap_or_else(CompressedTilePayload::empty_arc);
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
                                            .map(|raw| {
                                                Arc::new(CompressedTilePayload::from_raw(raw))
                                            })
                                            .unwrap_or_else(CompressedTilePayload::empty_arc);
                                        let a_val = a_opt
                                            .map(|raw| {
                                                Arc::new(CompressedTilePayload::from_raw(raw))
                                            })
                                            .unwrap_or_else(CompressedTilePayload::empty_arc);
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
        self.release_pending_buffers(pending);

        if !trimmed_before.is_empty() {
            undo_history.push(UndoDelta {
                label,
                before_tiles: trimmed_before,
                after_tiles: trimmed_after,
                before_meta: None,
                after_meta: None,
            });
            self.finalized_count = self.finalized_count.saturating_add(1);
        }
    }
}
