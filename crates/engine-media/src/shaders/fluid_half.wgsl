// Pass A: Half-resolution (32x32 per tile) shallow-water velocity & Red-Black Gauss-Seidel SOR
// pressure projection with true physical velocity (px/s), rate-independent dt advection,
// baked macro-noise + cotton fiber anisotropy tensor, zero-flux walls on unallocated tile
// boundaries, and open outer canvas boundary (zero wall bounce!).
//
// Pass 1 (`fluid_half_advect_force`) encodes dry (`z = -1024.0`) vs sealed (`z = -2048.0`) cell
// states into `.z` (exact f16 sentinels well outside clamped pressure `[-240, 240]`) and precomputes
// `evap_sink` into `.w`. Passes 2-4 (`div_rbgs_3x`, `rbgs_3x`, `project`) decode walls/dry state
// directly from `fluid_half_src` (eliminating all `mask_buf`, `fluid_full`, and `fluid_water_f32`
// reads in Passes 2-4), and `project` clears all non-wet cells back to `0u, 0u` at the end of Pass A.

@group(0) @binding(0) var<uniform> sim: SimUniforms;
@group(0) @binding(1) var<uniform> support_u: SupportUniform;

@group(0) @binding(2) var<storage, read> tile_table: array<TileEntry>;
@group(0) @binding(3) var<storage, read> active_tiles: array<u32>;
@group(0) @binding(4) var<storage, read> fluid_full_src: array<u32>;
@group(0) @binding(5) var<storage, read> fluid_half_src: array<u32>;
@group(0) @binding(6) var<storage, read_write> fluid_half_dst: array<u32>;

@group(0) @binding(7) var paper_height_tex: texture_2d<f32>;
@group(0) @binding(8) var paper_sampler: sampler;
@group(0) @binding(9) var<storage, read> fluid_water_f32_src: array<vec2<f32>>;
@group(0) @binding(10) var paper_macro_tex: texture_2d<f32>;
// Masking-fluid reserve (`R8x4` packed, ADR-0009): sealed half-cells are zero-flux walls.
@group(0) @binding(11) var<storage, read> mask_buf: array<u32>;

// Exact IEEE-754 binary16 sentinels written into `.z` between Pass 1 and Pass 5.
// Active wet cell pressure is strictly clamped to `[-240.0, 240.0]`.
const HALF_P_DRY_SENTINEL: f32 = -1024.0;
const HALF_P_SEALED_SENTINEL: f32 = -2048.0;

// Decode cell state from Pass 1-4 `fluid_half_src` `.z` sentinel:
//   0 = dry / outside canvas (Dirichlet p = 0)
//   1 = active wet
//   2 = sealed by masking fluid or unallocated neighbor tile (Neumann zero-flux wall)
fn decode_half_cell_state(z: f32) -> u32 {
    if (z <= -1536.0) {
        return 2u;
    }
    if (z <= -512.0) {
        return 0u;
    }
    return 1u;
}

// Fast local-tile-first check whether the 2x2 full-res block under half-cell `(gx, gy)` is sealed.
fn half_cell_sealed_fast(
    gx: i32,
    gy: i32,
    tile_hx0: i32,
    tile_hy0: i32,
    local_mask_slot: u32,
) -> bool {
    let half_w = i32(sim.grid_w * HALF_TILE_SIZE);
    let half_h = i32(sim.grid_h * HALF_TILE_SIZE);
    if (gx < 0 || gy < 0 || gx >= half_w || gy >= half_h) {
        return false;
    }
    let lhx = gx - tile_hx0;
    let lhy = gy - tile_hy0;
    var slot = UNALLOCATED_SLOT;
    var hx = 0u;
    var hy = 0u;
    if (lhx >= 0 && lhx < i32(HALF_TILE_SIZE) && lhy >= 0 && lhy < i32(HALF_TILE_SIZE)) {
        slot = local_mask_slot;
        hx = u32(lhx);
        hy = u32(lhy);
    } else {
        let tx = u32(gx) / HALF_TILE_SIZE;
        let ty = u32(gy) / HALF_TILE_SIZE;
        slot = tile_table[ty * sim.grid_w + tx].mask_slot;
        hx = u32(gx) % HALF_TILE_SIZE;
        hy = u32(gy) % HALF_TILE_SIZE;
    }
    if (slot == UNALLOCATED_SLOT) {
        return false;
    }
    let lx = hx * 2u;
    let ly = hy * 2u;
    // `lx` is even, so both columns of a row share one packed word.
    let w0 = mask_buf[mask_tile_word_idx(slot, lx, ly)];
    let w1 = mask_buf[mask_tile_word_idx(slot, lx, ly + 1u)];
    let avg = 0.25 * (unpack_mask_byte(w0, lx) + unpack_mask_byte(w0, lx + 1u)
        + unpack_mask_byte(w1, lx) + unpack_mask_byte(w1, lx + 1u));
    return avg >= MASK_SEAL_THRESHOLD;
}

var<workgroup> sh_ff: array<vec4<f32>, 324>;
var<workgroup> sh_h: array<f32, 324>;
var<workgroup> sh_seal: array<u32, 324>;
var<workgroup> wg_any_wet: atomic<u32>;
var<workgroup> sh_vel: array<vec2<f32>, 324>;
var<workgroup> sh_p: array<f32, 324>;
var<workgroup> sh_state: array<u32, 324>;

struct HalfCellWithState {
    cell: vec4<f32>,
    state: u32,
};

// Read half-res cell at global half-grid coordinates `(gx, gy)` with open outer boundary (`0`).
fn read_half_cell(gx: i32, gy: i32) -> vec4<f32> {
    let half_w = i32(sim.grid_w * HALF_TILE_SIZE);
    let half_h = i32(sim.grid_h * HALF_TILE_SIZE);
    if (gx < 0 || gy < 0 || gx >= half_w || gy >= half_h) {
        return vec4<f32>(0.0);
    }
    let tx = u32(gx) / HALF_TILE_SIZE;
    let ty = u32(gy) / HALF_TILE_SIZE;
    let slot = tile_table[ty * sim.grid_w + tx].fluid_half_slot;
    if (slot == UNALLOCATED_SLOT) {
        return vec4<f32>(0.0);
    }
    let hx = u32(gx) % HALF_TILE_SIZE;
    let hy = u32(gy) % HALF_TILE_SIZE;
    let idx = half_tile_u32_idx(slot, hx, hy);
    return unpack_rgba16f(vec2<u32>(fluid_half_src[idx], fluid_half_src[idx + 1u]));
}

