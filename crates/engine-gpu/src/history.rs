//! Copy-on-Write (CoW) LZ4 compressed tile undo/redo history manager (ADR-0006 & Issue #12).
//!
//! Stores discrete artist actions (`pen_up`, instant dry, layer ops, support swaps, clear)
//! as LZ4-compressed sparse `64x64` tile deltas bounded by a configurable RAM ceiling
//! (`DEFAULT_UNDO_BUDGET_BYTES` = 1.5 GiB) with deterministic FIFO eviction that always
//! retains at least the newest undo step.

use std::collections::{BTreeMap, HashMap, VecDeque};
use std::sync::{Arc, Weak};

use crate::snapshot::{CompressedTilePayload, SnapshotChannel, TileChannelKey, UndoDelta};
use crate::EngineError;

/// Default RAM budget ceiling for CoW LZ4 tile history (1.5 GiB per ADR-0006).
pub const DEFAULT_UNDO_BUDGET_BYTES: usize = 1536 * 1024 * 1024;
/// Minimum guaranteed history depth target (≥ 50 discrete actions per Issue #12).
pub const MIN_UNDO_STEPS_TARGET: usize = 50;

/// Expected uncompressed byte size for one sparse tile of a given [`SnapshotChannel`].
pub const fn expected_raw_tile_bytes(channel: SnapshotChannel) -> usize {
    match channel {
        // 64x64 x 16 f16 lanes (8 R + 8 T) = 131,072 bytes
        SnapshotChannel::DryRt => 64 * 64 * 16 * 2,
        // 64x64 x RGBA16F or 2 x f32 water = 32,768 bytes
        SnapshotChannel::SettledBank(_)
        | SnapshotChannel::WetBank(_)
        | SnapshotChannel::FluidWaterF32 => 64 * 64 * 4 * 2,
        // 64x64 x RG16F = 16,384 bytes
        SnapshotChannel::Graphite | SnapshotChannel::FluidFull => 64 * 64 * 2 * 2,
        // 32x32 x RGBA16F = 8,192 bytes
        SnapshotChannel::FluidHalf => 32 * 32 * 4 * 2,
        // 64x64 x R8 masking-fluid reserve = 4,096 bytes (ADR-0009)
        SnapshotChannel::Mask => 64 * 64,
    }
}

/// Compress an optional raw sparse tile buffer into a [`CompressedTilePayload`] using LZ4.
///
/// `None` represents an unallocated/empty sparse tile and consumes zero compressed payload bytes.
pub fn compress_tile_delta(raw: Option<&[u8]>) -> CompressedTilePayload {
    match raw {
        None => CompressedTilePayload::empty(),
        Some(bytes) => CompressedTilePayload::from_raw(bytes),
    }
}

/// Decompress a [`CompressedTilePayload`] back into its exact raw byte buffer.
///
/// Returns `Ok(None)` for unallocated/empty tiles and `Err(EngineError::Io)` if the LZ4 payload
/// is corrupted or truncated.
pub fn decompress_tile_delta(
    payload: &CompressedTilePayload,
) -> Result<Option<Vec<u8>>, EngineError> {
    payload.decompress().map_err(EngineError::Io)
}

/// Decompress a [`CompressedTilePayload`] and validate its raw byte length matches `channel`.
pub fn decompress_tile_delta_checked(
    channel: SnapshotChannel,
    payload: &CompressedTilePayload,
) -> Result<Option<Vec<u8>>, EngineError> {
    let decompressed = decompress_tile_delta(payload)?;
    if let Some(ref raw) = decompressed {
        let expected = expected_raw_tile_bytes(channel);
        if raw.len() != expected {
            return Err(EngineError::Io(format!(
                "decompressed tile length mismatch for {channel:?}: expected {expected} bytes, got {}",
                raw.len()
            )));
        }
    }
    Ok(decompressed)
}

