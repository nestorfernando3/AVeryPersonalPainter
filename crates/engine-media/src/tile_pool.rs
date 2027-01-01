//! Multi-slab sparse `64x64` storage tile pools (`Storage Buffers`, packed `f16`)
//! with independent lazy allocation per channel family, 4 lazy pigment slot banks
//! (16 active pigments), sparse insoluble graphite `RG16F`, and batched GPU<->CPU
//! tile staging for CoW LZ4 Undo/Redo and `.avpp` persistence (ADR-0004/0005/0006).

use bytemuck::{Pod, Zeroable};
use engine_core::{HALF_TILE_SIZE, MAX_PIGMENT_SLOTS, MAX_SLOT_BANKS, TILE_SIZE};
use half::f16;

use crate::{tile_grid_dims, TileChannelFamily, TileCoord};

/// Compact inline bitset for sparse tile indices (`0..4096`, 512 bytes, zero heap allocation).
/// Iterating set bits yields tile indices in strictly ascending order with no sorting required.
#[derive(Clone, Debug)]
pub(crate) struct TileBitset {
    words: [u64; 64],
    count: u32,
}

impl Default for TileBitset {
    fn default() -> Self {
        Self::new()
    }
}

impl TileBitset {
    #[inline]
    pub const fn new() -> Self {
        Self {
            words: [0u64; 64],
            count: 0,
        }
    }

    #[inline]
    pub fn clear(&mut self) {
        if self.count != 0 {
            self.words = [0u64; 64];
            self.count = 0;
        }
    }

    #[inline]
    pub const fn is_empty(&self) -> bool {
        self.count == 0
    }

    #[inline]
    pub const fn len(&self) -> usize {
        self.count as usize
    }

    #[inline]
    pub fn contains(&self, idx: u32) -> bool {
        let w = (idx as usize) >> 6;
        if w >= self.words.len() {
            return false;
        }
        ((self.words[w] >> (idx & 63)) & 1) != 0
    }

    #[inline]
    pub fn insert(&mut self, idx: u32) -> bool {
        let w = (idx as usize) >> 6;
        if w >= self.words.len() {
            return false;
        }
        let bit = 1u64 << (idx & 63);
        let prev = self.words[w];
        if (prev & bit) != 0 {
            return false;
        }
        self.words[w] = prev | bit;
        self.count += 1;
        true
    }

    #[inline]
    pub fn remove(&mut self, idx: u32) -> bool {
        let w = (idx as usize) >> 6;
        if w >= self.words.len() {
            return false;
        }
        let bit = 1u64 << (idx & 63);
        let prev = self.words[w];
        if (prev & bit) == 0 {
            return false;
        }
        self.words[w] = prev & !bit;
        self.count -= 1;
        true
    }

    #[inline]
    pub fn fill_range(&mut self, total: u32) {
        let clamped = total.min((self.words.len() * 64) as u32);
        let full_words = (clamped as usize) >> 6;
        let rem_bits = clamped & 63;
        for w in &mut self.words[..full_words] {
            *w = u64::MAX;
        }
        if rem_bits != 0 {
            self.words[full_words] = (1u64 << rem_bits) - 1;
            for w in &mut self.words[full_words + 1..] {
                *w = 0;
            }
        } else {
            for w in &mut self.words[full_words..] {
                *w = 0;
            }
        }
        self.count = clamped;
    }

    #[inline]
    pub fn drain_each<F: FnMut(u32)>(&mut self, mut f: F) {
        if self.count == 0 {
            return;
        }
        for (w_idx, slot) in self.words.iter_mut().enumerate() {
            let mut word = *slot;
            if word == 0 {
                continue;
            }
            *slot = 0;
            let base = (w_idx as u32) << 6;
            while word != 0 {
                let tz = word.trailing_zeros();
                f(base + tz);
                word &= word - 1;
            }
        }
        self.count = 0;
    }
}

/// Sentinel value indicating an unallocated tile channel slot.
pub const UNALLOCATED_SLOT: u32 = 0xFFFF_FFFF;

/// Maximum storage buffer slab size (128 MiB per ADR-0005).
pub const MAX_SLAB_BYTES: u64 = 128 * 1024 * 1024;

/// Maximum number of `DryRt` slabs (`4 * 1024 = 4096` tiles = full 4K canvas).
pub const MAX_DRY_RT_SLABS: usize = 4;

/// Tile flag bits stored in [`GpuTileEntry::flags`].
pub const TILE_FLAG_ACTIVE_WET: u32 = 1 << 0;
pub const TILE_FLAG_DIRTY_COMPOSITE: u32 = 1 << 1;
pub const TILE_FLAG_HAS_DRY_PAINT: u32 = 1 << 2;
pub const TILE_FLAG_DRY_RT_NEEDS_INIT: u32 = 1 << 3;
pub const TILE_FLAG_HAS_GRAPHITE: u32 = 1 << 4;
/// Tile holds a live masking-fluid (`R8`) reserve channel (ADR-0009).
pub const TILE_FLAG_HAS_MASK: u32 = 1 << 5;

/// Packed bytes per tile for each channel family.
pub const FLUID_HALF_TILE_BYTES: u64 = (HALF_TILE_SIZE as u64) * (HALF_TILE_SIZE as u64) * 8; // 8 KiB
/// Compact full-res fluid aux channel (`RG16F`: `[wet_m, evap_e]`, 16 KiB/tile).
pub const FLUID_FULL_TILE_BYTES: u64 = (TILE_SIZE as u64) * (TILE_SIZE as u64) * 4; // 16 KiB
/// Legacy pre-Wave-2 `RGBA16F` `FluidFull` tile size (32 KiB/tile) for `.avpp` backward compatibility.
pub const LEGACY_FLUID_FULL_TILE_BYTES: u64 = (TILE_SIZE as u64) * (TILE_SIZE as u64) * 8; // 32 KiB
/// Authoritative full-precision `2 x f32` (`[free_w, cap_w]`) slab tile bytes (32 KiB/tile, <= 128 MiB at 4K).
pub const FLUID_WATER_F32_TILE_BYTES: u64 = (TILE_SIZE as u64) * (TILE_SIZE as u64) * 8; // 32 KiB
pub const CONC_BANK_TILE_BYTES: u64 = (TILE_SIZE as u64) * (TILE_SIZE as u64) * 8; // 32 KiB
pub const DRY_RT_TILE_BYTES: u64 = (TILE_SIZE as u64) * (TILE_SIZE as u64) * 32; // 128 KiB
pub const GRAPHITE_TILE_BYTES: u64 = (TILE_SIZE as u64) * (TILE_SIZE as u64) * 4; // 16 KiB
/// Masking-fluid reserve: one `u8` coverage per pixel, packed 4 per `u32` (ADR-0009).
pub const MASK_TILE_BYTES: u64 = (TILE_SIZE as u64) * (TILE_SIZE as u64); // 4 KiB

/// Maximum tiles per `DryRt` slab (`1024 * 128 KiB = 128 MiB`).
pub const MAX_TILES_PER_DRY_SLAB: u32 = (MAX_SLAB_BYTES / DRY_RT_TILE_BYTES) as u32;

/// Total `DryRt` tile capacity across all slabs (`4 * 1024 = 4096` tiles = full 4K canvas).
pub const MAX_DRY_RT_CAPACITY_TILES: u32 = (MAX_DRY_RT_SLABS as u32) * MAX_TILES_PER_DRY_SLAB;

/// Maximum tiles per 32 KiB slab (`4096 * 32 KiB = 128 MiB`).
pub const MAX_TILES_PER_32K_SLAB: u32 = (MAX_SLAB_BYTES / CONC_BANK_TILE_BYTES) as u32;

/// Maximum tiles per 16 KiB graphite slab (`4096 * 16 KiB = 64 MiB`).
pub const MAX_TILES_PER_16K_SLAB: u32 = 4096;

/// Maximum tiles per 8 KiB slab (`4096 * 8 KiB = 32 MiB`, bounded by 4K tile count).
pub const MAX_TILES_PER_8K_SLAB: u32 = 4096;

/// Maximum tiles per 4 KiB mask slab (`4096 * 4 KiB = 16 MiB`, covers every canvas preset).
pub const MAX_TILES_PER_MASK_SLAB: u32 = 4096;

/// Compile-time dimensions mirror for [`engine_core::CanvasSizePreset`].
/// Exhaustive match ensures adding any larger canvas preset fails compilation unless
/// slab capacities are updated to accommodate it.
const fn canvas_preset_dims_const(preset: engine_core::CanvasSizePreset) -> (u32, u32) {
    match preset {
        engine_core::CanvasSizePreset::Canvas2K => (2048, 2048),
        engine_core::CanvasSizePreset::Canvas4K => (4096, 4096),
        engine_core::CanvasSizePreset::CanvasA4Portrait => (2048, 2880),
        engine_core::CanvasSizePreset::CanvasA4Landscape => (2880, 2048),
        engine_core::CanvasSizePreset::Canvas3x2Landscape => (3072, 2048),
        engine_core::CanvasSizePreset::CanvasA4Portrait300 => (2496, 3520),
        engine_core::CanvasSizePreset::CanvasA4Landscape300 => (3520, 2496),
        engine_core::CanvasSizePreset::Custom { width, height } => (width, height),
    }
}

const _: () = assert!(MAX_DRY_RT_CAPACITY_TILES == engine_core::CUSTOM_CANVAS_MAX_TILES);

const fn canvas_preset_tile_count_const(preset: engine_core::CanvasSizePreset) -> u32 {
    let (w, h) = canvas_preset_dims_const(preset);
    w.div_ceil(TILE_SIZE) * h.div_ceil(TILE_SIZE)
}

const ALL_CANVAS_PRESETS: [engine_core::CanvasSizePreset; 7] = [
    engine_core::CanvasSizePreset::Canvas2K,
    engine_core::CanvasSizePreset::Canvas4K,
    engine_core::CanvasSizePreset::CanvasA4Portrait,
    engine_core::CanvasSizePreset::CanvasA4Landscape,
    engine_core::CanvasSizePreset::Canvas3x2Landscape,
    engine_core::CanvasSizePreset::CanvasA4Portrait300,
    engine_core::CanvasSizePreset::CanvasA4Landscape300,
];

const _: () = {
    let mut i = 0;
    while i < ALL_CANVAS_PRESETS.len() {
        let tiles = canvas_preset_tile_count_const(ALL_CANVAS_PRESETS[i]);
        assert!(tiles <= MAX_DRY_RT_CAPACITY_TILES);
        assert!(tiles <= MAX_TILES_PER_32K_SLAB);
        assert!(tiles <= MAX_TILES_PER_16K_SLAB);
        assert!(tiles <= MAX_TILES_PER_8K_SLAB);
        assert!(tiles <= MAX_TILES_PER_MASK_SLAB);
        i += 1;
    }
};

/// Channel kind for GPU<->CPU tile byte staging (mirrors `engine_gpu::snapshot::SnapshotChannel`).
#[derive(Copy, Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum TileChannelKind {
    DryRt,
    SettledBank(u8),
    Graphite,
    FluidHalf,
    /// Compact `RG16F` `(wet_m, evap_e)` (16 KiB per tile).
    FluidFull,
    WetBank(u8),
    /// Masking-fluid reserve coverage (`R8`, 4 KiB per tile).
    Mask,
    /// Authoritative `2 x f32` `(free_w, cap_w)` water slab (32 KiB per tile, lockstep with `FluidFull`).
    FluidWaterF32,
}

impl TileChannelKind {
    pub fn raw_byte_len(self) -> usize {
        match self {
            Self::DryRt => DRY_RT_TILE_BYTES as usize,
            Self::SettledBank(_) | Self::WetBank(_) => CONC_BANK_TILE_BYTES as usize,
            Self::Graphite => GRAPHITE_TILE_BYTES as usize,
            Self::FluidHalf => FLUID_HALF_TILE_BYTES as usize,
            Self::FluidFull => FLUID_FULL_TILE_BYTES as usize,
            Self::FluidWaterF32 => FLUID_WATER_F32_TILE_BYTES as usize,
            Self::Mask => MASK_TILE_BYTES as usize,
        }
    }
}

#[derive(Default)]
struct ChannelRestoreCounts {
    dry_rt: u32,
    graphite: u32,
    mask: u32,
    fluid_half: u32,
    fluid_full: u32,
    wet: [u32; MAX_SLOT_BANKS],
    settled: [u32; MAX_SLOT_BANKS],
}

impl ChannelRestoreCounts {
    fn add(&mut self, ch: TileChannelKind) {
        match ch {
            TileChannelKind::DryRt => self.dry_rt += 1,
            TileChannelKind::Graphite => self.graphite += 1,
            TileChannelKind::Mask => self.mask += 1,
            TileChannelKind::FluidHalf => self.fluid_half += 1,
            TileChannelKind::FluidFull | TileChannelKind::FluidWaterF32 => self.fluid_full += 1,
            TileChannelKind::WetBank(b) if (b as usize) < MAX_SLOT_BANKS => {
                self.wet[b as usize] += 1;
            }
            TileChannelKind::SettledBank(b) if (b as usize) < MAX_SLOT_BANKS => {
                self.settled[b as usize] += 1;
            }
            _ => {}
        }
    }
}

/// GPU-resident tile indirection table entry (`64` bytes, 16-byte aligned).
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Pod, Zeroable)]
pub struct GpuTileEntry {
    pub fluid_half_slot: u32,
    pub fluid_full_slot: u32,
    /// Packed `(slab_idx << 24) | local_slot`, or [`UNALLOCATED_SLOT`].
    pub dry_rt_slot: u32,
    pub graphite_slot: u32,
    /// Lazy wet pigment concentration slots across banks `0..4` (`16` active pigment slots).
    pub wet_conc_slots: [u32; MAX_SLOT_BANKS],
    /// Lazy settled liftable pigment slots across banks `0..4` (`16` active pigment slots).
    pub settled_slots: [u32; MAX_SLOT_BANKS],
    pub flags: u32,
    /// Masking-fluid reserve slot (`R8` packed, ADR-0009), or [`UNALLOCATED_SLOT`].
    pub mask_slot: u32,
    pub _pad1: u32,
    pub _pad2: u32,
}

const _: () = assert!(core::mem::size_of::<GpuTileEntry>() == 64);

impl Default for GpuTileEntry {
    fn default() -> Self {
        Self {
            fluid_half_slot: UNALLOCATED_SLOT,
            fluid_full_slot: UNALLOCATED_SLOT,
            dry_rt_slot: UNALLOCATED_SLOT,
            graphite_slot: UNALLOCATED_SLOT,
            wet_conc_slots: [UNALLOCATED_SLOT; MAX_SLOT_BANKS],
            settled_slots: [UNALLOCATED_SLOT; MAX_SLOT_BANKS],
            flags: 0,
            mask_slot: UNALLOCATED_SLOT,
            _pad1: 0,
            _pad2: 0,
        }
    }
}

/// Single-pixel physical state read back from GPU for exact wet sampling and NNLS dry matching.
#[derive(Clone, Debug, Default)]
pub struct PixelPhysicalReadback {
    pub free_water: f32,
    pub cap_water: f32,
    pub wet_conc: [f32; MAX_PIGMENT_SLOTS],
    pub settled_conc: [f32; MAX_PIGMENT_SLOTS],
    pub dry_r: [f32; 8],
    pub dry_t: [f32; 8],
    pub has_dry_rt: bool,
    pub graphite_density: f32,
    pub graphite_burnish: f32,
    /// Masking-fluid reserve coverage in `[0, 1]` (0 when the tile holds no mask).
    pub mask_coverage: f32,
}

/// `(tile_idx, TileChannelKind)` identifier for sparse GPU tile capture & restore.
pub type SparseTileChannelId = (u32, TileChannelKind);
/// Captured optional byte payload for a single sparse tile channel.
pub type CapturedTileEntry = (SparseTileChannelId, Option<Vec<u8>>);
/// Borrowed optional byte payload for restoring or freeing a single sparse tile channel.
pub type RestoreTileEntry<'a> = (SparseTileChannelId, Option<&'a [u8]>);

/// Pack two `f32` values into a `u32` matching WGSL `pack2x16float`.
#[inline]
pub fn pack_f16x2(a: f32, b: f32) -> u32 {
    let lo = f16::from_f32(a).to_bits() as u32;
    let hi = f16::from_f32(b).to_bits() as u32;
    lo | (hi << 16)
}

/// Unpack two `f32` values from a `u32` matching WGSL `unpack2x16float`.
#[inline]
pub fn unpack_f16x2(v: u32) -> [f32; 2] {
    let lo = (v & 0xFFFF) as u16;
    let hi = (v >> 16) as u16;
    [f16::from_bits(lo).to_f32(), f16::from_bits(hi).to_f32()]
}

/// Convert a legacy `64x64` packed `RGBA16F` `FluidFull` tile (32 KiB) into its companion `2 x f32`
/// `FluidWaterF32` tile (`[free_w, cap_w]`, 32 KiB) for legacy `.avpp` migration.
pub fn unpack_fluid_full_tile_to_water_f32(
    legacy_fluid_full_bytes: &[u8],
    dst_water_f32_bytes: &mut [u8],
) {
    debug_assert_eq!(
        legacy_fluid_full_bytes.len(),
        LEGACY_FLUID_FULL_TILE_BYTES as usize
    );
    debug_assert_eq!(
        dst_water_f32_bytes.len(),
        FLUID_WATER_F32_TILE_BYTES as usize
    );
    for (src_px, dst_px) in legacy_fluid_full_bytes
        .as_chunks::<8>()
        .0
        .iter()
        .zip(dst_water_f32_bytes.as_chunks_mut::<8>().0.iter_mut())
    {
        let word0 = u32::from_le_bytes([src_px[0], src_px[1], src_px[2], src_px[3]]);
        let [fw, cw] = unpack_f16x2(word0);
        let fw_clean = if fw.is_finite() { fw.max(0.0) } else { 0.0 };
        let cw_clean = if cw.is_finite() { cw.max(0.0) } else { 0.0 };
        dst_px[0..4].copy_from_slice(&fw_clean.to_le_bytes());
        dst_px[4..8].copy_from_slice(&cw_clean.to_le_bytes());
    }
}

/// Split a legacy `64x64` `RGBA16F` `FluidFull` tile (32 KiB: `[free_w, cap_w, wet_m, evap_e]`)
/// into:
/// - `dst_rg16f_bytes` (16 KiB `RG16F`: exact word 1 `[wet_m, evap_e]`)
/// - `dst_water_f32_bytes` (32 KiB `2 x f32`: unpacked word 0 `[free_w, cap_w]`, non-negative finite).
pub fn split_legacy_fluid_full_tile(
    legacy_fluid_full_bytes: &[u8],
    dst_rg16f_bytes: &mut [u8],
    dst_water_f32_bytes: &mut [u8],
) {
    debug_assert_eq!(
        legacy_fluid_full_bytes.len(),
        LEGACY_FLUID_FULL_TILE_BYTES as usize
    );
    debug_assert_eq!(dst_rg16f_bytes.len(), FLUID_FULL_TILE_BYTES as usize);
    debug_assert_eq!(
        dst_water_f32_bytes.len(),
        FLUID_WATER_F32_TILE_BYTES as usize
    );
    for ((src_px, dst_rg), dst_fw) in legacy_fluid_full_bytes
        .as_chunks::<8>()
        .0
        .iter()
        .zip(dst_rg16f_bytes.as_chunks_mut::<4>().0.iter_mut())
        .zip(dst_water_f32_bytes.as_chunks_mut::<8>().0.iter_mut())
    {
        let word0 = u32::from_le_bytes([src_px[0], src_px[1], src_px[2], src_px[3]]);
        let [fw, cw] = unpack_f16x2(word0);
        let fw_clean = if fw.is_finite() { fw.max(0.0) } else { 0.0 };
        let cw_clean = if cw.is_finite() { cw.max(0.0) } else { 0.0 };
        dst_fw[0..4].copy_from_slice(&fw_clean.to_le_bytes());
        dst_fw[4..8].copy_from_slice(&cw_clean.to_le_bytes());
        dst_rg.copy_from_slice(&src_px[4..8]);
    }
}

/// Encode a multi-slab handle into a single `u32`.
#[inline]
pub const fn encode_slab_slot(slab_idx: u32, local_slot: u32) -> u32 {
    ((slab_idx & 0xFF) << 24) | (local_slot & 0x00FF_FFFF)
}

/// Decode a multi-slab handle into `(slab_idx, local_slot)`.
#[inline]
pub const fn decode_slab_slot(handle: u32) -> (u32, u32) {
    ((handle >> 24) & 0xFF, handle & 0x00FF_FFFF)
}

fn create_dummy_storage_buffer(device: &wgpu::Device, label: &'static str) -> wgpu::Buffer {
    device.create_buffer(&wgpu::BufferDescriptor {
        label: Some(label),
        size: 64,
        usage: wgpu::BufferUsages::STORAGE
            | wgpu::BufferUsages::COPY_SRC
            | wgpu::BufferUsages::COPY_DST,
        mapped_at_creation: false,
    })
}

/// Single-slab dynamically growing storage pool (up to `max_tiles`, `<= 128 MiB`).
pub struct SingleSlabPool {
    label: &'static str,
    tile_bytes: u64,
    initial_capacity: u32,
    max_tiles: u32,
    capacity: u32,
    next_fresh: u32,
    free_list: Vec<u32>,
    buffer: wgpu::Buffer,
}

impl SingleSlabPool {
    pub fn new(
        device: &wgpu::Device,
        label: &'static str,
        tile_bytes: u64,
        initial_capacity: u32,
        max_tiles: u32,
    ) -> Self {
        let cap = initial_capacity.clamp(1, max_tiles);
        let buffer = Self::create_buffer(device, label, cap as u64 * tile_bytes);
        Self {
            label,
            tile_bytes,
            initial_capacity: cap,
            max_tiles,
            capacity: cap,
            next_fresh: 0,
            free_list: Vec::new(),
            buffer,
        }
    }

    pub(crate) fn create_buffer(
        device: &wgpu::Device,
        label: &'static str,
        size: u64,
    ) -> wgpu::Buffer {
        device.create_buffer(&wgpu::BufferDescriptor {
            label: Some(label),
            size: size.max(64),
            usage: wgpu::BufferUsages::STORAGE
                | wgpu::BufferUsages::COPY_SRC
                | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        })
    }

    /// Allocate a tile slot without zero-clearing (caller guarantees immediate full overwrite).
    pub fn allocate_uninitialized(
        &mut self,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) -> Result<(u32, bool), String> {
        if let Some(slot) = self.free_list.pop() {
            return Ok((slot, false));
        }

        let mut reallocated = false;
        if self.next_fresh >= self.capacity {
            let new_cap = (self.capacity.saturating_mul(2)).min(self.max_tiles);
            if self.next_fresh >= new_cap {
                return Err(format!(
                    "tile pool '{}' exceeded max capacity {}",
                    self.label, self.max_tiles
                ));
            }
            let new_buf = Self::create_buffer(device, self.label, new_cap as u64 * self.tile_bytes);
            let copy_bytes = self.next_fresh as u64 * self.tile_bytes;
            if copy_bytes > 0 {
                encoder.copy_buffer_to_buffer(&self.buffer, 0, &new_buf, 0, copy_bytes);
            }
            self.buffer = new_buf;
            self.capacity = new_cap;
            reallocated = true;
        }

        let slot = self.next_fresh;
        self.next_fresh += 1;
        Ok((slot, reallocated))
    }

    /// Pre-grow capacity in one allocation so batch restores never double repeatedly.
    pub fn reserve_additional(
        &mut self,
        additional: u32,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) -> bool {
        let fresh_needed = additional.saturating_sub(self.free_list.len() as u32);
        let target = self
            .next_fresh
            .saturating_add(fresh_needed)
            .min(self.max_tiles);
        if target <= self.capacity {
            return false;
        }
        let new_cap = target.next_power_of_two().min(self.max_tiles).max(target);
        let new_buf = Self::create_buffer(device, self.label, new_cap as u64 * self.tile_bytes);
        let copy_bytes = self.next_fresh as u64 * self.tile_bytes;
        if copy_bytes > 0 {
            encoder.copy_buffer_to_buffer(&self.buffer, 0, &new_buf, 0, copy_bytes);
        }
        self.buffer = new_buf;
        self.capacity = new_cap;
        true
    }

    /// Clear logical allocations while keeping the existing GPU buffer handle alive (zero realloc).
    pub fn clear_preserving_capacity(&mut self, encoder: &mut wgpu::CommandEncoder) {
        let used = self.next_fresh as u64 * self.tile_bytes;
        if used > 0 {
            encoder.clear_buffer(&self.buffer, 0, Some(used));
        }
        self.next_fresh = 0;
        self.free_list.clear();
    }

    /// Allocate a tile slot, growing the GPU buffer if needed.
    /// Returns `(slot_index, buffer_reallocated)` or `Err` on pool exhaustion.
    pub fn allocate(
        &mut self,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) -> Result<(u32, bool), String> {
        let (slot, reallocated) = self.allocate_uninitialized(device, encoder)?;
        encoder.clear_buffer(
            &self.buffer,
            slot as u64 * self.tile_bytes,
            Some(self.tile_bytes),
        );
        Ok((slot, reallocated))
    }

