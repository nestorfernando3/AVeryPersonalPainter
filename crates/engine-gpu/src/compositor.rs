//! True 3-Level Sparse Dirty-Tile Spectral Display P3 Compositor & GPU Layer Merge (ADR-0003/0004/0005).
//! Maintains:
//! - Sparse tile-backed `below_cache` and `above_cache`:
//!   - 4-slice `Rgba16Float` tiled atlas (`R_lo, R_hi, T_lo, T_hi`) allocated strictly for painted tiles
//!   - Compact 2-channel (`Rg16Float` packed `u32`, 16 KiB/tile) sparse aux buffer (`wet_optical`, `burnish`)
//!   - `u32` per-tile indirection table returning `UNALLOCATED_SLOT` for blank tiles (0 VRAM when blank!)
//! - Pre-baked tileable `256x256` `Rg8Unorm` low-frequency paper macro-noise texture
//! - GPU dirty-tile fingerprint filter + indirect dispatch (`dispatch_workgroups_indirect`) so unchanged
//!   wet/dry tiles skip expensive 8-band 16-slot KM recomposition
//! - `composite_texture` (`Rgba16Float` Linear Display P3) with lazy GPU mipmap pyramid (`<= 6` levels).

use bytemuck::{Pod, Zeroable};
use engine_core::{
    kubelka_munk_layer, spectral_to_linear_p3_matrix, LayerBlendMode, Spectral8, SpectralPair,
    TILE_SIZE,
};
use engine_media::{
    MediumModule, TileChannelFamily, COMMON_WGSL, TILE_FLAG_DRY_RT_NEEDS_INIT, UNALLOCATED_SLOT,
};
use half::f16;

use crate::{read_buffer_blocking, EngineError, RenderMode};

const COMPOSITE_WGSL: &str = include_str!("shaders/composite_dirty_tiles.wgsl");
const BAKE_LEVEL_CACHE_WGSL: &str = include_str!("shaders/bake_level_cache.wgsl");
const MERGE_LAYERS_WGSL: &str = include_str!("shaders/merge_layers.wgsl");

const FILTER_DIRTY_TILES_WGSL: &str = r#"
// Lightweight GPU per-tile optical fingerprint filter + indirect dispatch compaction.
// Hashes every active optical input for candidate dirty tiles (fluid_full + 1px neighbor
// border edges for meniscus normals, wet_conc[0..4], settled[0..4], dry_rt, graphite, flags,
// and global scene_state_hash). Only tiles whose 64-bit fingerprint changed since the last
// composite are appended to `filtered_tiles` and increment `indirect_args[2]`.

struct DirtyFilterUniforms {
    candidate_count: u32,
    grid_w: u32,
    grid_h: u32,
    scene_state_hash: u32,

    force_all: u32,
    render_mode: u32,
    _pad1: u32,
    _pad2: u32,
};

@group(0) @binding(0) var<uniform> filter_u: DirtyFilterUniforms;
@group(0) @binding(1) var<storage, read> tile_table: array<TileEntry>;
@group(0) @binding(2) var<storage, read> candidate_tiles: array<u32>;
@group(0) @binding(3) var<storage, read> fluid_full: array<u32>;

@group(0) @binding(4) var<storage, read> wet_conc0: array<u32>;
@group(0) @binding(5) var<storage, read> wet_conc1: array<u32>;
@group(0) @binding(6) var<storage, read> wet_conc2: array<u32>;
@group(0) @binding(7) var<storage, read> wet_conc3: array<u32>;

@group(0) @binding(8) var<storage, read> settled_conc0: array<u32>;
@group(0) @binding(9) var<storage, read> settled_conc1: array<u32>;
@group(0) @binding(10) var<storage, read> settled_conc2: array<u32>;
@group(0) @binding(11) var<storage, read> settled_conc3: array<u32>;

@group(0) @binding(12) var<storage, read> graphite: array<u32>;
@group(0) @binding(13) var<storage, read_write> tile_hashes: array<vec2<u32>>;
@group(0) @binding(14) var<storage, read_write> filtered_tiles: array<u32>;
@group(0) @binding(15) var<storage, read_write> indirect_args: array<atomic<u32>>;
@group(0) @binding(16) var<storage, read> mask_buf: array<u32>;
@group(0) @binding(17) var<storage, read> fluid_water_f32: array<vec2<f32>>;

var<workgroup> sh_h0: array<u32, 256>;
var<workgroup> sh_h1: array<u32, 256>;

fn mix_u32(h: u32, v: u32) -> u32 {
    var x = h ^ (v * 0x9E3779B1u + 0x85EBCA77u);
    x = (x ^ (x >> 15u)) * 0x2C1B3C6Du;
    return x ^ (x >> 12u);
}

@compute @workgroup_size(256, 1, 1)
fn filter_dirty_tiles(
    @builtin(workgroup_id) wid: vec3<u32>,
    @builtin(local_invocation_id) lid_v: vec3<u32>,
) {
    if (wid.x >= filter_u.candidate_count) {
        return;
    }
    let lid = lid_v.x;
    let tile_idx = candidate_tiles[wid.x];
    let entry = tile_table[tile_idx];

    var h0 = mix_u32(filter_u.scene_state_hash ^ (tile_idx * 0x85EBCA6Bu), lid + 1u);
    var h1 = mix_u32(filter_u.scene_state_hash + 0xC2B2AE35u, (tile_idx << 8u) ^ lid);

    if (lid == 0u) {
        h0 = mix_u32(h0, entry.flags);
        h1 = mix_u32(h1, u32(entry.fluid_full_slot != UNALLOCATED_SLOT));
        // Hash full dry_rt_slot (immutable between dry_rt_state_gen bumps) instead of scanning
        // 128 KiB/tile of dry_rt on every live fluid simulation frame.
        h0 = mix_u32(h0, entry.dry_rt_slot ^ 0x445259u);
        h1 = mix_u32(h1, u32(entry.graphite_slot != UNALLOCATED_SLOT));
        h0 = mix_u32(h0, u32(entry.mask_slot != UNALLOCATED_SLOT) + 0x4D41u);
    }

    if (entry.fluid_full_slot != UNALLOCATED_SLOT) {
        let base_slot = entry.fluid_full_slot * 4096u;
        let hash_evap = filter_u.render_mode != 0u;
        for (var k = lid; k < 4096u; k = k + 256u) {
            let px_idx = base_slot + k;
            let fw = clamp(fluid_water_f32[px_idx], vec2<f32>(0.0), vec2<f32>(65000.0));
            let w0 = pack2x16float(fw);
            var w1 = 0u;
            if (hash_evap) {
                w1 = fluid_full[px_idx];
            }
            if ((w0 | w1) != 0u) {
                h0 = mix_u32(h0, w0 ^ (k * 0x27D4EB2Du));
                h1 = mix_u32(h1, w1 ^ (k * 0x165667B1u));
            }
        }
        // Hash 1-pixel fluid_water_f32 border strips from the 4 cardinal neighbors in one 256-thread sweep!
        let side = lid >> 6u;
        let idx64 = lid & 63u;
        let tx = tile_idx % filter_u.grid_w;
        let ty = tile_idx / filter_u.grid_w;
        if (side == 0u && tx > 0u) {
            let nb_slot = tile_table[tile_idx - 1u].fluid_full_slot;
            if (nb_slot != UNALLOCATED_SLOT) {
                let fw = clamp(fluid_water_f32[full_tile_px_idx(nb_slot, TILE_SIZE - 1u, idx64)], vec2<f32>(0.0), vec2<f32>(65000.0));
                let w = pack2x16float(fw);
                if (w != 0u) { h0 = mix_u32(h0, w ^ 0x1111u); }
            }
        } else if (side == 1u && tx + 1u < filter_u.grid_w) {
            let nb_slot = tile_table[tile_idx + 1u].fluid_full_slot;
            if (nb_slot != UNALLOCATED_SLOT) {
                let fw = clamp(fluid_water_f32[full_tile_px_idx(nb_slot, 0u, idx64)], vec2<f32>(0.0), vec2<f32>(65000.0));
                let w = pack2x16float(fw);
                if (w != 0u) { h1 = mix_u32(h1, w ^ 0x2222u); }
            }
        } else if (side == 2u && ty > 0u) {
            let nb_slot = tile_table[tile_idx - filter_u.grid_w].fluid_full_slot;
            if (nb_slot != UNALLOCATED_SLOT) {
                let fw = clamp(fluid_water_f32[full_tile_px_idx(nb_slot, idx64, TILE_SIZE - 1u)], vec2<f32>(0.0), vec2<f32>(65000.0));
                let w = pack2x16float(fw);
                if (w != 0u) { h0 = mix_u32(h0, w ^ 0x3333u); }
            }
        } else if (side == 3u && ty + 1u < filter_u.grid_h) {
            let nb_slot = tile_table[tile_idx + filter_u.grid_w].fluid_full_slot;
            if (nb_slot != UNALLOCATED_SLOT) {
                let fw = clamp(fluid_water_f32[full_tile_px_idx(nb_slot, idx64, 0u)], vec2<f32>(0.0), vec2<f32>(65000.0));
                let w = pack2x16float(fw);
                if (w != 0u) { h1 = mix_u32(h1, w ^ 0x4444u); }
            }
        }
    }

    if (entry.wet_conc_slots.x != UNALLOCATED_SLOT) {
        let base_slot = entry.wet_conc_slots.x * 4096u;
        for (var k = lid; k < 4096u; k = k + 256u) {
            let idx = (base_slot + k) * 2u;
            let w0 = wet_conc0[idx];
            let w1 = wet_conc0[idx + 1u];
            if ((w0 | w1) != 0u) {
                h0 = mix_u32(h0, w0 ^ (k * 3u + 1u));
                h1 = mix_u32(h1, w1 ^ (k * 5u + 2u));
            }
        }
    }
    if (entry.wet_conc_slots.y != UNALLOCATED_SLOT) {
        let base_slot = entry.wet_conc_slots.y * 4096u;
        for (var k = lid; k < 4096u; k = k + 256u) {
            let idx = (base_slot + k) * 2u;
            let w0 = wet_conc1[idx];
            let w1 = wet_conc1[idx + 1u];
            if ((w0 | w1) != 0u) {
                h0 = mix_u32(h0, w0 ^ (k * 7u + 3u));
                h1 = mix_u32(h1, w1 ^ (k * 11u + 4u));
            }
        }
    }
    if (entry.wet_conc_slots.z != UNALLOCATED_SLOT) {
        let base_slot = entry.wet_conc_slots.z * 4096u;
        for (var k = lid; k < 4096u; k = k + 256u) {
            let idx = (base_slot + k) * 2u;
            let w0 = wet_conc2[idx];
            let w1 = wet_conc2[idx + 1u];
            if ((w0 | w1) != 0u) {
                h0 = mix_u32(h0, w0 ^ (k * 13u + 5u));
                h1 = mix_u32(h1, w1 ^ (k * 17u + 6u));
            }
        }
    }
    if (entry.wet_conc_slots.w != UNALLOCATED_SLOT) {
        let base_slot = entry.wet_conc_slots.w * 4096u;
        for (var k = lid; k < 4096u; k = k + 256u) {
            let idx = (base_slot + k) * 2u;
            let w0 = wet_conc3[idx];
            let w1 = wet_conc3[idx + 1u];
            if ((w0 | w1) != 0u) {
                h0 = mix_u32(h0, w0 ^ (k * 19u + 7u));
                h1 = mix_u32(h1, w1 ^ (k * 23u + 8u));
            }
        }
    }

    if (entry.settled_slots.x != UNALLOCATED_SLOT) {
        let base_slot = entry.settled_slots.x * 4096u;
        for (var k = lid; k < 4096u; k = k + 256u) {
            let idx = (base_slot + k) * 2u;
            let w0 = settled_conc0[idx];
            let w1 = settled_conc0[idx + 1u];
            if ((w0 | w1) != 0u) {
                h0 = mix_u32(h0, w0 ^ (k * 29u + 9u));
                h1 = mix_u32(h1, w1 ^ (k * 31u + 10u));
            }
        }
    }
    if (entry.settled_slots.y != UNALLOCATED_SLOT) {
        let base_slot = entry.settled_slots.y * 4096u;
        for (var k = lid; k < 4096u; k = k + 256u) {
            let idx = (base_slot + k) * 2u;
            let w0 = settled_conc1[idx];
            let w1 = settled_conc1[idx + 1u];
            if ((w0 | w1) != 0u) {
                h0 = mix_u32(h0, w0 ^ (k * 37u + 11u));
                h1 = mix_u32(h1, w1 ^ (k * 41u + 12u));
            }
        }
    }
    if (entry.settled_slots.z != UNALLOCATED_SLOT) {
        let base_slot = entry.settled_slots.z * 4096u;
        for (var k = lid; k < 4096u; k = k + 256u) {
            let idx = (base_slot + k) * 2u;
            let w0 = settled_conc2[idx];
            let w1 = settled_conc2[idx + 1u];
            if ((w0 | w1) != 0u) {
                h0 = mix_u32(h0, w0 ^ (k * 43u + 13u));
                h1 = mix_u32(h1, w1 ^ (k * 47u + 14u));
            }
        }
    }
    if (entry.settled_slots.w != UNALLOCATED_SLOT) {
        let base_slot = entry.settled_slots.w * 4096u;
        for (var k = lid; k < 4096u; k = k + 256u) {
            let idx = (base_slot + k) * 2u;
            let w0 = settled_conc3[idx];
            let w1 = settled_conc3[idx + 1u];
            if ((w0 | w1) != 0u) {
                h0 = mix_u32(h0, w0 ^ (k * 53u + 15u));
                h1 = mix_u32(h1, w1 ^ (k * 59u + 16u));
            }
        }
    }

    if (entry.graphite_slot != UNALLOCATED_SLOT) {
        let base_slot = entry.graphite_slot * 4096u;
        for (var k = lid; k < 4096u; k = k + 256u) {
            let gw = graphite[base_slot + k];
            if (gw != 0u) {
                h0 = mix_u32(h0, gw ^ (k * 71u + 17u));
                h1 = mix_u32(h1, (gw >> 16u) ^ (k * 73u + 18u));
            }
        }
    }

    // Masking fluid (R8 packed 4 px/word, 1024 words/tile): its viewport film lives in the
    // composite alpha channel, so mask edits must re-trigger the tile composite.
    if (entry.mask_slot != UNALLOCATED_SLOT) {
        let base_slot = entry.mask_slot * 1024u;
        for (var k = lid; k < 1024u; k = k + 256u) {
            let mw = mask_buf[base_slot + k];
            if (mw != 0u) {
                h0 = mix_u32(h0, mw ^ (k * 79u + 19u));
                h1 = mix_u32(h1, (mw >> 8u) ^ (k * 83u + 23u));
            }
        }
    }

    sh_h0[lid] = h0;
    sh_h1[lid] = h1;
    workgroupBarrier();

    for (var stride = 128u; stride > 0u; stride = stride >> 1u) {
        if (lid < stride) {
            sh_h0[lid] = mix_u32(sh_h0[lid], sh_h0[lid + stride]);
            sh_h1[lid] = mix_u32(sh_h1[lid], sh_h1[lid + stride]);
        }
        workgroupBarrier();
    }

    if (lid == 0u) {
        // Guarantee non-zero `x` so uninitialized `(0, 0)` tile hashes always trigger first composite!
        let new_hash = vec2<u32>(sh_h0[0] | 1u, sh_h1[0]);
        let prev_hash = tile_hashes[tile_idx];
        if (filter_u.force_all != 0u || new_hash.x != prev_hash.x || new_hash.y != prev_hash.y) {
            tile_hashes[tile_idx] = new_hash;
            let out_idx = atomicAdd(&indirect_args[2], 1u);
            atomicStore(&indirect_args[3], 1u);
            filtered_tiles[out_idx] = tile_idx;
        }
    }
}
"#;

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
@group(0) @binding(3) var<storage, read> indirect_args: array<u32>;

