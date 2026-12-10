//! Multi-slab sparse `64x64` storage tile pools (`Storage Buffers`, packed `f16`)
//! with independent lazy allocation per channel family (ADR-0005).

use std::collections::HashSet;

use bytemuck::{Pod, Zeroable};
use engine_core::{HALF_TILE_SIZE, MAX_SLOT_BANKS, TILE_SIZE};
use half::f16;

use crate::{tile_grid_dims, TileChannelFamily, TileCoord};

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

/// Packed bytes per tile for each channel family.
pub const FLUID_HALF_TILE_BYTES: u64 = (HALF_TILE_SIZE as u64) * (HALF_TILE_SIZE as u64) * 8; // 8 KiB
pub const FLUID_FULL_TILE_BYTES: u64 = (TILE_SIZE as u64) * (TILE_SIZE as u64) * 8; // 32 KiB
pub const CONC_BANK_TILE_BYTES: u64 = (TILE_SIZE as u64) * (TILE_SIZE as u64) * 8; // 32 KiB
pub const DRY_RT_TILE_BYTES: u64 = (TILE_SIZE as u64) * (TILE_SIZE as u64) * 32; // 128 KiB
pub const GRAPHITE_TILE_BYTES: u64 = (TILE_SIZE as u64) * (TILE_SIZE as u64) * 4; // 16 KiB

/// Maximum tiles per `DryRt` slab (`1024 * 128 KiB = 128 MiB`).
pub const MAX_TILES_PER_DRY_SLAB: u32 = (MAX_SLAB_BYTES / DRY_RT_TILE_BYTES) as u32;

/// Maximum tiles per 32 KiB slab (`4096 * 32 KiB = 128 MiB`).
pub const MAX_TILES_PER_32K_SLAB: u32 = (MAX_SLAB_BYTES / FLUID_FULL_TILE_BYTES) as u32;

/// Maximum tiles per 8 KiB slab (`4096 * 8 KiB = 32 MiB`, bounded by 4K tile count).
pub const MAX_TILES_PER_8K_SLAB: u32 = 4096;

/// GPU-resident tile indirection table entry (`32` bytes, 16-byte aligned).
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Pod, Zeroable)]
pub struct GpuTileEntry {
    pub fluid_half_slot: u32,
    pub fluid_full_slot: u32,
    pub wet_conc_slot: u32,
    pub settled_slot: u32,
    /// Packed `(slab_idx << 24) | local_slot`, or [`UNALLOCATED_SLOT`].
    pub dry_rt_slot: u32,
    pub flags: u32,
    pub _pad0: u32,
    pub _pad1: u32,
}