    pub fn free(&mut self, slot: u32) {
        if slot != UNALLOCATED_SLOT && slot < self.next_fresh {
            self.free_list.push(slot);
        }
    }

    /// Reset pool and shrink back to initial capacity. Returns `true` if reallocated.
    pub fn reset(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) -> bool {
        self.next_fresh = 0;
        self.free_list.clear();
        if self.capacity > self.initial_capacity {
            self.capacity = self.initial_capacity;
            self.buffer =
                Self::create_buffer(device, self.label, self.capacity as u64 * self.tile_bytes);
            true
        } else {
            let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("reset_single_slab_pool"),
            });
            enc.clear_buffer(&self.buffer, 0, None);
            queue.submit(Some(enc.finish()));
            false
        }
    }

    pub fn write_slot_bytes(&self, queue: &wgpu::Queue, slot: u32, raw: &[u8]) {
        debug_assert_eq!(raw.len() as u64, self.tile_bytes);
        queue.write_buffer(&self.buffer, slot as u64 * self.tile_bytes, raw);
    }

    pub fn copy_slot_to(
        &self,
        encoder: &mut wgpu::CommandEncoder,
        src_slot: u32,
        dst: &Self,
        dst_slot: u32,
    ) {
        encoder.copy_buffer_to_buffer(
            &self.buffer,
            src_slot as u64 * self.tile_bytes,
            &dst.buffer,
            dst_slot as u64 * self.tile_bytes,
            self.tile_bytes,
        );
    }

    pub fn tile_bytes(&self) -> u64 {
        self.tile_bytes
    }

    pub fn buffer(&self) -> &wgpu::Buffer {
        &self.buffer
    }

    pub fn allocated_bytes(&self) -> u64 {
        self.capacity as u64 * self.tile_bytes
    }

    pub fn capacity(&self) -> u32 {
        self.capacity
    }

    /// Clone this single-slab pool on the GPU via `copy_buffer_to_buffer` (zero CPU readback/LZ4).
    pub fn clone_gpu(&self, device: &wgpu::Device, encoder: &mut wgpu::CommandEncoder) -> Self {
        let size = self.capacity as u64 * self.tile_bytes;
        let buffer = Self::create_buffer(device, self.label, size);
        let copy_bytes = self.next_fresh as u64 * self.tile_bytes;
        if copy_bytes > 0 {
            encoder.copy_buffer_to_buffer(&self.buffer, 0, &buffer, 0, copy_bytes);
        }
        Self {
            label: self.label,
            tile_bytes: self.tile_bytes,
            initial_capacity: self.initial_capacity,
            max_tiles: self.max_tiles,
            capacity: self.capacity,
            next_fresh: self.next_fresh,
            free_list: self.free_list.clone(),
            buffer,
        }
    }

    pub fn live_tiles(&self) -> u32 {
        self.next_fresh.saturating_sub(self.free_list.len() as u32)
    }
}

/// Ping-pong pair of storage buffers sharing identical slot indices.
pub struct PingPongSlabPool {
    label_a: &'static str,
    label_b: &'static str,
    tile_bytes: u64,
    initial_capacity: u32,
    max_tiles: u32,
    capacity: u32,
    next_fresh: u32,
    free_list: Vec<u32>,
    buffers: [wgpu::Buffer; 2],
    read_idx: usize,
}

impl PingPongSlabPool {
    pub fn new(
        device: &wgpu::Device,
        label_a: &'static str,
        label_b: &'static str,
        tile_bytes: u64,
        initial_capacity: u32,
        max_tiles: u32,
    ) -> Self {
        let cap = initial_capacity.clamp(1, max_tiles);
        let size = cap as u64 * tile_bytes;
        let a = SingleSlabPool::create_buffer(device, label_a, size);
        let b = SingleSlabPool::create_buffer(device, label_b, size);
        Self {
            label_a,
            label_b,
            tile_bytes,
            initial_capacity: cap,
            max_tiles,
            capacity: cap,
            next_fresh: 0,
            free_list: Vec::new(),
            buffers: [a, b],
            read_idx: 0,
        }
    }

    pub fn allocate_uninitialized(
        &mut self,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) -> Result<(u32, bool), String> {
        if let Some(slot) = self.free_list.pop() {
            return Ok((slot, false));
        }

        let mut reallocated = false;
        if self.next_fresh >= self.capacity {
            let new_cap = (self.capacity.saturating_mul(2)).min(self.max_tiles);
            if self.next_fresh >= new_cap {
                return Err(format!(
                    "ping-pong pool '{}' exceeded max capacity {}",
                    self.label_a, self.max_tiles
                ));
            }
            let size = new_cap as u64 * self.tile_bytes;
            let new_a = SingleSlabPool::create_buffer(device, self.label_a, size);
            let new_b = SingleSlabPool::create_buffer(device, self.label_b, size);
            let copy_bytes = self.next_fresh as u64 * self.tile_bytes;
            if copy_bytes > 0 {
                encoder.copy_buffer_to_buffer(&self.buffers[0], 0, &new_a, 0, copy_bytes);
                encoder.copy_buffer_to_buffer(&self.buffers[1], 0, &new_b, 0, copy_bytes);
            }
            self.buffers = [new_a, new_b];
            self.capacity = new_cap;
            reallocated = true;
        }

        let slot = self.next_fresh;
        self.next_fresh += 1;
        Ok((slot, reallocated))
    }

    pub fn reserve_additional(
        &mut self,
        additional: u32,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) -> bool {
        let fresh_needed = additional.saturating_sub(self.free_list.len() as u32);
        let target = self
            .next_fresh
            .saturating_add(fresh_needed)
            .min(self.max_tiles);
        if target <= self.capacity {
            return false;
        }
        let new_cap = target.next_power_of_two().min(self.max_tiles).max(target);
        let size = new_cap as u64 * self.tile_bytes;
        let new_a = SingleSlabPool::create_buffer(device, self.label_a, size);
        let new_b = SingleSlabPool::create_buffer(device, self.label_b, size);
        let copy_bytes = self.next_fresh as u64 * self.tile_bytes;
        if copy_bytes > 0 {
            encoder.copy_buffer_to_buffer(&self.buffers[0], 0, &new_a, 0, copy_bytes);
            encoder.copy_buffer_to_buffer(&self.buffers[1], 0, &new_b, 0, copy_bytes);
        }
        self.buffers = [new_a, new_b];
        self.capacity = new_cap;
        true
    }

    pub fn clear_preserving_capacity(&mut self, encoder: &mut wgpu::CommandEncoder) {
        let used = self.next_fresh as u64 * self.tile_bytes;
        if used > 0 {
            encoder.clear_buffer(&self.buffers[0], 0, Some(used));
            encoder.clear_buffer(&self.buffers[1], 0, Some(used));
        }
        self.next_fresh = 0;
        self.free_list.clear();
        self.read_idx = 0;
    }

    pub fn allocate(
        &mut self,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) -> Result<(u32, bool), String> {
        let (slot, reallocated) = self.allocate_uninitialized(device, encoder)?;
        let offset = slot as u64 * self.tile_bytes;
        encoder.clear_buffer(&self.buffers[0], offset, Some(self.tile_bytes));
        encoder.clear_buffer(&self.buffers[1], offset, Some(self.tile_bytes));
        Ok((slot, reallocated))
    }

    pub fn free(&mut self, slot: u32) {
        if slot != UNALLOCATED_SLOT && slot < self.next_fresh {
            self.free_list.push(slot);
        }
    }

    pub fn reset(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) -> bool {
        self.next_fresh = 0;
        self.free_list.clear();
        self.read_idx = 0;
        if self.capacity > self.initial_capacity {
            self.capacity = self.initial_capacity;
            let size = self.capacity as u64 * self.tile_bytes;
            self.buffers = [
                SingleSlabPool::create_buffer(device, self.label_a, size),
                SingleSlabPool::create_buffer(device, self.label_b, size),
            ];
            true
        } else {
            let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("reset_ping_pong_pool"),
            });
            enc.clear_buffer(&self.buffers[0], 0, None);
            enc.clear_buffer(&self.buffers[1], 0, None);
            queue.submit(Some(enc.finish()));
            false
        }
    }

    pub fn write_slot_bytes(&self, queue: &wgpu::Queue, slot: u32, raw: &[u8]) {
        debug_assert_eq!(raw.len() as u64, self.tile_bytes);
        let offset = slot as u64 * self.tile_bytes;
        queue.write_buffer(&self.buffers[self.read_idx], offset, raw);
        queue.write_buffer(&self.buffers[1 - self.read_idx], offset, raw);
    }

    pub fn copy_slot_to(
        &self,
        encoder: &mut wgpu::CommandEncoder,
        src_slot: u32,
        dst: &Self,
        dst_slot: u32,
    ) {
        let src_off = src_slot as u64 * self.tile_bytes;
        let dst_off = dst_slot as u64 * self.tile_bytes;
        encoder.copy_buffer_to_buffer(
            self.read_buffer(),
            src_off,
            dst.read_buffer(),
            dst_off,
            self.tile_bytes,
        );
        encoder.copy_buffer_to_buffer(
            self.read_buffer(),
            src_off,
            dst.write_buffer(),
            dst_off,
            self.tile_bytes,
        );
    }

    pub fn tile_bytes(&self) -> u64 {
        self.tile_bytes
    }

    pub fn swap(&mut self) {
        self.read_idx = 1 - self.read_idx;
    }

    pub fn read_idx(&self) -> usize {
        self.read_idx
    }

    pub fn read_buffer(&self) -> &wgpu::Buffer {
        &self.buffers[self.read_idx]
    }

    pub fn write_buffer(&self) -> &wgpu::Buffer {
        &self.buffers[1 - self.read_idx]
    }

    pub fn allocated_bytes(&self) -> u64 {
        2 * self.capacity as u64 * self.tile_bytes
    }

    pub fn capacity(&self) -> u32 {
        self.capacity
    }

    /// Clone this ping-pong slab pool on the GPU via `copy_buffer_to_buffer` (zero CPU readback/LZ4).
    pub fn clone_gpu(&self, device: &wgpu::Device, encoder: &mut wgpu::CommandEncoder) -> Self {
        let size = self.capacity as u64 * self.tile_bytes;
        let a = SingleSlabPool::create_buffer(device, self.label_a, size);
        let b = SingleSlabPool::create_buffer(device, self.label_b, size);
        let copy_bytes = self.next_fresh as u64 * self.tile_bytes;
        if copy_bytes > 0 {
            encoder.copy_buffer_to_buffer(&self.buffers[0], 0, &a, 0, copy_bytes);
            encoder.copy_buffer_to_buffer(&self.buffers[1], 0, &b, 0, copy_bytes);
        }
        Self {
            label_a: self.label_a,
            label_b: self.label_b,
            tile_bytes: self.tile_bytes,
            initial_capacity: self.initial_capacity,
            max_tiles: self.max_tiles,
            capacity: self.capacity,
            next_fresh: self.next_fresh,
            free_list: self.free_list.clone(),
            buffers: [a, b],
            read_idx: self.read_idx,
        }
    }

    pub fn live_tiles(&self) -> u32 {
        self.next_fresh.saturating_sub(self.free_list.len() as u32)
    }
}

/// Multi-slab storage pool for 128 KiB `DryRt` tiles (up to 4 slabs × 128 MiB = 4096 tiles in 4K).
pub struct DryRtMultiSlabPool {
    slabs: [Option<SingleSlabPool>; MAX_DRY_RT_SLABS],
    /// Single 64-byte dummy buffer shared across all unallocated `DryRt` slab bindings
    /// (every compute pass binds all 4 `DryRt` slabs with identical access mode).
    dummy_buffer: wgpu::Buffer,
    max_total_tiles: u32,
}

impl DryRtMultiSlabPool {
    pub fn new(device: &wgpu::Device) -> Self {
        Self::new_with_max_tiles(device, MAX_DRY_RT_CAPACITY_TILES)
    }

    /// Clone all allocated `DryRt` slabs directly on the GPU via `copy_buffer_to_buffer`.
    pub fn clone_gpu(&self, device: &wgpu::Device, encoder: &mut wgpu::CommandEncoder) -> Self {
        Self {
            slabs: std::array::from_fn(|i| {
                self.slabs[i].as_ref().map(|p| p.clone_gpu(device, encoder))
            }),
            dummy_buffer: create_dummy_storage_buffer(device, "dry_rt_dummy"),
            max_total_tiles: self.max_total_tiles,
        }
    }

    pub fn new_with_max_tiles(device: &wgpu::Device, max_total_tiles: u32) -> Self {
        Self {
            slabs: [None, None, None, None],
            dummy_buffer: create_dummy_storage_buffer(device, "dry_rt_dummy"),
            max_total_tiles: max_total_tiles.clamp(1, MAX_DRY_RT_CAPACITY_TILES),
        }
    }

    #[inline]
    fn slab_max_tiles(&self, slab_idx: usize) -> u32 {
        let prior = (slab_idx as u32).saturating_mul(MAX_TILES_PER_DRY_SLAB);
        self.max_total_tiles
            .saturating_sub(prior)
            .min(MAX_TILES_PER_DRY_SLAB)
    }

    /// Lazily allocate a `DryRt` tile slot across slabs `0..4` without zero-clearing.
    /// Returns `Err` instead of panicking if all slabs are exhausted.
    pub fn allocate_uninitialized(
        &mut self,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) -> Result<(u32, bool), String> {
        const LABELS: [&str; MAX_DRY_RT_SLABS] = [
            "dry_rt_slab_0",
            "dry_rt_slab_1",
            "dry_rt_slab_2",
            "dry_rt_slab_3",
        ];

        for slab_idx in 0..MAX_DRY_RT_SLABS {
            let slab_max = self.slab_max_tiles(slab_idx);
            if let Some(pool) = self.slabs[slab_idx].as_mut() {
                if !pool.free_list.is_empty() || pool.next_fresh < pool.max_tiles {
                    let (local, realloc) = pool.allocate_uninitialized(device, encoder)?;
                    return Ok((encode_slab_slot(slab_idx as u32, local), realloc));
                }
            } else if slab_max > 0 {
                let mut pool = SingleSlabPool::new(
                    device,
                    LABELS[slab_idx],
                    DRY_RT_TILE_BYTES,
                    16u32.min(slab_max),
                    slab_max,
                );
                let (local, _) = pool.allocate_uninitialized(device, encoder)?;
                self.slabs[slab_idx] = Some(pool);
                return Ok((encode_slab_slot(slab_idx as u32, local), true));
            }
        }
        Err(format!(
            "DryRtMultiSlabPool exhausted all {MAX_DRY_RT_SLABS} slabs (capacity {} tiles)",
            self.max_total_tiles
        ))
    }

    pub fn reserve_additional(
        &mut self,
        mut additional: u32,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) -> bool {
        const LABELS: [&str; MAX_DRY_RT_SLABS] = [
            "dry_rt_slab_0",
            "dry_rt_slab_1",
            "dry_rt_slab_2",
            "dry_rt_slab_3",
        ];
        let mut realloc = false;
        for slab_idx in 0..MAX_DRY_RT_SLABS {
            if additional == 0 {
                break;
            }
            let slab_max = self.slab_max_tiles(slab_idx);
            if slab_max == 0 {
                break;
            }
            if let Some(pool) = self.slabs[slab_idx].as_mut() {
                let can_hold =
                    pool.free_list.len() as u32 + pool.max_tiles.saturating_sub(pool.next_fresh);
                let take = additional.min(can_hold);
                if take > 0 {
                    realloc |= pool.reserve_additional(take, device, encoder);
                    additional -= take;
                }
            } else {
                let take = additional.min(slab_max);
                let cap = take.max(16).next_power_of_two().min(slab_max).max(take);
                self.slabs[slab_idx] = Some(SingleSlabPool::new(
                    device,
                    LABELS[slab_idx],
                    DRY_RT_TILE_BYTES,
                    cap,
                    slab_max,
                ));
                realloc = true;
                additional -= take;
            }
        }
        realloc
    }

    /// Drop any completely empty `DryRt` slab (`live_tiles() == 0`) to reclaim up to 128 MiB/slab.
    pub fn compact_empty_slabs(&mut self) -> bool {
        let mut dropped = false;
        for slot_opt in &mut self.slabs {
            if slot_opt.as_ref().is_some_and(|p| p.live_tiles() == 0) {
                *slot_opt = None;
                dropped = true;
            }
        }
        dropped
    }

    pub fn clear_preserving_capacity(&mut self, encoder: &mut wgpu::CommandEncoder) {
        for pool in self.slabs.iter_mut().flatten() {
            pool.clear_preserving_capacity(encoder);
        }
    }

    /// Lazily allocate a `DryRt` tile slot across slabs `0..4`.
    /// Returns `Ok((encoded_handle, any_buffer_reallocated))` or `Err` if all slabs are exhausted.
    pub fn allocate(
        &mut self,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) -> Result<(u32, bool), String> {
        let (handle, realloc) = self.allocate_uninitialized(device, encoder)?;
        let (slab_idx, local) = decode_slab_slot(handle);
        if let Some(Some(pool)) = self.slabs.get(slab_idx as usize) {
            encoder.clear_buffer(
                pool.buffer(),
                local as u64 * DRY_RT_TILE_BYTES,
                Some(DRY_RT_TILE_BYTES),
            );
        }
        Ok((handle, realloc))
    }

    pub fn free(&mut self, handle: u32) {
        if handle == UNALLOCATED_SLOT {
            return;
        }
        let (slab_idx, local) = decode_slab_slot(handle);
        if let Some(Some(pool)) = self.slabs.get_mut(slab_idx as usize) {
            pool.free(local);
        }
    }

    pub fn reset(&mut self) -> bool {
        let had_any = self.slabs.iter().any(Option::is_some);
        self.slabs = [None, None, None, None];
        had_any
    }

    pub fn write_handle_bytes(&self, queue: &wgpu::Queue, handle: u32, raw: &[u8]) {
        let (slab_idx, local) = decode_slab_slot(handle);
        if let Some(Some(pool)) = self.slabs.get(slab_idx as usize) {
            pool.write_slot_bytes(queue, local, raw);
        }
    }

    pub fn copy_handle_to(
        &self,
        encoder: &mut wgpu::CommandEncoder,
        src_handle: u32,
        dst: &Self,
        dst_handle: u32,
    ) {
        let (src_slab, src_local) = decode_slab_slot(src_handle);
        let (dst_slab, dst_local) = decode_slab_slot(dst_handle);
        if let (Some(Some(sp)), Some(Some(dp))) = (
            self.slabs.get(src_slab as usize),
            dst.slabs.get(dst_slab as usize),
        ) {
            sp.copy_slot_to(encoder, src_local, dp, dst_local);
        }
    }

    pub fn slab_buffer(&self, slab_idx: usize) -> &wgpu::Buffer {
        self.slabs
            .get(slab_idx)
            .and_then(|s| s.as_ref())
            .map(|p| p.buffer())
            .unwrap_or(&self.dummy_buffer)
    }

    pub fn allocated_bytes(&self) -> u64 {
        self.slabs
            .iter()
            .filter_map(|s| s.as_ref())
            .map(SingleSlabPool::allocated_bytes)
            .sum()
    }

    pub fn live_tiles(&self) -> u32 {
        self.slabs
            .iter()
            .filter_map(|s| s.as_ref())
            .map(SingleSlabPool::live_tiles)
            .sum()
    }
}

/// Summary metrics for sparse tile pools.
#[derive(Copy, Clone, Debug, Default, PartialEq, Eq)]
pub struct TilePoolStats {
    pub active_wet_tiles: u32,
    pub settled_tiles: u32,
    pub dry_rt_tiles: u32,
    pub graphite_tiles: u32,
    pub mask_tiles: u32,
    pub total_grid_tiles: u32,
    pub vram_bytes: u64,
}

/// Manages per-layer tile indirection table, lazy per-family storage pools (4 pigment banks +
/// sparse graphite + multi-slab dry_RT + wet fluid), active wet tile list, and dirty composite list.
pub struct SparseTileManager {
    canvas_width: u32,
    canvas_height: u32,
    grid_w: u32,
    grid_h: u32,
    entries: Vec<GpuTileEntry>,
    /// Inclusive `[min_idx, max_idx]` range of modified `tile_table` entries awaiting upload.
    tile_table_dirty_range: Option<(usize, usize)>,
    tile_table_buffer: wgpu::Buffer,

    pub fluid_half: Option<PingPongSlabPool>,
    pub fluid_full: Option<PingPongSlabPool>,
    /// Dedicated `2 x f32` (`[free_w, cap_w]`) ping-pong slab allocated in lockstep with `fluid_full`
    /// and indexed by `GpuTileEntry::fluid_full_slot` (eliminates `f16` evaporation underflow).
    pub fluid_water_f32: Option<PingPongSlabPool>,
    pub wet_conc_banks: [Option<PingPongSlabPool>; MAX_SLOT_BANKS],
    pub settled_conc_banks: [Option<SingleSlabPool>; MAX_SLOT_BANKS],
    pub dry_rt: DryRtMultiSlabPool,
    pub graphite: Option<SingleSlabPool>,
    /// Sparse masking-fluid reserve pool (`R8` packed, 4 KiB/tile, ADR-0009).
    pub mask: Option<SingleSlabPool>,

    // Minimal aliasing-free 64-byte dummy buffers (4 here + 1 in `dry_rt` = 5/layer vs 24):
    // - `dummy_read`: ping-pong read side (`fluid_half/full/water_f32_read`, `wet_conc_read[0..4]`)
    // - `dummy_write`: ping-pong write side + `settled[0..4]` (never conflicting RO/RW with `dummy_read`)
    // - `dummy_graphite`, `dummy_mask`: distinct from each other and `dry_rt` for `graphite_dab`/`merge_layers`
    dummy_read: wgpu::Buffer,
    dummy_write: wgpu::Buffer,
    dummy_graphite: wgpu::Buffer,
    dummy_mask: wgpu::Buffer,

    active_tiles: Vec<u32>,
    active_set: TileBitset,
    active_tiles_buffer: wgpu::Buffer,
    pigment_active_tiles: Vec<u32>,
    pigment_active_tiles_buffer: wgpu::Buffer,
    active_tiles_dirty: bool,

    dirty_tiles: TileBitset,
    dirty_tiles_scratch: Vec<u32>,
    dirty_tiles_buffer: wgpu::Buffer,

    /// Incremented whenever any backing slab buffer is reallocated (signals bind-group rebuild).
    pool_generation: u64,
    /// Incremented whenever tile contents are replaced wholesale (clear, undo/redo, load) rather
    /// than painted, so statistics recorded before the replacement can be recognised and dropped.
    content_epoch: u64,
}

impl SparseTileManager {
    /// Clone every allocated tile pool directly on GPU via `copy_buffer_to_buffer` (used by
    /// isolated time-lapse replay to avoid GPU->CPU->LZ4->CPU->GPU archive roundtrips!).
    pub fn clone_gpu(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
    ) -> Self {
        let total = self.entries.len();
        let tile_table_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("tile_indirection_table_replay"),
            size: (total.max(1) * std::mem::size_of::<GpuTileEntry>()) as u64,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let active_tiles_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("active_tiles_list_replay"),
            size: (total.max(1) * std::mem::size_of::<u32>()) as u64,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let pigment_active_tiles_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("pigment_active_tiles_list_replay"),
            size: (total.max(1) * std::mem::size_of::<u32>()) as u64,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let dirty_tiles_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("dirty_tiles_list_replay"),
            size: (total.max(1) * std::mem::size_of::<u32>()) as u64,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let mut cloned = Self {
            canvas_width: self.canvas_width,
            canvas_height: self.canvas_height,
            grid_w: self.grid_w,
            grid_h: self.grid_h,
            entries: self.entries.clone(),
            tile_table_dirty_range: if total > 0 {
                Some((0, total - 1))
            } else {
                None
            },
            tile_table_buffer,
            fluid_half: self
                .fluid_half
                .as_ref()
                .map(|p| p.clone_gpu(device, encoder)),
            fluid_full: self
                .fluid_full
                .as_ref()
                .map(|p| p.clone_gpu(device, encoder)),
            fluid_water_f32: self
                .fluid_water_f32
                .as_ref()
                .map(|p| p.clone_gpu(device, encoder)),
            wet_conc_banks: std::array::from_fn(|i| {
                self.wet_conc_banks[i]
                    .as_ref()
                    .map(|p| p.clone_gpu(device, encoder))
            }),
            settled_conc_banks: std::array::from_fn(|i| {
                self.settled_conc_banks[i]
                    .as_ref()
                    .map(|p| p.clone_gpu(device, encoder))
            }),
            dry_rt: self.dry_rt.clone_gpu(device, encoder),
            graphite: self.graphite.as_ref().map(|p| p.clone_gpu(device, encoder)),
            mask: self.mask.as_ref().map(|p| p.clone_gpu(device, encoder)),
            dummy_read: create_dummy_storage_buffer(device, "dummy_pool_read"),
            dummy_write: create_dummy_storage_buffer(device, "dummy_pool_write"),
            dummy_graphite: create_dummy_storage_buffer(device, "dummy_graphite"),
            dummy_mask: create_dummy_storage_buffer(device, "dummy_mask"),
            active_tiles: self.active_tiles.clone(),
            active_set: self.active_set.clone(),
            active_tiles_buffer,
            pigment_active_tiles: self.pigment_active_tiles.clone(),
            pigment_active_tiles_buffer,
            active_tiles_dirty: true,
            dirty_tiles: self.dirty_tiles.clone(),
            dirty_tiles_scratch: Vec::new(),
            dirty_tiles_buffer,
            pool_generation: 1,
            content_epoch: 0,
        };
        cloned.sync_gpu_metadata(queue);
        cloned
    }

