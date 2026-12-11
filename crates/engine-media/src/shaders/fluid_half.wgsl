// Pass A: Half-resolution (32x32 per tile) shallow-water velocity & Jacobi pressure projection.
// Confined to wet regions with paper-fiber pinning, gravity tilt, evaporative edge suction
// (divergence sink), and open outer canvas boundary (zero wall bounce!).

@group(0) @binding(0) var<uniform> sim: SimUniforms;
@group(0) @binding(1) var<uniform> support_u: SupportUniform;

@group(0) @binding(2) var<storage, read> tile_table: array<TileEntry>;
@group(0) @binding(3) var<storage, read> active_tiles: array<u32>;
@group(0) @binding(4) var<storage, read> fluid_full_src: array<u32>;
@group(0) @binding(5) var<storage, read> fluid_half_src: array<u32>;
@group(0) @binding(6) var<storage, read_write> fluid_half_dst: array<u32>;

@group(0) @binding(7) var paper_height_tex: texture_2d<f32>;
@group(0) @binding(8) var paper_aux_tex: texture_2d<f32>;
@group(0) @binding(9) var paper_sampler: sampler;

var<workgroup> sh_ff: array<vec4<f32>, 100>;
var<workgroup> sh_h: array<f32, 100>;
var<workgroup> wg_any_wet: atomic<u32>;
var<workgroup> sh_vel: array<vec2<f32>, 100>;
var<workgroup> sh_p: array<f32, 100>;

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

// Average the 2x2 full-res fluid_full block directly inside a known allocated `full_slot`.
// Includes a zero-word fast path so completely dry 2x2 blocks skip all 4 f16 unpacks.
fn read_full_block_avg_slot(full_slot: u32, hx: u32, hy: u32) -> vec4<f32> {
    let lx0 = hx * 2u;
    let ly0 = hy * 2u;
    let i00 = full_tile_u32_idx(full_slot, lx0, ly0);
    let i10 = i00 + 2u;
    let i01 = i00 + TILE_SIZE * 2u;
    let i11 = i01 + 2u;
    let w00x = fluid_full_src[i00];
    let w00y = fluid_full_src[i00 + 1u];
    let w10x = fluid_full_src[i10];
    let w10y = fluid_full_src[i10 + 1u];
    let w01x = fluid_full_src[i01];
    let w01y = fluid_full_src[i01 + 1u];
    let w11x = fluid_full_src[i11];
    let w11y = fluid_full_src[i11 + 1u];
    if ((w00x | w00y | w10x | w10y | w01x | w01y | w11x | w11y) == 0u) {
        return vec4<f32>(0.0);
    }
    let v00 = unpack_rgba16f(vec2<u32>(w00x, w00y));
    let v10 = unpack_rgba16f(vec2<u32>(w10x, w10y));
    let v01 = unpack_rgba16f(vec2<u32>(w01x, w01y));
    let v11 = unpack_rgba16f(vec2<u32>(w11x, w11y));
    return 0.25 * (v00 + v10 + v01 + v11);
}

// Average the 2x2 full-res fluid_full block corresponding to global half-cell `(gx, gy)`.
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