/// Build an [`UndoDelta`] from raw before/after sparse tile slices, compressing each tile with LZ4.
pub fn build_tile_undo_delta<S: Into<String>>(
    label: S,
    before_raw: &[(TileChannelKey, Option<&[u8]>)],
    after_raw: &[(TileChannelKey, Option<&[u8]>)],
) -> UndoDelta {
    let mut before_tiles = BTreeMap::new();
    for &(key, raw) in before_raw {
        let payload = match raw {
            None => CompressedTilePayload::empty_arc(),
            Some(bytes) => Arc::new(CompressedTilePayload::from_raw(bytes)),
        };
        before_tiles.insert(key, payload);
    }
    let mut after_tiles = BTreeMap::new();
    for &(key, raw) in after_raw {
        let payload = match raw {
            None => CompressedTilePayload::empty_arc(),
            Some(bytes) => Arc::new(CompressedTilePayload::from_raw(bytes)),
        };
        after_tiles.insert(key, payload);
    }
    UndoDelta {
        label: label.into(),
        before_tiles,
        after_tiles,
        before_meta: None,
        after_meta: None,
    }
}

/// Coalesced memory and stack-depth statistics for [`UndoHistory`].
#[derive(Copy, Clone, Debug, Default, PartialEq, Eq)]
pub struct UndoMemoryStats {
    /// Number of discrete actions currently available on the undo stack.
    pub undo_steps: usize,
    /// Number of discrete actions currently available on the redo stack.
    pub redo_steps: usize,
    /// Estimated RAM consumed by all undo-stack entries (bytes).
    pub undo_bytes: u64,
    /// Estimated RAM consumed by all redo-stack entries (bytes).
    pub redo_bytes: u64,
    /// Total estimated RAM across both undo and redo stacks (bytes).
    pub total_bytes: u64,
    /// Configured RAM budget ceiling (bytes).
    pub budget_bytes: u64,
    /// Total count of non-empty LZ4 tile payloads held across undo and redo stacks.
    pub compressed_tile_count: usize,
    /// Cumulative number of oldest undo entries evicted by FIFO budget enforcement.
    pub evicted_steps: u64,
}

impl UndoMemoryStats {
    /// Fraction of the configured RAM budget currently occupied (`0.0..=1.0+`).
    pub fn utilization_ratio(&self) -> f32 {
        if self.budget_bytes == 0 {
            0.0
        } else {
            self.total_bytes as f32 / self.budget_bytes as f32
        }
    }
}

fn delta_non_empty_tile_count(delta: &UndoDelta) -> usize {
    let before = delta
        .before_tiles
        .values()
        .filter(|p| p.lz4_bytes.is_some())
        .count();
    let after = delta
        .after_tiles
        .values()
        .filter(|p| p.lz4_bytes.is_some())
        .count();
    before + after
}

/// Discrete action CoW LZ4 undo/redo stack.
#[derive(Debug)]
pub struct UndoHistory {
    undo_stack: VecDeque<UndoDelta>,
    redo_stack: Vec<UndoDelta>,
    /// Weak index of the most recent compressed payload per `(layer_id, tile_idx, channel)`
    /// so overlapping strokes (`before[k+1] == after[k]`) share the same `Arc` instead of
    /// retaining two identical LZ4 buffers in RAM.
    latest_tile_arcs: HashMap<TileChannelKey, Weak<CompressedTilePayload>>,
    budget_bytes: usize,
    undo_bytes: usize,
    redo_bytes: usize,
    compressed_tile_count: usize,
    evicted_steps: u64,
}

impl Default for UndoHistory {
    fn default() -> Self {
        Self::new(DEFAULT_UNDO_BUDGET_BYTES)
    }
}

impl UndoHistory {
    pub fn new(budget_bytes: usize) -> Self {
        Self {
            undo_stack: VecDeque::new(),
            redo_stack: Vec::new(),
            latest_tile_arcs: HashMap::new(),
            budget_bytes: budget_bytes.max(1),
            undo_bytes: 0,
            redo_bytes: 0,
            compressed_tile_count: 0,
            evicted_steps: 0,
        }
    }