    pub fn new(device: &wgpu::Device, canvas_width: u32, canvas_height: u32) -> Self {
        let (grid_w, grid_h) = tile_grid_dims(canvas_width, canvas_height);
        let total = (grid_w * grid_h) as usize;
        debug_assert!(
            total <= 4096,
            "SparseTileManager total tiles ({total}) exceeds TileBitset capacity (4096)"
        );
        let entries = vec![GpuTileEntry::default(); total];

        let tile_table_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("tile_indirection_table"),
            size: (total.max(1) * std::mem::size_of::<GpuTileEntry>()) as u64,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let active_tiles_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("active_tiles_list"),
            size: (total.max(1) * std::mem::size_of::<u32>()) as u64,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let pigment_active_tiles_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("pigment_active_tiles_list"),
            size: (total.max(1) * std::mem::size_of::<u32>()) as u64,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let dirty_tiles_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("dirty_tiles_list"),
            size: (total.max(1) * std::mem::size_of::<u32>()) as u64,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let dry_rt = DryRtMultiSlabPool::new_with_max_tiles(device, total as u32);

        let dummy_read = create_dummy_storage_buffer(device, "dummy_pool_read");
        let dummy_write = create_dummy_storage_buffer(device, "dummy_pool_write");
        let dummy_graphite = create_dummy_storage_buffer(device, "dummy_graphite");
        let dummy_mask = create_dummy_storage_buffer(device, "dummy_mask");

        let mut dirty_tiles = TileBitset::new();
        dirty_tiles.fill_range(total as u32);

        Self {
            canvas_width,
            canvas_height,
            grid_w,
            grid_h,
            entries,
            tile_table_dirty_range: if total > 0 {
                Some((0, total - 1))
            } else {
                None
            },
            tile_table_buffer,
            fluid_half: None,
            fluid_full: None,
            fluid_water_f32: None,
            wet_conc_banks: [None, None, None, None],
            settled_conc_banks: [None, None, None, None],
            dry_rt,
            graphite: None,
            mask: None,
            dummy_read,
            dummy_write,
            dummy_graphite,
            dummy_mask,
            active_tiles: Vec::new(),
            active_set: TileBitset::new(),
            active_tiles_buffer,
            pigment_active_tiles: Vec::new(),
            pigment_active_tiles_buffer,
            active_tiles_dirty: true,
            dirty_tiles,
            dirty_tiles_scratch: Vec::with_capacity(total.min(512)),
            dirty_tiles_buffer,
            pool_generation: 1,
            content_epoch: 0,
        }
    }

    #[inline]
    fn cap_8k(&self) -> u32 {
        self.total_tiles().clamp(1, MAX_TILES_PER_8K_SLAB)
    }

    #[inline]
    fn cap_16k(&self) -> u32 {
        self.total_tiles().clamp(1, MAX_TILES_PER_16K_SLAB)
    }

    #[inline]
    fn cap_32k(&self) -> u32 {
        self.total_tiles().clamp(1, MAX_TILES_PER_32K_SLAB)
    }

    #[inline]
    fn cap_mask(&self) -> u32 {
        self.total_tiles().clamp(1, MAX_TILES_PER_MASK_SLAB)
    }

    #[inline]
    fn mark_tile_table_entry_dirty(&mut self, idx: usize) {
        self.tile_table_dirty_range = match self.tile_table_dirty_range {
            Some((lo, hi)) => Some((lo.min(idx), hi.max(idx))),
            None => Some((idx, idx)),
        };
    }

    #[inline]
    fn mark_tile_table_all_dirty(&mut self) {
        if !self.entries.is_empty() {
            self.tile_table_dirty_range = Some((0, self.entries.len() - 1));
        }
    }

    #[inline]
    pub fn is_active_tile(&self, tile_idx: u32) -> bool {
        self.active_set.contains(tile_idx)
    }

    #[inline]
    pub fn tile_wet_banks_mask(&self, tile_idx: u32) -> u8 {
        let Some(e) = self.entries.get(tile_idx as usize) else {
            return 0;
        };
        let mut mask = 0u8;
        for (b, &slot) in e.wet_conc_slots.iter().enumerate() {
            if slot != UNALLOCATED_SLOT {
                mask |= 1u8 << b;
            }
        }
        mask
    }

    #[inline]
    pub fn tile_settled_banks_mask(&self, tile_idx: u32) -> u8 {
        let Some(e) = self.entries.get(tile_idx as usize) else {
            return 0;
        };
        let mut mask = 0u8;
        for (b, &slot) in e.settled_slots.iter().enumerate() {
            if slot != UNALLOCATED_SLOT {
                mask |= 1u8 << b;
            }
        }
        mask
    }

    pub fn canvas_dims(&self) -> (u32, u32) {
        (self.canvas_width, self.canvas_height)
    }

    pub fn grid_dims(&self) -> (u32, u32) {
        (self.grid_w, self.grid_h)
    }

    pub fn total_tiles(&self) -> u32 {
        self.grid_w * self.grid_h
    }

    pub fn tile_index(&self, coord: TileCoord) -> Option<u32> {
        if coord.tx < self.grid_w && coord.ty < self.grid_h {
            Some(coord.ty * self.grid_w + coord.tx)
        } else {
            None
        }
    }

    pub fn tile_coord(&self, idx: u32) -> TileCoord {
        TileCoord {
            tx: idx % self.grid_w,
            ty: idx / self.grid_w,
        }
    }

    pub fn pool_generation(&self) -> u64 {
        self.pool_generation
    }

    /// See the `content_epoch` field: changes when tile contents are replaced without a dab.
    pub fn content_epoch(&self) -> u64 {
        self.content_epoch
    }

    pub(crate) fn bump_content_epoch(&mut self) {
        self.content_epoch = self.content_epoch.wrapping_add(1);
    }

    /// Unique bind-group cache key covering pool generation + all ping-pong read indices.
    pub fn pool_state_key(&self) -> (u64, usize, usize, [usize; MAX_SLOT_BANKS]) {
        (
            self.pool_generation,
            self.fluid_half_read_idx(),
            self.fluid_full_read_idx(),
            [
                self.wet_conc_read_idx(0),
                self.wet_conc_read_idx(1),
                self.wet_conc_read_idx(2),
                self.wet_conc_read_idx(3),
            ],
        )
    }

    pub fn tile_table_buffer(&self) -> &wgpu::Buffer {
        &self.tile_table_buffer
    }

    pub fn active_tiles(&self) -> &[u32] {
        &self.active_tiles
    }

    pub fn active_tiles_buffer(&self) -> &wgpu::Buffer {
        &self.active_tiles_buffer
    }

    pub fn pigment_active_tiles(&self) -> &[u32] {
        &self.pigment_active_tiles
    }

    pub fn pigment_active_tiles_buffer(&self) -> &wgpu::Buffer {
        &self.pigment_active_tiles_buffer
    }

    pub fn dirty_tiles_buffer(&self) -> &wgpu::Buffer {
        &self.dirty_tiles_buffer
    }

    pub fn entries(&self) -> &[GpuTileEntry] {
        &self.entries
    }

    pub fn fluid_half_read_buffer(&self) -> &wgpu::Buffer {
        self.fluid_half
            .as_ref()
            .map(PingPongSlabPool::read_buffer)
            .unwrap_or(&self.dummy_read)
    }

    pub fn fluid_half_write_buffer(&self) -> &wgpu::Buffer {
        self.fluid_half
            .as_ref()
            .map(PingPongSlabPool::write_buffer)
            .unwrap_or(&self.dummy_write)
    }

    pub fn fluid_half_read_idx(&self) -> usize {
        self.fluid_half
            .as_ref()
            .map_or(0, PingPongSlabPool::read_idx)
    }

    pub fn swap_fluid_half(&mut self) {
        if let Some(p) = self.fluid_half.as_mut() {
            p.swap();
        }
    }

    pub fn fluid_full_read_buffer(&self) -> &wgpu::Buffer {
        self.fluid_full
            .as_ref()
            .map(PingPongSlabPool::read_buffer)
            .unwrap_or(&self.dummy_read)
    }

    pub fn fluid_full_write_buffer(&self) -> &wgpu::Buffer {
        self.fluid_full
            .as_ref()
            .map(PingPongSlabPool::write_buffer)
            .unwrap_or(&self.dummy_write)
    }

    pub fn fluid_full_read_idx(&self) -> usize {
        self.fluid_full
            .as_ref()
            .map_or(0, PingPongSlabPool::read_idx)
    }

    pub fn fluid_water_f32_read_buffer(&self) -> &wgpu::Buffer {
        self.fluid_water_f32
            .as_ref()
            .map(PingPongSlabPool::read_buffer)
            .unwrap_or(&self.dummy_read)
    }

    pub fn fluid_water_f32_write_buffer(&self) -> &wgpu::Buffer {
        self.fluid_water_f32
            .as_ref()
            .map(PingPongSlabPool::write_buffer)
            .unwrap_or(&self.dummy_write)
    }

    pub fn fluid_water_f32_read_idx(&self) -> usize {
        self.fluid_water_f32
            .as_ref()
            .map_or(0, PingPongSlabPool::read_idx)
    }

    pub fn swap_fluid_full(&mut self) {
        if let Some(p) = self.fluid_full.as_mut() {
            p.swap();
        }
        if let Some(p) = self.fluid_water_f32.as_mut() {
            p.swap();
        }
    }

    pub fn wet_conc_read_buffer(&self, bank: usize) -> &wgpu::Buffer {
        let b = bank.min(MAX_SLOT_BANKS - 1);
        self.wet_conc_banks[b]
            .as_ref()
            .map(PingPongSlabPool::read_buffer)
            .unwrap_or(&self.dummy_read)
    }

    pub fn wet_conc_write_buffer(&self, bank: usize) -> &wgpu::Buffer {
        let b = bank.min(MAX_SLOT_BANKS - 1);
        self.wet_conc_banks[b]
            .as_ref()
            .map(PingPongSlabPool::write_buffer)
            .unwrap_or(&self.dummy_write)
    }

    pub fn wet_conc_read_idx(&self, bank: usize) -> usize {
        let b = bank.min(MAX_SLOT_BANKS - 1);
        self.wet_conc_banks[b]
            .as_ref()
            .map_or(0, PingPongSlabPool::read_idx)
    }

    pub fn swap_wet_conc_bank(&mut self, bank: usize) {
        if let Some(Some(p)) = self.wet_conc_banks.get_mut(bank) {
            p.swap();
        }
    }

    pub fn settled_buffer(&self, bank: usize) -> &wgpu::Buffer {
        let b = bank.min(MAX_SLOT_BANKS - 1);
        self.settled_conc_banks[b]
            .as_ref()
            .map(SingleSlabPool::buffer)
            .unwrap_or(&self.dummy_write)
    }

    pub fn graphite_buffer(&self) -> &wgpu::Buffer {
        self.graphite
            .as_ref()
            .map(SingleSlabPool::buffer)
            .unwrap_or(&self.dummy_graphite)
    }

    /// 4-bit mask of pigment banks (`0..4`) that currently have any live wet tile allocated.
    pub fn active_wet_banks_mask(&self) -> u8 {
        let mut mask = 0u8;
        for (b, bank) in self.wet_conc_banks.iter().enumerate() {
            if bank.as_ref().is_some_and(|p| p.live_tiles() > 0) {
                mask |= 1u8 << b;
            }
        }
        mask
    }

    /// 4-bit mask of pigment banks (`0..4`) that currently have any live settled tile allocated.
    pub fn active_settled_banks_mask(&self) -> u8 {
        let mut mask = 0u8;
        for (b, bank) in self.settled_conc_banks.iter().enumerate() {
            if bank.as_ref().is_some_and(|p| p.live_tiles() > 0) {
                mask |= 1u8 << b;
            }
        }
        mask
    }

    pub fn has_any_graphite(&self) -> bool {
        self.graphite.as_ref().is_some_and(|g| g.live_tiles() > 0)
    }

    /// Masking-fluid reserve buffer (or a distinct dummy when no tile holds a mask).
    pub fn mask_buffer(&self) -> &wgpu::Buffer {
        self.mask
            .as_ref()
            .map(SingleSlabPool::buffer)
            .unwrap_or(&self.dummy_mask)
    }

    /// `true` when any tile on this layer holds a masking-fluid reserve (ADR-0009).
    pub fn has_any_mask(&self) -> bool {
        self.mask.as_ref().is_some_and(|m| m.live_tiles() > 0)
    }

    pub fn has_any_paint(&self) -> bool {
        !self.active_tiles.is_empty()
            || self.dry_rt.live_tiles() > 0
            || self.active_settled_banks_mask() != 0
    }

    /// Pre-reserve additional capacity for a channel family in ONE allocation (avoids
    /// repeated geometric doublings and 2x VRAM spikes inside a single `CommandEncoder`).
    pub fn reserve_channel_family(
        &mut self,
        family: TileChannelFamily,
        additional: u32,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) {
        if additional == 0 {
            return;
        }
        let mut counts = ChannelRestoreCounts::default();
        match family {
            TileChannelFamily::FluidHalf => counts.fluid_half = additional,
            TileChannelFamily::FluidFull => counts.fluid_full = additional,
            TileChannelFamily::WetConcBank(b) if (b as usize) < MAX_SLOT_BANKS => {
                counts.wet[b as usize] = additional;
            }
            TileChannelFamily::SettledConcBank(b) if (b as usize) < MAX_SLOT_BANKS => {
                counts.settled[b as usize] = additional;
            }
            TileChannelFamily::DryRt => counts.dry_rt = additional,
            TileChannelFamily::Graphite => counts.graphite = additional,
            TileChannelFamily::Mask => counts.mask = additional,
            _ => return,
        }
        self.pre_reserve_channels_for_restore(&counts, device, encoder);
    }

    /// Pre-reserve exact missing fluid and pigment-bank slots for a batch of tiles in one pass.
    pub fn reserve_wet_tiles_with_banks(
        &mut self,
        tiles: &[u32],
        bank_mask: u8,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) {
        if tiles.is_empty() {
            return;
        }
        let mut counts = ChannelRestoreCounts::default();
        let mut seen = TileBitset::new();
        for &tile_idx in tiles {
            let Some(e) = self.entries.get(tile_idx as usize) else {
                continue;
            };
            if !seen.insert(tile_idx) {
                continue;
            }
            if e.fluid_half_slot == UNALLOCATED_SLOT {
                counts.fluid_half += 1;
            }
            if e.fluid_full_slot == UNALLOCATED_SLOT {
                counts.fluid_full += 1;
            }
            let mut eff_mask = bank_mask;
            for (b, &slot) in e.settled_slots.iter().enumerate() {
                if slot != UNALLOCATED_SLOT {
                    eff_mask |= 1u8 << b;
                }
            }
            for b in 0..MAX_SLOT_BANKS {
                if (eff_mask & (1u8 << b)) != 0 {
                    if e.wet_conc_slots[b] == UNALLOCATED_SLOT {
                        counts.wet[b] += 1;
                    }
                    if e.settled_slots[b] == UNALLOCATED_SLOT {
                        counts.settled[b] += 1;
                    }
                }
            }
        }
        self.pre_reserve_channels_for_restore(&counts, device, encoder);
    }

    /// Allocate a `DryRt` slot WITHOUT zero-clearing when the caller immediately overwrites
    /// all 4096 pixels via `bake_dry_tiles` (which honors `TILE_FLAG_DRY_RT_NEEDS_INIT`).
    pub fn ensure_dry_rt_uninitialized(
        &mut self,
        tile_idx: u32,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) {
        let Some(e) = self.entries.get(tile_idx as usize) else {
            return;
        };
        if e.dry_rt_slot != UNALLOCATED_SLOT {
            return;
        }
        match self.dry_rt.allocate_uninitialized(device, encoder) {
            Ok((handle, r)) => {
                let entry = &mut self.entries[tile_idx as usize];
                entry.dry_rt_slot = handle;
                entry.flags |= TILE_FLAG_DRY_RT_NEEDS_INIT | TILE_FLAG_HAS_DRY_PAINT;
                self.mark_tile_table_entry_dirty(tile_idx as usize);
                if r {
                    self.pool_generation = self.pool_generation.wrapping_add(1);
                }
            }
            Err(err) => {
                log::error!("failed to allocate DryRt tile {tile_idx}: {err}");
            }
        }
    }

    /// Ensure a specific independent channel family is allocated for `tile_idx`.
    pub fn ensure_channel_family(
        &mut self,
        tile_idx: u32,
        family: TileChannelFamily,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) {
        if (tile_idx as usize) >= self.entries.len() {
            return;
        }
        let ti = tile_idx as usize;
        let cap_8k = self.cap_8k();
        let cap_16k = self.cap_16k();
        let cap_32k = self.cap_32k();
        let cap_mask = self.cap_mask();
        let mut realloc = false;
        let mut entry_dirty = false;
        match family {
            TileChannelFamily::FluidHalf => {
                if self.entries[ti].fluid_half_slot == UNALLOCATED_SLOT {
                    if self.fluid_half.is_none() {
                        realloc = true;
                    }
                    let pool = self.fluid_half.get_or_insert_with(|| {
                        PingPongSlabPool::new(
                            device,
                            "fluid_half_a",
                            "fluid_half_b",
                            FLUID_HALF_TILE_BYTES,
                            32,
                            cap_8k,
                        )
                    });
                    match pool.allocate(device, encoder) {
                        Ok((slot, r)) => {
                            self.entries[ti].fluid_half_slot = slot;
                            realloc |= r;
                            entry_dirty = true;
                        }
                        Err(err) => {
                            log::error!("failed to allocate FluidHalf tile {tile_idx}: {err}");
                        }
                    }
                }
            }
            TileChannelFamily::FluidFull => {
                if self.entries[ti].fluid_full_slot == UNALLOCATED_SLOT {
                    if self.fluid_full.is_none() || self.fluid_water_f32.is_none() {
                        realloc = true;
                    }
                    let ff_pool = self.fluid_full.get_or_insert_with(|| {
                        PingPongSlabPool::new(
                            device,
                            "fluid_full_a",
                            "fluid_full_b",
                            FLUID_FULL_TILE_BYTES,
                            32,
                            cap_16k,
                        )
                    });
                    let f32_pool = self.fluid_water_f32.get_or_insert_with(|| {
                        PingPongSlabPool::new(
                            device,
                            "fluid_water_f32_a",
                            "fluid_water_f32_b",
                            FLUID_WATER_F32_TILE_BYTES,
                            32,
                            cap_32k,
                        )
                    });
                    match (
                        ff_pool.allocate(device, encoder),
                        f32_pool.allocate(device, encoder),
                    ) {
                        (Ok((slot, r)), Ok((slot_f32, r_f32))) => {
                            debug_assert_eq!(
                                slot, slot_f32,
                                "fluid_water_f32 slot must remain lockstep with fluid_full_slot"
                            );
                            self.entries[ti].fluid_full_slot = slot;
                            realloc |= r | r_f32;
                            entry_dirty = true;
                        }
                        (Ok((slot, r)), Err(err)) => {
                            ff_pool.free(slot);
                            realloc |= r;
                            log::error!("failed to allocate FluidWaterF32 tile {tile_idx}: {err}");
                        }
                        (Err(err), Ok((slot_f32, r_f32))) => {
                            f32_pool.free(slot_f32);
                            realloc |= r_f32;
                            log::error!("failed to allocate FluidFull tile {tile_idx}: {err}");
                        }
                        (Err(err), Err(_)) => {
                            log::error!("failed to allocate FluidFull tile {tile_idx}: {err}");
                        }
                    }
                }
            }
            TileChannelFamily::WetConcBank(bank) if (bank as usize) < MAX_SLOT_BANKS => {
                const LABELS_A: [&str; MAX_SLOT_BANKS] = [
                    "wet_conc_bank0_a",
                    "wet_conc_bank1_a",
                    "wet_conc_bank2_a",
                    "wet_conc_bank3_a",
                ];
                const LABELS_B: [&str; MAX_SLOT_BANKS] = [
                    "wet_conc_bank0_b",
                    "wet_conc_bank1_b",
                    "wet_conc_bank2_b",
                    "wet_conc_bank3_b",
                ];
                let b = bank as usize;
                if self.entries[ti].wet_conc_slots[b] == UNALLOCATED_SLOT {
                    if self.wet_conc_banks[b].is_none() {
                        realloc = true;
                    }
                    let pool = self.wet_conc_banks[b].get_or_insert_with(|| {
                        PingPongSlabPool::new(
                            device,
                            LABELS_A[b],
                            LABELS_B[b],
                            CONC_BANK_TILE_BYTES,
                            32,
                            cap_32k,
                        )
                    });
                    match pool.allocate(device, encoder) {
                        Ok((slot, r)) => {
                            self.entries[ti].wet_conc_slots[b] = slot;
                            realloc |= r;
                            entry_dirty = true;
                            self.active_tiles_dirty = true;
                        }
                        Err(err) => {
                            log::error!(
                                "failed to allocate WetConcBank({b}) tile {tile_idx}: {err}"
                            );
                        }
                    }
                }
            }
            TileChannelFamily::SettledConcBank(bank) if (bank as usize) < MAX_SLOT_BANKS => {
                const LABELS: [&str; MAX_SLOT_BANKS] = [
                    "settled_conc_bank0",
                    "settled_conc_bank1",
                    "settled_conc_bank2",
                    "settled_conc_bank3",
                ];
                let b = bank as usize;
                if self.entries[ti].settled_slots[b] == UNALLOCATED_SLOT {
                    if self.settled_conc_banks[b].is_none() {
                        realloc = true;
                    }
                    let pool = self.settled_conc_banks[b].get_or_insert_with(|| {
                        SingleSlabPool::new(device, LABELS[b], CONC_BANK_TILE_BYTES, 32, cap_32k)
                    });
                    match pool.allocate(device, encoder) {
                        Ok((slot, r)) => {
                            self.entries[ti].settled_slots[b] = slot;
                            realloc |= r;
                            entry_dirty = true;
                        }
                        Err(err) => {
                            log::error!(
                                "failed to allocate SettledConcBank({b}) tile {tile_idx}: {err}"
                            );
                        }
                    }
                }
            }
            TileChannelFamily::DryRt => {
                if self.entries[ti].dry_rt_slot == UNALLOCATED_SLOT {
                    match self.dry_rt.allocate(device, encoder) {
                        Ok((handle, r)) => {
                            let entry = &mut self.entries[ti];
                            entry.dry_rt_slot = handle;
                            entry.flags |= TILE_FLAG_DRY_RT_NEEDS_INIT | TILE_FLAG_HAS_DRY_PAINT;
                            realloc |= r;
                            entry_dirty = true;
                        }
                        Err(err) => {
                            log::error!("failed to allocate DryRt tile {tile_idx}: {err}");
                        }
                    }
                }
            }
            TileChannelFamily::Graphite if self.entries[ti].graphite_slot == UNALLOCATED_SLOT => {
                if self.graphite.is_none() {
                    realloc = true;
                }
                let pool = self.graphite.get_or_insert_with(|| {
                    SingleSlabPool::new(device, "graphite_rg16f", GRAPHITE_TILE_BYTES, 32, cap_16k)
                });
                match pool.allocate(device, encoder) {
                    Ok((slot, r)) => {
                        let entry = &mut self.entries[ti];
                        entry.graphite_slot = slot;
                        entry.flags |= TILE_FLAG_HAS_GRAPHITE | TILE_FLAG_DIRTY_COMPOSITE;
                        realloc |= r;
                        entry_dirty = true;
                    }
                    Err(err) => {
                        log::error!("failed to allocate Graphite tile {tile_idx}: {err}");
                    }
                }
            }
            TileChannelFamily::Mask if self.entries[ti].mask_slot == UNALLOCATED_SLOT => {
                if self.mask.is_none() {
                    realloc = true;
                }
                let pool = self.mask.get_or_insert_with(|| {
                    SingleSlabPool::new(device, "masking_fluid_r8", MASK_TILE_BYTES, 32, cap_mask)
                });
                match pool.allocate(device, encoder) {
                    Ok((slot, r)) => {
                        let entry = &mut self.entries[ti];
                        entry.mask_slot = slot;
                        entry.flags |= TILE_FLAG_HAS_MASK | TILE_FLAG_DIRTY_COMPOSITE;
                        realloc |= r;
                        entry_dirty = true;
                    }
                    Err(err) => {
                        log::error!("failed to allocate Mask tile {tile_idx}: {err}");
                    }
                }
            }
            _ => {}
        }
        if entry_dirty {
            self.mark_tile_table_entry_dirty(ti);
        }
        if realloc {
            self.pool_generation = self.pool_generation.wrapping_add(1);
        }
    }