// Fast local-tile-first half-res cell read avoiding `tile_table` lookup for interior cells.
fn read_half_cell_fast(
    gx: i32,
    gy: i32,
    tile_hx0: i32,
    tile_hy0: i32,
    local_half_slot: u32,
) -> vec4<f32> {
    let lhx = gx - tile_hx0;
    let lhy = gy - tile_hy0;
    if (lhx >= 0 && lhx < i32(HALF_TILE_SIZE) && lhy >= 0 && lhy < i32(HALF_TILE_SIZE)) {
        let idx = half_tile_u32_idx(local_half_slot, u32(lhx), u32(lhy));
        return unpack_rgba16f(vec2<u32>(fluid_half_src[idx], fluid_half_src[idx + 1u]));
    }
    return read_half_cell(gx, gy);
}

// Fast local-tile-first half-res cell + decoded state read used by Passes 2-5 (`div`, `rbgs_3x`,
// `project`). Reads ONLY `fluid_half_src` (zero `fluid_full`, `fluid_water_f32`, or `mask_buf`!).
fn read_half_cell_and_state_fast(
    gx: i32,
    gy: i32,
    tile_hx0: i32,
    tile_hy0: i32,
    local_half_slot: u32,
) -> HalfCellWithState {
    let half_w = i32(sim.grid_w * HALF_TILE_SIZE);
    let half_h = i32(sim.grid_h * HALF_TILE_SIZE);
    if (gx < 0 || gy < 0 || gx >= half_w || gy >= half_h) {
        return HalfCellWithState(vec4<f32>(0.0), 0u);
    }
    let lhx = gx - tile_hx0;
    let lhy = gy - tile_hy0;
    var slot = UNALLOCATED_SLOT;
    var hx = 0u;
    var hy = 0u;
    if (lhx >= 0 && lhx < i32(HALF_TILE_SIZE) && lhy >= 0 && lhy < i32(HALF_TILE_SIZE)) {
        slot = local_half_slot;
        hx = u32(lhx);
        hy = u32(lhy);
    } else {
        let tx = u32(gx) / HALF_TILE_SIZE;
        let ty = u32(gy) / HALF_TILE_SIZE;
        let e = tile_table[ty * sim.grid_w + tx];
        if (e.fluid_half_slot == UNALLOCATED_SLOT || e.fluid_full_slot == UNALLOCATED_SLOT) {
            return HalfCellWithState(vec4<f32>(0.0), 2u);
        }
        if ((e.flags & TILE_FLAG_ACTIVE_WET) == 0u) {
            // Allocated neighbor tile was not dispatched in Pass 1: treat as dry (or sealed if masked).
            if ((sim.drying_mode & SIM_FLAG_HAS_MASK) != 0u && e.mask_slot != UNALLOCATED_SLOT
                && half_cell_sealed_fast(gx, gy, tile_hx0, tile_hy0, UNALLOCATED_SLOT))
            {
                return HalfCellWithState(vec4<f32>(0.0), 2u);
            }
            return HalfCellWithState(vec4<f32>(0.0), 0u);
        }
        slot = e.fluid_half_slot;
        hx = u32(gx) % HALF_TILE_SIZE;
        hy = u32(gy) % HALF_TILE_SIZE;
    }
    let idx = half_tile_u32_idx(slot, hx, hy);
    let cell = unpack_rgba16f(vec2<u32>(fluid_half_src[idx], fluid_half_src[idx + 1u]));
    return HalfCellWithState(cell, decode_half_cell_state(cell.z));
}

// Average the 2x2 full-res block inside a known allocated `full_slot` using true f32 water!
fn read_full_block_avg_slot(full_slot: u32, hx: u32, hy: u32) -> vec4<f32> {
    let lx0 = hx * 2u;
    let ly0 = hy * 2u;
    let p00 = full_tile_px_idx(full_slot, lx0, ly0);
    let p10 = p00 + 1u;
    let p01 = p00 + TILE_SIZE;
    let p11 = p01 + 1u;

    let w00 = fluid_water_f32_src[p00];
    let w10 = fluid_water_f32_src[p10];
    let w01 = fluid_water_f32_src[p01];
    let w11 = fluid_water_f32_src[p11];

    let z00 = fluid_full_src[p00];
    let z10 = fluid_full_src[p10];
    let z01 = fluid_full_src[p01];
    let z11 = fluid_full_src[p11];

    let w_sum = w00 + w10 + w01 + w11;
    if (w_sum.x <= 0.0 && w_sum.y <= 0.0 && (z00 | z10 | z01 | z11) == 0u) {
        return vec4<f32>(0.0);
    }
    let zw_sum = unpack2x16float(z00) + unpack2x16float(z10) + unpack2x16float(z01) + unpack2x16float(z11);
    return 0.25 * vec4<f32>(w_sum.x, w_sum.y, zw_sum.x, zw_sum.y);
}

// Average the 2x2 full-res fluid block corresponding to global half-cell `(gx, gy)`.
fn read_full_block_avg(gx: i32, gy: i32) -> vec4<f32> {
    let half_w = i32(sim.grid_w * HALF_TILE_SIZE);
    let half_h = i32(sim.grid_h * HALF_TILE_SIZE);
    if (gx < 0 || gy < 0 || gx >= half_w || gy >= half_h) {
        return vec4<f32>(0.0);
    }
    let tx = u32(gx) / HALF_TILE_SIZE;
    let ty = u32(gy) / HALF_TILE_SIZE;
    let full_slot = tile_table[ty * sim.grid_w + tx].fluid_full_slot;
    if (full_slot == UNALLOCATED_SLOT) {
        return vec4<f32>(0.0);
    }
    let hx = u32(gx) % HALF_TILE_SIZE;
    let hy = u32(gy) % HALF_TILE_SIZE;
    return read_full_block_avg_slot(full_slot, hx, hy);
}

fn read_full_block_avg_fast(
    gx: i32,
    gy: i32,
    tile_hx0: i32,
    tile_hy0: i32,
    local_full_slot: u32,
) -> vec4<f32> {
    let lhx = gx - tile_hx0;
    let lhy = gy - tile_hy0;
    if (lhx >= 0 && lhx < i32(HALF_TILE_SIZE) && lhy >= 0 && lhy < i32(HALF_TILE_SIZE)) {
        return read_full_block_avg_slot(local_full_slot, u32(lhx), u32(lhy));
    }
    return read_full_block_avg(gx, gy);
}