impl Default for GpuTileEntry {
    fn default() -> Self {
        Self {
            fluid_half_slot: UNALLOCATED_SLOT,
            fluid_full_slot: UNALLOCATED_SLOT,
            wet_conc_slot: UNALLOCATED_SLOT,
            settled_slot: UNALLOCATED_SLOT,
            dry_rt_slot: UNALLOCATED_SLOT,
            flags: 0,
            _pad0: 0,
            _pad1: 0,
        }
    }
}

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

    fn create_buffer(device: &wgpu::Device, label: &'static str, size: u64) -> wgpu::Buffer {
        device.create_buffer(&wgpu::BufferDescriptor {
            label: Some(label),
            size: size.max(32),
            usage: wgpu::BufferUsages::STORAGE
                | wgpu::BufferUsages::COPY_SRC
                | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        })
    }

    /// Allocate a tile slot, growing the GPU buffer if needed.
    /// Returns `(slot_index, buffer_reallocated)`.
    pub fn allocate(
        &mut self,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) -> (u32, bool) {
        if let Some(slot) = self.free_list.pop() {
            encoder.clear_buffer(
                &self.buffer,
                slot as u64 * self.tile_bytes,
                Some(self.tile_bytes),
            );
            return (slot, false);
        }

        let mut reallocated = false;
        if self.next_fresh >= self.capacity {
            let new_cap = (self.capacity.saturating_mul(2)).min(self.max_tiles);
            assert!(
                self.next_fresh < new_cap,
                "tile pool '{}' exceeded max capacity {}",
                self.label,
                self.max_tiles
            );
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
        encoder.clear_buffer(
            &self.buffer,
            slot as u64 * self.tile_bytes,
            Some(self.tile_bytes),
        );
        (slot, reallocated)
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

    pub fn buffer(&self) -> &wgpu::Buffer {
        &self.buffer
    }

    pub fn allocated_bytes(&self) -> u64 {
        self.capacity as u64 * self.tile_bytes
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

    pub fn allocate(
        &mut self,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) -> (u32, bool) {
        if let Some(slot) = self.free_list.pop() {
            let offset = slot as u64 * self.tile_bytes;
            encoder.clear_buffer(&self.buffers[0], offset, Some(self.tile_bytes));
            encoder.clear_buffer(&self.buffers[1], offset, Some(self.tile_bytes));
            return (slot, false);
        }

        let mut reallocated = false;
        if self.next_fresh >= self.capacity {
            let new_cap = (self.capacity.saturating_mul(2)).min(self.max_tiles);
            assert!(
                self.next_fresh < new_cap,
                "ping-pong pool '{}' exceeded max capacity {}",
                self.label_a,
                self.max_tiles
            );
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
        let offset = slot as u64 * self.tile_bytes;
        encoder.clear_buffer(&self.buffers[0], offset, Some(self.tile_bytes));
        encoder.clear_buffer(&self.buffers[1], offset, Some(self.tile_bytes));
        (slot, reallocated)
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

    pub fn live_tiles(&self) -> u32 {
        self.next_fresh.saturating_sub(self.free_list.len() as u32)
    }
}

/// Multi-slab storage pool for 128 KiB `DryRt` tiles (up to 4 slabs × 128 MiB = 4096 tiles in 4K).
pub struct DryRtMultiSlabPool {
    slabs: [Option<SingleSlabPool>; MAX_DRY_RT_SLABS],
    dummy_buffer: wgpu::Buffer,
}

impl DryRtMultiSlabPool {
    pub fn new(device: &wgpu::Device) -> Self {
        let dummy_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("dry_rt_dummy_slab"),
            size: 64,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        Self {
            slabs: [None, None, None, None],
            dummy_buffer,
        }
    }

    /// Lazily allocate a `DryRt` tile slot across slabs `0..4`.
    /// Returns `(encoded_handle, any_buffer_reallocated)`.
    pub fn allocate(
        &mut self,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) -> (u32, bool) {
        const LABELS: [&str; MAX_DRY_RT_SLABS] = [
            "dry_rt_slab_0",
            "dry_rt_slab_1",
            "dry_rt_slab_2",
            "dry_rt_slab_3",
        ];

        for (slab_idx, slot_opt) in self.slabs.iter_mut().enumerate() {
            if let Some(pool) = slot_opt.as_mut() {
                if !pool.free_list.is_empty() || pool.next_fresh < pool.max_tiles {
                    let (local, realloc) = pool.allocate(device, encoder);
                    return (encode_slab_slot(slab_idx as u32, local), realloc);
                }
            } else {
                let mut pool = SingleSlabPool::new(
                    device,
                    LABELS[slab_idx],
                    DRY_RT_TILE_BYTES,
                    32,
                    MAX_TILES_PER_DRY_SLAB,
                );
                let (local, _) = pool.allocate(device, encoder);
                *slot_opt = Some(pool);
                return (encode_slab_slot(slab_idx as u32, local), true);
            }
        }
        panic!("DryRtMultiSlabPool exhausted all {MAX_DRY_RT_SLABS} slabs");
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
    pub total_grid_tiles: u32,
    pub vram_bytes: u64,
}

/// Manages per-canvas tile indirection table, lazy per-family storage pools,
/// active wet tile list, and dirty composite tile list.
pub struct SparseTileManager {
    canvas_width: u32,
    canvas_height: u32,
    grid_w: u32,
    grid_h: u32,
    entries: Vec<GpuTileEntry>,
    tile_table_dirty: bool,
    tile_table_buffer: wgpu::Buffer,

    pub fluid_half: PingPongSlabPool,
    pub fluid_full: PingPongSlabPool,
    pub wet_conc_banks: [Option<PingPongSlabPool>; MAX_SLOT_BANKS],
    pub settled_conc_banks: [Option<SingleSlabPool>; MAX_SLOT_BANKS],
    pub dry_rt: DryRtMultiSlabPool,
    pub graphite: Option<SingleSlabPool>,

    active_tiles: Vec<u32>,
    active_set: HashSet<u32>,
    active_tiles_buffer: wgpu::Buffer,
    active_tiles_dirty: bool,

    dirty_tiles: HashSet<u32>,
    dirty_tiles_buffer: wgpu::Buffer,

    /// Incremented whenever any backing slab buffer is reallocated (signals bind-group rebuild).
    pool_generation: u64,
}

impl SparseTileManager {
    pub fn new(device: &wgpu::Device, canvas_width: u32, canvas_height: u32) -> Self {
        let (grid_w, grid_h) = tile_grid_dims(canvas_width, canvas_height);
        let total = (grid_w * grid_h) as usize;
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

        let dirty_tiles_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("dirty_tiles_list"),
            size: (total.max(1) * std::mem::size_of::<u32>()) as u64,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let fluid_half = PingPongSlabPool::new(
            device,
            "fluid_half_a",
            "fluid_half_b",
            FLUID_HALF_TILE_BYTES,
            64,
            MAX_TILES_PER_8K_SLAB,
        );
        let fluid_full = PingPongSlabPool::new(
            device,
            "fluid_full_a",
            "fluid_full_b",
            FLUID_FULL_TILE_BYTES,
            64,
            MAX_TILES_PER_32K_SLAB,
        );
        let wet_conc_0 = PingPongSlabPool::new(
            device,
            "wet_conc_bank0_a",
            "wet_conc_bank0_b",
            CONC_BANK_TILE_BYTES,
            64,
            MAX_TILES_PER_32K_SLAB,
        );
        let settled_0 = SingleSlabPool::new(
            device,
            "settled_conc_bank0",
            CONC_BANK_TILE_BYTES,
            64,
            MAX_TILES_PER_32K_SLAB,
        );
        let dry_rt = DryRtMultiSlabPool::new(device);

        let mut dirty_tiles = HashSet::with_capacity(total);
        for idx in 0..total as u32 {
            dirty_tiles.insert(idx);
        }

        Self {
            canvas_width,
            canvas_height,
            grid_w,
            grid_h,
            entries,
            tile_table_dirty: true,
            tile_table_buffer,
            fluid_half,
            fluid_full,
            wet_conc_banks: [Some(wet_conc_0), None, None, None],
            settled_conc_banks: [Some(settled_0), None, None, None],
            dry_rt,
            graphite: None,
            active_tiles: Vec::new(),
            active_set: HashSet::new(),
            active_tiles_buffer,
            active_tiles_dirty: true,
            dirty_tiles,
            dirty_tiles_buffer,
            pool_generation: 1,
        }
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

    pub fn tile_table_buffer(&self) -> &wgpu::Buffer {
        &self.tile_table_buffer
    }

    pub fn active_tiles(&self) -> &[u32] {
        &self.active_tiles
    }

    pub fn active_tiles_buffer(&self) -> &wgpu::Buffer {
        &self.active_tiles_buffer
    }

    pub fn dirty_tiles_buffer(&self) -> &wgpu::Buffer {
        &self.dirty_tiles_buffer
    }

    pub fn entries(&self) -> &[GpuTileEntry] {
        &self.entries
    }

    pub fn wet_conc_bank0(&self) -> &PingPongSlabPool {
        self.wet_conc_banks[0]
            .as_ref()
            .expect("wet_conc bank 0 is always initialized")
    }

    pub fn wet_conc_bank0_mut(&mut self) -> &mut PingPongSlabPool {
        self.wet_conc_banks[0]
            .as_mut()
            .expect("wet_conc bank 0 is always initialized")
    }

    pub fn settled_bank0(&self) -> &SingleSlabPool {
        self.settled_conc_banks[0]
            .as_ref()
            .expect("settled_conc bank 0 is always initialized")
    }

    pub fn settled_bank0_mut(&mut self) -> &mut SingleSlabPool {
        self.settled_conc_banks[0]
            .as_mut()
            .expect("settled_conc bank 0 is always initialized")
    }

    /// Ensure a specific independent channel family is allocated for `tile_idx`.
    pub fn ensure_channel_family(
        &mut self,
        tile_idx: u32,
        family: TileChannelFamily,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) {
        let Some(entry) = self.entries.get_mut(tile_idx as usize) else {
            return;
        };
        let mut realloc = false;
        match family {
            TileChannelFamily::FluidHalf => {
                if entry.fluid_half_slot == UNALLOCATED_SLOT {
                    let (slot, r) = self.fluid_half.allocate(device, encoder);
                    entry.fluid_half_slot = slot;
                    realloc |= r;
                    self.tile_table_dirty = true;
                }
            }
            TileChannelFamily::FluidFull => {
                if entry.fluid_full_slot == UNALLOCATED_SLOT {
                    let (slot, r) = self.fluid_full.allocate(device, encoder);
                    entry.fluid_full_slot = slot;
                    realloc |= r;
                    self.tile_table_dirty = true;
                }
            }
            TileChannelFamily::WetConcBank(0) => {
                if entry.wet_conc_slot == UNALLOCATED_SLOT {
                    let pool = self.wet_conc_banks[0].as_mut().unwrap();
                    let (slot, r) = pool.allocate(device, encoder);
                    entry.wet_conc_slot = slot;
                    realloc |= r;
                    self.tile_table_dirty = true;
                }
            }
            TileChannelFamily::SettledConcBank(0) => {
                if entry.settled_slot == UNALLOCATED_SLOT {
                    let pool = self.settled_conc_banks[0].as_mut().unwrap();
                    let (slot, r) = pool.allocate(device, encoder);
                    entry.settled_slot = slot;
                    realloc |= r;
                    self.tile_table_dirty = true;
                }
            }
            TileChannelFamily::DryRt => {
                if entry.dry_rt_slot == UNALLOCATED_SLOT {
                    let (handle, r) = self.dry_rt.allocate(device, encoder);
                    entry.dry_rt_slot = handle;
                    entry.flags |= TILE_FLAG_DRY_RT_NEEDS_INIT | TILE_FLAG_HAS_DRY_PAINT;
                    realloc |= r;
                    self.tile_table_dirty = true;
                }
            }
            TileChannelFamily::Graphite => {
                if self.graphite.is_none() {
                    self.graphite = Some(SingleSlabPool::new(
                        device,
                        "graphite_rg16f",
                        GRAPHITE_TILE_BYTES,
                        32,
                        MAX_TILES_PER_32K_SLAB,
                    ));
                    realloc = true;
                }
            }
            TileChannelFamily::WetConcBank(bank) if (bank as usize) < MAX_SLOT_BANKS => {
                let idx = bank as usize;
                if self.wet_conc_banks[idx].is_none() {
                    self.wet_conc_banks[idx] = Some(PingPongSlabPool::new(
                        device,
                        "wet_conc_aux_a",
                        "wet_conc_aux_b",
                        CONC_BANK_TILE_BYTES,
                        32,
                        MAX_TILES_PER_32K_SLAB,
                    ));
                    realloc = true;
                }
            }
            TileChannelFamily::SettledConcBank(bank) if (bank as usize) < MAX_SLOT_BANKS => {
                let idx = bank as usize;
                if self.settled_conc_banks[idx].is_none() {
                    self.settled_conc_banks[idx] = Some(SingleSlabPool::new(
                        device,
                        "settled_conc_aux",
                        CONC_BANK_TILE_BYTES,
                        32,
                        MAX_TILES_PER_32K_SLAB,
                    ));
                    realloc = true;
                }
            }
            _ => {}
        }
        if realloc {
            self.pool_generation = self.pool_generation.wrapping_add(1);
        }
    }

    /// Ensure a tile has all wet simulation channels (`FluidHalf`, `FluidFull`, `WetConcBank(0)`,
    /// `SettledConcBank(0)`) allocated and is registered in `active_tiles`.
    pub fn ensure_wet_tile(
        &mut self,
        tile_idx: u32,
        device: &wgpu::Device,
        encoder: &mut wgpu::CommandEncoder,
    ) {
        if (tile_idx as usize) >= self.entries.len() {
            return;
        }
        self.ensure_channel_family(tile_idx, TileChannelFamily::FluidHalf, device, encoder);
        self.ensure_channel_family(tile_idx, TileChannelFamily::FluidFull, device, encoder);
        self.ensure_channel_family(tile_idx, TileChannelFamily::WetConcBank(0), device, encoder);
        self.ensure_channel_family(
            tile_idx,
            TileChannelFamily::SettledConcBank(0),
            device,
            encoder,
        );

        let entry = &mut self.entries[tile_idx as usize];
        if (entry.flags & TILE_FLAG_ACTIVE_WET) == 0 {
            entry.flags |= TILE_FLAG_ACTIVE_WET | TILE_FLAG_DIRTY_COMPOSITE;
            self.tile_table_dirty = true;
        }
        if self.active_set.insert(tile_idx) {
            self.active_tiles.push(tile_idx);
            self.active_tiles_dirty = true;
        }
        self.dirty_tiles.insert(tile_idx);
    }

    /// Clear `TILE_FLAG_DRY_RT_NEEDS_INIT` after `bake_dry.wgsl` has written valid `(R, T)` pairs.
    pub fn mark_dry_rt_initialized(&mut self, tile_indices: &[u32]) {
        for &idx in tile_indices {
            if let Some(e) = self.entries.get_mut(idx as usize) {
                if (e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) != 0 {
                    e.flags &= !TILE_FLAG_DRY_RT_NEEDS_INIT;
                    self.tile_table_dirty = true;
                }
            }
        }
    }

    /// Free transient wet fluid/wet-conc slots for a tile that has dried cleanly,
    /// retaining `settled_conc` and `dry_RT`.
    pub fn retire_wet_tile(&mut self, tile_idx: u32) {
        let Some(entry) = self.entries.get_mut(tile_idx as usize) else {
            return;
        };
        if entry.fluid_half_slot != UNALLOCATED_SLOT {
            self.fluid_half.free(entry.fluid_half_slot);
            entry.fluid_half_slot = UNALLOCATED_SLOT;
        }
        if entry.fluid_full_slot != UNALLOCATED_SLOT {
            self.fluid_full.free(entry.fluid_full_slot);
            entry.fluid_full_slot = UNALLOCATED_SLOT;
        }
        if entry.wet_conc_slot != UNALLOCATED_SLOT {
            if let Some(pool) = self.wet_conc_banks[0].as_mut() {
                pool.free(entry.wet_conc_slot);
            }
            entry.wet_conc_slot = UNALLOCATED_SLOT;
        }
        entry.flags &= !TILE_FLAG_ACTIVE_WET;
        entry.flags |= TILE_FLAG_DIRTY_COMPOSITE;
        self.tile_table_dirty = true;

        if self.active_set.remove(&tile_idx) {
            if let Some(pos) = self.active_tiles.iter().position(|&v| v == tile_idx) {
                self.active_tiles.swap_remove(pos);
            }
            self.active_tiles_dirty = true;
        }
        self.dirty_tiles.insert(tile_idx);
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
        let total = self.entries.len() as u32;
        for idx in 0..total {
            self.dirty_tiles.insert(idx);
        }
    }

    /// Upload pending `tile_table` and `active_tiles` mutations to GPU buffers.
    pub fn sync_gpu_metadata(&mut self, queue: &wgpu::Queue) {
        if self.tile_table_dirty {
            queue.write_buffer(
                &self.tile_table_buffer,
                0,
                bytemuck::cast_slice(&self.entries),
            );
            self.tile_table_dirty = false;
        }
        if self.active_tiles_dirty {
            if !self.active_tiles.is_empty() {
                queue.write_buffer(
                    &self.active_tiles_buffer,
                    0,
                    bytemuck::cast_slice(&self.active_tiles),
                );
            }
            self.active_tiles_dirty = false;
        }
    }

    /// Drain dirty tiles into the GPU `dirty_tiles_buffer` and return count to dispatch.
    pub fn flush_dirty_tiles_to_gpu(&mut self, queue: &wgpu::Queue) -> u32 {
        if self.dirty_tiles.is_empty() {
            return 0;
        }
        let mut list: Vec<u32> = self.dirty_tiles.drain().collect();
        list.sort_unstable();
        queue.write_buffer(&self.dirty_tiles_buffer, 0, bytemuck::cast_slice(&list));
        list.len() as u32
    }

    /// Clear all wet and dry tile state, shrinking oversized pools back to baseline.
    pub fn clear_all(&mut self, device: &wgpu::Device, queue: &wgpu::Queue) {
        let mut realloc = false;
        realloc |= self.fluid_half.reset(device, queue);
        realloc |= self.fluid_full.reset(device, queue);
        for bank in self.wet_conc_banks.iter_mut().flatten() {
            realloc |= bank.reset(device, queue);
        }
        for bank in self.settled_conc_banks.iter_mut().flatten() {
            realloc |= bank.reset(device, queue);
        }
        realloc |= self.dry_rt.reset();
        if let Some(g) = self.graphite.as_mut() {
            realloc |= g.reset(device, queue);
        }
        if realloc {
            self.pool_generation = self.pool_generation.wrapping_add(1);
        }

        for entry in &mut self.entries {
            *entry = GpuTileEntry::default();
        }
        self.active_tiles.clear();
        self.active_set.clear();
        self.tile_table_dirty = true;
        self.active_tiles_dirty = true;
        self.mark_all_tiles_dirty();
        self.sync_gpu_metadata(queue);
    }

    pub fn stats(&self) -> TilePoolStats {
        let mut bytes = self.fluid_half.allocated_bytes()
            + self.fluid_full.allocated_bytes()
            + self.dry_rt.allocated_bytes()
            + (self.entries.len() * std::mem::size_of::<GpuTileEntry>()) as u64
            + 2 * (self.entries.len() * std::mem::size_of::<u32>()) as u64;
        for bank in self.wet_conc_banks.iter().flatten() {
            bytes += bank.allocated_bytes();
        }
        for bank in self.settled_conc_banks.iter().flatten() {
            bytes += bank.allocated_bytes();
        }
        if let Some(g) = self.graphite.as_ref() {
            bytes += g.allocated_bytes();
        }
        TilePoolStats {
            active_wet_tiles: self.active_tiles.len() as u32,
            settled_tiles: self.settled_bank0().live_tiles(),
            dry_rt_tiles: self.dry_rt.live_tiles(),
            total_grid_tiles: self.total_tiles(),
            vram_bytes: bytes,
        }
    }
}