    /// Ensure a tile has wet fluid channels + every pigment bank in `bank_mask` (plus any bank
    /// already present in `settled_slots` on this tile so rewetting & lifting always work).
    /// When `bank_mask == 0` and the tile holds no settled pigment (clean water / pre-wet sheet),
    /// allocates ONLY fluid channels (`FluidHalf` + `FluidFull` + `FluidWaterF32`), keeping
    /// pigment bank slabs lazily unallocated until pigment actually arrives.
    pub fn ensure_wet_tile_with_banks(
        &mut self,
        tile_idx: u32,
        bank_mask: u8,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) {
        if (tile_idx as usize) >= self.entries.len() {
            return;
        }
        self.ensure_channel_family(tile_idx, TileChannelFamily::FluidHalf, device, encoder);
        self.ensure_channel_family(tile_idx, TileChannelFamily::FluidFull, device, encoder);

        let mut eff_mask = bank_mask;
        let existing_settled = self.entries[tile_idx as usize].settled_slots;
        for (b, &slot) in existing_settled.iter().enumerate() {
            if slot != UNALLOCATED_SLOT {
                eff_mask |= 1u8 << b;
            }
        }

        for b in 0..MAX_SLOT_BANKS {
            if (eff_mask & (1u8 << b)) != 0 {
                self.ensure_channel_family(
                    tile_idx,
                    TileChannelFamily::WetConcBank(b as u8),
                    device,
                    encoder,
                );
                self.ensure_channel_family(
                    tile_idx,
                    TileChannelFamily::SettledConcBank(b as u8),
                    device,
                    encoder,
                );
            }
        }

        let entry = &mut self.entries[tile_idx as usize];
        if (entry.flags & TILE_FLAG_ACTIVE_WET) == 0 {
            entry.flags |= TILE_FLAG_ACTIVE_WET | TILE_FLAG_DIRTY_COMPOSITE;
            self.mark_tile_table_entry_dirty(tile_idx as usize);
        }
        if self.active_set.insert(tile_idx) {
            self.active_tiles.push(tile_idx);
            self.active_tiles_dirty = true;
        }
        self.dirty_tiles.insert(tile_idx);
    }

    /// Ensure a tile has wet simulation channels for all currently active pigment banks on this layer.
    pub fn ensure_wet_tile(
        &mut self,
        tile_idx: u32,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) {
        let mask = self.active_wet_banks_mask() | self.active_settled_banks_mask();
        self.ensure_wet_tile_with_banks(tile_idx, mask, device, encoder);
    }

    /// Lazily allocate ONLY the sparse `64x64` `RG16F` graphite channel (16 KiB/tile) on `tile_idx`.
    /// Never allocates fluid, watercolor concentration, or `dry_RT`!
    pub fn ensure_graphite_tile(
        &mut self,
        tile_idx: u32,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) {
        if (tile_idx as usize) >= self.entries.len() {
            return;
        }
        self.ensure_channel_family(tile_idx, TileChannelFamily::Graphite, device, encoder);
        self.dirty_tiles.insert(tile_idx);
    }

    /// Lazily allocate ONLY the sparse `64x64` `R8` masking-fluid channel (4 KiB/tile) on
    /// `tile_idx` (zero-initialised: no reserve until a masking-fluid dab writes coverage).
    pub fn ensure_mask_tile(
        &mut self,
        tile_idx: u32,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) {
        if (tile_idx as usize) >= self.entries.len() {
            return;
        }
        self.ensure_channel_family(tile_idx, TileChannelFamily::Mask, device, encoder);
        self.dirty_tiles.insert(tile_idx);
    }

    /// Tile indices that currently hold a masking-fluid slot.
    pub fn mask_tile_indices(&self) -> Vec<u32> {
        self.entries
            .iter()
            .enumerate()
            .filter(|(_, e)| e.mask_slot != UNALLOCATED_SLOT)
            .map(|(i, _)| i as u32)
            .collect()
    }

    /// Clear `TILE_FLAG_DRY_RT_NEEDS_INIT` after `bake_dry.wgsl` has written valid `(R, T)` pairs.
    pub fn mark_dry_rt_initialized(&mut self, tile_indices: &[u32]) {
        for &idx in tile_indices {
            if let Some(e) = self.entries.get_mut(idx as usize) {
                if (e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) != 0 {
                    e.flags &= !TILE_FLAG_DRY_RT_NEEDS_INIT;
                    self.mark_tile_table_entry_dirty(idx as usize);
                }
            }
        }
    }

    /// Free transient wet fluid/wet-conc slots across all 4 banks for a tile that has dried cleanly,
    /// retaining `settled_slots`, `dry_RT`, and `graphite`.
    pub fn retire_wet_tile(&mut self, tile_idx: u32) {
        let Some(entry) = self.entries.get_mut(tile_idx as usize) else {
            return;
        };
        if entry.fluid_half_slot != UNALLOCATED_SLOT {
            if let Some(pool) = self.fluid_half.as_mut() {
                pool.free(entry.fluid_half_slot);
            }
            entry.fluid_half_slot = UNALLOCATED_SLOT;
        }
        if entry.fluid_full_slot != UNALLOCATED_SLOT {
            if let Some(pool) = self.fluid_full.as_mut() {
                pool.free(entry.fluid_full_slot);
            }
            if let Some(pool) = self.fluid_water_f32.as_mut() {
                pool.free(entry.fluid_full_slot);
            }
            entry.fluid_full_slot = UNALLOCATED_SLOT;
        }
        for b in 0..MAX_SLOT_BANKS {
            if entry.wet_conc_slots[b] != UNALLOCATED_SLOT {
                if let Some(pool) = self.wet_conc_banks[b].as_mut() {
                    pool.free(entry.wet_conc_slots[b]);
                }
                entry.wet_conc_slots[b] = UNALLOCATED_SLOT;
            }
        }
        entry.flags &= !TILE_FLAG_ACTIVE_WET;
        entry.flags |= TILE_FLAG_DIRTY_COMPOSITE;
        self.mark_tile_table_entry_dirty(tile_idx as usize);

        if self.active_set.remove(tile_idx) {
            if let Some(pos) = self.active_tiles.iter().position(|&v| v == tile_idx) {
                self.active_tiles.swap_remove(pos);
            }
            self.active_tiles_dirty = true;
        }
        self.dirty_tiles.insert(tile_idx);
    }

    /// Release all `settled_slots` across all 4 banks for `tile_indices` (used after full consolidation
    /// into `dry_RT` during `merge_layer_down`).
    pub fn clear_settled_slots(&mut self, tile_indices: &[u32]) {
        for &tile_idx in tile_indices {
            let mut changed = false;
            if let Some(entry) = self.entries.get_mut(tile_idx as usize) {
                for b in 0..MAX_SLOT_BANKS {
                    if entry.settled_slots[b] != UNALLOCATED_SLOT {
                        if let Some(pool) = self.settled_conc_banks[b].as_mut() {
                            pool.free(entry.settled_slots[b]);
                        }
                        entry.settled_slots[b] = UNALLOCATED_SLOT;
                        changed = true;
                    }
                }
                self.dirty_tiles.insert(tile_idx);
            }
            if changed {
                self.mark_tile_table_entry_dirty(tile_idx as usize);
            }
        }
    }

    /// Release empty settled pigment bank slots on `tile_idx` whose bit is NOT set in
    /// `non_empty_bank_mask` (`bit b = bank b still has nonzero settled pigment mass`).
    /// Returns the number of settled bank slots freed on this tile.
    pub fn release_empty_settled_banks(&mut self, tile_idx: u32, non_empty_bank_mask: u8) -> u32 {
        let Some(entry) = self.entries.get_mut(tile_idx as usize) else {
            return 0;
        };
        let mut released = 0u32;
        for b in 0..MAX_SLOT_BANKS {
            if (non_empty_bank_mask & (1u8 << b)) == 0 && entry.settled_slots[b] != UNALLOCATED_SLOT
            {
                if let Some(pool) = self.settled_conc_banks[b].as_mut() {
                    pool.free(entry.settled_slots[b]);
                }
                entry.settled_slots[b] = UNALLOCATED_SLOT;
                self.dirty_tiles.insert(tile_idx);
                released += 1;
            }
        }
        if released > 0 {
            self.mark_tile_table_entry_dirty(tile_idx as usize);
        }
        released
    }

    /// Compact/drop completely empty settled pigment bank slab pools (`live_tiles() == 0`)
    /// to reclaim VRAM once settled pigment has been completely lifted or consolidated.
    pub fn compact_empty_settled_pools(&mut self) -> bool {
        let mut dropped = false;
        for bank in &mut self.settled_conc_banks {
            if bank.as_ref().is_some_and(|p| p.live_tiles() == 0) {
                *bank = None;
                dropped = true;
            }
        }
        if dropped {
            self.pool_generation = self.pool_generation.wrapping_add(1);
        }
        dropped
    }

    /// Compact/drop completely empty transient wet fluid/wet-conc slab pools to reclaim VRAM (ADR-0003).
    pub fn compact_empty_wet_pools(&mut self) {
        let mut dropped = false;
        // Drop any individual wet pigment bank pool whose live count reached 0, even while
        // other tiles remain wet (e.g. a secondary pigment dried while another wash is active).
        for bank in &mut self.wet_conc_banks {
            if bank.as_ref().is_some_and(|p| p.live_tiles() == 0) {
                *bank = None;
                dropped = true;
            }
        }
        if self.active_tiles.is_empty() {
            if self
                .fluid_half
                .as_ref()
                .is_some_and(|p| p.live_tiles() == 0)
            {
                self.fluid_half = None;
                dropped = true;
            }
            if self
                .fluid_full
                .as_ref()
                .is_some_and(|p| p.live_tiles() == 0)
            {
                self.fluid_full = None;
                dropped = true;
            }
            if self
                .fluid_water_f32
                .as_ref()
                .is_some_and(|p| p.live_tiles() == 0)
            {
                self.fluid_water_f32 = None;
                dropped = true;
            }
        }
        if dropped {
            self.pool_generation = self.pool_generation.wrapping_add(1);
        }
    }

    /// Drop EVERY completely empty pool/slab across wet, settled, `DryRt`, `graphite`, and `mask`
    /// (`live_tiles() == 0`) to reclaim idle VRAM after undo, lift, erase, or clear.
    pub fn compact_empty_pools(&mut self) -> bool {
        let prev_gen = self.pool_generation;
        self.compact_empty_wet_pools();
        let mut dropped = self.pool_generation != prev_gen;
        dropped |= self.compact_empty_settled_pools();
        let mut extra = self.dry_rt.compact_empty_slabs();
        if self.graphite.as_ref().is_some_and(|p| p.live_tiles() == 0) {
            self.graphite = None;
            extra = true;
        }
        if self.mask.as_ref().is_some_and(|p| p.live_tiles() == 0) {
            self.mask = None;
            extra = true;
        }
        if extra {
            self.pool_generation = self.pool_generation.wrapping_add(1);
            dropped = true;
        }
        dropped
    }

    /// Cheap check whether any active `settled_conc` slab pool qualifies for hysteretic shrinking
    /// (`capacity >= 512 && live > 0 && live * 4 <= capacity`), avoiding unused `CommandEncoder`s.
    pub fn needs_settled_pool_shrink(&self) -> bool {
        for p in self.settled_conc_banks.iter().flatten() {
            let live = p.live_tiles();
            if p.capacity >= 512 && live > 0 && live.saturating_mul(4) <= p.capacity {
                let target = live
                    .saturating_mul(2)
                    .max(256)
                    .next_power_of_two()
                    .min(p.max_tiles);
                if target < p.capacity {
                    return true;
                }
            }
        }
        false
    }

    /// Cheap check whether any active wet or settled slab pool qualifies for hysteretic shrinking
    /// (`capacity >= 512 && live > 0 && live * 4 <= capacity`), avoiding unused `CommandEncoder`s.
    pub fn needs_wet_pool_shrink(&self) -> bool {
        let qualifies = |live: u32, cap: u32, max_tiles: u32| -> bool {
            if cap < 512 || live == 0 || live.saturating_mul(4) > cap {
                return false;
            }
            live.saturating_mul(2)
                .max(256)
                .next_power_of_two()
                .min(max_tiles)
                < cap
        };
        if let Some(p) = self.fluid_half.as_ref() {
            if qualifies(p.live_tiles(), p.capacity, p.max_tiles) {
                return true;
            }
        }
        if let Some(p) = self.fluid_full.as_ref() {
            if qualifies(p.live_tiles(), p.capacity, p.max_tiles) {
                return true;
            }
        }
        for p in self.wet_conc_banks.iter().flatten() {
            if qualifies(p.live_tiles(), p.capacity, p.max_tiles) {
                return true;
            }
        }
        self.needs_settled_pool_shrink()
    }

    /// Hysteretic `settled_conc` slab shrink: when empty settled halo slots are released (e.g.
    /// after drying or lifting) and live tiles drop below 25% of slab capacity (`cap >= 512`),
    /// compact surviving tiles into a smaller slab (`>= 2x live` headroom, floor 256) so settled
    /// pigment banks reclaim idle VRAM without thrashing.
    pub fn maybe_shrink_settled_pools(
        &mut self,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) -> bool {
        const MIN_SHRINK_CAP: u32 = 256;
        const TRIGGER_CAP: u32 = 512;
        let mut shrunk = false;

        for b in 0..MAX_SLOT_BANKS {
            if let Some(pool) = self.settled_conc_banks[b].as_mut() {
                let live = pool.live_tiles();
                if pool.capacity < TRIGGER_CAP
                    || live == 0
                    || live.saturating_mul(4) > pool.capacity
                {
                    continue;
                }
                let new_cap = live
                    .saturating_mul(2)
                    .max(MIN_SHRINK_CAP)
                    .next_power_of_two()
                    .min(pool.max_tiles);
                if new_cap >= pool.capacity {
                    continue;
                }
                let size = new_cap as u64 * pool.tile_bytes;
                let new_buf = SingleSlabPool::create_buffer(device, pool.label, size);
                let mut next_slot = 0u32;
                let mut dirty_lo = usize::MAX;
                let mut dirty_hi = 0usize;
                for (ti, e) in self.entries.iter_mut().enumerate() {
                    if e.settled_slots[b] != UNALLOCATED_SLOT {
                        let old_off = e.settled_slots[b] as u64 * pool.tile_bytes;
                        let new_off = next_slot as u64 * pool.tile_bytes;
                        encoder.copy_buffer_to_buffer(
                            &pool.buffer,
                            old_off,
                            &new_buf,
                            new_off,
                            pool.tile_bytes,
                        );
                        e.settled_slots[b] = next_slot;
                        dirty_lo = dirty_lo.min(ti);
                        dirty_hi = dirty_hi.max(ti);
                        next_slot += 1;
                    }
                }
                pool.buffer = new_buf;
                pool.capacity = new_cap;
                pool.next_fresh = next_slot;
                pool.free_list.clear();
                if dirty_lo <= dirty_hi {
                    self.mark_tile_table_entry_dirty(dirty_lo);
                    self.mark_tile_table_entry_dirty(dirty_hi);
                }
                shrunk = true;
            }
        }
        if shrunk {
            self.pool_generation = self.pool_generation.wrapping_add(1);
        }
        shrunk
    }

    /// Hysteretic wet-slab shrink: when a large wet wash (e.g. 4K full-wet = 4096 tiles) dries
    /// down below 25% of slab capacity (`capacity >= 512 && live * 4 <= capacity`), compact live
    /// slots into a smaller buffer (`>= 2x live` headroom, floor 256 tiles) so active painting
    /// never thrashes while reclaiming hundreds of MiB of VRAM during gradual drying.
    pub fn maybe_shrink_wet_pools(
        &mut self,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) -> bool {
        const MIN_SHRINK_CAP: u32 = 256;
        const TRIGGER_CAP: u32 = 512;
        let mut shrunk = false;

        let target_cap_for = |live: u32, cap: u32, max_tiles: u32| -> Option<u32> {
            if cap < TRIGGER_CAP || live == 0 || live.saturating_mul(4) > cap {
                return None;
            }
            let target = live
                .saturating_mul(2)
                .max(MIN_SHRINK_CAP)
                .next_power_of_two()
                .min(max_tiles);
            (target < cap).then_some(target)
        };

        // 1. `fluid_half`
        if let Some(pool) = self.fluid_half.as_mut() {
            let live = pool.live_tiles();
            if let Some(new_cap) = target_cap_for(live, pool.capacity, pool.max_tiles) {
                let size = new_cap as u64 * pool.tile_bytes;
                let new_a = SingleSlabPool::create_buffer(device, pool.label_a, size);
                let new_b = SingleSlabPool::create_buffer(device, pool.label_b, size);
                let mut next_slot = 0u32;
                let mut dirty_lo = usize::MAX;
                let mut dirty_hi = 0usize;
                for (ti, e) in self.entries.iter_mut().enumerate() {
                    if e.fluid_half_slot != UNALLOCATED_SLOT {
                        let old_off = e.fluid_half_slot as u64 * pool.tile_bytes;
                        let new_off = next_slot as u64 * pool.tile_bytes;
                        encoder.copy_buffer_to_buffer(
                            pool.read_buffer(),
                            old_off,
                            &new_a,
                            new_off,
                            pool.tile_bytes,
                        );
                        encoder.copy_buffer_to_buffer(
                            pool.write_buffer(),
                            old_off,
                            &new_b,
                            new_off,
                            pool.tile_bytes,
                        );
                        e.fluid_half_slot = next_slot;
                        dirty_lo = dirty_lo.min(ti);
                        dirty_hi = dirty_hi.max(ti);
                        next_slot += 1;
                    }
                }
                pool.buffers = [new_a, new_b];
                pool.read_idx = 0;
                pool.capacity = new_cap;
                pool.next_fresh = next_slot;
                pool.free_list.clear();
                if dirty_lo <= dirty_hi {
                    self.mark_tile_table_entry_dirty(dirty_lo);
                    self.mark_tile_table_entry_dirty(dirty_hi);
                }
                shrunk = true;
            }
        }

        // 2. Lockstep `fluid_full` + `fluid_water_f32` (MUST remap identically on `fluid_full_slot`)
        if let (Some(ff), Some(fw)) = (self.fluid_full.as_mut(), self.fluid_water_f32.as_mut()) {
            let live = ff.live_tiles();
            if let Some(new_cap) = target_cap_for(live, ff.capacity, ff.max_tiles) {
                let ff_size = new_cap as u64 * ff.tile_bytes;
                let fw_size = new_cap as u64 * fw.tile_bytes;
                let new_ff_a = SingleSlabPool::create_buffer(device, ff.label_a, ff_size);
                let new_ff_b = SingleSlabPool::create_buffer(device, ff.label_b, ff_size);
                let new_fw_a = SingleSlabPool::create_buffer(device, fw.label_a, fw_size);
                let new_fw_b = SingleSlabPool::create_buffer(device, fw.label_b, fw_size);
                let mut next_slot = 0u32;
                let mut dirty_lo = usize::MAX;
                let mut dirty_hi = 0usize;
                for (ti, e) in self.entries.iter_mut().enumerate() {
                    if e.fluid_full_slot != UNALLOCATED_SLOT {
                        let old_ff = e.fluid_full_slot as u64 * ff.tile_bytes;
                        let new_ff = next_slot as u64 * ff.tile_bytes;
                        encoder.copy_buffer_to_buffer(
                            ff.read_buffer(),
                            old_ff,
                            &new_ff_a,
                            new_ff,
                            ff.tile_bytes,
                        );
                        encoder.copy_buffer_to_buffer(
                            ff.write_buffer(),
                            old_ff,
                            &new_ff_b,
                            new_ff,
                            ff.tile_bytes,
                        );
                        let old_fw = e.fluid_full_slot as u64 * fw.tile_bytes;
                        let new_fw = next_slot as u64 * fw.tile_bytes;
                        encoder.copy_buffer_to_buffer(
                            fw.read_buffer(),
                            old_fw,
                            &new_fw_a,
                            new_fw,
                            fw.tile_bytes,
                        );
                        encoder.copy_buffer_to_buffer(
                            fw.write_buffer(),
                            old_fw,
                            &new_fw_b,
                            new_fw,
                            fw.tile_bytes,
                        );
                        e.fluid_full_slot = next_slot;
                        dirty_lo = dirty_lo.min(ti);
                        dirty_hi = dirty_hi.max(ti);
                        next_slot += 1;
                    }
                }
                ff.buffers = [new_ff_a, new_ff_b];
                ff.read_idx = 0;
                ff.capacity = new_cap;
                ff.next_fresh = next_slot;
                ff.free_list.clear();
                fw.buffers = [new_fw_a, new_fw_b];
                fw.read_idx = 0;
                fw.capacity = new_cap;
                fw.next_fresh = next_slot;
                fw.free_list.clear();
                if dirty_lo <= dirty_hi {
                    self.mark_tile_table_entry_dirty(dirty_lo);
                    self.mark_tile_table_entry_dirty(dirty_hi);
                }
                shrunk = true;
            }
        }

        // 3. Each `wet_conc_banks[b]`
        for b in 0..MAX_SLOT_BANKS {
            if let Some(pool) = self.wet_conc_banks[b].as_mut() {
                let live = pool.live_tiles();
                if let Some(new_cap) = target_cap_for(live, pool.capacity, pool.max_tiles) {
                    let size = new_cap as u64 * pool.tile_bytes;
                    let new_a = SingleSlabPool::create_buffer(device, pool.label_a, size);
                    let new_b = SingleSlabPool::create_buffer(device, pool.label_b, size);
                    let mut next_slot = 0u32;
                    let mut dirty_lo = usize::MAX;
                    let mut dirty_hi = 0usize;
                    for (ti, e) in self.entries.iter_mut().enumerate() {
                        if e.wet_conc_slots[b] != UNALLOCATED_SLOT {
                            let old_off = e.wet_conc_slots[b] as u64 * pool.tile_bytes;
                            let new_off = next_slot as u64 * pool.tile_bytes;
                            encoder.copy_buffer_to_buffer(
                                pool.read_buffer(),
                                old_off,
                                &new_a,
                                new_off,
                                pool.tile_bytes,
                            );
                            encoder.copy_buffer_to_buffer(
                                pool.write_buffer(),
                                old_off,
                                &new_b,
                                new_off,
                                pool.tile_bytes,
                            );
                            e.wet_conc_slots[b] = next_slot;
                            dirty_lo = dirty_lo.min(ti);
                            dirty_hi = dirty_hi.max(ti);
                            next_slot += 1;
                        }
                    }
                    pool.buffers = [new_a, new_b];
                    pool.read_idx = 0;
                    pool.capacity = new_cap;
                    pool.next_fresh = next_slot;
                    pool.free_list.clear();
                    if dirty_lo <= dirty_hi {
                        self.mark_tile_table_entry_dirty(dirty_lo);
                        self.mark_tile_table_entry_dirty(dirty_hi);
                    }
                    shrunk = true;
                }
            }
        }

        if shrunk {
            self.pool_generation = self.pool_generation.wrapping_add(1);
        }
        shrunk |= self.maybe_shrink_settled_pools(device, encoder);
        shrunk
    }

    pub fn mark_tile_dirty(&mut self, tile_idx: u32) {
        if (tile_idx as usize) < self.entries.len() {
            self.dirty_tiles.insert(tile_idx);
        }
    }

    pub fn mark_active_tiles_dirty(&mut self) {
        for &idx in &self.active_tiles {
            self.dirty_tiles.insert(idx);
        }
    }

    pub fn mark_all_tiles_dirty(&mut self) {
        self.dirty_tiles.fill_range(self.entries.len() as u32);
    }

    pub fn has_dirty_tiles(&self) -> bool {
        !self.dirty_tiles.is_empty()
    }

    /// Upload pending `tile_table` dirty range and `active_tiles` mutations to GPU buffers.
    pub fn sync_gpu_metadata(&mut self, queue: &wgpu::Queue) {
        if let Some((lo, hi)) = self.tile_table_dirty_range.take() {
            let clamped_hi = hi.min(self.entries.len().saturating_sub(1));
            if lo <= clamped_hi {
                let byte_off = (lo * std::mem::size_of::<GpuTileEntry>()) as u64;
                queue.write_buffer(
                    &self.tile_table_buffer,
                    byte_off,
                    bytemuck::cast_slice(&self.entries[lo..=clamped_hi]),
                );
            }
        }
        if self.active_tiles_dirty {
            if !self.active_tiles.is_empty() {
                queue.write_buffer(
                    &self.active_tiles_buffer,
                    0,
                    bytemuck::cast_slice(&self.active_tiles),
                );
            }
            self.pigment_active_tiles.clear();
            for &ti in &self.active_tiles {
                if self.entries[ti as usize]
                    .wet_conc_slots
                    .iter()
                    .any(|&s| s != UNALLOCATED_SLOT)
                {
                    self.pigment_active_tiles.push(ti);
                }
            }
            if !self.pigment_active_tiles.is_empty() {
                queue.write_buffer(
                    &self.pigment_active_tiles_buffer,
                    0,
                    bytemuck::cast_slice(&self.pigment_active_tiles),
                );
            }
            self.active_tiles_dirty = false;
        }
    }