fn sample_half_vel_bilinear_fast(
    pos_h: vec2<f32>,
    tile_hx0: i32,
    tile_hy0: i32,
    local_half_slot: u32,
) -> vec2<f32> {
    let p = pos_h - vec2<f32>(0.5);
    let i0 = vec2<i32>(floor(p));
    let f = fract(p);
    let v00 = read_half_cell_fast(i0.x, i0.y, tile_hx0, tile_hy0, local_half_slot).xy;
    let v10 = read_half_cell_fast(i0.x + 1, i0.y, tile_hx0, tile_hy0, local_half_slot).xy;
    let v01 = read_half_cell_fast(i0.x, i0.y + 1, tile_hx0, tile_hy0, local_half_slot).xy;
    let v11 = read_half_cell_fast(i0.x + 1, i0.y + 1, tile_hx0, tile_hy0, local_half_slot).xy;
    return mix(mix(v00, v10, f.x), mix(v01, v11, f.x), f.y);
}

@compute @workgroup_size(16, 16, 1)
fn fluid_half_advect_force(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(local_invocation_id) lid: vec3<u32>,
    @builtin(workgroup_id) wid: vec3<u32>,
) {
    let tid = lid.y * 16u + lid.x;
    if (tid == 0u) {
        atomicStore(&wg_any_wet, 0u);
    }
    workgroupBarrier();

    let has_mask = (sim.drying_mode & SIM_FLAG_HAS_MASK) != 0u;
    let drying_mode = sim.drying_mode & DRYING_MODE_MASK;
    var is_active = false;
    var tx = 0u;
    var ty = 0u;
    var tile_idx = 0u;
    var half_slot = UNALLOCATED_SLOT;
    var full_slot = UNALLOCATED_SLOT;
    var local_mask_slot = UNALLOCATED_SLOT;
    if (gid.z < sim.active_count) {
        tile_idx = active_tiles[gid.z];
        let entry = tile_table[tile_idx];
        half_slot = entry.fluid_half_slot;
        full_slot = entry.fluid_full_slot;
        if (half_slot != UNALLOCATED_SLOT && full_slot != UNALLOCATED_SLOT) {
            is_active = true;
            local_mask_slot = entry.mask_slot;
            tx = tile_idx % sim.grid_w;
            ty = tile_idx / sim.grid_w;
        }
    }

    let hx = gid.x;
    let hy = gid.y;
    let tile_hx0 = i32(tx * HALF_TILE_SIZE);
    let tile_hy0 = i32(ty * HALF_TILE_SIZE);
    let gx = tile_hx0 + i32(hx);
    let gy = tile_hy0 + i32(hy);
    let base_gx = tile_hx0 + i32(wid.x * 16u) - 1;
    let base_gy = tile_hy0 + i32(wid.y * 16u) - 1;
    let s_idx = (lid.y + 1u) * 18u + (lid.x + 1u);
    var dst_idx = 0u;
    var ff_c = vec4<f32>(0.0);

    // Precompute cooperative 68-cell border+corner halo coords for `tid < 68u` (0..63 = 4 edges, 64..67 = 4 corners).
    var h_sx = 0u;
    var h_sy = 0u;
    if (tid < 64u) {
        let side = tid >> 4u;
        let k = tid & 15u;
        if (side == 0u) {
            h_sx = 0u; h_sy = k + 1u;
        } else if (side == 1u) {
            h_sx = 17u; h_sy = k + 1u;
        } else if (side == 2u) {
            h_sx = k + 1u; h_sy = 0u;
        } else {
            h_sx = k + 1u; h_sy = 17u;
        }
    } else if (tid < 68u) {
        let c = tid - 64u;
        h_sx = select(0u, 17u, (c & 1u) != 0u);
        h_sy = select(0u, 17u, (c & 2u) != 0u);
    }
    let h_idx = h_sy * 18u + h_sx;
    let h_cx = base_gx + i32(h_sx);
    let h_cy = base_gy + i32(h_sy);

    if (is_active) {
        dst_idx = half_tile_u32_idx(half_slot, hx, hy);
        ff_c = read_full_block_avg_slot(full_slot, hx, hy);
        sh_ff[s_idx] = ff_c;
        if (ff_c.z >= 0.01 || ff_c.x >= 0.004) {
            atomicStore(&wg_any_wet, 1u);
        }
        if (tid < 64u) {
            sh_ff[h_idx] = read_full_block_avg_fast(h_cx, h_cy, tile_hx0, tile_hy0, full_slot);
        }
    }
    workgroupBarrier();

    let any_wet = atomicLoad(&wg_any_wet) != 0u;
    var cur = vec4<f32>(0.0);
    var aniso = vec2<f32>(0.0);
    if (is_active && any_wet) {
        cur = unpack_rgba16f(vec2<u32>(fluid_half_src[dst_idx], fluid_half_src[dst_idx + 1u]));
        sh_vel[s_idx] = cur.xy;
        let pxc = vec2<f32>(f32(gx) * 2.0 + 1.0, f32(gy) * 2.0 + 1.0);
        let ha = sample_paper_height_aniso_baked(pxc, support_u, paper_height_tex, paper_macro_tex, paper_sampler);
        sh_h[s_idx] = ha.x;
        aniso = ha.yz;
        if (has_mask) {
            sh_seal[s_idx] = select(0u, 1u, half_cell_sealed_fast(gx, gy, tile_hx0, tile_hy0, local_mask_slot));
        }
        if (tid < 68u) {
            sh_vel[h_idx] = read_half_cell_fast(h_cx, h_cy, tile_hx0, tile_hy0, half_slot).xy;
            if (tid < 64u) {
                let hpxc = vec2<f32>(f32(h_cx) * 2.0 + 1.0, f32(h_cy) * 2.0 + 1.0);
                sh_h[h_idx] = sample_paper_height_baked(hpxc, support_u, paper_height_tex, paper_macro_tex, paper_sampler);
                if (has_mask) {
                    sh_seal[h_idx] = select(0u, 1u, half_cell_sealed_fast(h_cx, h_cy, tile_hx0, tile_hy0, local_mask_slot));
                }
            }
        }
    }
    workgroupBarrier();

    if (!is_active) {
        return;
    }

    if (!any_wet) {
        var sentinel_z = HALF_P_DRY_SENTINEL;
        if (has_mask && local_mask_slot != UNALLOCATED_SLOT
            && half_cell_sealed_fast(gx, gy, tile_hx0, tile_hy0, local_mask_slot))
        {
            sentinel_z = HALF_P_SEALED_SENTINEL;
        }
        let packed_idle = pack_rgba16f(vec4<f32>(0.0, 0.0, sentinel_z, 0.0));
        fluid_half_dst[dst_idx] = packed_idle.x;
        fluid_half_dst[dst_idx + 1u] = packed_idle.y;
        return;
    }

    let sealed_c = (has_mask && (sh_seal[s_idx] != 0u)) || is_pinned_damp_cell(ff_c.x, ff_c.z, sim.gravity);
    if (sealed_c) {
        let packed_sealed = pack_rgba16f(vec4<f32>(0.0, 0.0, HALF_P_SEALED_SENTINEL, 0.0));
        fluid_half_dst[dst_idx] = packed_sealed.x;
        fluid_half_dst[dst_idx + 1u] = packed_sealed.y;
        return;
    }

    let free_w = ff_c.x;
    let wet_m = ff_c.z;
    let evap_e = ff_c.w;

    if (wet_m < 0.01 && free_w < 0.004) {
        let packed_dry = pack_rgba16f(vec4<f32>(0.0, 0.0, HALF_P_DRY_SENTINEL, 0.0));
        fluid_half_dst[dst_idx] = packed_dry.x;
        fluid_half_dst[dst_idx + 1u] = packed_dry.y;
        return;
    }

    let dt = clamp(sim.dt_sec, 0.0005, 0.05);

    // Rate-independent semi-Lagrangian self-advection of velocity (`cur.xy` is in full-res px/s;
    // 1 half-cell = 2 full-res px -> displacement in half-cells is `cur.xy * (0.5 * dt)`).
    // Served from 18x18 shared `sh_vel` whenever the 2x2 bilinear footprint stays within the halo!
    let back_pos = vec2<f32>(f32(gx) + 0.5, f32(gy) + 0.5) - cur.xy * (0.5 * dt);
    let bp = back_pos - vec2<f32>(0.5);
    let bi0 = vec2<i32>(floor(bp));
    let bf = fract(bp);
    let vsx = bi0.x - base_gx;
    let vsy = bi0.y - base_gy;
    var vel: vec2<f32>;
    if (vsx >= 0 && vsx <= 16 && vsy >= 0 && vsy <= 16) {
        let vr0 = u32(vsy) * 18u + u32(vsx);
        vel = mix(
            mix(sh_vel[vr0], sh_vel[vr0 + 1u], bf.x),
            mix(sh_vel[vr0 + 18u], sh_vel[vr0 + 19u], bf.x),
            bf.y,
        );
    } else {
        vel = sample_half_vel_bilinear_fast(back_pos, tile_hx0, tile_hy0, half_slot);
    }

    // Unallocated neighbor tile faces behave as zero-flux reflective walls.
    let tile_wall_r = (hx == HALF_TILE_SIZE - 1u) && (tx + 1u < sim.grid_w)
        && (tile_table[tile_idx + 1u].fluid_half_slot == UNALLOCATED_SLOT
            || tile_table[tile_idx + 1u].fluid_full_slot == UNALLOCATED_SLOT);
    let tile_wall_l = (hx == 0u) && (tx > 0u)
        && (tile_table[tile_idx - 1u].fluid_half_slot == UNALLOCATED_SLOT
            || tile_table[tile_idx - 1u].fluid_full_slot == UNALLOCATED_SLOT);
    let tile_wall_d = (hy == HALF_TILE_SIZE - 1u) && (ty + 1u < sim.grid_h)
        && (tile_table[tile_idx + sim.grid_w].fluid_half_slot == UNALLOCATED_SLOT
            || tile_table[tile_idx + sim.grid_w].fluid_full_slot == UNALLOCATED_SLOT);
    let tile_wall_u = (hy == 0u) && (ty > 0u)
        && (tile_table[tile_idx - sim.grid_w].fluid_half_slot == UNALLOCATED_SLOT
            || tile_table[tile_idx - sim.grid_w].fluid_full_slot == UNALLOCATED_SLOT);
    // Masking fluid seals half-cells exactly like unallocated tiles (ADR-0009).
    // So does damp paper beyond a pinned contact line.
    let ff_l = sh_ff[s_idx - 1u];
    let ff_r = sh_ff[s_idx + 1u];
    let ff_u = sh_ff[s_idx - 18u];
    let ff_d = sh_ff[s_idx + 18u];
    let wall_r = tile_wall_r || (has_mask && sh_seal[s_idx + 1u] != 0u) || is_pinned_damp_cell(ff_r.x, ff_r.z, sim.gravity);
    let wall_l = tile_wall_l || (has_mask && sh_seal[s_idx - 1u] != 0u) || is_pinned_damp_cell(ff_l.x, ff_l.z, sim.gravity);
    let wall_d = tile_wall_d || (has_mask && sh_seal[s_idx + 18u] != 0u) || is_pinned_damp_cell(ff_d.x, ff_d.z, sim.gravity);
    let wall_u = tile_wall_u || (has_mask && sh_seal[s_idx - 18u] != 0u) || is_pinned_damp_cell(ff_u.x, ff_u.z, sim.gravity);

    let h_c = sh_h[s_idx];
    let h_l = sh_h[s_idx - 1u];
    let h_r = sh_h[s_idx + 1u];
    let h_u = sh_h[s_idx - 18u];
    let h_d = sh_h[s_idx + 18u];

    // Strong cotton surface-tension pinning prevents sideways/uphill ballooning on tilted boards!
    let sizing = support_u.phys_params.w;
    let pin_thresh = 1.55 + 0.35 * h_c * sizing;
    let break_pin = smoothstep(pin_thresh, pin_thresh + 0.40, free_w);

    let allow_r = select(max(smoothstep(0.02, 0.14, ff_r.z), max(break_pin, clamp(sim.gravity.x, 0.0, 1.0))), 0.0, wall_r);
    let allow_l = select(max(smoothstep(0.02, 0.14, ff_l.z), max(break_pin, clamp(-sim.gravity.x, 0.0, 1.0))), 0.0, wall_l);
    let allow_d = select(max(smoothstep(0.02, 0.14, ff_d.z), max(break_pin, clamp(sim.gravity.y, 0.0, 1.0))), 0.0, wall_d);
    let allow_u = select(max(smoothstep(0.02, 0.14, ff_u.z), max(break_pin, clamp(-sim.gravity.y, 0.0, 1.0))), 0.0, wall_u);

    let grad_wx = 0.5 * ((ff_r.x - free_w) * allow_r + (free_w - ff_l.x) * allow_l);
    let grad_wy = 0.5 * ((ff_d.x - free_w) * allow_d + (free_w - ff_u.x) * allow_u);
    let water_press_force = -vec2<f32>(grad_wx, grad_wy) * (3.2 * REF_SIM_HZ * (0.4 + 0.6 * sim.backrun_strength));

    // Outward evaporative capillary suction toward high `evap_edge` perimeter (coffee-ring edge darkening!).
    let e_allow_r = select(smoothstep(0.01, 0.10, ff_r.z), 0.0, wall_r);
    let e_allow_l = select(smoothstep(0.01, 0.10, ff_l.z), 0.0, wall_l);
    let e_allow_d = select(smoothstep(0.01, 0.10, ff_d.z), 0.0, wall_d);
    let e_allow_u = select(smoothstep(0.01, 0.10, ff_u.z), 0.0, wall_u);
    let grad_ex = 0.5 * ((ff_r.w - evap_e) * e_allow_r + (evap_e - ff_l.w) * e_allow_l);
    let grad_ey = 0.5 * ((ff_d.w - evap_e) * e_allow_d + (evap_e - ff_u.w) * e_allow_u);
    let edge_suction = vec2<f32>(grad_ex, grad_ey) * (5.2 * REF_SIM_HZ * sim.edge_darkening_strength * smoothstep(0.02, 0.18, free_w));

    // Gravity / board tilt: thin damp films cling by capillary tension, puddles run organically downward!
    let grav_mobility = smoothstep(0.06, 0.28, free_w) * (1.40 - 0.55 * h_c);
    let grav_force = sim.gravity * (14.0 * REF_SIM_HZ * grav_mobility);

    // Subtle cotton paper valley slope guides heavy wet puddles into organic channels.
    let grad_h = vec2<f32>(h_r - h_l, h_d - h_u) * 0.5;
    let valley_slope = -grad_h * (0.85 * REF_SIM_HZ * smoothstep(0.05, 0.30, free_w));

    // Apply symmetric trace-preserving paper fiber anisotropy mobility tensor M = I + 0.18 * [[c2, s2], [s2, -c2]].
    // `aniso` was already fetched in the single `sample_paper_height_aniso_baked` call above!
    let net_force = water_press_force + edge_suction + grav_force + valley_slope;
    let aniso_force = vec2<f32>(
        net_force.x * (1.0 + 0.18 * aniso.x) + net_force.y * (0.18 * aniso.y),
        net_force.x * (0.18 * aniso.y) + net_force.y * (1.0 - 0.18 * aniso.x),
    );
    vel += aniso_force * dt;

    // Viscous drag: stronger in thin films and during instant-dry burst so drying settles gracefully.
    var drag = mix(6.8, 1.8, smoothstep(0.04, 0.45, free_w));
    if (drying_mode == DRYING_INSTANT_BURST) {
        drag *= 2.5;
    }
    vel *= exp(-drag * dt);

    // Enforce zero normal velocity into unallocated neighbor tile walls.
    if (wall_r && vel.x > 0.0) { vel.x = 0.0; }
    if (wall_l && vel.x < 0.0) { vel.x = 0.0; }
    if (wall_d && vel.y > 0.0) { vel.y = 0.0; }
    if (wall_u && vel.y < 0.0) { vel.y = 0.0; }

    // Clamp to physical CFL-safe speed (<= 51.0 px/s, and <= 0.85 full-res px/step).
    let max_v = min(0.85 * REF_SIM_HZ, 0.85 / dt);
    let v_len = length(vel);
    if (v_len > max_v) {
        vel *= max_v / v_len;
    }

    // Rate-independent pressure warm-start decay (exp(-9.75 / 60) ≈ 0.85).
    // Precompute `evap_sink` here while `ff_c` is hot so Pass 2 drops 201 MiB/step of full-res reads!
    let p_warm = clamp(cur.z * exp(-9.75 * dt), -240.0, 240.0);
    let evap_sink = evap_e * (0.32 * REF_SIM_HZ) * sim.edge_darkening_strength * smoothstep(0.02, 0.22, free_w);
    let packed = pack_rgba16f(vec4<f32>(vel.x, vel.y, p_warm, evap_sink));
    fluid_half_dst[dst_idx] = packed.x;
    fluid_half_dst[dst_idx + 1u] = packed.y;
}