@compute @workgroup_size(8, 8, 1)
fn downsample_composite_mip(@builtin(global_invocation_id) gid: vec3<u32>) {
    if (indirect_args[3] == 0u || gid.x >= mip_rect.width || gid.y >= mip_rect.height) {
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

/// 4 `Rgba16Float` slices (`R_lo, R_hi, T_lo, T_hi`) — 2-channel aux moved to compact packed `u32` buffer!
pub(crate) const LEVEL_CACHE_RT_SLICES: u32 = 4;
/// Bytes per painted tile in the sparse RT atlas (`64 * 64 * 4 slices * 8 B = 128 KiB`).
pub(crate) const LEVEL_CACHE_RT_TILE_BYTES: u64 =
    (TILE_SIZE as u64) * (TILE_SIZE as u64) * (LEVEL_CACHE_RT_SLICES as u64) * 8;
/// Bytes per painted tile in the compact 2-channel aux buffer (`64 * 64 * 4 B = 16 KiB` packed `Rg16Float`).
pub(crate) const LEVEL_CACHE_AUX_TILE_BYTES: u64 = (TILE_SIZE as u64) * (TILE_SIZE as u64) * 4;
/// Pre-baked tileable low-frequency paper macro-noise texture dimension (`256x256` `Rg8Unorm` = 128 KiB).
pub(crate) const PAPER_MACRO_NOISE_SIZE: u32 = 256;

const MAX_COMPOSITE_MIPS: u32 = 6;
const MIP_RECT_STRIDE: usize = 256;
pub(crate) const LEVEL_CACHE_UNIFORM_STRIDE: usize = 256;
pub(crate) const MAX_LEVEL_BAKE_SLOTS: usize = 64;

/// Choose a tight `(atlas_cols, atlas_rows)` tile grid for `tile_count` sparse level-cache tiles.
/// Returns `(0, 0)` for blank stacks (`tile_count == 0`).
pub(crate) fn choose_sparse_atlas_grid(tile_count: u32) -> (u32, u32) {
    if tile_count == 0 {
        return (0, 0);
    }
    if tile_count <= 64 {
        return (tile_count, 1);
    }
    let mut best_cols = 64u32;
    let mut best_rows = tile_count.div_ceil(64).max(1);
    let mut best_area = best_cols.saturating_mul(best_rows);
    for cols in 1u32..=64 {
        let rows = tile_count.div_ceil(cols);
        if rows <= 128 {
            let area = cols.saturating_mul(rows);
            if area < best_area {
                best_area = area;
                best_cols = cols;
                best_rows = rows;
            }
        }
    }
    (best_cols, best_rows)
}

/// Analytically invert one Kubelka-Munk band `(R, T) -> (K, S)` and scale optical thickness
/// `(K, S) -> (opacity * K, opacity * S)`, returning physically consistent `(R', T')`.
pub(crate) fn scale_spectral_pair_ks_cpu(pair: &SpectralPair, opacity: f32) -> SpectralPair {
    let a_op = if opacity.is_finite() {
        opacity.clamp(0.0, 1.0)
    } else {
        1.0
    };
    if a_op >= 0.999 {
        return *pair;
    }
    if a_op <= 0.001 {
        return SpectralPair::CLEAR;
    }

    let mut k_arr = [0.0f32; 8];
    let mut s_arr = [0.0f32; 8];
    for i in 0..8 {
        let r = pair.r.bands[i].clamp(0.0, 0.9999) as f64;
        let t = pair.t.bands[i].clamp(0.0, (1.0 - r as f32).max(0.0)) as f64;
        if r < 1e-5 {
            if t > 0.99999 {
                k_arr[i] = 0.0;
                s_arr[i] = 0.0;
            } else {
                // Pure Beer-Lambert absorption: S = 0, K = -ln(T).
                k_arr[i] = (-t.max(1e-5).ln()) as f32;
                s_arr[i] = 0.0;
            }
            continue;
        }
        let t_safe = t.max(1e-5);
        let a = ((1.0 + r * r - t * t) / (2.0 * r)).max(1.0);
        let b = (a * a - 1.0).max(0.0).sqrt();
        let s = if b < 1e-4 {
            r / t_safe
        } else {
            let br_over_t = (b * r) / t_safe;
            br_over_t.asinh() / b
        };
        let k = (a - 1.0).max(0.0) * s;
        k_arr[i] = k as f32;
        s_arr[i] = s as f32;
    }
    kubelka_munk_layer(&Spectral8::new(k_arr), &Spectral8::new(s_arr), a_op)
}

fn periodic_hash21(ix: u32, iy: u32, seed: u32) -> f32 {
    let mut n = ix
        .wrapping_mul(374_761_393)
        .wrapping_add(iy.wrapping_mul(668_265_263))
        .wrapping_add(seed.wrapping_mul(2_246_822_519));
    n = (n ^ (n >> 13)).wrapping_mul(1_274_126_177);
    n ^= n >> 16;
    (n & 0x00FF_FFFF) as f32 / 16_777_215.0
}

fn periodic_value_noise_2d(u: f32, v: f32, period: u32, seed: u32) -> f32 {
    let p = period as f32;
    let x = u * p;
    let y = v * p;
    let ix0 = (x.floor() as i32).rem_euclid(period as i32) as u32;
    let iy0 = (y.floor() as i32).rem_euclid(period as i32) as u32;
    let ix1 = (ix0 + 1) % period;
    let iy1 = (iy0 + 1) % period;
    let fx = x - x.floor();
    let fy = y - y.floor();
    let wx = fx * fx * (3.0 - 2.0 * fx);
    let wy = fy * fy * (3.0 - 2.0 * fy);
    let a = periodic_hash21(ix0, iy0, seed);
    let b = periodic_hash21(ix1, iy0, seed);
    let c = periodic_hash21(ix0, iy1, seed);
    let d = periodic_hash21(ix1, iy1, seed);
    let top = a + (b - a) * wx;
    let bot = c + (d - c) * wx;
    top + (bot - top) * wy
}

/// Generate a seamlessly tileable `256x256` `Rg8Unorm` low-frequency paper macro-noise map
/// matching the 3-octave physical frequency spectrum (`~0.028, 0.073, 0.165` cycles/mm over 256 mm):
/// - Channel R: height macro variation (`paper_seed`)
/// - Channel G: sheet tone variation (`paper_seed ^ 0x7712`)
pub(crate) fn generate_paper_macro_noise_rg8(paper_seed: u32) -> Vec<u8> {
    let size = PAPER_MACRO_NOISE_SIZE as usize;
    let mut out = vec![0u8; size * size * 2];
    let inv_size = 1.0 / (size as f32);
    let eval_octaves = |u: f32, v: f32, seed: u32| -> f32 {
        let n1 = periodic_value_noise_2d(u, v, 7, seed ^ 0x19B4_A31D);
        let n2 =
            periodic_value_noise_2d((u + 0.173) % 1.0, (v + 0.091) % 1.0, 19, seed ^ 0x5E21_74A9);
        let n3 =
            periodic_value_noise_2d((u + 0.037) % 1.0, (v + 0.294) % 1.0, 42, seed ^ 0x8F4C_103B);
        (0.50 * n1 + 0.32 * n2 + 0.18 * n3).clamp(0.0, 1.0)
    };
    let tone_seed = paper_seed ^ 0x7712;
    for y in 0..size {
        let v = (y as f32 + 0.5) * inv_size;
        for x in 0..size {
            let u = (x as f32 + 0.5) * inv_size;
            let idx = (y * size + x) * 2;
            out[idx] = (eval_octaves(u, v, paper_seed) * 255.0).round() as u8;
            out[idx + 1] = (eval_octaves(u, v, tone_seed) * 255.0).round() as u8;
        }
    }
    out
}

#[repr(C)]
#[derive(Copy, Clone, Debug, Pod, Zeroable)]
struct MipRectUniformGpu {
    origin_x: u32,
    origin_y: u32,
    width: u32,
    height: u32,
}

#[repr(C)]
#[derive(Copy, Clone, Debug, Pod, Zeroable)]
struct DirtyFilterUniformsGpu {
    candidate_count: u32,
    grid_w: u32,
    grid_h: u32,
    scene_state_hash: u32,

    force_all: u32,
    render_mode: u32,
    _pad1: u32,
    _pad2: u32,
}

type PreviewBgKey = (u64, usize, usize, usize, usize, [usize; 4], u32);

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
    below_atlas_cols: u32,
    above_atlas_cols: u32,
    _pad3: u32,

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

    tile_count: u32,
    atlas_cols: u32,
    has_prev: u32,
    blend_mode: u32,

    layer_opacity: f32,
    _pad1: f32,
    _pad2: f32,
    _pad3: f32,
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

/// Sparse tile-backed spectral level cache (`below_cache` or `above_cache`).
/// Allocates GPU memory strictly proportional to painted tiles (0 bytes when blank!).
pub(crate) struct SparseLevelCache {
    atlas_cols: u32,
    atlas_rows: u32,
    capacity_tiles: u32,
    allocated_tiles: u32,
    total_grid_tiles: u32,
    _rt_atlas: wgpu::Texture,
    rt_view: wgpu::TextureView,
    aux_buffer: wgpu::Buffer,
    tile_table_buffer: wgpu::Buffer,
    bake_tiles_buffer: wgpu::Buffer,
    vram_bytes: u64,
}

impl SparseLevelCache {
    fn new(
        device: &wgpu::Device,
        label: &'static str,
        capacity_tiles: u32,
        total_grid_tiles: u32,
    ) -> Self {
        let cap = capacity_tiles.max(1);
        let (atlas_cols, atlas_rows) = choose_sparse_atlas_grid(cap);
        let actual_cap = atlas_cols * atlas_rows;
        let atlas_w = atlas_cols * TILE_SIZE;
        let atlas_h = atlas_rows * TILE_SIZE;
        let rt_atlas = device.create_texture(&wgpu::TextureDescriptor {
            label: Some(label),
            size: wgpu::Extent3d {
                width: atlas_w,
                height: atlas_h,
                depth_or_array_layers: LEVEL_CACHE_RT_SLICES,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba16Float,
            usage: wgpu::TextureUsages::STORAGE_BINDING | wgpu::TextureUsages::TEXTURE_BINDING,
            view_formats: &[],
            texture_binding_view_dimension: Some(wgpu::TextureViewDimension::D2Array),
        });
        let rt_view = rt_atlas.create_view(&wgpu::TextureViewDescriptor {
            dimension: Some(wgpu::TextureViewDimension::D2Array),
            ..Default::default()
        });
        let aux_bytes = (actual_cap as u64) * LEVEL_CACHE_AUX_TILE_BYTES;
        let aux_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("sparse_level_cache_aux_rg16f"),
            size: aux_bytes,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let table_bytes = (total_grid_tiles.max(1) as u64) * 4;
        let tile_table_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("sparse_level_cache_tile_table"),
            size: table_bytes,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let bake_list_bytes = (actual_cap as u64) * 4;
        let bake_tiles_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("sparse_level_cache_bake_tiles"),
            size: bake_list_bytes,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let rt_bytes = (actual_cap as u64) * LEVEL_CACHE_RT_TILE_BYTES;
        let vram_bytes = rt_bytes + aux_bytes + table_bytes + bake_list_bytes;
        Self {
            atlas_cols,
            atlas_rows,
            capacity_tiles: actual_cap,
            allocated_tiles: 0,
            total_grid_tiles: total_grid_tiles.max(1),
            _rt_atlas: rt_atlas,
            rt_view,
            aux_buffer,
            tile_table_buffer,
            bake_tiles_buffer,
            vram_bytes,
        }
    }

    fn upload_tile_mapping(
        &mut self,
        queue: &wgpu::Queue,
        total_grid_tiles: u32,
        painted_tiles: &[u32],
    ) {
        let mut table = vec![UNALLOCATED_SLOT; total_grid_tiles.max(1) as usize];
        for (slot, &tile_idx) in painted_tiles.iter().enumerate() {
            if let Some(entry) = table.get_mut(tile_idx as usize) {
                *entry = slot as u32;
            }
        }
        queue.write_buffer(&self.tile_table_buffer, 0, bytemuck::cast_slice(&table));
        if !painted_tiles.is_empty() {
            queue.write_buffer(
                &self.bake_tiles_buffer,
                0,
                bytemuck::cast_slice(painted_tiles),
            );
        }
        self.allocated_tiles = painted_tiles.len() as u32;
    }

    /// Reconcile an optional sparse level cache against `painted_tiles`:
    /// - Drops to `None` (0 VRAM) when `painted_tiles` is empty.
    /// - Reuses existing GPU allocations when capacity fits without excessive slack (`<= 2x`).
    /// - Reallocates tightly (growing or shrinking) otherwise.
    ///
    /// Returns `true` if underlying GPU buffers/textures were reallocated or dropped.
    pub(crate) fn reconcile(
        slot: &mut Option<Self>,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        label: &'static str,
        total_grid_tiles: u32,
        painted_tiles: &[u32],
    ) -> bool {
        if painted_tiles.is_empty() {
            return slot.take().is_some();
        }
        let needed = painted_tiles.len() as u32;
        let mut reallocated = false;
        let needs_new = match slot.as_ref() {
            None => true,
            Some(c) => {
                c.total_grid_tiles != total_grid_tiles.max(1)
                    || needed > c.capacity_tiles
                    || (c.capacity_tiles > 64 && c.capacity_tiles > needed.saturating_mul(2))
            }
        };
        if needs_new {
            *slot = Some(Self::new(device, label, needed, total_grid_tiles));
            reallocated = true;
        }
        if let Some(cache) = slot.as_mut() {
            cache.upload_tile_mapping(queue, total_grid_tiles, painted_tiles);
        }
        reallocated
    }

    pub(crate) fn allocated_tiles(&self) -> u32 {
        self.allocated_tiles
    }

    #[cfg(test)]
    pub(crate) fn capacity_tiles(&self) -> u32 {
        self.capacity_tiles
    }

    pub(crate) fn vram_bytes(&self) -> u64 {
        self.vram_bytes
    }
}

struct DummyLevelCache {
    _rt_atlas: wgpu::Texture,
    rt_view: wgpu::TextureView,
    aux_buffer: wgpu::Buffer,
    tile_table_buffer: wgpu::Buffer,
}

impl DummyLevelCache {
    fn new(device: &wgpu::Device, queue: &wgpu::Queue) -> Self {
        let rt_atlas = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("dummy_sparse_level_cache_rt"),
            size: wgpu::Extent3d {
                width: 1,
                height: 1,
                depth_or_array_layers: LEVEL_CACHE_RT_SLICES,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba16Float,
            usage: wgpu::TextureUsages::STORAGE_BINDING | wgpu::TextureUsages::TEXTURE_BINDING,
            view_formats: &[],
            texture_binding_view_dimension: Some(wgpu::TextureViewDimension::D2Array),
        });
        let rt_view = rt_atlas.create_view(&wgpu::TextureViewDescriptor {
            dimension: Some(wgpu::TextureViewDimension::D2Array),
            ..Default::default()
        });
        let aux_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("dummy_sparse_level_cache_aux"),
            size: 4,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let tile_table_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("dummy_sparse_level_cache_table"),
            size: 4,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        queue.write_buffer(&tile_table_buffer, 0, bytemuck::bytes_of(&UNALLOCATED_SLOT));
        queue.write_buffer(&aux_buffer, 0, bytemuck::bytes_of(&0u32));
        Self {
            _rt_atlas: rt_atlas,
            rt_view,
            aux_buffer,
            tile_table_buffer,
        }
    }
}

#[derive(Clone)]
struct PaperMacroNoiseGpu {
    seed: u32,
    texture: wgpu::Texture,
    view: wgpu::TextureView,
    vram_bytes: u64,
}

impl PaperMacroNoiseGpu {
    fn new(device: &wgpu::Device, queue: &wgpu::Queue, seed: u32) -> Self {
        let texture = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("paper_macro_noise_256_rg8"),
            size: wgpu::Extent3d {
                width: PAPER_MACRO_NOISE_SIZE,
                height: PAPER_MACRO_NOISE_SIZE,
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
        let view = texture.create_view(&wgpu::TextureViewDescriptor::default());
        let vram_bytes = (PAPER_MACRO_NOISE_SIZE as u64) * (PAPER_MACRO_NOISE_SIZE as u64) * 2;
        let mut s = Self {
            seed: seed.wrapping_add(1),
            texture,
            view,
            vram_bytes,
        };
        s.ensure_seed(queue, seed);
        s
    }

    fn ensure_seed(&mut self, queue: &wgpu::Queue, seed: u32) {
        if self.seed == seed {
            return;
        }
        let data = generate_paper_macro_noise_rg8(seed);
        queue.write_texture(
            wgpu::TexelCopyTextureInfo {
                texture: &self.texture,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            &data,
            wgpu::TexelCopyBufferLayout {
                offset: 0,
                bytes_per_row: Some(PAPER_MACRO_NOISE_SIZE * 2),
                rows_per_image: Some(PAPER_MACRO_NOISE_SIZE),
            },
            wgpu::Extent3d {
                width: PAPER_MACRO_NOISE_SIZE,
                height: PAPER_MACRO_NOISE_SIZE,
                depth_or_array_layers: 1,
            },
        );
        self.seed = seed;
    }
}

/// Lightweight ping-pong scratch atlas for multi-layer sparse level-cache baking.
/// Holds ONLY `rt_atlas` + `aux_buffer` (no unused `tile_table` or `bake_tiles` buffers),
/// sized to match or bound the target cache's `(atlas_cols, atlas_rows)` and reused across rebuilds.
struct SparseLevelScratch {
    atlas_cols: u32,
    atlas_rows: u32,
    capacity_tiles: u32,
    _rt_atlas: wgpu::Texture,
    rt_view: wgpu::TextureView,
    aux_buffer: wgpu::Buffer,
    vram_bytes: u64,
}

impl SparseLevelScratch {
    fn with_grid(device: &wgpu::Device, atlas_cols: u32, atlas_rows: u32) -> Self {
        let atlas_cols = atlas_cols.max(1);
        let atlas_rows = atlas_rows.max(1);
        let actual_cap = atlas_cols * atlas_rows;
        let rt_atlas = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("level_cache_sparse_scratch_rt"),
            size: wgpu::Extent3d {
                width: atlas_cols * TILE_SIZE,
                height: atlas_rows * TILE_SIZE,
                depth_or_array_layers: LEVEL_CACHE_RT_SLICES,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba16Float,
            usage: wgpu::TextureUsages::STORAGE_BINDING | wgpu::TextureUsages::TEXTURE_BINDING,
            view_formats: &[],
            texture_binding_view_dimension: Some(wgpu::TextureViewDimension::D2Array),
        });
        let rt_view = rt_atlas.create_view(&wgpu::TextureViewDescriptor {
            dimension: Some(wgpu::TextureViewDimension::D2Array),
            ..Default::default()
        });
        let aux_bytes = (actual_cap as u64) * LEVEL_CACHE_AUX_TILE_BYTES;
        let aux_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("level_cache_sparse_scratch_aux"),
            size: aux_bytes,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let vram_bytes = (actual_cap as u64) * LEVEL_CACHE_RT_TILE_BYTES + aux_bytes;
        Self {
            atlas_cols,
            atlas_rows,
            capacity_tiles: actual_cap,
            _rt_atlas: rt_atlas,
            rt_view,
            aux_buffer,
            vram_bytes,
        }
    }

    /// Ensure scratch has at least `req_cols x req_rows` (since `choose_sparse_atlas_grid` is
    /// non-monotonic in width/height) and shrinks when capacity exceeds 2x `req_cols * req_rows`.
    fn ensure_dims(slot: &mut Option<Self>, device: &wgpu::Device, req_cols: u32, req_rows: u32) {
        let req_cols = req_cols.max(1);
        let req_rows = req_rows.max(1);
        let req_cap = req_cols.saturating_mul(req_rows);
        let needs_new = match slot.as_ref() {
            None => true,
            Some(sc) => {
                sc.atlas_cols < req_cols
                    || sc.atlas_rows < req_rows
                    || (sc.capacity_tiles > 64 && sc.capacity_tiles > req_cap.saturating_mul(2))
            }
        };
        if needs_new {
            *slot = Some(Self::with_grid(device, req_cols, req_rows));
        }
    }

    /// Ensure scratch matches `cols x rows` exactly so `_rt_atlas`/`rt_view`/`aux_buffer` can be
    /// swapped in O(1) with `SparseLevelCache` during incremental bottom-to-top ORA stack baking.
    fn ensure_exact_grid(slot: &mut Option<Self>, device: &wgpu::Device, cols: u32, rows: u32) {
        let cols = cols.max(1);
        let rows = rows.max(1);
        let needs_new = match slot.as_ref() {
            None => true,
            Some(sc) => sc.atlas_cols != cols || sc.atlas_rows != rows,
        };
        if needs_new {
            *slot = Some(Self::with_grid(device, cols, rows));
        }
    }
}

/// Active multi-layer sparse level-cache bake session supporting streaming page-in/out of
/// LZ4-paginated inactive layers without ever spiking VRAM.
pub(crate) struct LevelCacheBakeSession {
    is_below: bool,
    layer_count: usize,
    tile_count: u32,
    uses_scratch: bool,
}

type CompCacheKey = (u64, u64, usize, [usize; 4], u64);
type FilterCacheKey = (u64, u64, usize, [usize; 4], u64);

fn mix_scene_hash(mut h: u64, val: u64) -> u64 {
    h ^= val.wrapping_add(0x9E37_79B9_7F4A_7C15);
    h = (h ^ (h >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
    h = (h ^ (h >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
    h ^ (h >> 31)
}

/// Incremental 3-level sparse dirty-tile spectral compositor outputting Linear Display P3
/// `Rgba16Float` with a GPU-generated mipmap pyramid (`<= 6` levels) for zero-moiré trilinear
/// viewport sampling.
pub struct SpectralCompositor {
    canvas_width: u32,
    canvas_height: u32,
    total_grid_tiles: u32,
    composite_texture: wgpu::Texture,
    composite_mip_count: u32,
    composite_full_view: wgpu::TextureView,
    composite_mip_views: Vec<wgpu::TextureView>,

    paper_macro_noise: PaperMacroNoiseGpu,

    downsample_bgl: wgpu::BindGroupLayout,
    downsample_pipeline: wgpu::ComputePipeline,
    downsample_rect_buffer: wgpu::Buffer,
    downsample_bgs: Vec<wgpu::BindGroup>,
    mipmaps_dirty: bool,
    mip_dirty_rect: Option<[u32; 4]>,
    mipmap_regen_count: u64,

    below_cache: Option<SparseLevelCache>,
    above_cache: Option<SparseLevelCache>,
    level_scratch: Option<SparseLevelScratch>,
    dummy_cache: DummyLevelCache,
    has_below: bool,
    has_above: bool,
    cache_generation: u64,
    support_state_gen: u64,
    pigment_state_gen: u64,
    dry_rt_state_gen: u64,
    last_filter_layer_id: u64,
    last_filter_dry_rt_tiles: u32,
    last_filter_wet_tiles: u32,

    // GPU selective dirty-tile hash filter & indirect dispatch state
    filter_uniform_buffer: wgpu::Buffer,
    filter_bgl: wgpu::BindGroupLayout,
    filter_pipeline: wgpu::ComputePipeline,
    tile_hash_buffer: wgpu::Buffer,
    filtered_dirty_tiles_buffer: wgpu::Buffer,
    indirect_dispatch_buffer: wgpu::Buffer,
    indirect_init_buffer: wgpu::Buffer,
    filter_cached_bgs: Vec<(FilterCacheKey, wgpu::BindGroup)>,
    filter_state_gen: u64,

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
    pub fn new(
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        canvas_width: u32,
        canvas_height: u32,
        paper_seed: u32,
    ) -> Self {
        // Compile all 5 independent WGSL compute shader modules and pipelines in parallel across
        // CPU cores so cold/warm startup overlaps Metal compilation with `WatercolorPipelines`.
        let (
            (downsample_bgl, downsample_pipeline),
            (filter_bgl, filter_pipeline),
            (bgl, pipeline),
            (level_cache_bgl, level_cache_pipeline),
            (merge_bgl, merge_pipeline),
        ) = std::thread::scope(|scope| {
            let h_down = scope.spawn(|| {
                let downsample_bgl =
                    device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
                        label: Some("composite_downsample_bgl"),
                        entries: &[
                            wgpu::BindGroupLayoutEntry {
                                binding: 0,
                                visibility: wgpu::ShaderStages::COMPUTE,
                                ty: wgpu::BindingType::Texture {
                                    sample_type: wgpu::TextureSampleType::Float {
                                        filterable: false,
                                    },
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
                                    min_binding_size: std::num::NonZeroU64::new(
                                        std::mem::size_of::<MipRectUniformGpu>() as u64,
                                    ),
                                },
                                count: None,
                            },
                            bgl_storage_ro(3),
                        ],
                    });
                let downsample_pl =
                    device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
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
                (downsample_bgl, downsample_pipeline)
            });

            let h_filter = scope.spawn(|| {
                let filter_source = format!("{COMMON_WGSL}\n{FILTER_DIRTY_TILES_WGSL}");
                let filter_module = device.create_shader_module(wgpu::ShaderModuleDescriptor {
                    label: Some("filter_dirty_tiles_shader"),
                    source: wgpu::ShaderSource::Wgsl(filter_source.into()),
                });
                let filter_bgl =
                    device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
                        label: Some("filter_dirty_tiles_bgl"),
                        entries: &[
                            bgl_uniform(0),
                            bgl_storage_ro(1),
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
                            bgl_storage_rw(13),
                            bgl_storage_rw(14),
                            bgl_storage_rw(15),
                            bgl_storage_ro(16),
                            bgl_storage_ro(17),
                        ],
                    });
                let filter_pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                    label: Some("filter_dirty_tiles_pl"),
                    bind_group_layouts: &[Some(&filter_bgl)],
                    immediate_size: 0,
                });
                let filter_pipeline =
                    device.create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
                        label: Some("filter_dirty_tiles"),
                        layout: Some(&filter_pl),
                        module: &filter_module,
                        entry_point: Some("filter_dirty_tiles"),
                        compilation_options: wgpu::PipelineCompilationOptions::default(),
                        cache: None,
                    });
                (filter_bgl, filter_pipeline)
            });

            let h_comp = scope.spawn(|| {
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
                        bgl_sampler(20),
                        bgl_tex2d(21),
                        bgl_tex2d_array(22),
                        bgl_storage_ro(23),
                        bgl_storage_ro(24),
                        bgl_tex2d_array(25),
                        bgl_storage_ro(26),
                        bgl_storage_ro(27),
                        wgpu::BindGroupLayoutEntry {
                            binding: 28,
                            visibility: wgpu::ShaderStages::COMPUTE,
                            ty: wgpu::BindingType::StorageTexture {
                                access: wgpu::StorageTextureAccess::WriteOnly,
                                format: wgpu::TextureFormat::Rgba16Float,
                                view_dimension: wgpu::TextureViewDimension::D2,
                            },
                            count: None,
                        },
                        bgl_storage_ro(29),
                        bgl_storage_ro(30),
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
                (bgl, pipeline)
            });

            let h_lc = scope.spawn(|| {
                let lc_source = format!("{COMMON_WGSL}\n{BAKE_LEVEL_CACHE_WGSL}");
                let lc_module = device.create_shader_module(wgpu::ShaderModuleDescriptor {
                    label: Some("bake_level_cache_shader"),
                    source: wgpu::ShaderSource::Wgsl(lc_source.into()),
                });
                let level_cache_bgl =
                    device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
                        label: Some("level_cache_bgl"),
                        entries: &[
                            wgpu::BindGroupLayoutEntry {
                                binding: 0,
                                visibility: wgpu::ShaderStages::COMPUTE,
                                ty: wgpu::BindingType::Buffer {
                                    ty: wgpu::BufferBindingType::Uniform,
                                    has_dynamic_offset: true,
                                    min_binding_size: std::num::NonZeroU64::new(
                                        std::mem::size_of::<LevelCacheUniformsGpu>() as u64,
                                    ),
                                },
                                count: None,
                            },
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
                            bgl_storage_ro(17),
                            bgl_tex2d_array(18),
                            bgl_storage_ro(19),
                            wgpu::BindGroupLayoutEntry {
                                binding: 20,
                                visibility: wgpu::ShaderStages::COMPUTE,
                                ty: wgpu::BindingType::StorageTexture {
                                    access: wgpu::StorageTextureAccess::WriteOnly,
                                    format: wgpu::TextureFormat::Rgba16Float,
                                    view_dimension: wgpu::TextureViewDimension::D2Array,
                                },
                                count: None,
                            },
                            bgl_storage_rw(21),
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
                (level_cache_bgl, level_cache_pipeline)
            });

            // Compile `merge_layers` on the calling thread while the 4 workers run in parallel.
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

            let down = h_down.join().unwrap_or_else(|_| {
                std::panic::resume_unwind(Box::new("downsample pipeline init panic"))
            });
            let filt = h_filter.join().unwrap_or_else(|_| {
                std::panic::resume_unwind(Box::new("filter pipeline init panic"))
            });
            let comp = h_comp.join().unwrap_or_else(|_| {
                std::panic::resume_unwind(Box::new("compositor pipeline init panic"))
            });
            let lc = h_lc.join().unwrap_or_else(|_| {
                std::panic::resume_unwind(Box::new("level_cache pipeline init panic"))
            });
            (down, filt, comp, lc, (merge_bgl, merge_pipeline))
        });

        let paper_macro_noise = PaperMacroNoiseGpu::new(device, queue, paper_seed);
        Self::from_compiled_pipelines(
            device,
            queue,
            canvas_width,
            canvas_height,
            paper_macro_noise,
            downsample_bgl,
            downsample_pipeline,
            filter_bgl,
            filter_pipeline,
            bgl,
            pipeline,
            level_cache_bgl,
            level_cache_pipeline,
            merge_bgl,
            merge_pipeline,
            spectral_to_linear_p3_matrix(),
        )
    }

    /// Create an isolated [`SpectralCompositor`] sharing compiled GPU pipelines & macro-noise with
    /// `self` on the same `wgpu::Device` (zero shader compilation; used for time-lapse replay).
    pub(crate) fn new_sharing_pipelines(&self, device: &wgpu::Device, queue: &wgpu::Queue) -> Self {
        Self::from_compiled_pipelines(
            device,
            queue,
            self.canvas_width,
            self.canvas_height,
            self.paper_macro_noise.clone(),
            self.downsample_bgl.clone(),
            self.downsample_pipeline.clone(),
            self.filter_bgl.clone(),
            self.filter_pipeline.clone(),
            self.bgl.clone(),
            self.pipeline.clone(),
            self.level_cache_bgl.clone(),
            self.level_cache_pipeline.clone(),
            self.merge_bgl.clone(),
            self.merge_pipeline.clone(),
            self.p3_matrix,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn from_compiled_pipelines(
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        canvas_width: u32,
        canvas_height: u32,
        paper_macro_noise: PaperMacroNoiseGpu,
        downsample_bgl: wgpu::BindGroupLayout,
        downsample_pipeline: wgpu::ComputePipeline,
        filter_bgl: wgpu::BindGroupLayout,
        filter_pipeline: wgpu::ComputePipeline,
        bgl: wgpu::BindGroupLayout,
        pipeline: wgpu::ComputePipeline,
        level_cache_bgl: wgpu::BindGroupLayout,
        level_cache_pipeline: wgpu::ComputePipeline,
        merge_bgl: wgpu::BindGroupLayout,
        merge_pipeline: wgpu::ComputePipeline,
        p3_matrix: [[f32; 8]; 3],
    ) -> Self {
        let total_grid_tiles =
            canvas_width.max(1).div_ceil(TILE_SIZE) * canvas_height.max(1).div_ceil(TILE_SIZE);
        let downsample_rect_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("composite_downsample_rect_uniform"),
            size: (MAX_COMPOSITE_MIPS as usize * MIP_RECT_STRIDE) as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let indirect_dispatch_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("composite_indirect_dispatch_args"),
            size: 16,
            usage: wgpu::BufferUsages::STORAGE
                | wgpu::BufferUsages::INDIRECT
                | wgpu::BufferUsages::COPY_DST
                | wgpu::BufferUsages::COPY_SRC,
            mapped_at_creation: false,
        });
        let indirect_init_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("composite_indirect_init_args"),
            size: 16,
            usage: wgpu::BufferUsages::COPY_SRC | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let init_args: [u32; 4] = [TILE_SIZE / 16, TILE_SIZE / 16, 0, 0];
        let initial_dispatch_args: [u32; 4] = [TILE_SIZE / 16, TILE_SIZE / 16, 0, 1];
        queue.write_buffer(&indirect_init_buffer, 0, bytemuck::cast_slice(&init_args));
        queue.write_buffer(
            &indirect_dispatch_buffer,
            0,
            bytemuck::cast_slice(&initial_dispatch_args),
        );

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
            &indirect_dispatch_buffer,
            canvas_width,
            canvas_height,
        );
        let dummy_cache = DummyLevelCache::new(device, queue);
        let filter_uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("dirty_filter_uniform_buffer"),
            size: std::mem::size_of::<DirtyFilterUniformsGpu>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let (tile_hash_buffer, filtered_dirty_tiles_buffer) =
            Self::create_dirty_filter_buffers(device, total_grid_tiles);
        let uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("compositor_uniform_buffer"),
            size: std::mem::size_of::<CompositorUniformsGpu>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let level_cache_uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("level_cache_uniform_buffer"),
            size: (MAX_LEVEL_BAKE_SLOTS * LEVEL_CACHE_UNIFORM_STRIDE) as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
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

        Self {
            canvas_width,
            canvas_height,
            total_grid_tiles,
            composite_texture,
            composite_mip_count,
            composite_full_view,
            composite_mip_views,
            paper_macro_noise,
            downsample_bgl,
            downsample_pipeline,
            downsample_rect_buffer,
            downsample_bgs,
            mipmaps_dirty: true,
            mip_dirty_rect: None,
            mipmap_regen_count: 0,
            below_cache: None,
            above_cache: None,
            level_scratch: None,
            dummy_cache,
            has_below: false,
            has_above: false,
            cache_generation: 1,
            support_state_gen: 1,
            pigment_state_gen: 1,
            dry_rt_state_gen: 1,
            last_filter_layer_id: 0,
            last_filter_dry_rt_tiles: 0,
            last_filter_wet_tiles: 0,
            filter_uniform_buffer,
            filter_bgl,
            filter_pipeline,
            tile_hash_buffer,
            filtered_dirty_tiles_buffer,
            indirect_dispatch_buffer,
            indirect_init_buffer,
            filter_cached_bgs: Vec::with_capacity(8),
            filter_state_gen: 1,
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
            p3_matrix,
        }
    }

    fn create_dirty_filter_buffers(
        device: &wgpu::Device,
        total_grid_tiles: u32,
    ) -> (wgpu::Buffer, wgpu::Buffer) {
        let count = total_grid_tiles.max(1) as u64;
        let tile_hash_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("compositor_tile_state_hashes"),
            size: count * 8,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let filtered_dirty_tiles_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("compositor_filtered_dirty_tiles"),
            size: count * 4,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        (tile_hash_buffer, filtered_dirty_tiles_buffer)
    }

    fn max_mips(width: u32, height: u32) -> u32 {
        let max_dim = width.max(height).max(1);
        (u32::BITS - max_dim.leading_zeros()).clamp(1, MAX_COMPOSITE_MIPS)
    }

    fn create_mipmapped_composite(
        device: &wgpu::Device,
        downsample_bgl: &wgpu::BindGroupLayout,
        downsample_rect_buffer: &wgpu::Buffer,
        indirect_dispatch_buffer: &wgpu::Buffer,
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
                        wgpu::BindGroupEntry {
                            binding: 3,
                            resource: indirect_dispatch_buffer.as_entire_binding(),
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
        let dims_changed = self.canvas_width != width || self.canvas_height != height;
        if dims_changed {
            self.canvas_width = width;
            self.canvas_height = height;
            self.total_grid_tiles =
                width.max(1).div_ceil(TILE_SIZE) * height.max(1).div_ceil(TILE_SIZE);
            let (tex, mip_count, full_view, mip_views, downsample_bgs) =
                Self::create_mipmapped_composite(
                    device,
                    &self.downsample_bgl,
                    &self.downsample_rect_buffer,
                    &self.indirect_dispatch_buffer,
                    width,
                    height,
                );
            self.composite_texture = tex;
            self.composite_mip_count = mip_count;
            self.composite_full_view = full_view;
            self.composite_mip_views = mip_views;
            self.downsample_bgs = downsample_bgs;
            let (tile_hash_buf, filtered_buf) =
                Self::create_dirty_filter_buffers(device, self.total_grid_tiles);
            self.tile_hash_buffer = tile_hash_buf;
            self.filtered_dirty_tiles_buffer = filtered_buf;
        }
        self.mipmaps_dirty = true;
        self.mip_dirty_rect = None;
        self.below_cache = None;
        self.above_cache = None;
        self.level_scratch = None;
        self.has_below = false;
        self.has_above = false;
        self.filter_state_gen = self.filter_state_gen.wrapping_add(1);
        self.cache_generation = self.cache_generation.wrapping_add(1);
        self.dry_rt_state_gen = self.dry_rt_state_gen.wrapping_add(1);
        self.last_filter_layer_id = 0;
        self.last_filter_dry_rt_tiles = 0;
        self.last_filter_wet_tiles = 0;
        self.cached_bgs.clear();
        self.filter_cached_bgs.clear();
    }

    /// Notify compositor that active or resident `dry_rt` tile data changed (bake, dry_instantly,
    /// undo/redo restore, merge, clear, load) so `filter_dirty_tiles` invalidates affected tiles
    /// without scanning 128 KiB/tile of immutable `dry_rt` slabs on every simulation frame.
    pub fn bump_dry_rt_gen(&mut self) {
        self.dry_rt_state_gen = self.dry_rt_state_gen.wrapping_add(1);
    }

    /// Notify compositor when shared support uniform (e.g. warmth) or pigment table changes so
    /// the GPU dirty-tile hash filter automatically invalidates affected tiles.
    pub fn set_optical_state_generations(&mut self, support_gen: u64, pigment_gen: u64) {
        self.support_state_gen = support_gen;
        self.pigment_state_gen = pigment_gen;
    }

    pub fn ensure_paper_macro_noise_seed(&mut self, queue: &wgpu::Queue, paper_seed: u32) {
        self.paper_macro_noise.ensure_seed(queue, paper_seed);
    }

    pub fn composite_view(&self) -> &wgpu::TextureView {
        &self.composite_full_view
    }

    pub fn composite_mip_count(&self) -> u32 {
        self.composite_mip_count
    }

    /// Number of sparse painted tile slots currently allocated across `below_cache` and `above_cache`.
    pub fn level_cache_allocated_tiles(&self) -> (u32, u32) {
        (
            self.below_cache
                .as_ref()
                .map_or(0, SparseLevelCache::allocated_tiles),
            self.above_cache
                .as_ref()
                .map_or(0, SparseLevelCache::allocated_tiles),
        )
    }

    /// VRAM bytes currently consumed exclusively by the sparse `below_cache` + `above_cache`.
    pub fn level_cache_vram_bytes(&self) -> u64 {
        self.below_cache
            .as_ref()
            .map_or(0, SparseLevelCache::vram_bytes)
            + self
                .above_cache
                .as_ref()
                .map_or(0, SparseLevelCache::vram_bytes)
    }

    /// Whether mip levels `1..composite_mip_count` are stale relative to mip 0.
    pub(crate) fn is_mipmaps_dirty(&self) -> bool {
        self.mipmaps_dirty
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
        self.ensure_mipmaps_fresh_with_timestamps(queue, encoder, None)
    }

    pub fn ensure_mipmaps_fresh_with_timestamps(
        &mut self,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        timestamp_query: Option<(&wgpu::QuerySet, u32, u32)>,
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

        let last_lvl = self.composite_mip_count - 1;
        for lvl in 1..self.composite_mip_count {
            let idx = (lvl - 1) as usize;
            let r = rects[idx];
            let dyn_offset = (idx * MIP_RECT_STRIDE) as u32;
            let ts = timestamp_query.and_then(|(qs, start_idx, end_idx)| {
                let begin = if lvl == 1 { Some(start_idx) } else { None };
                let end = if lvl == last_lvl { Some(end_idx) } else { None };
                if begin.is_some() || end.is_some() {
                    Some(wgpu::ComputePassTimestampWrites {
                        query_set: qs,
                        beginning_of_pass_write_index: begin,
                        end_of_pass_write_index: end,
                    })
                } else {
                    None
                }
            });
            let mut mip_pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("downsample_composite_mip_pass"),
                timestamp_writes: ts,
            });
            mip_pass.set_pipeline(&self.downsample_pipeline);
            mip_pass.set_bind_group(0, &self.downsample_bgs[idx], &[dyn_offset]);
            mip_pass.dispatch_workgroups(r.width.div_ceil(8), r.height.div_ceil(8), 1);
        }
        // Clear persistent `mip_any_filtered` flag (word 3 of `indirect_dispatch_buffer`) after
        // downsampling so subsequent frames where `filter_dirty_tiles` rejects 100% of candidates
        // short-circuit `downsample_composite_mip` on the GPU with zero texture bandwidth.
        encoder.copy_buffer_to_buffer(
            &self.indirect_init_buffer,
            12,
            &self.indirect_dispatch_buffer,
            12,
            4,
        );
        self.mipmaps_dirty = false;
        self.mip_dirty_rect = None;
        self.mipmap_regen_count = self.mipmap_regen_count.wrapping_add(1);
        true
    }

    /// Exact estimated GPU VRAM consumed by the compositor:
    /// `composite_texture` mip pyramid + `paper_macro_noise` + sparse `below_cache` + sparse
    /// `above_cache` + reusable scratch (if any) + dirty-tile hash/filter buffers.
    pub fn estimated_vram_bytes(&self) -> u64 {
        let mut bytes = 0u64;
        for lvl in 0..self.composite_mip_count {
            let mw = (self.canvas_width >> lvl).max(1) as u64;
            let mh = (self.canvas_height >> lvl).max(1) as u64;
            bytes += mw * mh * 8;
        }
        bytes += self.paper_macro_noise.vram_bytes;
        bytes += self.level_cache_vram_bytes();
        bytes += self.level_scratch.as_ref().map_or(0, |s| s.vram_bytes);
        // Dirty-tile fingerprint & indirect compaction buffers (12 B/tile = 48 KiB at 4K).
        bytes += (self.total_grid_tiles.max(1) as u64) * 12;
        bytes
    }

    /// Begin baking a stack of visible layers (`is_below = true` -> `below_cache`, `false` -> `above_cache`)
    /// strictly over the union of painted `union_tiles`.
    /// When `union_tiles` is empty or `layer_count == 0`, frees the cache to **0 VRAM** and returns `None`.
    pub(crate) fn begin_level_cache_bake(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        is_below: bool,
        union_tiles: &[u32],
        layer_count: usize,
    ) -> Option<LevelCacheBakeSession> {
        let label = if is_below {
            "below_sparse_cache_rt"
        } else {
            "above_sparse_cache_rt"
        };
        let target_slot = if is_below {
            &mut self.below_cache
        } else {
            &mut self.above_cache
        };
        if layer_count == 0 || union_tiles.is_empty() {
            SparseLevelCache::reconcile(
                target_slot,
                device,
                queue,
                label,
                self.total_grid_tiles,
                &[],
            );
            if is_below {
                self.has_below = false;
            } else {
                self.has_above = false;
            }
            if !self.has_below && !self.has_above {
                self.level_scratch = None;
            }
            return None;
        }
        SparseLevelCache::reconcile(
            target_slot,
            device,
            queue,
            label,
            self.total_grid_tiles,
            union_tiles,
        );
        let (req_cols, req_rows) = target_slot
            .as_ref()
            .map_or((1, 1), |c| (c.atlas_cols, c.atlas_rows));
        let tile_count = union_tiles.len() as u32;
        let uses_scratch = layer_count > 1;
        if uses_scratch {
            // Allocate or reuse lightweight ping-pong scratch bounded to target's exact grid
            // (no unused `tile_table` or `bake_tiles` buffers, no 576 MiB churn per rebuild!).
            SparseLevelScratch::ensure_dims(&mut self.level_scratch, device, req_cols, req_rows);
        }
        Some(LevelCacheBakeSession {
            is_below,
            layer_count,
            tile_count,
            uses_scratch,
        })
    }

    /// Encode baking a single layer (`pass_idx` in `0..session.layer_count`) into `encoder`
    /// using dynamic uniform slot `uniform_slot` (`0..MAX_LEVEL_BAKE_SLOTS`), enabling callers to
    /// coalesce N consecutive resident layers into a single `CommandEncoder` + `queue.submit`.
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn encode_bake_layer_into_session(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        session: &LevelCacheBakeSession,
        pass_idx: usize,
        uniform_slot: usize,
        medium: &dyn MediumModule,
        opacity: f32,
        blend_mode: LayerBlendMode,
    ) {
        let target_opt = if session.is_below {
            self.below_cache.as_ref()
        } else {
            self.above_cache.as_ref()
        };
        let Some(final_target) = target_opt else {
            return;
        };
        let (gw, gh) = medium.tile_pool().grid_dims();
        let u = LevelCacheUniformsGpu {
            canvas_w: self.canvas_width,
            canvas_h: self.canvas_height,
            grid_w: gw,
            grid_h: gh,
            tile_count: session.tile_count,
            atlas_cols: final_target.atlas_cols,
            has_prev: u32::from(pass_idx > 0),
            blend_mode: blend_mode as u32,
            layer_opacity: opacity.clamp(0.0, 1.0),
            _pad1: 0.0,
            _pad2: 0.0,
            _pad3: 0.0,
        };
        let dyn_offset =
            ((uniform_slot % MAX_LEVEL_BAKE_SLOTS) * LEVEL_CACHE_UNIFORM_STRIDE) as u64;
        queue.write_buffer(
            &self.level_cache_uniform_buffer,
            dyn_offset,
            bytemuck::bytes_of(&u),
        );

        // Choose ping-pong parity so the final pass (`pass_idx == layer_count - 1`) ALWAYS writes to `final_target`!
        let write_to_final = (session.layer_count - 1 - pass_idx).is_multiple_of(2);
        let scratch_opt = if session.uses_scratch {
            self.level_scratch.as_ref()
        } else {
            None
        };
        let (prev_rt_view, prev_aux_buf, dst_rt_view, dst_aux_buf) = if let Some(sc) = scratch_opt {
            if write_to_final {
                if pass_idx == 0 {
                    (
                        &self.dummy_cache.rt_view,
                        &self.dummy_cache.aux_buffer,
                        &final_target.rt_view,
                        &final_target.aux_buffer,
                    )
                } else {
                    (
                        &sc.rt_view,
                        &sc.aux_buffer,
                        &final_target.rt_view,
                        &final_target.aux_buffer,
                    )
                }
            } else if pass_idx == 0 {
                (
                    &self.dummy_cache.rt_view,
                    &self.dummy_cache.aux_buffer,
                    &sc.rt_view,
                    &sc.aux_buffer,
                )
            } else {
                (
                    &final_target.rt_view,
                    &final_target.aux_buffer,
                    &sc.rt_view,
                    &sc.aux_buffer,
                )
            }
        } else {
            (
                &self.dummy_cache.rt_view,
                &self.dummy_cache.aux_buffer,
                &final_target.rt_view,
                &final_target.aux_buffer,
            )
        };

        let slabs = medium.dry_rt_slab_buffers();
        let tiles = medium.tile_pool();
        let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("level_cache_sparse_bg"),
            layout: &self.level_cache_bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: wgpu::BindingResource::Buffer(wgpu::BufferBinding {
                        buffer: &self.level_cache_uniform_buffer,
                        offset: 0,
                        size: std::num::NonZeroU64::new(
                            std::mem::size_of::<LevelCacheUniformsGpu>() as u64,
                        ),
                    }),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: medium.pigment_uniform_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: tiles.tile_table_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 3,
                    resource: tiles.fluid_water_f32_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 4,
                    resource: tiles.wet_conc_read_buffer(0).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 5,
                    resource: tiles.wet_conc_read_buffer(1).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 6,
                    resource: tiles.wet_conc_read_buffer(2).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 7,
                    resource: tiles.wet_conc_read_buffer(3).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 8,
                    resource: tiles.settled_buffer(0).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 9,
                    resource: tiles.settled_buffer(1).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 10,
                    resource: tiles.settled_buffer(2).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 11,
                    resource: tiles.settled_buffer(3).as_entire_binding(),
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
                    resource: tiles.graphite_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 17,
                    resource: final_target.bake_tiles_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 18,
                    resource: wgpu::BindingResource::TextureView(prev_rt_view),
                },
                wgpu::BindGroupEntry {
                    binding: 19,
                    resource: prev_aux_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 20,
                    resource: wgpu::BindingResource::TextureView(dst_rt_view),
                },
                wgpu::BindGroupEntry {
                    binding: 21,
                    resource: dst_aux_buf.as_entire_binding(),
                },
            ],
        });

        let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
            label: Some("bake_level_cache_sparse"),
            timestamp_writes: None,
        });
        pass.set_pipeline(&self.level_cache_pipeline);
        pass.set_bind_group(0, &bg, &[dyn_offset as u32]);
        pass.dispatch_workgroups(TILE_SIZE / 8, TILE_SIZE / 8, session.tile_count);
    }

    /// Bake a single layer (`pass_idx` in `0..session.layer_count`) into the active sparse
    /// level-cache bake session, dispatching strictly `session.tile_count` tiles.
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn bake_layer_into_session(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        session: &LevelCacheBakeSession,
        pass_idx: usize,
        medium: &dyn MediumModule,
        opacity: f32,
        blend_mode: LayerBlendMode,
    ) {
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("bake_level_cache_sparse_pass"),
        });
        self.encode_bake_layer_into_session(
            device, queue, &mut enc, session, pass_idx, 0, medium, opacity, blend_mode,
        );
        queue.submit(Some(enc.finish()));
    }

    pub(crate) fn finish_level_cache_bake(
        &mut self,
        is_below: bool,
        session: Option<LevelCacheBakeSession>,
    ) {
        let active = session.is_some();
        let _ = session;
        if is_below {
            self.has_below = active;
        } else {
            self.has_above = active;
        }
        if !self.has_below && !self.has_above {
            self.level_scratch = None;
        }
        self.cache_generation = self.cache_generation.wrapping_add(1);
        self.cached_bgs.clear();
    }

    /// Release the reusable multi-layer level-cache scratch buffer (reclaims transient VRAM
    /// when a multi-layer stack shrinks or finishes a multi-layer export).
    pub(crate) fn release_level_scratch(&mut self) {
        self.level_scratch = None;
    }

    /// Prepare `below_cache` + exact-grid `level_scratch` ONCE before an O(N) bottom-to-top
    /// incremental OpenRaster stack export. Disables both `has_below` and `has_above` so the
    /// caller can render bare paper first and then append each visible non-empty layer in O(1)
    /// GPU dispatches + O(1) texture/buffer swaps.
    pub(crate) fn prepare_incremental_below_cache(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        union_tiles: &[u32],
    ) {
        SparseLevelCache::reconcile(
            &mut self.above_cache,
            device,
            queue,
            "above_sparse_cache_rt",
            self.total_grid_tiles,
            &[],
        );
        SparseLevelCache::reconcile(
            &mut self.below_cache,
            device,
            queue,
            "below_sparse_cache_rt",
            self.total_grid_tiles,
            union_tiles,
        );
        if let Some(below) = self.below_cache.as_ref() {
            SparseLevelScratch::ensure_exact_grid(
                &mut self.level_scratch,
                device,
                below.atlas_cols,
                below.atlas_rows,
            );
        } else {
            self.level_scratch = None;
        }
        self.has_below = false;
        self.has_above = false;
        self.cache_generation = self.cache_generation.wrapping_add(1);
        self.cached_bgs.clear();
    }

    /// Encode appending ONE visible layer onto the running incremental `below_cache`:
    /// - `has_prev == false`: bakes directly into `below_cache` (no prior stack).
    /// - `has_prev == true`: reads current `below_cache`, composes `medium` on top, and writes
    ///   to `level_scratch` (caller must invoke [`Self::commit_incremental_below_cache_append`]
    ///   immediately after encoding/submission to swap the new stack into `below_cache` in O(1)).
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn encode_append_layer_to_below_cache(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        medium: &dyn MediumModule,
        opacity: f32,
        blend_mode: LayerBlendMode,
        has_prev: bool,
    ) {
        let Some(below) = self.below_cache.as_ref() else {
            return;
        };
        if below.allocated_tiles == 0 {
            return;
        }
        let (gw, gh) = medium.tile_pool().grid_dims();
        let u = LevelCacheUniformsGpu {
            canvas_w: self.canvas_width,
            canvas_h: self.canvas_height,
            grid_w: gw,
            grid_h: gh,
            tile_count: below.allocated_tiles,
            atlas_cols: below.atlas_cols,
            has_prev: u32::from(has_prev),
            blend_mode: blend_mode as u32,
            layer_opacity: opacity.clamp(0.0, 1.0),
            _pad1: 0.0,
            _pad2: 0.0,
            _pad3: 0.0,
        };
        queue.write_buffer(&self.level_cache_uniform_buffer, 0, bytemuck::bytes_of(&u));

        let (prev_rt_view, prev_aux_buf, dst_rt_view, dst_aux_buf) = if has_prev {
            let Some(sc) = self.level_scratch.as_ref() else {
                return;
            };
            (
                &below.rt_view,
                &below.aux_buffer,
                &sc.rt_view,
                &sc.aux_buffer,
            )
        } else {
            (
                &self.dummy_cache.rt_view,
                &self.dummy_cache.aux_buffer,
                &below.rt_view,
                &below.aux_buffer,
            )
        };

        let slabs = medium.dry_rt_slab_buffers();
        let tiles = medium.tile_pool();
        let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("level_cache_incremental_append_bg"),
            layout: &self.level_cache_bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: wgpu::BindingResource::Buffer(wgpu::BufferBinding {
                        buffer: &self.level_cache_uniform_buffer,
                        offset: 0,
                        size: std::num::NonZeroU64::new(
                            std::mem::size_of::<LevelCacheUniformsGpu>() as u64,
                        ),
                    }),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: medium.pigment_uniform_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: tiles.tile_table_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 3,
                    resource: tiles.fluid_water_f32_read_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 4,
                    resource: tiles.wet_conc_read_buffer(0).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 5,
                    resource: tiles.wet_conc_read_buffer(1).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 6,
                    resource: tiles.wet_conc_read_buffer(2).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 7,
                    resource: tiles.wet_conc_read_buffer(3).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 8,
                    resource: tiles.settled_buffer(0).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 9,
                    resource: tiles.settled_buffer(1).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 10,
                    resource: tiles.settled_buffer(2).as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 11,
                    resource: tiles.settled_buffer(3).as_entire_binding(),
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
                    resource: tiles.graphite_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 17,
                    resource: below.bake_tiles_buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 18,
                    resource: wgpu::BindingResource::TextureView(prev_rt_view),
                },
                wgpu::BindGroupEntry {
                    binding: 19,
                    resource: prev_aux_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 20,
                    resource: wgpu::BindingResource::TextureView(dst_rt_view),
                },
                wgpu::BindGroupEntry {
                    binding: 21,
                    resource: dst_aux_buf.as_entire_binding(),
                },
            ],
        });

        let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
            label: Some("bake_level_cache_incremental_append"),
            timestamp_writes: None,
        });
        pass.set_pipeline(&self.level_cache_pipeline);
        pass.set_bind_group(0, &bg, &[0]);
        pass.dispatch_workgroups(TILE_SIZE / 8, TILE_SIZE / 8, below.allocated_tiles);
    }

    /// Commit an encoded [`Self::encode_append_layer_to_below_cache`] pass by swapping the
    /// exact-grid scratch atlas into `below_cache` in O(1) (zero GPU copy).
    pub(crate) fn commit_incremental_below_cache_append(&mut self, has_prev: bool) {
        if has_prev {
            if let (Some(below), Some(sc)) =
                (self.below_cache.as_mut(), self.level_scratch.as_mut())
            {
                debug_assert_eq!(below.atlas_cols, sc.atlas_cols);
                debug_assert_eq!(below.atlas_rows, sc.atlas_rows);
                std::mem::swap(&mut below._rt_atlas, &mut sc._rt_atlas);
                std::mem::swap(&mut below.rt_view, &mut sc.rt_view);
                std::mem::swap(&mut below.aux_buffer, &mut sc.aux_buffer);
            }
        }
        self.has_below = self
            .below_cache
            .as_ref()
            .is_some_and(|b| b.allocated_tiles > 0);
        self.cache_generation = self.cache_generation.wrapping_add(1);
        self.cached_bgs.clear();
    }

    /// Convenience one-shot rebuild of `below_cache` and `above_cache` for resident layers.
    #[allow(dead_code)]
    pub fn rebuild_level_caches(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        below_layers: &[(&dyn MediumModule, f32, LayerBlendMode)],
        above_layers: &[(&dyn MediumModule, f32, LayerBlendMode)],
    ) {
        let collect_union = |layers: &[(&dyn MediumModule, f32, LayerBlendMode)]| -> Vec<u32> {
            let mut tiles = Vec::new();
            for &(med, op, _) in layers {
                if op > 0.001 {
                    tiles.extend_from_slice(&med.tile_pool().non_empty_tile_indices());
                }
            }
            tiles.sort_unstable();
            tiles.dedup();
            tiles
        };

        let visible_below: Vec<_> = below_layers
            .iter()
            .copied()
            .filter(|&(_, op, _)| op > 0.001)
            .collect();
        let below_union = collect_union(&visible_below);
        let below_session =
            self.begin_level_cache_bake(device, queue, true, &below_union, visible_below.len());
        if let Some(ref sess) = below_session {
            let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("rebuild_below_level_cache"),
            });
            for (i, &(med, op, bm)) in visible_below.iter().enumerate() {
                let slot = i % MAX_LEVEL_BAKE_SLOTS;
                if i > 0 && slot == 0 {
                    queue.submit(Some(enc.finish()));
                    enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                        label: Some("rebuild_below_level_cache_cont"),
                    });
                }
                self.encode_bake_layer_into_session(
                    device, queue, &mut enc, sess, i, slot, med, op, bm,
                );
            }
            queue.submit(Some(enc.finish()));
        }
        self.finish_level_cache_bake(true, below_session);

        let visible_above: Vec<_> = above_layers
            .iter()
            .copied()
            .filter(|&(_, op, _)| op > 0.001)
            .collect();
        let above_union = collect_union(&visible_above);
        let above_session =
            self.begin_level_cache_bake(device, queue, false, &above_union, visible_above.len());
        if let Some(ref sess) = above_session {
            let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("rebuild_above_level_cache"),
            });
            for (i, &(med, op, bm)) in visible_above.iter().enumerate() {
                let slot = i % MAX_LEVEL_BAKE_SLOTS;
                if i > 0 && slot == 0 {
                    queue.submit(Some(enc.finish()));
                    enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                        label: Some("rebuild_above_level_cache_cont"),
                    });
                }
                self.encode_bake_layer_into_session(
                    device, queue, &mut enc, sess, i, slot, med, op, bm,
                );
            }
            queue.submit(Some(enc.finish()));
        }
        self.finish_level_cache_bake(false, above_session);
    }

    /// Incrementally composite ONLY genuinely changed dirty tiles of `active_medium` between
    /// sparse `below_cache` and `above_cache` into mip 0 of the Linear Display P3 `Rgba16Float`
    /// texture using the GPU dirty-tile fingerprint filter + indirect dispatch!
    #[allow(clippy::too_many_arguments)]
    pub fn composite_dirty(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        active_medium: &mut dyn MediumModule,
        active_layer_id: u64,
        active_opacity: f32,
        active_blend_mode: LayerBlendMode,
        render_mode: RenderMode,
    ) -> u32 {
        self.composite_dirty_with_timestamps(
            device,
            queue,
            encoder,
            active_medium,
            active_layer_id,
            active_opacity,
            active_blend_mode,
            render_mode,
            None,
        )
    }

    #[allow(clippy::too_many_arguments)]
    pub fn composite_dirty_with_timestamps(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        active_medium: &mut dyn MediumModule,
        active_layer_id: u64,
        active_opacity: f32,
        active_blend_mode: LayerBlendMode,
        render_mode: RenderMode,
        timestamp_query: Option<(&wgpu::QuerySet, u32, u32)>,
    ) -> u32 {
        self.composite_dirty_with_pass_timestamps(
            device,
            queue,
            encoder,
            active_medium,
            active_layer_id,
            active_opacity,
            active_blend_mode,
            render_mode,
            None,
            timestamp_query,
        )
    }

    #[allow(clippy::too_many_arguments)]
    pub fn composite_dirty_with_pass_timestamps(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        active_medium: &mut dyn MediumModule,
        active_layer_id: u64,
        active_opacity: f32,
        active_blend_mode: LayerBlendMode,
        render_mode: RenderMode,
        filter_timestamp_query: Option<(&wgpu::QuerySet, u32, u32)>,
        composite_timestamp_query: Option<(&wgpu::QuerySet, u32, u32)>,
    ) -> u32 {
        let (dirty_count, dirty_bounds) = active_medium.flush_dirty_tiles_to_gpu_with_bounds(queue);
        if dirty_count == 0 {
            return 0;
        }

        let (cw, ch) = active_medium.tile_pool().canvas_dims();
        let (gw, gh) = active_medium.tile_pool().grid_dims();
        let params = active_medium.sim_params();
        let optical = active_medium.optical_descriptor();
        self.paper_macro_noise.ensure_seed(queue, params.paper_seed);
        let m = self.p3_matrix;

        let clamped_opacity = active_opacity.clamp(0.0, 1.0);
        let below_atlas_cols = self.below_cache.as_ref().map_or(1, |c| c.atlas_cols);
        let above_atlas_cols = self.above_cache.as_ref().map_or(1, |c| c.atlas_cols);

        let stats = active_medium.tile_stats();
        if self.last_filter_layer_id == active_layer_id
            && (stats.dry_rt_tiles != self.last_filter_dry_rt_tiles
                || stats.active_wet_tiles < self.last_filter_wet_tiles)
        {
            self.dry_rt_state_gen = self.dry_rt_state_gen.wrapping_add(1);
        }
        self.last_filter_layer_id = active_layer_id;
        self.last_filter_dry_rt_tiles = stats.dry_rt_tiles;
        self.last_filter_wet_tiles = stats.active_wet_tiles;

        // Build global optical scene fingerprint so ANY change in layer, medium optical descriptor,
        // opacity, blend mode, render mode, paper seed, gravity, support warmth/kind, pigments,
        // dry_rt_state_gen, or level caches automatically invalidates affected tiles in `filter_dirty_tiles`.
        let mut sh = 0x517C_C1B7_2722_0A95u64;
        sh = mix_scene_hash(sh, active_layer_id);
        sh = mix_scene_hash(sh, active_medium.kind() as u64);
        sh = mix_scene_hash(
            sh,
            (optical.gloss_k2.to_bits() as u64) | ((optical.specular_mask.to_bits() as u64) << 32),
        );
        sh = mix_scene_hash(sh, clamped_opacity.to_bits() as u64);
        sh = mix_scene_hash(sh, active_blend_mode as u64);
        sh = mix_scene_hash(sh, render_mode as u64);
        sh = mix_scene_hash(sh, params.paper_seed as u64);
        sh = mix_scene_hash(
            sh,
            (params.gravity[0].to_bits() as u64) | ((params.gravity[1].to_bits() as u64) << 32),
        );
        sh = mix_scene_hash(sh, self.cache_generation);
        sh = mix_scene_hash(sh, self.support_state_gen);
        sh = mix_scene_hash(sh, self.pigment_state_gen);
        sh = mix_scene_hash(sh, self.dry_rt_state_gen);
        sh = mix_scene_hash(sh, self.filter_state_gen);
        sh = mix_scene_hash(
            sh,
            u64::from(self.has_below) | (u64::from(self.has_above) << 1),
        );
        let scene_state_hash = ((sh ^ (sh >> 32)) as u32) | 1u32;

        let filter_u = DirtyFilterUniformsGpu {
            candidate_count: dirty_count,
            grid_w: gw,
            grid_h: gh,
            scene_state_hash,
            force_all: 0,
            render_mode: render_mode as u32,
            _pad1: 0,
            _pad2: 0,
        };
        queue.write_buffer(
            &self.filter_uniform_buffer,
            0,
            bytemuck::bytes_of(&filter_u),
        );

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
            active_opacity: clamped_opacity,
            below_atlas_cols,
            above_atlas_cols,
            _pad3: 0,
            p3_r_lo: [m[0][0], m[0][1], m[0][2], m[0][3]],
            p3_r_hi: [m[0][4], m[0][5], m[0][6], m[0][7]],
            p3_g_lo: [m[1][0], m[1][1], m[1][2], m[1][3]],
            p3_g_hi: [m[1][4], m[1][5], m[1][6], m[1][7]],
            p3_b_lo: [m[2][0], m[2][1], m[2][2], m[2][3]],
            p3_b_hi: [m[2][4], m[2][5], m[2][6], m[2][7]],
        };
        queue.write_buffer(&self.uniform_buffer, 0, bytemuck::bytes_of(&u));

        let (pool_gen, _fh_idx, ff_idx, wc_idxs) = active_medium.tile_pool().pool_state_key();

        // 1. Bind & run lightweight GPU dirty-tile fingerprint filter pass -> fills indirect args!
        let filter_key = (
            active_layer_id,
            pool_gen,
            ff_idx,
            wc_idxs,
            self.filter_state_gen,
        );
        let filter_bg_idx = if let Some(pos) = self
            .filter_cached_bgs
            .iter()
            .position(|(k, _)| *k == filter_key)
        {
            pos
        } else {
            let tiles = active_medium.tile_pool();
            let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
                label: Some("filter_dirty_tiles_bg"),
                layout: &self.filter_bgl,
                entries: &[
                    wgpu::BindGroupEntry {
                        binding: 0,
                        resource: self.filter_uniform_buffer.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 1,
                        resource: tiles.tile_table_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 2,
                        resource: tiles.dirty_tiles_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 3,
                        resource: tiles.fluid_full_read_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 4,
                        resource: tiles.wet_conc_read_buffer(0).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 5,
                        resource: tiles.wet_conc_read_buffer(1).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 6,
                        resource: tiles.wet_conc_read_buffer(2).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 7,
                        resource: tiles.wet_conc_read_buffer(3).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 8,
                        resource: tiles.settled_buffer(0).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 9,
                        resource: tiles.settled_buffer(1).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 10,
                        resource: tiles.settled_buffer(2).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 11,
                        resource: tiles.settled_buffer(3).as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 12,
                        resource: tiles.graphite_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 13,
                        resource: self.tile_hash_buffer.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 14,
                        resource: self.filtered_dirty_tiles_buffer.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 15,
                        resource: self.indirect_dispatch_buffer.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 16,
                        resource: tiles.mask_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 17,
                        resource: tiles.fluid_water_f32_read_buffer().as_entire_binding(),
                    },
                ],
            });
            if self.filter_cached_bgs.len() >= 8 {
                self.filter_cached_bgs.remove(0);
            }
            self.filter_cached_bgs.push((filter_key, bg));
            self.filter_cached_bgs.len() - 1
        };

        // 2. Bind sparse level caches + filtered dirty tile list for indirect spectral composite.
        let key = (
            active_layer_id,
            pool_gen,
            ff_idx,
            wc_idxs,
            self.cache_generation,
        );
        let bg_idx = if let Some(pos) = self.cached_bgs.iter().position(|(k, _)| *k == key) {
            pos
        } else {
            let slabs = active_medium.dry_rt_slab_buffers();
            let support = active_medium.support_gpu();
            let (below_rt_view, below_table_buf, below_aux_buf) = match self.below_cache.as_ref() {
                Some(c) => (&c.rt_view, &c.tile_table_buffer, &c.aux_buffer),
                None => (
                    &self.dummy_cache.rt_view,
                    &self.dummy_cache.tile_table_buffer,
                    &self.dummy_cache.aux_buffer,
                ),
            };
            let (above_rt_view, above_table_buf, above_aux_buf) = match self.above_cache.as_ref() {
                Some(c) => (&c.rt_view, &c.tile_table_buffer, &c.aux_buffer),
                None => (
                    &self.dummy_cache.rt_view,
                    &self.dummy_cache.tile_table_buffer,
                    &self.dummy_cache.aux_buffer,
                ),
            };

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
                            .tile_pool()
                            .tile_table_buffer()
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 4,
                        resource: self.filtered_dirty_tiles_buffer.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 5,
                        resource: active_medium
                            .tile_pool()
                            .fluid_full_read_buffer()
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 6,
                        resource: active_medium
                            .tile_pool()
                            .wet_conc_read_buffer(0)
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 7,
                        resource: active_medium
                            .tile_pool()
                            .wet_conc_read_buffer(1)
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 8,
                        resource: active_medium
                            .tile_pool()
                            .wet_conc_read_buffer(2)
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 9,
                        resource: active_medium
                            .tile_pool()
                            .wet_conc_read_buffer(3)
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 10,
                        resource: active_medium
                            .tile_pool()
                            .settled_buffer(0)
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 11,
                        resource: active_medium
                            .tile_pool()
                            .settled_buffer(1)
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 12,
                        resource: active_medium
                            .tile_pool()
                            .settled_buffer(2)
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 13,
                        resource: active_medium
                            .tile_pool()
                            .settled_buffer(3)
                            .as_entire_binding(),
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
                        resource: active_medium
                            .tile_pool()
                            .graphite_buffer()
                            .as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 19,
                        resource: wgpu::BindingResource::TextureView(&support.height_view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 20,
                        resource: wgpu::BindingResource::Sampler(&support.sampler),
                    },
                    wgpu::BindGroupEntry {
                        binding: 21,
                        resource: wgpu::BindingResource::TextureView(&self.paper_macro_noise.view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 22,
                        resource: wgpu::BindingResource::TextureView(below_rt_view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 23,
                        resource: below_table_buf.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 24,
                        resource: below_aux_buf.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 25,
                        resource: wgpu::BindingResource::TextureView(above_rt_view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 26,
                        resource: above_table_buf.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 27,
                        resource: above_aux_buf.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 28,
                        resource: wgpu::BindingResource::TextureView(&self.composite_mip_views[0]),
                    },
                    wgpu::BindGroupEntry {
                        binding: 29,
                        resource: active_medium.tile_pool().mask_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 30,
                        resource: active_medium
                            .tile_pool()
                            .fluid_water_f32_read_buffer()
                            .as_entire_binding(),
                    },
                ],
            });
            if self.cached_bgs.len() >= 8 {
                self.cached_bgs.remove(0);
            }
            self.cached_bgs.push((key, bg));
            self.cached_bgs.len() - 1
        };

        // Reset indirect dispatch count words 0..3 (`[TILE_SIZE/8, TILE_SIZE/8, 0]`) while
        // preserving word 3 (`mip_any_filtered`) across frames until `ensure_mipmaps_fresh`.
        encoder.copy_buffer_to_buffer(
            &self.indirect_init_buffer,
            0,
            &self.indirect_dispatch_buffer,
            0,
            12,
        );

        let filter_ts = filter_timestamp_query.map(|(qs, start_idx, end_idx)| {
            wgpu::ComputePassTimestampWrites {
                query_set: qs,
                beginning_of_pass_write_index: Some(start_idx),
                end_of_pass_write_index: Some(end_idx),
            }
        });
        let filter_bg = &self.filter_cached_bgs[filter_bg_idx].1;
        {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("filter_dirty_tiles_pass"),
                timestamp_writes: filter_ts,
            });
            pass.set_pipeline(&self.filter_pipeline);
            pass.set_bind_group(0, filter_bg, &[]);
            pass.dispatch_workgroups(dirty_count, 1, 1);
        }

        let comp_ts = composite_timestamp_query.map(|(qs, start_idx, end_idx)| {
            wgpu::ComputePassTimestampWrites {
                query_set: qs,
                beginning_of_pass_write_index: Some(start_idx),
                end_of_pass_write_index: Some(end_idx),
            }
        });
        let bg = &self.cached_bgs[bg_idx].1;
        {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("composite_dirty_tiles_pass"),
                timestamp_writes: comp_ts,
            });
            pass.set_pipeline(&self.pipeline);
            pass.set_bind_group(0, bg, &[]);
            pass.dispatch_workgroups_indirect(&self.indirect_dispatch_buffer, 0);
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

    /// Read back the exact number of tiles that passed GPU fingerprint filtering in the most
    /// recent `composite_dirty` dispatch (diagnostics/testing).
    pub fn read_last_filtered_dirty_tile_count(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
    ) -> Result<u32, EngineError> {
        let staging = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("indirect_dispatch_count_readback"),
            size: 16,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("copy_indirect_dispatch_count"),
        });
        enc.copy_buffer_to_buffer(&self.indirect_dispatch_buffer, 0, &staging, 0, 16);
        queue.submit(Some(enc.finish()));
        read_buffer_blocking(device, &staging, "indirect_dispatch_count", |bytes| {
            let words: &[u32] = bytemuck::cast_slice(bytes);
            Ok(words[2])
        })
    }

    /// Merge consolidated dry `top` layer onto `bottom` layer via spectral blend mode with K & S
    /// physically scaled by `top_opacity`, plus merge their insoluble graphite `RG16F` channels!
    pub fn merge_layer_down_gpu(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        bottom: &mut dyn MediumModule,
        top: &dyn MediumModule,
        top_opacity: f32,
        top_blend_mode: LayerBlendMode,
    ) {
        let mut tiles_to_merge: Vec<u32> = Vec::new();
        let mut dry_init_tiles: Vec<u32> = Vec::new();

        let mut alloc_enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("merge_layer_alloc"),
        });
        for (idx, top_e) in top.tile_pool().entries().iter().enumerate() {
            let ti = idx as u32;
            let top_has_dry = top_e.dry_rt_slot != UNALLOCATED_SLOT
                && (top_e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0;
            let top_has_g = top_e.graphite_slot != UNALLOCATED_SLOT;
            if !top_has_dry && !top_has_g {
                continue;
            }
            if top_has_dry {
                bottom.tile_pool_mut().ensure_channel_family(
                    ti,
                    TileChannelFamily::DryRt,
                    device,
                    &mut alloc_enc,
                );
                dry_init_tiles.push(ti);
            }
            if top_has_g {
                bottom
                    .tile_pool_mut()
                    .ensure_graphite_tile(ti, device, &mut alloc_enc);
            }
            tiles_to_merge.push(ti);
        }
        queue.submit(Some(alloc_enc.finish()));

        if tiles_to_merge.is_empty() {
            return;
        }

        bottom.tile_pool_mut().sync_gpu_metadata(queue);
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
                    resource: bottom.tile_pool().tile_table_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 3,
                    resource: top.tile_pool().tile_table_buffer().as_entire_binding(),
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
                    resource: bottom.tile_pool().graphite_buffer().as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 13,
                    resource: top.tile_pool().graphite_buffer().as_entire_binding(),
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

        bottom
            .tile_pool_mut()
            .mark_dry_rt_initialized(&dry_init_tiles);
        for &ti in &tiles_to_merge {
            bottom.tile_pool_mut().mark_tile_dirty(ti);
        }
        bottom.tile_pool_mut().sync_gpu_metadata(queue);
        self.dry_rt_state_gen = self.dry_rt_state_gen.wrapping_add(1);
        self.cached_bgs.clear();
        self.filter_cached_bgs.clear();
    }

    /// Allocate a reusable `MAP_READ` staging buffer sized for full-resolution mip-0 composite
    /// readbacks (`Rgba16Float`, 8 bytes/pixel, padded to `COPY_BYTES_PER_ROW_ALIGNMENT`).
    pub(crate) fn create_composite_readback_staging(
        &self,
        device: &wgpu::Device,
    ) -> (wgpu::Buffer, u32) {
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
        (staging, padded_bpr)
    }

    pub(crate) fn canvas_dims(&self) -> (u32, u32) {
        (self.canvas_width, self.canvas_height)
    }

    /// Map a horizontal row band `[y_start..y_end)` of the composite `Rgba16Float` GPU texture into
    /// a caller-supplied reusable `staging` buffer (copies only `(y_end - y_start) * padded_bpr`
    /// bytes on GPU instead of the entire 128 MiB 4K frame during sparse OpenRaster layer export).
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn with_composite_f16_rows_mapped_using<R, F>(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        staging: &wgpu::Buffer,
        padded_bpr: u32,
        y_start: u32,
        y_end: u32,
        f: F,
    ) -> Result<R, EngineError>
    where
        F: FnOnce(u32, u32, u32, u32, &[u8]) -> Result<R, EngineError>,
    {
        let w = self.canvas_width;
        let h = self.canvas_height;
        let ys = y_start.min(h);
        let ye = y_end.min(h).max(ys);
        let rows = ye - ys;
        if rows == 0 {
            return f(w, h, ys, padded_bpr, &[]);
        }
        let mut encoder = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("copy_composite_linear_p3_rows"),
        });
        encoder.copy_texture_to_buffer(
            wgpu::TexelCopyTextureInfo {
                texture: &self.composite_texture,
                mip_level: 0,
                origin: wgpu::Origin3d { x: 0, y: ys, z: 0 },
                aspect: wgpu::TextureAspect::All,
            },
            wgpu::TexelCopyBufferInfo {
                buffer: staging,
                layout: wgpu::TexelCopyBufferLayout {
                    offset: 0,
                    bytes_per_row: Some(padded_bpr),
                    rows_per_image: Some(rows),
                },
            },
            wgpu::Extent3d {
                width: w,
                height: rows,
                depth_or_array_layers: 1,
            },
        );
        queue.submit(Some(encoder.finish()));

        let copy_bytes = (padded_bpr as usize).saturating_mul(rows as usize);
        read_buffer_blocking(device, staging, "composite_linear_p3_rows", |mapped| {
            let slice = mapped.get(..copy_bytes).unwrap_or(mapped);
            f(w, h, ys, padded_bpr, slice)
        })
    }

    /// Map the composite `Rgba16Float` GPU texture into CPU-readable memory using a caller-supplied
    /// reusable `staging` buffer (zero per-pass allocation during multi-layer OpenRaster export).
    pub(crate) fn with_composite_f16_mapped_using<R, F>(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        staging: &wgpu::Buffer,
        padded_bpr: u32,
        f: F,
    ) -> Result<R, EngineError>
    where
        F: FnOnce(u32, u32, u32, &[u8]) -> Result<R, EngineError>,
    {
        let w = self.canvas_width;
        let h = self.canvas_height;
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
                buffer: staging,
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

        read_buffer_blocking(device, staging, "composite_linear_p3", |mapped| {
            f(w, h, padded_bpr, mapped)
        })
    }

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
        let (staging, padded_bpr) = self.create_composite_readback_staging(device);
        self.with_composite_f16_mapped_using(device, queue, &staging, padded_bpr, f)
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
            // The composite alpha carries `1 + masking_fluid_coverage` for the live viewport film
            // (ADR-0009); every consumer of this readback sees an opaque sheet.
            for a in out.iter_mut().skip(3).step_by(4) {
                *a = 1.0;
            }
            Ok(out)
        })
    }

    /// Encode compositing and staging copy of a standalone lightweight [`MediumModule`] (such as
    /// a `256x64` or `448x96` brush preview strip) directly into the caller's `CommandEncoder`,
    /// caching its `BindGroup` across previews with zero per-preview buffer allocation.
    pub fn encode_standalone_medium_composite_and_copy(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        medium: &mut dyn MediumModule,
        render_mode: RenderMode,
    ) {
        medium.mark_all_tiles_dirty();
        let (dirty_count, _) = medium.flush_dirty_tiles_to_gpu_with_bounds(queue);
        let (cw, ch) = medium.tile_pool().canvas_dims();
        let (gw, gh) = medium.tile_pool().grid_dims();
        let params = medium.sim_params();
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
            below_atlas_cols: 1,
            above_atlas_cols: 1,
            _pad3: 0,
            p3_r_lo: [m[0][0], m[0][1], m[0][2], m[0][3]],
            p3_r_hi: [m[0][4], m[0][5], m[0][6], m[0][7]],
            p3_g_lo: [m[1][0], m[1][1], m[1][2], m[1][3]],
            p3_g_hi: [m[1][4], m[1][5], m[1][6], m[1][7]],
            p3_b_lo: [m[2][0], m[2][1], m[2][2], m[2][3]],
            p3_b_hi: [m[2][4], m[2][5], m[2][6], m[2][7]],
        };

        let mut scratch_guard = self.preview_scratch.borrow_mut();
        if scratch_guard
            .as_ref()
            .is_none_or(|s| s.width != cw || s.height != ch)
        {
            *scratch_guard = None;
        }
        let scratch = scratch_guard.get_or_insert_with(|| {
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
            StandalonePreviewScratch {
                width: cw,
                height: ch,
                padded_bpr,
                uniform_buf,
                out_tex,
                out_view,
                staging,
                cached_bgs: Vec::with_capacity(8),
            }
        });
        queue.write_buffer(&scratch.uniform_buf, 0, bytemuck::bytes_of(&u));

        let support = medium.support_gpu();
        let tiles = medium.tile_pool();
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
            self.paper_macro_noise.seed,
        );

        let bg_idx = if let Some(pos) = scratch.cached_bgs.iter().position(|(k, _)| *k == bg_key) {
            pos
        } else {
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
                        resource: wgpu::BindingResource::Sampler(&support.sampler),
                    },
                    wgpu::BindGroupEntry {
                        binding: 21,
                        resource: wgpu::BindingResource::TextureView(&self.paper_macro_noise.view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 22,
                        resource: wgpu::BindingResource::TextureView(&self.dummy_cache.rt_view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 23,
                        resource: self.dummy_cache.tile_table_buffer.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 24,
                        resource: self.dummy_cache.aux_buffer.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 25,
                        resource: wgpu::BindingResource::TextureView(&self.dummy_cache.rt_view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 26,
                        resource: self.dummy_cache.tile_table_buffer.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 27,
                        resource: self.dummy_cache.aux_buffer.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 28,
                        resource: wgpu::BindingResource::TextureView(&scratch.out_view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 29,
                        resource: tiles.mask_buffer().as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 30,
                        resource: tiles.fluid_water_f32_read_buffer().as_entire_binding(),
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
            pass.dispatch_workgroups(TILE_SIZE / 16, TILE_SIZE / 16, dirty_count);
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

    /// Map the standalone preview staging buffer after submission and write RGBA8 Display P3
    /// directly into `dst` (length must be `out_w * out_h * 4`) via L1-resident LUTs, avoiding
    /// temporary `Vec<u8>` allocations across FFI.
    pub fn finish_standalone_preview_rgba8_into(
        &self,
        device: &wgpu::Device,
        out_w: u32,
        out_h: u32,
        dst: &mut [u8],
    ) -> Result<(), EngineError> {
        let needed = (out_w as usize) * (out_h as usize) * 4;
        if dst.len() < needed {
            return Err(EngineError::Readback(format!(
                "preview destination buffer too small: {} < {needed}",
                dst.len()
            )));
        }
        let rgba = &mut dst[..needed];
        let scratch_guard = self.preview_scratch.borrow();
        let scratch = scratch_guard.as_ref().ok_or_else(|| {
            EngineError::Readback("preview scratch buffer not initialized".to_string())
        })?;
        let cw = scratch.width;
        let ch = scratch.height;
        let padded_bpr = scratch.padded_bpr as usize;
        let unpadded_bpr = (cw as usize) * 8;
        let staging = &scratch.staging;

        read_buffer_blocking(device, staging, "standalone_preview", |mapped| {
            let oetf_f16 = crate::export::f16_oetf_u8_lut();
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
                let f16_f32 = crate::export::f16_to_f32_lut();
                let oetf_u8 = crate::export::oetf_u8_lut();
                let src_w = cw as usize;
                let src_h = ch as usize;
                let sx_scale = src_w as f32 / out_w as f32;
                let sy_scale = src_h as f32 / out_h as f32;
                // Precompute horizontal resample taps once for all rows (eliminates per-pixel floor/clamp).
                let x_taps: Vec<(usize, usize, f32)> = (0..out_w as usize)
                    .map(|ox| {
                        let fx =
                            ((ox as f32 + 0.5) * sx_scale - 0.5).clamp(0.0, (src_w - 1) as f32);
                        let x0 = fx.floor() as usize;
                        let x1 = (x0 + 1).min(src_w - 1);
                        (x0 * 4, x1 * 4, fx - x0 as f32)
                    })
                    .collect();
                let fast_oetf = |lin: f32| -> u8 {
                    if !lin.is_finite() || lin <= 0.0 {
                        0
                    } else if lin >= 1.0 {
                        255
                    } else {
                        oetf_u8[(lin * 65535.0 + 0.5) as usize]
                    }
                };
                for oy in 0..out_h as usize {
                    let fy = ((oy as f32 + 0.5) * sy_scale - 0.5).clamp(0.0, (src_h - 1) as f32);
                    let y0 = fy.floor() as usize;
                    let y1 = (y0 + 1).min(src_h - 1);
                    let wy = fy - y0 as f32;
                    let row0: &[u16] = bytemuck::cast_slice(
                        &mapped[y0 * padded_bpr..y0 * padded_bpr + unpadded_bpr],
                    );
                    let dst_row =
                        &mut rgba[oy * (out_w as usize) * 4..(oy + 1) * (out_w as usize) * 4];
                    let (dst_px, _) = dst_row.as_chunks_mut::<4>();
                    if y0 == y1 || wy == 0.0 {
                        for (&(i0, i1, wx), dst) in x_taps.iter().zip(dst_px.iter_mut()) {
                            let om_wx = 1.0 - wx;
                            for c in 0..3 {
                                let lin = f16_f32[row0[i0 + c] as usize] * om_wx
                                    + f16_f32[row0[i1 + c] as usize] * wx;
                                dst[c] = fast_oetf(lin);
                            }
                            dst[3] = 255;
                        }
                    } else {
                        let row1: &[u16] = bytemuck::cast_slice(
                            &mapped[y1 * padded_bpr..y1 * padded_bpr + unpadded_bpr],
                        );
                        let om_wy = 1.0 - wy;
                        for (&(i0, i1, wx), dst) in x_taps.iter().zip(dst_px.iter_mut()) {
                            let om_wx = 1.0 - wx;
                            for c in 0..3 {
                                let top = f16_f32[row0[i0 + c] as usize] * om_wx
                                    + f16_f32[row0[i1 + c] as usize] * wx;
                                let bot = f16_f32[row1[i0 + c] as usize] * om_wx
                                    + f16_f32[row1[i1 + c] as usize] * wx;
                                dst[c] = fast_oetf(top * om_wy + bot * wy);
                            }
                            dst[3] = 255;
                        }
                    }
                }
            }
            Ok(())
        })
    }

    pub fn invalidate_bind_group(&mut self) {
        self.cached_bgs.clear();
        self.filter_cached_bgs.clear();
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

#[cfg(test)]
mod tests {
    use super::*;
    use engine_core::{kubelka_compose_layers, saunderson_apply, saunderson_k2_for_water};

    fn headless_device_queue() -> (wgpu::Device, wgpu::Queue) {
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle());
        let adapter = pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions {
            power_preference: wgpu::PowerPreference::HighPerformance,
            compatible_surface: None,
            force_fallback_adapter: false,
            apply_limit_buckets: false,
        }))
        .expect("headless adapter");
        pollster::block_on(adapter.request_device(&wgpu::DeviceDescriptor {
            label: Some("compositor_unit_test_device"),
            required_features: wgpu::Features::empty(),
            required_limits: adapter.limits(),
            experimental_features: wgpu::ExperimentalFeatures::disabled(),
            memory_hints: wgpu::MemoryHints::Performance,
            trace: wgpu::Trace::Off,
            ..Default::default()
        }))
        .expect("headless device")
    }

    #[test]
    fn sparse_atlas_grid_layout_is_tight_and_zero_for_blank() {
        assert_eq!(choose_sparse_atlas_grid(0), (0, 0));
        assert_eq!(choose_sparse_atlas_grid(1), (1, 1));
        assert_eq!(choose_sparse_atlas_grid(16), (16, 1));
        assert_eq!(choose_sparse_atlas_grid(64), (64, 1));

        for count in [65u32, 100, 101, 200, 512, 1024, 4096] {
            let (cols, rows) = choose_sparse_atlas_grid(count);
            assert!(
                (1..=64).contains(&cols),
                "cols={cols} out of bounds for {count}"
            );
            assert!(
                (1..=128).contains(&rows),
                "rows={rows} out of bounds for {count}"
            );
            assert!(
                cols * rows >= count,
                "atlas {cols}x{rows} too small for {count}"
            );
            let slack = (cols * rows - count) as f64 / count as f64;
            assert!(
                slack < 0.05,
                "atlas {cols}x{rows} wasted {:.1}% for {count} tiles",
                slack * 100.0
            );
        }
    }

    #[test]
    fn sparse_level_cache_allocates_reuses_shrinks_and_evicts_to_zero_vram() {
        let (device, queue) = headless_device_queue();
        let total_4k_tiles = 4096u32;
        let mut cache: Option<SparseLevelCache> = None;

        // 1. Blank stack -> 0 bytes allocated!
        assert!(!SparseLevelCache::reconcile(
            &mut cache,
            &device,
            &queue,
            "test_sparse",
            total_4k_tiles,
            &[],
        ));
        assert!(cache.is_none());

        // 2. Allocate 12 painted tiles -> ~1.7 MiB instead of 671 MiB!
        let tiles_12: Vec<u32> = (0..12).map(|i| i * 37).collect();
        assert!(SparseLevelCache::reconcile(
            &mut cache,
            &device,
            &queue,
            "test_sparse",
            total_4k_tiles,
            &tiles_12,
        ));
        let c = cache.as_ref().expect("allocated");
        assert_eq!(c.allocated_tiles(), 12);
        assert_eq!(c.capacity_tiles(), 12);
        let expected_12 = 12 * (LEVEL_CACHE_RT_TILE_BYTES + LEVEL_CACHE_AUX_TILE_BYTES)
            + (total_4k_tiles as u64) * 4
            + 12 * 4;
        assert_eq!(c.vram_bytes(), expected_12);
        assert!(
            c.vram_bytes() < 2 * 1024 * 1024,
            "12-tile sparse cache must be < 2 MiB, got {}",
            c.vram_bytes()
        );

        // 3. Slightly fewer tiles (10 <= 12) reuses allocation without churning GPU buffers.
        let tiles_10: Vec<u32> = (0..10).collect();
        assert!(!SparseLevelCache::reconcile(
            &mut cache,
            &device,
            &queue,
            "test_sparse",
            total_4k_tiles,
            &tiles_10,
        ));
        assert_eq!(cache.as_ref().unwrap().allocated_tiles(), 10);

        // 4. Grow to 200 tiles -> reallocates tightly.
        let tiles_200: Vec<u32> = (0..200).collect();
        assert!(SparseLevelCache::reconcile(
            &mut cache,
            &device,
            &queue,
            "test_sparse",
            total_4k_tiles,
            &tiles_200,
        ));
        let vram_200 = cache.as_ref().unwrap().vram_bytes();
        assert_eq!(cache.as_ref().unwrap().allocated_tiles(), 200);
        assert!(
            vram_200 < 32 * 1024 * 1024,
            "200-tile sparse cache must be < 32 MiB, got {vram_200}"
        );

        // 5. Drop down to 8 tiles (< cap/2 and cap > 64) -> shrinks VRAM back down!
        let tiles_8: Vec<u32> = (0..8).collect();
        assert!(SparseLevelCache::reconcile(
            &mut cache,
            &device,
            &queue,
            "test_sparse",
            total_4k_tiles,
            &tiles_8,
        ));
        assert!(cache.as_ref().unwrap().vram_bytes() < vram_200 / 10);

        // 6. Evict back to blank -> 0 bytes VRAM!
        assert!(SparseLevelCache::reconcile(
            &mut cache,
            &device,
            &queue,
            "test_sparse",
            total_4k_tiles,
            &[],
        ));
        assert!(cache.is_none());
    }

    #[test]
    fn compositor_empty_4k_vram_accounting_has_zero_level_cache_overhead() {
        let (device, queue) = headless_device_queue();
        let comp = SpectralCompositor::new(&device, &queue, 4096, 4096, 0x51A7_E90D);
        assert_eq!(comp.level_cache_allocated_tiles(), (0, 0));
        assert_eq!(comp.level_cache_vram_bytes(), 0);

        // 4K mipmapped composite (~170.6 MiB) + 128 KiB macro noise + 48 KiB filter buffers << 200 MiB
        // (down from >1.5 GiB with dense below/above level caches!).
        let mib = comp.estimated_vram_bytes() as f64 / (1024.0 * 1024.0);
        assert!(
            (165.0..185.0).contains(&mib),
            "empty 4K compositor VRAM expected ~171 MiB, got {mib:.2} MiB"
        );
    }

    #[test]
    fn baked_paper_macro_noise_is_deterministic_bounded_and_seamlessly_tileable() {
        let a = generate_paper_macro_noise_rg8(0x51A7_E90D);
        let b = generate_paper_macro_noise_rg8(0x51A7_E90D);
        let c = generate_paper_macro_noise_rg8(0xDEAD_BEEF);
        assert_eq!(
            a.len(),
            (PAPER_MACRO_NOISE_SIZE * PAPER_MACRO_NOISE_SIZE * 2) as usize
        );
        assert_eq!(a, b, "macro noise must be deterministic per seed");
        assert_ne!(a, c, "different seeds must produce distinct macro noise");

        // Verify low-frequency seamless wrap-around continuity across left/right and top/bottom edges.
        let s = PAPER_MACRO_NOISE_SIZE as usize;
        let mut max_h_seam = 0i32;
        let mut max_v_seam = 0i32;
        for i in 0..s {
            let left = a[(i * s) * 2] as i32;
            let right = a[(i * s + (s - 1)) * 2] as i32;
            max_h_seam = max_h_seam.max((left - right).abs());

            let top = a[i * 2] as i32;
            let bot = a[((s - 1) * s + i) * 2] as i32;
            max_v_seam = max_v_seam.max((top - bot).abs());
        }
        assert!(
            max_h_seam <= 18 && max_v_seam <= 18,
            "tileable 256x256 macro noise must wrap seamlessly (max_h={max_h_seam}, max_v={max_v_seam})"
        );
    }

    #[test]
    fn inverse_saunderson_roundtrips_measured_paper_reflectance_exactly() {
        let k1 = 0.026f32;
        let k2_dry = saunderson_k2_for_water(0.0);
        let measured = Spectral8::new([0.82, 0.86, 0.89, 0.91, 0.93, 0.94, 0.95, 0.92]);
        let internal = engine_core::saunderson_inverse(&measured, k1, k2_dry);
        let recovered = saunderson_apply(&internal, k1, k2_dry);
        for b in 0..8 {
            assert!(
                (recovered.bands[b] - measured.bands[b]).abs() < 1e-5,
                "band {b}: measured={} internal={} recovered={}",
                measured.bands[b],
                internal.bands[b],
                recovered.bands[b]
            );
            assert!(
                internal.bands[b] > measured.bands[b],
                "internal paper reflectance ({}) must exceed external measured ({}) for bright paper",
                internal.bands[b],
                measured.bands[b]
            );
        }
        // Wet shift with k2_wet > k2_dry must physically darken the inverted internal paper!
        let wet_refl = saunderson_apply(&internal, k1, saunderson_k2_for_water(1.0));
        assert!(wet_refl.mean() < measured.mean() - 0.01);
    }

    #[test]
    fn ks_opacity_scaling_obeys_semigroup_beer_lambert_and_energy_conservation() {
        // 1. General scattering + absorbing pigment layer (e.g. semi-opaque Yellow Ochre).
        let k = Spectral8::new([2.4, 1.8, 0.9, 0.35, 0.22, 0.18, 0.16, 0.15]);
        let s = Spectral8::new([0.45, 0.55, 0.72, 0.88, 0.92, 0.85, 0.78, 0.70]);
        let full = kubelka_munk_layer(&k, &s, 1.0);
        let half = scale_spectral_pair_ks_cpu(&full, 0.5);
        let recomposed = kubelka_compose_layers(&half, &half);
        for b in 0..8 {
            assert!(
                (recomposed.r.bands[b] - full.r.bands[b]).abs() < 1e-4,
                "semigroup R mismatch band {b}: {} vs {}",
                recomposed.r.bands[b],
                full.r.bands[b]
            );
            assert!(
                (recomposed.t.bands[b] - full.t.bands[b]).abs() < 1e-4,
                "semigroup T mismatch band {b}: {} vs {}",
                recomposed.t.bands[b],
                full.t.bands[b]
            );
            assert!(half.r.bands[b] >= 0.0 && half.t.bands[b] >= 0.0);
            assert!(half.r.bands[b] + half.t.bands[b] <= 1.0001);
        }

        // 2. Pure Beer-Lambert absorption limit (S = 0): T(alpha) == T^alpha!
        let beer = kubelka_munk_layer(&Spectral8::new([1.6; 8]), &Spectral8::new([0.0; 8]), 1.0);
        let beer_30 = scale_spectral_pair_ks_cpu(&beer, 0.3);
        let expected_t = beer.t.bands[0].powf(0.3);
        assert!(beer_30.r.bands[0] < 1e-5);
        assert!(
            (beer_30.t.bands[0] - expected_t).abs() < 1e-4,
            "Beer-Lambert T(0.3)={}, expected {expected_t}",
            beer_30.t.bands[0]
        );

        // 3. Pure scattering conservative limit (K = 0): R + T == 1 and semigroup holds!
        let scatter = kubelka_munk_layer(&Spectral8::new([0.0; 8]), &Spectral8::new([1.5; 8]), 1.0);
        let scatter_half = scale_spectral_pair_ks_cpu(&scatter, 0.5);
        let scatter_re = kubelka_compose_layers(&scatter_half, &scatter_half);
        assert!((scatter_half.r.bands[0] + scatter_half.t.bands[0] - 1.0).abs() < 1e-4);
        assert!((scatter_re.r.bands[0] - scatter.r.bands[0]).abs() < 1e-4);

        // 4. Boundary opacities 0.0 and 1.0.
        let zero = scale_spectral_pair_ks_cpu(&full, 0.0);
        assert_eq!(zero, SpectralPair::CLEAR);
        let one = scale_spectral_pair_ks_cpu(&full, 1.0);
        assert_eq!(one, full);
    }

    #[test]
    fn dirty_tile_fingerprint_filter_skips_unchanged_candidate_tiles() {
        use engine_core::{
            PigmentCatalog, ProceduralColdPressSupport, SupportDescriptor, SupportKind,
        };
        use engine_media::{
            create_pigment_table_buffer, MediumKind, SupportGpuResources, WatercolorMedium,
            WatercolorPipelines, WatercolorSimParams,
        };
        use std::sync::Arc;

        let (device, queue) = headless_device_queue();
        let (cw, ch) = (512u32, 512u32); // 8x8 = 64 tiles
        let desc = SupportDescriptor::for_kind(SupportKind::ColdPressCotton, 8.0, 0.35, 0x1234);
        let support_map = ProceduralColdPressSupport::generate(256, desc);
        let support_gpu = Arc::new(SupportGpuResources::upload(&device, &queue, &support_map));
        let catalog = PigmentCatalog::v1_full();
        let pigment_buf =
            create_pigment_table_buffer(&device, &queue, &catalog.to_gpu_slot_table());
        let pipelines = Arc::new(WatercolorPipelines::new(&device, &queue));
        let mut medium = WatercolorMedium::new_shared(
            &device,
            &queue,
            cw,
            ch,
            support_gpu,
            pigment_buf,
            pipelines,
            WatercolorSimParams::default(),
        );
        let mut comp = SpectralCompositor::new(&device, &queue, cw, ch, 0x1234);

        // Pass 1: First full composite of all 64 tiles.
        medium.mark_all_tiles_dirty();
        let mut enc1 = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("test_filter_pass1"),
        });
        comp.composite_dirty(
            &device,
            &queue,
            &mut enc1,
            &mut medium,
            1,
            1.0,
            LayerBlendMode::Normal,
            RenderMode::StudioPaper,
        );
        queue.submit(Some(enc1.finish()));
        let first_count = comp
            .read_last_filtered_dirty_tile_count(&device, &queue)
            .expect("read pass 1 count");
        assert_eq!(first_count, 64, "initial composite must shade all 64 tiles");

        // Pass 2: Mark ALL 64 tiles dirty again with ZERO optical changes -> filter MUST skip 100%!
        medium.mark_all_tiles_dirty();
        let mut enc2 = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("test_filter_pass2"),
        });
        comp.composite_dirty(
            &device,
            &queue,
            &mut enc2,
            &mut medium,
            1,
            1.0,
            LayerBlendMode::Normal,
            RenderMode::StudioPaper,
        );
        queue.submit(Some(enc2.finish()));
        let second_count = comp
            .read_last_filtered_dirty_tile_count(&device, &queue)
            .expect("read pass 2 count");
        assert_eq!(
            second_count, 0,
            "unchanged candidate dirty tiles must be filtered out completely (got {second_count})"
        );

        // Pass 3: Switching `MediumKind` updates `OpticalDescriptor`, invalidating scene fingerprint.
        medium.set_kind(MediumKind::Gouache);
        let mut enc3 = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("test_filter_pass3_optical_change"),
        });
        comp.composite_dirty(
            &device,
            &queue,
            &mut enc3,
            &mut medium,
            1,
            1.0,
            LayerBlendMode::Normal,
            RenderMode::StudioPaper,
        );
        queue.submit(Some(enc3.finish()));
        let third_count = comp
            .read_last_filtered_dirty_tile_count(&device, &queue)
            .expect("read pass 3 count");
        assert_eq!(
            third_count, 64,
            "OpticalDescriptor / MediumKind change must invalidate dirty-tile fingerprint filter"
        );
    }
}