    /// Temporarily restrict GPU `active_tiles_buffer`, `pigment_active_tiles_buffer`, and
    /// `TILE_FLAG_ACTIVE_WET` bits to `burst_tiles` during chunked `dry_instantly` convergence.
    /// Does not retire tiles or mutate `self.active_tiles`; caller must retire/sync afterward.
    pub fn upload_burst_active_subset(
        &mut self,
        queue: &wgpu::Queue,
        all_active: &[u32],
        keep_mask: &[bool],
        burst_tiles: &[u32],
        burst_pigment_tiles: &[u32],
    ) {
        for &ti in all_active {
            let idx = ti as usize;
            let want_wet = keep_mask.get(idx).copied().unwrap_or(false);
            let cur_wet = (self.entries[idx].flags & TILE_FLAG_ACTIVE_WET) != 0;
            if want_wet != cur_wet {
                if want_wet {
                    self.entries[idx].flags |= TILE_FLAG_ACTIVE_WET;
                } else {
                    self.entries[idx].flags &= !TILE_FLAG_ACTIVE_WET;
                }
                self.mark_tile_table_entry_dirty(idx);
            }
        }
        if let Some((lo, hi)) = self.tile_table_dirty_range.take() {
            let clamped_hi = hi.min(self.entries.len().saturating_sub(1));
            if lo <= clamped_hi {
                let byte_off = (lo * std::mem::size_of::<GpuTileEntry>()) as u64;
                queue.write_buffer(
                    &self.tile_table_buffer,
                    byte_off,
                    bytemuck::cast_slice(&self.entries[lo..=clamped_hi]),
                );
            }
        }
        if !burst_tiles.is_empty() {
            queue.write_buffer(
                &self.active_tiles_buffer,
                0,
                bytemuck::cast_slice(burst_tiles),
            );
        }
        if !burst_pigment_tiles.is_empty() {
            queue.write_buffer(
                &self.pigment_active_tiles_buffer,
                0,
                bytemuck::cast_slice(burst_pigment_tiles),
            );
        }
        self.active_tiles_dirty = true;
    }

    /// Drain dirty tiles into the GPU `dirty_tiles_buffer` and return count to dispatch.
    pub fn flush_dirty_tiles_to_gpu(&mut self, queue: &wgpu::Queue) -> u32 {
        self.flush_dirty_tiles_to_gpu_with_bounds(queue).0
    }

    /// Drain dirty tiles into the GPU `dirty_tiles_buffer` and return `(count, [min_x, min_y, max_x, max_y])`
    /// pixel bounding rect (half-open) so downstream mipmap regeneration only updates dirty regions!
    pub fn flush_dirty_tiles_to_gpu_with_bounds(&mut self, queue: &wgpu::Queue) -> (u32, [u32; 4]) {
        if self.dirty_tiles.is_empty() {
            return (0, [0, 0, 0, 0]);
        }
        self.dirty_tiles_scratch.clear();
        let gw = self.grid_w.max(1);
        let mut min_tx = u32::MAX;
        let mut min_ty = u32::MAX;
        let mut max_tx = 0u32;
        let mut max_ty = 0u32;
        // `TileBitset::drain_each` visits set bits in strictly ascending tile index order,
        // eliminating HashSet probing and `sort_unstable()`.
        let scratch = &mut self.dirty_tiles_scratch;
        self.dirty_tiles.drain_each(|ti| {
            let tx = ti % gw;
            let ty = ti / gw;
            if tx < min_tx {
                min_tx = tx;
            }
            if ty < min_ty {
                min_ty = ty;
            }
            if tx > max_tx {
                max_tx = tx;
            }
            if ty > max_ty {
                max_ty = ty;
            }
            scratch.push(ti);
        });
        queue.write_buffer(
            &self.dirty_tiles_buffer,
            0,
            bytemuck::cast_slice(&self.dirty_tiles_scratch),
        );
        let x0 = (min_tx * TILE_SIZE).min(self.canvas_width);
        let y0 = (min_ty * TILE_SIZE).min(self.canvas_height);
        let x1 = ((max_tx + 1) * TILE_SIZE).min(self.canvas_width);
        let y1 = ((max_ty + 1) * TILE_SIZE).min(self.canvas_height);
        (self.dirty_tiles_scratch.len() as u32, [x0, y0, x1, y1])
    }

    /// List all tile indices that currently hold any `settled_conc` or `wet_conc` pigment.
    pub fn tiles_with_settled_or_wet(&self) -> Vec<u32> {
        let mut out = Vec::new();
        for (idx, e) in self.entries.iter().enumerate() {
            let has_wet = e.wet_conc_slots.iter().any(|&s| s != UNALLOCATED_SLOT);
            let has_settled = e.settled_slots.iter().any(|&s| s != UNALLOCATED_SLOT);
            if has_wet || has_settled {
                out.push(idx as u32);
            }
        }
        out
    }