var<workgroup> sh_jvel: array<u32, 484>;

// Fused Pass 2 (`fluid_half_div_rbgs_3x`): computes velocity divergence + evap_sink in the
// existing 22x22 halo (zero extra global loads!) and runs Sweeps 1-3 of Red-Black Gauss-Seidel SOR.
@compute @workgroup_size(16, 16, 1)
fn fluid_half_div_rbgs_3x(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(local_invocation_id) lid: vec3<u32>,
    @builtin(workgroup_id) wid: vec3<u32>,
) {
    let tid = lid.y * 16u + lid.x;
    if (tid == 0u) {
        atomicStore(&wg_any_wet, 0u);
    }
    workgroupBarrier();

    var is_active = false;
    var tx = 0u;
    var ty = 0u;
    var half_slot = UNALLOCATED_SLOT;
    var full_slot = UNALLOCATED_SLOT;
    if (gid.z < sim.active_count) {
        let tile_idx = active_tiles[gid.z];
        let entry = tile_table[tile_idx];
        half_slot = entry.fluid_half_slot;
        full_slot = entry.fluid_full_slot;
        if (half_slot != UNALLOCATED_SLOT && full_slot != UNALLOCATED_SLOT) {
            is_active = true;
            tx = tile_idx % sim.grid_w;
            ty = tile_idx / sim.grid_w;
        }
    }

    let hx = gid.x;
    let hy = gid.y;
    let tile_hx0 = i32(tx * HALF_TILE_SIZE);
    let tile_hy0 = i32(ty * HALF_TILE_SIZE);
    let base_gx = tile_hx0 + i32(wid.x * 16u) - 3;
    let base_gy = tile_hy0 + i32(wid.y * 16u) - 3;

    var cur = vec4<f32>(0.0);
    var cur_words = vec2<u32>(0u, 0u);
    var dst_idx = 0u;

    if (is_active) {
        dst_idx = half_tile_u32_idx(half_slot, hx, hy);
        cur_words = vec2<u32>(fluid_half_src[dst_idx], fluid_half_src[dst_idx + 1u]);
        cur = unpack_rgba16f(cur_words);
        let cur_state = decode_half_cell_state(cur.z);
        let s_int = (lid.y + 3u) * 22u + (lid.x + 3u);
        sh_jstate[s_int] = cur_state;
        sh_jp[s_int] = select(0.0, cur.z, cur_state == 1u);
        sh_jvel[s_int] = cur_words.x;
        sh_jrhs[s_int] = cur.w;
        if (cur_state == 1u) {
            atomicStore(&wg_any_wet, 1u);
        }

        if (tid < 228u) {
            var sx = 0u;
            var sy = 0u;
            if (tid < 66u) {
                if (tid < 22u) {
                    sy = 0u; sx = tid;
                } else if (tid < 44u) {
                    sy = 1u; sx = tid - 22u;
                } else {
                    sy = 2u; sx = tid - 44u;
                }
            } else if (tid < 132u) {
                let b = tid - 66u;
                if (b < 22u) {
                    sy = 19u; sx = b;
                } else if (b < 44u) {
                    sy = 20u; sx = b - 22u;
                } else {
                    sy = 21u; sx = b - 44u;
                }
            } else if (tid < 180u) {
                let l = tid - 132u;
                if (l < 16u) {
                    sx = 0u; sy = 3u + l;
                } else if (l < 32u) {
                    sx = 1u; sy = 3u + (l - 16u);
                } else {
                    sx = 2u; sy = 3u + (l - 32u);
                }
            } else {
                let r = tid - 180u;
                if (r < 16u) {
                    sx = 19u; sy = 3u + r;
                } else if (r < 32u) {
                    sx = 20u; sy = 3u + (r - 16u);
                } else {
                    sx = 21u; sy = 3u + (r - 32u);
                }
            }
            let h_idx = sy * 22u + sx;
            let sample = read_half_cell_and_state_fast(base_gx + i32(sx), base_gy + i32(sy), tile_hx0, tile_hy0, half_slot);
            sh_jstate[h_idx] = sample.state;
            sh_jp[h_idx] = select(0.0, sample.cell.z, sample.state == 1u);
            sh_jvel[h_idx] = pack2x16float(sample.cell.xy);
            sh_jrhs[h_idx] = sample.cell.w;
            if (sample.state == 1u && sx >= 1u && sx <= 20u && sy >= 1u && sy <= 20u) {
                atomicStore(&wg_any_wet, 1u);
            }
        }
    }
    workgroupBarrier();

    let any_wet = atomicLoad(&wg_any_wet) != 0u;

    if (is_active && any_wet) {
        for (var idx = tid; idx < 400u; idx = idx + 256u) {
            let sy = (idx / 20u) + 1u;
            let sx = (idx % 20u) + 1u;
            let s = sy * 22u + sx;
            if (sh_jstate[s] == 1u) {
                let v_c = unpack2x16float(sh_jvel[s]);
                let wall_r = sh_jstate[s + 1u] == 2u;
                let wall_l = sh_jstate[s - 1u] == 2u;
                let wall_d = sh_jstate[s + 22u] == 2u;
                let wall_u = sh_jstate[s - 22u] == 2u;
                let c_l_x = select(unpack2x16float(sh_jvel[s - 1u]).x, -v_c.x, wall_l);
                let c_r_x = select(unpack2x16float(sh_jvel[s + 1u]).x, -v_c.x, wall_r);
                let c_u_y = select(unpack2x16float(sh_jvel[s - 22u]).y, -v_c.y, wall_u);
                let c_d_y = select(unpack2x16float(sh_jvel[s + 22u]).y, -v_c.y, wall_d);
                let div_u = 0.5 * ((c_r_x - c_l_x) + (c_d_y - c_u_y));
                sh_jrhs[s] = div_u + sh_jrhs[s];
            }
        }
    }
    workgroupBarrier();

    let parity_base = u32((base_gx + base_gy) & 1);

    if (is_active && any_wet && tid < 200u) {
        let sy = (tid / 10u) + 1u;
        let rx_half = tid % 10u;
        let sx = 1u + rx_half * 2u + ((1u + sy + parity_base) & 1u);
        rbgs_update_cell(sy * 22u + sx);
    }
    workgroupBarrier();
    if (is_active && any_wet && tid < 200u) {
        let sy = (tid / 10u) + 1u;
        let rx_half = tid % 10u;
        let sx = 1u + rx_half * 2u + ((sy + parity_base) & 1u);
        rbgs_update_cell(sy * 22u + sx);
    }
    workgroupBarrier();

    if (is_active && any_wet && tid < 162u) {
        let sy = (tid / 9u) + 2u;
        let rx_half = tid % 9u;
        let sx = 2u + rx_half * 2u + ((sy + parity_base) & 1u);
        rbgs_update_cell(sy * 22u + sx);
    }
    workgroupBarrier();
    if (is_active && any_wet && tid < 162u) {
        let sy = (tid / 9u) + 2u;
        let rx_half = tid % 9u;
        let sx = 2u + rx_half * 2u + ((1u + sy + parity_base) & 1u);
        rbgs_update_cell(sy * 22u + sx);
    }
    workgroupBarrier();

    if (is_active && any_wet && tid < 128u) {
        let sy = (tid / 8u) + 3u;
        let rx_half = tid % 8u;
        let sx = 3u + rx_half * 2u + ((1u + sy + parity_base) & 1u);
        rbgs_update_cell(sy * 22u + sx);
    }
    workgroupBarrier();
    if (is_active && any_wet && tid < 128u) {
        let sy = (tid / 8u) + 3u;
        let rx_half = tid % 8u;
        let sx = 3u + rx_half * 2u + ((sy + parity_base) & 1u);
        rbgs_update_cell(sy * 22u + sx);
    }
    workgroupBarrier();

    if (!is_active) {
        return;
    }
    let s_out = (lid.y + 3u) * 22u + (lid.x + 3u);
    if (!any_wet || sh_jstate[s_out] != 1u) {
        fluid_half_dst[dst_idx] = cur_words.x;
        fluid_half_dst[dst_idx + 1u] = cur_words.y;
        return;
    }

    let p_new = sh_jp[s_out];
    let rhs_out = sh_jrhs[s_out];
    let packed = pack_rgba16f(vec4<f32>(cur.x, cur.y, p_new, rhs_out));
    fluid_half_dst[dst_idx] = packed.x;
    fluid_half_dst[dst_idx + 1u] = packed.y;
}