    /// Borrow undo steps from newest to oldest without cloning (used by zero-copy timelapse replay).
    pub fn undo_steps_rev(&self) -> impl Iterator<Item = &UndoDelta> {
        self.undo_stack.iter().rev()
    }

    /// Clone of the undo stack, oldest step first.
    pub fn cloned_undo_steps(&self) -> Vec<UndoDelta> {
        self.undo_stack.iter().cloned().collect()
    }

    /// Build an unbounded history holding `steps` (oldest first) as its undo stack.
    pub fn from_undo_steps(steps: Vec<UndoDelta>) -> Self {
        let mut history = Self::new(usize::MAX);
        for step in steps {
            history.push(step);
        }
        history
    }

    fn deduplicate_and_index_delta(&mut self, delta: &mut UndoDelta) {
        for (key, payload) in &mut delta.before_tiles {
            if payload.lz4_bytes.is_none() {
                *payload = CompressedTilePayload::empty_arc();
                continue;
            }
            if let Some(existing) = self.latest_tile_arcs.get(key).and_then(Weak::upgrade) {
                if *existing == **payload {
                    *payload = existing;
                }
            }
        }
        for (&key, payload) in &mut delta.after_tiles {
            if payload.lz4_bytes.is_none() {
                *payload = CompressedTilePayload::empty_arc();
                continue;
            }
            if let Some(existing) = self.latest_tile_arcs.get(&key).and_then(Weak::upgrade) {
                if *existing == **payload {
                    *payload = existing;
                    continue;
                }
            }
            self.latest_tile_arcs.insert(key, Arc::downgrade(payload));
        }
        // Periodically prune dead weak refs if map grows large.
        if self.latest_tile_arcs.len() > 8192 {
            self.latest_tile_arcs.retain(|_, w| w.strong_count() > 0);
        }
    }

    pub fn push(&mut self, mut delta: UndoDelta) {
        self.clear_redo();
        self.deduplicate_and_index_delta(&mut delta);
        let bytes = delta.estimated_bytes();
        let tiles = delta_non_empty_tile_count(&delta);
        self.undo_stack.push_back(delta);
        self.undo_bytes = self.undo_bytes.saturating_add(bytes);
        self.compressed_tile_count = self.compressed_tile_count.saturating_add(tiles);
        self.enforce_budget();
    }

    pub fn pop_undo(&mut self) -> Option<UndoDelta> {
        let delta = self.undo_stack.pop_back()?;
        self.undo_bytes = self.undo_bytes.saturating_sub(delta.estimated_bytes());
        self.compressed_tile_count = self
            .compressed_tile_count
            .saturating_sub(delta_non_empty_tile_count(&delta));
        Some(delta)
    }

    pub fn push_redo(&mut self, delta: UndoDelta) {
        let bytes = delta.estimated_bytes();
        let tiles = delta_non_empty_tile_count(&delta);
        self.redo_bytes = self.redo_bytes.saturating_add(bytes);
        self.compressed_tile_count = self.compressed_tile_count.saturating_add(tiles);
        self.redo_stack.push(delta);
    }

    pub fn pop_redo(&mut self) -> Option<UndoDelta> {
        let delta = self.redo_stack.pop()?;
        self.redo_bytes = self.redo_bytes.saturating_sub(delta.estimated_bytes());
        self.compressed_tile_count = self
            .compressed_tile_count
            .saturating_sub(delta_non_empty_tile_count(&delta));
        Some(delta)
    }

    pub fn push_undo_without_clearing_redo(&mut self, delta: UndoDelta) {
        let bytes = delta.estimated_bytes();
        let tiles = delta_non_empty_tile_count(&delta);
        self.undo_bytes = self.undo_bytes.saturating_add(bytes);
        self.compressed_tile_count = self.compressed_tile_count.saturating_add(tiles);
        self.undo_stack.push_back(delta);
        self.enforce_budget();
    }