@compute @workgroup_size(8, 8, 1)
fn fluid_half_advect_force(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(local_invocation_id) lid: vec3<u32>,
    @builtin(workgroup_id) wid: vec3<u32>,
) {
    if (lid.x == 0u && lid.y == 0u) {
        atomicStore(&wg_any_wet, 0u);
    }
    workgroupBarrier();

    let tid = lid.y * 8u + lid.x;
    var is_active = false;
    var tx = 0u;
    var ty = 0u;
    var half_slot = UNALLOCATED_SLOT;
    var full_slot = UNALLOCATED_SLOT;
    if (gid.z < sim.active_count) {
        let tile_idx = active_tiles[gid.z];
        half_slot = tile_table[tile_idx].fluid_half_slot;
        full_slot = tile_table[tile_idx].fluid_full_slot;
        if (half_slot != UNALLOCATED_SLOT && full_slot != UNALLOCATED_SLOT) {
            is_active = true;
            tx = tile_idx % sim.grid_w;
            ty = tile_idx / sim.grid_w;
        }
    }

    let tile_hx0 = i32(tx * HALF_TILE_SIZE);
    let tile_hy0 = i32(ty * HALF_TILE_SIZE);
    let base_gx = tile_hx0 + i32(wid.x * 8u) - 1;
    let base_gy = tile_hy0 + i32(wid.y * 8u) - 1;

    if (is_active) {
        // Cooperatively populate 10x10 `sh_ff` (interior + 1-cell halo).
        for (var idx = tid; idx < 100u; idx += 64u) {
            let sx = idx % 10u;
            let sy = idx / 10u;
            let v = read_full_block_avg_fast(base_gx + i32(sx), base_gy + i32(sy), tile_hx0, tile_hy0, full_slot);
            sh_ff[idx] = v;
            if (sx >= 1u && sx <= 8u && sy >= 1u && sy <= 8u) {
                if (v.z >= 0.01 || v.x >= 0.004) {
                    atomicStore(&wg_any_wet, 1u);
                }
            }
        }
    }
    workgroupBarrier();

    let any_wet = atomicLoad(&wg_any_wet) != 0u;
    if (is_active && any_wet) {
        // Cooperatively populate 10x10 height-only `sh_h` (skipping unused 4 corners & aux_tex!).
        for (var idx = tid; idx < 100u; idx += 64u) {
            let sx = idx % 10u;
            let sy = idx / 10u;
            let is_corner = (sx == 0u || sx == 9u) && (sy == 0u || sy == 9u);
            if (!is_corner) {
                let cx = base_gx + i32(sx);
                let cy = base_gy + i32(sy);
                let pxc = vec2<f32>(f32(cx) * 2.0 + 1.0, f32(cy) * 2.0 + 1.0);
                sh_h[idx] = sample_paper_height(pxc, support_u, sim.paper_seed, paper_height_tex, paper_sampler);
            }
        }
    }
    workgroupBarrier();

    if (!is_active) {
        return;
    }

    let hx = gid.x;
    let hy = gid.y;
    let dst_idx = half_tile_u32_idx(half_slot, hx, hy);

    if (!any_wet) {
        fluid_half_dst[dst_idx] = 0u;
        fluid_half_dst[dst_idx + 1u] = 0u;
        return;
    }

    let s_idx = (lid.y + 1u) * 10u + (lid.x + 1u);
    let ff_c = sh_ff[s_idx];
    let free_w = ff_c.x;
    let wet_m = ff_c.z;
    let evap_e = ff_c.w;

    if (wet_m < 0.01 && free_w < 0.004) {
        fluid_half_dst[dst_idx] = 0u;
        fluid_half_dst[dst_idx + 1u] = 0u;
        return;
    }

    let gx = tile_hx0 + i32(hx);
    let gy = tile_hy0 + i32(hy);
    let cur = unpack_rgba16f(vec2<u32>(fluid_half_src[dst_idx], fluid_half_src[dst_idx + 1u]));
    let dt = clamp(sim.dt_sec, 0.002, 0.05);

    // Semi-Lagrangian self-advection of velocity (in half-cell units: 0.5 * full-res vel).
    let back_pos = vec2<f32>(f32(gx) + 0.5, f32(gy) + 0.5) - cur.xy * 0.5;
    var vel = sample_half_vel_bilinear_fast(back_pos, tile_hx0, tile_hy0, half_slot);

    // Neighbor water heights & wet masks from workgroup cache.
    let ff_l = sh_ff[s_idx - 1u];
    let ff_r = sh_ff[s_idx + 1u];
    let ff_u = sh_ff[s_idx - 10u];
    let ff_d = sh_ff[s_idx + 10u];

    let h_c = sh_h[s_idx];
    let h_l = sh_h[s_idx - 1u];
    let h_r = sh_h[s_idx + 1u];
    let h_u = sh_h[s_idx - 10u];
    let h_d = sh_h[s_idx + 10u];

    // Strong cotton surface-tension pinning prevents sideways/uphill ballooning on tilted boards!
    let sizing = support_u.phys_params.w;
    let pin_thresh = 1.55 + 0.35 * h_c * sizing;
    let break_pin = smoothstep(pin_thresh, pin_thresh + 0.40, free_w);

    let allow_r = max(smoothstep(0.02, 0.14, ff_r.z), max(break_pin, clamp(sim.gravity.x, 0.0, 1.0)));
    let allow_l = max(smoothstep(0.02, 0.14, ff_l.z), max(break_pin, clamp(-sim.gravity.x, 0.0, 1.0)));
    let allow_d = max(smoothstep(0.02, 0.14, ff_d.z), max(break_pin, clamp(sim.gravity.y, 0.0, 1.0)));
    let allow_u = max(smoothstep(0.02, 0.14, ff_u.z), max(break_pin, clamp(-sim.gravity.y, 0.0, 1.0)));

    let grad_wx = 0.5 * ((ff_r.x - free_w) * allow_r + (free_w - ff_l.x) * allow_l);
    let grad_wy = 0.5 * ((ff_d.x - free_w) * allow_d + (free_w - ff_u.x) * allow_u);
    let water_press_force = -vec2<f32>(grad_wx, grad_wy) * (3.2 * (0.4 + 0.6 * sim.backrun_strength));

    // Outward evaporative capillary suction toward high `evap_edge` perimeter (coffee-ring edge darkening!).
    let grad_ex = 0.5 * ((ff_r.w - evap_e) * smoothstep(0.01, 0.10, ff_r.z) + (evap_e - ff_l.w) * smoothstep(0.01, 0.10, ff_l.z));
    let grad_ey = 0.5 * ((ff_d.w - evap_e) * smoothstep(0.01, 0.10, ff_d.z) + (evap_e - ff_u.w) * smoothstep(0.01, 0.10, ff_u.z));
    let edge_suction = vec2<f32>(grad_ex, grad_ey) * (5.2 * sim.edge_darkening_strength * smoothstep(0.02, 0.18, free_w));

    // Gravity / board tilt: thin damp films cling by capillary tension, puddles run organically downward!
    let grav_mobility = smoothstep(0.06, 0.28, free_w) * (1.40 - 0.55 * h_c);
    let grav_force = sim.gravity * (14.0 * grav_mobility);

    // Subtle cotton paper valley slope guides heavy wet puddles into organic channels.
    let grad_h = vec2<f32>(h_r - h_l, h_d - h_u) * 0.5;
    let valley_slope = -grad_h * (0.85 * smoothstep(0.05, 0.30, free_w));

    vel += (water_press_force + edge_suction + grav_force + valley_slope) * dt;

    // Viscous drag: stronger in thin films and during instant-dry burst so drying settles gracefully.
    var drag = mix(6.8, 1.8, smoothstep(0.04, 0.45, free_w));
    if (sim.drying_mode == DRYING_INSTANT_BURST) {
        drag *= 2.5;
    }
    vel *= exp(-drag * dt);

    // Clamp to CFL-safe speed (<= 0.85 full-res px/step).
    let max_v = 0.85;
    let v_len = length(vel);
    if (v_len > max_v) {
        vel *= max_v / v_len;
    }

    let packed = pack_rgba16f(vec4<f32>(vel.x, vel.y, cur.z * 0.85, 0.0));
    fluid_half_dst[dst_idx] = packed.x;
    fluid_half_dst[dst_idx + 1u] = packed.y;
}