@compute @workgroup_size(16, 16, 1)
fn fluid_half_project(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(local_invocation_id) lid: vec3<u32>,
    @builtin(workgroup_id) wid: vec3<u32>,
) {
    let tid = lid.y * 16u + lid.x;
    if (tid == 0u) {
        atomicStore(&wg_any_wet, 0u);
    }
    workgroupBarrier();

    var is_active = false;
    var tx = 0u;
    var ty = 0u;
    var half_slot = UNALLOCATED_SLOT;
    var full_slot = UNALLOCATED_SLOT;
    if (gid.z < sim.active_count) {
        let tile_idx = active_tiles[gid.z];
        let entry = tile_table[tile_idx];
        half_slot = entry.fluid_half_slot;
        full_slot = entry.fluid_full_slot;
        if (half_slot != UNALLOCATED_SLOT && full_slot != UNALLOCATED_SLOT) {
            is_active = true;
            tx = tile_idx % sim.grid_w;
            ty = tile_idx / sim.grid_w;
        }
    }

    let hx = gid.x;
    let hy = gid.y;
    let tile_hx0 = i32(tx * HALF_TILE_SIZE);
    let tile_hy0 = i32(ty * HALF_TILE_SIZE);
    let base_gx = tile_hx0 + i32(wid.x * 16u) - 1;
    let base_gy = tile_hy0 + i32(wid.y * 16u) - 1;
    var cur = vec4<f32>(0.0);
    var cur_state = 0u;
    var dst_idx = 0u;
    let s_idx = (lid.y + 1u) * 18u + (lid.x + 1u);

    if (is_active) {
        dst_idx = half_tile_u32_idx(half_slot, hx, hy);
        cur = unpack_rgba16f(vec2<u32>(fluid_half_src[dst_idx], fluid_half_src[dst_idx + 1u]));
        cur_state = decode_half_cell_state(cur.z);
        sh_p[s_idx] = select(0.0, cur.z, cur_state == 1u);
        sh_state[s_idx] = cur_state;
        if (cur_state == 1u) {
            atomicStore(&wg_any_wet, 1u);
        }
        if (tid < 64u) {
            let side = tid >> 4u;
            let k = tid & 15u;
            var sx = 0u;
            var sy = 0u;
            if (side == 0u) {
                sx = 0u; sy = k + 1u;
            } else if (side == 1u) {
                sx = 17u; sy = k + 1u;
            } else if (side == 2u) {
                sx = k + 1u; sy = 0u;
            } else {
                sx = k + 1u; sy = 17u;
            }
            let h_idx = sy * 18u + sx;
            let nb = read_half_cell_and_state_fast(base_gx + i32(sx), base_gy + i32(sy), tile_hx0, tile_hy0, half_slot);
            sh_p[h_idx] = select(0.0, nb.cell.z, nb.state == 1u);
            sh_state[h_idx] = nb.state;
        }
    }
    workgroupBarrier();

    if (!is_active) {
        return;
    }

    let any_wet = atomicLoad(&wg_any_wet) != 0u;
    if (!any_wet || cur_state != 1u) {
        fluid_half_dst[dst_idx] = 0u;
        fluid_half_dst[dst_idx + 1u] = 0u;
        return;
    }

    let wall_r = sh_state[s_idx + 1u] == 2u;
    let wall_l = sh_state[s_idx - 1u] == 2u;
    let wall_d = sh_state[s_idx + 18u] == 2u;
    let wall_u = sh_state[s_idx - 18u] == 2u;

    let p_l = select(sh_p[s_idx - 1u], cur.z, wall_l);
    let p_r = select(sh_p[s_idx + 1u], cur.z, wall_r);
    let p_u = select(sh_p[s_idx - 18u], cur.z, wall_u);
    let p_d = select(sh_p[s_idx + 18u], cur.z, wall_d);

    var vel = cur.xy - 0.5 * vec2<f32>(p_r - p_l, p_d - p_u);
    if (wall_r && vel.x > 0.0) { vel.x = 0.0; }
    if (wall_l && vel.x < 0.0) { vel.x = 0.0; }
    if (wall_d && vel.y > 0.0) { vel.y = 0.0; }
    if (wall_u && vel.y < 0.0) { vel.y = 0.0; }

    let dt = clamp(sim.dt_sec, 0.0005, 0.05);
    let max_v = min(0.85 * REF_SIM_HZ, 0.85 / dt);
    let v_len = length(vel);
    if (v_len > max_v) {
        vel *= max_v / v_len;
    }

    let packed = pack_rgba16f(vec4<f32>(vel.x, vel.y, cur.z, cur.w));
    fluid_half_dst[dst_idx] = packed.x;
    fluid_half_dst[dst_idx + 1u] = packed.y;
}