    /// List all tile indices that hold any `dry_RT`, `settled`, `wet`, or `graphite` content.
    pub fn non_empty_tile_indices(&self) -> Vec<u32> {
        let mut out = Vec::new();
        for (idx, e) in self.entries.iter().enumerate() {
            let has_dry =
                e.dry_rt_slot != UNALLOCATED_SLOT && (e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0;
            let has_g = e.graphite_slot != UNALLOCATED_SLOT;
            let has_w = e.fluid_full_slot != UNALLOCATED_SLOT
                || e.wet_conc_slots.iter().any(|&s| s != UNALLOCATED_SLOT);
            let has_s = e.settled_slots.iter().any(|&s| s != UNALLOCATED_SLOT);
            let has_m = e.mask_slot != UNALLOCATED_SLOT;
            if has_dry || has_g || has_w || has_s || has_m {
                out.push(idx as u32);
            }
        }
        out
    }

    /// Enumerate every currently allocated `(tile_idx, TileChannelKind)` on this layer.
    pub fn allocated_tile_channels(&self) -> Vec<(u32, TileChannelKind)> {
        let mut out = Vec::new();
        for (idx, e) in self.entries.iter().enumerate() {
            let ti = idx as u32;
            if e.dry_rt_slot != UNALLOCATED_SLOT && (e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0 {
                out.push((ti, TileChannelKind::DryRt));
            }
            for (b, &slot) in e.settled_slots.iter().enumerate() {
                if slot != UNALLOCATED_SLOT {
                    out.push((ti, TileChannelKind::SettledBank(b as u8)));
                }
            }
            if e.graphite_slot != UNALLOCATED_SLOT {
                out.push((ti, TileChannelKind::Graphite));
            }
            if e.mask_slot != UNALLOCATED_SLOT {
                out.push((ti, TileChannelKind::Mask));
            }
            if e.fluid_half_slot != UNALLOCATED_SLOT {
                out.push((ti, TileChannelKind::FluidHalf));
            }
            if e.fluid_full_slot != UNALLOCATED_SLOT {
                out.push((ti, TileChannelKind::FluidFull));
                out.push((ti, TileChannelKind::FluidWaterF32));
            }
            for (b, &slot) in e.wet_conc_slots.iter().enumerate() {
                if slot != UNALLOCATED_SLOT {
                    out.push((ti, TileChannelKind::WetBank(b as u8)));
                }
            }
        }
        out
    }

    /// Resolve the `(buffer, byte_offset, byte_len)` for one allocated `(tile_idx, channel)`.
    fn locate_channel(
        &self,
        tile_idx: u32,
        channel: TileChannelKind,
    ) -> Option<(&wgpu::Buffer, u64, u64)> {
        let e = self.entries.get(tile_idx as usize)?;
        match channel {
            TileChannelKind::DryRt => {
                if e.dry_rt_slot == UNALLOCATED_SLOT || (e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) != 0
                {
                    return None;
                }
                let (slab_idx, local) = decode_slab_slot(e.dry_rt_slot);
                let pool = self.dry_rt.slabs.get(slab_idx as usize)?.as_ref()?;
                Some((
                    pool.buffer(),
                    local as u64 * DRY_RT_TILE_BYTES,
                    DRY_RT_TILE_BYTES,
                ))
            }
            TileChannelKind::SettledBank(b) => {
                let bi = b as usize;
                if bi >= MAX_SLOT_BANKS || e.settled_slots[bi] == UNALLOCATED_SLOT {
                    return None;
                }
                let pool = self.settled_conc_banks[bi].as_ref()?;
                Some((
                    pool.buffer(),
                    e.settled_slots[bi] as u64 * CONC_BANK_TILE_BYTES,
                    CONC_BANK_TILE_BYTES,
                ))
            }
            TileChannelKind::Graphite => {
                if e.graphite_slot == UNALLOCATED_SLOT {
                    return None;
                }
                let pool = self.graphite.as_ref()?;
                Some((
                    pool.buffer(),
                    e.graphite_slot as u64 * GRAPHITE_TILE_BYTES,
                    GRAPHITE_TILE_BYTES,
                ))
            }
            TileChannelKind::Mask => {
                if e.mask_slot == UNALLOCATED_SLOT {
                    return None;
                }
                let pool = self.mask.as_ref()?;
                Some((
                    pool.buffer(),
                    e.mask_slot as u64 * MASK_TILE_BYTES,
                    MASK_TILE_BYTES,
                ))
            }
            TileChannelKind::FluidHalf => {
                if e.fluid_half_slot == UNALLOCATED_SLOT {
                    return None;
                }
                let pool = self.fluid_half.as_ref()?;
                Some((
                    pool.read_buffer(),
                    e.fluid_half_slot as u64 * FLUID_HALF_TILE_BYTES,
                    FLUID_HALF_TILE_BYTES,
                ))
            }
            TileChannelKind::FluidFull => {
                if e.fluid_full_slot == UNALLOCATED_SLOT {
                    return None;
                }
                let pool = self.fluid_full.as_ref()?;
                Some((
                    pool.read_buffer(),
                    e.fluid_full_slot as u64 * FLUID_FULL_TILE_BYTES,
                    FLUID_FULL_TILE_BYTES,
                ))
            }
            TileChannelKind::FluidWaterF32 => {
                if e.fluid_full_slot == UNALLOCATED_SLOT {
                    return None;
                }
                let pool = self.fluid_water_f32.as_ref()?;
                Some((
                    pool.read_buffer(),
                    e.fluid_full_slot as u64 * FLUID_WATER_F32_TILE_BYTES,
                    FLUID_WATER_F32_TILE_BYTES,
                ))
            }
            TileChannelKind::WetBank(b) => {
                let bi = b as usize;
                if bi >= MAX_SLOT_BANKS || e.wet_conc_slots[bi] == UNALLOCATED_SLOT {
                    return None;
                }
                let pool = self.wet_conc_banks[bi].as_ref()?;
                Some((
                    pool.read_buffer(),
                    e.wet_conc_slots[bi] as u64 * CONC_BANK_TILE_BYTES,
                    CONC_BANK_TILE_BYTES,
                ))
            }
        }
    }

    /// Locate the backing GPU buffer, byte offset, and byte size for a `(tile_idx, TileChannelKind)`.
    pub fn locate_channel_buffer(
        &self,
        tile_idx: u32,
        kind: TileChannelKind,
    ) -> Option<(&wgpu::Buffer, u64, u64)> {
        self.locate_channel(tile_idx, kind)
    }

    /// Batched GPU->CPU staging readback for a list of `(tile_idx, TileChannelKind)` keys.
    /// Executes in ONE single command buffer submit + ONE `map_async`!
    pub fn capture_tiles_bytes(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        requests: &[SparseTileChannelId],
    ) -> Vec<CapturedTileEntry> {
        if requests.is_empty() {
            return Vec::new();
        }
        let mut plan: Vec<(usize, u64, u64)> = Vec::new(); // (request_idx, staging_off, len)
        let mut total_bytes = 0u64;
        for (req_idx, &(tile_idx, ch)) in requests.iter().enumerate() {
            if let Some((_, _, len)) = self.locate_channel(tile_idx, ch) {
                plan.push((req_idx, total_bytes, len));
                total_bytes += len;
            }
        }

        let mut results: Vec<CapturedTileEntry> = requests.iter().map(|&k| (k, None)).collect();
        if total_bytes == 0 {
            return results;
        }

        let staging = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("tile_capture_staging"),
            size: total_bytes,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });

        let mut encoder = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("capture_tiles_bytes"),
        });
        for &(req_idx, dst_off, len) in &plan {
            let (tile_idx, ch) = requests[req_idx];
            if let Some((src_buf, src_off, _)) = self.locate_channel(tile_idx, ch) {
                encoder.copy_buffer_to_buffer(src_buf, src_off, &staging, dst_off, len);
            }
        }
        queue.submit(Some(encoder.finish()));

        let (tx, rx) = std::sync::mpsc::channel();
        staging.slice(..).map_async(wgpu::MapMode::Read, move |r| {
            let _ = tx.send(r);
        });
        let _ = device.poll(wgpu::PollType::wait_indefinitely());
        if !matches!(rx.recv(), Ok(Ok(()))) {
            return results;
        }

        if let Ok(mapped) = staging.slice(..).get_mapped_range() {
            for &(req_idx, off, len) in &plan {
                let s = off as usize;
                let e = s + len as usize;
                results[req_idx].1 = Some(mapped[s..e].to_vec());
            }
        }
        staging.unmap();
        results
    }

    /// Capture ALL allocated tile channel bytes of this layer in one batched GPU readback.
    pub fn capture_layer_tile_bytes(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
    ) -> Vec<((u32, TileChannelKind), Vec<u8>)> {
        let reqs = self.allocated_tile_channels();
        self.capture_tiles_bytes(device, queue, &reqs)
            .into_iter()
            .filter_map(|(k, v)| v.map(|bytes| (k, bytes)))
            .collect()
    }

    /// Capture ALL allocated tile channels of this layer and LZ4-compress directly out of the
    /// mapped GPU staging buffer in parallel (zero intermediate `Vec<u8>` raw tile copies).
    pub fn capture_layer_tile_lz4(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
    ) -> Vec<((u32, TileChannelKind), Vec<u8>)> {
        let reqs = self.allocated_tile_channels();
        if reqs.is_empty() {
            return Vec::new();
        }
        let mut plan: Vec<((u32, TileChannelKind), u64, u64)> = Vec::with_capacity(reqs.len());
        let mut total_bytes = 0u64;
        for &(tile_idx, ch) in &reqs {
            if let Some((_, _, len)) = self.locate_channel(tile_idx, ch) {
                plan.push(((tile_idx, ch), total_bytes, len));
                total_bytes += len;
            }
        }
        if total_bytes == 0 {
            return Vec::new();
        }

        let staging = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("layer_tile_lz4_capture_staging"),
            size: total_bytes,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });

        let mut encoder = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("capture_layer_tile_lz4"),
        });
        for &((tile_idx, ch), dst_off, len) in &plan {
            if let Some((src_buf, src_off, _)) = self.locate_channel(tile_idx, ch) {
                encoder.copy_buffer_to_buffer(src_buf, src_off, &staging, dst_off, len);
            }
        }
        queue.submit(Some(encoder.finish()));

        let (tx, rx) = std::sync::mpsc::channel();
        staging.slice(..).map_async(wgpu::MapMode::Read, move |r| {
            let _ = tx.send(r);
        });
        let _ = device.poll(wgpu::PollType::wait_indefinitely());
        if !matches!(rx.recv(), Ok(Ok(()))) {
            return Vec::new();
        }

        let mut out = Vec::with_capacity(plan.len());
        if let Ok(mapped) = staging.slice(..).get_mapped_range() {
            let mapped_slice: &[u8] = &mapped;
            if plan.len() >= 16 {
                let threads = std::thread::available_parallelism()
                    .map(|n| n.get())
                    .unwrap_or(4)
                    .min(8)
                    .min(plan.len());
                let chunk_size = plan.len().div_ceil(threads);
                std::thread::scope(|scope| {
                    let handles: Vec<_> = plan
                        .chunks(chunk_size)
                        .map(|chunk| {
                            scope.spawn(move || {
                                chunk
                                    .iter()
                                    .map(|&(key, off, len)| {
                                        let s = off as usize;
                                        let e = s + len as usize;
                                        (key, lz4_flex::compress_prepend_size(&mapped_slice[s..e]))
                                    })
                                    .collect::<Vec<_>>()
                            })
                        })
                        .collect();
                    for h in handles {
                        if let Ok(part) = h.join() {
                            out.extend(part);
                        }
                    }
                });
            } else {
                for &(key, off, len) in &plan {
                    let s = off as usize;
                    let e = s + len as usize;
                    out.push((key, lz4_flex::compress_prepend_size(&mapped_slice[s..e])));
                }
            }
        }
        staging.unmap();
        out
    }

    fn pre_reserve_channels_for_restore(
        &mut self,
        counts: &ChannelRestoreCounts,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) {
        let cap_8k = self.cap_8k();
        let cap_16k = self.cap_16k();
        let cap_32k = self.cap_32k();
        let cap_mask = self.cap_mask();
        let mut realloc = false;
        if counts.fluid_half > 0 {
            if let Some(pool) = self.fluid_half.as_mut() {
                realloc |= pool.reserve_additional(counts.fluid_half, device, encoder);
            } else {
                let cap = counts
                    .fluid_half
                    .max(32)
                    .next_power_of_two()
                    .min(cap_8k)
                    .max(counts.fluid_half.min(cap_8k));
                self.fluid_half = Some(PingPongSlabPool::new(
                    device,
                    "fluid_half_a",
                    "fluid_half_b",
                    FLUID_HALF_TILE_BYTES,
                    cap,
                    cap_8k,
                ));
                realloc = true;
            }
        }
        if counts.fluid_full > 0 {
            if let Some(pool) = self.fluid_full.as_mut() {
                realloc |= pool.reserve_additional(counts.fluid_full, device, encoder);
            } else {
                let cap = counts
                    .fluid_full
                    .max(32)
                    .next_power_of_two()
                    .min(cap_16k)
                    .max(counts.fluid_full.min(cap_16k));
                self.fluid_full = Some(PingPongSlabPool::new(
                    device,
                    "fluid_full_a",
                    "fluid_full_b",
                    FLUID_FULL_TILE_BYTES,
                    cap,
                    cap_16k,
                ));
                realloc = true;
            }
            if let Some(pool) = self.fluid_water_f32.as_mut() {
                realloc |= pool.reserve_additional(counts.fluid_full, device, encoder);
            } else {
                let cap = counts
                    .fluid_full
                    .max(32)
                    .next_power_of_two()
                    .min(cap_32k)
                    .max(counts.fluid_full.min(cap_32k));
                self.fluid_water_f32 = Some(PingPongSlabPool::new(
                    device,
                    "fluid_water_f32_a",
                    "fluid_water_f32_b",
                    FLUID_WATER_F32_TILE_BYTES,
                    cap,
                    cap_32k,
                ));
                realloc = true;
            }
        }
        const WET_LABELS_A: [&str; MAX_SLOT_BANKS] = [
            "wet_conc_bank0_a",
            "wet_conc_bank1_a",
            "wet_conc_bank2_a",
            "wet_conc_bank3_a",
        ];
        const WET_LABELS_B: [&str; MAX_SLOT_BANKS] = [
            "wet_conc_bank0_b",
            "wet_conc_bank1_b",
            "wet_conc_bank2_b",
            "wet_conc_bank3_b",
        ];
        const SETTLED_LABELS: [&str; MAX_SLOT_BANKS] = [
            "settled_conc_bank0",
            "settled_conc_bank1",
            "settled_conc_bank2",
            "settled_conc_bank3",
        ];
        for b in 0..MAX_SLOT_BANKS {
            if counts.wet[b] > 0 {
                if let Some(pool) = self.wet_conc_banks[b].as_mut() {
                    realloc |= pool.reserve_additional(counts.wet[b], device, encoder);
                } else {
                    let cap = counts.wet[b]
                        .max(32)
                        .next_power_of_two()
                        .min(cap_32k)
                        .max(counts.wet[b].min(cap_32k));
                    self.wet_conc_banks[b] = Some(PingPongSlabPool::new(
                        device,
                        WET_LABELS_A[b],
                        WET_LABELS_B[b],
                        CONC_BANK_TILE_BYTES,
                        cap,
                        cap_32k,
                    ));
                    realloc = true;
                }
            }
            if counts.settled[b] > 0 {
                if let Some(pool) = self.settled_conc_banks[b].as_mut() {
                    realloc |= pool.reserve_additional(counts.settled[b], device, encoder);
                } else {
                    let cap = counts.settled[b]
                        .max(32)
                        .next_power_of_two()
                        .min(cap_32k)
                        .max(counts.settled[b].min(cap_32k));
                    self.settled_conc_banks[b] = Some(SingleSlabPool::new(
                        device,
                        SETTLED_LABELS[b],
                        CONC_BANK_TILE_BYTES,
                        cap,
                        cap_32k,
                    ));
                    realloc = true;
                }
            }
        }
        if counts.dry_rt > 0 {
            realloc |= self
                .dry_rt
                .reserve_additional(counts.dry_rt, device, encoder);
        }
        if counts.graphite > 0 {
            if let Some(pool) = self.graphite.as_mut() {
                realloc |= pool.reserve_additional(counts.graphite, device, encoder);
            } else {
                let cap = counts
                    .graphite
                    .max(32)
                    .next_power_of_two()
                    .min(cap_16k)
                    .max(counts.graphite.min(cap_16k));
                self.graphite = Some(SingleSlabPool::new(
                    device,
                    "graphite_rg16f",
                    GRAPHITE_TILE_BYTES,
                    cap,
                    cap_16k,
                ));
                realloc = true;
            }
        }
        if counts.mask > 0 {
            if let Some(pool) = self.mask.as_mut() {
                realloc |= pool.reserve_additional(counts.mask, device, encoder);
            } else {
                let cap = counts
                    .mask
                    .max(32)
                    .next_power_of_two()
                    .min(cap_mask)
                    .max(counts.mask.min(cap_mask));
                self.mask = Some(SingleSlabPool::new(
                    device,
                    "masking_fluid_r8",
                    MASK_TILE_BYTES,
                    cap,
                    cap_mask,
                ));
                realloc = true;
            }
        }
        if realloc {
            self.pool_generation = self.pool_generation.wrapping_add(1);
        }
    }

    fn ensure_channel_uninitialized_for_restore(
        &mut self,
        tile_idx: u32,
        ch: TileChannelKind,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) -> Result<(), String> {
        if (tile_idx as usize) >= self.entries.len() {
            return Err(format!(
                "tile_idx {tile_idx} out of bounds for layer tile grid (len {})",
                self.entries.len()
            ));
        }
        let ti = tile_idx as usize;
        let cap_8k = self.cap_8k();
        let cap_16k = self.cap_16k();
        let cap_32k = self.cap_32k();
        let cap_mask = self.cap_mask();
        let mut realloc = false;
        let mut entry_dirty = false;
        match ch {
            TileChannelKind::FluidHalf => {
                if self.entries[ti].fluid_half_slot == UNALLOCATED_SLOT {
                    if self.fluid_half.is_none() {
                        realloc = true;
                    }
                    let pool = self.fluid_half.get_or_insert_with(|| {
                        PingPongSlabPool::new(
                            device,
                            "fluid_half_a",
                            "fluid_half_b",
                            FLUID_HALF_TILE_BYTES,
                            32,
                            cap_8k,
                        )
                    });
                    let (slot, r) = pool.allocate_uninitialized(device, encoder)?;
                    self.entries[ti].fluid_half_slot = slot;
                    realloc |= r;
                    entry_dirty = true;
                }
            }
            TileChannelKind::FluidFull | TileChannelKind::FluidWaterF32 => {
                if self.entries[ti].fluid_full_slot == UNALLOCATED_SLOT {
                    if self.fluid_full.is_none() || self.fluid_water_f32.is_none() {
                        realloc = true;
                    }
                    let ff_pool = self.fluid_full.get_or_insert_with(|| {
                        PingPongSlabPool::new(
                            device,
                            "fluid_full_a",
                            "fluid_full_b",
                            FLUID_FULL_TILE_BYTES,
                            32,
                            cap_16k,
                        )
                    });
                    let f32_pool = self.fluid_water_f32.get_or_insert_with(|| {
                        PingPongSlabPool::new(
                            device,
                            "fluid_water_f32_a",
                            "fluid_water_f32_b",
                            FLUID_WATER_F32_TILE_BYTES,
                            32,
                            cap_32k,
                        )
                    });
                    let (slot, r) = match ff_pool.allocate_uninitialized(device, encoder) {
                        Ok(res) => res,
                        Err(err) => {
                            if realloc {
                                self.pool_generation = self.pool_generation.wrapping_add(1);
                            }
                            return Err(err);
                        }
                    };
                    let (slot_f32, r_f32) = match f32_pool.allocate_uninitialized(device, encoder) {
                        Ok(res) => res,
                        Err(err) => {
                            ff_pool.free(slot);
                            if realloc || r {
                                self.pool_generation = self.pool_generation.wrapping_add(1);
                            }
                            return Err(err);
                        }
                    };
                    debug_assert_eq!(
                        slot, slot_f32,
                        "fluid_water_f32 restore slot must remain lockstep with fluid_full_slot"
                    );
                    self.entries[ti].fluid_full_slot = slot;
                    realloc |= r | r_f32;
                    entry_dirty = true;
                }
            }
            TileChannelKind::WetBank(bank) if (bank as usize) < MAX_SLOT_BANKS => {
                const LABELS_A: [&str; MAX_SLOT_BANKS] = [
                    "wet_conc_bank0_a",
                    "wet_conc_bank1_a",
                    "wet_conc_bank2_a",
                    "wet_conc_bank3_a",
                ];
                const LABELS_B: [&str; MAX_SLOT_BANKS] = [
                    "wet_conc_bank0_b",
                    "wet_conc_bank1_b",
                    "wet_conc_bank2_b",
                    "wet_conc_bank3_b",
                ];
                let b = bank as usize;
                if self.entries[ti].wet_conc_slots[b] == UNALLOCATED_SLOT {
                    if self.wet_conc_banks[b].is_none() {
                        realloc = true;
                    }
                    let pool = self.wet_conc_banks[b].get_or_insert_with(|| {
                        PingPongSlabPool::new(
                            device,
                            LABELS_A[b],
                            LABELS_B[b],
                            CONC_BANK_TILE_BYTES,
                            32,
                            cap_32k,
                        )
                    });
                    let (slot, r) = pool.allocate_uninitialized(device, encoder)?;
                    self.entries[ti].wet_conc_slots[b] = slot;
                    realloc |= r;
                    entry_dirty = true;
                    self.active_tiles_dirty = true;
                }
            }
            TileChannelKind::SettledBank(bank) if (bank as usize) < MAX_SLOT_BANKS => {
                const LABELS: [&str; MAX_SLOT_BANKS] = [
                    "settled_conc_bank0",
                    "settled_conc_bank1",
                    "settled_conc_bank2",
                    "settled_conc_bank3",
                ];
                let b = bank as usize;
                if self.entries[ti].settled_slots[b] == UNALLOCATED_SLOT {
                    if self.settled_conc_banks[b].is_none() {
                        realloc = true;
                    }
                    let pool = self.settled_conc_banks[b].get_or_insert_with(|| {
                        SingleSlabPool::new(device, LABELS[b], CONC_BANK_TILE_BYTES, 32, cap_32k)
                    });
                    let (slot, r) = pool.allocate_uninitialized(device, encoder)?;
                    self.entries[ti].settled_slots[b] = slot;
                    realloc |= r;
                    entry_dirty = true;
                }
            }
            TileChannelKind::DryRt => {
                if self.entries[ti].dry_rt_slot == UNALLOCATED_SLOT {
                    let (handle, r) = self.dry_rt.allocate_uninitialized(device, encoder)?;
                    let entry = &mut self.entries[ti];
                    entry.dry_rt_slot = handle;
                    entry.flags |= TILE_FLAG_DRY_RT_NEEDS_INIT | TILE_FLAG_HAS_DRY_PAINT;
                    realloc |= r;
                    entry_dirty = true;
                }
            }
            TileChannelKind::Graphite if self.entries[ti].graphite_slot == UNALLOCATED_SLOT => {
                if self.graphite.is_none() {
                    realloc = true;
                }
                let pool = self.graphite.get_or_insert_with(|| {
                    SingleSlabPool::new(device, "graphite_rg16f", GRAPHITE_TILE_BYTES, 32, cap_16k)
                });
                let (slot, r) = pool.allocate_uninitialized(device, encoder)?;
                let entry = &mut self.entries[ti];
                entry.graphite_slot = slot;
                entry.flags |= TILE_FLAG_HAS_GRAPHITE | TILE_FLAG_DIRTY_COMPOSITE;
                realloc |= r;
                entry_dirty = true;
            }
            TileChannelKind::Mask if self.entries[ti].mask_slot == UNALLOCATED_SLOT => {
                if self.mask.is_none() {
                    realloc = true;
                }
                let pool = self.mask.get_or_insert_with(|| {
                    SingleSlabPool::new(device, "masking_fluid_r8", MASK_TILE_BYTES, 32, cap_mask)
                });
                let (slot, r) = pool.allocate_uninitialized(device, encoder)?;
                let entry = &mut self.entries[ti];
                entry.mask_slot = slot;
                entry.flags |= TILE_FLAG_HAS_MASK | TILE_FLAG_DIRTY_COMPOSITE;
                realloc |= r;
                entry_dirty = true;
            }
            _ => {}
        }
        if entry_dirty {
            self.mark_tile_table_entry_dirty(ti);
        }
        if realloc {
            self.pool_generation = self.pool_generation.wrapping_add(1);
        }
        Ok(())
    }

    fn copy_staged_slot_to_pool(
        &mut self,
        encoder: &mut wgpu::CommandEncoder,
        staging: &wgpu::Buffer,
        src_off: u64,
        tile_idx: u32,
        ch: TileChannelKind,
    ) {
        let len = ch.raw_byte_len() as u64;
        let ti = tile_idx as usize;
        let mut entry_dirty = false;
        let e = &mut self.entries[ti];
        match ch {
            TileChannelKind::DryRt => {
                if e.dry_rt_slot != UNALLOCATED_SLOT {
                    let (slab_idx, local) = decode_slab_slot(e.dry_rt_slot);
                    if let Some(Some(pool)) = self.dry_rt.slabs.get(slab_idx as usize) {
                        encoder.copy_buffer_to_buffer(
                            staging,
                            src_off,
                            pool.buffer(),
                            local as u64 * DRY_RT_TILE_BYTES,
                            len,
                        );
                        e.flags &= !TILE_FLAG_DRY_RT_NEEDS_INIT;
                        e.flags |= TILE_FLAG_HAS_DRY_PAINT;
                        entry_dirty = true;
                    }
                }
            }
            TileChannelKind::SettledBank(b) => {
                let bi = b as usize;
                if bi < MAX_SLOT_BANKS && e.settled_slots[bi] != UNALLOCATED_SLOT {
                    if let Some(pool) = self.settled_conc_banks[bi].as_ref() {
                        encoder.copy_buffer_to_buffer(
                            staging,
                            src_off,
                            pool.buffer(),
                            e.settled_slots[bi] as u64 * CONC_BANK_TILE_BYTES,
                            len,
                        );
                    }
                }
            }
            TileChannelKind::Graphite => {
                if e.graphite_slot != UNALLOCATED_SLOT {
                    if let Some(pool) = self.graphite.as_ref() {
                        encoder.copy_buffer_to_buffer(
                            staging,
                            src_off,
                            pool.buffer(),
                            e.graphite_slot as u64 * GRAPHITE_TILE_BYTES,
                            len,
                        );
                        e.flags |= TILE_FLAG_HAS_GRAPHITE;
                        entry_dirty = true;
                    }
                }
            }
            TileChannelKind::Mask => {
                if e.mask_slot != UNALLOCATED_SLOT {
                    if let Some(pool) = self.mask.as_ref() {
                        encoder.copy_buffer_to_buffer(
                            staging,
                            src_off,
                            pool.buffer(),
                            e.mask_slot as u64 * MASK_TILE_BYTES,
                            len,
                        );
                        e.flags |= TILE_FLAG_HAS_MASK;
                        entry_dirty = true;
                    }
                }
            }
            TileChannelKind::FluidHalf => {
                if e.fluid_half_slot != UNALLOCATED_SLOT {
                    if let Some(pool) = self.fluid_half.as_ref() {
                        let dst_off = e.fluid_half_slot as u64 * FLUID_HALF_TILE_BYTES;
                        encoder.copy_buffer_to_buffer(
                            staging,
                            src_off,
                            pool.read_buffer(),
                            dst_off,
                            len,
                        );
                        encoder.copy_buffer_to_buffer(
                            staging,
                            src_off,
                            pool.write_buffer(),
                            dst_off,
                            len,
                        );
                    }
                }
            }
            TileChannelKind::FluidFull => {
                if e.fluid_full_slot != UNALLOCATED_SLOT {
                    if let Some(pool) = self.fluid_full.as_ref() {
                        let dst_off = e.fluid_full_slot as u64 * FLUID_FULL_TILE_BYTES;
                        encoder.copy_buffer_to_buffer(
                            staging,
                            src_off,
                            pool.read_buffer(),
                            dst_off,
                            len,
                        );
                        encoder.copy_buffer_to_buffer(
                            staging,
                            src_off,
                            pool.write_buffer(),
                            dst_off,
                            len,
                        );
                    }
                }
            }
            TileChannelKind::FluidWaterF32 => {
                if e.fluid_full_slot != UNALLOCATED_SLOT {
                    if let Some(pool_f32) = self.fluid_water_f32.as_ref() {
                        let dst_off = e.fluid_full_slot as u64 * FLUID_WATER_F32_TILE_BYTES;
                        encoder.copy_buffer_to_buffer(
                            staging,
                            src_off,
                            pool_f32.read_buffer(),
                            dst_off,
                            len,
                        );
                        encoder.copy_buffer_to_buffer(
                            staging,
                            src_off,
                            pool_f32.write_buffer(),
                            dst_off,
                            len,
                        );
                    }
                }
            }
            TileChannelKind::WetBank(b) => {
                let bi = b as usize;
                if bi < MAX_SLOT_BANKS && e.wet_conc_slots[bi] != UNALLOCATED_SLOT {
                    if let Some(pool) = self.wet_conc_banks[bi].as_ref() {
                        let dst_off = e.wet_conc_slots[bi] as u64 * CONC_BANK_TILE_BYTES;
                        encoder.copy_buffer_to_buffer(
                            staging,
                            src_off,
                            pool.read_buffer(),
                            dst_off,
                            len,
                        );
                        encoder.copy_buffer_to_buffer(
                            staging,
                            src_off,
                            pool.write_buffer(),
                            dst_off,
                            len,
                        );
                    }
                }
            }
        }
        if entry_dirty {
            self.mark_tile_table_entry_dirty(ti);
        }
    }

    fn reconcile_restored_tiles(&mut self, queue: &wgpu::Queue, mut touched_tiles: Vec<u32>) {
        self.bump_content_epoch();
        touched_tiles.sort_unstable();
        touched_tiles.dedup();
        for tile_idx in touched_tiles {
            let ti = tile_idx as usize;
            let e = &mut self.entries[ti];
            let has_wet = e.fluid_full_slot != UNALLOCATED_SLOT
                || e.fluid_half_slot != UNALLOCATED_SLOT
                || e.wet_conc_slots.iter().any(|&s| s != UNALLOCATED_SLOT);
            if has_wet {
                e.flags |= TILE_FLAG_ACTIVE_WET | TILE_FLAG_DIRTY_COMPOSITE;
                if self.active_set.insert(tile_idx) {
                    self.active_tiles.push(tile_idx);
                    self.active_tiles_dirty = true;
                }
            } else {
                e.flags &= !TILE_FLAG_ACTIVE_WET;
                e.flags |= TILE_FLAG_DIRTY_COMPOSITE;
                if self.active_set.remove(tile_idx) {
                    if let Some(pos) = self.active_tiles.iter().position(|&v| v == tile_idx) {
                        self.active_tiles.swap_remove(pos);
                    }
                    self.active_tiles_dirty = true;
                }
            }
            self.mark_tile_table_entry_dirty(ti);
            self.dirty_tiles.insert(tile_idx);
        }

        self.sync_gpu_metadata(queue);
    }

    /// Restore specific `(tile_idx, channel)` payloads (`Some(bytes)` restores, `None` frees slot)
    /// using ONE pre-reserved GPU command encoder and ONE `mapped_at_creation` staging upload.
    pub fn restore_tiles_bytes(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        tiles: &[RestoreTileEntry<'_>],
    ) {
        if tiles.is_empty() {
            return;
        }
        let mut counts = ChannelRestoreCounts::default();
        let mut counted_fluid_full = TileBitset::new();
        let mut restore_has_ff = TileBitset::new();
        let mut restore_has_fw = TileBitset::new();
        let mut upload_plan: Vec<(u32, TileChannelKind, &[u8], u64)> = Vec::new();
        let mut total_bytes = 0u64;
        for &((tile_idx, ch), payload_opt) in tiles {
            if (tile_idx as usize) >= self.entries.len() {
                continue;
            }
            if let Some(raw) = payload_opt {
                if raw.len() != ch.raw_byte_len() {
                    continue;
                }
                match ch {
                    TileChannelKind::FluidFull => {
                        restore_has_ff.insert(tile_idx);
                    }
                    TileChannelKind::FluidWaterF32 => {
                        restore_has_fw.insert(tile_idx);
                    }
                    _ => {}
                }
                if !self.is_channel_allocated(tile_idx, ch) {
                    if matches!(
                        ch,
                        TileChannelKind::FluidFull | TileChannelKind::FluidWaterF32
                    ) {
                        if counted_fluid_full.insert(tile_idx) {
                            counts.fluid_full += 1;
                        }
                    } else {
                        counts.add(ch);
                    }
                }
                upload_plan.push((tile_idx, ch, raw, total_bytes));
                total_bytes += raw.len() as u64;
            }
        }

        let mut encoder = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("restore_tiles_batched"),
        });
        self.pre_reserve_channels_for_restore(&counts, device, &mut encoder);

        let mut touched_tiles: Vec<u32> = Vec::with_capacity(tiles.len());
        let mut any_freed = false;
        for &((tile_idx, ch), payload_opt) in tiles {
            if (tile_idx as usize) >= self.entries.len() {
                continue;
            }
            touched_tiles.push(tile_idx);
            match payload_opt {
                Some(raw) if raw.len() == ch.raw_byte_len() => {
                    let was_unallocated_fluid =
                        matches!(
                            ch,
                            TileChannelKind::FluidFull | TileChannelKind::FluidWaterF32
                        ) && self.entries[tile_idx as usize].fluid_full_slot == UNALLOCATED_SLOT;
                    if let Err(err) = self.ensure_channel_uninitialized_for_restore(
                        tile_idx,
                        ch,
                        device,
                        &mut encoder,
                    ) {
                        log::error!("restore_tiles_bytes skipped tile ({tile_idx}, {ch:?}): {err}");
                    } else if was_unallocated_fluid {
                        // Zero-clear any companion lockstep channel that is not written in this batch.
                        let slot = self.entries[tile_idx as usize].fluid_full_slot;
                        if slot != UNALLOCATED_SLOT {
                            if !restore_has_ff.contains(tile_idx) {
                                if let Some(pool) = self.fluid_full.as_ref() {
                                    let off = slot as u64 * FLUID_FULL_TILE_BYTES;
                                    encoder.clear_buffer(
                                        pool.read_buffer(),
                                        off,
                                        Some(FLUID_FULL_TILE_BYTES),
                                    );
                                    encoder.clear_buffer(
                                        pool.write_buffer(),
                                        off,
                                        Some(FLUID_FULL_TILE_BYTES),
                                    );
                                }
                            }
                            if !restore_has_fw.contains(tile_idx) {
                                if let Some(pool) = self.fluid_water_f32.as_ref() {
                                    let off = slot as u64 * FLUID_WATER_F32_TILE_BYTES;
                                    encoder.clear_buffer(
                                        pool.read_buffer(),
                                        off,
                                        Some(FLUID_WATER_F32_TILE_BYTES),
                                    );
                                    encoder.clear_buffer(
                                        pool.write_buffer(),
                                        off,
                                        Some(FLUID_WATER_F32_TILE_BYTES),
                                    );
                                }
                            }
                        }
                    }
                }
                Some(_) => {}
                None => {
                    self.free_single_channel(tile_idx, ch);
                    any_freed = true;
                }
            }
        }

        if total_bytes > 0 {
            let staging = device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("restore_tiles_staging"),
                size: total_bytes,
                usage: wgpu::BufferUsages::COPY_SRC,
                mapped_at_creation: true,
            });
            match staging.slice(..).get_mapped_range_mut() {
                Ok(mut mapped) => {
                    for &(_, _, raw, off) in &upload_plan {
                        let s = off as usize;
                        mapped.slice(s..s + raw.len()).copy_from_slice(raw);
                    }
                }
                Err(err) => {
                    log::error!("restore_tiles_bytes staging map_at_creation failed: {err}");
                    return;
                }
            }
            staging.unmap();
            for &(tile_idx, ch, _, off) in &upload_plan {
                self.copy_staged_slot_to_pool(&mut encoder, &staging, off, tile_idx, ch);
            }
        }

        queue.submit(Some(encoder.finish()));
        self.reconcile_restored_tiles(queue, touched_tiles);
        if any_freed {
            self.compact_empty_pools();
        }
    }

    fn is_channel_allocated(&self, tile_idx: u32, ch: TileChannelKind) -> bool {
        let Some(e) = self.entries.get(tile_idx as usize) else {
            return false;
        };
        match ch {
            TileChannelKind::DryRt => e.dry_rt_slot != UNALLOCATED_SLOT,
            TileChannelKind::SettledBank(b) => {
                (b as usize) < MAX_SLOT_BANKS && e.settled_slots[b as usize] != UNALLOCATED_SLOT
            }
            TileChannelKind::Graphite => e.graphite_slot != UNALLOCATED_SLOT,
            TileChannelKind::Mask => e.mask_slot != UNALLOCATED_SLOT,
            TileChannelKind::FluidHalf => e.fluid_half_slot != UNALLOCATED_SLOT,
            TileChannelKind::FluidFull | TileChannelKind::FluidWaterF32 => {
                e.fluid_full_slot != UNALLOCATED_SLOT
            }
            TileChannelKind::WetBank(b) => {
                (b as usize) < MAX_SLOT_BANKS && e.wet_conc_slots[b as usize] != UNALLOCATED_SLOT
            }
        }
    }

    /// Clear this layer and restore LZ4-compressed `.avpp` tiles by decompressing directly in
    /// parallel into a single `mapped_at_creation` GPU staging buffer (zero intermediate `Vec<u8>`
    /// allocations, zero repeated pool doublings, ONE `CommandEncoder`).
    pub fn restore_layer_tile_lz4(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        tiles: &[((u32, TileChannelKind), &[u8])],
    ) -> Result<(), String> {
        if tiles.is_empty() {
            self.clear_all(device, queue);
            return Ok(());
        }

        type Lz4RestorePlanItem<'a> = (u32, TileChannelKind, &'a [u8], u64, usize);
        let mut counts = ChannelRestoreCounts::default();
        let mut counted_fluid_full = TileBitset::new();
        // (tile_idx, ch, compressed, staging_offset, expected_raw_len)
        let mut plan: Vec<Lz4RestorePlanItem<'_>> = Vec::with_capacity(tiles.len());
        let mut total_bytes = 0u64;
        for &((tile_idx, ch), lz4_bytes) in tiles {
            if lz4_bytes.len() < 4 {
                return Err("truncated LZ4 tile payload (< 4 byte length prefix)".to_string());
            }
            let declared_len =
                u32::from_le_bytes([lz4_bytes[0], lz4_bytes[1], lz4_bytes[2], lz4_bytes[3]])
                    as usize;
            let expected_len = ch.raw_byte_len();
            if declared_len != expected_len {
                return Err(format!(
                    "LZ4 tile size mismatch for ({tile_idx}, {ch:?}): declared {declared_len}, expected {expected_len}"
                ));
            }
            if (tile_idx as usize) >= self.entries.len() {
                return Err(format!(
                    "tile_idx {tile_idx} out of bounds for layer tile grid (len {})",
                    self.entries.len()
                ));
            }
            if matches!(
                ch,
                TileChannelKind::FluidFull | TileChannelKind::FluidWaterF32
            ) {
                if counted_fluid_full.insert(tile_idx) {
                    counts.fluid_full += 1;
                }
            } else {
                counts.add(ch);
            }
            plan.push((tile_idx, ch, &lz4_bytes[4..], total_bytes, expected_len));
            total_bytes += expected_len as u64;
        }
        if counts.dry_rt > MAX_DRY_RT_CAPACITY_TILES {
            return Err(format!(
                "layer archive requires {} DryRt tiles, exceeding pool capacity {MAX_DRY_RT_CAPACITY_TILES}",
                counts.dry_rt
            ));
        }

        let staging = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("restore_layer_lz4_staging"),
            size: total_bytes,
            usage: wgpu::BufferUsages::COPY_SRC,
            mapped_at_creation: true,
        });

        {
            let mut mapped = staging
                .slice(..)
                .get_mapped_range_mut()
                .map_err(|e| format!("staging map failed: {e}"))?;
            let mapped_wo = mapped.slice(..);

            if plan.len() >= 16 {
                let threads = std::thread::available_parallelism()
                    .map(|n| n.get())
                    .unwrap_or(4)
                    .min(8)
                    .min(plan.len());
                let chunk_size = plan.len().div_ceil(threads);

                // Split the write-only staging view into disjoint contiguous ranges per thread.
                type Lz4ThreadChunk<'a, 'b> =
                    (&'a [Lz4RestorePlanItem<'a>], wgpu::WriteOnly<'b, [u8]>);
                let mut chunks_with_dst: Vec<Lz4ThreadChunk<'_, '_>> = Vec::with_capacity(threads);
                let mut rest = mapped_wo;
                for plan_chunk in plan.chunks(chunk_size) {
                    let chunk_bytes: usize = plan_chunk.iter().map(|e| e.4).sum();
                    let (head, tail) = rest.split_at(chunk_bytes);
                    chunks_with_dst.push((plan_chunk, head));
                    rest = tail;
                }

                std::thread::scope(|scope| -> Result<(), String> {
                    let handles: Vec<_> = chunks_with_dst
                        .into_iter()
                        .map(|(plan_chunk, mut dst_wo)| {
                            scope.spawn(move || -> Result<(), String> {
                                // Reusable L1-cache-resident scratch buffer so LZ4 back-reference
                                // reads never touch write-combining GPU memory.
                                let mut scratch = vec![0u8; DRY_RT_TILE_BYTES as usize];
                                for &(tile_idx, ch, compressed, _, expected_len) in plan_chunk {
                                    let written = lz4_flex::block::decompress_into(
                                        compressed,
                                        &mut scratch[..expected_len],
                                    )
                                    .map_err(|e| {
                                        format!("layer tile ({tile_idx}, {ch:?}) lz4 decompress: {e}")
                                    })?;
                                    if written != expected_len {
                                        return Err(format!(
                                            "layer tile ({tile_idx}, {ch:?}) decompressed {written} bytes, expected {expected_len}"
                                        ));
                                    }
                                    let (mut tile_dst, tail) = dst_wo.split_at(expected_len);
                                    tile_dst.copy_from_slice(&scratch[..expected_len]);
                                    dst_wo = tail;
                                }
                                Ok(())
                            })
                        })
                        .collect();
                    for h in handles {
                        h.join()
                            .map_err(|_| "lz4 decompress thread panicked".to_string())??;
                    }
                    Ok(())
                })?;
            } else {
                let mut scratch = vec![0u8; DRY_RT_TILE_BYTES as usize];
                let mut dst_wo = mapped_wo;
                for &(tile_idx, ch, compressed, _, expected_len) in &plan {
                    let written =
                        lz4_flex::block::decompress_into(compressed, &mut scratch[..expected_len])
                            .map_err(|e| {
                                format!("layer tile ({tile_idx}, {ch:?}) lz4 decompress: {e}")
                            })?;
                    if written != expected_len {
                        return Err(format!(
                            "layer tile ({tile_idx}, {ch:?}) decompressed {written} bytes, expected {expected_len}"
                        ));
                    }
                    let (mut tile_dst, tail) = dst_wo.split_at(expected_len);
                    tile_dst.copy_from_slice(&scratch[..expected_len]);
                    dst_wo = tail;
                }
            }
        }
        staging.unmap();

        self.clear_all(device, queue);
        let mut encoder = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("restore_layer_tile_lz4"),
        });
        self.pre_reserve_channels_for_restore(&counts, device, &mut encoder);

        let mut touched_tiles = Vec::with_capacity(plan.len());
        for &(tile_idx, ch, _, off, _) in &plan {
            touched_tiles.push(tile_idx);
            self.ensure_channel_uninitialized_for_restore(tile_idx, ch, device, &mut encoder)?;
            self.copy_staged_slot_to_pool(&mut encoder, &staging, off, tile_idx, ch);
        }

        queue.submit(Some(encoder.finish()));
        self.reconcile_restored_tiles(queue, touched_tiles);
        Ok(())
    }

    fn free_single_channel(&mut self, tile_idx: u32, ch: TileChannelKind) {
        let ti = tile_idx as usize;
        let Some(e) = self.entries.get_mut(ti) else {
            return;
        };
        let mut changed = false;
        match ch {
            TileChannelKind::DryRt => {
                if e.dry_rt_slot != UNALLOCATED_SLOT {
                    self.dry_rt.free(e.dry_rt_slot);
                    e.dry_rt_slot = UNALLOCATED_SLOT;
                    e.flags &= !(TILE_FLAG_HAS_DRY_PAINT | TILE_FLAG_DRY_RT_NEEDS_INIT);
                    changed = true;
                }
            }
            TileChannelKind::SettledBank(b) => {
                let bi = b as usize;
                if bi < MAX_SLOT_BANKS && e.settled_slots[bi] != UNALLOCATED_SLOT {
                    if let Some(pool) = self.settled_conc_banks[bi].as_mut() {
                        pool.free(e.settled_slots[bi]);
                    }
                    e.settled_slots[bi] = UNALLOCATED_SLOT;
                    changed = true;
                }
            }
            TileChannelKind::Graphite => {
                if e.graphite_slot != UNALLOCATED_SLOT {
                    if let Some(pool) = self.graphite.as_mut() {
                        pool.free(e.graphite_slot);
                    }
                    e.graphite_slot = UNALLOCATED_SLOT;
                    e.flags &= !TILE_FLAG_HAS_GRAPHITE;
                    changed = true;
                }
            }
            TileChannelKind::Mask => {
                if e.mask_slot != UNALLOCATED_SLOT {
                    if let Some(pool) = self.mask.as_mut() {
                        pool.free(e.mask_slot);
                    }
                    e.mask_slot = UNALLOCATED_SLOT;
                    e.flags &= !TILE_FLAG_HAS_MASK;
                    changed = true;
                }
            }
            TileChannelKind::FluidHalf => {
                if e.fluid_half_slot != UNALLOCATED_SLOT {
                    if let Some(pool) = self.fluid_half.as_mut() {
                        pool.free(e.fluid_half_slot);
                    }
                    e.fluid_half_slot = UNALLOCATED_SLOT;
                    changed = true;
                }
            }
            TileChannelKind::FluidFull | TileChannelKind::FluidWaterF32 => {
                if e.fluid_full_slot != UNALLOCATED_SLOT {
                    if let Some(pool) = self.fluid_full.as_mut() {
                        pool.free(e.fluid_full_slot);
                    }
                    if let Some(pool) = self.fluid_water_f32.as_mut() {
                        pool.free(e.fluid_full_slot);
                    }
                    e.fluid_full_slot = UNALLOCATED_SLOT;
                    changed = true;
                }
            }
            TileChannelKind::WetBank(b) => {
                let bi = b as usize;
                if bi < MAX_SLOT_BANKS && e.wet_conc_slots[bi] != UNALLOCATED_SLOT {
                    if let Some(pool) = self.wet_conc_banks[bi].as_mut() {
                        pool.free(e.wet_conc_slots[bi]);
                    }
                    e.wet_conc_slots[bi] = UNALLOCATED_SLOT;
                    changed = true;
                    self.active_tiles_dirty = true;
                }
            }
        }
        if changed {
            self.mark_tile_table_entry_dirty(ti);
        }
    }

    /// Clear this layer completely and restore every saved `(tile_idx, channel) -> raw bytes` entry.
    pub fn restore_layer_tile_bytes(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        tiles: &[((u32, TileChannelKind), Vec<u8>)],
    ) {
        self.clear_all(device, queue);
        if tiles.is_empty() {
            return;
        }
        let borrowed: Vec<RestoreTileEntry<'_>> = tiles
            .iter()
            .map(|(k, v)| (*k, Some(v.as_slice())))
            .collect();
        self.restore_tiles_bytes(device, queue, &borrowed);
    }

    /// Pure GPU-to-GPU sparse clone of all allocated tiles from `self` into `dst` (for `duplicate_layer`).
    /// Pre-reserves exact destination slab capacities and allocates slots uninitialized (zero
    /// redundant `clear_buffer`s or intermediate geometric doublings before `copy_slot_to`).
    pub fn clone_gpu_tiles_into(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        dst: &mut SparseTileManager,
    ) {
        dst.clear_all(device, queue);

        let mut counts = ChannelRestoreCounts::default();
        for src_e in &self.entries {
            if src_e.dry_rt_slot != UNALLOCATED_SLOT
                && (src_e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0
            {
                counts.dry_rt += 1;
            }
            if src_e.graphite_slot != UNALLOCATED_SLOT {
                counts.graphite += 1;
            }
            if src_e.mask_slot != UNALLOCATED_SLOT {
                counts.mask += 1;
            }
            if src_e.fluid_half_slot != UNALLOCATED_SLOT {
                counts.fluid_half += 1;
            }
            if src_e.fluid_full_slot != UNALLOCATED_SLOT {
                counts.fluid_full += 1;
            }
            for b in 0..MAX_SLOT_BANKS {
                if src_e.wet_conc_slots[b] != UNALLOCATED_SLOT {
                    counts.wet[b] += 1;
                }
                if src_e.settled_slots[b] != UNALLOCATED_SLOT {
                    counts.settled[b] += 1;
                }
            }
        }
        dst.pre_reserve_channels_for_restore(&counts, device, encoder);

        for (idx, src_e) in self.entries.iter().enumerate() {
            let ti = idx as u32;
            if src_e.dry_rt_slot != UNALLOCATED_SLOT
                && (src_e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0
                && dst
                    .ensure_channel_uninitialized_for_restore(
                        ti,
                        TileChannelKind::DryRt,
                        device,
                        encoder,
                    )
                    .is_ok()
            {
                let dst_handle = dst.entries[idx].dry_rt_slot;
                self.dry_rt
                    .copy_handle_to(encoder, src_e.dry_rt_slot, &dst.dry_rt, dst_handle);
                dst.entries[idx].flags &= !TILE_FLAG_DRY_RT_NEEDS_INIT;
                dst.entries[idx].flags |= TILE_FLAG_HAS_DRY_PAINT;
            }
            if src_e.graphite_slot != UNALLOCATED_SLOT
                && dst
                    .ensure_channel_uninitialized_for_restore(
                        ti,
                        TileChannelKind::Graphite,
                        device,
                        encoder,
                    )
                    .is_ok()
            {
                let dst_slot = dst.entries[idx].graphite_slot;
                if let (Some(sp), Some(dp)) = (self.graphite.as_ref(), dst.graphite.as_ref()) {
                    sp.copy_slot_to(encoder, src_e.graphite_slot, dp, dst_slot);
                }
            }
            if src_e.mask_slot != UNALLOCATED_SLOT
                && dst
                    .ensure_channel_uninitialized_for_restore(
                        ti,
                        TileChannelKind::Mask,
                        device,
                        encoder,
                    )
                    .is_ok()
            {
                let dst_slot = dst.entries[idx].mask_slot;
                if let (Some(sp), Some(dp)) = (self.mask.as_ref(), dst.mask.as_ref()) {
                    sp.copy_slot_to(encoder, src_e.mask_slot, dp, dst_slot);
                }
            }
            if src_e.fluid_half_slot != UNALLOCATED_SLOT
                && dst
                    .ensure_channel_uninitialized_for_restore(
                        ti,
                        TileChannelKind::FluidHalf,
                        device,
                        encoder,
                    )
                    .is_ok()
            {
                let dst_slot = dst.entries[idx].fluid_half_slot;
                if let (Some(sp), Some(dp)) = (self.fluid_half.as_ref(), dst.fluid_half.as_ref()) {
                    sp.copy_slot_to(encoder, src_e.fluid_half_slot, dp, dst_slot);
                }
            }
            if src_e.fluid_full_slot != UNALLOCATED_SLOT
                && dst
                    .ensure_channel_uninitialized_for_restore(
                        ti,
                        TileChannelKind::FluidFull,
                        device,
                        encoder,
                    )
                    .is_ok()
            {
                let dst_slot = dst.entries[idx].fluid_full_slot;
                if let (Some(sp), Some(dp)) = (self.fluid_full.as_ref(), dst.fluid_full.as_ref()) {
                    sp.copy_slot_to(encoder, src_e.fluid_full_slot, dp, dst_slot);
                }
                if let (Some(sp), Some(dp)) =
                    (self.fluid_water_f32.as_ref(), dst.fluid_water_f32.as_ref())
                {
                    sp.copy_slot_to(encoder, src_e.fluid_full_slot, dp, dst_slot);
                }
            }
            for b in 0..MAX_SLOT_BANKS {
                if src_e.wet_conc_slots[b] != UNALLOCATED_SLOT
                    && dst
                        .ensure_channel_uninitialized_for_restore(
                            ti,
                            TileChannelKind::WetBank(b as u8),
                            device,
                            encoder,
                        )
                        .is_ok()
                {
                    let dst_slot = dst.entries[idx].wet_conc_slots[b];
                    if let (Some(sp), Some(dp)) = (
                        self.wet_conc_banks[b].as_ref(),
                        dst.wet_conc_banks[b].as_ref(),
                    ) {
                        sp.copy_slot_to(encoder, src_e.wet_conc_slots[b], dp, dst_slot);
                    }
                }
                if src_e.settled_slots[b] != UNALLOCATED_SLOT
                    && dst
                        .ensure_channel_uninitialized_for_restore(
                            ti,
                            TileChannelKind::SettledBank(b as u8),
                            device,
                            encoder,
                        )
                        .is_ok()
                {
                    let dst_slot = dst.entries[idx].settled_slots[b];
                    if let (Some(sp), Some(dp)) = (
                        self.settled_conc_banks[b].as_ref(),
                        dst.settled_conc_banks[b].as_ref(),
                    ) {
                        sp.copy_slot_to(encoder, src_e.settled_slots[b], dp, dst_slot);
                    }
                }
            }
            if (src_e.flags & TILE_FLAG_ACTIVE_WET) != 0 {
                dst.entries[idx].flags |= TILE_FLAG_ACTIVE_WET;
                if dst.active_set.insert(ti) {
                    dst.active_tiles.push(ti);
                }
            }
        }
        dst.mark_tile_table_all_dirty();
        dst.active_tiles_dirty = true;
        dst.mark_all_tiles_dirty();
        dst.sync_gpu_metadata(queue);
    }

    /// Tiny single-pixel GPU readback for exact `sample_canvas_physical(x, y)` (~128 bytes total!).
    pub fn read_pixel_physical(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        px: u32,
        py: u32,
    ) -> PixelPhysicalReadback {
        let mut out = PixelPhysicalReadback {
            dry_t: [1.0; 8],
            ..Default::default()
        };
        if px >= self.canvas_width || py >= self.canvas_height {
            return out;
        }
        let tx = px / TILE_SIZE;
        let ty = py / TILE_SIZE;
        let lx = px % TILE_SIZE;
        let ly = py % TILE_SIZE;
        let tile_idx = (ty * self.grid_w + tx) as usize;
        let Some(e) = self.entries.get(tile_idx) else {
            return out;
        };
        let pix_off_in_tile = (ly * TILE_SIZE + lx) as u64;

        // Staging buffer layout (total 112 bytes, aligned to 4 bytes):
        //   0..8:   fluid_water_f32 (8 B)
        //   8..40:  wet_conc[0..4] (4 * 8 B = 32 B)
        //  40..72:  settled[0..4] (4 * 8 B = 32 B)
        //  72..104: dry_rt (32 B)
        // 104..108: graphite (4 B)
        // 108..112: masking-fluid packed `R8x4` word holding this pixel (4 B)
        const STAGING_SIZE: u64 = 112;
        let mut has_any = false;
        let staging = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("pixel_physical_readback"),
            size: STAGING_SIZE,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });

        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("read_pixel_physical"),
        });

        let has_water_f32 = e.fluid_full_slot != UNALLOCATED_SLOT && self.fluid_water_f32.is_some();
        if has_water_f32 {
            if let Some(pool) = self.fluid_water_f32.as_ref() {
                let off =
                    e.fluid_full_slot as u64 * FLUID_WATER_F32_TILE_BYTES + pix_off_in_tile * 8;
                enc.copy_buffer_to_buffer(pool.read_buffer(), off, &staging, 0, 8);
                has_any = true;
            }
        }
        for b in 0..MAX_SLOT_BANKS {
            if e.wet_conc_slots[b] != UNALLOCATED_SLOT {
                if let Some(pool) = self.wet_conc_banks[b].as_ref() {
                    let off =
                        e.wet_conc_slots[b] as u64 * CONC_BANK_TILE_BYTES + pix_off_in_tile * 8;
                    enc.copy_buffer_to_buffer(
                        pool.read_buffer(),
                        off,
                        &staging,
                        8 + (b as u64) * 8,
                        8,
                    );
                    has_any = true;
                }
            }
            if e.settled_slots[b] != UNALLOCATED_SLOT {
                if let Some(pool) = self.settled_conc_banks[b].as_ref() {
                    let off =
                        e.settled_slots[b] as u64 * CONC_BANK_TILE_BYTES + pix_off_in_tile * 8;
                    enc.copy_buffer_to_buffer(pool.buffer(), off, &staging, 40 + (b as u64) * 8, 8);
                    has_any = true;
                }
            }
        }
        let has_dry_rt =
            e.dry_rt_slot != UNALLOCATED_SLOT && (e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0;
        if has_dry_rt {
            let (slab_idx, local) = decode_slab_slot(e.dry_rt_slot);
            if let Some(Some(pool)) = self.dry_rt.slabs.get(slab_idx as usize) {
                let off = local as u64 * DRY_RT_TILE_BYTES + pix_off_in_tile * 32;
                enc.copy_buffer_to_buffer(pool.buffer(), off, &staging, 72, 32);
                has_any = true;
            }
        }
        if e.graphite_slot != UNALLOCATED_SLOT {
            if let Some(pool) = self.graphite.as_ref() {
                let off = e.graphite_slot as u64 * GRAPHITE_TILE_BYTES + pix_off_in_tile * 4;
                enc.copy_buffer_to_buffer(pool.buffer(), off, &staging, 104, 4);
                has_any = true;
            }
        }
        if e.mask_slot != UNALLOCATED_SLOT {
            if let Some(pool) = self.mask.as_ref() {
                let off = e.mask_slot as u64 * MASK_TILE_BYTES + (pix_off_in_tile / 4) * 4;
                enc.copy_buffer_to_buffer(pool.buffer(), off, &staging, 108, 4);
                has_any = true;
            }
        }

        if !has_any {
            return out;
        }

        queue.submit(Some(enc.finish()));
        let (tx, rx) = std::sync::mpsc::channel();
        staging.slice(..).map_async(wgpu::MapMode::Read, move |r| {
            let _ = tx.send(r);
        });
        let _ = device.poll(wgpu::PollType::wait_indefinitely());
        if !matches!(rx.recv(), Ok(Ok(()))) {
            return out;
        }

        if let Ok(mapped) = staging.slice(..).get_mapped_range() {
            let u32s: &[u32] = bytemuck::cast_slice(&mapped);
            if has_water_f32 {
                let fw = f32::from_bits(u32s[0]);
                let cw = f32::from_bits(u32s[1]);
                out.free_water = if fw.is_finite() { fw.max(0.0) } else { 0.0 };
                out.cap_water = if cw.is_finite() { cw.max(0.0) } else { 0.0 };
            }
            for b in 0..MAX_SLOT_BANKS {
                if e.wet_conc_slots[b] != UNALLOCATED_SLOT {
                    let base = 2 + b * 2;
                    let [c0, c1] = unpack_f16x2(u32s[base]);
                    let [c2, c3] = unpack_f16x2(u32s[base + 1]);
                    out.wet_conc[b * 4] = c0.max(0.0);
                    out.wet_conc[b * 4 + 1] = c1.max(0.0);
                    out.wet_conc[b * 4 + 2] = c2.max(0.0);
                    out.wet_conc[b * 4 + 3] = c3.max(0.0);
                }
                if e.settled_slots[b] != UNALLOCATED_SLOT {
                    let base = 10 + b * 2;
                    let [c0, c1] = unpack_f16x2(u32s[base]);
                    let [c2, c3] = unpack_f16x2(u32s[base + 1]);
                    out.settled_conc[b * 4] = c0.max(0.0);
                    out.settled_conc[b * 4 + 1] = c1.max(0.0);
                    out.settled_conc[b * 4 + 2] = c2.max(0.0);
                    out.settled_conc[b * 4 + 3] = c3.max(0.0);
                }
            }
            if has_dry_rt {
                out.has_dry_rt = true;
                let base = 18;
                for i in 0..4 {
                    let [a, b] = unpack_f16x2(u32s[base + i]);
                    out.dry_r[i * 2] = a.clamp(0.0, 1.0);
                    out.dry_r[i * 2 + 1] = b.clamp(0.0, 1.0);
                }
                for i in 0..4 {
                    let [a, b] = unpack_f16x2(u32s[base + 4 + i]);
                    out.dry_t[i * 2] = a.clamp(0.0, 1.0);
                    out.dry_t[i * 2 + 1] = b.clamp(0.0, 1.0);
                }
            }
            if e.graphite_slot != UNALLOCATED_SLOT {
                let [dens, burn] = unpack_f16x2(u32s[26]);
                out.graphite_density = dens.max(0.0);
                out.graphite_burnish = burn.max(0.0);
            }
            if e.mask_slot != UNALLOCATED_SLOT {
                let shift = (pix_off_in_tile % 4) * 8;
                out.mask_coverage = ((u32s[27] >> shift) & 0xFF) as f32 / 255.0;
            }
        }
        staging.unmap();
        out
    }

    /// Clear all wet, settled, dry, and graphite tile state while preserving existing GPU pool
    /// buffer handles and `pool_generation` so BindGroup caches remain 100% hot across reusable
    /// scratch canvases (e.g. brush gallery preview rendering).
    pub fn clear_preserving_pools(
        &mut self,
        encoder: &mut wgpu::CommandEncoder,
        queue: &wgpu::Queue,
    ) {
        if let Some(p) = self.fluid_half.as_mut() {
            p.clear_preserving_capacity(encoder);
        }
        if let Some(p) = self.fluid_full.as_mut() {
            p.clear_preserving_capacity(encoder);
        }
        if let Some(p) = self.fluid_water_f32.as_mut() {
            p.clear_preserving_capacity(encoder);
        }
        for bank in self.wet_conc_banks.iter_mut().flatten() {
            bank.clear_preserving_capacity(encoder);
        }
        for bank in self.settled_conc_banks.iter_mut().flatten() {
            bank.clear_preserving_capacity(encoder);
        }
        self.dry_rt.clear_preserving_capacity(encoder);
        if let Some(p) = self.graphite.as_mut() {
            p.clear_preserving_capacity(encoder);
        }
        if let Some(p) = self.mask.as_mut() {
            p.clear_preserving_capacity(encoder);
        }

        self.bump_content_epoch();
        for entry in &mut self.entries {
            *entry = GpuTileEntry::default();
        }
        self.active_tiles.clear();
        self.active_set.clear();
        self.pigment_active_tiles.clear();
        self.mark_tile_table_all_dirty();
        self.active_tiles_dirty = true;
        self.mark_all_tiles_dirty();
        self.sync_gpu_metadata(queue);
    }

    /// Clear all wet, settled, dry, and graphite tile state, dropping pools back to lazy None.
    pub fn clear_all(&mut self, _device: &wgpu::Device, queue: &wgpu::Queue) {
        let mut realloc = false;
        if self.fluid_half.take().is_some() {
            realloc = true;
        }
        if self.fluid_full.take().is_some() {
            realloc = true;
        }
        if self.fluid_water_f32.take().is_some() {
            realloc = true;
        }
        for bank in &mut self.wet_conc_banks {
            if bank.take().is_some() {
                realloc = true;
            }
        }
        for bank in &mut self.settled_conc_banks {
            if bank.take().is_some() {
                realloc = true;
            }
        }
        realloc |= self.dry_rt.reset();
        if self.graphite.take().is_some() {
            realloc = true;
        }
        if self.mask.take().is_some() {
            realloc = true;
        }
        if realloc {
            self.pool_generation = self.pool_generation.wrapping_add(1);
        }

        self.bump_content_epoch();
        for entry in &mut self.entries {
            *entry = GpuTileEntry::default();
        }
        self.active_tiles.clear();
        self.active_set.clear();
        self.pigment_active_tiles.clear();
        self.mark_tile_table_all_dirty();
        self.active_tiles_dirty = true;
        self.mark_all_tiles_dirty();
        self.sync_gpu_metadata(queue);
    }

    pub fn stats(&self) -> TilePoolStats {
        let mut bytes = self.dry_rt.allocated_bytes()
            + (self.entries.len() * std::mem::size_of::<GpuTileEntry>()) as u64
            + 3 * (self.entries.len() * std::mem::size_of::<u32>()) as u64;
        if let Some(p) = self.fluid_half.as_ref() {
            bytes += p.allocated_bytes();
        }
        if let Some(p) = self.fluid_full.as_ref() {
            bytes += p.allocated_bytes();
        }
        if let Some(p) = self.fluid_water_f32.as_ref() {
            bytes += p.allocated_bytes();
        }
        for bank in self.wet_conc_banks.iter().flatten() {
            bytes += bank.allocated_bytes();
        }
        let mut settled_tiles = 0u32;
        for bank in self.settled_conc_banks.iter().flatten() {
            bytes += bank.allocated_bytes();
            settled_tiles = settled_tiles.max(bank.live_tiles());
        }
        let graphite_tiles = if let Some(g) = self.graphite.as_ref() {
            bytes += g.allocated_bytes();
            g.live_tiles()
        } else {
            0
        };
        let mask_tiles = if let Some(m) = self.mask.as_ref() {
            bytes += m.allocated_bytes();
            m.live_tiles()
        } else {
            0
        };
        TilePoolStats {
            active_wet_tiles: self.active_tiles.len() as u32,
            settled_tiles,
            dry_rt_tiles: self.dry_rt.live_tiles(),
            graphite_tiles,
            mask_tiles,
            total_grid_tiles: self.total_tiles(),
            vram_bytes: bytes,
        }
    }

    /// Write full-precision `[free_w, cap_w, wet_m, evap_e]` pixels (`64*64 = 4096` entries)
    /// into an already-allocated `FluidFull` tile, populating `fluid_water_f32` in full `f32`
    /// and compact `RG16F` `(wet_m, evap_e)` into `fluid_full`.
    pub fn write_fluid_tile_f32(
        &self,
        queue: &wgpu::Queue,
        tile_idx: u32,
        pixels: &[[f32; 4]],
    ) -> bool {
        if pixels.len() != (TILE_SIZE * TILE_SIZE) as usize {
            return false;
        }
        let Some(entry) = self.entries.get(tile_idx as usize) else {
            return false;
        };
        if entry.fluid_full_slot == UNALLOCATED_SLOT {
            return false;
        }
        let (Some(ff_pool), Some(fw_pool)) =
            (self.fluid_full.as_ref(), self.fluid_water_f32.as_ref())
        else {
            return false;
        };
        let mut ff_u32 = vec![0u32; (TILE_SIZE * TILE_SIZE) as usize];
        let mut fw_f32 = vec![0.0f32; (TILE_SIZE * TILE_SIZE * 2) as usize];
        for (i, &[fw, cw, wm, ee]) in pixels.iter().enumerate() {
            let fw_c = if fw.is_finite() { fw.max(0.0) } else { 0.0 };
            let cw_c = if cw.is_finite() { cw.max(0.0) } else { 0.0 };
            let wm_c = if wm.is_finite() {
                wm.clamp(0.0, 1.0)
            } else {
                0.0
            };
            let ee_c = if ee.is_finite() {
                ee.clamp(0.0, 1.0)
            } else {
                0.0
            };
            fw_f32[i * 2] = fw_c;
            fw_f32[i * 2 + 1] = cw_c;
            ff_u32[i] = pack_f16x2(wm_c, ee_c);
        }
        ff_pool.write_slot_bytes(queue, entry.fluid_full_slot, bytemuck::cast_slice(&ff_u32));
        fw_pool.write_slot_bytes(queue, entry.fluid_full_slot, bytemuck::cast_slice(&fw_f32));
        true
    }

    /// Batched readback of full-precision `f32` `[free_w, cap_w]` tiles from `fluid_water_f32`.
    pub fn capture_fluid_water_f32_tiles(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        tile_indices: &[u32],
    ) -> Vec<(u32, Vec<[f32; 2]>)> {
        let Some(pool) = self.fluid_water_f32.as_ref() else {
            return Vec::new();
        };
        let mut plan: Vec<(u32, u32, u64)> = Vec::new();
        let mut total_bytes = 0u64;
        for &ti in tile_indices {
            if let Some(e) = self.entries.get(ti as usize) {
                if e.fluid_full_slot != UNALLOCATED_SLOT {
                    plan.push((ti, e.fluid_full_slot, total_bytes));
                    total_bytes += FLUID_WATER_F32_TILE_BYTES;
                }
            }
        }
        if total_bytes == 0 {
            return Vec::new();
        }
        let staging = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("capture_fluid_water_f32_staging"),
            size: total_bytes,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("capture_fluid_water_f32"),
        });
        for &(_, slot, dst_off) in &plan {
            enc.copy_buffer_to_buffer(
                pool.read_buffer(),
                slot as u64 * FLUID_WATER_F32_TILE_BYTES,
                &staging,
                dst_off,
                FLUID_WATER_F32_TILE_BYTES,
            );
        }
        queue.submit(Some(enc.finish()));
        let (tx, rx) = std::sync::mpsc::channel();
        staging.slice(..).map_async(wgpu::MapMode::Read, move |r| {
            let _ = tx.send(r);
        });
        let _ = device.poll(wgpu::PollType::wait_indefinitely());
        if !matches!(rx.recv(), Ok(Ok(()))) {
            return Vec::new();
        }
        let mut out = Vec::with_capacity(plan.len());
        if let Ok(mapped) = staging.slice(..).get_mapped_range() {
            let px_count = (TILE_SIZE * TILE_SIZE) as usize;
            for &(ti, _, off) in &plan {
                let s = off as usize;
                let e = s + FLUID_WATER_F32_TILE_BYTES as usize;
                let floats: &[f32] = bytemuck::cast_slice(&mapped[s..e]);
                let mut tile_px = Vec::with_capacity(px_count);
                for i in 0..px_count {
                    tile_px.push([floats[i * 2], floats[i * 2 + 1]]);
                }
                out.push((ti, tile_px));
            }
        }
        staging.unmap();
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn block_on_sync<F: std::future::Future>(future: F) -> F::Output {
        use std::pin::pin;
        use std::task::{Context, Poll, Wake, Waker};
        struct ThreadWaker(std::thread::Thread);
        impl Wake for ThreadWaker {
            fn wake(self: std::sync::Arc<Self>) {
                self.0.unpark();
            }
        }
        let waker = Waker::from(std::sync::Arc::new(ThreadWaker(std::thread::current())));
        let mut cx = Context::from_waker(&waker);
        let mut pinned = pin!(future);
        loop {
            match pinned.as_mut().poll(&mut cx) {
                Poll::Ready(val) => return val,
                Poll::Pending => std::thread::park(),
            }
        }
    }

    #[test]
    fn canvas_preset_const_dimensions_match_runtime_and_fit_slab_capacity() {
        for preset in ALL_CANVAS_PRESETS {
            assert_eq!(
                canvas_preset_dims_const(preset),
                preset.dimensions(),
                "const dimension mirror drifted from CanvasSizePreset::dimensions() for {preset:?}"
            );
            let (tx, ty) = tile_grid_dims(preset.dimensions().0, preset.dimensions().1);
            assert_eq!(canvas_preset_tile_count_const(preset), tx * ty);
            assert!(tx * ty <= MAX_DRY_RT_CAPACITY_TILES);
        }
    }

    #[test]
    fn dry_rt_multi_slab_pool_exhaustion_returns_err_instead_of_panicking() {
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle());
        let adapter = block_on_sync(instance.request_adapter(&wgpu::RequestAdapterOptions {
            power_preference: wgpu::PowerPreference::HighPerformance,
            compatible_surface: None,
            force_fallback_adapter: false,
            apply_limit_buckets: false,
        }))
        .expect("headless GPU adapter");
        let (device, _queue) = block_on_sync(adapter.request_device(&wgpu::DeviceDescriptor {
            label: Some("tile_pool_test_device"),
            required_features: wgpu::Features::empty(),
            required_limits: adapter.limits(),
            experimental_features: wgpu::ExperimentalFeatures::disabled(),
            memory_hints: wgpu::MemoryHints::Performance,
            trace: wgpu::Trace::Off,
            ..Default::default()
        }))
        .expect("headless GPU device");

        let mut pool = DryRtMultiSlabPool::new(&device);
        // Seed all 4 slabs with 1-tile max capacity (4 * 128 KiB total) to deterministically
        // exercise the exact slab-exhaustion error path without allocating 512 MiB of VRAM.
        for (i, slot) in pool.slabs.iter_mut().enumerate() {
            let label = ["test_dry_0", "test_dry_1", "test_dry_2", "test_dry_3"][i];
            *slot = Some(SingleSlabPool::new(&device, label, DRY_RT_TILE_BYTES, 1, 1));
        }

        let mut encoder = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("test_dry_rt_exhaust"),
        });
        for expected_slab in 0..MAX_DRY_RT_SLABS as u32 {
            let (handle, _) = pool
                .allocate(&device, &mut encoder)
                .expect("slab capacity still available");
            assert_eq!(decode_slab_slot(handle), (expected_slab, 0));
        }
        let err = pool
            .allocate(&device, &mut encoder)
            .expect_err("5th allocation must return Err instead of panicking");
        assert!(err.contains("exhausted"), "unexpected error: {err}");
    }

    fn create_headless_device() -> (wgpu::Device, wgpu::Queue) {
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle());
        let adapter = block_on_sync(instance.request_adapter(&wgpu::RequestAdapterOptions {
            power_preference: wgpu::PowerPreference::HighPerformance,
            compatible_surface: None,
            force_fallback_adapter: false,
            apply_limit_buckets: false,
        }))
        .expect("headless GPU adapter");
        block_on_sync(adapter.request_device(&wgpu::DeviceDescriptor {
            label: Some("tile_pool_unit_test_device"),
            required_features: wgpu::Features::empty(),
            required_limits: adapter.limits(),
            experimental_features: wgpu::ExperimentalFeatures::disabled(),
            memory_hints: wgpu::MemoryHints::Performance,
            trace: wgpu::Trace::Off,
            ..Default::default()
        }))
        .expect("headless GPU device")
    }

    #[test]
    fn single_and_ping_pong_slab_pool_alloc_free_reuse_growth_and_clear() {
        let (device, queue) = create_headless_device();
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("test_slab_pools"),
        });

        // SingleSlabPool: growth, free-list LIFO reuse, clear_preserving_capacity, reset.
        let mut single = SingleSlabPool::new(&device, "test_single", 256, 2, 16);
        let (s0, r0) = single.allocate(&device, &mut enc).expect("s0");
        let (s1, r1) = single.allocate(&device, &mut enc).expect("s1");
        let (s2, r2) = single.allocate(&device, &mut enc).expect("s2");
        assert_eq!((s0, r0), (0, false));
        assert_eq!((s1, r1), (1, false));
        assert_eq!((s2, r2), (2, true));
        assert_eq!(single.capacity, 4);
        assert_eq!(single.live_tiles(), 3);

        single.free(1);
        assert_eq!(single.live_tiles(), 2);
        let (reused, r_reuse) = single.allocate(&device, &mut enc).expect("reuse");
        assert_eq!((reused, r_reuse), (1, false));
        assert_eq!(single.live_tiles(), 3);

        single.clear_preserving_capacity(&mut enc);
        assert_eq!(single.capacity, 4);
        assert_eq!(single.live_tiles(), 0);
        assert_eq!(
            single.allocate(&device, &mut enc).expect("after clear").0,
            0
        );

        single.reset(&device, &queue);
        assert_eq!(single.live_tiles(), 0);

        // PingPongSlabPool: swap parity, growth preserves read_idx, free/reuse, clear.
        let mut pp = PingPongSlabPool::new(&device, "pp_a", "pp_b", 256, 2, 16);
        assert_eq!(pp.read_idx(), 0);
        let (p0, _) = pp.allocate(&device, &mut enc).expect("p0");
        let (p1, _) = pp.allocate(&device, &mut enc).expect("p1");
        assert_eq!((p0, p1), (0, 1));
        pp.swap();
        assert_eq!(pp.read_idx(), 1);
        let (p2, grew) = pp.allocate(&device, &mut enc).expect("p2");
        assert_eq!((p2, grew), (2, true));
        assert_eq!(pp.read_idx(), 1);
        pp.free(0);
        assert_eq!(
            pp.allocate(&device, &mut enc).expect("pp reuse"),
            (0, false)
        );
        pp.clear_preserving_capacity(&mut enc);
        assert_eq!(pp.read_idx(), 0);
        assert_eq!(pp.live_tiles(), 0);

        queue.submit(Some(enc.finish()));
    }

    #[test]
    fn single_and_ping_pong_slab_pool_exhaustion_returns_err_instead_of_panicking() {
        let (device, _queue) = create_headless_device();
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("test_slab_exhaustion"),
        });

        let mut single = SingleSlabPool::new(&device, "exhaust_single", 256, 1, 2);
        assert!(single.allocate(&device, &mut enc).is_ok());
        assert!(single.allocate_uninitialized(&device, &mut enc).is_ok());
        let err_single = single
            .allocate(&device, &mut enc)
            .expect_err("3rd allocation past max_tiles=2 must return Err");
        assert!(err_single.contains("exceeded max capacity"));
        assert!(single.allocate_uninitialized(&device, &mut enc).is_err());

        let mut pp = PingPongSlabPool::new(&device, "exhaust_pp_a", "exhaust_pp_b", 256, 1, 2);
        assert!(pp.allocate(&device, &mut enc).is_ok());
        assert!(pp.allocate_uninitialized(&device, &mut enc).is_ok());
        let err_pp = pp
            .allocate(&device, &mut enc)
            .expect_err("3rd ping-pong allocation past max_tiles=2 must return Err");
        assert!(err_pp.contains("exceeded max capacity"));
        assert!(pp.allocate_uninitialized(&device, &mut enc).is_err());
    }

    #[test]
    fn unpack_fluid_full_tile_to_water_f32_decodes_f16_and_clamps_negatives() {
        let mut fluid_full_raw = vec![0u8; LEGACY_FLUID_FULL_TILE_BYTES as usize];
        let samples: [(f32, f32, f32, f32); 4] = [
            (2.25, 0.375, 1.0, 0.5),
            (0.00390625, 0.125, 0.25, 0.0),
            (-0.5, -0.25, 0.0, 0.0),
            (0.0, 0.625, 0.8, 0.2),
        ];
        for (i, &(fw, cw, wm, ev)) in samples.iter().enumerate() {
            let p0 = pack_f16x2(fw, cw).to_le_bytes();
            let p1 = pack_f16x2(wm, ev).to_le_bytes();
            fluid_full_raw[i * 8..i * 8 + 4].copy_from_slice(&p0);
            fluid_full_raw[i * 8 + 4..i * 8 + 8].copy_from_slice(&p1);
        }

        let mut water_f32_bytes = vec![0u8; FLUID_WATER_F32_TILE_BYTES as usize];
        let mut rg16f_bytes = vec![0u8; FLUID_FULL_TILE_BYTES as usize];
        unpack_fluid_full_tile_to_water_f32(&fluid_full_raw, &mut water_f32_bytes);
        let mut split_water_bytes = vec![0u8; FLUID_WATER_F32_TILE_BYTES as usize];
        split_legacy_fluid_full_tile(&fluid_full_raw, &mut rg16f_bytes, &mut split_water_bytes);
        assert_eq!(water_f32_bytes, split_water_bytes);
        let floats: &[f32] = bytemuck::cast_slice(&water_f32_bytes);
        assert_eq!(floats.len(), 4096 * 2);

        // Exact f16-representable values roundtrip cleanly; negative inputs clamp to 0.0.
        assert!((floats[0] - 2.25).abs() < 1e-4);
        assert!((floats[1] - 0.375).abs() < 1e-4);
        assert!((floats[2] - 0.00390625).abs() < 1e-6);
        assert!((floats[3] - 0.125).abs() < 1e-4);
        assert_eq!(floats[4], 0.0);
        assert_eq!(floats[5], 0.0);
        assert_eq!(floats[6], 0.0);
        assert!((floats[7] - 0.625).abs() < 1e-4);
        // Verify RG16F (wet_m, evap_e) extraction matches exact word 1.
        let rg_u32: &[u32] = bytemuck::cast_slice(&rg16f_bytes);
        let [wm0, ev0] = unpack_f16x2(rg_u32[0]);
        assert!((wm0 - 1.0).abs() < 1e-4 && (ev0 - 0.5).abs() < 1e-4);
        let [wm3, ev3] = unpack_f16x2(rg_u32[3]);
        assert!((wm3 - 0.8).abs() < 1e-3 && (ev3 - 0.2).abs() < 1e-3);
    }

    #[test]
    fn sparse_tile_manager_fluid_water_f32_lockstep_restore_clone_and_readback() {
        let (device, queue) = create_headless_device();
        let mut mgr = SparseTileManager::new(&device, 128, 128);

        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("test_f32_lockstep"),
        });
        mgr.ensure_wet_tile_with_banks(0, 0b0001, &device, &mut enc);
        queue.submit(Some(enc.finish()));
        mgr.sync_gpu_metadata(&queue);

        assert_eq!(mgr.fluid_full_read_idx(), mgr.fluid_water_f32_read_idx());
        mgr.swap_fluid_full();
        assert_eq!(mgr.fluid_full_read_idx(), mgr.fluid_water_f32_read_idx());
        assert!(mgr.stats().vram_bytes >= FLUID_WATER_F32_TILE_BYTES * 2);

        // Write a sub-f16-ULP f32 value (at 2.2, f16 ULP is 0.001953125; 2.200317 is not f16-exact!).
        let exact_free = 2.200_317_f32;
        let exact_cap = 0.312_573_f32;
        let mut tile_px = vec![[0.0f32; 4]; 4096];
        tile_px[10 * 64 + 12] = [exact_free, exact_cap, 1.0, 0.25];
        mgr.write_fluid_tile_f32(&queue, 0, &tile_px);

        let read = mgr.read_pixel_physical(&device, &queue, 12, 10);
        assert!(
            (read.free_water - exact_free).abs() < 1e-5,
            "read_pixel_physical must return true f32 free_water ({} vs {exact_free})",
            read.free_water
        );
        assert!(
            (read.cap_water - exact_cap).abs() < 1e-5,
            "read_pixel_physical must return true f32 cap_water ({} vs {exact_cap})",
            read.cap_water
        );

        // Cloning GPU tiles must preserve exact f32 water slab values.
        let mut cloned = SparseTileManager::new(&device, 128, 128);
        let mut clone_enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("test_clone_f32"),
        });
        mgr.clone_gpu_tiles_into(&device, &queue, &mut clone_enc, &mut cloned);
        queue.submit(Some(clone_enc.finish()));
        cloned.sync_gpu_metadata(&queue);
        let cloned_read = cloned.read_pixel_physical(&device, &queue, 12, 10);
        assert!((cloned_read.free_water - exact_free).abs() < 1e-5);
        assert!((cloned_read.cap_water - exact_cap).abs() < 1e-5);

        // Restoring FluidFull (16 KiB RG16F) + FluidWaterF32 (32 KiB 2xf32) must preserve exact f32 water.
        let mut ff_bytes = vec![0u8; FLUID_FULL_TILE_BYTES as usize];
        let mut fw_bytes = vec![0u8; FLUID_WATER_F32_TILE_BYTES as usize];
        let p1 = pack_f16x2(0.9, 0.1).to_le_bytes();
        let px_idx = 5 * 64 + 7;
        ff_bytes[px_idx * 4..px_idx * 4 + 4].copy_from_slice(&p1);
        fw_bytes[px_idx * 8..px_idx * 8 + 4].copy_from_slice(&1.750_123_f32.to_le_bytes());
        fw_bytes[px_idx * 8 + 4..px_idx * 8 + 8].copy_from_slice(&0.437_891_f32.to_le_bytes());

        let mut restored = SparseTileManager::new(&device, 128, 128);
        restored.restore_tiles_bytes(
            &device,
            &queue,
            &[
                ((0, TileChannelKind::FluidFull), Some(ff_bytes.as_slice())),
                (
                    (0, TileChannelKind::FluidWaterF32),
                    Some(fw_bytes.as_slice()),
                ),
            ],
        );
        let restored_px = restored.read_pixel_physical(&device, &queue, 7, 5);
        assert!((restored_px.free_water - 1.750_123_f32).abs() < 1e-6);
        assert!((restored_px.cap_water - 0.437_891_f32).abs() < 1e-6);
    }

    #[test]
    fn sparse_tile_manager_releases_empty_settled_banks_and_compacts_pools() {
        let (device, queue) = create_headless_device();
        let mut mgr = SparseTileManager::new(&device, 128, 128);
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("test_settled_release"),
        });
        // Allocate settled banks 0, 1, 2 on tiles 0 and 1.
        mgr.ensure_wet_tile_with_banks(0, 0b0111, &device, &mut enc);
        mgr.ensure_wet_tile_with_banks(1, 0b0111, &device, &mut enc);
        queue.submit(Some(enc.finish()));

        let vram_before = mgr.stats().vram_bytes;
        assert_eq!(mgr.active_settled_banks_mask(), 0b0111);

        // Release empty banks 1 & 2 on tile 0 (keep only bank 0).
        let freed_t0 = mgr.release_empty_settled_banks(0, 0b0001);
        assert_eq!(freed_t0, 2);
        assert_ne!(mgr.entries()[0].settled_slots[0], UNALLOCATED_SLOT);
        assert_eq!(mgr.entries()[0].settled_slots[1], UNALLOCATED_SLOT);
        assert_eq!(mgr.entries()[0].settled_slots[2], UNALLOCATED_SLOT);
        // Tile 1 still holds banks 1 & 2, so pools cannot compact yet.
        assert!(!mgr.compact_empty_settled_pools());

        // Release empty banks 1 & 2 on tile 1 -> now banks 1 & 2 are globally empty and drop!
        let freed_t1 = mgr.release_empty_settled_banks(1, 0b0001);
        assert_eq!(freed_t1, 2);
        assert!(mgr.compact_empty_settled_pools());
        assert_eq!(mgr.active_settled_banks_mask(), 0b0001);
        assert!(
            mgr.stats().vram_bytes < vram_before,
            "compacting empty settled pools must reclaim VRAM ({} < {})",
            mgr.stats().vram_bytes,
            vram_before
        );
    }

    #[test]
    fn sparse_tile_manager_caps_non_pot_slabs_compacts_and_shrinks_hysteretically() {
        let (device, queue) = create_headless_device();

        // 1. Non-PoT canvas (192x192 => 3x3 = 9 tiles): slab capacity must cap at total_tiles (9).
        let mut small = SparseTileManager::new(&device, 192, 192);
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("test_non_pot_cap"),
        });
        let small_tiles: Vec<u32> = (0..9).collect();
        small.reserve_wet_tiles_with_banks(&small_tiles, 0b0001, &device, &mut enc);
        for &ti in &small_tiles {
            small.ensure_wet_tile_with_banks(ti, 0b0001, &device, &mut enc);
        }
        queue.submit(Some(enc.finish()));
        let small_vram = small.stats().vram_bytes;
        // 9 tiles * (8 KiB half + 32 KiB full + 32 KiB f32 + 32 KiB wet0) * 2 + 9 * 32 KiB settled0 ≈ 2.2 MiB,
        // strictly below what an uncapped 16-tile slab would reserve (~3.9 MiB).
        assert!(
            small_vram < 3 * 1024 * 1024,
            "9-tile canvas must cap slabs at total_tiles=9 (got {small_vram} bytes)"
        );

        // 2. Hysteretic wet-slab shrink on a 2048x2048 canvas (1024 tiles):
        // Allocate 320 tiles (cap=512), retire 310 -> 10 live (< 512/4 = 128), shrink must reclaim VRAM
        // while preserving exact f32 water on surviving tile #5!
        let mut mgr = SparseTileManager::new(&device, 2048, 2048);
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("test_hysteretic_grow"),
        });
        let grow_tiles: Vec<u32> = (0..320).collect();
        mgr.reserve_wet_tiles_with_banks(&grow_tiles, 0b0001, &device, &mut enc);
        for &ti in &grow_tiles {
            mgr.ensure_wet_tile_with_banks(ti, 0b0001, &device, &mut enc);
        }
        queue.submit(Some(enc.finish()));
        mgr.sync_gpu_metadata(&queue);

        let exact_free = 1.625_123_f32;
        let exact_cap = 0.275_456_f32;
        let mut px = vec![[0.0f32; 4]; 4096];
        px[3 * 64 + 4] = [exact_free, exact_cap, 0.9, 0.2];
        mgr.write_fluid_tile_f32(&queue, 5, &px);

        let vram_peak = mgr.stats().vram_bytes;
        assert!(!mgr.needs_wet_pool_shrink());

        for ti in 10..320u32 {
            mgr.retire_wet_tile(ti);
        }
        assert!(mgr.needs_wet_pool_shrink());

        let mut shrink_enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("test_hysteretic_shrink"),
        });
        assert!(mgr.maybe_shrink_wet_pools(&device, &mut shrink_enc));
        queue.submit(Some(shrink_enc.finish()));
        mgr.sync_gpu_metadata(&queue);

        let vram_after_shrink = mgr.stats().vram_bytes;
        // Wet slabs halve from cap=512 to MIN_SHRINK_CAP=256 (~44 MiB reclaimed: 8+16+32+32 KiB x 2 x 256), while settled_conc stays live.
        assert!(
            vram_peak.saturating_sub(vram_after_shrink) >= 42 * 1024 * 1024,
            "hysteretic shrink must reclaim >= 42 MiB of wet slab VRAM ({vram_after_shrink} vs peak {vram_peak})"
        );
        assert!(!mgr.needs_wet_pool_shrink());

        let surviving = mgr.read_pixel_physical(&device, &queue, 5 * 64 + 4, 3);
        assert!((surviving.free_water - exact_free).abs() < 1e-5);
        assert!((surviving.cap_water - exact_cap).abs() < 1e-5);

        // 2b. Hysteretic `settled_conc` slab shrink: write a settled pigment value to tile #5,
        // release settled bank 0 on tiles 10..320 (live=10 < 512/4=128), shrink, and verify
        // >= 7.5 MiB VRAM reclaimed while preserving exact settled pigment on tile #5!
        let settled_slot_5 = mgr.entries()[5].settled_slots[0];
        assert_ne!(settled_slot_5, UNALLOCATED_SLOT);
        let mut settled_tile_bytes = vec![0u8; CONC_BANK_TILE_BYTES as usize];
        let pix_idx = 3 * 64 + 4;
        let expected_settled = [0.42f32, 0.18, 0.0, 0.0];
        let packed_s = [
            pack_f16x2(expected_settled[0], expected_settled[1]),
            pack_f16x2(expected_settled[2], expected_settled[3]),
        ];
        settled_tile_bytes[pix_idx * 8..pix_idx * 8 + 8]
            .copy_from_slice(bytemuck::bytes_of(&packed_s));
        queue.write_buffer(
            mgr.settled_buffer(0),
            settled_slot_5 as u64 * CONC_BANK_TILE_BYTES,
            &settled_tile_bytes,
        );
        for ti in 10..320u32 {
            mgr.release_empty_settled_banks(ti, 0);
        }
        assert!(mgr.needs_settled_pool_shrink());
        let vram_before_settled_shrink = mgr.stats().vram_bytes;
        let mut settled_shrink_enc =
            device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("test_settled_hysteretic_shrink"),
            });
        assert!(mgr.maybe_shrink_settled_pools(&device, &mut settled_shrink_enc));
        queue.submit(Some(settled_shrink_enc.finish()));
        mgr.sync_gpu_metadata(&queue);
        let vram_after_settled_shrink = mgr.stats().vram_bytes;
        assert!(
            vram_before_settled_shrink.saturating_sub(vram_after_settled_shrink) >= 7 * 1024 * 1024,
            "hysteretic settled shrink must reclaim ~8 MiB (512 -> 256 slots of 32 KiB; {} vs {})",
            vram_after_settled_shrink,
            vram_before_settled_shrink
        );
        assert!(!mgr.needs_settled_pool_shrink());
        let surviving_settled = mgr.read_pixel_physical(&device, &queue, 5 * 64 + 4, 3);
        assert!((surviving_settled.settled_conc[0] - expected_settled[0]).abs() < 2e-3);
        assert!((surviving_settled.settled_conc[1] - expected_settled[1]).abs() < 2e-3);

        // 3. Empty DryRt, graphite, and mask pools drop cleanly via compact_empty_pools.
        let mut aux_enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("test_compact_aux"),
        });
        mgr.ensure_dry_rt_uninitialized(0, &device, &mut aux_enc);
        mgr.ensure_graphite_tile(0, &device, &mut aux_enc);
        mgr.ensure_mask_tile(0, &device, &mut aux_enc);
        queue.submit(Some(aux_enc.finish()));
        let vram_with_aux = mgr.stats().vram_bytes;
        mgr.restore_tiles_bytes(
            &device,
            &queue,
            &[
                ((0, TileChannelKind::DryRt), None),
                ((0, TileChannelKind::Graphite), None),
                ((0, TileChannelKind::Mask), None),
            ],
        );
        assert!(
            mgr.stats().vram_bytes < vram_with_aux,
            "restoring DryRt/Graphite/Mask to None must compact empty pools ({} < {})",
            mgr.stats().vram_bytes,
            vram_with_aux
        );
        assert!(!mgr.has_any_mask());
    }
}