    pub fn clear(&mut self) {
        self.undo_stack.clear();
        self.redo_stack.clear();
        self.latest_tile_arcs.clear();
        self.undo_bytes = 0;
        self.redo_bytes = 0;
        self.compressed_tile_count = 0;
        self.evicted_steps = 0;
    }

    pub fn clear_redo(&mut self) {
        for delta in self.redo_stack.drain(..) {
            self.compressed_tile_count = self
                .compressed_tile_count
                .saturating_sub(delta_non_empty_tile_count(&delta));
        }
        self.redo_bytes = 0;
    }

    pub fn can_undo(&self) -> bool {
        !self.undo_stack.is_empty()
    }

    pub fn can_redo(&self) -> bool {
        !self.redo_stack.is_empty()
    }

    pub fn undo_len(&self) -> usize {
        self.undo_stack.len()
    }

    pub fn redo_len(&self) -> usize {
        self.redo_stack.len()
    }

    pub fn total_bytes(&self) -> u64 {
        self.undo_bytes.saturating_add(self.redo_bytes) as u64
    }

    pub fn budget_bytes(&self) -> usize {
        self.budget_bytes
    }

    /// Inspect the human-readable label of the next action to be undone (`⌘Z`), if any.
    /// `true` when nothing can be redone (no redo branch would be lost by amending the top step).
    pub fn redo_is_empty(&self) -> bool {
        self.redo_stack.is_empty()
    }

    /// Replace the `after_meta` of the most recent undo step (coalescing a continuous gesture such
    /// as an opacity slider drag into one step). Returns `false` if the history is empty.
    pub fn amend_top_after_meta(
        &mut self,
        after_meta: crate::snapshot::StructuralStateSnapshot,
    ) -> bool {
        let Some(top) = self.undo_stack.back_mut() else {
            return false;
        };
        let old_bytes = top.estimated_bytes();
        top.after_meta = Some(after_meta);
        let new_bytes = top.estimated_bytes();
        self.undo_bytes = self
            .undo_bytes
            .saturating_sub(old_bytes)
            .saturating_add(new_bytes);
        true
    }

    pub fn peek_undo_label(&self) -> Option<&str> {
        self.undo_stack.back().map(|d| d.label.as_str())
    }

    /// Inspect the human-readable label of the next action to be redone (`⇧⌘Z`), if any.
    pub fn peek_redo_label(&self) -> Option<&str> {
        self.redo_stack.last().map(|d| d.label.as_str())
    }

    /// Update the RAM budget ceiling (bytes) and immediately enforce FIFO eviction on oldest undo steps.
    ///
    /// Always preserves at least the newest undo step if the undo stack is non-empty.
    pub fn set_budget_bytes(&mut self, budget_bytes: usize) {
        self.budget_bytes = budget_bytes.max(1);
        self.enforce_budget();
    }

    /// Return coalesced memory and depth metrics across both undo and redo stacks.
    pub fn memory_stats(&self) -> UndoMemoryStats {
        let total = self.undo_bytes.saturating_add(self.redo_bytes) as u64;
        UndoMemoryStats {
            undo_steps: self.undo_stack.len(),
            redo_steps: self.redo_stack.len(),
            undo_bytes: self.undo_bytes as u64,
            redo_bytes: self.redo_bytes as u64,
            total_bytes: total,
            budget_bytes: self.budget_bytes as u64,
            compressed_tile_count: self.compressed_tile_count,
            evicted_steps: self.evicted_steps,
        }
    }

    /// Total number of oldest undo entries evicted due to budget enforcement since creation or `clear`.
    pub fn evicted_steps(&self) -> u64 {
        self.evicted_steps
    }