// 3-sweep fused shared-memory Red-Black Gauss-Seidel SOR (`omega = 1.35`) pressure solver
// (`@workgroup_size(16, 16, 1)` = 2x2 workgroups/tile).
// Uses `22x22` workgroup memory (5.8 KB) with direct half-index red/black updates (~100% SIMD
// occupancy, single iteration per color) and exact Neumann walls (`state == 2`) + Dirichlet
// (`p = 0`) decoded directly from `fluid_half_src` (zero `fluid_full` / `mask_buf` reads!).
var<workgroup> sh_jp: array<f32, 484>;
var<workgroup> sh_jrhs: array<f32, 484>;
// 0 = dry/outside canvas (Dirichlet p=0), 1 = active wet, 2 = unallocated/sealed wall (Neumann).
var<workgroup> sh_jstate: array<u32, 484>;

fn rbgs_update_cell(s: u32) {
    if (sh_jstate[s] != 1u) {
        sh_jp[s] = 0.0;
        return;
    }
    let m_l = select(0.0, 1.0, sh_jstate[s - 1u] != 2u);
    let m_r = select(0.0, 1.0, sh_jstate[s + 1u] != 2u);
    let m_u = select(0.0, 1.0, sh_jstate[s - 22u] != 2u);
    let m_d = select(0.0, 1.0, sh_jstate[s + 22u] != 2u);
    let sum_p = m_l * sh_jp[s - 1u] + m_r * sh_jp[s + 1u] + m_u * sh_jp[s - 22u] + m_d * sh_jp[s + 22u];
    let cnt = m_l + m_r + m_u + m_d;
    if (cnt > 0.5) {
        let p_gs = (sum_p - sh_jrhs[s]) / cnt;
        sh_jp[s] = clamp(mix(sh_jp[s], p_gs, 1.35), -240.0, 240.0);
    }
}