@compute @workgroup_size(8, 8, 1)
fn fluid_half_divergence(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(local_invocation_id) lid: vec3<u32>,
) {
    var is_active = false;
    var tx = 0u;
    var ty = 0u;
    var half_slot = UNALLOCATED_SLOT;
    var full_slot = UNALLOCATED_SLOT;
    if (gid.z < sim.active_count) {
        let tile_idx = active_tiles[gid.z];
        half_slot = tile_table[tile_idx].fluid_half_slot;
        full_slot = tile_table[tile_idx].fluid_full_slot;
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
    let gx = tile_hx0 + i32(hx);
    let gy = tile_hy0 + i32(hy);
    var cur = vec4<f32>(0.0);
    var dst_idx = 0u;
    let s_idx = (lid.y + 1u) * 10u + (lid.x + 1u);

    if (is_active) {
        dst_idx = half_tile_u32_idx(half_slot, hx, hy);
        cur = unpack_rgba16f(vec2<u32>(fluid_half_src[dst_idx], fluid_half_src[dst_idx + 1u]));
        sh_vel[s_idx] = cur.xy;
        if (lid.x == 0u) {
            sh_vel[s_idx - 1u] = read_half_cell_fast(gx - 1, gy, tile_hx0, tile_hy0, half_slot).xy;
        }
        if (lid.x == 7u) {
            sh_vel[s_idx + 1u] = read_half_cell_fast(gx + 1, gy, tile_hx0, tile_hy0, half_slot).xy;
        }
        if (lid.y == 0u) {
            sh_vel[s_idx - 10u] = read_half_cell_fast(gx, gy - 1, tile_hx0, tile_hy0, half_slot).xy;
        }
        if (lid.y == 7u) {
            sh_vel[s_idx + 10u] = read_half_cell_fast(gx, gy + 1, tile_hx0, tile_hy0, half_slot).xy;
        }
    }
    workgroupBarrier();

    if (!is_active) {
        return;
    }

    let ff_c = read_full_block_avg_slot(full_slot, hx, hy);
    if (ff_c.z < 0.01 && ff_c.x < 0.004) {
        fluid_half_dst[dst_idx] = 0u;
        fluid_half_dst[dst_idx + 1u] = 0u;
        return;
    }

    let c_l = sh_vel[s_idx - 1u];
    let c_r = sh_vel[s_idx + 1u];
    let c_u = sh_vel[s_idx - 10u];
    let c_d = sh_vel[s_idx + 10u];

    // Standard velocity divergence + physical evaporative perimeter sink (Deegan coffee-ring flow).
    let div_u = 0.5 * ((c_r.x - c_l.x) + (c_d.y - c_u.y));
    let evap_sink = ff_c.w * 0.32 * sim.edge_darkening_strength * smoothstep(0.02, 0.22, ff_c.x);
    let rhs = div_u + evap_sink;

    let packed = pack_rgba16f(vec4<f32>(cur.x, cur.y, cur.z, rhs));
    fluid_half_dst[dst_idx] = packed.x;
    fluid_half_dst[dst_idx + 1u] = packed.y;
}

@compute @workgroup_size(8, 8, 1)
fn fluid_half_jacobi(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(local_invocation_id) lid: vec3<u32>,
) {
    var is_active = false;
    var tx = 0u;
    var ty = 0u;
    var half_slot = UNALLOCATED_SLOT;
    var full_slot = UNALLOCATED_SLOT;
    if (gid.z < sim.active_count) {
        let tile_idx = active_tiles[gid.z];
        half_slot = tile_table[tile_idx].fluid_half_slot;
        full_slot = tile_table[tile_idx].fluid_full_slot;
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
    let gx = tile_hx0 + i32(hx);
    let gy = tile_hy0 + i32(hy);
    var cur = vec4<f32>(0.0);
    var dst_idx = 0u;
    let s_idx = (lid.y + 1u) * 10u + (lid.x + 1u);

    if (is_active) {
        dst_idx = half_tile_u32_idx(half_slot, hx, hy);
        cur = unpack_rgba16f(vec2<u32>(fluid_half_src[dst_idx], fluid_half_src[dst_idx + 1u]));
        sh_p[s_idx] = cur.z;
        if (lid.x == 0u) {
            sh_p[s_idx - 1u] = read_half_cell_fast(gx - 1, gy, tile_hx0, tile_hy0, half_slot).z;
        }
        if (lid.x == 7u) {
            sh_p[s_idx + 1u] = read_half_cell_fast(gx + 1, gy, tile_hx0, tile_hy0, half_slot).z;
        }
        if (lid.y == 0u) {
            sh_p[s_idx - 10u] = read_half_cell_fast(gx, gy - 1, tile_hx0, tile_hy0, half_slot).z;
        }
        if (lid.y == 7u) {
            sh_p[s_idx + 10u] = read_half_cell_fast(gx, gy + 1, tile_hx0, tile_hy0, half_slot).z;
        }
    }
    workgroupBarrier();

    if (!is_active) {
        return;
    }

    let ff_c = read_full_block_avg_slot(full_slot, hx, hy);
    if (ff_c.z < 0.01 && ff_c.x < 0.004) {
        fluid_half_dst[dst_idx] = 0u;
        fluid_half_dst[dst_idx + 1u] = 0u;
        return;
    }

    // Open outer boundary & dry exterior have p = 0 (free-surface Dirichlet condition).
    let p_l = sh_p[s_idx - 1u];
    let p_r = sh_p[s_idx + 1u];
    let p_u = sh_p[s_idx - 10u];
    let p_d = sh_p[s_idx + 10u];
    let p_new = clamp(0.25 * (p_l + p_r + p_u + p_d - cur.w), -4.0, 4.0);

    let packed = pack_rgba16f(vec4<f32>(cur.x, cur.y, p_new, cur.w));
    fluid_half_dst[dst_idx] = packed.x;
    fluid_half_dst[dst_idx + 1u] = packed.y;
}

@compute @workgroup_size(8, 8, 1)
fn fluid_half_project(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(local_invocation_id) lid: vec3<u32>,
) {
    var is_active = false;
    var tx = 0u;
    var ty = 0u;
    var half_slot = UNALLOCATED_SLOT;
    var full_slot = UNALLOCATED_SLOT;
    if (gid.z < sim.active_count) {
        let tile_idx = active_tiles[gid.z];
        half_slot = tile_table[tile_idx].fluid_half_slot;
        full_slot = tile_table[tile_idx].fluid_full_slot;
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
    let gx = tile_hx0 + i32(hx);
    let gy = tile_hy0 + i32(hy);
    var cur = vec4<f32>(0.0);
    var dst_idx = 0u;
    let s_idx = (lid.y + 1u) * 10u + (lid.x + 1u);

    if (is_active) {
        dst_idx = half_tile_u32_idx(half_slot, hx, hy);
        cur = unpack_rgba16f(vec2<u32>(fluid_half_src[dst_idx], fluid_half_src[dst_idx + 1u]));
        sh_p[s_idx] = cur.z;
        if (lid.x == 0u) {
            sh_p[s_idx - 1u] = read_half_cell_fast(gx - 1, gy, tile_hx0, tile_hy0, half_slot).z;
        }
        if (lid.x == 7u) {
            sh_p[s_idx + 1u] = read_half_cell_fast(gx + 1, gy, tile_hx0, tile_hy0, half_slot).z;
        }
        if (lid.y == 0u) {
            sh_p[s_idx - 10u] = read_half_cell_fast(gx, gy - 1, tile_hx0, tile_hy0, half_slot).z;
        }
        if (lid.y == 7u) {
            sh_p[s_idx + 10u] = read_half_cell_fast(gx, gy + 1, tile_hx0, tile_hy0, half_slot).z;
        }
    }
    workgroupBarrier();

    if (!is_active) {
        return;
    }

    let ff_c = read_full_block_avg_slot(full_slot, hx, hy);
    if (ff_c.z < 0.01 && ff_c.x < 0.004) {
        fluid_half_dst[dst_idx] = 0u;
        fluid_half_dst[dst_idx + 1u] = 0u;
        return;
    }

    let p_l = sh_p[s_idx - 1u];
    let p_r = sh_p[s_idx + 1u];
    let p_u = sh_p[s_idx - 10u];
    let p_d = sh_p[s_idx + 10u];

    var vel = cur.xy - 0.5 * vec2<f32>(p_r - p_l, p_d - p_u);
    let max_v = 0.85;
    let v_len = length(vel);
    if (v_len > max_v) {
        vel *= max_v / v_len;
    }

    let packed = pack_rgba16f(vec4<f32>(vel.x, vel.y, cur.z, cur.w));
    fluid_half_dst[dst_idx] = packed.x;
    fluid_half_dst[dst_idx + 1u] = packed.y;
}

// 3x-fused shared-memory Jacobi pressure solver (`@workgroup_size(16, 16, 1)` = 2x2 workgroups/tile).
// Executes 3 exact 5-point Dirichlet Jacobi iterations in `22x22` workgroup memory (7.7 KB) per dispatch,
// reducing 6 global Jacobi dispatches + barriers down to 2 dispatches (3x less global memory traffic!).
var<workgroup> sh_jp0: array<f32, 484>;
var<workgroup> sh_jp1: array<f32, 484>;
var<workgroup> sh_jrhs: array<f32, 484>;
var<workgroup> sh_jwet: array<u32, 484>;

fn is_half_cell_wet_fast(
    gx: i32,
    gy: i32,
    tile_hx0: i32,
    tile_hy0: i32,
    local_full_slot: u32,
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
        slot = local_full_slot;
        hx = u32(lhx);
        hy = u32(lhy);
    } else {
        let tx = u32(gx) / HALF_TILE_SIZE;
        let ty = u32(gy) / HALF_TILE_SIZE;
        slot = tile_table[ty * sim.grid_w + tx].fluid_full_slot;
        hx = u32(gx) % HALF_TILE_SIZE;
        hy = u32(gy) % HALF_TILE_SIZE;
    }
    if (slot == UNALLOCATED_SLOT) {
        return false;
    }
    let ff = read_full_block_avg_slot(slot, hx, hy);
    return ff.z >= 0.01 || ff.x >= 0.004;
}

@compute @workgroup_size(16, 16, 1)
fn fluid_half_jacobi_3x(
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
        half_slot = tile_table[tile_idx].fluid_half_slot;
        full_slot = tile_table[tile_idx].fluid_full_slot;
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
    var dst_idx = 0u;

    if (is_active) {
        dst_idx = half_tile_u32_idx(half_slot, hx, hy);
        cur = unpack_rgba16f(vec2<u32>(fluid_half_src[dst_idx], fluid_half_src[dst_idx + 1u]));

        for (var idx = tid; idx < 484u; idx += 256u) {
            let sx = idx % 22u;
            let sy = idx / 22u;
            let gx = base_gx + i32(sx);
            let gy = base_gy + i32(sy);
            let cell = read_half_cell_fast(gx, gy, tile_hx0, tile_hy0, half_slot);
            sh_jp0[idx] = cell.z;
            sh_jrhs[idx] = cell.w;
            if (sx >= 1u && sx <= 20u && sy >= 1u && sy <= 20u) {
                let wet = is_half_cell_wet_fast(gx, gy, tile_hx0, tile_hy0, full_slot);
                sh_jwet[idx] = select(0u, 1u, wet);
                if (wet) {
                    atomicStore(&wg_any_wet, 1u);
                }
            } else {
                sh_jwet[idx] = 0u;
            }
        }
    }
    workgroupBarrier();

    let any_wet = atomicLoad(&wg_any_wet) != 0u;

    // Iteration 1: 20x20 interior (1..=20) sh_jp0 -> sh_jp1.
    if (is_active && any_wet) {
        for (var k = tid; k < 400u; k += 256u) {
            let sx = (k % 20u) + 1u;
            let sy = (k / 20u) + 1u;
            let s = sy * 22u + sx;
            if (sh_jwet[s] != 0u) {
                let sum = sh_jp0[s - 1u] + sh_jp0[s + 1u] + sh_jp0[s - 22u] + sh_jp0[s + 22u];
                sh_jp1[s] = clamp(0.25 * (sum - sh_jrhs[s]), -4.0, 4.0);
            } else {
                sh_jp1[s] = 0.0;
            }
        }
    }
    workgroupBarrier();

    // Iteration 2: 18x18 interior (2..=19) sh_jp1 -> sh_jp0.
    if (is_active && any_wet) {
        for (var k = tid; k < 324u; k += 256u) {
            let sx = (k % 18u) + 2u;
            let sy = (k / 18u) + 2u;
            let s = sy * 22u + sx;
            if (sh_jwet[s] != 0u) {
                let sum = sh_jp1[s - 1u] + sh_jp1[s + 1u] + sh_jp1[s - 22u] + sh_jp1[s + 22u];
                sh_jp0[s] = clamp(0.25 * (sum - sh_jrhs[s]), -4.0, 4.0);
            } else {
                sh_jp0[s] = 0.0;
            }
        }
    }
    workgroupBarrier();

    if (!is_active) {
        return;
    }

    // Iteration 3: 16x16 final output (3..=18) sh_jp0 -> fluid_half_dst.
    let s_out = (lid.y + 3u) * 22u + (lid.x + 3u);
    if (!any_wet || sh_jwet[s_out] == 0u) {
        fluid_half_dst[dst_idx] = 0u;
        fluid_half_dst[dst_idx + 1u] = 0u;
        return;
    }

    let p_sum = sh_jp0[s_out - 1u] + sh_jp0[s_out + 1u] + sh_jp0[s_out - 22u] + sh_jp0[s_out + 22u];
    let p_new = clamp(0.25 * (p_sum - cur.w), -4.0, 4.0);
    let packed = pack_rgba16f(vec4<f32>(cur.x, cur.y, p_new, cur.w));
    fluid_half_dst[dst_idx] = packed.x;
    fluid_half_dst[dst_idx + 1u] = packed.y;
}