    /// Convenience associated wrapper around [`compress_tile_delta`].
    pub fn compress_tile_delta(raw: Option<&[u8]>) -> CompressedTilePayload {
        compress_tile_delta(raw)
    }

    /// Convenience associated wrapper around [`decompress_tile_delta`].
    pub fn decompress_tile_delta(
        payload: &CompressedTilePayload,
    ) -> Result<Option<Vec<u8>>, EngineError> {
        decompress_tile_delta(payload)
    }

    fn enforce_budget(&mut self) {
        while self.undo_bytes.saturating_add(self.redo_bytes) > self.budget_bytes
            && self.undo_stack.len() > 1
        {
            if let Some(oldest) = self.undo_stack.pop_front() {
                self.undo_bytes = self.undo_bytes.saturating_sub(oldest.estimated_bytes());
                self.compressed_tile_count = self
                    .compressed_tile_count
                    .saturating_sub(delta_non_empty_tile_count(&oldest));
                self.evicted_steps = self.evicted_steps.saturating_add(1);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Synthesize a realistic sparse `64x64` (or `32x32`) tile with mostly blank canvas
    /// and a localized brush dab pattern so LZ4 compression behavior mirrors real painting.
    fn make_sparse_tile(channel: SnapshotChannel, seed: u32) -> Vec<u8> {
        let len = expected_raw_tile_bytes(channel);
        let mut buf = vec![0u8; len];
        // Populate a localized active dab (~12% of the tile) with deterministic non-zero f16-like bytes.
        let active_start = ((seed as usize * 97) % (len / 2)) & !7;
        let active_len = (len / 8).min(len - active_start);
        for (i, byte) in buf[active_start..active_start + active_len]
            .iter_mut()
            .enumerate()
        {
            let v = seed
                .wrapping_mul(1_664_525)
                .wrapping_add((i as u32).wrapping_mul(1_013_904_223));
            *byte = ((v >> 16) & 0xFF) as u8;
        }
        buf
    }

    fn make_stroke_delta(step: u32, layer_id: u64) -> UndoDelta {
        let wet_raw = make_sparse_tile(SnapshotChannel::FluidFull, step);
        let bank_raw = make_sparse_tile(SnapshotChannel::WetBank(0), step + 100);
        let dry_raw = make_sparse_tile(SnapshotChannel::DryRt, step + 200);
        let graphite_raw = make_sparse_tile(SnapshotChannel::Graphite, step + 300);

        let k_wet = TileChannelKey {
            layer_id,
            tile_idx: step,
            channel: SnapshotChannel::FluidFull,
        };
        let k_bank = TileChannelKey {
            layer_id,
            tile_idx: step,
            channel: SnapshotChannel::WetBank(0),
        };
        let k_dry = TileChannelKey {
            layer_id,
            tile_idx: step,
            channel: SnapshotChannel::DryRt,
        };
        let k_graph = TileChannelKey {
            layer_id,
            tile_idx: step,
            channel: SnapshotChannel::Graphite,
        };

        build_tile_undo_delta(
            format!("Stroke {step}"),
            &[
                (k_wet, None),
                (k_bank, None),
                (k_dry, None),
                (k_graph, None),
            ],
            &[
                (k_wet, Some(&wet_raw)),
                (k_bank, Some(&bank_raw)),
                (k_dry, Some(&dry_raw)),
                (k_graph, Some(&graphite_raw)),
            ],
        )
    }

    #[test]
    fn push_undo_redo_and_new_action_clears_redo_stack() {
        let mut history = UndoHistory::default();
        assert!(!history.can_undo());
        assert!(!history.can_redo());
        assert_eq!(history.peek_undo_label(), None);
        assert_eq!(history.peek_redo_label(), None);
        assert_eq!(history.total_bytes(), 0);
        assert_eq!(history.budget_bytes(), DEFAULT_UNDO_BUDGET_BYTES);

        history.push(make_stroke_delta(1, 1));
        history.push(make_stroke_delta(2, 1));
        history.push(make_stroke_delta(3, 1));

        assert!(history.can_undo());
        assert!(!history.can_redo());
        assert_eq!(history.undo_len(), 3);
        assert_eq!(history.redo_len(), 0);
        assert_eq!(history.peek_undo_label(), Some("Stroke 3"));

        let stats_full = history.memory_stats();
        assert_eq!(stats_full.undo_steps, 3);
        assert_eq!(stats_full.redo_steps, 0);
        assert_eq!(stats_full.total_bytes, stats_full.undo_bytes);
        assert_eq!(stats_full.compressed_tile_count, 12);

        // Undo two actions into redo stack.
        let d3 = history.pop_undo().expect("undo 3");
        assert_eq!(d3.label, "Stroke 3");
        history.push_redo(d3);

        let d2 = history.pop_undo().expect("undo 2");
        assert_eq!(d2.label, "Stroke 2");
        history.push_redo(d2);

        assert_eq!(history.undo_len(), 1);
        assert_eq!(history.redo_len(), 2);
        assert_eq!(history.peek_undo_label(), Some("Stroke 1"));
        assert_eq!(history.peek_redo_label(), Some("Stroke 2"));
        assert_eq!(history.total_bytes(), stats_full.total_bytes);

        // Redo one action back onto undo stack without clearing remaining redo.
        let r2 = history.pop_redo().expect("redo 2");
        assert_eq!(r2.label, "Stroke 2");
        history.push_undo_without_clearing_redo(r2);

        assert_eq!(history.undo_len(), 2);
        assert_eq!(history.redo_len(), 1);
        assert_eq!(history.peek_undo_label(), Some("Stroke 2"));
        assert_eq!(history.peek_redo_label(), Some("Stroke 3"));

        // Pushing a brand new action must clear the redo stack and reclaim its bytes.
        let before_branch_undo_bytes = history.memory_stats().undo_bytes;
        let d4 = make_stroke_delta(4, 1);
        let d4_bytes = d4.estimated_bytes() as u64;
        history.push(d4);

        assert!(!history.can_redo());
        assert_eq!(history.redo_len(), 0);
        assert_eq!(history.peek_redo_label(), None);
        assert_eq!(history.undo_len(), 3);
        assert_eq!(history.peek_undo_label(), Some("Stroke 4"));
        assert_eq!(history.total_bytes(), before_branch_undo_bytes + d4_bytes);
        assert_eq!(history.memory_stats().redo_bytes, 0);

        history.clear();
        assert!(!history.can_undo());
        assert!(!history.can_redo());
        assert_eq!(history.total_bytes(), 0);
        assert_eq!(history.memory_stats().compressed_tile_count, 0);
    }

    #[test]
    fn fifo_budget_eviction_caps_ram_and_preserves_newest_steps() {
        // Measure exact size of one stroke delta to construct a deterministic 5-step budget.
        let sample = make_stroke_delta(0, 1);
        let single_bytes = sample.estimated_bytes();
        let budget = single_bytes * 5 + 512;

        let mut history = UndoHistory::new(budget);
        for step in 1..=20 {
            history.push(make_stroke_delta(step, 1));
            assert!(
                history.total_bytes() <= budget as u64 || history.undo_len() == 1,
                "total_bytes={} exceeded budget={} with len={}",
                history.total_bytes(),
                budget,
                history.undo_len()
            );
        }

        // Oldest entries evicted FIFO; newest entries retained in order.
        assert!(history.undo_len() >= 4 && history.undo_len() <= 5);
        assert!(history.evicted_steps() >= 15);
        assert_eq!(history.peek_undo_label(), Some("Stroke 20"));

        // Verify labels pop in strict reverse chronological order (20, 19, 18, ...).
        let retained_count = history.undo_len();
        for offset in 0..retained_count {
            let expected = format!("Stroke {}", 20 - offset);
            let popped = history.pop_undo().expect("retained delta");
            assert_eq!(popped.label, expected);
        }
        assert_eq!(history.total_bytes(), 0);

        // Lowering budget below a single entry's size still preserves at least the newest entry.
        history.push(make_stroke_delta(101, 1));
        history.push(make_stroke_delta(102, 1));
        history.push(make_stroke_delta(103, 1));
        history.set_budget_bytes(16);
        assert_eq!(history.budget_bytes(), 16);
        assert_eq!(history.undo_len(), 1);
        assert_eq!(history.peek_undo_label(), Some("Stroke 103"));
        assert!(history.memory_stats().utilization_ratio() > 1.0);
    }

    #[test]
    fn supports_over_50_discrete_steps_under_default_budget() {
        let mut history = UndoHistory::default();
        for step in 0..(MIN_UNDO_STEPS_TARGET as u32 + 15) {
            history.push(make_stroke_delta(step, 1));
        }
        assert_eq!(history.undo_len(), MIN_UNDO_STEPS_TARGET + 15);
        assert_eq!(history.evicted_steps(), 0);
        assert!(history.total_bytes() < DEFAULT_UNDO_BUDGET_BYTES as u64);
        let stats = history.memory_stats();
        assert_eq!(stats.undo_steps, MIN_UNDO_STEPS_TARGET + 15);
        assert!(stats.utilization_ratio() < 0.05);
    }

    #[test]
    fn lz4_compression_ratio_and_bit_exact_roundtrip_all_channels() {
        let channels = [
            SnapshotChannel::DryRt,
            SnapshotChannel::SettledBank(0),
            SnapshotChannel::SettledBank(3),
            SnapshotChannel::Graphite,
            SnapshotChannel::FluidHalf,
            SnapshotChannel::FluidFull,
            SnapshotChannel::WetBank(0),
            SnapshotChannel::WetBank(2),
        ];

        for (idx, channel) in channels.into_iter().enumerate() {
            let raw = make_sparse_tile(channel, idx as u32 + 7);
            let compressed = UndoHistory::compress_tile_delta(Some(&raw));
            let comp_len = compressed.memory_bytes();

            // Sparse 64x64 / 32x32 tiles with ~12% active footprint must compress dramatically (> 4x).
            assert!(
                comp_len * 4 < raw.len(),
                "{channel:?} compressed poorly: raw={}, compressed={comp_len}",
                raw.len()
            );

            let restored = UndoHistory::decompress_tile_delta(&compressed)
                .expect("decompress ok")
                .expect("non-empty payload");
            assert_eq!(restored, raw, "bit-exact roundtrip failed for {channel:?}");

            let checked = decompress_tile_delta_checked(channel, &compressed)
                .expect("checked decompress ok")
                .expect("non-empty payload");
            assert_eq!(checked.len(), expected_raw_tile_bytes(channel));
        }

        // Empty / unallocated tile payload round-trips cleanly with zero memory overhead.
        let empty = UndoHistory::compress_tile_delta(None);
        assert_eq!(empty.memory_bytes(), 0);
        assert_eq!(
            UndoHistory::decompress_tile_delta(&empty).expect("empty ok"),
            None
        );
        assert_eq!(
            decompress_tile_delta_checked(SnapshotChannel::DryRt, &empty).expect("empty checked"),
            None
        );

        // Corrupted LZ4 bytes return a clean EngineError::Io instead of panicking.
        let bad = CompressedTilePayload {
            lz4_bytes: Some(vec![0xFF, 0xFF, 0xFF, 0xFF, 0x01, 0x02]),
        };
        assert!(UndoHistory::decompress_tile_delta(&bad).is_err());

        // Length mismatch caught by checked helper.
        let short_raw = vec![42u8; 64];
        let short_comp = compress_tile_delta(Some(&short_raw));
        assert!(decompress_tile_delta_checked(SnapshotChannel::Graphite, &short_comp).is_err());
    }
}