@compute @workgroup_size(16, 16, 1)
fn fluid_half_rbgs_3x(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(local_invocation_id) lid: vec3<u32>,
    @builtin(workgroup_id) wid: vec3<u32>,
) {
    let tid = lid.y * 16u + lid.x;
    if (tid == 0u) {
        atomicStore(&wg_any_wet, 0u);
    }
    workgroupBarrier();

    var is_active = false;
    var tx = 0u;
    var ty = 0u;
    var half_slot = UNALLOCATED_SLOT;
    var full_slot = UNALLOCATED_SLOT;
    if (gid.z < sim.active_count) {
        let tile_idx = active_tiles[gid.z];
        let entry = tile_table[tile_idx];
        half_slot = entry.fluid_half_slot;
        full_slot = entry.fluid_full_slot;
        if (half_slot != UNALLOCATED_SLOT && full_slot != UNALLOCATED_SLOT) {
            is_active = true;
            tx = tile_idx % sim.grid_w;
            ty = tile_idx / sim.grid_w;
        }
    }

    let hx = gid.x;
    let hy = gid.y;
    let tile_hx0 = i32(tx * HALF_TILE_SIZE);
    let tile_hy0 = i32(ty * HALF_TILE_SIZE);
    let base_gx = tile_hx0 + i32(wid.x * 16u) - 3;
    let base_gy = tile_hy0 + i32(wid.y * 16u) - 3;

    var cur = vec4<f32>(0.0);
    var cur_words = vec2<u32>(0u, 0u);
    var dst_idx = 0u;

    if (is_active) {
        dst_idx = half_tile_u32_idx(half_slot, hx, hy);
        cur_words = vec2<u32>(fluid_half_src[dst_idx], fluid_half_src[dst_idx + 1u]);
        cur = unpack_rgba16f(cur_words);
        let cur_state = decode_half_cell_state(cur.z);
        let s_int = (lid.y + 3u) * 22u + (lid.x + 3u);
        sh_jstate[s_int] = cur_state;
        sh_jp[s_int] = select(0.0, cur.z, cur_state == 1u);
        sh_jrhs[s_int] = cur.w;
        if (cur_state == 1u) {
            atomicStore(&wg_any_wet, 1u);
        }

        // Single-pass cooperative load of the 228 border cells (3-cell halo around 16x16 interior):
        // eliminates 256 redundant interior global reads and integer div/mod-by-22!
        if (tid < 228u) {
            var sx = 0u;
            var sy = 0u;
            if (tid < 66u) {
                if (tid < 22u) {
                    sy = 0u; sx = tid;
                } else if (tid < 44u) {
                    sy = 1u; sx = tid - 22u;
                } else {
                    sy = 2u; sx = tid - 44u;
                }
            } else if (tid < 132u) {
                let b = tid - 66u;
                if (b < 22u) {
                    sy = 19u; sx = b;
                } else if (b < 44u) {
                    sy = 20u; sx = b - 22u;
                } else {
                    sy = 21u; sx = b - 44u;
                }
            } else if (tid < 180u) {
                let l = tid - 132u;
                if (l < 16u) {
                    sx = 0u; sy = 3u + l;
                } else if (l < 32u) {
                    sx = 1u; sy = 3u + (l - 16u);
                } else {
                    sx = 2u; sy = 3u + (l - 32u);
                }
            } else {
                let r = tid - 180u;
                if (r < 16u) {
                    sx = 19u; sy = 3u + r;
                } else if (r < 32u) {
                    sx = 20u; sy = 3u + (r - 16u);
                } else {
                    sx = 21u; sy = 3u + (r - 32u);
                }
            }
            let h_idx = sy * 22u + sx;
            let sample = read_half_cell_and_state_fast(base_gx + i32(sx), base_gy + i32(sy), tile_hx0, tile_hy0, half_slot);
            sh_jstate[h_idx] = sample.state;
            sh_jp[h_idx] = select(0.0, sample.cell.z, sample.state == 1u);
            sh_jrhs[h_idx] = sample.cell.w;
            if (sample.state == 1u && sx >= 1u && sx <= 20u && sy >= 1u && sy <= 20u) {
                atomicStore(&wg_any_wet, 1u);
            }
        }
    }
    workgroupBarrier();

    let any_wet = atomicLoad(&wg_any_wet) != 0u;
    let parity_base = u32((base_gx + base_gy) & 1);

    // Sweep 1: 20x20 interior (1..=20) — 200 red then 200 black via direct half-index mapping.
    if (is_active && any_wet && tid < 200u) {
        let sy = (tid / 10u) + 1u;
        let rx_half = tid % 10u;
        let sx = 1u + rx_half * 2u + ((1u + sy + parity_base) & 1u);
        rbgs_update_cell(sy * 22u + sx);
    }
    workgroupBarrier();
    if (is_active && any_wet && tid < 200u) {
        let sy = (tid / 10u) + 1u;
        let rx_half = tid % 10u;
        let sx = 1u + rx_half * 2u + ((sy + parity_base) & 1u);
        rbgs_update_cell(sy * 22u + sx);
    }
    workgroupBarrier();

    // Sweep 2: 18x18 interior (2..=19) — 162 red then 162 black via direct half-index mapping.
    if (is_active && any_wet && tid < 162u) {
        let sy = (tid / 9u) + 2u;
        let rx_half = tid % 9u;
        let sx = 2u + rx_half * 2u + ((sy + parity_base) & 1u);
        rbgs_update_cell(sy * 22u + sx);
    }
    workgroupBarrier();
    if (is_active && any_wet && tid < 162u) {
        let sy = (tid / 9u) + 2u;
        let rx_half = tid % 9u;
        let sx = 2u + rx_half * 2u + ((1u + sy + parity_base) & 1u);
        rbgs_update_cell(sy * 22u + sx);
    }
    workgroupBarrier();

    // Sweep 3: 16x16 output interior (3..=18) — 128 red then 128 black (100% SIMD active!).
    if (is_active && any_wet && tid < 128u) {
        let sy = (tid / 8u) + 3u;
        let rx_half = tid % 8u;
        let sx = 3u + rx_half * 2u + ((1u + sy + parity_base) & 1u);
        rbgs_update_cell(sy * 22u + sx);
    }
    workgroupBarrier();
    if (is_active && any_wet && tid < 128u) {
        let sy = (tid / 8u) + 3u;
        let rx_half = tid % 8u;
        let sx = 3u + rx_half * 2u + ((sy + parity_base) & 1u);
        rbgs_update_cell(sy * 22u + sx);
    }
    workgroupBarrier();

    if (!is_active) {
        return;
    }
    let s_out = (lid.y + 3u) * 22u + (lid.x + 3u);
    if (!any_wet || sh_jstate[s_out] != 1u) {
        // Preserve exact dry/sealed sentinel words for rbgs #2 & project.
        fluid_half_dst[dst_idx] = cur_words.x;
        fluid_half_dst[dst_idx + 1u] = cur_words.y;
        return;
    }

    let p_new = sh_jp[s_out];
    let packed = pack_rgba16f(vec4<f32>(cur.x, cur.y, p_new, cur.w));
    fluid_half_dst[dst_idx] = packed.x;
    fluid_half_dst[dst_idx + 1u] = packed.y;
}
