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

// Read half-res cell at global half-grid coordinates `(gx, gy)` with open outer boundary (`0`).
fn read_half_cell(gx: i32, gy: i32) -> vec4<f32> {
    let half_w = i32(sim.grid_w * HALF_TILE_SIZE);
    let half_h = i32(sim.grid_h * HALF_TILE_SIZE);
    if (gx < 0 || gy < 0 || gx >= half_w || gy >= half_h) {
        return vec4<f32>(0.0);
    }
    let tx = u32(gx) / HALF_TILE_SIZE;
    let ty = u32(gy) / HALF_TILE_SIZE;
    let entry = tile_table[ty * sim.grid_w + tx];
    if (entry.fluid_half_slot == UNALLOCATED_SLOT) {
        return vec4<f32>(0.0);
    }
    let hx = u32(gx) % HALF_TILE_SIZE;
    let hy = u32(gy) % HALF_TILE_SIZE;
    let idx = half_tile_u32_idx(entry.fluid_half_slot, hx, hy);
    return unpack_rgba16f(vec2<u32>(fluid_half_src[idx], fluid_half_src[idx + 1u]));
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
    let entry = tile_table[ty * sim.grid_w + tx];
    if (entry.fluid_full_slot == UNALLOCATED_SLOT) {
        return vec4<f32>(0.0);
    }
    let lx0 = (u32(gx) % HALF_TILE_SIZE) * 2u;
    let ly0 = (u32(gy) % HALF_TILE_SIZE) * 2u;
    let i00 = full_tile_u32_idx(entry.fluid_full_slot, lx0, ly0);
    let i10 = full_tile_u32_idx(entry.fluid_full_slot, lx0 + 1u, ly0);
    let i01 = full_tile_u32_idx(entry.fluid_full_slot, lx0, ly0 + 1u);
    let i11 = full_tile_u32_idx(entry.fluid_full_slot, lx0 + 1u, ly0 + 1u);
    let v00 = unpack_rgba16f(vec2<u32>(fluid_full_src[i00], fluid_full_src[i00 + 1u]));
    let v10 = unpack_rgba16f(vec2<u32>(fluid_full_src[i10], fluid_full_src[i10 + 1u]));
    let v01 = unpack_rgba16f(vec2<u32>(fluid_full_src[i01], fluid_full_src[i01 + 1u]));
    let v11 = unpack_rgba16f(vec2<u32>(fluid_full_src[i11], fluid_full_src[i11 + 1u]));
    return 0.25 * (v00 + v10 + v01 + v11);
}

fn sample_half_vel_bilinear(pos_h: vec2<f32>) -> vec2<f32> {
    let p = pos_h - vec2<f32>(0.5);
    let i0 = vec2<i32>(floor(p));
    let f = fract(p);
    let v00 = read_half_cell(i0.x, i0.y).xy;
    let v10 = read_half_cell(i0.x + 1, i0.y).xy;
    let v01 = read_half_cell(i0.x, i0.y + 1).xy;
    let v11 = read_half_cell(i0.x + 1, i0.y + 1).xy;
    return mix(mix(v00, v10, f.x), mix(v01, v11, f.x), f.y);
}

@compute @workgroup_size(8, 8, 1)
fn fluid_half_advect_force(@builtin(global_invocation_id) gid: vec3<u32>) {
    if (gid.z >= sim.active_count) {
        return;
    }
    let tile_idx = active_tiles[gid.z];
    let entry = tile_table[tile_idx];
    if (entry.fluid_half_slot == UNALLOCATED_SLOT || entry.fluid_full_slot == UNALLOCATED_SLOT) {
        return;
    }

    let tx = tile_idx % sim.grid_w;
    let ty = tile_idx / sim.grid_w;
    let hx = gid.x;
    let hy = gid.y;
    let gx = i32(tx * HALF_TILE_SIZE + hx);
    let gy = i32(ty * HALF_TILE_SIZE + hy);
    let dst_idx = half_tile_u32_idx(entry.fluid_half_slot, hx, hy);

    let ff_c = read_full_block_avg(gx, gy);
    let free_w = ff_c.x;
    let wet_m = ff_c.z;
    let evap_e = ff_c.w;

    if (wet_m < 0.01 && free_w < 0.004) {
        let zero_p = pack_rgba16f(vec4<f32>(0.0));
        fluid_half_dst[dst_idx] = zero_p.x;
        fluid_half_dst[dst_idx + 1u] = zero_p.y;
        return;
    }

    let cur = read_half_cell(gx, gy);
    let dt = clamp(sim.dt_sec, 0.002, 0.05);

    // Semi-Lagrangian self-advection of velocity (in half-cell units: 0.5 * full-res vel).
    let back_pos = vec2<f32>(f32(gx) + 0.5, f32(gy) + 0.5) - cur.xy * 0.5;
    var vel = sample_half_vel_bilinear(back_pos);

    // Neighbor water heights & wet masks for shallow-water pressure gradient & pinning.
    let ff_l = read_full_block_avg(gx - 1, gy);
    let ff_r = read_full_block_avg(gx + 1, gy);
    let ff_u = read_full_block_avg(gx, gy - 1);
    let ff_d = read_full_block_avg(gx, gy + 1);

    let px = vec2<f32>(f32(gx) * 2.0 + 1.0, f32(gy) * 2.0 + 1.0);
    let paper_c = sample_paper_support(px, support_u, sim.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler);
    let paper_r = sample_paper_support(px + vec2<f32>(2.0, 0.0), support_u, sim.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler);
    let paper_l = sample_paper_support(px - vec2<f32>(2.0, 0.0), support_u, sim.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler);
    let paper_d = sample_paper_support(px + vec2<f32>(0.0, 2.0), support_u, sim.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler);
    let paper_u = sample_paper_support(px - vec2<f32>(0.0, 2.0), support_u, sim.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler);

    // Strong cotton surface-tension pinning prevents sideways/uphill ballooning on tilted boards!
    let sizing = support_u.phys_params.w;
    let pin_thresh = 1.55 + 0.35 * paper_c.x * sizing;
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
    let grav_mobility = smoothstep(0.06, 0.28, free_w) * (1.40 - 0.55 * paper_c.x);
    let grav_force = sim.gravity * (14.0 * grav_mobility);

    // Subtle cotton paper valley slope guides heavy wet puddles into organic channels.
    let grad_h = vec2<f32>(paper_r.x - paper_l.x, paper_d.x - paper_u.x) * 0.5;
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
fn fluid_half_divergence(@builtin(global_invocation_id) gid: vec3<u32>) {
    if (gid.z >= sim.active_count) {
        return;
    }
    let tile_idx = active_tiles[gid.z];
    let entry = tile_table[tile_idx];
    if (entry.fluid_half_slot == UNALLOCATED_SLOT || entry.fluid_full_slot == UNALLOCATED_SLOT) {
        return;
    }

    let tx = tile_idx % sim.grid_w;
    let ty = tile_idx / sim.grid_w;
    let hx = gid.x;
    let hy = gid.y;
    let gx = i32(tx * HALF_TILE_SIZE + hx);
    let gy = i32(ty * HALF_TILE_SIZE + hy);
    let dst_idx = half_tile_u32_idx(entry.fluid_half_slot, hx, hy);

    let cur = read_half_cell(gx, gy);
    let ff_c = read_full_block_avg(gx, gy);
    if (ff_c.z < 0.01 && ff_c.x < 0.004) {
        let z = pack_rgba16f(vec4<f32>(0.0));
        fluid_half_dst[dst_idx] = z.x;
        fluid_half_dst[dst_idx + 1u] = z.y;
        return;
    }

    let c_l = read_half_cell(gx - 1, gy);
    let c_r = read_half_cell(gx + 1, gy);
    let c_u = read_half_cell(gx, gy - 1);
    let c_d = read_half_cell(gx, gy + 1);

    // Standard velocity divergence + physical evaporative perimeter sink (Deegan coffee-ring flow).
    let div_u = 0.5 * ((c_r.x - c_l.x) + (c_d.y - c_u.y));
    let evap_sink = ff_c.w * 0.32 * sim.edge_darkening_strength * smoothstep(0.02, 0.22, ff_c.x);
    let rhs = div_u + evap_sink;

    let packed = pack_rgba16f(vec4<f32>(cur.x, cur.y, cur.z, rhs));
    fluid_half_dst[dst_idx] = packed.x;
    fluid_half_dst[dst_idx + 1u] = packed.y;
}

@compute @workgroup_size(8, 8, 1)
fn fluid_half_jacobi(@builtin(global_invocation_id) gid: vec3<u32>) {
    if (gid.z >= sim.active_count) {
        return;
    }
    let tile_idx = active_tiles[gid.z];
    let entry = tile_table[tile_idx];
    if (entry.fluid_half_slot == UNALLOCATED_SLOT || entry.fluid_full_slot == UNALLOCATED_SLOT) {
        return;
    }

    let tx = tile_idx % sim.grid_w;
    let ty = tile_idx / sim.grid_w;
    let hx = gid.x;
    let hy = gid.y;
    let gx = i32(tx * HALF_TILE_SIZE + hx);
    let gy = i32(ty * HALF_TILE_SIZE + hy);
    let dst_idx = half_tile_u32_idx(entry.fluid_half_slot, hx, hy);

    let cur = read_half_cell(gx, gy);
    let ff_c = read_full_block_avg(gx, gy);
    if (ff_c.z < 0.01 && ff_c.x < 0.004) {
        let z = pack_rgba16f(vec4<f32>(0.0));
        fluid_half_dst[dst_idx] = z.x;
        fluid_half_dst[dst_idx + 1u] = z.y;
        return;
    }

    // Open outer boundary & dry exterior have p = 0 (free-surface Dirichlet condition).
    let p_l = read_half_cell(gx - 1, gy).z;
    let p_r = read_half_cell(gx + 1, gy).z;
    let p_u = read_half_cell(gx, gy - 1).z;
    let p_d = read_half_cell(gx, gy + 1).z;
    let p_new = clamp(0.25 * (p_l + p_r + p_u + p_d - cur.w), -4.0, 4.0);

    let packed = pack_rgba16f(vec4<f32>(cur.x, cur.y, p_new, cur.w));
    fluid_half_dst[dst_idx] = packed.x;
    fluid_half_dst[dst_idx + 1u] = packed.y;
}

@compute @workgroup_size(8, 8, 1)
fn fluid_half_project(@builtin(global_invocation_id) gid: vec3<u32>) {
    if (gid.z >= sim.active_count) {
        return;
    }
    let tile_idx = active_tiles[gid.z];
    let entry = tile_table[tile_idx];
    if (entry.fluid_half_slot == UNALLOCATED_SLOT || entry.fluid_full_slot == UNALLOCATED_SLOT) {
        return;
    }

    let tx = tile_idx % sim.grid_w;
    let ty = tile_idx / sim.grid_w;
    let hx = gid.x;
    let hy = gid.y;
    let gx = i32(tx * HALF_TILE_SIZE + hx);
    let gy = i32(ty * HALF_TILE_SIZE + hy);
    let dst_idx = half_tile_u32_idx(entry.fluid_half_slot, hx, hy);

    let cur = read_half_cell(gx, gy);
    let ff_c = read_full_block_avg(gx, gy);
    if (ff_c.z < 0.01 && ff_c.x < 0.004) {
        let z = pack_rgba16f(vec4<f32>(0.0));
        fluid_half_dst[dst_idx] = z.x;
        fluid_half_dst[dst_idx + 1u] = z.y;
        return;
    }

    let p_l = read_half_cell(gx - 1, gy).z;
    let p_r = read_half_cell(gx + 1, gy).z;
    let p_u = read_half_cell(gx, gy - 1).z;
    let p_d = read_half_cell(gx, gy + 1).z;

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
